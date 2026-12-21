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
        let text: String
        var noteID: String?
    }

    @Published private(set) var messages = [Message]()
    @Published private(set) var busy = false
    /// Ouvindo o pedido falado, ou transcrevendo-o.
    @Published private(set) var listening = false
    @Published private(set) var transcribing = false
    @Published private(set) var listeningSince = Date()
    private var recorder: Recorder?
    private var voiceFolder: URL?
    /// A resposta é lida em voz alta quando o pedido veio por voz.
    private let speaker = AVSpeechSynthesizer()
    private var replyAloud = false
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

    func log(_ text: String, note: String? = nil) {
        messages.append(Message(kind: .action, text: text, noteID: note))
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
            FindNotes(assistant: self), ListNotes(assistant: self), ReadNote(assistant: self),
            CompleteNotes(assistant: self), CategorizeNotes(assistant: self), CreateCategory(assistant: self),
            CheckItem(assistant: self), CreateNote(assistant: self),
        ]
        let session = LanguageModelSession(tools: tools, instructions: """
            Você é o assistente do app Nota e organiza as notas do usuário. Hoje é \(today). \
            Responda em português do Brasil, em no máximo três frases. Use sempre as ferramentas: \
            nunca invente notas, referências ou resultados. As notas são citadas por referências como n1 e n2, \
            que só existem depois de buscarNotas ou listarNotas. Para agir sobre uma nota pelo assunto, \
            busque primeiro e use a referência encontrada. Se a busca trouxer várias notas plausíveis e o \
            pedido for de uma só, pergunte qual. Ao citar notas para o usuário, use o título, não a referência. \
            Depois de agir, diga em uma frase o que mudou. Categorias existentes: \(categories). \
            A categoria Tarefas tem itens marcáveis e pode ser concluída.
            """)
        session.prewarm()
        return session
    }

    func prepare() {
        if session == nil, Assistant.unavailable == nil { session = makeSession() }
    }

    // MARK: Voz

    func listen() async {
        guard !listening, !transcribing, !busy, let book, book.recordingID == nil else { return }
        speaker.stopSpeaking(at: .immediate)
        book.player.stop()
        guard await AVAudioApplication.requestRecordPermission() else {
            messages.append(Message(kind: .problem, text: "Permita o microfone em Ajustes › Nota para falar com o assistente."))
            return
        }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("assistente-\(newID())", isDirectory: true)
        let input = Recorder()
        do {
            try input.start(in: folder) { }
            recorder = input
            voiceFolder = folder
            listeningSince = Date()
            listening = true
        } catch {
            try? FileManager.default.removeItem(at: folder)
            messages.append(Message(kind: .problem, text: (error as? Notice)?.message ?? "Não foi possível usar o microfone."))
        }
    }

    /// Para de ouvir; com send, transcreve no aparelho e envia o pedido.
    func finishListening(send: Bool) {
        guard listening, let recorder, let folder = voiceFolder else { return }
        recorder.stop()
        self.recorder = nil
        voiceFolder = nil
        listening = false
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
                let text = try await LocalSpeech.transcribe(folder).text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else {
                    messages.append(Message(kind: .problem, text: "Não ouvi nada. Tente de novo."))
                    return
                }
                replyAloud = true
                self.send(text)
            } catch {
                messages.append(Message(kind: .problem, text: (error as? Notice)?.message ?? "Não consegui transcrever o pedido."))
            }
        }
    }

    private func speak(_ text: String) {
        guard replyAloud else { return }
        replyAloud = false
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .spokenAudio, options: .duckOthers)
        let utterance = AVSpeechUtterance(string: text)
        utterance.voice = AVSpeechSynthesisVoice(language: "pt-BR")
        speaker.speak(utterance)
    }

    func silence() { speaker.stopSpeaking(at: .immediate) }

    func reset() {
        finishListening(send: false)
        silence()
        session = nil
        messages.removeAll()
        refs.removeAll()
        ids.removeAll()
        prepare()
    }

    func send(_ text: String) {
        let prompt = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !busy else { return }
        messages.append(Message(kind: .user, text: prompt))
        busy = true
        Task {
            defer {
                busy = false
                replyAloud = false
            }
            if let reason = Assistant.unavailable {
                messages.append(Message(kind: .problem, text: reason))
                return
            }
            do {
                let session = self.session ?? makeSession()
                self.session = session
                let reply = try await session.respond(to: prompt)
                messages.append(Message(kind: .reply, text: reply.content))
                speak(reply.content)
            } catch LanguageModelSession.GenerationError.exceededContextWindowSize {
                // A memória do modelo no aparelho é curta: recomeça mantendo as referências já dadas.
                self.session = makeSession()
                do {
                    let reply = try await self.session!.respond(to: prompt)
                    messages.append(Message(kind: .reply, text: reply.content))
                    speak(reply.content)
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

    func call(arguments: Arguments) async throws -> String {
        await MainActor.run {
            guard let book = assistant.book else { return "Notas indisponíveis." }
            let category = NoteCategory(arguments.categoria)
            let pool = book.notes.values.filter { !$0.isTrashed && (category == nil || $0.category == category) }
            let hits = SearchIndex(Array(pool)).search(arguments.consulta)
            let found = hits.compactMap { book.notes[$0.id] }.map(assistant.describe)
            return found.isEmpty ? "Nenhuma nota encontrada para “\(arguments.consulta)”." : found.joined(separator: "\n")
        }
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
    let description = "Põe notas numa categoria, criando-a se não existir. Use \"nenhuma\" para tirar a categoria."

    @Generable
    struct Arguments {
        @Guide(description: "Referências das notas, como n1")
        var notas: [String]
        @Guide(description: "Nome da categoria")
        var categoria: String
    }

    func call(arguments: Arguments) async throws -> String {
        await MainActor.run {
            guard let book = assistant.book else { return "Notas indisponíveis." }
            let none = NoteCategory.fold(arguments.categoria) == "nenhuma"
            let category = none ? nil : NoteCategory(arguments.categoria)
            guard none || category != nil else { return "Nome de categoria inválido." }
            if let category, !book.categories.contains(category) { book.createCategory(category.rawValue) }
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
    @State private var draft = ""
    @FocusState private var focused: Bool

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
        .onAppear {
            assistant.prepare()
            focused = Assistant.unavailable == nil
        }
        .onDisappear {
            assistant.finishListening(send: false)
            assistant.silence()
        }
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
            Button {
                if let id = message.noteID { open(id) }
            } label: {
                Label(message.text, systemImage: "checkmark")
                    .font(.footnote.weight(.medium))
                    .foregroundStyle(.green)
                    .multilineTextAlignment(.leading)
                    .padding(.leading, 6)
            }
            .buttonStyle(.plain)
            .disabled(message.noteID == nil)
        case .problem:
            Text(message.text)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.leading, 6)
        }
    }

    private var typing: Bool { !draft.trimmingCharacters(in: .whitespaces).isEmpty }

    private var composer: some View {
        HStack(alignment: .bottom, spacing: 10) {
            Button {
                if assistant.listening { assistant.finishListening(send: false) }
                else { focused = false; close() }
            } label: {
                Image(systemName: "xmark").font(.title3.weight(.semibold)).frame(width: 50, height: 50)
            }
            .buttonStyle(.glass)
            .buttonBorderShape(.circle)
            .foregroundStyle(.primary)
            .accessibilityLabel(assistant.listening ? "Cancelar gravação" : "Fechar assistente")
            Group {
                if assistant.listening {
                    HStack(spacing: 8) {
                        Image(systemName: "waveform").symbolEffect(.variableColor.iterative)
                        Text("Ouvindo…")
                        Spacer(minLength: 0)
                        Text(assistant.listeningSince, style: .timer).monospacedDigit()
                    }
                    .foregroundStyle(.red)
                } else {
                    TextField("Peça algo", text: $draft, axis: .vertical)
                        .lineLimit(1...4)
                        .focused($focused)
                        .submitLabel(.send)
                        .onSubmit(send)
                }
            }
            .padding(.horizontal, 16)
            .frame(minHeight: 50)
            .glassEffect(.regular.interactive(), in: .rect(cornerRadius: 25))
            Button {
                if assistant.listening { assistant.finishListening(send: true) }
                else if typing { send() }
                else {
                    focused = false
                    Task { await assistant.listen() }
                }
            } label: {
                Image(systemName: assistant.listening ? "stop.fill" : (typing ? "arrow.up" : "mic.fill"))
                    .font(.title2.weight(.semibold))
                    .contentTransition(.symbolEffect(.replace))
                    .frame(width: 58, height: 58)
            }
            .buttonStyle(.glassProminent)
            .buttonBorderShape(.circle)
            .tint(assistant.listening ? .red : .accentColor)
            .disabled(assistant.busy || assistant.transcribing || Assistant.unavailable != nil)
            .sensoryFeedback(.impact(weight: .medium), trigger: assistant.listening)
            .accessibilityLabel(assistant.listening ? "Parar e enviar" : (typing ? "Enviar" : "Falar com o assistente"))
        }
        .animation(.snappy, value: assistant.listening)
        .animation(.snappy, value: typing)
    }

    private func send() {
        let text = draft
        draft = ""
        assistant.send(text)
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
