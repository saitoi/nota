import AVFoundation
import FoundationModels
import SwiftUI

/// Assistente local: o modelo do Apple Intelligence conversa e usa ferramentas para gerir as notas.
/// O modelo só vê o que as ferramentas devolvem (títulos, linhas, resumos e itens), nunca o banco
/// inteiro, e cita as notas por referências curtas (n1, n2…), que este arquivo traduz para os IDs.
@MainActor
final class Assistant: ObservableObject {
    struct Message: Identifiable, Equatable {
        enum Kind { case user, reply, action, problem }
        let id = UUID()
        let kind: Kind
        var text: String
        var noteID: String?
        /// Exclusões trazem como desfazer (botão no balão ou o pedido "desfaz").
        var undo: (@MainActor () -> Void)?

        static func == (lhs: Message, rhs: Message) -> Bool {
            lhs.id == rhs.id && lhs.text == rhs.text && (lhs.undo == nil) == (rhs.undo == nil)
        }
    }

    /// Volume do microfone, à parte: só as barras de voz se redesenham a cada trecho de áudio.
    final class Meter: ObservableObject {
        @Published var level: Float = 0
    }
    let meter = Meter()

    @Published private(set) var messages = [Message]()
    @Published private(set) var busy = false
    /// Ouvindo o pedido falado, ou transcrevendo-o.
    @Published private(set) var listening = false
    @Published private(set) var transcribing = false
    @Published private(set) var listeningSince = Date()
    /// O painel está aberto: depois de cada resposta, volta a ouvir.
    var conversing = false
    /// Mostra notas filtradas na lista (a tela principal fecha o painel e filtra).
    var present: ((_ ids: [String]) -> Void)?
    /// Neste pedido as notas foram mostradas na tela: sem balão de resposta.
    private var presented = false
    /// Resposta pronta de uma ferramenta (a lista do que o assistente faz), no lugar da do modelo.
    private var fixedReply: String?
    /// Fechou para mostrar notas: a conversa continua na próxima abertura ("apaga essas").
    private var keepContext = false
    /// Escuta que recomeçou sozinha após uma resposta: se ninguém falar, para sem aviso.
    private var autoListen = false
    private var recorder: Recorder?
    private var voiceFolder: URL?
    private var quietest: Float = 0
    private var loudest: Float = -120
    private var quietSince: Date?
    weak var book: Notebook?
    private var session: LanguageModelSession?
    private var refs = [String: String]()
    private var ids = [String: String]()

    // MARK: Referências curtas

    func ref(_ id: String) -> String {
        if let ref = ids[id] { return ref }
        let ref = "n\(refs.count + 1)"
        refs[ref] = id
        ids[id] = ref
        return ref
    }

    func note(_ ref: String) -> Note? {
        var key = ref.lowercased().filter { $0.isLetter || $0.isNumber }
        if key.first?.isNumber == true { key = "n" + key }
        guard let id = refs[key], let note = book?.notes[id], !note.isTrashed else { return nil }
        return note
    }

    /// "n3 · Título · Tarefas · pendente · linha" — tudo o que o modelo precisa para escolher.
    func describe(_ note: Note) -> String {
        var parts = [ref(note.id), note.heading]
        if let category = note.category { parts.append(category.label) }
        if note.category == .tarefa { parts.append(note.isCompleted ? "concluída" : "pendente") }
        parts.append(note.date.formatted(.dateTime.day().month(.abbreviated)))
        if let line = note.meta.line, line != note.heading { parts.append(line) }
        return parts.joined(separator: " · ")
    }

    func log(_ text: String, note: String? = nil, undo: (@MainActor () -> Void)? = nil) {
        messages.append(Message(kind: .action, text: text, noteID: note, undo: undo))
    }

    /// Desfaz uma exclusão (a última, sem argumento). Devolve o que foi desfeito.
    @discardableResult
    func undo(_ id: UUID? = nil) -> String? {
        guard let index = messages.lastIndex(where: { $0.undo != nil && (id == nil || $0.id == id) }),
              let action = messages[index].undo else { return nil }
        action()
        let text = messages[index].text
        messages[index].undo = nil
        messages[index].text = "Desfeito · " + text
        return text
    }

    // MARK: Conversa

