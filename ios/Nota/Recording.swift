import AVFoundation
import Combine
import Foundation

enum Clips {
    static func files(in folder: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "caf" && $0.lastPathComponent.hasPrefix("parte-") }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    static func readable(in folder: URL) throws -> (files: [URL], damaged: Bool) {
        let all = try files(in: folder)
        let valid = all.filter { url in
            guard let file = try? AVAudioFile(forReading: url) else { return false }
            return file.length > 0
        }
        guard !valid.isEmpty else { throw Notice("Não foi encontrado um trecho de áudio legível.") }
        return (valid, valid.count != all.count)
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

    func start(in folder: URL, onError: @escaping @Sendable () -> Void) throws {
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.protectionKey: FileProtectionType.complete])
        let session = AVAudioSession.sharedInstance()
        try session.setCategory(.record, mode: .default)
        try session.setActive(true)
        do {
            let input = engine.inputNode
            let format = input.outputFormat(forBus: 0)
            guard format.sampleRate > 0, format.channelCount > 0 else {
                throw Notice("Nenhum microfone disponível.")
            }
            let sink = ClipWriter(folder: folder, onError: onError)
            writer = sink
            input.installTap(onBus: 0, bufferSize: 4096, format: nil) { buffer, _ in
                sink.consume(buffer)
            }
            engine.prepare()
            try engine.start()
        } catch {
            stop()
            throw error
        }
    }

    var isRunning: Bool { engine.isRunning }

    func stop() {
        if let writer {
            engine.stop()
            engine.inputNode.removeTap(onBus: 0)
            writer.finish()
            self.writer = nil
        }
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

@MainActor
final class Playback: NSObject, ObservableObject, AVAudioPlayerDelegate {
    @Published private(set) var playing = false
    @Published var issue: String?
    private var queue = [URL]()
    private var current: AVAudioPlayer?

    func play(_ folder: URL) {
        stop()
        do {
            let clips = try Clips.readable(in: folder)
            issue = clips.damaged ? "Alguns trechos não puderam ser lidos." : nil
            queue = clips.files
            let session = AVAudioSession.sharedInstance()
            try session.setCategory(.playback)
            try session.setActive(true)
            advance()
        } catch {
            issue = "Não foi possível reproduzir o áudio."
            stop()
        }
    }

    private func advance() {
        guard !queue.isEmpty else { stop(); return }
        do {
            let player = try AVAudioPlayer(contentsOf: queue.removeFirst())
            player.delegate = self
            current = player
            guard player.play() else { throw Notice("Falha na reprodução.") }
            playing = true
        } catch {
            issue = "Não foi possível reproduzir o trecho."
            stop()
        }
    }

    func stop() {
        current?.stop()
        current = nil
        playing = false
        queue.removeAll()
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }

    nonisolated func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        Task { @MainActor [weak self] in
            guard let self, self.current === player else { return }
            if !flag { self.issue = "Um trecho terminou antes do esperado." }
            self.advance()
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
