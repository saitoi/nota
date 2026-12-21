import AVFoundation
import Combine
import Foundation

enum Clips {
    static func files(in folder: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "caf" && $0.lastPathComponent.hasPrefix("parte-") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    static func isReadable(_ url: URL) -> Bool {
        guard let file = try? AVAudioFile(forReading: url) else { return false }
        return file.length > 0
    }

    static func readable(in folder: URL) throws -> (files: [URL], damaged: Bool) {
        let all = try files(in: folder)
        let valid = all.filter(isReadable)
        guard !valid.isEmpty else { throw Notice.noSpeech }
        return (valid, valid.count != all.count)
    }

    /// Move os trechos de um acréscimo para a pasta principal, continuando a numeração.
    static func merge(from addition: URL, into folder: URL) throws {
        guard FileManager.default.fileExists(atPath: addition.path) else { return }
        var next = (try files(in: folder).last.flatMap {
            Int($0.deletingPathExtension().lastPathComponent.dropFirst("parte-".count))
        } ?? -1) + 1
        for clip in try files(in: addition) {
            let target = folder.appendingPathComponent(String(format: "parte-%08d.caf", next))
            try FileManager.default.moveItem(at: clip, to: target)
            next += 1
        }
        try FileManager.default.removeItem(at: addition)
    }

    /// Duração total dos trechos legíveis, em segundos.
    static func duration(_ files: [URL]) -> TimeInterval {
        files.reduce(0) { total, url in
            guard let file = try? AVAudioFile(forReading: url) else { return total }
            return total + Double(file.length) / file.fileFormat.sampleRate
        }
    }

    /// Junta os trechos num único arquivo AAC (.m4a), pequeno e fácil de abrir em qualquer sistema.
    static func compress(_ files: [URL], to target: URL) throws {
        guard let first = files.first else { throw Notice("Gravação vazia.") }
        let source = try AVAudioFile(forReading: first)
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: source.fileFormat.sampleRate,
            AVNumberOfChannelsKey: source.fileFormat.channelCount,
            AVEncoderBitRateKey: 64_000
        ]
        let output = try AVAudioFile(forWriting: target, settings: settings,
                                     commonFormat: source.processingFormat.commonFormat,
                                     interleaved: source.processingFormat.isInterleaved)
        defer { output.close() }
        for url in files {
            let input = try AVAudioFile(forReading: url)
            guard input.processingFormat.isEqual(output.processingFormat),
                  let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 16_384) else {
                throw Notice("O formato do áudio mudou entre os trechos.")
            }
            while input.framePosition < input.length {
                try input.read(into: buffer, frameCount: buffer.frameCapacity)
                guard buffer.frameLength > 0 else { break }
                try output.write(from: buffer)
            }
        }
    }

    static func join(_ files: [URL], to target: URL) throws {
        guard let first = files.first else { throw Notice("Gravação vazia.") }
        let source = try AVAudioFile(forReading: first)
        let output = try AVAudioFile(forWriting: target, settings: source.fileFormat.settings)
        defer { output.close() }
        for url in files {
            try Task.checkCancellation()
            let input = try AVAudioFile(forReading: url)
            guard let buffer = AVAudioPCMBuffer(pcmFormat: input.processingFormat, frameCapacity: 16_384),
                  input.processingFormat.isEqual(output.processingFormat) else {
                throw Notice("O formato do áudio mudou. Ouça os trechos antes de continuar.")
            }
            while input.framePosition < input.length {
                try input.read(into: buffer, frameCount: buffer.frameCapacity)
                guard buffer.frameLength > 0 else { throw Notice("Há um trecho de áudio incompleto.") }
                try output.write(from: buffer)
            }
        }
    }
}

private final class ClipWriter: @unchecked Sendable {
    private let folder: URL
    private let onError: @Sendable () -> Void
    private let lock = NSLock()
    private var current: AVAudioFile?
    private var number = 0
    private var stopped = false

    init(folder: URL, onError: @escaping @Sendable () -> Void) {
        self.folder = folder
        self.onError = onError
    }

    func consume(_ buffer: AVAudioPCMBuffer) {
        lock.lock()
        defer { lock.unlock() }
        guard !stopped, buffer.frameLength > 0 else { return }
        do {
            if current == nil {
                let space = try folder.resourceValues(forKeys: [.volumeAvailableCapacityKey])
                if let bytes = space.volumeAvailableCapacity, bytes < 8_000_000 { throw Notice.storage }
                let next = folder.appendingPathComponent(String(format: "parte-%08d.caf", number))
                let settings: [String: Any] = [
                    AVFormatIDKey: kAudioFormatLinearPCM,
                    AVSampleRateKey: buffer.format.sampleRate,
                    AVNumberOfChannelsKey: buffer.format.channelCount,
                    AVLinearPCMBitDepthKey: 16,
                    AVLinearPCMIsFloatKey: false,
                    AVLinearPCMIsBigEndianKey: false
                ]
                current = try AVAudioFile(forWriting: next, settings: settings,
                                          commonFormat: buffer.format.commonFormat,
                                          interleaved: buffer.format.isInterleaved)
                number += 1
            }
            guard let file = current else { throw Notice.storage }
            try file.write(from: buffer)
            if file.framePosition >= AVAudioFramePosition(buffer.format.sampleRate * 5) {
                file.close()
                current = nil
            }
        } catch {
            stopped = true
            current?.close()
            current = nil
            onError()
        }
    }

    func finish() {
        lock.lock()
        defer { lock.unlock() }
        stopped = true
        current?.close()
        current = nil
    }
}