    static var unavailable: String? {
        switch SystemLanguageModel.default.availability {
        case .available: return nil
        case .unavailable(.appleIntelligenceNotEnabled): return "Ative o Apple Intelligence em Ajustes do iPhone para conversar com o assistente."
        case .unavailable(.deviceNotEligible): return "Este aparelho não oferece Apple Intelligence."
        case .unavailable(.modelNotReady): return "O modelo do Apple Intelligence ainda está sendo baixado. Tente mais tarde."
        default: return "O assistente está indisponível no momento."
        }
    }

    private func makeSession() -> LanguageModelSession {
        let today = Date().formatted(.dateTime.weekday(.wide).day().month(.wide).year())
        let categories = (book?.categories ?? NoteCategory.builtIn).map(\.label).joined(separator: ", ")
        let tools: [any Tool] = [
            ShowNotes(assistant: self), FindNotes(assistant: self), ListNotes(assistant: self), ReadNote(assistant: self),
            CompleteNotes(assistant: self), CategorizeNotes(assistant: self), CreateCategory(assistant: self),
            CheckItem(assistant: self), CreateNote(assistant: self), MergeNotes(assistant: self),
            DeleteNotes(assistant: self), DeleteCategories(assistant: self), Undo(assistant: self),
            Capabilities(assistant: self),
        ]
        let session = LanguageModelSession(tools: tools, instructions: """
            Você é o assistente do app Nota e organiza as notas do usuário. Hoje é \(today). \
            Faça o que for pedido na hora, usando as ferramentas, sem pedir confirmação e sem perguntar \
            se deve fazer. Nunca invente notas, referências ou resultados. As notas são citadas por \
            referências como n1 e n2, que só existem depois de buscarNotas ou listarNotas: para agir sobre \
            notas pelo assunto, busque e aja em seguida com as referências encontradas. Quando o usuário só \
            quiser buscar, achar, ver ou mostrar notas, use mostrarNotas e não escreva resposta. Se perguntar \
            o que você sabe fazer, use ajuda. Para juntar notas numa só, use juntarNotas. Se o pedido estiver \
            no plural ou disser todas, aja em todas as que correspondem; se for no singular, use a mais \
            relevante. Só pergunte algo quando a busca não encontrar nada. Apagar notas as move para \
            Excluídas, onde podem ser recuperadas; se o usuário pedir para desfazer, use desfazer. \
            Só crie uma categoria nova quando o usuário disser que é nova. Categorias existentes: \(categories). A categoria \
            Tarefas tem itens marcáveis e pode ser concluída. Responda por escrito em português do Brasil, \
            em uma ou duas frases curtas, sem listas nem markdown, dizendo o que mudou e citando as notas \
            pelo título, nunca pela referência.
            """)
        session.prewarm()
        return session
    }

    func prepare() {
        if session == nil, Assistant.unavailable == nil { session = makeSession() }
    }

    // MARK: Voz

    /// Começa a ouvir. Para sozinho quando você fica em silêncio depois de falar.
    func listen() async {
        guard !listening, !transcribing, !busy, let book, book.recordingID == nil else { return }
        book.player.stop()
        guard await AVAudioApplication.requestRecordPermission() else {
            messages.append(Message(kind: .problem, text: "Permita o microfone em Ajustes › Nota para falar com o assistente."))
            return
        }
        guard conversing, !listening else { return }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("assistente-\(newID())", isDirectory: true)
        let input = Recorder()
        input.conversation = true
        input.onLevel = { [weak self] decibels in
            Task { @MainActor in self?.hear(decibels) }
        }
        do {
            try input.start(in: folder) { }
            recorder = input
            voiceFolder = folder
            listeningSince = Date()
            quietest = 0
            loudest = -120
            quietSince = nil
            listening = true
        } catch {
            try? FileManager.default.removeItem(at: folder)
            messages.append(Message(kind: .problem, text: (error as? Notice)?.message ?? "Não foi possível usar o microfone."))
        }
    }

    /// Fim da fala: depois de ouvir voz, 1,3 s abaixo do meio do caminho entre o silêncio e a voz.
    private func hear(_ decibels: Float) {
        guard listening else { return }
        meter.level = max(0, min(1, (decibels + 60) / 45))
        let elapsed = Date().timeIntervalSince(listeningSince)
        guard elapsed > 0.3 else { return }
        quietest = min(quietest, decibels)
        loudest = max(loudest, decibels)
        let spoke = loudest - quietest > 15
        if spoke, decibels < quietest + (loudest - quietest) * 0.4 {
            if let since = quietSince {
                if Date().timeIntervalSince(since) > 1.3 { finishListening(send: true) }
            } else {
                quietSince = Date()
            }
        } else {
            quietSince = nil
        }
        if !spoke, elapsed > 8 {
            finishListening(send: false)
            if !autoListen { messages.append(Message(kind: .problem, text: "Não ouvi nada. Toque para falar.")) }
        }
        if elapsed > 60 { finishListening(send: true) }
    }

