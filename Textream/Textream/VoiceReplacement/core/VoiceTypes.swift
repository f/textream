import Foundation

/// Mono samples at one rate.
nonisolated public struct Recording: Sendable {
    public let samples: [Float]
    public let rate: Double

    public init(samples: [Float], rate: Double) {
        self.samples = samples
        self.rate = rate
    }

    public var duration: Double { rate.isFinite && rate > 0 ? Double(samples.count) / rate : 0 }
}

nonisolated struct SpeechSpan: Sendable {
    let text: String
    let start: Double
    let duration: Double
}

nonisolated public enum VoiceSpeaker: Hashable, Sendable {
    case profile(String)
    /// A voice without a profile. The number starts at 1 and stays the same during a session.
    case unprofiled(Int)

    /// Name used in labeled output.
    public var label: String {
        switch self {
        case .profile(let name): name
        case .unprofiled(let number): "unprofiled \(number)"
        }
    }
}

nonisolated public struct VoiceTurn: Equatable, Sendable {
    public let text: String
    /// Who spoke, louder voice first. Empty when no voice clearly fits. Two speakers talked at the same time.
    public let speakers: [VoiceSpeaker]
    /// Seconds of audio since the session started. Silence before computer audio begins and
    /// the time an input needs to reopen do not count.
    public let start: Double
    public let end: Double

    /// Matched profile name of the louder voice, or nil.
    public var speaker: String? { if case .profile(let name)? = speakers.first { name } else { nil } }
    /// Number of the louder voice when it has no profile.
    public var unprofiledNumber: Int? { if case .unprofiled(let number)? = speakers.first { number } else { nil } }
    public var isOverlapping: Bool { speakers.count > 1 }
    /// Name used in labeled output, such as `Efe`, `unprofiled 1` or `Efe + unprofiled 1`.
    public var label: String { speakers.isEmpty ? "unprofiled" : speakers.map(\.label).joined(separator: " + ") }
}

nonisolated public struct VoiceTranscript: Equatable, Sendable {
    /// Text formatted with the current speaker options.
    public let text: String
    /// Finished turns. A live update can contain more text than its turns.
    public let turns: [VoiceTurn]
    public let isFinal: Bool
    /// Why a final transcript ends before the audio did. Nil when it is complete.
    public var incompleteReason: String?
}

nonisolated public struct VoiceFailure: LocalizedError, Equatable {
    public let message: String
    init(_ message: String) { self.message = message }
    public var errorDescription: String? { message }
}
