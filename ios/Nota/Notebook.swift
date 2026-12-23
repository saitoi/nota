import AVFoundation
import Combine
import Foundation
import Network
import UIKit

@MainActor
final class Notebook: ObservableObject {
    @Published private(set) var ledger: Ledger?
    @Published private(set) var recordingID: String?
    @Published private(set) var started = Date()
    @Published private(set) var requestingMic = false
    @Published private(set) var reviewing = Set<String>()
    @Published private(set) var summarizing = Set<String>()
    @Published private(set) var summaryIssues = [String: String]()
    @Published private(set) var reviewIssues = [String: String]()
    @Published private(set) var syncing = false
    @Published private(set) var syncIssue: String?
    @Published var alert: String?
    /// Busca (FTS5 na memória, mais o assunto no modo híbrido); o índice só recebe o que mudou.
    private let finder = NoteFinder()

    func findWords(_ query: String) -> [NoteFinder.Hit] {
        finder.update(notes.values)
        return finder.words(query, all: true)
    }

    func findRelated(_ query: String, excluding: Set<String>) async -> [NoteFinder.Hit] {
        finder.update(notes.values)
        return await finder.related(query, excluding: excluding)
    }

    func find(_ query: String, limit: Int = 8) async -> [NoteFinder.Hit] {
        finder.update(notes.values)
        return await finder.find(query, limit: limit)
    }
    /// Aviso breve que some sozinho; pode trazer um botão Desfazer.
    struct Toast: Equatable {
        let id = UUID()
        let text: String
        var undo: (@MainActor () -> Void)?
        static func == (lhs: Toast, rhs: Toast) -> Bool { lhs.id == rhs.id }
    }
    @Published private(set) var toast: Toast?
    private var toastTask: Task<Void, Never>?
    /// Dados de cada nota para a lista, recalculados só quando a nota muda.
    private var digests = [String: NoteDigest]()
    private var flushTask: Task<Void, Never>?
    private var lastSync: Date?
    @Published var permissionDenied = false
    /// A gravação em curso acrescenta fala a uma nota existente.
    @Published private(set) var appending = false
    /// Notas com acréscimo por voz sendo transcrito.
    @Published private(set) var adding = Set<String>()
    let player = Playback()
    private var classifying = false

    private let network = NWPathMonitor()
    private var recorder: Recorder?
    private var active = false
    private var debounce: Task<Void, Never>?
    private var syncTask: Task<Void, Never>?
    private var syncAgain = false
    private var backgroundID = UIBackgroundTaskIdentifier.invalid

    var notes: [String: Note] { ledger?.notes ?? [:] }
    var settings: Preferences { ledger?.settings ?? Preferences() }

    init() {
        open()
        network.pathUpdateHandler = { [weak self] path in
            if path.status == .satisfied {
                Task { @MainActor [weak self] in self?.scheduleSync() }
            }
        }
        network.start(queue: DispatchQueue(label: "nota.conectividade"))
    }

