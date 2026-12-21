import AVFoundation
import Speech

/// Divisão do áudio em lotes para o Whisper, sem depender do modelo.
enum WhisperBatch {
    static let rate = 16_000
    static let limit = rate * 30
    private static let window = rate / 10

    /// Ponto de corte com menor energia nos últimos 5 s antes do limite,
    /// para não partir uma palavra ao meio entre dois lotes.
    static func cut(_ samples: [Float], limit: Int = limit) -> Int {
        guard samples.count > limit else { return samples.count }
        let start = max(0, limit - rate * 5)
        var best = limit
        var lowest = Float.greatestFiniteMagnitude
        var position = start
        while position + window <= limit {
            let energy = rms(samples, position, position + window)
            if energy < lowest {
                lowest = energy
                best = position + window / 2
            }
            position += window / 2
        }
        return best
    }

    static func rms(_ samples: [Float], _ start: Int, _ end: Int) -> Float {
        guard end > start else { return 0 }
        var sum: Float = 0
        for index in start..<end { sum += samples[index] * samples[index] }
        return (sum / Float(end - start)).squareRoot()
    }

    /// Lote praticamente silencioso: o Whisper tende a inventar frases nesses casos.
    static func silent(_ samples: ArraySlice<Float>) -> Bool {
        guard !samples.isEmpty else { return true }
        var peak: Float = 0
        var sum: Float = 0
        for value in samples {
            peak = max(peak, abs(value))
            sum += value * value
        }
        return peak < 0.01 || (sum / Float(samples.count)).squareRoot() < 0.0015
    }

    /// Frases que o Whisper costuma produzir sobre ruído ou silêncio em português.
    private static let phantoms = ["legendas pela comunidade amara.org", "legendado pela comunidade amara.org",
                                   "obrigado por assistir", "inscreva-se no canal"]

    static func clean(_ text: String) -> String {
        var lines = [String]()
        for raw in text.split(whereSeparator: { $0.isNewline }) {
            let line = raw.split(whereSeparator: { $0 == " " || $0 == "\t" }).joined(separator: " ")
            let key = line.lowercased().trimmingCharacters(in: .punctuationCharacters.union(.whitespaces))
            if key.isEmpty || phantoms.contains(key) { continue }
            lines.append(line)
        }
        return lines.joined(separator: "\n")
    }
}

/// Trechos gravados convertidos para 16 kHz mono, o formato dos modelos locais.
enum AudioSamples {
    static func read(_ clip: URL) throws -> [Float] {
        let file = try AVAudioFile(forReading: clip)
        guard file.length > 0, file.length <= Int64(file.processingFormat.sampleRate * 60),
              let input = AVAudioPCMBuffer(pcmFormat: file.processingFormat,
                                          frameCapacity: AVAudioFrameCount(file.length)),
              let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16000,
                                         channels: 1, interleaved: false),
              let converter = AVAudioConverter(from: file.processingFormat, to: format),
              let output = AVAudioPCMBuffer(pcmFormat: format,
                  frameCapacity: AVAudioFrameCount(ceil(Double(file.length) * 16000 / file.processingFormat.sampleRate)) + 64)
        else { throw Notice("Trecho de áudio incompatível com a transcrição local.") }
        try file.read(into: input)
        var supplied = false
        var error: NSError?
        let status = converter.convert(to: output, error: &error) { _, state in
            if supplied { state.pointee = .endOfStream; return nil }
            supplied = true
            state.pointee = .haveData
            return input
        }
        guard status != .error, error == nil, let channel = output.floatChannelData?[0] else {
            throw Notice("Não foi possível converter o áudio. Os trechos originais estão preservados.")
        }
        return Array(UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
    }
}

#if canImport(whisper)
import whisper

