import AVFoundation
import Speech
#if canImport(whisper)
import whisper

private actor EmbeddedWhisper {
    static let shared = EmbeddedWhisper()

    func transcribe(_ folder: URL, model: URL) throws -> (text: String, damaged: Bool) {
        whisper_log_set({ _, _, _ in }, nil)
        var configuration = whisper_context_default_params()
        #if targetEnvironment(simulator)
        configuration.use_gpu = false
        #endif
        guard let context = whisper_init_from_file_with_params(model.path, configuration) else {
            throw Notice("Não foi possível carregar o modelo Whisper local.")
        }
        defer { whisper_free(context) }
        let clips = try Clips.readable(in: folder)
        var samples = [Float]()
        var transcript = ""
        func recognize() throws {
            guard !samples.isEmpty else { return }
            try Task.checkCancellation()
            var parameters = whisper_full_default_params(WHISPER_SAMPLING_GREEDY)
            parameters.print_realtime = false
            parameters.print_progress = false
            parameters.print_timestamps = false
            parameters.print_special = false
            parameters.translate = false
            parameters.n_threads = Int32(max(1, min(4, ProcessInfo.processInfo.processorCount - 2)))
            let status = "pt".withCString { language in
                parameters.language = language
                return samples.withUnsafeBufferPointer { buffer in
                    whisper_full(context, parameters, buffer.baseAddress, Int32(buffer.count))
                }
            }
            guard status == 0 else { throw Notice("A transcrição local foi interrompida. O áudio foi preservado.") }
            for segment in 0..<whisper_full_n_segments(context) {
                if let text = whisper_full_get_segment_text(context, segment) {
                    transcript += String(cString: text)
                }
            }
            transcript += "\n"
            samples.removeAll(keepingCapacity: true)
        }
        for clip in clips.files {
            try Task.checkCancellation()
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
            samples.append(contentsOf: UnsafeBufferPointer(start: channel, count: Int(output.frameLength)))
            if samples.count >= 16000 * 30 { try recognize() }
        }
        try recognize()
        let text = transcript.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { throw Notice("Nenhuma fala reconhecida. Ouça o áudio e tente novamente.") }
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
                guard let last = try await analyzer.analyzeSequence(from: file) else {
                    throw Notice("A gravação está vazia.")
                }
                try await analyzer.finalizeAndFinish(through: last)
                let text = try await result
                guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
                    throw Notice("Nenhuma fala reconhecida. Ouça o áudio e tente novamente.")
                }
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

    static func prepare(install: Bool) async throws -> String {
        #if canImport(whisper)
        if Bundle.main.url(forResource: "ggml-base", withExtension: "bin", subdirectory: "Models") != nil {
            return "Whisper multilíngue disponível no aparelho, sem conexão."
        }
        #endif
        let engine = try await choose()
        if install, let request = try await AssetInventory.assetInstallationRequest(supporting: [engine.module]) {
            try await request.downloadAndInstall()
        }
        guard await AssetInventory.status(forModules: [engine.module]) == .installed else {
            throw Notice("Prepare o português do Brasil nos Ajustes do Nota com acesso à internet.")
        }
        return "\(engine.name) em pt-BR disponível no aparelho."
    }

    static func transcribe(_ folder: URL) async throws -> (text: String, damaged: Bool) {
        #if canImport(whisper)
        if let model = Bundle.main.url(forResource: "ggml-base", withExtension: "bin", subdirectory: "Models") {
            return try await EmbeddedWhisper.shared.transcribe(folder, model: model)
        }
        #endif
        let engine = try await choose()
        guard await AssetInventory.status(forModules: [engine.module]) == .installed else {
            throw Notice("Prepare o português do Brasil nos Ajustes do Nota e tente de novo.")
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
