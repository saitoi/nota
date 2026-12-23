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
    var line: String?
    var category: String?

    var meta: NoteMeta { NoteMeta(category: category, line: line) }
    var markdown: String { SummarizedBody(summary: text, transcript: source, meta: meta).markdown }
}

/// Categorias das notas. O texto fica no cabeçalho YAML ("categoria: tarefa"), então novas
/// categorias podem surgir sem mudar o protocolo de sincronização.
/// Além de "tarefa" (com caixas de marcar e conclusão) e "registro", o usuário cria as suas.
struct NoteCategory: Hashable, Identifiable {
    /// Como fica no cabeçalho da nota.
    let rawValue: String

    private init(stored: String) { rawValue = stored }

    /// Normaliza um nome digitado; "Tarefas" vira a categoria tarefa. Nil para nomes vazios ou inválidos.
    init?(_ raw: String?) {
        let name = (raw ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        guard !name.isEmpty, name.count <= 40, !name.contains(":"), !name.contains("#") else { return nil }
        switch NoteCategory.fold(name) {
        case "tarefa", "tarefas": self = .tarefa
        case "registro", "registros": self = .registro
        default: rawValue = name
        }
    }

    static let tarefa = NoteCategory(stored: "tarefa")
    static let registro = NoteCategory(stored: "registro")
    static let builtIn = [tarefa, registro]

    static func fold(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "pt_BR"))
    }

    var key: String { NoteCategory.fold(rawValue) }
    var id: String { key }
    static func == (a: NoteCategory, b: NoteCategory) -> Bool { a.key == b.key }
    func hash(into hasher: inout Hasher) { hasher.combine(key) }

    var label: String {
        if self == .tarefa { return "Tarefas" }
        if self == .registro { return "Registros" }
        return rawValue.prefix(1).uppercased() + rawValue.dropFirst()
    }
    var symbol: String {
        if self == .tarefa { return "checklist" }
        if self == .registro { return "bookmark" }
        return "tag"
    }
}

/// Cabeçalho YAML simples no início do Markdown:
///
///     ---
///     categoria: tarefa
///     linha: Pendências para amanhã
///     ---
///
/// Fica no corpo da nota, então viaja pelo protocolo v1 sem mudanças e abre em qualquer editor Markdown.
struct NoteMeta: Equatable {
    var category: String?
    var line: String?
    /// Momento da criação em ISO 8601, para que a data real acompanhe a nota entre aparelhos.
    var created: String?
    /// Momento em que a tarefa foi concluída como um todo (ISO 8601); ausente quando pendente.
    var completed: String?
    /// Linhas desconhecidas são preservadas como estão.
    var extra = [String]()

    init(category: String? = nil, line: String? = nil, created: String? = nil) {
        self.category = Self.clean(category)
        self.line = Self.clean(line)
        self.created = Self.clean(created)
    }

    var date: Date? { created.flatMap { try? Date($0, strategy: .iso8601) } }

    private static func clean(_ value: String?) -> String? {
        let text = (value ?? "").replacingOccurrences(of: "\n", with: " ")
            .split(whereSeparator: { $0.isNewline }).joined(separator: " ")
            .trimmingCharacters(in: .whitespaces)
        return text.isEmpty ? nil : text
    }

    var isEmpty: Bool { category == nil && line == nil && created == nil && completed == nil && extra.isEmpty }
    var kind: NoteCategory? { NoteCategory(category) }

    static func split(_ body: String) -> (meta: NoteMeta, rest: String) {
        guard let (meta, start) = locate(body) else { return (NoteMeta(), body) }
        var rest = body[start...]
        if rest.hasPrefix("\n") { rest = rest.dropFirst() }
        return (meta, String(rest))
    }

    /// Só o cabeçalho, sem copiar o resto do corpo (usado a cada linha da lista).
    static func header(_ body: String) -> NoteMeta { locate(body)?.0 ?? NoteMeta() }

    private static func locate(_ body: String) -> (NoteMeta, String.Index)? {
        guard body.hasPrefix("---\n") else { return nil }
        let after = body.dropFirst(4)
        let end: Range<Substring.Index>
        if let range = after.range(of: "\n---\n") { end = range }
        else if after.hasSuffix("\n---") { end = after.index(after.endIndex, offsetBy: -4)..<after.endIndex }
        else { return nil }
        var meta = NoteMeta()
        for raw in after[..<end.lowerBound].split(separator: "\n", omittingEmptySubsequences: false) {
            let line = String(raw)
            guard let colon = line.firstIndex(of: ":") else {
                if !line.trimmingCharacters(in: .whitespaces).isEmpty { meta.extra.append(line) }
                continue
            }
            let key = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            switch key {
            case "categoria": meta.category = clean(value)
            case "linha": meta.line = clean(value)
            case "criada": meta.created = clean(value)
            case "concluida": meta.completed = clean(value)
            default: meta.extra.append(line)
            }
        }
        return (meta, end.upperBound)
    }

    func join(_ rest: String) -> String {
        guard !isEmpty else { return rest }
        var lines = [String]()
        if let category { lines.append("categoria: " + category) }
        if let line { lines.append("linha: " + line) }
        if let created { lines.append("criada: " + created) }
        if let completed { lines.append("concluida: " + completed) }
        lines += extra
        return "---\n" + lines.joined(separator: "\n") + "\n---\n\n" + rest
    }
}

