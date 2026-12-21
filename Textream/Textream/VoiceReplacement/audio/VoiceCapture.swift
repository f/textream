import AVFoundation
import Foundation

protocol VoiceCapture {
    func start() throws
    func drain() -> Recording
    func stop() -> Recording
}

nonisolated final class SampleStore: @unchecked Sendable {
    private let lock = NSLock()
    private var samples = [Float]()

    func append(_ buffer: AVAudioPCMBuffer) {
        guard let channels = buffer.floatChannelData else { return }
        let frameCount = Int(buffer.frameLength)
        let channelCount = Int(buffer.format.channelCount)
        if channelCount == 1 {
            append(UnsafeBufferPointer(start: channels[0], count: frameCount))
            return
        }
        lock.withLock {
            for frame in 0..<frameCount {
                var sum: Float = 0
                for channel in 0..<channelCount {
                    sum += channels[channel][frame]
                }
                samples.append(sum / Float(channelCount))
            }
        }
    }

    func append(_ buffer: UnsafeBufferPointer<Float>) {
        lock.withLock { samples.append(contentsOf: buffer) }
    }

    func drain() -> [Float] {
        lock.withLock {
            defer { samples = [] }
            return samples
        }
    }
}

final class VoiceMicrophone: VoiceCapture {
    private let inputUID: String
    private let filterComputerPlayback: Bool
    private var engine: AVAudioEngine?
    private let store = SampleStore()
    private var rate = 0.0

    init(inputUID: String, filterComputerPlayback: Bool) {
        self.inputUID = inputUID
        self.filterComputerPlayback = filterComputerPlayback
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
        rate = format.sampleRate
        node.installTap(onBus: 0, bufferSize: speechCaptureBufferSize(for: format), format: format, block: Self.tap(store))
        self.engine = engine
        engine.prepare()
        do { try engine.start() } catch { _ = stop(); throw error }
    }

    private nonisolated static func tap(_ store: SampleStore) -> AVAudioNodeTapBlock {
        { buffer, _ in store.append(buffer) }
    }

    func drain() -> Recording { Recording(samples: store.drain(), rate: rate) }

    func stop() -> Recording {
        engine?.inputNode.removeTap(onBus: 0)
        engine?.stop()
        engine = nil
        return drain()
    }
}