    /// Para de ouvir; com send, transcreve no aparelho e envia o pedido.
    func finishListening(send: Bool) {
        guard listening, let recorder, let folder = voiceFolder else { return }
        // A sessão de áudio fica ativa entre os turnos: responder e voltar a ouvir é mais rápido.
        recorder.stop(deactivate: !conversing)
        self.recorder = nil
        voiceFolder = nil
        listening = false
        meter.level = 0
        guard send else {
            try? FileManager.default.removeItem(at: folder)
            return
        }
        transcribing = true
        Task {
            defer {
                transcribing = false
                try? FileManager.default.removeItem(at: folder)
            }
            do {
                let text = try await LocalSpeech.transcribe(folder, command: true).text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else {
                    messages.append(Message(kind: .problem, text: "Não ouvi nada. Toque para falar de novo."))
                    return
                }
                self.send(text)
            } catch {
                messages.append(Message(kind: .problem, text: (error as? Notice)?.message ?? "Não consegui transcrever o pedido."))
            }
        }
    }

    /// Um toque no painel: para de ouvir e envia, ou começa a ouvir.
    func tap() {
        autoListen = false
        if listening { finishListening(send: true) }
        else if !busy && !transcribing { Task { await listen() } }
    }

    /// Mostra as notas na lista principal e fecha o painel, guardando a conversa.
    func show(_ ids: [String]) {
        presented = true
        keepContext = true
        present?(ids)
    }

    /// Texto que aparece como resposta, sem passar pelo modelo.
    func answer(_ text: String) { fixedReply = text }

    func open() {
        conversing = true
        autoListen = false
        prepare()
        LocalSpeech.keepLoaded(true)
        if Assistant.unavailable == nil { Task { await listen() } }
    }

    func close() {
        conversing = false
        if keepContext {
            keepContext = false
            finishListening(send: false)
            messages.removeAll()
        } else {
            reset()
        }
        LocalSpeech.keepLoaded(false)
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    func reset() {
        finishListening(send: false)
        session = nil
        messages.removeAll()
        refs.removeAll()
        ids.removeAll()
    }

    func send(_ text: String) {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !busy else { return }
        messages.append(Message(kind: .user, text: prompt))
        busy = true
        presented = false
        fixedReply = nil
        Task {
            defer { busy = false }
            if let reason = Assistant.unavailable {
                messages.append(Message(kind: .problem, text: reason))
                return
            }
            do {
                let session = self.session ?? makeSession()
                self.session = session
                let reply = try await session.respond(to: prompt)
                finish(reply.content)
            } catch LanguageModelSession.GenerationError.exceededContextWindowSize {
                // A memória do modelo no aparelho é curta: recomeça mantendo as referências já dadas.
                self.session = makeSession()
                do {
                    let reply = try await self.session!.respond(to: prompt)
                    finish(reply.content)
                } catch {
                    messages.append(Message(kind: .problem, text: "Não consegui concluir. Tente um pedido mais curto."))
                }
            } catch LanguageModelSession.GenerationError.guardrailViolation {
                messages.append(Message(kind: .problem, text: "O modelo da Apple recusou esse pedido. Tente com outras palavras."))
            } catch {
                messages.append(Message(kind: .problem, text: "Não consegui responder agora. Tente de novo."))
            }
        }
    }

    /// Só texto, sem voz. Notas mostradas na tela dispensam o balão; depois, volta a ouvir.
    private func finish(_ reply: String) {
        if !presented { messages.append(Message(kind: .reply, text: fixedReply ?? reply)) }
        fixedReply = nil
        guard conversing, !presented else { return }
        autoListen = true
        Task { await listen() }
    }
}

// MARK: Ferramentas

/// Itens marcáveis de uma nota, com o lugar exato de cada um (resumo ou transcrição, linha).
struct TaskItem {
    let text: String
    let done: Bool
    let line: Int
    let inTranscript: Bool