final class Recorder {
    private let engine = AVAudioEngine()
    private var writer: ClipWriter?
    /// Recebe o volume de cada trecho, em dBFS (usado pelo assistente para notar o silêncio).
    var onLevel: (@Sendable (Float) -> Void)?
    /// Conversa com o assistente: grava e fala na mesma sessão de áudio, sem trocar a cada turno.
    var conversation = false

    func start(in folder: URL, onError: @escaping @Sendable () -> Void) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        let session = AVAudioSession.sharedInstance()
        if conversation {
            if session.category != .playAndRecord {
                try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .duckOthers])
            }
        } else {
            try session.setCategory(.record, mode: .default)
        }
        try session.setActive(true)
        do {
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                throw Notice("Nenhum microfone disponível.")
            }
            let sink = ClipWriter(folder: folder, onError: onError)
            writer = sink
            let level = onLevel
            input.installTap(onBus: 0, bufferSize: 4096, format: nil) { buffer, _ in
                sink.consume(buffer)
                if let level, let samples = buffer.floatChannelData?[0], buffer.frameLength > 0 {
                    var sum: Float = 0
                    for index in 0..<Int(buffer.frameLength) { sum += samples[index] * samples[index] }
                    let rms = (sum / Float(buffer.frameLength)).squareRoot()
                    level(20 * log10(max(rms, 0.000_01)))
                }
            }
            engine.prepare()
            try engine.start()
        } catch {
            stop()
            throw error
        }
    }

    var isRunning: Bool { engine.isRunning }

    func stop(deactivate: Bool = true) {
        if let writer {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
            writer.finish()
            self.writer = nil
        }
        if deactivate {
            try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
        }
    }
}

/// Reprodução do áudio de uma nota. Vive no app inteiro: continua tocando quando você sai da nota,
/// e a barra no topo mostra o progresso até o fim.
@MainActor
final class Playback: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published private(set) var noteID: String?
    @Published private(set) var title = ""
    @Published private(set) var playing = false
    @Published private(set) var duration: TimeInterval = 0
    @Published var issue: String?
    private var clips = [URL]()
    private var offsets = [TimeInterval]()
    private var index = 0
    private var current: AVAudioPlayer?

    var active: Bool { noteID != nil }

    /// Segundos já tocados, somando os trechos anteriores.
    var elapsed: TimeInterval {
        guard index < offsets.count else { return duration }
        return offsets[index] + (current?.currentTime ?? 0)
    }

    private var loading: Task<Void, Never>?

    /// Abre os trechos fora da thread principal (uma passada só) e então começa a tocar.
    func play(_ folder: URL, note: String, title: String) {
        stop()
        loading = Task {
            let scan = await Task.detached(priority: .userInitiated) { () -> (files: [URL], damaged: Bool, offsets: [TimeInterval], total: TimeInterval)? in
                guard let readable = try? Clips.readable(in: folder) else { return nil }
                var total: TimeInterval = 0
                var offsets = [TimeInterval]()
                for url in readable.files {
                    offsets.append(total)
                    total += Clips.duration([url])
                }
                return (readable.files, readable.damaged, offsets, total)
            }.value
            guard !Task.isCancelled else { return }
            guard let scan else {
                issue = "Não foi possível reproduzir o áudio."
                return
            }
            begin(scan.files, offsets: scan.offsets, total: scan.total, damaged: scan.damaged, note: note, title: title)
        }
    }

    private func begin(_ files: [URL], offsets: [TimeInterval], total: TimeInterval, damaged: Bool,
                       note: String, title: String) {
        do {
            issue = damaged ? "Alguns trechos não puderam ser lidos." : nil
            clips = files
            self.offsets = offsets
            duration = total
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback, mode: .spokenAudio)
            try session.setActive(true)
            noteID = note
            self.title = title
            index = 0
            start(at: 0)
        } catch {
            issue = "Não foi possível reproduzir o áudio."
            stop()
        }
    }

    private func start(at time: TimeInterval) {
        guard index < clips.count else { stop(); return }
        do {
            let player = try AVAudioPlayer(contentsOf: clips[index])
            player.delegate = self
            player.currentTime = time
            current = player
            guard player.play() else { throw Notice("Falha na reprodução.") }
            playing = true
        } catch {
            issue = "Não foi possível reproduzir o trecho."
            stop()
        }
    }

    func toggle() {
        guard let current else { return }
        if current.isPlaying {
            current.pause()
            playing = false
        } else if current.play() {
            playing = true
        }
    }

    /// Salta para uma fração (0…1) do áudio inteiro.
    func seek(to fraction: Double) {
        guard active, duration > 0 else { return }
        let target = max(0, min(duration - 0.05, fraction * duration))
        let position = offsets.lastIndex(where: { $0 <= target }) ?? 0
        let resume = playing || current == nil
        current?.stop()
        index = position
        start(at: target - offsets[position])
        if !resume { current?.pause(); playing = false }
    }

    func stop() {
        loading?.cancel()
        loading = nil
        current?.stop()
        current = nil
        playing = false
        noteID = nil
        clips.removeAll()
        offsets.removeAll()
        duration = 0
        index = 0
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self, self.current === player else { return }
            if !flag { self.issue = "Um trecho terminou antes do esperado." }
            self.index += 1
            self.start(at: 0)
        }
    }

    nonisolated func audioPlayerDecodeErrorDidOccur(_ player: AVAudioPlayer, error: Error?) {
        Task { @MainActor [weak self] in
            guard let self, self.current === player else { return }
            self.issue = "Trecho ilegível."
            self.stop()
        }
    }
}
