import Foundation
import SQLite3

private final class Database {
    private let handle: OpaquePointer
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(_ file: URL) throws {
        var db: OpaquePointer?
        guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK,
              let opened = db else {
            sqlite3_close(db)
            throw Notice.storage
        }
        handle = opened
        sqlite3_busy_timeout(handle, 2500)
    }

    deinit { sqlite3_close(handle) }

    func execute(_ sql: String) throws {
        guard sqlite3_exec(handle, sql, nil, nil, nil) == SQLITE_OK else { throw Notice.storage }
    }

    func transaction(_ body: () throws -> Void) throws {
        try execute("BEGIN IMMEDIATE")
        do {
            try body()
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    func run(_ sql: String, key: String? = nil, data: Data? = nil,
             row: ((OpaquePointer) throws -> Void)? = nil) throws {
        var prepared: OpaquePointer?
        guard sqlite3_prepare_v2(handle, sql, -1, &prepared, nil) == SQLITE_OK, let statement = prepared
        else { throw Notice.storage }
        defer { sqlite3_finalize(statement) }
        if let key {
            guard sqlite3_bind_text(statement, 1, key, -1, transient) == SQLITE_OK else { throw Notice.storage }
        }
        if let data {
            let result = data.withUnsafeBytes { buffer in
                sqlite3_bind_blob(statement, 2, buffer.baseAddress, Int32(buffer.count), transient)
            }
            guard result == SQLITE_OK else { throw Notice.storage }
        }
        while true {
            switch sqlite3_step(statement) {
            case SQLITE_ROW: try row?(statement)
            case SQLITE_DONE: return
            default: throw Notice.storage
            }
        }
    }

    func read<T: Decodable>(_ sql: String, key: String? = nil) throws -> [T] {
        var result: [T] = []
        try run(sql, key: key) { statement in
            guard let bytes = sqlite3_column_blob(statement, 0) else { throw Notice.storage }
            let data = Data(bytes: bytes, count: Int(sqlite3_column_bytes(statement, 0)))
            result.append(try JSONDecoder().decode(T.self, from: data))
        }
        return result
    }

    func migrate() throws {
        try execute("PRAGMA journal_mode=WAL; PRAGMA synchronous=FULL; PRAGMA secure_delete=ON;")
        var version: Int32 = -1
        try run("PRAGMA user_version") { version = sqlite3_column_int($0, 0) }
        switch version {
        case 0:
            try transaction {
                try execute("""
                    CREATE TABLE notes (id TEXT PRIMARY KEY, data BLOB NOT NULL);
                    CREATE TABLE settings (id TEXT PRIMARY KEY, data BLOB NOT NULL);
                    CREATE TABLE history (seq INTEGER PRIMARY KEY, id TEXT NOT NULL, data BLOB NOT NULL);
                    CREATE INDEX history_note ON history(id, seq DESC);
                    PRAGMA user_version = 1;
                    """)
            }
        case 1: break
        default: throw Notice("O banco precisa de uma versão mais recente do Nota.")
        }
    }
}

final class Ledger {
    let root: URL
    private let db: Database
    private(set) var notes = [String: Note]()
    private(set) var settings = Preferences()

    init(root: URL) throws {
        var folder = root
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try folder.setResourceValues(values)
        self.root = folder
        db = try Database(folder.appendingPathComponent("nota.sqlite"))
        try db.migrate()
        let rows: [Note] = try db.read("SELECT data FROM notes")
        let prefs: [Preferences] = try db.read("SELECT data FROM settings WHERE id='main'")
        if let first = prefs.first { settings = first }
        for note in rows {
            guard UUID(uuidString: note.id) != nil, notes[note.id] == nil else { throw Notice.storage }
            notes[note.id] = note
        }
    }

    /// Pasta da nota: trechos de áudio "parte-*.caf", o acréscimo em gravação e as imagens.
    func audioDirectory(_ id: String) -> URL { root.appendingPathComponent(id, isDirectory: true) }
    /// Trechos de um acréscimo por voz, ainda não transcritos.
    func additionDirectory(_ id: String) -> URL { audioDirectory(id).appendingPathComponent("acrescimo", isDirectory: true) }
    func imagesDirectory(_ id: String) -> URL { audioDirectory(id).appendingPathComponent("imagens", isDirectory: true) }

    /// Marca capturas e transcrições interrompidas. Devolve as notas cuja transcrição
    /// pode ser retomada automaticamente (no máximo duas tentativas, para evitar repetir uma falha).
    @discardableResult
    func recover() throws -> [String] {
        var retry = [String]()
        for id in Array(notes.keys).sorted() {
            // Notas transcritas por versões antigas, que exigiam confirmação manual.
            if let voice = notes[id]?.voice, voice.state == .ready, !voice.confirmed {
                try update(id) { $0.voice?.confirmed = true; $0.changed() }
                continue
            }
            guard let voice = notes[id]?.voice, voice.state == .recording || voice.state == .processing else { continue }
            if voice.state == .processing, voice.original == nil, (voice.attempts ?? 0) < 2, notes[id]?.deleted == false {
                retry.append(id)
            }
            try update(id) { note in
                note.voice?.state = .interrupted
                note.voice?.issue = "Processo interrompido. Confira os trechos disponíveis e tente transcrever novamente."
            }
        }
        return retry
    }

    private func write(_ note: Note) throws {
        guard note.title.utf8.count <= 1024, note.body.utf8.count <= 1_048_576 else {
            throw Notice("Limite de 1.024 bytes no título ou 1 MiB no texto. Encurte o conteúdo para salvar.")
        }
        try db.run("INSERT OR REPLACE INTO notes(id, data) VALUES (?, ?)",
                   key: note.id, data: JSONEncoder().encode(note))
    }

    private func archive(_ note: Note) throws {
        try db.run("INSERT INTO history(id, data) VALUES (?, ?)",
                   key: note.id, data: JSONEncoder().encode(Snapshot(note)))
    }

    /// Remove de vez uma nota que nunca saiu do aparelho, junto com seu áudio e histórico.
    func discard(_ id: String) throws {
        guard let note = notes[id], note.rev == 0, note.sending == nil, note.pending == nil else {
            throw Notice("Esta nota já foi sincronizada. Use Excluir.")
        }
        try db.transaction {
            try db.run("DELETE FROM notes WHERE id=?", key: id)
            try db.run("DELETE FROM history WHERE id=?", key: id)
        }
        notes[id] = nil
        let directory = audioDirectory(id)
        if FileManager.default.fileExists(atPath: directory.path) {
            try? FileManager.default.removeItem(at: directory)
        }
    }

    func history(_ id: String) throws -> [Snapshot] {
        try db.read("SELECT data FROM history WHERE id=? ORDER BY seq DESC LIMIT 30", key: id)
    }

    private func write(_ preferences: Preferences) throws {
        try db.run("INSERT OR REPLACE INTO settings(id, data) VALUES (?, ?)",
                   key: "main", data: JSONEncoder().encode(preferences))
    }

    func configure(_ edit: (inout Preferences) throws -> Void) throws {
        var next = settings
        try edit(&next)
        guard settings.origin.isEmpty || next.origin == settings.origin
        else { throw Notice("Este banco já pertence a outro servidor. Mantenha a mesma origem para proteger suas notas.") }
        try db.transaction { try write(next) }
        settings = next
    }

    @discardableResult
    func create(voice: Bool = false) throws -> Note {
        var note = Note()
        if voice { note.voice = Voice() }
        try db.transaction { try write(note) }
        notes[note.id] = note
        return note
    }

    func update(_ id: String, archiveOld: Bool = false, _ change: (inout Note) throws -> Void) throws {
        guard let old = notes[id] else { throw Notice.storage }
        var next = old
        try change(&next)
        try db.transaction {
            if archiveOld { try archive(old) }
            try write(next)
        }
        notes[id] = next
    }

    /// Altera várias notas numa única transação (uma gravação no disco).
    func updateAll(_ ids: [String], _ change: (inout Note) throws -> Void) throws {
        var next = [String: Note]()
        for id in ids {
            guard var note = notes[id] else { continue }
            try change(&note)
            next[id] = note
        }
        guard !next.isEmpty else { return }
        try db.transaction { for note in next.values { try write(note) } }
        for (id, note) in next { notes[id] = note }
    }

    /// Edição de digitação: muda só a memória; flush grava tudo de uma vez.
    private(set) var staged = Set<String>()

    func stage(_ id: String, _ change: (inout Note) throws -> Void) throws {
        guard var note = notes[id] else { throw Notice.storage }
        try change(&note)
        notes[id] = note
        staged.insert(id)
    }

    func flush() throws {
        guard !staged.isEmpty else { return }
        try db.transaction { for id in staged { if let note = notes[id] { try write(note) } } }
        staged.removeAll()
    }

    func prepare(_ id: String) throws -> Operation? {
        guard let note = notes[id], !note.unconfirmed, note.conflict == nil else { return nil }
        if let op = note.sending { return op }
        guard let operation = note.pending else { return nil }
        try update(id) {
            $0.sending = operation
            $0.pending = nil
        }
        return operation
    }

    func apply(_ page: ChangePage) throws {
        guard page.cursor >= settings.cursor,
              page.notes.isEmpty ? !page.hasMore : page.cursor > settings.cursor else { throw Notice.invalid }
        var edits = [String: Note]()
        var next = settings
        next.cursor = page.cursor
        try db.transaction {
            for remote in page.notes {
                let date = try remote.checkedDate()
                var local = edits[remote.id] ?? notes[remote.id] ?? Note(id: remote.id, created: date)
                if remote.rev <= max(local.rev, local.conflict?.rev ?? 0) { continue }
                if local.rev > 0 || local.hasChanges { try archive(local) }
                try local.receive(remote)
                try write(local)
                edits[remote.id] = local
            }
            try write(next)
        }
        for (id, note) in edits { notes[id] = note }
        settings = next
    }
}