    static func items(of note: Note) -> [TaskItem] {
        func scan(_ text: String, _ transcript: Bool) -> [TaskItem] {
            MarkdownBlock.parse(text).compactMap { block in
                if case .task(_, let done, let value, let line) = block {
                    return TaskItem(text: value, done: done, line: line, inTranscript: transcript)
                }
                return nil
            }
        }
        if let parts = SummarizedBody(note.body) { return scan(parts.summary, false) + scan(parts.transcript, true) }
        return scan(note.content, false)
    }
}

private let notFound = "Referência desconhecida. Use buscarNotas ou listarNotas para obter referências."

struct FindNotes: Tool {
    let assistant: Assistant
    let name = "buscarNotas"
    let description = "Busca notas por assunto (BM25 local). Devolve até 8 notas com referência, título e resumo de uma linha."

    @Generable
    struct Arguments {
        @Guide(description: "Palavras-chave do assunto, incluindo sinônimos e variações; sem frases")
        var consulta: String
        @Guide(description: "Nome de categoria para restringir, ou vazio")
        var categoria: String?
    }

    @MainActor
    func call(arguments: Arguments) async throws -> String {
        guard let book = assistant.book else { return "Notas indisponíveis." }
        let category = NoteCategory(arguments.categoria)
        let hits = await book.find(arguments.consulta, limit: category == nil ? 8 : 60)
        let found = hits.compactMap { book.notes[$0.id] }
            .filter { !$0.isTrashed && (category == nil || $0.category == category) }
            .prefix(8).map(assistant.describe)
        return found.isEmpty ? "Nenhuma nota encontrada para “\(arguments.consulta)”." : found.joined(separator: "\n")
    }
}

struct ListNotes: Tool {
    let assistant: Assistant
    let name = "listarNotas"
    let description = "Lista as notas mais recentes, opcionalmente de uma categoria ou só as tarefas pendentes."

    @Generable
    struct Arguments {
        @Guide(description: "Nome de categoria, ou vazio para todas")
        var categoria: String?
        @Guide(description: "true para listar só tarefas não concluídas")
        var somentePendentes: Bool?
    }

    func call(arguments: Arguments) async throws -> String {
        await MainActor.run {
            guard let book = assistant.book else { return "Notas indisponíveis." }
            let category = NoteCategory(arguments.categoria)
            let pending = arguments.somentePendentes == true
            let notes = book.notes.values
                .filter { !$0.isTrashed && (category == nil || $0.category == category) }
                .filter { !pending || ($0.category == .tarefa && !$0.isCompleted) }
                .sorted { $0.date > $1.date }
            guard !notes.isEmpty else { return "Nenhuma nota." }
            let shown = notes.prefix(15).map(assistant.describe).joined(separator: "\n")
            return notes.count > 15 ? shown + "\n(e mais \(notes.count - 15); use buscarNotas para filtrar)" : shown
        }
    }
}

struct ReadNote: Tool {
    let assistant: Assistant
    let name = "lerNota"
    let description = "Mostra o resumo e os itens numerados de uma nota."

    @Generable
    struct Arguments {
        @Guide(description: "Referência da nota, como n3")
        var nota: String
    }

    func call(arguments: Arguments) async throws -> String {
        await MainActor.run {
            guard let note = assistant.note(arguments.nota) else { return notFound }
            var text = assistant.describe(note)
            let summary = SummarizedBody(note.body)?.summary ?? String(note.content.prefix(400))
            let items = TaskItem.items(of: note)
            if items.isEmpty {
                text += "\nResumo: " + String(summary.prefix(600))
            } else {
                for (index, item) in items.enumerated() {
                    text += "\n\(index + 1). [\(item.done ? "x" : " ")] \(item.text)"
                }
            }
            return text
        }
    }
}

struct CompleteNotes: Tool {
    let assistant: Assistant
    let name = "concluirNotas"
    let description = "Conclui (marcando todos os itens) ou reabre notas de tarefa."

    @Generable
    struct Arguments {
        @Guide(description: "Referências das notas, como n1")
        var notas: [String]
        @Guide(description: "true para concluir, false para reabrir")
        var concluida: Bool
    }

