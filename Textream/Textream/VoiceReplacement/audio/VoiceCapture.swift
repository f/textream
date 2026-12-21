import AVFoundation
import Foundation

protocol VoiceCapture: AnyObject {
    /// The route or format changed. The current capture cannot deliver correct audio.
    var isInterrupted: Bool { get }
    /// The source has no more audio.
    var isFinished: Bool { get }
    /// Why the source finished before its end.
    var failure: Error? { get }
    func start() throws
    func drain() -> Recording
    func stop() -> Recording
}

extension VoiceCapture {
    var isFinished: Bool { false }
    var failure: Error? { nil }
}

nonisolated final class SampleStore: @unchecked Sendable {
    private let lock = NSLock()
    private var samples = [Float]()
    private var energy = [Float]()
    private var channel = 0

    /// Keeps one channel. Averaging would fade a microphone connected to one input of a
    /// larger interface and mix reference channels into voice-processed audio.
    func append(_ buffer: AVAudioPCMBuffer, firstChannelOnly: Bool = false) {
        guard let channels = buffer.floatChannelData else { return }
        let count = Int(buffer.frameLength)
        append((0..<Int(buffer.format.channelCount)).map { UnsafeBufferPointer(start: channels[$0], count: count) },
               firstChannelOnly: firstChannelOnly)
    }

    func append(_ channels: [UnsafeBufferPointer<Float>], firstChannelOnly: Bool = false) {
        guard let first = channels.first else { return }
        lock.withLock {
            guard channels.count > 1, !firstChannelOnly else {
                samples.append(contentsOf: first)
                return
            }
            if energy.count != channels.count {
                energy = Array(repeating: 0, count: channels.count)
                channel = 0
            }
            for (index, data) in channels.enumerated() where !data.isEmpty {
                // Ignore a constant offset. It carries no speech.
                let mean = data.reduce(0, +) / Float(data.count)
                let power = data.reduce(Float.zero) { $0 + ($1 - mean) * ($1 - mean) } / Float(data.count)
                energy[index] = energy[index] * 0.8 + power * 0.2
            }
            // Require twice the amplitude so similar channels do not alternate.
            if let loudest = energy.indices.max(by: { energy[$0] < energy[$1] }), energy[loudest] > energy[channel] * 4 + 1e-8 {
                channel = loudest
            }
            samples.append(contentsOf: channels[channel])
        }
    }

    func drain() -> [Float] {
        lock.withLock {
            defer { samples = [] }
            return samples
        }
    }
}

nonisolated private final class ChangeFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var value = false
    var isSet: Bool { lock.withLock { value } }
    func set() { lock.withLock { value = true } }
}

final class VoiceMicrophone: VoiceCapture {
    private let inputUID: String
    private let filterComputerPlayback: Bool
    private var engine: AVAudioEngine?
    private var observer: (any NSObjectProtocol)?
    private let store = SampleStore()
    private var changed = ChangeFlag()
    private var format: AVAudioFormat?

    init(inputUID: String, filterComputerPlayback: Bool) {
        self.inputUID = inputUID
        self.filterComputerPlayback = filterComputerPlayback
    }

    // Starting the engine can post a configuration change by itself. It matters only
    // when the engine stopped or the hardware format is different.
    var isInterrupted: Bool {
        guard let engine, changed.isSet else { return false }
        guard engine.isRunning else { return true }
        let now = inputUID.isEmpty ? engine.inputNode.outputFormat(forBus: 0) : engine.inputNode.inputFormat(forBus: 0)
        return now.sampleRate != format?.sampleRate || now.channelCount != format?.channelCount
    }

    func start() throws {
        let engine = AVAudioEngine()
        if filterComputerPlayback {
            do {
                try engine.inputNode.setVoiceProcessingEnabled(true)
            } catch {
                throw VoiceFailure("Cannot filter computer playback on this audio setup. Turn off Filter computer playback in Settings.")
            }
            engine.inputNode.voiceProcessingOtherAudioDuckingConfiguration = .init(enableAdvancedDucking: false, duckingLevel: .min)
        }
        if !inputUID.isEmpty {
            guard let id = AudioInputDevice.deviceID(forUID: inputUID) else {
                throw VoiceFailure("Selected microphone disconnected. Choose another input.")
            }
            try engine.selectInput(id)
        }
        let node = engine.inputNode
        // A manually selected device can have a different format from the engine's default route.
        let format = inputUID.isEmpty ? node.outputFormat(forBus: 0) : node.inputFormat(forBus: 0)
        guard format.channelCount > 0, format.sampleRate >= 8000,
              format.commonFormat == .pcmFormatFloat32, !format.isInterleaved else {
            throw VoiceFailure("Check your microphone input.")
        }
        self.format = format
        node.installTap(onBus: 0, bufferSize: speechCaptureBufferSize(for: format), format: format,
                        block: Self.tap(store, firstChannelOnly: filterComputerPlayback))
        let flag = ChangeFlag()
        changed = flag
        observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: engine, queue: nil) { _ in
            flag.set()
        }
        self.engine = engine
        engine.prepare()
        do { try engine.start() } catch { _ = stop(); throw error }
    }

    private nonisolated static func tap(_ store: SampleStore, firstChannelOnly: Bool) -> AVAudioNodeTapBlock {
        { buffer, _ in store.append(buffer, firstChannelOnly: firstChannelOnly) }
    }

    func drain() -> Recording { Recording(samples: store.drain(), rate: format?.sampleRate ?? 0) }

    func stop() -> Recording {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        observer = nil
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        return drain()
    }
}

/// Reads an audio file faster than real time, one second for each drain.
final class FileCapture: VoiceCapture {
    private let url: URL
    private var file: AVAudioFile?
    private(set) var isFinished = false
    private(set) var failure: Error?
    let isInterrupted = false

    init(url: URL) { self.url = url }

    func start() throws {
        let file = try AVAudioFile(forReading: url)
        guard file.processingFormat.sampleRate >= 8000, file.length > 0 else { throw VoiceFailure("Unsupported audio file.") }
        self.file = file
    }

    // Recordings often hold one speaker on each channel, so mix them instead of choosing one.
    func drain() -> Recording {
        guard let file else { return Recording(samples: [], rate: 0) }
        let format = file.processingFormat
        var samples = [Float]()
        if !isFinished, let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(format.sampleRate)) {
            do { try file.read(into: buffer) } catch { failure = error }
            if failure == nil, buffer.frameLength > 0, let channels = buffer.floatChannelData {
                let count = Int(format.channelCount)
                samples = (0..<Int(buffer.frameLength)).map { frame in
                    (0..<count).reduce(Float.zero) { $0 + channels[$1][frame] } / Float(count)
                }
            }
        }
        isFinished = samples.isEmpty || file.framePosition >= file.length
        return Recording(samples: samples, rate: format.sampleRate)
    }

    func stop() -> Recording { drain() }
}
