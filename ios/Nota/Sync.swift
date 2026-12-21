import CryptoKit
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
        else { throw Notice("Informe a chave de acesso em Ajustes ou desbloqueie o iPhone.") }
        return token
    }

    static func store(_ token: String, origin: String) throws {
        guard !token.isEmpty, token.utf8.allSatisfy({ (33...126).contains($0) }) else {
            throw Notice("Confira a chave de acesso: ela não tem espaços.")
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
        guard result == errSecSuccess else { throw Notice("Não foi possível guardar a chave de acesso.") }
    }

    static func forget(_ origin: String) throws {
        let status = SecItemDelete(query(origin) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else {
            throw Notice("Não foi possível remover a chave de acesso.")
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

    struct MediaFile: Decodable {
        let name: String
        let size: Int
        let sha256: String?
    }

    let origin: String
    private let token: String
    private let session: URLSession
    private let uploads: URLSession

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
        let media = config.copy() as! URLSessionConfiguration
        media.timeoutIntervalForRequest = 60
        media.timeoutIntervalForResource = 1800
        // No Modo de Dados Reduzido, áudio e imagens esperam outra rede.
        media.allowsConstrainedNetworkAccess = false
        uploads = URLSession(configuration: media, delegate: NoRedirects(), delegateQueue: nil)
    }

    func close() {
        session.invalidateAndCancel()
        uploads.invalidateAndCancel()
    }

    func media(of id: String) async throws -> [MediaFile] {
        struct Listing: Decodable { let files: [MediaFile] }
        let (status, data) = try await request("/v1/media/" + id)
        guard status == 200 else { throw Notice.invalid }
        return try JSONDecoder().decode(Listing.self, from: data).files
    }

    func upload(_ file: URL, as name: String, of id: String, sha256: String) async throws {
        guard let url = URL(string: origin + "/v1/media/" + id + "/" + name) else { throw Notice.invalid }
        var request = URLRequest(url: url)
        request.httpMethod = "PUT"
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/octet-stream", forHTTPHeaderField: "Content-Type")
        request.setValue(sha256, forHTTPHeaderField: "X-Content-SHA256")
        let (_, response) = try await uploads.upload(for: request, fromFile: file)
        guard let http = response as? HTTPURLResponse else { throw Notice.invalid }
        switch http.statusCode {
        case 200: return
        case 401, 403: throw Notice("O servidor recusou a chave de acesso. Troque-a em Ajustes.")
        case 413: throw Notice("Um áudio passou do limite do servidor e ficou só no aparelho.")
        default: throw Notice("O envio do áudio ou das imagens falhou (HTTP \(http.statusCode)). Tentaremos de novo.")
        }
    }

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
        case 401, 403: throw Notice("O servidor recusou a chave de acesso. Troque-a em Ajustes.")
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
        if db.settings.uploadsMedia {
            try await MediaSync.run(db, api: api, refresh: refresh)
        }
    }
}

/// Envio do áudio (juntado num único audio.m4a) e das imagens para a pasta de cada nota no VPS.
/// Só reenvia o que mudou desde o último envio; o texto já foi sincronizado antes.
@MainActor
enum MediaSync {
    struct Item {
        let name: String
        let signature: String
        /// Trechos de áudio a juntar, ou o arquivo pronto (imagem).
        let clips: [URL]
        let file: URL?
    }

    nonisolated static func items(in folder: URL) -> [Item] {
        var items = [Item]()
        let manager = FileManager.default
        // Só a listagem da pasta (nome e tamanho): abrir cada trecho de áudio a cada sincronização custa caro.
        let clips = ((try? Clips.files(in: folder)) ?? []).filter {
            ((try? $0.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) > 0
        }
        if !clips.isEmpty {
            let signature = clips.map { url in
                let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
                return url.lastPathComponent + ":" + String(size)
            }.joined(separator: ",")
            items.append(Item(name: "audio.m4a", signature: digest(Data(signature.utf8)), clips: clips, file: nil))
        }
        let images = folder.appendingPathComponent("imagens", isDirectory: true)
        let names = (try? manager.contentsOfDirectory(atPath: images.path)) ?? []
        for name in names.sorted() where name.range(of: #"^[A-Za-z0-9_-]{1,64}\.(jpg|jpeg|png|heic|webp)$"#,
                                                     options: .regularExpression) != nil {
            let url = images.appendingPathComponent(name)
            let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
            items.append(Item(name: "imagens/" + name, signature: String(size), clips: [], file: url))
        }
        return items
    }

    nonisolated static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    nonisolated static func digest(file: URL) throws -> String {
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        var hasher = SHA256()
        while let chunk = try handle.read(upToCount: 1 << 20), !chunk.isEmpty { hasher.update(data: chunk) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    static func run(_ db: Ledger, api: SyncAPI, refresh: () -> Void) async throws {
        for id in Array(db.notes.keys).sorted() {
            try Task.checkCancellation()
            guard let note = db.notes[id], note.rev > 0, note.conflict == nil,
                  note.voice?.state != .recording, note.voice?.state != .processing else { continue }
            let folder = db.audioDirectory(id)
            let pending = await Task.detached { items(in: folder) }.value
                .filter { note.media?[$0.name] != $0.signature }
            guard !pending.isEmpty else { continue }
            for item in pending {
                try Task.checkCancellation()
                let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("envio-\(newID()).m4a")
                defer { try? FileManager.default.removeItem(at: scratch) }
                let (file, sha) = try await Task.detached(priority: .utility) { () throws -> (URL, String) in
                    if let file = item.file { return (file, try digest(file: file)) }
                    let readable = item.clips.filter(Clips.isReadable)
                    guard !readable.isEmpty else { throw Notice.noSpeech }
                    try Clips.compress(readable, to: scratch)
                    return (scratch, try digest(file: scratch))
                }.value
                try await api.upload(file, as: item.name, of: id, sha256: sha)
                try db.update(id) { current in
                    var sent = current.media ?? [:]
                    sent[item.name] = item.signature
                    current.media = sent
                }
                refresh()
            }
        }
    }
}