    func call(arguments: Arguments) async throws -> String {
        await MainActor.run {
            guard let book = assistant.book else { return "Notas indisponíveis." }
            var done = [String]()
            for ref in arguments.notas {
                guard let note = assistant.note(ref) else { return notFound }
                guard note.category == .tarefa else { return "\(note.heading) não é tarefa; mude a categoria antes." }
                book.setCompleted(arguments.concluida, of: note.id)
                assistant.log((arguments.concluida ? "Concluída: " : "Reaberta: ") + note.heading, note: note.id)
                done.append(note.heading)
            }
            return (arguments.concluida ? "Concluídas: " : "Reabertas: ") + done.joined(separator: ", ")
        }
    }
}

struct CategorizeNotes: Tool {
    let assistant: Assistant
    let name = "definirCategoria"
    let description = "Põe notas numa categoria. Use \"nenhuma\" para tirar a categoria."

    @Generable
    struct Arguments {
        @Guide(description: "Referências das notas, como n1")
        var notas: [String]
        @Guide(description: "Nome da categoria")
        var categoria: String
        @Guide(description: "true só se o usuário disse que é uma categoria nova")
        var nova: Bool
    }

    func call(arguments: Arguments) async throws -> String {
        await MainActor.run {
            guard let book = assistant.book else { return "Notas indisponíveis." }
            let none = NoteCategory.fold(arguments.categoria) == "nenhuma"
            let category = none ? nil : NoteCategory(arguments.categoria)
            guard none || category != nil else { return "Nome de categoria inválido." }
            if let category, !book.categories.contains(category) {
                // Um erro de transcrição não deve virar categoria: só cria quando o pedido diz que é nova.
                guard arguments.nova else {
                    return "A categoria \(category.label) não existe. Existem: " +
                        book.categories.map(\.label).joined(separator: ", ") + ". Pergunte se deve criar."
                }
                book.createCategory(category.rawValue)
            }
            var moved = [String]()
            for ref in arguments.notas {
                guard let note = assistant.note(ref) else { return notFound }
                book.setCategory(category, of: note.id)
                moved.append(note.heading)
            }
            let label = category?.label ?? "sem categoria"
            assistant.log("\(label): " + moved.joined(separator: ", "), note: moved.count == 1 ? assistant.note(arguments.notas[0])?.id : nil)
            return "Em \(label): " + moved.joined(separator: ", ")
        }
    }
}

struct DeleteNotes: Tool {
    let assistant: Assistant
    let name = "apagarNotas"
    let description = "Apaga notas, movendo-as para Excluídas (recuperáveis)."

    @Generable
    struct Arguments {
        @Guide(description: "Referências das notas, como n1")
        var notas: [String]
    }

    func call(arguments: Arguments) async throws -> String {
        await MainActor.run {
            guard let book = assistant.book else { return "Notas indisponíveis." }
            var chosen = [Note]()
            for ref in arguments.notas {
                guard let note = assistant.note(ref) else { return notFound }
                chosen.append(note)
            }
            guard let undo = book.trash(chosen.map(\.id)) else { return "Nada foi apagado." }
            let names = chosen.map(\.heading)
            assistant.log(names.count == 1 ? "Excluída: " + names[0] : "Excluídas: \(names.count) notas", undo: undo)
            return "Movidas para Excluídas: " + names.joined(separator: ", ")
        }
    }
}

struct DeleteCategories: Tool {
    let assistant: Assistant
    let name = "apagarCategorias"
    let description = "Apaga categorias. As notas continuam, só ficam sem categoria. Tarefas e Registros não podem ser apagadas."

    @Generable
    struct Arguments {
        @Guide(description: "Nomes das categorias")
        var nomes: [String]
    }

    func call(arguments: Arguments) async throws -> String {
        await MainActor.run {
            guard let book = assistant.book else { return "Notas indisponíveis." }
            var found = [NoteCategory]()
            var problems = [String]()
            for name in arguments.nomes {
                guard let category = NoteCategory(name), let existing = book.categories.first(where: { $0 == category }) else {
                    problems.append("\(name) não existe"); continue
                }
                if NoteCategory.builtIn.contains(existing) { problems.append("\(existing.label) é fixa"); continue }
                found.append(existing)
            }
            let (moved, undo) = book.deleteCategories(found)
            if !found.isEmpty {
                assistant.log((found.count == 1 ? "Categoria apagada: " : "Categorias apagadas: ")
                              + found.map(\.label).joined(separator: ", "), undo: undo)
            }
            var parts = [String]()
            if !found.isEmpty {
                parts.append("Apagadas: " + found.map(\.label).joined(separator: ", ") + " (\(moved) notas ficaram sem categoria)")
            }
            parts += problems
            return parts.joined(separator: ". ")
        }
    }
}

struct ShowNotes: Tool {
    let assistant: Assistant
    let name = "mostrarNotas"
    let description = "Mostra na tela, como um filtro da lista, as notas sobre um assunto, de uma categoria ou as tarefas pendentes."