/// Corpo de uma nota com resumo aceito: "## Resumo" seguido de "## Transcrição".
/// O formato continua sendo Markdown comum, compatível com a CLI e o protocolo v1.
struct SummarizedBody: Equatable {
    private static let head = "## Resumo\n\n"
    private static let divider = "\n\n## Transcrição\n\n"
    var summary: String
    var transcript: String
    var meta = NoteMeta()

    init(summary: String, transcript: String, meta: NoteMeta = NoteMeta()) {
        self.summary = summary
        self.transcript = transcript
        self.meta = meta
    }

    init?(_ body: String) {
        let (meta, content) = NoteMeta.split(body)
        guard content.hasPrefix(Self.head) else { return nil }
        let rest = content.dropFirst(Self.head.count)
        guard let range = rest.range(of: Self.divider) else { return nil }
        summary = String(rest[..<range.lowerBound])
        transcript = String(rest[range.upperBound...])
        self.meta = meta
    }

    var markdown: String { meta.join(Self.head + summary + Self.divider + transcript) }
}

enum SummaryCheck {
    private static func stems(_ list: Set<String>) -> Set<String> {
        Set(list.filter { $0.count >= 4 }.map { String($0.prefix(4)) })
    }

    /// A correção trouxe para este item o assunto de outra linha do resumo.
    static func borrows(_ old: String, with new: String, from other: String) -> Bool {
        let subject = stems(Set(words(other)))
        let shared = stems(Set(words(new))).subtracting(stems(Set(words(old)))).intersection(subject)
        return shared.count >= 2 && shared.count * 2 >= subject.count
    }

    /// Da fala longa, as frases que mais têm a ver com o resumo, na ordem em que foram ditas.
    static func excerpt(of transcript: String, about summary: String, limit: Int) -> String {
        guard transcript.count > limit else { return transcript }
        func stems(_ text: String) -> Set<String> { Set(words(text).filter { $0.count >= 4 }.map { String($0.prefix(5)) }) }
        let topic = stems(summary)
        let sentences: [String] = transcript.split { ".!?\n".contains($0) }.map { $0.trimmingCharacters(in: .whitespaces) }
        let scores: [Int] = sentences.map { stems($0).intersection(topic).count }
        let ranked: [Int] = sentences.indices.sorted { scores[$0] == scores[$1] ? $0 < $1 : scores[$0] > scores[$1] }
        var chosen = Set<Int>()
        var size = 0
        for index in ranked where size + sentences[index].count + 2 <= limit {
            chosen.insert(index)
            size += sentences[index].count + 2
        }
        return chosen.sorted().map { sentences[$0] + "." }.joined(separator: " ")
    }

