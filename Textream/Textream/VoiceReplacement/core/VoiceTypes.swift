import Foundation

enum VoiceSurface { case settings, dynamicIsland }
enum VoiceAudioSource: String { case microphone, computerAudio }
enum VoiceMode: String, Codable {
    case single, labeled, plain
}

struct VoiceConfig: Codable {
    var mode = VoiceMode.single
    var recognitionEnabled = true
    var labelsEnabled = true
    var includeUnprofiled = true
    var clickWindowMS = 500
    var matchThreshold = 0.88
}

struct VoiceProfile: Codable, Identifiable {
    var id = UUID()
    let name: String
    let vector: [Float]
    var examples: [[Float]]? = nil
}

nonisolated struct Recording: Sendable {
    let samples: [Float]
    let rate: Double

    var duration: Double { rate.isFinite && rate > 0 ? Double(samples.count) / rate : 0 }
}

struct SpeechSpan {
    let text: String
    let start: Double
    let duration: Double
}

struct VoiceTurn {
    let text: String
    let speaker: String?
}

struct VoiceFailure: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    nonisolated var errorDescription: String? { message }
}

struct IslandClicks {
    private var times: [TimeInterval] = []
    mutating func register(_ time: TimeInterval, windowMS: Int) -> Bool {
        times.removeAll { time - $0 > Double(windowMS) / 1000 }
        times.append(time)
        guard times.count >= 3 else { return false }
        times.removeAll()
        return true
    }
}