    @Generable
    struct Arguments {
        @Guide(description: "Palavras-chave do assunto, com sinônimos; vazio para mostrar por categoria")
        var consulta: String
        @Guide(description: "Nome de categoria para restringir, ou vazio")
        var categoria: String?
        @Guide(description: "true para só tarefas não concluídas")
        var pendentes: Bool
    }

    @MainActor
    func call(arguments: Arguments) async throws -> String {
        guard let book = assistant.book else { return "Notas indisponíveis." }
        let category = NoteCategory(arguments.categoria)
        func fits(_ note: Note) -> Bool {
            !note.isTrashed && (category == nil || note.category == category)
                && (!arguments.pendentes || (note.category == .tarefa && !note.isCompleted))
        }
        let notes: [Note]
        if SearchTerms.tokens(arguments.consulta).isEmpty {
            notes = book.notes.values.filter(fits).sorted { $0.modified > $1.modified }
        } else {
            notes = await book.find(arguments.consulta, limit: 60).compactMap { book.notes[$0.id] }.filter(fits)
        }
        guard !notes.isEmpty else { return "Nenhuma nota encontrada. Diga isso ao usuário." }
        // As referências ficam para um pedido seguinte ("apaga essas").
        let listed = notes.prefix(8).map(assistant.describe).joined(separator: "\n")
        assistant.show(notes.map(\.id))
        return "Na tela, \(notes.count) nota(s):\n" + listed
    }
}

struct Capabilities: Tool {
    let assistant: Assistant
    let name = "ajuda"
    let description = "Diz o que o assistente sabe fazer."

    @Generable
    struct Arguments {}

    static let text = """
        Posso:
        • mostrar notas de um assunto, de uma categoria ou as tarefas pendentes
        • criar notas e listas de tarefas
        • marcar itens e concluir ou reabrir tarefas
        • ler o resumo e os itens de uma nota
        • mudar a categoria de notas e criar ou apagar categorias
        • juntar duas ou mais notas numa só
        • apagar notas e desfazer a última exclusão
        """

    @MainActor
    func call(arguments: Arguments) async throws -> String {
        assistant.answer(Self.text)
        return Self.text
    }
}

struct MergeNotes: Tool {
    let assistant: Assistant
    let name = "juntarNotas"
    let description = "Junta duas ou mais notas numa nova, com todo o texto de cada uma; as originais vão para Excluídas."

    @Generable
    struct Arguments {
        @Guide(description: "Referências das notas, como n1, na ordem desejada")
        var notas: [String]
        @Guide(description: "Título curto que cubra os assuntos de todas")
        var titulo: String
    }

    @MainActor
    func call(arguments: Arguments) async throws -> String {
        guard let book = assistant.book else { return "Notas indisponíveis." }
        var ids = [String]()
        for ref in arguments.notas {
            guard let note = assistant.note(ref) else { return notFound }
            if !ids.contains(note.id) { ids.append(note.id) }
        }
        guard ids.count >= 2 else { return "Indique pelo menos duas notas para juntar." }
        guard let merged = book.merge(ids, title: arguments.titulo) else { return "Não foi possível juntar as notas." }
        let title = book.notes[merged.id]?.heading ?? arguments.titulo
        assistant.log("Juntadas \(ids.count) notas em: " + title, note: merged.id, undo: merged.undo)
        return "Nova nota \(assistant.ref(merged.id)) “\(title)” com \(ids.count) notas; as originais foram para Excluídas."
    }
}

struct Undo: Tool {
    let assistant: Assistant
    let name = "desfazer"
    let description = "Desfaz a última exclusão de notas ou de categorias."

    @Generable
    struct Arguments {}

    func call(arguments: Arguments) async throws -> String {
        await MainActor.run {
            guard let text = assistant.undo() else { return "Não há exclusão para desfazer." }
            return "Desfeito: " + text
        }
    }
}

struct CreateCategory: Tool {
    let assistant: Assistant
    let name = "criarCategoria"
    let description = "Cria uma categoria vazia."

    @Generable
    struct Arguments {
        @Guide(description: "Nome da categoria")
        var nome: String
    }

