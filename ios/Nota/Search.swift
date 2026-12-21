import Foundation
import FoundationModels
import SQLite3

/// Palavras de uma busca: sem acentos e maiúsculas, sem palavras vazias.
enum SearchTerms {
    static let stopwords: Set<String> = [
        "a", "o", "as", "os", "um", "uma", "uns", "umas", "de", "do", "da", "dos", "das", "em", "no", "na",
        "nos", "nas", "por", "pra", "para", "com", "sem", "e", "ou", "que", "se", "me", "minha", "minhas",
        "meu", "meus", "sobre", "falam", "fala", "falar", "nota", "notas", "isso", "esse", "essa", "este",
        "esta", "ao", "aos", "the", "and", "of", "to", "eu", "ele", "ela", "tem", "ter", "mais", "muito",
    ]

    static func tokens(_ text: String) -> [String] {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "pt_BR"))
        var seen = Set<String>()
        return folded.split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
            .filter { $0.count > 1 && !stopwords.contains($0) && seen.insert($0).inserted }
    }

    /// Prefixo que cobre as variações da palavra: "compras" e "comprar" → compr*,
    /// "sincronização" e "sincronizar" → sincroniza*. Palavras curtas valem inteiras ("casa" não acha "caso").
    static func stem(_ term: String) -> String {
        term.count >= 6 ? String(term.prefix(max(5, term.count - 3))) : term
    }
}

/// Busca nas notas. Por palavras: índice FTS5 do SQLite, só na memória e refeito a partir das notas
/// (o banco das notas não muda). Híbrida: também pede ao modelo da Apple, no aparelho, palavras ligadas
/// ao assunto ("médico" → consulta, dermatologista…) e junta os dois resultados (Reciprocal Rank Fusion).
@MainActor
final class NoteFinder {
    struct Hit: Equatable {
        let id: String
        let score: Double
    }

    enum Mode: String { case hybrid, words }

    /// A chave para trocar: Ajustes › "Buscar também por assunto". Desligado, fica só o FTS5.
    static let modeKey = "busca.hibrida"
    static var mode: Mode {
        (UserDefaults.standard.object(forKey: modeKey) as? Bool ?? true) ? .hybrid : .words
    }

    nonisolated(unsafe) private var db: OpaquePointer?
    private var rows = [String: (rowid: Int64, stamp: NoteDigest.Stamp)]()
    private var nextRow: Int64 = 1
    private var expansions = [String: [String]]()

    init() {
        guard sqlite3_open_v2(":memory:", &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE, nil) == SQLITE_OK else { return }
        sqlite3_exec(db, """
            CREATE VIRTUAL TABLE docs USING fts5(title, line, body, tokenize = "unicode61 remove_diacritics 2")
            """, nil, nil, nil)
    }

    deinit { sqlite3_close(db) }

    /// Põe no índice só as notas que mudaram desde a última busca.
    func update(_ notes: some Sequence<Note>) {
        var seen = Set<String>()
        var changed = [(Note, NoteDigest.Stamp)]()
        for note in notes where !note.isTrashed {
            seen.insert(note.id)
            let stamp = NoteDigest.Stamp(note)
            if rows[note.id]?.stamp != stamp { changed.append((note, stamp)) }
        }
        let gone = rows.keys.filter { !seen.contains($0) }
        guard !changed.isEmpty || !gone.isEmpty else { return }
        sqlite3_exec(db, "BEGIN", nil, nil, nil)
        for id in gone {
            if let row = rows.removeValue(forKey: id) { run("DELETE FROM docs WHERE rowid = ?", row.rowid) }
        }
        for (note, stamp) in changed {
            if let row = rows[note.id] { run("DELETE FROM docs WHERE rowid = ?", row.rowid) }
            let rowid = nextRow
            nextRow += 1
            run("INSERT INTO docs(rowid, title, line, body) VALUES (?, ?, ?, ?)", rowid,
                note.title, note.meta.line ?? "", note.content)
            rows[note.id] = (rowid, stamp)
        }
        sqlite3_exec(db, "COMMIT", nil, nil, nil)
    }