    /// Números sem separadores, para que "1.500" e "1500" coincidam.
    static func numbers(_ text: String) -> Set<String> {
        guard let expression = try? NSRegularExpression(pattern: #"\d+(?:[.,]\d+)*"#) else { return [] }
        let source = text as NSString
        return Set(expression.matches(in: text, range: NSRange(location: 0, length: source.length)).map {
            source.substring(with: $0.range).filter { $0 != "." && $0 != "," }
        })
    }

    private static func words(_ text: String) -> [String] {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "pt-BR"))
            .split { !$0.isLetter && !$0.isNumber }.map(String.init)
    }

    /// O texto novo ainda diz o que o antigo dizia: números, negações e a maior parte das palavras.
    static func keeps(_ old: String, in new: String) -> Bool {
        guard numbers(old).isSubset(of: numbers(new)) else { return false }
        let before = words(old), after = words(new)
        if before.contains(where: denials.contains), !after.contains(where: denials.contains) { return false }
        // Compara o começo das palavras: "comprar" e "compra" contam como a mesma.
        let wanted = Set(before.filter { $0.count >= 4 }.map { String($0.prefix(5)) })
        guard !wanted.isEmpty else { return Set(before).isSubset(of: Set(after)) }
        let found = wanted.intersection(after.map { String($0.prefix(5)) })
        return Double(found.count) >= Double(wanted.count) * 0.6
    }

    private static let denials: Set<String> = ["nao", "nunca", "sem", "nem", "nenhum", "nenhuma", "jamais"]
    /// Palavras que mudam um fato quando trocadas: datas e quantidades.
    private static let facts = Set("""
        hoje ontem amanha
        segunda terca quarta quinta sexta sabado domingo janeiro fevereiro marco abril maio junho julho
        agosto setembro outubro novembro dezembro dois duas tres quatro cinco seis sete oito nove dez
        vinte trinta quarenta cinquenta cem mil milhao milhoes
        """.split(whereSeparator: \.isWhitespace).map(String.init))

    /// Uma correção pode mudar a escrita, ou um fato que a fala contradiz. Não pode trazer o que ninguém
    /// disse nem tirar o que a fala confirma.
    static func corrects(_ old: String, with new: String, transcript: String) -> Bool {
        let oldNumbers = numbers(old), newNumbers = numbers(new), said = numbers(transcript)
        let before = Set(words(old)), after = Set(words(new)), speech = Set(words(transcript))
        let added = after.subtracting(before), removed = before.subtracting(after)
        // Um fato só sai se outro, dito na fala, entrar no lugar, ou se a fala não o confirmar.
        let denials = Self.denials.union(["ninguem", "talvez"])
        guard newNumbers.isSubset(of: oldNumbers.union(said)), added.intersection(facts).isSubset(of: speech),
              added.intersection(denials).isSubset(of: speech), removed.intersection(denials).isDisjoint(with: speech)
        else { return false }
        let swapped = !newNumbers.subtracting(oldNumbers).isEmpty || !added.intersection(facts).isEmpty
        guard swapped || (oldNumbers.subtracting(newNumbers).isDisjoint(with: said) &&
                          removed.intersection(facts).isDisjoint(with: speech)) else { return false }
        let kept = stems(before), written = stems(after)
        // A maior parte do item continua lá, e quase tudo que é novo veio da fala.
        guard Double(kept.intersection(written).count) >= Double(kept.count) * 0.5 else { return false }
        let foreign = written.subtracting(kept).subtracting(stems(speech))
        return foreign.count <= max(1, written.count / 6)
    }

    /// O que mudou a pedido só usa números e negações que estavam na linha, na fala ou no próprio pedido.
    static func follows(_ old: String, with new: String, known: String) -> Bool {
        guard numbers(new).isSubset(of: numbers(old).union(numbers(known))) else { return false }
        let added = Set(words(new)).subtracting(words(old))
        guard added.intersection(denials).isSubset(of: Set(words(known))) else { return false }
        // Reescrever com outras palavras pode; crescer, só com o que foi dito.
        let foreign = stems(added).subtracting(stems(Set(words(old)))).subtracting(stems(Set(words(known))))
        return foreign.isEmpty || (words(new).count <= words(old).count && foreign.count <= 2)
    }

    /// O comentário não aponta nada em particular ("revisa a escrita"): vale a revisão geral.
    static func isGeneric(_ request: String) -> Bool {
        stems(Set(words(request))).subtracting(asking).subtracting(["erro", "port", "orto", "gram", "gera", "favo"]).isEmpty
    }

    static func asksToRemove(_ request: String) -> Bool {
        let roots = ["tir", "apag", "remov", "exclu", "delet", "elimin", "cort", "repet", "duplic", "desnecess"]
        return asksToJoin(request) || words(request).contains { word in roots.contains { word.hasPrefix($0) } }
    }

    static func asksToShorten(_ request: String) -> Bool {
        words(request).contains { word in ["curt", "encurt", "enxut", "menor", "reduz"].contains { word.hasPrefix($0) } }
    }

    static func sameWords(_ one: String, _ other: String) -> Bool { words(one) == words(other) }

    /// Palavras de quem pede uma mudança, que não dizem de qual item se trata.
    private static let asking: Set<String> = [
        "item", "iten", "part", "linh", "resu", "falt", "corr", "muda", "troc", "tira", "apag", "remo", "colo", "deix",
        "escr", "revi", "nota", "fala", "fale", "sobr", "quer", "prec", "mais", "esta", "para", "isso", "essa", "esse",
        "acre", "adic", "anot", "dize", "diss", "junt", "comp", "erra", "cert", "quem", "como", "quan", "tudo", "todo", "toda",
    ]

    static func mentions(_ request: String, _ line: String) -> Bool {
        !stems(Set(words(request))).subtracting(asking).isDisjoint(with: stems(Set(words(line))))
    }

    static func asksToJoin(_ request: String) -> Bool {
        words(request).contains { word in
            word.hasPrefix("junt") || word.hasPrefix("combin") || ["una", "unir", "una-os", "mescla", "mesclar"].contains(word)
        }
    }

    /// O comentário fala do título ou da linha da lista, e não do resumo.
    static func asksForHeadline(_ request: String) -> Bool {
        words(request).contains { word in ["titul", "subtitul", "resuminho", "oneliner"].contains { word.hasPrefix($0) } }
            || request.localizedCaseInsensitiveContains("nome da nota") || request.localizedCaseInsensitiveContains("one-liner")
    }

    private static func claims(_ text: String) -> Set<String> { Set(words(text)).intersection(facts).union(numbers(text)) }

    /// O título (ou a linha da lista) ficou para trás: fala de algo que saiu do resumo, ou de uma data ou
    /// quantidade que o resumo não traz.
    static func isStale(_ text: String, before: String, after: String) -> Bool {
        let present = Set(words(after))
        if !claims(text).isSubset(of: present.union(numbers(after))) { return true }
        let subject = stems(Set(words(text)))
        return !subject.intersection(stems(Set(words(before)))).isSubset(of: stems(present))
    }

    /// Só a escrita mudou: acentos, ou poucas letras em palavras que ninguém disse.
    private static func fixesSpelling(_ old: String, with new: String, known: String) -> Bool {
        let before = words(old), after = words(new)
        guard before != after else {
            func letters(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
            return letters(old) != letters(new)
        }
        guard before.count == after.count else { return false }
        let said = Set(words(known))
        let changed = zip(before, after).filter { $0 != $1 }
        return changed.count <= 2 && changed.allSatisfy { !said.contains($0) && said.contains($1) && $0.prefix(1) == $1.prefix(1) && abs($0.count - $1.count) <= 2 }
    }

    /// Se o título (ou a linha da lista) proposto deve entrar no lugar do atual: só quando precisa, e só com
    /// o que está no resumo, na fala ou no pedido.
    static func retitles(_ old: String, with new: String, before: String, after: String, transcript: String, request: String) -> Bool {
        guard new != old, new.contains(where: \.isLetter), new.count <= 100 else { return false }
        let known = after + "\n" + request
        guard claims(new).isSubset(of: claims(known)), follows(old, with: new, known: known + "\n" + transcript) else { return false }
        if asksForHeadline(request) { return true }
        if isStale(old, before: before, after: after) { return !isStale(new, before: before, after: after) }
        return fixesSpelling(old, with: new, known: known + "\n" + transcript)
    }

    /// Números presentes no resumo e ausentes da nota indicam valor, data ou prazo inventado.
    static func inventsNumbers(source: String, summary: String) -> Bool {
        !numbers(summary).isSubset(of: numbers(source))
    }
}