    func call(arguments: Arguments) async throws -> String {
        await MainActor.run {
            guard let book = assistant.book else { return "Notas indisponíveis." }
            guard let category = NoteCategory(arguments.nome) else { return "Nome inválido (até 40 caracteres, sem : nem #)." }
            if book.categories.contains(category) { return "A categoria \(category.label) já existe." }
            book.createCategory(category.rawValue)
            assistant.log("Categoria criada: " + category.label)
            return "Categoria \(category.label) criada."
        }
    }
}

struct CheckItem: Tool {
    let assistant: Assistant
    let name = "marcarItem"
    let description = "Marca ou desmarca um item numerado de uma nota (números de lerNota)."

    @Generable
    struct Arguments {
        @Guide(description: "Referência da nota, como n3")
        var nota: String
        @Guide(description: "Número do item, a partir de 1")
        var item: Int
        @Guide(description: "true para marcar, false para desmarcar")
        var feito: Bool
    }

    func call(arguments: Arguments) async throws -> String {
        await MainActor.run {
            guard let book = assistant.book else { return "Notas indisponíveis." }
            guard let note = assistant.note(arguments.nota) else { return notFound }
            let items = TaskItem.items(of: note)
            guard items.indices.contains(arguments.item - 1) else { return "A nota tem \(items.count) item(ns)." }
            let item = items[arguments.item - 1]
            if item.done != arguments.feito {
                book.toggleTask(note.id, line: item.line, inTranscript: item.inTranscript)
            }
            assistant.log((arguments.feito ? "Marcado: " : "Desmarcado: ") + item.text, note: note.id)
            let completed = book.notes[note.id]?.isCompleted == true
            return "Item \(arguments.item) \(arguments.feito ? "marcado" : "desmarcado")." + (completed ? " A nota ficou concluída." : "")
        }
    }
}

struct CreateNote: Tool {
    let assistant: Assistant
    let name = "criarNota"
    let description = "Cria uma nota de texto. Para tarefas, escreva um item por linha começando com \"- \"."

    @Generable
    struct Arguments {
        @Guide(description: "Título curto")
        var titulo: String
        @Guide(description: "Texto da nota")
        var texto: String
        @Guide(description: "Categoria, ou vazio")
        var categoria: String?
    }

    func call(arguments: Arguments) async throws -> String {
        await MainActor.run {
            guard let book = assistant.book, let id = book.newText() else { return "Não foi possível criar a nota." }
            book.edit(id) { note in
                note.title = arguments.titulo
                note.body = arguments.texto
            }
            if let category = NoteCategory(arguments.categoria) {
                if !book.categories.contains(category) { book.createCategory(category.rawValue) }
                book.setCategory(category, of: id)
            }
            assistant.log("Nota criada: " + arguments.titulo, note: id)
            return "Nota criada como \(assistant.ref(id))."
        }
    }
}

// MARK: Tela

/// Conversa flutuante: balões sobre a lista e um campo no lugar da barra inferior.
struct AssistantPanel: View {
    @ObservedObject var assistant: Assistant
    let open: (String) -> Void
    let close: () -> Void

    /// Só as mensagens recentes flutuam; as antigas saem por cima.
    private var recent: ArraySlice<Assistant.Message> { assistant.messages.suffix(4) }

    var body: some View {
        VStack(spacing: 10) {
            bubbles
            composer
        }
        .padding(.horizontal, 16)
        .padding(.bottom, 8)
        .background(alignment: .bottom) {
            // Véu suave atrás dos balões, para que a lista não atrapalhe a leitura.
            LinearGradient(stops: [.init(color: .clear, location: 0),
                                   .init(color: Color(.systemBackground).opacity(0.92), location: 0.22),
                                   .init(color: Color(.systemBackground), location: 0.4)],
                           startPoint: .top, endPoint: .bottom)
                .padding(.top, -72)
                .ignoresSafeArea(edges: .bottom)
                .allowsHitTesting(false)
        }
        .onAppear { assistant.open() }
        .onDisappear { assistant.close() }
    }

    private var bubbles: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let reason = Assistant.unavailable {
                floating(Text(reason).font(.subheadline))
            }
            ForEach(recent) { message in
                bubble(message)
                    .transition(.asymmetric(insertion: .move(edge: .bottom).combined(with: .opacity),
                                            removal: .opacity))
            }
            if assistant.transcribing {
                floating(Image(systemName: "waveform").symbolEffect(.variableColor.iterative).foregroundStyle(.secondary))
            }
            if assistant.busy {
                floating(TypingDots()).transition(.opacity)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .animation(.snappy, value: assistant.messages)
        .animation(.snappy, value: assistant.busy)
        .animation(.snappy, value: assistant.transcribing)
    }

