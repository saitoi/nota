import Foundation

func newID() -> String { UUID().uuidString.lowercased() }

struct Notice: LocalizedError {
    let message: String
    /// A gravação não tem fala reconhecível: a nota vazia pode ser descartada.
    var noSpeech = false
    init(_ message: String, noSpeech: Bool = false) {
        self.message = message
        self.noSpeech = noSpeech
    }
    var errorDescription: String? { message }
    static let noSpeech = Notice("Nenhuma fala detectada. A gravação foi descartada.", noSpeech: true)
    static let storage = Notice("Não foi possível salvar. Confira o espaço livre e tente de novo.")
    static let invalid = Notice("Resposta inválida do servidor. A fila foi preservada.")
}

struct Operation: Codable, Equatable {
    let opId: String
    let id: String
    let base: Int
    let title: String
    let body: String
    let deleted: Bool

    init(note: Note) {
        opId = newID()
        id = note.id
        base = note.rev + (note.sending == nil ? 0 : 1)
        title = note.title
        body = note.body
        deleted = note.deleted
    }
}

struct RemoteNote: Codable, Equatable {
    let id: String
    let rev: Int
    let title: String
    let body: String
    let deleted: Bool
    let updatedAt: String

    func checkedDate() throws -> Date {
        guard let uuid = UUID(uuidString: id), uuid.uuidString.lowercased() == id,
              id[id.index(id.startIndex, offsetBy: 14)] == "4",
              "89ab".contains(id[id.index(id.startIndex, offsetBy: 19)]),
              rev > 0, rev < Int.max - 2, title.utf8.count <= 1024,
              body.utf8.count <= 1_048_576,
              let date = ISO8601DateFormatter().date(from: updatedAt)
        else { throw Notice.invalid }
        return date
    }
}

struct ChangePage: Decodable {
    let notes: [RemoteNote]
    let cursor: Int
    let hasMore: Bool
}

struct Review: Codable, Equatable {
    let source: String
    let version: Int
    let suggestion: String
}

struct NoteSummary: Codable, Equatable {
    let source: String
    let version: Int
    let title: String
    let text: String

    var markdown: String { SummarizedBody(summary: text, transcript: source).markdown }
}

/// Corpo de uma nota com resumo aceito: "## Resumo" seguido de "## Transcrição".
/// O formato continua sendo Markdown comum, compatível com a CLI e o protocolo v1.
struct SummarizedBody: Equatable {
    private static let head = "## Resumo\n\n"
    private static let divider = "\n\n## Transcrição\n\n"
    var summary: String
    var transcript: String

    init(summary: String, transcript: String) {
        self.summary = summary
        self.transcript = transcript
    }

    init?(_ body: String) {
        guard body.hasPrefix(Self.head) else { return nil }
        let rest = body.dropFirst(Self.head.count)
        guard let range = rest.range(of: Self.divider) else { return nil }
        summary = String(rest[..<range.lowerBound])
        transcript = String(rest[range.upperBound...])
    }

    var markdown: String { Self.head + summary + Self.divider + transcript }
}

enum SummaryCheck {
    /// Números sem separadores, para que "1.500" e "1500" coincidam.
    static func numbers(_ text: String) -> Set<String> {
        guard let expression = try? NSRegularExpression(pattern: #"\d+(?:[.,]\d+)*"#) else { return [] }
        let source = text as NSString
        return Set(expression.matches(in: text, range: NSRange(location: 0, length: source.length)).map {
            source.substring(with: $0.range).filter { $0 != "." && $0 != "," }
        })
    }

    /// Números presentes no resumo e ausentes da nota indicam valor, data ou prazo inventado.
    static func inventsNumbers(source: String, summary: String) -> Bool {
        !numbers(summary).isSubset(of: numbers(source))
    }
}

struct NoteDay: Identifiable {
    let id: Date
    let latest: Date
    var notes: [Note]

    static func grouped(_ notes: [Note], calendar: Calendar = .autoupdatingCurrent) -> [NoteDay] {
        let ordered = notes.sorted {
            $0.modified == $1.modified ? $0.id < $1.id : $0.modified > $1.modified
        }
        var days = [NoteDay]()
        for note in ordered {
            let day = calendar.startOfDay(for: note.modified)
            if days.last?.id == day {
                days[days.count - 1].notes.append(note)
            } else {
                days.append(NoteDay(id: day, latest: note.modified, notes: [note]))
            }
        }
        return days
    }
}

struct Voice: Codable {
    enum State: String, Codable { case recording, processing, ready, interrupted, failed, removed }
    var state: State = .recording
    var confirmed = false
    var original: String?
    var issue: String?
    /// Tentativas de transcrição iniciadas; limita a retomada automática após uma interrupção.
    var attempts: Int?
}

struct Snapshot: Codable, Identifiable {
    var id = newID()
    let date: Date
    let title: String
    let body: String
    let deleted: Bool