actor EmbeddedWhisper {
    static let shared = EmbeddedWhisper()
    /// O modelo (~550 MB) fica carregado enquanto o assistente está aberto e por um minuto depois do
    /// último uso; cada transcrição tem o próprio estado, então um pedido ao assistente pode passar
    /// entre dois lotes de uma nota longa.
    private var context: OpaquePointer?
    private var loaded: URL?
    private var users = 0
    private var pins = 0
    private var release: Task<Void, Never>?

    private func load(_ model: URL) throws -> OpaquePointer {
        release?.cancel()
        release = nil
        if let context, loaded == model { return context }
        if let context { whisper_free(context) }
        whisper_log_set({ _, _, _ in }, nil)
        var configuration = whisper_context_default_params()
        #if targetEnvironment(simulator)
        configuration.use_gpu = false
        #endif
        guard let fresh = whisper_init_from_file_with_params(model.path, configuration) else {
            throw Notice("Não foi possível preparar a transcrição no aparelho.")
        }
        context = fresh
        loaded = model
        return fresh
    }

    private func idle() {
        guard users == 0, pins == 0, context != nil else { return }
        release?.cancel()
        release = Task {
            try? await Task.sleep(for: .seconds(60))
            guard !Task.isCancelled else { return }
            self.unload()
        }
    }

    private func unload() {
        guard users == 0, pins == 0, let context else { return }
        whisper_free(context)
        self.context = nil
        loaded = nil
    }

    func pin(_ on: Bool, model: URL) {
        if on {
            pins += 1
            _ = try? load(model)
        } else {
            pins = max(0, pins - 1)
            idle()
        }
    }

    func transcribe(_ folder: URL, model: URL, command: Bool) async throws -> (text: String, damaged: Bool) {
        let context = try load(model)
        users += 1
        defer {
            users -= 1
            idle()
        }
        guard let state = whisper_init_state(context) else {
            throw Notice("Não foi possível preparar a transcrição local.")
        }
        defer { whisper_free_state(state) }
        let clips = try Clips.readable(in: folder)
        var samples = [Float]()
        var transcript = ""
        var first = true
        func recognize(_ count: Int) async throws {
            guard count > 0 else { return }
            defer { samples.removeFirst(count) }
            if WhisperBatch.silent(samples[..<count]) { return }
            try Task.checkCancellation()
            var parameters = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
            parameters.print_realtime = false
            parameters.print_progress = false
            parameters.print_timestamps = false
            parameters.print_special = false
            parameters.translate = false
            parameters.suppress_nst = true
            // Mantém o texto do lote anterior como contexto, para frases cortadas entre lotes.
            parameters.no_context = command
            parameters.n_threads = Int32(max(1, min(4, ProcessInfo.processInfo.processorCount - 2)))
            // O prompt inicial orienta pontuação e grafia do português do Brasil.
            let prompt = first ? (command ? "Pedido ao assistente de notas, em português do Brasil."
                                          : "Nota pessoal ditada em português do Brasil, com pontuação.") : ""
            first = false
            let status = "pt".withCString { language in
                prompt.withCString { initial in
                    parameters.language = language
                    parameters.initial_prompt = prompt.isEmpty ? nil : initial
                    return samples.withUnsafeBufferPointer { buffer in
                        whisper_full_with_state(context, state, parameters, buffer.baseAddress, Int32(count))
                    }
                }
            }
            guard status == 0 else { throw Notice("A transcrição local foi interrompida. O áudio foi preservado.") }
            for segment in 0..<whisper_full_n_segments_from_state(state) {
                guard whisper_full_get_segment_no_speech_prob_from_state(state, segment) < 0.8,
                      let text = whisper_full_get_segment_text_from_state(state, segment) else { continue }
                transcript += String(cString: text)
            }
            // Cada lote termina numa pausa; vira um parágrafo.
            transcript += "\n"
            // Deixa passar um pedido ao assistente que esteja esperando.
            await Task.yield()
        }
        for clip in clips.files {
            try Task.checkCancellation()
            samples.append(contentsOf: try AudioSamples.read(clip))
            while samples.count > WhisperBatch.limit { try await recognize(WhisperBatch.cut(samples)) }
        }
        try await recognize(samples.count)
        let text = WhisperBatch.clean(transcript).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw Notice.noSpeech }
        return (text, clips.damaged)
    }
}
#endif