/// O que identifica a nota na lista: o título e a linha logo abaixo.
struct Headline: Equatable {
    var title: String
    var line: String?
}

/// O resumo linha a linha, para corrigir a escrita sem mexer em marcadores, imagens, títulos e itens concluídos.
struct SummaryLines {
    private(set) var lines = [String]()
    /// As linhas que podem ser corrigidas: onde estão, o marcador e o texto.
    private(set) var editable = [(line: Int, marker: String, text: String)]()

    init(_ summary: String) {
        for raw in MarkdownBlock.separated(summary).components(separatedBy: "\n") {
            // Formatação: sem espaços sobrando no fim nem linhas vazias repetidas.
            let line = raw.replacing(/\s+$/, with: "")
            if line.isEmpty, lines.last?.isEmpty ?? true { continue }
            lines.append(line)
            guard !line.hasPrefix("|"), !line.hasPrefix("```"), line.contains(where: \.isLetter) else { continue }
            let text: String
            switch MarkdownBlock.parse(line).first {
            case .bullet(_, let value), .numbered(_, _, let value), .paragraph(let value), .task(_, false, let value, _): text = value
            default: continue
            }
            editable.append((lines.count - 1, String(line.dropLast(text.count)), text))
        }
        while lines.last?.isEmpty == true { lines.removeLast() }
    }

    var markdown: String { lines.joined(separator: "\n") }
    /// As linhas como o modelo as recebe.
    var numbered: String { editable.enumerated().map { "\($0.offset + 1). \($0.element.text)" }.joined(separator: "\n") }

    /// Tira o que o modelo costuma pôr a mais: o número da linha e o "tenho que" da fala.
    private static func clean(_ value: String, number: Int, original: String) -> String {
        var text = MarkdownBlock.plainItem(value)
        if text.hasPrefix("\(number). "), !original.hasPrefix("\(number). ") { text = String(text.dropFirst("\(number). ".count)) }
        let spoken = #/^(?:eu )?(?:tenho que|temos que|preciso|precisamos)\s+/#.ignoresCase()
        if text.prefixMatch(of: spoken) != nil, original.prefixMatch(of: spoken) == nil {
            text = String(text.trimmingPrefix(spoken))
            text = text.prefix(1).uppercased() + text.dropFirst()
        }
        return text
    }

    /// O texto e, em seguida, ele sem o último trecho ligado por "e" ou vírgula: serve para largar o assunto
    /// de outra linha que o modelo emendou no fim.
    private static func shorter(_ text: String) -> [String] {
        var found = [text]
        var rest = text[...]
        while let cut = [" e ", ", ", "; ", ". "].compactMap({ rest.range(of: $0, options: .backwards)?.lowerBound }).max() {
            rest = rest[..<cut]
            found.append(String(rest))
        }
        return found
    }

    /// De quais linhas o pedido fala, pelas palavras em comum; vazio quando não dá para saber.
    func mentioned(in request: String) -> Set<Int> {
        Set(editable.indices.filter { SummaryCheck.mentions(request, editable[$0].text) }.map { $0 + 1 })
    }

    /// O contrário de `shorter`: sem os primeiros trechos, para uma linha nova que veio com o assunto de outra na frente.
    private static func later(_ text: String) -> [String] {
        var found = [String]()
        var rest = text[...]
        while let cut = [" e ", ", ", "; ", ". "].compactMap({ rest.range(of: $0)?.upperBound }).min() {
            rest = rest[cut...]
            found.append(rest.prefix(1).uppercased() + rest.dropFirst())
        }
        return found
    }