    init(_ note: Note) {
        date = note.modified
        title = note.title
        body = note.body
        deleted = note.deleted
    }
}

struct Note: Identifiable, Codable {
    var id = newID()
    var title = ""
    var body = ""
    var deleted = false
    var created = Date()
    var modified = Date()
    var rev = 0
    var version = 0
    var voice: Voice?
    var review: Review?
    var summary: NoteSummary?
    var sending: Operation?
    var pending: Operation?
    var conflict: RemoteNote?

    var unconfirmed: Bool { voice?.confirmed == false }
    var hasChanges: Bool { pending != nil || sending != nil }
    var isSynced: Bool { rev > 0 && !hasChanges && conflict == nil && !unconfirmed }
    var isEmpty: Bool { title.isEmpty && body.isEmpty }
    var isTrashed: Bool { deleted && conflict == nil }
    var heading: String {
        if !title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return title }
        if let first = lines.first { return first }
        return voice == nil ? "Sem título" : "Nota de voz"
    }
    /// Linhas úteis para a lista: no resumo aceito, começa pelo resumo; marcadores de título Markdown são omitidos.
    var lines: [String] {
        let text = SummarizedBody(body).map { $0.summary + "\n" + $0.transcript } ?? body
        return text.prefix(1600).split(whereSeparator: { $0.isNewline })
            .map { line -> String in
                var value = String(line).trimmingCharacters(in: .whitespaces)
                if value.hasPrefix("#") {
                    value = String(value.drop(while: { $0 == "#" })).trimmingCharacters(in: .whitespaces)
                }
                for marker in ["- [ ] ", "- [x] ", "- ", "* ", "+ "] where value.hasPrefix(marker) {
                    value = "• " + value.dropFirst(marker.count)
                    break
                }
                return value
            }
            .filter { !$0.isEmpty }
    }
    var preview: String? {
        lines.dropFirst(title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? 1 : 0).first
    }

    mutating func changed() {
        modified = Date()
        version += 1
        pending = nil
        guard !unconfirmed, conflict == nil else { return }
        if rev == 0 && sending == nil && (deleted || isEmpty) { return }
        pending = Operation(note: self)
    }

    /// Texto que serve de fonte para o resumo: a transcrição de uma nota já resumida, ou o corpo inteiro.
    var summarySource: String { SummarizedBody(body)?.transcript ?? body }

    /// Aplica o resumo se a nota não mudou desde a geração; o título do usuário é preservado.
    mutating func apply(summary proposal: NoteSummary) throws {
        guard proposal.version == version, proposal.source == summarySource, !deleted else {
            throw Notice("A nota mudou. Gere um novo resumo para preservar suas edições.")
        }
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { title = proposal.title }
        body = proposal.markdown
        summary = nil
        changed()
    }

    mutating func acceptSummary() throws {
        guard let summary else { throw Notice("Gere o resumo novamente.") }
        try apply(summary: summary)
    }

    mutating func record(_ transcript: String, startingAt input: Int) {
        guard voice?.original == nil, voice?.state == .processing else { return }
        voice?.original = transcript
        voice?.state = .ready
        // O texto transcrito já nasce confirmado: entra na sincronização sem um toque extra.
        let untouched = version == input && body.isEmpty && !deleted
        voice?.confirmed = true
        if untouched {
            body = transcript
        } else {
            voice?.issue = "A transcrição está em Original. Mantivemos o texto que você editou."
        }
        changed()
    }

    mutating func apply(_ other: RemoteNote) throws {
        let date = try other.checkedDate()
        guard id == other.id else { throw Notice.invalid }
        title = other.title
        body = other.body
        deleted = other.deleted
        rev = other.rev
        modified = date
        version += 1
        sending = nil
        pending = nil
        conflict = nil
    }

    mutating func receive(_ other: RemoteNote) throws {
        guard other.rev > max(rev, conflict?.rev ?? 0) else { return }
        guard sending == nil, !unconfirmed else { throw Notice.invalid }
        if pending != nil || conflict != nil {
            pending = nil
            conflict = other
        } else {
            try apply(other)
        }
    }

