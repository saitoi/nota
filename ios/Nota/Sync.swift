import Foundation
import Security

enum TokenVault {
    private static func query(_ origin: String) -> [String: Any] {
        [kSecClass as String: kSecClassGenericPassword,
         kSecAttrService as String: (Bundle.main.bundleIdentifier ?? "Nota") + ".sync",
         kSecAttrAccount as String: origin]
    }

    static func read(_ origin: String) throws -> String {
        var request = query(origin)
        request[kSecReturnData as String] = true
        request[kSecMatchLimit as String] = kSecMatchLimitOne
        var result: CFTypeRef?
        guard SecItemCopyMatching(request as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, let token = String(data: data, encoding: .utf8), !token.isEmpty
        else { throw Notice("Informe o token deste iPhone nos Ajustes ou desbloqueie o aparelho.") }
        return token
    }

    static func store(_ token: String, origin: String) throws {
        guard !token.isEmpty, token.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw Notice("Confira o token. Não use espaços ou quebras de linha.")
        }
        let key = query(origin)
        let attributes: [String: Any] = [
            kSecValueData as String: Data(token.utf8),
            kSecAttrAccessible as String: kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        ]
        var result = SecItemUpdate(key as CFDictionary, attributes as CFDictionary)
        if result == errSecItemNotFound {
            result = SecItemAdd(key.merging(attributes) { _, new in new } as CFDictionary, nil)
        }
        guard result == errSecSuccess else { throw Notice("Não foi possível guardar o token nas Chaves.") }
    }

    static func forget(_ origin: String) throws {
        let status = SecItemDelete(query(origin) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw Notice("Não foi possível remover o token das Chaves.")
        }
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

struct SyncAPI {
    struct Reply: Decodable {
        let error: String?
        let note: RemoteNote?
    }

    let origin: String
    private let token: String
    private let session: URLSession

    static func validate(_ value: String) throws -> String {
        let cleaned = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var parts = URLComponents(string: cleaned),
              let host = parts.host?.lowercased(), !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil, parts.fragment == nil,
              parts.path.isEmpty || parts.path == "/", !cleaned.contains("\\"),
              (1...65535).contains(parts.port ?? 443),
              parts.scheme?.lowercased() == "https" ||
                (parts.scheme?.lowercased() == "http" && ["127.0.0.1", "localhost", "[::1]", "::1"].contains(host))
        else { throw Notice("Use somente a origem HTTPS, como https://notas.exemplo.com. HTTP exige loopback local.") }
        parts.scheme = parts.scheme?.lowercased()
        parts.path = ""
        guard let url = parts.url, let encodedHost = url.host?.lowercased(),
              parts.scheme == "https" || ["127.0.0.1", "localhost", "[::1]", "::1"].contains(encodedHost)
        else { throw Notice("Endereço inválido.") }
        return url.absoluteString
    }

    init(origin: String, token: String) throws {
        self.origin = try Self.validate(origin)
        self.token = token
        let config = URLSessionConfiguration.ephemeral
        config.timeoutIntervalForRequest = 12
        config.timeoutIntervalForResource = 35
        config.httpCookieStorage = nil
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.httpShouldSetCookies = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: config, delegate: NoRedirects(), delegateQueue: nil)
    }

    func close() { session.invalidateAndCancel() }

    private func request(_ path: String, operation: Operation? = nil) async throws -> (Int, Data) {
        guard let url = URL(string: origin + path) else { throw Notice.invalid }
        var request = URLRequest(url: url)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        if let operation {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
            request.httpMethod = "POST"
            request.setValue("application/json; charset=utf-8", forHTTPHeaderField: "Content-Type")
            request.httpBody = try encoder.encode(operation)
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw Notice.invalid }
        switch http.statusCode {
        case 200, 409: return (http.statusCode, data)
        case 401, 403: throw Notice("O servidor recusou o token. Atualize-o em Ajustes.")
        case 300...399: throw Notice("O servidor tentou redirecionar a conexão. Confira a origem.")
        default: throw Notice("O servidor retornou HTTP \(http.statusCode). A fila foi preservada.")
        }
    }

    func send(_ operation: Operation) async throws -> (RemoteNote, Bool) {
        let (status, data) = try await request("/v1/operations", operation: operation)
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        guard let note = reply.note, (status == 200 && reply.error == nil) ||
            (status == 409 && reply.error == "conflict") else {
            throw Notice("O servidor não reconheceu a operação ou a base. A fila foi preservada.")
        }
        return (note, status == 409)
    }

    func pull(from cursor: Int) async throws -> ChangePage {
        let (status, data) = try await request("/v1/changes?cursor=\(cursor)&limit=100")
        guard status == 200 else {
            throw Notice("O servidor recusou o cursor. Verifique a restauração do histórico antes de continuar.")
        }
        return try JSONDecoder().decode(ChangePage.self, from: data)
    }
}

@MainActor
enum Synchronizer {
    static func run(_ db: Ledger, refresh: () -> Void) async throws {
        let origin = db.settings.origin
        let api = try SyncAPI(origin: origin, token: TokenVault.read(origin))
        defer { api.close() }
        for id in Array(db.notes.keys).sorted() {
            try Task.checkCancellation()
            guard let operation = try db.prepare(id) else { continue }
            let (answer, rejected) = try await api.send(operation)
            try db.update(id) { try $0.acknowledge(operation, with: answer, rejected: rejected) }
            refresh()
        }
        while true {
            try Task.checkCancellation()
            let page = try await api.pull(from: db.settings.cursor)
            try db.apply(page)
            refresh()
            if !page.hasMore { break }
        }
        try db.configure { $0.lastSuccess = Date() }
        refresh()
    }
}