    func open() {
        do {
            let base = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                                   appropriateFor: nil, create: true)
            let testing = ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil ||
                ProcessInfo.processInfo.environment["NOTA_TESTING"] == "1"
            let root = testing ? FileManager.default.temporaryDirectory.appendingPathComponent(newID()) :
                base.appendingPathComponent("Nota", isDirectory: true)
            let database = try Ledger(root: root)
            let retry = try database.recover()
            #if DEBUG
            if testing, ProcessInfo.processInfo.environment["NOTA_TEST_SEED"] == "1" {
                let examples = [("Horta na varanda", "Manjericão e alecrim perto da janela; a pimenteira pede um vaso maior.", 0, 9),
                                ("Reunião fictícia", "", 0, 12),
                                ("Artigo sobre sono", "Dormir no mesmo horário pesa mais do que dormir muito num dia só.", 0, 17),
                                ("Planejar a semana", "Estudar de manhã, exercícios à tarde e a sexta livre para revisar.", 1, 18),
                                ("História do farol", "O faroleiro mora sozinho, até a noite em que a luz se apaga.", 1, 10),
                                ("Receita de pão", "Deixar a massa descansar a noite toda na geladeira.", 3, 15)]
                let calendar = Calendar.current
                for (title, text, daysAgo, hour) in examples {
                    let identifier = try database.create().id
                    try database.update(identifier) {
                        $0.title = title
                        $0.body = title == "Reunião fictícia"
                            ? SummarizedBody(summary: "- Decidir a pauta até sexta\n- Confirmar a sala com a **Ana**\n- [ ] Enviar o convite\n- [x] Reservar o horário",
                                             transcript: "Transcrição fictícia completa da reunião, com detalhes da pauta.").markdown
                            : text
                        // Um trecho vazio basta para a nota mostrar o botão de ouvir.
                        if title == "Reunião fictícia" { $0.voice = Voice(state: .ready) }
                        $0.changed()
                        if let day = calendar.date(byAdding: .day, value: -daysAgo, to: Date()),
                           let timestamp = calendar.date(bySettingHour: hour, minute: 25, second: 0, of: day) {
                            $0.modified = timestamp
                            $0.created = timestamp
                        }
                    }
                    if title == "Reunião fictícia" {
                        let folder = database.audioDirectory(identifier)
                        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                        try Data().write(to: folder.appendingPathComponent("parte-0001.caf"))
                    }
                }
            }
            #endif
            ledger = database
            for id in retry { transcribe(id) }
        } catch {
            alert = (error as? Notice)?.message ?? "Não foi possível abrir suas notas. Desbloqueie o iPhone e confira o espaço livre."
        }
    }

    @discardableResult
    func perform(_ action: (Ledger) throws -> Void) -> Bool {
        guard let ledger else { return false }
        do {
            try action(ledger)
            objectWillChange.send()
            return true
        } catch {
            alert = (error as? Notice)?.message ?? Notice.storage.message
            return false
        }
    }

    func show(_ message: String, undo: (@MainActor () -> Void)? = nil) {
        toastTask?.cancel()
        toast = Toast(text: message, undo: undo)
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(undo == nil ? 2.5 : 5))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    func dismissToast() {
        toastTask?.cancel()
        toast = nil
    }

    func digest(_ note: Note) -> NoteDigest {
        let stamp = NoteDigest.Stamp(note)
        if let cached = digests[note.id], cached.stamp == stamp { return cached }
        let fresh = NoteDigest(note, stamp: stamp)
        digests[note.id] = fresh
        return fresh
    }

    /// Move notas para Excluídas (recuperáveis) numa única gravação. Devolve como desfazer.
    @discardableResult
    func trash(_ ids: [String]) -> (@MainActor () -> Void)? {
        let chosen = ids.filter { recordingID != $0 && notes[$0]?.deleted == false }
        guard !chosen.isEmpty, perform({ db in
            try db.updateAll(chosen) { note in
                note.deleted = true
                note.changed()
            }
        }) else { return nil }
        scheduleSync()
        return { [weak self] in self?.restore(chosen) }
    }

    func restore(_ ids: [String]) {
        let chosen = ids.filter { notes[$0]?.deleted == true }
        guard !chosen.isEmpty, perform({ db in
            try db.updateAll(chosen) { note in
                note.deleted = false
                note.changed()
            }
        }) else { return }
        scheduleSync()
    }

    /// Exclusão pela interface: um aviso com Desfazer em vez de pedir confirmação.
    func trashOffering(_ ids: [String]) {
        guard let undo = trash(ids) else { return }
        let count = ids.count
        show(count == 1 ? "Movida para Excluídas" : "\(count) notas movidas para Excluídas", undo: undo)
    }

    /// Junta notas numa nova, com todo o texto, na ordem dada. As originais vão para Excluídas com o
    /// áudio e as imagens; desfazer devolve as originais e tira a nova. Com notas de voz resumidas, a nova
    /// guarda resumos e transcrições lado a lado e um resumo único é refeito no aparelho.
    func merge(_ ids: [String], title: String) -> (id: String, undo: @MainActor () -> Void)? {
        let sources = ids.compactMap { notes[$0] }.filter { !$0.isTrashed }
        guard sources.count >= 2, let id = newText() else { return nil }
        func section(_ note: Note, _ text: String) -> String {
            "### " + note.heading + "\n\n" + text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        let summarized = sources.contains { SummarizedBody($0.body) != nil }
        let content: String
        if summarized {
            let summary = sources.map { section($0, SummarizedBody($0.body)?.summary ?? $0.content) }
            let transcript = sources.map { section($0, $0.summarySource) }
            content = SummarizedBody(summary: summary.joined(separator: "\n\n"),
                                     transcript: transcript.joined(separator: "\n\n")).markdown
        } else {
            content = sources.map { section($0, $0.content) }.joined(separator: "\n\n")
        }
        let name = title.trimmingCharacters(in: .whitespacesAndNewlines)
        edit(id) { note in
            note.title = name.isEmpty ? sources[0].heading : name
            note.body = content
        }
        let kinds = Set(sources.map(\.category))
        if kinds.count == 1, let kind = sources[0].category { setCategory(kind, of: id) }
        let restore = trash(sources.map(\.id))
        if summarized { summarize(id) }
        return (id, { [weak self] in
            _ = self?.trash([id])
            restore?()
        })
    }

    func newText() -> String? {
        var id: String?
        perform { id = try $0.create().id }
        return id
    }

    @discardableResult
    func edit(_ id: String, archive: Bool = true, _ change: (inout Note) throws -> Void) -> Bool {
        let success = perform { db in
            try db.update(id, archiveOld: archive) { note in
                try change(&note)
                note.changed()
            }
        }
        if success, notes[id]?.hasChanges == true { scheduleSync() }
        return success
    }

    /// Digitação: a primeira mudança guarda a versão anterior no histórico; as seguintes ficam na memória
    /// e vão ao disco juntas, meio segundo depois da última tecla (ou ao sair do app).
    func setField(_ field: WritableKeyPath<Note, String>, in id: String, to value: String, archive: Bool) {
        guard let note = notes[id], !note.deleted, note[keyPath: field] != value else { return }
        if archive {
            flush()
            edit(id, archive: true) { $0[keyPath: field] = value }
            return
        }
        guard perform({ db in
            try db.stage(id) { note in
                note[keyPath: field] = value
                note.changed()
            }
        }) else { return }
        flushTask?.cancel()
        flushTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(500))
            guard !Task.isCancelled else { return }
            self?.flush()
        }
    }

    func flush() {
        flushTask?.cancel()
        flushTask = nil
        guard let ledger, !ledger.staged.isEmpty else { return }
        if perform({ try $0.flush() }) { scheduleSync() }
    }

    func configure(origin: String, token: String, enabled: Bool, review: Bool) -> Bool {
        guard !syncing else { return false }
        let success = perform { db in
            let address = origin.isEmpty && !enabled ? "" : try SyncAPI.validate(origin)
            guard db.settings.origin.isEmpty || db.settings.origin == address else {
                throw Notice("Este iPhone já está ligado a outro servidor.")
            }
            let secret = token.trimmingCharacters(in: .whitespacesAndNewlines)
            if !secret.isEmpty {
                guard !address.isEmpty else { throw Notice("Informe o endereço do servidor.") }
                try TokenVault.store(secret, origin: address)
            }
            if enabled { _ = try TokenVault.read(address) }
            try db.configure {
                $0.origin = address
                $0.enabled = enabled
                $0.automaticReview = review
            }
        }
        if success {
            syncIssue = nil
            if enabled { sync() }
        }
        return success
    }

    func setReview(_ value: Bool) {
        perform { db in try db.configure { $0.automaticReview = value } }
    }

    /// Liga ou desliga a sincronização com o servidor já conectado.
    func setSyncing(_ on: Bool) {
        _ = configure(origin: settings.origin, token: "", enabled: on, review: settings.automaticReview)
    }

    func setSendMedia(_ value: Bool) {
        perform { db in try db.configure { $0.sendMedia = value } }
        if value { sync() }
    }

    func forgetToken() {
        guard !syncing else { return }
        perform { db in
            try db.configure { $0.enabled = false }
            try TokenVault.forget(db.settings.origin)
        }
    }

    func foreground() {
        active = true
        #if DEBUG
        provision()
        #endif
        convertExistingTasks()
        // Voltar ao app logo depois de uma sincronização (Central de Controle, um alerta) não repete o trabalho.
        if lastSync.map({ Date().timeIntervalSince($0) > 60 }) ?? true { sync() }
        classifyPending()
    }

    /// Notas sem categoria ou sem linha-resumo ganham as duas, uma de cada vez, no aparelho.
    func classifyPending() {
        guard !classifying, Reviewer.unavailable == nil else { return }
        let waiting = notes.values.filter { note in
            !note.deleted && note.conflict == nil && note.voice?.state != .processing &&
                note.voice?.state != .recording && recordingID != note.id &&
                (note.meta.category == nil || note.meta.line == nil) &&
                !note.summarySource.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
                !summarizing.contains(note.id)
        }.sorted { $0.modified > $1.modified }
        guard !waiting.isEmpty else { return }
        classifying = true
        Task {
            defer { classifying = false }
            for note in waiting {
                guard active else { return }
                guard let meta = try? await Summarizer.classify(note.summarySource) else { continue }
                guard let current = notes[note.id], current.version == note.version else { continue }
                edit(note.id, archive: false) { value in
                    value.set { existing in
                        existing.category = existing.category ?? meta.category
                        existing.line = existing.line ?? meta.line
                    }
                    if value.category == .tarefa { value.convertToTasks() }
                }
            }
        }
    }

    func setCategory(_ category: NoteCategory?, of id: String) {
        guard notes[id]?.category != category else { return }
        edit(id) { note in
            note.set { $0.category = category?.rawValue }
            if category == .tarefa { note.convertToTasks() }
        }
    }

    /// Categorias padrão, as usadas em alguma nota e as criadas aqui, em ordem alfabética depois das padrão.
    var categories: [NoteCategory] {
        var found = Set<NoteCategory>()
        for note in notes.values where !note.isTrashed { if let category = digest(note).category { found.insert(category) } }
        for name in settings.categories ?? [] { if let category = NoteCategory(name) { found.insert(category) } }
        let custom = found.subtracting(NoteCategory.builtIn)
            .sorted { $0.label.localizedStandardCompare($1.label) == .orderedAscending }
        return NoteCategory.builtIn + custom
    }

    @discardableResult
    func createCategory(_ name: String) -> NoteCategory? {
        guard let category = NoteCategory(name) else {
            alert = "Use até 40 caracteres, sem “:” nem “#”."
            return nil
        }
        if !categories.contains(category) {
            perform { db in try db.configure { $0.categories = ($0.categories ?? []) + [category.rawValue] } }
        }
        return categories.first { $0 == category } ?? category
    }

    /// Apaga categorias criadas pelo usuário: as notas continuam, só ficam sem categoria.
    /// As padrão (Tarefas, Registros) não são apagadas. Devolve quantas notas mudaram e como desfazer.
    @discardableResult
    func deleteCategories(_ list: [NoteCategory]) -> (count: Int, undo: (@MainActor () -> Void)?) {
        let doomed = Set(list).subtracting(NoteCategory.builtIn)
        guard !doomed.isEmpty else { return (0, nil) }
        var previous = [String: String]()
        for note in notes.values {
            if let category = note.category, doomed.contains(category) { previous[note.id] = note.meta.category }
        }
        let names = (settings.categories ?? []).filter { NoteCategory($0).map(doomed.contains) ?? false }
        perform { db in
            try db.updateAll(Array(previous.keys)) { note in
                note.set { $0.category = nil }
                note.changed()
            }
            try db.configure { settings in
                settings.categories = settings.categories?.filter { name in
                    NoteCategory(name).map { !doomed.contains($0) } ?? false
                }
            }
        }
        if !previous.isEmpty { scheduleSync() }
        let undo: @MainActor () -> Void = { [weak self] in
            guard let self else { return }
            self.perform { db in
                try db.updateAll(Array(previous.keys)) { note in
                    let old = previous[note.id]
                    note.set { $0.category = old }
                    note.changed()
                }
                try db.configure { $0.categories = ($0.categories ?? []) + names }
            }
            self.scheduleSync()
        }
        return (previous.count, undo)
    }

    /// Pedindo o nome de uma categoria nova.
    @Published var naming = false
    /// Notas que vão trocar de categoria (abre a lista de categorias).
    @Published var categorizing: CategoryChoice?

    func setCompleted(_ done: Bool, of id: String) {
        guard let note = notes[id], note.isCompleted != done, !note.deleted else { return }
        edit(id) { $0.complete(done) }
    }

    func toggleTask(_ id: String, line: Int, inTranscript: Bool) {
        guard let note = notes[id], !note.deleted else { return }
        edit(id, archive: false) { $0.toggleTask(line: line, inTranscript: inTranscript) }
    }

    /// Apaga um item do checklist e oferece desfazer.
    func deleteTask(_ id: String, line: Int, inTranscript: Bool) {
        guard let before = notes[id], !before.deleted else { return }
        edit(id) { $0.deleteTask(line: line, inTranscript: inTranscript) }
        guard let after = notes[id]?.body, after != before.body else { return }
        show("Item apagado.") { [weak self] in
            guard let self else { return }
            // Se a nota mudou nesse meio-tempo, não sobrescreve: a versão anterior está no histórico.
            guard notes[id]?.body == after else { return show("A nota mudou. O item está em Versões anteriores.") }
            edit(id) { $0.body = before.body }
        }
    }

    /// Uma vez por aparelho: notas de tarefa já existentes ganham caixas de marcar nos itens.
    private func convertExistingTasks() {
        guard settings.tasksConverted != true else { return }
        for note in notes.values where note.category == .tarefa && !note.deleted && note.conflict == nil {
            var copy = note
            copy.convertToTasks()
            if copy.body != note.body { edit(note.id) { $0.convertToTasks() } }
        }
        perform { db in try db.configure { $0.tasksConverted = true } }
    }

    #if DEBUG
    /// Só em builds de desenvolvimento: lê uma configuração de sincronização deixada no contêiner do app
    /// pelo Mac (`devicectl device copy to`), guarda o token nas Chaves e apaga o arquivo na hora.
    /// Assim o token vai direto do servidor para o iPhone, sem passar pela tela nem pela área de transferência.
    private func provision() {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("nota-sync-setup.json")
        guard let data = try? Data(contentsOf: file) else { return }
        try? FileManager.default.removeItem(at: file)
        struct Setup: Decodable { let origin: String; let token: String }
        guard let setup = try? JSONDecoder().decode(Setup.self, from: data) else {
            show("A configuração de sincronização recebida é inválida.")
            return
        }
        if configure(origin: setup.origin, token: setup.token, enabled: true, review: settings.automaticReview) {
            show("Sincronização configurada.")
        }
    }
    #endif

    func background() {
        flush()
        active = false
        // Com o modo de áudio em segundo plano, a gravação continua com a tela bloqueada.
        if settings.enabled, syncing || notes.values.contains(where: { $0.hasChanges }) {
            if backgroundID == .invalid {
                backgroundID = UIApplication.shared.beginBackgroundTask(withName: "Concluir sincronização") { [weak self] in
                    Task { @MainActor [weak self] in
                        self?.syncTask?.cancel()
                        self?.endBackground()
                    }
                }
            }
            if !syncing { sync() }
        }
    }

    private func endBackground() {
        if backgroundID != .invalid {
            UIApplication.shared.endBackgroundTask(backgroundID)
            backgroundID = .invalid
        }
    }

    func scheduleSync() {
        guard settings.enabled, active else { return }
        debounce?.cancel()
        debounce = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, let self, self.active else { return }
            self.sync()
        }
    }

    func sync(manual: Bool = false) {
        guard let ledger, settings.enabled else { return }
        if syncing { syncAgain = true; return }
        syncing = true
        syncIssue = nil
        syncTask = Task {
            defer {
                syncing = false
                syncTask = nil
                endBackground()
                if syncAgain { syncAgain = false; scheduleSync() }
            }
            flush()
            do {
                try await Synchronizer.run(ledger) { self.objectWillChange.send() }
                lastSync = Date()
                if notes.values.contains(where: { $0.hasChanges }) { syncAgain = true }
                if manual {
                    let conflicts = notes.values.filter { $0.conflict != nil }.count
                    show(conflicts == 0 ? "Sincronizado" : "Sincronizado · \(conflicts) conflito\(conflicts == 1 ? "" : "s") para comparar")
                }
            } catch {
                syncIssue = (error as? Notice)?.message ?? "Não foi possível sincronizar. As alterações continuam no aparelho."
                if manual { alert = syncIssue }
            }
        }
    }

    func resolve(_ id: String, remote: RemoteNote, acceptRemote: Bool, merged: String? = nil) -> Bool {
        let success = perform { db in
            try db.update(id, archiveOld: true) { note in
                try note.resolve(usingRemote: acceptRemote, expected: remote, merged: merged)
            }
        }
        if success { scheduleSync() }
        return success
    }

    func begin(appendingTo target: String? = nil) async {
        guard !requestingMic, recordingID == nil, let ledger else { return }
        player.stop()
        requestingMic = true
        defer { requestingMic = false }
        guard await AVAudioApplication.requestRecordPermission() else { permissionDenied = true; return }
        guard active, UIApplication.shared.applicationState != .background else { return }
        do {
            let space = try ledger.root.resourceValues(forKeys: [.volumeAvailableCapacityKey])
            if let bytes = space.volumeAvailableCapacity, bytes < 8_000_000 { throw Notice.storage }
            if let target {
                guard let note = notes[target], !note.deleted, note.voice?.state != .processing,
                      note.voice?.state != .recording, !adding.contains(target) else { return }
                // Sobras de um acréscimo interrompido entram na gravação principal antes do novo.
                try Clips.merge(from: ledger.additionDirectory(target), into: ledger.audioDirectory(target))
                let input = Recorder()
                try input.start(in: ledger.additionDirectory(target)) { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self, self.recordingID == target else { return }
                        self.stop(interruption: "Não foi possível continuar gravando.")
                    }
                }
                recorder = input
                started = Date()
                appending = true
                recordingID = target
                return
            }
            let note = try ledger.create(voice: true)
            let input = Recorder()
            do {
                try input.start(in: ledger.audioDirectory(note.id)) { [weak self] in
                    Task { @MainActor [weak self] in
                        guard let self, self.recordingID == note.id else { return }
                        self.stop(interruption: "Não foi possível continuar gravando. Confira o espaço livre e os trechos salvos.")
                    }
                }
                recorder = input
                started = Date()
                recordingID = note.id
            } catch {
                try ledger.update(note.id) {
                    $0.voice?.state = .failed
                    $0.voice?.issue = "O microfone não pôde iniciar. Use o teclado ou faça outra gravação."
                }
                throw error
            }
        } catch {
            alert = (error as? Notice)?.message ?? "Não foi possível iniciar o microfone. Verifique o aparelho e tente de novo."
        }
    }

    func checkRecording() {
        if recordingID != nil && recorder?.isRunning != true {
            stop(interruption: "O microfone foi interrompido. Confira os trechos salvos.")
        }
    }

    func stop(cancel: Bool = false, interruption: String? = nil) {
        guard let id = recordingID else { return }
        recorder?.stop()
        recorder = nil
        recordingID = nil
        if appending {
            appending = false
            guard let ledger else { return }
            if cancel {
                try? FileManager.default.removeItem(at: ledger.additionDirectory(id))
            } else {
                if let interruption { show(interruption + " Transcrevendo o que foi gravado.") }
                transcribeAddition(id)
            }
            return
        }
        if cancel {
            perform { db in
                try db.update(id) {
                    $0.voice?.state = .interrupted
                    $0.voice?.issue = "Gravação cancelada. Você pode tentar transcrever os trechos salvos."
                    $0.deleted = true
                    $0.changed()
                }
            }
            show("Gravação movida para Excluídas.")
        } else {
            // Uma interrupção (ligação, fone desconectado) encerra a captura, mas o que foi
            // gravado até ali continua válido: transcreve em vez de exigir um toque extra.
            if let interruption { show(interruption + " Transcrevendo o que foi gravado.") }
            transcribe(id)
        }
    }

    func transcribe(_ id: String) {
        guard let ledger, let before = notes[id], let voice = before.voice,
              voice.original == nil, voice.state != .processing, voice.state != .removed,
              recordingID != id else { return }
        guard perform({ db in
            try db.update(id) {
                $0.voice?.state = .processing
                $0.voice?.issue = nil
                let attempts = $0.voice?.attempts ?? 0
                $0.voice?.attempts = attempts + 1
            }
        }) else { return }
        let grant = BackgroundGrant("Transcrever nota")
        Task {
            defer { grant.end() }
            do {
                let transcription = try await LocalSpeech.transcribe(ledger.audioDirectory(id))
                try ledger.update(id) { note in
                    note.record(transcription.text, startingAt: before.version)
                    if transcription.damaged {
                        note.voice?.issue = "Transcrição parcial. Há trechos ilegíveis. Confira a gravação."
                    }
                }
                objectWillChange.send()
                if !transcription.damaged, notes[id]?.body == transcription.text { summarize(id) }
                if settings.automaticReview, let current = notes[id], !current.deleted,
                   current.body == transcription.text, !transcription.damaged {
                    review(id)
                }
            } catch {
                if (error as? Notice)?.noSpeech == true, let note = notes[id], note.isEmpty {
                    // Nada foi dito: a nota vazia e o áudio somem em silêncio.
                    perform { try $0.discard(id) }
                    return
                }
                let message = (error as? Notice)?.message ?? "Não foi possível transcrever localmente. Confira o áudio, os recursos de idioma e o espaço livre."
                perform { db in
                    try db.update(id) {
                        $0.voice?.state = .failed
                        $0.voice?.issue = message
                    }
                }
            }
        }
    }

    /// Transcreve só o acréscimo, soma o texto ao fim da transcrição e reorganiza o resumo com ele.
    /// Se a reorganização perderia algo, os itens novos entram ao fim do resumo.
    func transcribeAddition(_ id: String) {
        guard let ledger, notes[id] != nil, !adding.contains(id) else { return }
        let folder = ledger.additionDirectory(id)
        adding.insert(id)
        let grant = BackgroundGrant("Acrescentar à nota")
        Task {
            defer {
                adding.remove(id)
                grant.end()
            }
            do {
                let transcription = try await LocalSpeech.transcribe(folder)
                try Clips.merge(from: folder, into: ledger.audioDirectory(id))
                let summarized = notes[id].flatMap { SummarizedBody($0.body) }
                edit(id) { note in
                    if note.voice == nil { note.voice = Voice(state: .ready, confirmed: true) }
                    note.append(transcript: transcription.text)
                }
                show("Acrescentado à nota.")
                if let summarized {
                    let old = summarized.summary
                    let items = (try? await Summarizer.addition(transcription.text, current: old)) ?? ""
                    if !items.isEmpty,
                       let new = try? await Summarizer.reorganize(old, adding: transcription.text, items: items), new != old,
                       notes[id].flatMap({ SummarizedBody($0.body) })?.summary == old {
                        // Título e linha só passam pelo modelo quando o resumo novo os desmente.
                        var headline: (old: Headline, new: Headline)?
                        if let before = notes[id]?.headline,
                           [before.title, before.line ?? ""].contains(where: { SummaryCheck.isStale($0, before: old, after: new) }),
                           let after = try? await Summarizer.headline(before, before: old, after: new, transcript: transcription.text) {
                            headline = (before, after)
                        }
                        if notes[id].flatMap({ SummarizedBody($0.body) })?.summary == old {
                            replaceSummary(of: id, old, with: new, headline: headline, message: "Resumo reorganizado.")
                        } else {
                            edit(id, archive: false) { $0.append(summary: items) }
                        }
                    } else if !items.isEmpty {
                        edit(id, archive: false) { $0.append(summary: items) }
                    }
                } else {
                    summarize(id)
                }
            } catch {
                if (error as? Notice)?.noSpeech == true {
                    try? FileManager.default.removeItem(at: folder)
                    return
                }
                // O áudio fica guardado junto da nota; o texto existente não muda.
                try? Clips.merge(from: folder, into: ledger.audioDirectory(id))
                show((error as? Notice)?.message ?? "Não foi possível transcrever o acréscimo. O áudio foi guardado.")
            }
        }
    }

    /// Guarda a imagem em JPEG na pasta da nota e insere a referência Markdown no fim do texto exibido.
    func addImage(_ data: Data, to id: String, inTranscript: Bool) {
        guard let ledger, let note = notes[id], !note.deleted else { return }
        do {
            guard let image = UIImage(data: data) else { throw Notice("Imagem ilegível.") }
            let longest = max(image.size.width, image.size.height)
            let scale = longest > 2048 ? 2048 / longest : 1
            let size = CGSize(width: image.size.width * scale, height: image.size.height * scale)
            let format = UIGraphicsImageRendererFormat.default()
            format.scale = 1
            let resized = UIGraphicsImageRenderer(size: size, format: format).image { _ in
                image.draw(in: CGRect(origin: .zero, size: size))
            }
            guard let jpeg = resized.jpegData(compressionQuality: 0.82) else { throw Notice("Imagem ilegível.") }
            let folder = ledger.imagesDirectory(id)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.protectionKey: FileProtectionType.complete])
            let name = String(newID().prefix(8)) + ".jpg"
            try jpeg.write(to: folder.appendingPathComponent(name), options: [.atomic, .completeFileProtection])
            let reference = "![](imagens/\(name))"
            edit(id) { note in
                if var parts = SummarizedBody(note.body) {
                    if inTranscript { parts.transcript += "\n\n" + reference }
                    else { parts.summary += "\n\n" + reference }
                    note.body = parts.markdown
                } else {
                    let current = note.content.trimmingCharacters(in: .whitespacesAndNewlines)
                    note.body = note.meta.join(current.isEmpty ? reference : current + "\n\n" + reference)
                }
            }
        } catch {
            alert = (error as? Notice)?.message ?? "Não foi possível guardar a imagem."
        }
    }

    func review(_ id: String) {
        guard let note = notes[id], !note.content.isEmpty, note.review == nil, !reviewing.contains(id) else { return }
        reviewing.insert(id)
        reviewIssues[id] = nil
        Task {
            defer { reviewing.remove(id) }
            do {
                let revised = try await Reviewer.suggest(note.content)
                if revised == note.content {
                    reviewIssues[id] = "O revisor não sugeriu mudanças."
                } else {
                    perform { db in
                        try db.update(id) { current in
                            current.review = Review(source: note.content, version: note.version, suggestion: revised)
                        }
                    }
                }
            } catch {
                reviewIssues[id] = (error as? Notice)?.message ?? "A revisão local não terminou. O texto está preservado."
            }
        }
    }

    /// Troca o resumo, com o título e a linha da lista, e oferece desfazer; a versão anterior também fica no
    /// histórico. O título só muda se ainda for o que o modelo leu.
    private func replaceSummary(of id: String, _ old: String, with new: String, headline: (old: Headline, new: Headline)? = nil, message: String) {
        edit(id) { note in
            guard note.replace(summary: old, with: new) else { return }
            if let headline, note.headline == headline.old { note.headline = headline.new }
        }
        guard let note = notes[id], let applied = SummarizedBody(note.body)?.summary else { return }
        let current = note.headline
        show(message) { [weak self] in
            self?.edit(id) { note in
                guard note.replace(summary: applied, with: old) else { return }
                if let headline, note.headline == current { note.headline = headline.old }
            }
        }
    }

    /// Corrige a escrita do resumo e confere se ele bate com a transcrição. O pedido, opcional, diz o que mudar.
    func reviseSummary(_ id: String, request: String = "") {
        guard let note = notes[id], !note.deleted, let parts = SummarizedBody(note.body),
              !reviewing.contains(id) else { return }
        reviewing.insert(id)
        reviewIssues[id] = nil
        let grant = BackgroundGrant("Revisar resumo")
        Task {
            defer {
                reviewing.remove(id)
                grant.end()
            }
            do {
                let (new, attended) = try await Summarizer.revise(parts.summary, transcript: parts.transcript, request: request)
                let before = note.headline
                // Sem o título, a revisão do resumo ainda vale.
                let after = (try? await Summarizer.headline(before, before: parts.summary, after: new,
                                                            transcript: parts.transcript, request: request)) ?? before
                if !attended, after == before {
                    reviewIssues[id] = "Não consegui aplicar o seu comentário. Tente dizer qual item mudar e como ele deve ficar."
                }
                if new == parts.summary, after == before {
                    if attended { show("Resumo conferido: nada a corrigir.") }
                } else if notes[id].flatMap({ SummarizedBody($0.body) })?.summary == parts.summary {
                    replaceSummary(of: id, parts.summary, with: new, headline: (before, after),
                                   message: new == parts.summary ? "Título revisado." : after == before ? "Resumo revisado." : "Resumo e título revisados.")
                } else {
                    show("O resumo mudou durante a revisão. Revise de novo.")
                }
            } catch {
                reviewIssues[id] = (error as? Notice)?.message ?? "A revisão do resumo não terminou. Nada foi alterado."
            }
        }
    }

    func summarize(_ id: String) {
        guard let note = notes[id], !note.deleted, !note.summarySource.isEmpty,
              !summarizing.contains(id) else { return }
        summarizing.insert(id)
        summaryIssues[id] = nil
        let grant = BackgroundGrant("Resumir nota")
        Task {
            defer {
                summarizing.remove(id)
                grant.end()
            }
            do {
                let summary = try await Summarizer.suggest(note)
                perform { db in
                    try db.update(id, archiveOld: true) { current in
                        // Aplica direto se a nota não mudou; senão guarda como sugestão para conferir.
                        if (try? current.apply(summary: summary)) == nil { current.summary = summary }
                    }
                }
                if notes[id]?.summary == nil { scheduleSync() }
            } catch {
                summaryIssues[id] = (error as? Notice)?.message ?? "O resumo local não terminou. A transcrição está preservada."
            }
        }
    }

    func acceptSummary(_ id: String) {
        let success = perform { db in
            try db.update(id, archiveOld: true) { try $0.acceptSummary() }
        }
        if success { scheduleSync() }
    }

    func discardAudio(_ id: String) {
        guard let voice = notes[id]?.voice, voice.state != .processing, recordingID != id else { return }
        if player.noteID == id { player.stop() }
        perform { db in
            // Só os trechos de áudio; as imagens da nota ficam.
            let directory = db.audioDirectory(id)
            if FileManager.default.fileExists(atPath: directory.path) {
                for clip in try Clips.files(in: directory) { try FileManager.default.removeItem(at: clip) }
                try? FileManager.default.removeItem(at: db.additionDirectory(id))
            }
            try db.update(id) {
                $0.voice?.state = .removed
                $0.voice?.issue = nil
            }
        }
    }
}