    mutating func acknowledge(_ op: Operation, with other: RemoteNote, rejected: Bool) throws {
        _ = try other.checkedDate()
        guard sending == op, other.id == id, other.rev > rev else { throw Notice.invalid }
        if rejected {
            sending = nil
            pending = nil
            conflict = other
            return
        }
        guard other.rev == op.base + 1, op.title == other.title,
              op.body == other.body, op.deleted == other.deleted else { throw Notice.invalid }
        if let pending {
            guard pending.base == other.rev else { throw Notice.invalid }
            sending = nil
            rev = other.rev
        } else {
            rev = other.rev
            modified = try other.checkedDate()
            sending = nil
        }
    }

    mutating func resolve(usingRemote: Bool, expected: RemoteNote, merged: String? = nil) throws {
        guard conflict == expected else { throw Notice("A versão do servidor mudou. Compare de novo.") }
        if usingRemote {
            try apply(expected)
        } else {
            rev = expected.rev
            conflict = nil
            if let merged {
                body = merged
                deleted = false
            }
            changed()
        }
    }
}

struct Preferences: Codable {
    var origin = ""
    var enabled = false
    var automaticReview = false
    var cursor = 0
    var lastSuccess: Date?
}

/// Blocos de Markdown que a nota renderiza. O texto continua sendo Markdown comum.
enum MarkdownBlock: Equatable {
    case heading(Int, String)
    case bullet(Int, String)
    case numbered(Int, String, String)
    /// Tarefa "- [ ]" ou "- [x]"; `line` é o índice da linha no texto, para marcar e desmarcar.
    case task(Int, Bool, String, line: Int)
    case paragraph(String)
    case space

    static func parse(_ text: String) -> [MarkdownBlock] {
        var blocks = [MarkdownBlock]()
        let lines = text.components(separatedBy: "\n")
        for (index, raw) in lines.enumerated() {
            let indent = raw.prefix { $0 == " " || $0 == "\t" }
            let level = min(4, indent.reduce(0) { $0 + ($1 == "\t" ? 2 : 1) } / 2)
            let line = raw.dropFirst(indent.count).trimmingCharacters(in: .whitespaces)
            if line.isEmpty {
                if let last = blocks.last, last != .space { blocks.append(.space) }
                continue
            }
            if line.hasPrefix("#") {
                let hashes = line.prefix { $0 == "#" }.count
                let rest = line.dropFirst(hashes)
                if hashes <= 6, rest.first == " " {
                    blocks.append(.heading(hashes, rest.trimmingCharacters(in: .whitespaces)))
                    continue
                }
            }
            let lower = line.lowercased()
            if lower.hasPrefix("- [ ] ") || lower.hasPrefix("- [x] ") || lower.hasPrefix("* [ ] ") || lower.hasPrefix("* [x] ") {
                blocks.append(.task(level, lower.dropFirst(3).hasPrefix("x"), String(line.dropFirst(6)), line: index))
                continue
            }
            if let marker = ["- ", "* ", "+ ", "• "].first(where: { line.hasPrefix($0) }) {
                blocks.append(.bullet(level, String(line.dropFirst(marker.count))))
                continue
            }
            let digits = line.prefix { $0.isNumber }
            if !digits.isEmpty, digits.count <= 3 {
                let rest = line.dropFirst(digits.count)
                if rest.hasPrefix(". ") || rest.hasPrefix(") ") {
                    blocks.append(.numbered(level, digits + ".", String(rest.dropFirst(2))))
                    continue
                }
            }
            blocks.append(.paragraph(line))
        }
        while blocks.last == .space { blocks.removeLast() }
        while blocks.first == .space { blocks.removeFirst() }
        return blocks
    }

    /// Alterna "- [ ]" e "- [x]" na linha indicada, sem tocar no resto do texto.
    static func toggleTask(in text: String, line: Int) -> String {
        var lines = text.components(separatedBy: "\n")
        guard lines.indices.contains(line) else { return text }
        let raw = lines[line]
        for (from, to) in [("[ ]", "[x]"), ("[x]", "[ ]"), ("[X]", "[ ]")] {
            if let range = raw.range(of: from) {
                lines[line] = raw.replacingCharacters(in: range, with: to)
                return lines.joined(separator: "\n")
            }
        }
        return text
    }
}