    /// Aplica o que a pessoa pediu: mudar, apagar (texto vazio) ou acrescentar (número 0) linhas. Ela pode
    /// contrariar a fala; o que não pode é entrar número ou negação que ninguém disse, nem sumir o resumo.
    func changed(_ changes: [(number: Int, text: String)], transcript: String, request: String)
        -> (text: String, touched: Set<String>, removed: Bool) {
        var copy = lines.map(Optional.some)
        var added = [String]()
        var touched = Set<String>()
        var removed = false
        let known = transcript + "\n" + request
        let about = mentioned(in: request)
        for change in changes {
            let target = editable.indices.contains(change.number - 1) ? editable[change.number - 1] : nil
            guard target != nil || change.number == 0 else { continue }
            // O modelo às vezes mexe em linhas de que o pedido não falou.
            guard target == nil || about.isEmpty || about.contains(change.number) else { continue }
            let whole = Self.clean(change.text, number: change.number, original: target?.text ?? "")
                .replacing(/\s*\n\s*/, with: " ")
            // Uma linha só engole o assunto de outra quando o pedido é juntar.
            // Nem ganha detalhe que ninguém deu.
            let parts = target == nil ? Self.shorter(whole) + Self.later(whole).map { Self.clean($0, number: 0, original: "") } : Self.shorter(whole)
            guard let text = whole.isEmpty ? whole : parts.first(where: { part in
                SummaryCheck.follows(target?.text ?? "", with: part, known: known) &&
                    (target != nil || SummaryCheck.mentions(request, part)) &&
                    (SummaryCheck.asksToJoin(request) || !editable.contains {
                        $0.line != target?.line && SummaryCheck.borrows(target?.text ?? "", with: part, from: $0.text)
                    })
            }) else { continue }
            if text.isEmpty {
                // Só apaga quando o pedido fala em tirar algo.
                guard let target, SummaryCheck.asksToRemove(request) else { continue }
                copy[target.line] = nil
                removed = true
            } else if !SummaryCheck.sameWords(text, target?.text ?? ""),
                      target == nil || !SummaryCheck.asksToShorten(request) || text.count < target!.text.count {
                if let target {
                    copy[target.line] = target.marker + text
                } else {
                    guard !editable.contains(where: { $0.text == text }) else { continue }
                    // A linha nova segue o formato da última.
                    added.append((editable.last?.marker.replacing(/\d+[.)]\s+$/, with: "- ") ?? "- ") + text)
                }
                touched.insert(text)
            }
        }
        var result = copy.compactMap { $0 }
        if let last = editable.last {
            let place = copy[...last.line].compactMap { $0 }.count
            result.insert(contentsOf: added, at: place)
        } else {
            result += added
        }
        guard result.contains(where: { $0.contains(where: \.isLetter) }) else { return (markdown, [], false) }
        return (result.joined(separator: "\n"), touched, removed)
    }

    /// Aplica as correções seguras, pelo número da linha (a partir de 1); as outras são ignoradas.
    /// `keeping`: linhas que não devem ser corrigidas.
    func corrected(_ corrections: [(number: Int, text: String)], transcript: String, keeping: Set<String> = []) -> String {
        var copy = lines
        for correction in corrections where editable.indices.contains(correction.number - 1) {
            let target = editable[correction.number - 1]
            guard !keeping.contains(target.text) else { continue }
            let text = Self.clean(correction.text, number: correction.number, original: target.text)
            let own = Self.shorter(text).first { part in
                !editable.contains { $0.line != target.line && SummaryCheck.borrows(target.text, with: part, from: $0.text) }
            }
            guard let own, !own.isEmpty, own != target.text,
                  SummaryCheck.corrects(target.text, with: own, transcript: transcript) else { continue }
            copy[target.line] = target.marker + own
        }
        return copy.joined(separator: "\n")
    }
}

/// Um item da lista do resumo.
struct SummaryItem: Equatable {
    var text: String
    var task = false
    var done = false
    var markdown: String { task ? "- [\(done ? "x" : " ")] " + text : "- " + text }
}

/// O que o modelo propõe para um item: de quais itens atuais ele veio (nenhum = assunto novo).
struct ItemProposal {
    let origins: [Int]
    let text: String
    let task: Bool
}

/// O resumo como lista reorganizável. O que não é lista (parágrafos, imagens, títulos) fica onde está.
struct SummaryList {
    var head: [String] = []
    var items: [SummaryItem] = []
    var tail: [String] = []

    /// Os itens ainda abertos, na ordem em que o modelo os recebe (numerados a partir de 1).
    /// Os marcados não passam pelo modelo: continuam exatamente como estão.
    var open: [SummaryItem] { items.filter { !$0.done } }

    init(_ summary: String) {
        var ended = false
        for line in MarkdownBlock.separated(summary).components(separatedBy: "\n") {
            let item = Self.item(line)
            if let item, !ended {
                items.append(item)
            } else if items.isEmpty {
                head.append(line)
            } else if ended || !line.trimmingCharacters(in: .whitespaces).isEmpty {
                ended = true
                tail.append(line)
            }
        }
    }

    private static func item(_ line: String) -> SummaryItem? {
        switch MarkdownBlock.parse(line).first {
        case .task(_, let done, let text, _): return SummaryItem(text: text, task: true, done: done)
        case .bullet(_, let text): return SummaryItem(text: text)
        default: return nil
        }
    }

