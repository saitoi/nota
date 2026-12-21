#if canImport(FluidAudio)
import CoreML
import FluidAudio
import Foundation

/// Comparação de modelos de transcrição no iPhone (só usada pelos testes).
/// Cada modelo é baixado uma vez para Application Support/Lab e carregado um de cada vez.
enum LabModel: String, CaseIterable, Sendable {
    case whisperTurbo = "whisper-turbo"
    case whisperDistilPtBR = "whisper-distil-ptbr"
    case cohereNano = "cohere-nano"
    case apple = "apple"
    case parakeetV3 = "parakeet-v3"
    case parakeetUltra = "parakeet-ultra"
    case parakeetPtBR = "parakeet-ptbr"
    case nemotronStreaming = "nemotron-streaming"
}

actor TranscriptionLab {
    static let root: URL = {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appendingPathComponent("Lab", isDirectory: true)
    }()

    private let model: LabModel
    private var cohere: EmbeddedCohere?
    private var parakeet: AsrManager?
    private var nemotron: StreamingNemotronMultilingualAsrManager?
    private var whisperFile: URL?

    init(_ model: LabModel) {
        self.model = model
    }

    /// Baixa (se preciso) e carrega o modelo; devolve os segundos gastos baixando.
    @discardableResult
    func prepare() async throws -> Double {
        let downloadStart = Date()
        try await download()
        let downloading = Date().timeIntervalSince(downloadStart)
        try await load()
        return downloading
    }

    private func download() async throws {
        try FileManager.default.createDirectory(at: Self.root, withIntermediateDirectories: true)
        switch model {
        case .whisperDistilPtBR:
            try await Self.fetch("JoaoZaokk/distil-whisper-large-v3-ptbr-ggml",
                                 files: ["ggml-distil-whisper-large-v3-ptbr-q5_0.bin"], into: Self.root)
        case .cohereNano:
            if !EmbeddedCohere.downloaded { try await EmbeddedCohere.download { _ in } }
        case .parakeetV3, .parakeetUltra:
            _ = try await AsrModels.download(version: model == .parakeetV3 ? .v3 : .ultra)
        case .parakeetPtBR:
            try await Self.fetchTree("neoemu/parakeet-tdt-0.6b-v3-ptBR-coreml",
                                     into: Self.root.appendingPathComponent("parakeet-tdt-0.6b-v3-ptBR", isDirectory: true))
        case .nemotronStreaming:
            nemotronFolder = try await StreamingNemotronMultilingualAsrManager.downloadVariant(languageCode: "pt-BR")
        case .apple:
            try await LocalSpeech.installApple()
        case .whisperTurbo:
            break
        }
    }

    private var nemotronFolder: URL?

    private func load() async throws {
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        var root = Self.root
        try? root.setResourceValues(values)
        switch model {
        case .whisperTurbo:
            whisperFile = LocalSpeech.bundledWhisper
        case .whisperDistilPtBR:
            whisperFile = Self.root.appendingPathComponent("ggml-distil-whisper-large-v3-ptbr-q5_0.bin")
        case .cohereNano:
            let engine = EmbeddedCohere()
            _ = try await engine.load()
            cohere = engine
        case .apple:
            break
        case .parakeetV3, .parakeetUltra:
            let models = try await AsrModels.downloadAndLoad(version: model == .parakeetV3 ? .v3 : .ultra)
            let manager = AsrManager(config: .default)
            try await manager.loadModels(models)
            parakeet = manager
        case .parakeetPtBR:
            let folder = Self.root.appendingPathComponent("parakeet-tdt-0.6b-v3-ptBR", isDirectory: true)
            let models = try AsrModels.loadLocal(from: folder, version: .v3)
            let manager = AsrManager(config: .default)
            try await manager.loadModels(models)
            parakeet = manager
        case .nemotronStreaming:
            guard let nemotronFolder else { throw Notice("Nemotron não baixado.") }
            let manager = StreamingNemotronMultilingualAsrManager()
            try await manager.loadModels(from: nemotronFolder)
            await manager.setLanguage("pt-BR")
            nemotron = manager
        }
    }

    func transcribe(_ folder: URL) async throws -> String {
        switch model {
        case .whisperTurbo, .whisperDistilPtBR:
            guard let whisperFile else { throw Notice("Modelo Whisper ausente.") }
            return try await EmbeddedWhisper.shared.transcribe(folder, model: whisperFile, command: false).text
        case .cohereNano:
            guard let cohere else { throw Notice("Cohere não carregado.") }
            return try await cohere.transcribe(folder).text
        case .apple:
            return try await LocalSpeech.transcribeWithApple(folder)
        case .parakeetV3, .parakeetUltra, .parakeetPtBR:
            guard let parakeet else { throw Notice("Parakeet não carregado.") }
            var state = TdtDecoderState.make()
            return try await parakeet.transcribe(Self.samples(folder), decoderState: &state, language: .portuguese).text
        case .nemotronStreaming:
            guard let nemotron else { throw Notice("Nemotron não carregado.") }
            await nemotron.reset()
            await nemotron.setLanguage("pt-BR")
            _ = try await nemotron.process(samples: Self.samples(folder))
            return try await nemotron.finish()
        }
    }

    private static func samples(_ folder: URL) throws -> [Float] {
        try Clips.readable(in: folder).files.flatMap { try AudioSamples.read($0) }
    }

    /// Baixa arquivos de um repositório público do Hugging Face, pulando os que já existem.
    static func fetch(_ repo: String, files: [String], into folder: URL) async throws {
        for name in files {
            let target = folder.appendingPathComponent(name)
            if FileManager.default.fileExists(atPath: target.path) { continue }
            try FileManager.default.createDirectory(at: target.deletingLastPathComponent(), withIntermediateDirectories: true)
            let source = URL(string: "https://huggingface.co/\(repo)/resolve/main/\(name)")!
            let (temporary, response) = try await URLSession.shared.download(from: source)
            guard (response as? HTTPURLResponse)?.statusCode == 200 else {
                throw Notice("Falha ao baixar \(name).")
            }
            try FileManager.default.moveItem(at: temporary, to: target)
        }
    }

    /// Todos os arquivos do repositório (menos documentação), mantendo as pastas .mlmodelc.
    static func fetchTree(_ repo: String, into folder: URL) async throws {
        let listing = URL(string: "https://huggingface.co/api/models/\(repo)/tree/main?recursive=true")!
        let (data, _) = try await URLSession.shared.data(from: listing)
        struct Entry: Decodable { let type: String; let path: String }
        let files = try JSONDecoder().decode([Entry].self, from: data)
            .filter { $0.type == "file" && !$0.path.hasSuffix(".md") && !$0.path.hasPrefix(".") && !$0.path.hasSuffix(".png") }
            .map(\.path)
        try await fetch(repo, files: files, into: folder)
    }

    /// Apaga os modelos baixados para a comparação (o Cohere dos Ajustes fica).
    static func clean() throws {
        if FileManager.default.fileExists(atPath: root.path) { try FileManager.default.removeItem(at: root) }
        let models = MLModelConfigurationUtils.defaultModelsDirectory()
        for name in (try? FileManager.default.contentsOfDirectory(atPath: models.path)) ?? []
        where name.hasPrefix("parakeet") || name.hasPrefix("nemotron") {
            try FileManager.default.removeItem(at: models.appendingPathComponent(name))
        }
    }
}
#endif
