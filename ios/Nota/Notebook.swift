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
    /// Aviso breve, sem botão, que some sozinho.
    @Published private(set) var toast: String?
    private var toastTask: Task<Void, Never>?
    @Published var permissionDenied = false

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
                let examples = [("Ideia de teste", 0, 9), ("Reunião fictícia", 0, 12),
                                ("Ler um artigo", 0, 17), ("Planejar a semana", 1, 18),
                                ("Outra ideia fictícia", 1, 10), ("Rascunho de teste", 3, 15)]
                let calendar = Calendar.current
                for (title, daysAgo, hour) in examples {
                    let identifier = try database.create().id
                    try database.update(identifier) {
                        $0.title = title
                        $0.body = title == "Reunião fictícia"
                            ? SummarizedBody(summary: "- Decidir a pauta até sexta\n- Confirmar a sala com a **Ana**\n- [ ] Enviar o convite\n- [x] Reservar o horário",
                                             transcript: "Transcrição fictícia completa da reunião, com detalhes da pauta.").markdown
                            : "Conteúdo fictício para conferir a lista de notas."
                        $0.changed()
                        if let day = calendar.date(byAdding: .day, value: -daysAgo, to: Date()),
                           let timestamp = calendar.date(bySettingHour: hour, minute: 25, second: 0, of: day) {
                            $0.modified = timestamp
                        }
                    }
                }
            }
            #endif
            ledger = database
            for id in retry { transcribe(id) }
        } catch {
            alert = (error as? Notice)?.message ?? "Não foi possível abrir o banco local. Desbloqueie o iPhone e confira o espaço livre."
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

    func show(_ message: String) {
        toastTask?.cancel()
        toast = message
        toastTask = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2.5))
            guard !Task.isCancelled else { return }
            self?.toast = nil
        }
    }

    /// Move para Excluídas (recuperável). Usado pelo gesto de deslizar na lista.
    func trash(_ id: String) {
        guard recordingID != id, notes[id]?.deleted == false else { return }
        edit(id) { $0.deleted = true }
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

    func setField(_ field: WritableKeyPath<Note, String>, in id: String, to value: String, archive: Bool) {
        guard let note = notes[id], !note.deleted, note[keyPath: field] != value else { return }
        edit(id, archive: archive) { $0[keyPath: field] = value }
    }

    func configure(origin: String, token: String, enabled: Bool, review: Bool) -> Bool {
        guard !syncing else { return false }
        let success = perform { db in
            let address = origin.isEmpty && !enabled ? "" : try SyncAPI.validate(origin)
            guard db.settings.origin.isEmpty || db.settings.origin == address else {
                throw Notice("A origem já está vinculada a este banco. Não misture servidores.")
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

    func forgetToken() {
        guard !syncing else { return }
        perform { db in
            try db.configure { $0.enabled = false }
            try TokenVault.forget(db.settings.origin)
        }
    }

    func foreground() {
        active = true
        sync()
    }

    func background() {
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
            do {
                try await Synchronizer.run(ledger) { self.objectWillChange.send() }
                if notes.values.contains(where: { $0.hasChanges }) { syncAgain = true }
                if manual {
                    let conflicts = notes.values.filter { $0.conflict != nil }.count
                    alert = conflicts == 0 ? "Sincronização concluída." : "Sincronização concluída. Conflitos para comparar: \(conflicts)."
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

    func begin() async {
        guard !requestingMic, recordingID == nil, let ledger else { return }
        requestingMic = true
        defer { requestingMic = false }
        guard await AVAudioApplication.requestRecordPermission() else { permissionDenied = true; return }
        guard active, UIApplication.shared.applicationState != .background else { return }
        do {
            let space = try ledger.root.resourceValues(forKeys: [.volumeAvailableCapacityKey])
            if let bytes = space.volumeAvailableCapacity, bytes < 8_000_000 { throw Notice.storage }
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
                    // Nada foi dito: a nota vazia e o áudio somem, sem pedir confirmação.
                    if perform({ try $0.discard(id) }) { show(Notice.noSpeech.message) }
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

    func review(_ id: String) {
        guard let note = notes[id], !note.body.isEmpty, note.review == nil, !reviewing.contains(id) else { return }
        reviewing.insert(id)
        reviewIssues[id] = nil
        Task {
            defer { reviewing.remove(id) }
            do {
                let revised = try await Reviewer.suggest(note.body)
                if revised == note.body {
                    reviewIssues[id] = "O revisor não sugeriu mudanças."
                } else {
                    perform { db in
                        try db.update(id) { current in
                            current.review = Review(source: note.body, version: note.version, suggestion: revised)
                        }
                    }
                }
            } catch {
                reviewIssues[id] = (error as? Notice)?.message ?? "A revisão local não terminou. O texto está preservado."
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
        perform { db in
            let directory = db.audioDirectory(id)
            if FileManager.default.fileExists(atPath: directory.path) {
                try FileManager.default.removeItem(at: directory)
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