    var markdown: String {
        var lines = head
        while lines.last?.trimmingCharacters(in: .whitespaces).isEmpty == true { lines.removeLast() }
        if !lines.isEmpty { lines.append("") }
        lines += items.map(\.markdown)
        if !tail.isEmpty { lines += [""] + tail }
        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Aplica a proposta do modelo, ou devolve `nil` quando ela inventa números ou perde conteúdo.
    /// `items` são os itens novos, um por linha: o que o modelo deixar de fora volta no fim da lista.
    func reorganized(_ proposals: [ItemProposal], adding addition: String, items added: String = "") -> SummaryList? {
        let open = open
        let known = open.map(\.text).joined(separator: "\n") + "\n" + addition + "\n" + added
        var result = [SummaryItem]()
        var kept = [Int: String]()
        for proposal in proposals {
            let text = MarkdownBlock.plainItem(proposal.text)
            guard !text.isEmpty, !result.contains(where: { $0.text == text }) else { continue }
            let origins = proposal.origins.filter { open.indices.contains($0 - 1) }
            for origin in origins { kept[origin, default: ""] += " " + text }
            result.append(SummaryItem(text: text, task: proposal.task || origins.contains { open[$0 - 1].task }))
        }
        guard !result.isEmpty else { return nil }
        guard !SummaryCheck.inventsNumbers(source: known, summary: result.map(\.text).joined(separator: " ")) else { return nil }
        for (index, item) in open.enumerated() {
            if let text = kept[index + 1] {
                guard SummaryCheck.keeps(item.text, in: text) else { return nil }
            } else if !result.contains(where: { SummaryCheck.keeps(item.text, in: $0.text) }) {
                // O modelo esqueceu o item: ele volta como estava.
                result.insert(item, at: min(index, result.count))
            }
        }
        for line in added.components(separatedBy: "\n") {
            guard let item = Self.item(line) else { continue }
            if !SummaryCheck.keeps(item.text, in: result.map(\.text).joined(separator: " ")) { result.append(item) }
        }
        var copy = self
        copy.items = result + items.filter(\.done)
        return copy
    }
}

struct NoteDay: Identifiable {
    let id: Date
    let latest: Date
    var notes: [Note]