/// Modelo que transcreve as notas. O Whisper vem no app; o Cohere Nano é baixado sob pedido, em teste.
enum SpeechModel: String, CaseIterable, Sendable {
    case whisper, cohere

    static let key = "transcricao.modelo"

    static var chosen: SpeechModel {
        SpeechModel(rawValue: UserDefaults.standard.string(forKey: key) ?? "") ?? .whisper
    }
}

#if canImport(FluidAudio)
import CoreML
import FluidAudio

/// Cohere Transcribe 2 Nano (450M, Apache 2.0) pelo FluidAudio, no Neural Engine.
/// Baixa ~435 MB do Hugging Face uma vez; depois funciona sem internet.
actor EmbeddedCohere {
    static let shared = EmbeddedCohere()
    private static let repo = Repo.cohereTranscribe2NanoCoreml
    private static let files = [ModelNames.CohereTranscribe.encoderV3CompiledFile,
                                ModelNames.CohereTranscribe.decoderCacheExternalV5Int8CompiledFile,
                                ModelNames.CohereTranscribe.crossKVCompiledFile,
                                ModelNames.CohereTranscribe.vocab]

    static var folder: URL { MLModelConfigurationUtils.defaultModelsDirectory(for: repo) }

    static var downloaded: Bool {
        files.allSatisfy { FileManager.default.fileExists(atPath: folder.appendingPathComponent($0).path) }
    }

    /// Baixa o modelo (sem a parte de horário por palavra) e o deixa fora do backup do iCloud.
    static func download(progress: @escaping @Sendable (Double) -> Void) async throws {
        try await ModelHub.download(repo, to: MLModelConfigurationUtils.defaultModelsDirectory(),
                                    variant: "base") { progress($0.fractionCompleted) }
        var root = MLModelConfigurationUtils.defaultModelsDirectory()
        var values = URLResourceValues()
        values.isExcludedFromBackup = true
        try? root.setResourceValues(values)
        guard downloaded else { throw Notice("O modelo não foi baixado por completo. Tente de novo.") }
    }

    private var models: CoherePipeline.LoadedModels?
    private let pipeline = CoherePipeline()
    /// Neural Engine por padrão: mais rápido, mas o iOS prepara o modelo de novo a cada abertura do app.
    private let units: MLComputeUnits

    init(units: MLComputeUnits = .cpuAndNeuralEngine) {
        self.units = units
    }
    private var users = 0
    private var pins = 0
    private var release: Task<Void, Never>?

    func load() async throws -> CoherePipeline.LoadedModels {
        release?.cancel()
        release = nil
        if let models { return models }
        guard Self.downloaded else { throw Notice("Baixe o modelo Cohere em Ajustes.") }
        let folder = Self.folder
        let fresh = try await CoherePipeline.loadModels(encoderDir: folder, decoderDir: folder, vocabDir: folder,
                                                        model: .transcribe2Nano, computeUnits: units,
                                                        wordTimestamps: false)
        models = fresh
        return fresh
    }

    private func idle() {
        guard users == 0, pins == 0, models != nil else { return }
        release?.cancel()
        release = Task {
            try? await Task.sleep(for: .seconds(60))
            guard !Task.isCancelled else { return }
            self.unload()
        }
    }

    private func unload() {
        guard users == 0, pins == 0 else { return }
        models = nil
    }

    func pin(_ on: Bool) async {
        if on {
            pins += 1
            _ = try? await load()
        } else {
            pins = max(0, pins - 1)
            idle()
        }
    }

    func transcribe(_ folder: URL, clean: Bool = true) async throws -> (text: String, damaged: Bool) {
        users += 1
        defer {
            users -= 1
            idle()
        }
        let models = try await load()
        let clips = try Clips.readable(in: folder)
        var samples = [Float]()
        for clip in clips.files {
            try Task.checkCancellation()
            samples.append(contentsOf: try AudioSamples.read(clip))
        }
        guard !WhisperBatch.silent(samples[...]) else { throw Notice.noSpeech }
        let result = try await pipeline.transcribeLong(audio: samples, models: models, language: .portuguese,
                                                       transcriptMode: clean ? .clean : .verbatim,
                                                       skipSilentWindows: true)
        let text = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw Notice.noSpeech }
        return (text, clips.damaged)
    }
}
#endif