    /// Só pelas palavras. all: todas precisam aparecer (lista); senão qualquer uma (assistente).
    func words(_ query: String, all: Bool, limit: Int = 200) -> [Hit] {
        let terms = SearchTerms.tokens(query)
        guard !terms.isEmpty else { return [] }
        let match = terms.map { "\"\(SearchTerms.stem($0))\"*" }.joined(separator: all ? " AND " : " OR ")
        var statement: OpaquePointer?
        // Título pesa 3, linha-resumo 2, texto 1. bm25() devolve valores menores para os melhores.
        guard sqlite3_prepare_v2(db, "SELECT rowid, bm25(docs, 3.0, 2.0, 1.0) FROM docs WHERE docs MATCH ? ORDER BY 2 LIMIT ?",
                                 -1, &statement, nil) == SQLITE_OK else { return [] }
        defer { sqlite3_finalize(statement) }
        sqlite3_bind_text(statement, 1, match, -1, Self.transient)
        sqlite3_bind_int64(statement, 2, Int64(limit))
        let ids = Dictionary(uniqueKeysWithValues: rows.map { ($0.value.rowid, $0.key) })
        var hits = [Hit]()
        while sqlite3_step(statement) == SQLITE_ROW {
            guard let id = ids[sqlite3_column_int64(statement, 0)] else { continue }
            hits.append(Hit(id: id, score: -sqlite3_column_double(statement, 1)))
        }
        return hits
    }

    /// Notas ligadas ao assunto que não contêm as palavras buscadas. Vazio no modo só por palavras,
    /// sem Apple Intelligence ou se o modelo não sugerir nada.
    func related(_ query: String, excluding: Set<String>, limit: Int = 8) async -> [Hit] {
        guard Self.mode == .hybrid else { return [] }
        let extra = await expand(query)
        guard !extra.isEmpty else { return [] }
        return Array(words(extra.joined(separator: " "), all: false).filter { !excluding.contains($0.id) }.prefix(limit))
    }

    /// Para o assistente: palavras primeiro e, se vierem poucas notas, o assunto, numa lista só.
    func find(_ query: String, limit: Int = 8) async -> [Hit] {
        let direct = words(query, all: false)
        guard Self.mode == .hybrid, direct.count < 3 else { return Array(direct.prefix(limit)) }
        let extra = await expand(query)
        guard !extra.isEmpty else { return Array(direct.prefix(limit)) }
        return Self.fuse([direct, words(extra.joined(separator: " "), all: false)], weights: [1, 0.8], limit: limit)
    }

    /// Reciprocal Rank Fusion: cada lista soma peso / (60 + posição).
    static func fuse(_ lists: [[Hit]], weights: [Double], limit: Int) -> [Hit] {
        var scores = [String: Double]()
        for (list, weight) in zip(lists, weights) {
            for (rank, hit) in list.enumerated() { scores[hit.id, default: 0] += weight / Double(60 + rank + 1) }
        }
        return scores.map { Hit(id: $0.key, score: $0.value) }
            .sorted { $0.score == $1.score ? $0.id < $1.id : $0.score > $1.score }
            .prefix(limit).map { $0 }
    }

    @Generable
    struct Related {
        @Guide(description: "Até 8 palavras soltas, em português, que provavelmente aparecem em notas sobre o assunto: sinônimos, termos mais específicos e coisas ligadas a ele")
        var palavras: [String]
    }

    /// Palavras ligadas ao assunto, pelo modelo da Apple no aparelho. Guardadas por busca.
    func expand(_ query: String) async -> [String] {
        let key = SearchTerms.tokens(query).joined(separator: " ")
        guard !key.isEmpty else { return [] }
        if let cached = expansions[key] { return cached }
        guard SystemLanguageModel.default.isAvailable else { return [] }
        let session = LanguageModelSession(instructions: """
            Você ajuda a buscar notas pessoais. Para a busca recebida, devolva palavras que provavelmente \
            aparecem nas notas sobre esse assunto. Não repita as palavras da busca.
            """)
        let words = (try? await session.respond(to: query, generating: Related.self,
                                                options: GenerationOptions(sampling: .greedy)).content.palavras) ?? []
        let known = Set(SearchTerms.tokens(query))
        let clean = Array(SearchTerms.tokens(words.prefix(8).joined(separator: " ")).filter { !known.contains($0) }.prefix(12))
        expansions[key] = clean
        return clean
    }

    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    private func run(_ sql: String, _ values: Any...) {
        var statement: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(statement) }
        for (index, value) in values.enumerated() {
            let position = Int32(index + 1)
            switch value {
            case let number as Int64: sqlite3_bind_int64(statement, position, number)
            case let text as String: sqlite3_bind_text(statement, position, text, -1, Self.transient)
            default: sqlite3_bind_null(statement, position)
            }
        }
        sqlite3_step(statement)
    }
}
