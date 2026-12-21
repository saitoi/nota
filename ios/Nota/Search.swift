import Foundation

/// Busca BM25 em memória, sem rede e sem modelo. Ignora acentos e maiúsculas, descarta palavras
/// vazias e aceita variações da mesma raiz ("compras" encontra "comprar" e "compra"). Para centenas de notas,
/// o índice é montado e consultado em poucos milissegundos.
struct SearchIndex {
    struct Hit {
        let id: String
        let score: Double
    }

    private struct Document {
        let id: String
        let terms: [String: Int]
        let length: Int
    }

    private var documents = [Document]()
    private var frequency = [String: Int]()
    private var average = 1.0

    static let stopwords: Set<String> = [
        "a", "o", "as", "os", "um", "uma", "uns", "umas", "de", "do", "da", "dos", "das", "em", "no", "na",
        "nos", "nas", "por", "pra", "para", "com", "sem", "e", "ou", "que", "se", "me", "minha", "minhas",
        "meu", "meus", "sobre", "falam", "fala", "falar", "nota", "notas", "isso", "esse", "essa", "este",
        "esta", "ao", "aos", "the", "and", "of", "to", "eu", "ele", "ela", "tem", "ter", "mais", "muito",
    ]

    static func tokens(_ text: String) -> [String] {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "pt_BR"))
        return folded.split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
            .filter { $0.count > 1 && !stopwords.contains($0) }
    }

    /// Título conta em dobro; a linha-resumo e o texto (sem cabeçalho) entram uma vez.
    init(_ notes: [Note]) {
        for note in notes {
            var terms = [String: Int]()
            let parts = [note.title, note.title, note.meta.line ?? "", note.content]
            var length = 0
            for token in parts.flatMap(SearchIndex.tokens) {
                terms[token, default: 0] += 1
                length += 1
            }
            documents.append(Document(id: note.id, terms: terms, length: max(length, 1)))
            for term in terms.keys { frequency[term, default: 0] += 1 }
        }
        average = documents.isEmpty ? 1 : Double(documents.map(\.length).reduce(0, +)) / Double(documents.count)
    }

    /// Mesma raiz: a palavra exata, palavras que começam com ela ("compra" → "compras") ou que só
    /// diferem nas três últimas letras ("compras" ↔ "comprar", "sincronização" ↔ "sincronizar").
    static func related(_ a: String, _ b: String) -> Bool {
        if a == b { return true }
        guard a.count >= 4, b.count >= 4 else { return false }
        if b.hasPrefix(a) || a.hasPrefix(b) { return true }
        let shared = zip(a, b).prefix { $0 == $1 }.count
        return shared >= 4 && shared >= max(a.count, b.count) - 3
    }

    private func expansions(of term: String) -> [String] {
        guard term.count >= 4 else { return frequency[term] == nil ? [] : [term] }
        return frequency.keys.filter { SearchIndex.related(term, $0) }
    }

    func search(_ query: String, limit: Int = 8) -> [Hit] {
        let k1 = 1.2, b = 0.75
        let total = Double(documents.count)
        var scores = [String: Double]()
        for term in Set(SearchIndex.tokens(query)) {
            for variant in expansions(of: term) {
                let df = Double(frequency[variant] ?? 0)
                let idf = log(1 + (total - df + 0.5) / (df + 0.5))
                // Variações por prefixo valem um pouco menos que a palavra exata.
                let weight = variant == term ? 1.0 : 0.7
                for document in documents {
                    guard let count = document.terms[variant] else { continue }
                    let tf = Double(count)
                    let norm = tf * (k1 + 1) / (tf + k1 * (1 - b + b * Double(document.length) / average))
                    scores[document.id, default: 0] += weight * idf * norm
                }
            }
        }
        return scores.map { Hit(id: $0.key, score: $0.value) }
            .sorted { $0.score == $1.score ? $0.id < $1.id : $0.score > $1.score }
            .prefix(limit).map { $0 }
    }
}