/// Pede ao iOS alguns segundos extras para concluir um trabalho local se o app sair da tela.
@MainActor
final class BackgroundGrant {
    private var id = UIBackgroundTaskIdentifier.invalid

    init(_ name: String) {
        id = UIApplication.shared.beginBackgroundTask(withName: name) { [weak self] in
            MainActor.assumeIsolated { self?.end() }
        }
    }

    func end() {
        guard id != .invalid else { return }
        UIApplication.shared.endBackgroundTask(id)
        id = .invalid
    }
}

/// O que a lista precisa de cada nota, calculado uma vez por versão da nota.
struct NoteDigest {
    struct Stamp: Equatable {
        let modified: Date
        let version: Int
        let rev: Int
        let body: Int
        let title: Int
        let deleted: Bool
        let voice: Voice.State?

        init(_ note: Note) {
            modified = note.modified
            version = note.version
            rev = note.rev
            body = note.body.utf8.count
            title = note.title.utf8.count
            deleted = note.deleted
            voice = note.voice?.state
        }
    }

    let stamp: Stamp
    let date: Date
    let heading: String
    let gist: String?
    let category: NoteCategory?
    let completed: Bool
    let completable: Bool

    init(_ note: Note, stamp: Stamp) {
        self.stamp = stamp
        let meta = note.meta
        date = meta.date ?? note.created
        heading = note.heading
        gist = meta.line ?? note.preview
        category = meta.kind
        completed = meta.completed != nil
        completable = note.isCompletable
    }
}