    private func floating(_ content: some View) -> some View {
        content
            .padding(.horizontal, 14).padding(.vertical, 10)
            .glassEffect(.regular, in: .rect(cornerRadius: 20))
            .frame(maxWidth: 320, alignment: .leading)
    }

    @ViewBuilder
    private func bubble(_ message: Assistant.Message) -> some View {
        switch message.kind {
        case .user:
            HStack {
                Spacer(minLength: 60)
                Text(message.text)
                    .padding(.horizontal, 14).padding(.vertical, 9)
                    .foregroundStyle(.white)
                    .glassEffect(.regular.tint(.accentColor), in: .rect(cornerRadius: 20))
            }
        case .reply:
            floating(Text(message.text).textSelection(.enabled))
        case .action:
            HStack(spacing: 12) {
                Button {
                    if let id = message.noteID { open(id) }
                } label: {
                    Label(message.text, systemImage: "checkmark")
                        .font(.footnote.weight(.medium))
                        .foregroundStyle(.green)
                        .multilineTextAlignment(.leading)
                }
                .buttonStyle(.plain)
                .disabled(message.noteID == nil)
                if message.undo != nil {
                    Button("Desfazer") { assistant.undo(message.id) }
                        .font(.footnote.weight(.semibold))
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.accentColor)
                }
            }
            .padding(.leading, 6)
        case .problem:
            Text(message.text)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.leading, 6)
        }
    }

    private var status: String {
        if assistant.listening { return "Ouvindo…" }
        if assistant.transcribing { return "Entendendo…" }
        if assistant.busy { return "Pensando…" }
        return "Toque para falar"
    }

    private var composer: some View {
        HStack(spacing: 10) {
            Button(action: close) {
                Image(systemName: "xmark").font(.title3.weight(.semibold))
                    .frame(width: 58, height: 58)
                    .contentShape(.circle)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .circle)
            .foregroundStyle(.primary)
            .accessibilityLabel("Fechar assistente")
            Button { assistant.tap() } label: {
                HStack(spacing: 12) {
                    VoiceBars(meter: assistant.meter, active: assistant.listening)
                        .foregroundStyle(assistant.listening ? Color.red : Color.accentColor)
                    Text(status).contentTransition(.opacity)
                    Spacer(minLength: 0)
                    if assistant.busy || assistant.transcribing { TypingDots() }
                }
                .font(.body.weight(.medium))
                .foregroundStyle(.primary)
                .padding(.horizontal, 18)
                .frame(maxWidth: .infinity, minHeight: 58)
                .contentShape(.capsule)
            }
            .buttonStyle(.plain)
            .glassEffect(.regular.interactive(), in: .capsule)
            .disabled(Assistant.unavailable != nil)
            .sensoryFeedback(trigger: assistant.listening) { _, now in now ? .start : .stop }
            .accessibilityLabel(status)
        }
        .animation(.snappy, value: status)
    }
}

/// Barras que acompanham a voz.
private struct VoiceBars: View {
    @ObservedObject var meter: Assistant.Meter
    let active: Bool
    private var level: Float { active ? meter.level : 0 }
    private let shape: [CGFloat] = [0.5, 0.8, 1, 0.7, 0.45]

    var body: some View {
        HStack(spacing: 3) {
            ForEach(shape.indices, id: \.self) { index in
                Capsule()
                    .frame(width: 4, height: active ? max(6, 26 * shape[index] * CGFloat(max(level, 0.25))) : 6)
            }
        }
        .frame(width: 32, height: 28)
        .animation(.easeOut(duration: 0.12), value: level)
        .animation(.snappy, value: active)
    }
}

/// Três pontos pulsando enquanto o modelo pensa.
private struct TypingDots: View {
    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.35)) { context in
            let step = Int(context.date.timeIntervalSinceReferenceDate / 0.35) % 3
            HStack(spacing: 5) {
                ForEach(0..<3) { index in
                    Circle().frame(width: 7, height: 7).opacity(index == step ? 1 : 0.3)
                }
            }
            .foregroundStyle(.secondary)
            .animation(.easeInOut(duration: 0.2), value: step)
        }
        .accessibilityLabel("Pensando")
    }
}