enum LocalSpeech {
    static let locale = Locale(identifier: "pt-BR")

    private enum Engine {
        case speech(SpeechTranscriber)
        case dictation(DictationTranscriber)

        var module: any SpeechModule {
            switch self {
            case .speech(let module): return module
            case .dictation(let module): return module
            }
        }

        var name: String {
            switch self {
            case .speech: return "Transcrição"
            case .dictation: return "Ditado"
            }
        }

        func collect() async throws -> String {
            var text = ""
            switch self {
            case .speech(let transcriber):
                for try await result in transcriber.results { text += String(result.text.characters) }
            case .dictation(let transcriber):
                for try await result in transcriber.results { text += String(result.text.characters) }
            }
            return text
        }

        func read(_ file: AVAudioFile) async throws -> String {
            let analyzer = SpeechAnalyzer(modules: [module])
            async let result = collect()
            do {
                guard let last = try await analyzer.analyzeSequence(from: file) else { throw Notice.noSpeech }
                try await analyzer.finalizeAndFinish(through: last)
                let text = try await result
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw Notice.noSpeech }
                return text
            } catch {
                await analyzer.cancelAndFinishNow()
                throw error
            }
        }
    }

    private static func matches(_ locale: Locale) -> Bool {
        locale.language.languageCode?.identifier == "pt" && locale.region?.identifier == "BR"
    }

    private static func choose() async throws -> Engine {
        var candidates = [Engine]()
        if SpeechTranscriber.isAvailable,
           let local = await SpeechTranscriber.supportedLocale(equivalentTo: locale), matches(local) {
            candidates.append(.speech(SpeechTranscriber(locale: local, transcriptionOptions: [],
                                                        reportingOptions: [], attributeOptions: [])))
        }
        if let local = await DictationTranscriber.supportedLocale(equivalentTo: locale), matches(local) {
            candidates.append(.dictation(DictationTranscriber(locale: local, preset: .longDictation)))
        }
        var available: Engine?
        for candidate in candidates {
            let status = await AssetInventory.status(forModules: [candidate.module])
            if status == .installed { return candidate }
            if status != .unsupported && available == nil { available = candidate }
        }
        guard let available else {
            throw Notice("O aparelho não oferece transcrição local em português do Brasil.")
        }
        return available
    }

    /// Só o SpeechTranscriber da Apple (sem o Whisper), baixando o português se faltar. Usado na comparação de modelos.
    private static func appleEngine() async throws -> Engine {
        guard SpeechTranscriber.isAvailable,
              let local = await SpeechTranscriber.supportedLocale(equivalentTo: locale), matches(local) else {
            throw Notice("O SpeechTranscriber não oferece português do Brasil neste aparelho.")
        }
        let engine = Engine.speech(SpeechTranscriber(locale: local, transcriptionOptions: [],
                                                     reportingOptions: [], attributeOptions: []))
        if await AssetInventory.status(forModules: [engine.module]) != .installed,
           let request = try await AssetInventory.assetInstallationRequest(supporting: [engine.module]) {
            try await request.downloadAndInstall()
        }
        return engine
    }

    static func installApple() async throws { _ = try await appleEngine() }

    static func transcribeWithApple(_ folder: URL) async throws -> String {
        let engine = try await appleEngine()
        let clips = try Clips.readable(in: folder)
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("juncao-\(newID()).caf")
        defer { try? FileManager.default.removeItem(at: scratch) }
        guard var url = clips.files.first else { throw Notice("Gravação vazia.") }
        if clips.files.count > 1 {
            try Clips.join(clips.files, to: scratch)
            url = scratch
        }
        return try await engine.read(AVAudioFile(forReading: url))
    }

    /// Primeiro modelo ggml-*.bin incluído em Models. Trocar o modelo é só substituir o arquivo.
    static var bundledWhisper: URL? {
        #if canImport(whisper)
        return Bundle.main.urls(forResourcesWithExtension: "bin", subdirectory: "Models")?
            .filter { $0.lastPathComponent.hasPrefix("ggml-") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }.first
        #else
        return nil
        #endif
    }

    static func prepare(install: Bool) async throws -> String {
        #if canImport(FluidAudio)
        if SpeechModel.chosen == .cohere, EmbeddedCohere.downloaded {
            return "Transcrição offline pronta (Cohere Nano)"
        }
        #endif
        #if canImport(whisper)
        if bundledWhisper != nil {
            return "Transcrição offline pronta"
        }
        #endif
        let engine = try await choose()
        if install, let request = try await AssetInventory.assetInstallationRequest(supporting: [engine.module]) {
            try await request.downloadAndInstall()
        }
        guard await AssetInventory.status(forModules: [engine.module]) == .installed else {
            throw Notice("Baixe o português do Brasil em Ajustes, com internet.")
        }
        return "Transcrição offline pronta"
    }

    /// Mantém o Whisper na memória enquanto o assistente está aberto (o pedido seguinte não recarrega o modelo).
    static func keepLoaded(_ on: Bool) {
        #if canImport(FluidAudio)
        if SpeechModel.chosen == .cohere, EmbeddedCohere.downloaded {
            Task(priority: on ? .userInitiated : .utility) { await EmbeddedCohere.shared.pin(on) }
            return
        }
        #endif
        #if canImport(whisper)
        guard let model = bundledWhisper else { return }
        Task(priority: on ? .userInitiated : .utility) { await EmbeddedWhisper.shared.pin(on, model: model) }
        #endif
    }

    /// command: pedido curto ao assistente (sem contexto entre lotes, com prioridade).
    /// model: força um modelo (testes); sem ele, vale a escolha dos Ajustes.
    /// Se o Cohere falhar por outro motivo que não a falta de fala, o Whisper transcreve.
    static func transcribe(_ folder: URL, command: Bool = false,
                           model: SpeechModel? = nil) async throws -> (text: String, damaged: Bool) {
        #if canImport(FluidAudio)
        if (model ?? SpeechModel.chosen) == .cohere, EmbeddedCohere.downloaded {
            do {
                return try await EmbeddedCohere.shared.transcribe(folder)
            } catch let notice as Notice where notice.noSpeech {
                throw notice
            } catch is CancellationError {
                throw CancellationError()
            } catch {
                if model == .cohere { throw error }
            }
        }
        #endif
        #if canImport(whisper)
        if let model = bundledWhisper {
            return try await EmbeddedWhisper.shared.transcribe(folder, model: model, command: command)
        }
        #endif
        let engine = try await choose()
        guard await AssetInventory.status(forModules: [engine.module]) == .installed else {
            throw Notice("Baixe o português do Brasil em Ajustes e tente de novo.")
        }
        let clips = try Clips.readable(in: folder)
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("juncao-\(newID()).caf")
        defer { try? FileManager.default.removeItem(at: scratch) }
        guard var url = clips.files.first else { throw Notice("Gravação vazia.") }
        if clips.files.count > 1 {
            try Clips.join(clips.files, to: scratch)
            url = scratch
        }
        let text = try await engine.read(AVAudioFile(forReading: url))
        return (text, clips.damaged)
    }
}