    static func grouped(_ notes: [Note], calendar: Calendar = .autoupdatingCurrent,
                        date: (Note) -> Date = { $0.date }) -> [NoteDay] {
        // Pela criação: editar, resumir ou classificar uma nota não muda o lugar dela na lista.
        let dated: [(note: Note, when: Date)] = notes.map { (note: $0, when: date($0)) }
        let ordered = dated.sorted { (lhs: (note: Note, when: Date), rhs: (note: Note, when: Date)) -> Bool in
            lhs.when == rhs.when ? lhs.note.id < rhs.note.id : lhs.when > rhs.when
        }
        var days = [NoteDay]()
        for (note, when) in ordered {
            let day = calendar.startOfDay(for: when)
            if days.last?.id == day {
                days[days.count - 1].notes.append(note)
            } else {
                days.append(NoteDay(id: day, latest: when, notes: [note]))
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
    /// Mídia já enviada ao VPS: nome no servidor → assinatura do arquivo local enviado.
    var media: [String: String]?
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
    var meta: NoteMeta { NoteMeta.header(body) }
    /// Corpo sem o cabeçalho YAML.
    var content: String { NoteMeta.split(body).rest }
    var category: NoteCategory? { meta.kind }
    /// Nota com algo a concluir: uma tarefa, ou qualquer nota com caixas de marcar ou já concluída.
    /// É a que mostra o círculo; pelo arraste e pelo menu, toda nota pode ser concluída.
    var isCompletable: Bool { category == .tarefa || isCompleted || MarkdownBlock.hasTasks(content) }
    /// Nota marcada como concluída por inteiro.
    var isCompleted: Bool { meta.completed != nil }

    /// Conclui ou reabre a nota inteira, sem mexer nos itens.
    mutating func setCompleted(_ done: Bool) {
        set { $0.completed = done ? ($0.completed ?? Date().formatted(.iso8601)) : nil }
    }

    /// Conclusão pedida pelo usuário: concluir marca todos os itens; reabrir desmarca todos.
    mutating func complete(_ done: Bool) {
        let (value, rest) = NoteMeta.split(body)
        body = value.join(MarkdownBlock.setAllTasks(in: rest, done: done))
        setCompleted(done)
    }

    /// Em notas de tarefa, cada item de lista vira uma caixa de marcar ("- [ ] ").
    /// No texto resumido, só o resumo muda; a transcrição fica como foi dita.
    mutating func convertToTasks() {
        if var parts = SummarizedBody(body) {
            parts.summary = MarkdownBlock.tasksFromBullets(parts.summary)
            body = parts.markdown
        } else {
            let (value, rest) = NoteMeta.split(body)
            body = value.join(MarkdownBlock.tasksFromBullets(rest))
        }
    }

    /// Marca ou desmarca um item. Marcar o último pendente conclui a nota; desmarcar um item a reabre.
    mutating func toggleTask(line: Int, inTranscript: Bool) {
        var before = ""
        var after = ""
        if var parts = SummarizedBody(body) {
            before = inTranscript ? parts.transcript : parts.summary
            after = MarkdownBlock.toggleTask(in: before, line: line)
            if inTranscript { parts.transcript = after } else { parts.summary = after }
            body = parts.markdown
        } else {
            let (value, rest) = NoteMeta.split(body)
            before = rest
            after = MarkdownBlock.toggleTask(in: rest, line: line)
            body = value.join(after)
        }
        guard after != before else { return }
        let tasks = MarkdownBlock.parse(SummarizedBody(body).map { $0.summary + "\n" + $0.transcript } ?? content)
            .compactMap { block -> Bool? in if case .task(_, let done, _, _) = block { return done } else { return nil } }
        guard !tasks.isEmpty else { return }
        if tasks.allSatisfy({ $0 }) { setCompleted(true) } else if isCompleted { setCompleted(false) }
    }

    /// Apaga uma tarefa. Não conclui nem reabre a nota: só o item sai.
    mutating func deleteTask(line: Int, inTranscript: Bool) {
        if var parts = SummarizedBody(body) {
            if inTranscript { parts.transcript = MarkdownBlock.deleteTask(in: parts.transcript, line: line) }
            else { parts.summary = MarkdownBlock.deleteTask(in: parts.summary, line: line) }
            body = parts.markdown
        } else {
            let (value, rest) = NoteMeta.split(body)
            body = value.join(MarkdownBlock.deleteTask(in: rest, line: line))
        }
    }

    /// Data da nota na lista: a criação registrada no cabeçalho ou, sem ela, a criação local.
    var date: Date { meta.date ?? created }
    /// Linha que resume a nota na lista: a síntese gerada ou, sem ela, a primeira linha útil.
    var gist: String? { meta.line ?? preview }

    /// Linhas úteis para a lista: no resumo aceito, começa pelo resumo; marcadores de título Markdown são omitidos.
    var lines: [String] {
        let text = SummarizedBody(body).map { $0.summary + "\n" + $0.transcript } ?? content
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
            .filter { !$0.isEmpty && !$0.hasPrefix("![") }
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
    var summarySource: String { SummarizedBody(body)?.transcript ?? content }

    /// Acrescenta um novo trecho ditado ao fim da transcrição (ou do texto), sem reescrever o que já existe.
    mutating func append(transcript addition: String) {
        let text = addition.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        if var parts = SummarizedBody(body) {
            parts.transcript = parts.transcript.trimmingCharacters(in: .whitespacesAndNewlines) + "\n\n" + text
            body = parts.markdown
        } else {
            let current = content.trimmingCharacters(in: .whitespacesAndNewlines)
            body = meta.join(current.isEmpty ? text : current + "\n\n" + text)
        }
    }

    /// Acrescenta itens ao fim do resumo, preservando o que foi marcado ou editado.
    mutating func append(summary items: String) {
        let text = items.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, var parts = SummarizedBody(body) else { return }
        let lines = MarkdownBlock.separated(text).split(whereSeparator: { $0.isNewline }).map { line -> String in
            let value = line.trimmingCharacters(in: .whitespaces)
            return value.hasPrefix("- ") || value.hasPrefix("* ") ? value : "- " + value
        }
        parts.summary = parts.summary.trimmingCharacters(in: .whitespacesAndNewlines) + "\n" + lines.joined(separator: "\n")
        body = parts.markdown
        reopenIfPending()
    }

    /// Troca o resumo por uma versão reorganizada, só se ele ainda for o que o modelo leu.
    @discardableResult
    mutating func replace(summary old: String, with new: String) -> Bool {
        guard var parts = SummarizedBody(body), parts.summary == old, !deleted else { return false }
        parts.summary = new
        body = parts.markdown
        if category == .tarefa { convertToTasks() }
        reopenIfPending()
        return true
    }

    var headline: Headline {
        get { Headline(title: title, line: meta.line) }
        set {
            title = newValue.title
            if newValue.line != meta.line { set { $0.line = newValue.line } }
        }
    }

    /// Uma nota concluída que ganhou algo a fazer volta a ficar aberta.
    private mutating func reopenIfPending() {
        guard isCompleted, let summary = SummarizedBody(body)?.summary else { return }
        let pending = MarkdownBlock.parse(summary).contains { if case .task(_, false, _, _) = $0 { return true } else { return false } }
        if pending { setCompleted(false) }
    }

    /// Troca a categoria e a linha-resumo sem tocar no texto.
    mutating func set(meta change: (inout NoteMeta) -> Void) {
        var (value, rest) = NoteMeta.split(body)
        change(&value)
        if !value.isEmpty, value.created == nil { value.created = created.formatted(.iso8601) }
        body = value.join(rest)
    }

    /// O corpo com outra linha-resumo (o "resuminho" da lista). Vazia, a linha sai do cabeçalho.
    func body(line: String) -> String {
        let value = NoteMeta(line: line).line
        guard value != meta.line else { return body }
        var copy = self
        copy.set { $0.line = value }
        return copy.body
    }

    /// Aplica o resumo se a nota não mudou desde a geração; o título do usuário é preservado.
    mutating func apply(summary proposal: NoteSummary) throws {
        guard proposal.version == version, proposal.source == summarySource, !deleted else {
            throw Notice("A nota mudou. Gere um novo resumo para preservar suas edições.")
        }
        if title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { title = proposal.title }
        // A categoria escolhida pela pessoa prevalece; a linha-resumo acompanha o novo resumo.
        var meta = self.meta
        meta.category = meta.category ?? proposal.meta.category
        meta.line = proposal.meta.line ?? meta.line
        meta.created = meta.created ?? created.formatted(.iso8601)
        body = SummarizedBody(summary: MarkdownBlock.separated(proposal.text), transcript: proposal.source, meta: meta).markdown
        if meta.kind == .tarefa { convertToTasks() }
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
    /// Enviar áudio e imagens para a pasta de cada nota no VPS (padrão: sim).
    var sendMedia: Bool?
    /// Itens das notas de tarefa já convertidos em caixas de marcar (migração única).
    var tasksConverted: Bool?
    /// Categorias criadas neste aparelho que ainda não têm notas (as usadas viajam com as notas).
    var categories: [String]?
    var uploadsMedia: Bool { sendMedia ?? true }
}

/// Blocos de Markdown que a nota renderiza. O texto continua sendo Markdown comum.
enum MarkdownBlock: Equatable {
    case heading(Int, String)
    case bullet(Int, String)
    case numbered(Int, String, String)
    /// Tarefa "- [ ]" ou "- [x]"; `line` é o índice da linha no texto, para marcar e desmarcar.
    case task(Int, Bool, String, line: Int)
    case paragraph(String)
    /// Imagem "![descrição](imagens/arquivo.jpg)" numa linha própria.
    case image(String, String)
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
            if line.hasPrefix("!["), line.hasSuffix(")"), let middle = line.range(of: "]("),
               middle.lowerBound > line.index(line.startIndex, offsetBy: 1) {
                let alt = String(line[line.index(line.startIndex, offsetBy: 2)..<middle.lowerBound])
                let path = String(line[middle.upperBound..<line.index(before: line.endIndex)])
                if !path.isEmpty, !path.contains("://") {
                    blocks.append(.image(alt, path))
                    continue
                }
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

    /// Itens de lista ("- ", "* ", "+ ", "• ") viram tarefas "- [ ] "; tarefas e o resto ficam como estão.
    static func tasksFromBullets(_ text: String) -> String {
        text.components(separatedBy: "\n").map { raw -> String in
            let indent = raw.prefix { $0 == " " || $0 == "\t" }
            let line = raw.dropFirst(indent.count)
            guard let marker = ["- ", "* ", "+ ", "• "].first(where: { line.hasPrefix($0) }) else { return raw }
            let rest = line.dropFirst(marker.count)
            let lower = rest.lowercased()
            if lower.hasPrefix("[ ] ") || lower.hasPrefix("[x] ") || rest.trimmingCharacters(in: .whitespaces).isEmpty {
                return raw
            }
            return indent + "- [ ] " + rest
        }.joined(separator: "\n")
    }

    /// O modelo às vezes devolve vários itens numa linha só ("- A. - B. - [ ] C"). Cada um ganha a sua.
    static func separated(_ text: String) -> String {
        text.components(separatedBy: "\n").map { line -> String in
            switch parse(line).first {
            case .task, .bullet: break
            default: return line
            }
            let start = line.index(line.startIndex, offsetBy: min(6, line.count))
            let split = line[start...].replacing(/\s+(?=[-*•] \[[ xX]\] )/, with: "\n")
                .replacing(/(?<end>[.!?;:…])\s+(?=[-*•] \p{Lu})/) { "\($0.output.end)\n" }
            return String(line[..<start] + split)
        }.joined(separator: "\n")
    }

    /// O texto de um item, sem marcador nem quebras de linha.
    static func plainItem(_ text: String) -> String {
        var value = text.split(whereSeparator: \.isNewline).joined(separator: " ").trimmingCharacters(in: .whitespaces)
        for marker in ["- [ ] ", "- [x] ", "- [X] ", "- ", "* ", "• "] where value.hasPrefix(marker) {
            value = String(value.dropFirst(marker.count)).trimmingCharacters(in: .whitespaces)
            break
        }
        return value
    }

    static func hasTasks(_ text: String) -> Bool {
        text.contains("[") && parse(text).contains { if case .task = $0 { return true } else { return false } }
    }

    /// Marca ou desmarca todas as caixas do texto, sem tocar no resto.
    static func setAllTasks(in text: String, done: Bool) -> String {
        text.components(separatedBy: "\n").map { raw -> String in
            let indent = raw.prefix { $0 == " " || $0 == "\t" }
            let line = raw.dropFirst(indent.count)
            guard let marker = ["- ", "* ", "+ "].first(where: { line.hasPrefix($0) }) else { return raw }
            let rest = line.dropFirst(marker.count)
            guard rest.hasPrefix("[ ] ") || rest.hasPrefix("[x] ") || rest.hasPrefix("[X] ") else { return raw }
            return indent + marker + (done ? "[x] " : "[ ] ") + rest.dropFirst(4)
        }.joined(separator: "\n")
    }

    /// Alterna "- [ ]" e "- [x]" na linha indicada, sem tocar no resto do texto.
    static func deleteTask(in text: String, line: Int) -> String {
        var lines = text.components(separatedBy: "\n")
        guard lines.indices.contains(line), case .task = parse(lines[line]).first else { return text }
        lines.remove(at: line)
        return lines.joined(separator: "\n")
    }

    /// Cada bloco com uma identidade que não depende da posição nem de estar marcado: apagar um item não
    /// confunde a tela sobre quem são os outros.
    static func identified(_ blocks: [MarkdownBlock]) -> [(id: String, block: MarkdownBlock)] {
        var seen = [String: Int]()
        return blocks.map { block in
            let key: String
            switch block {
            case .task(_, _, let text, _): key = "tarefa " + text
            default: key = "\(block)"
            }
            seen[key, default: 0] += 1
            return ("\(key) \(seen[key] ?? 0)", block)
        }
    }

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
