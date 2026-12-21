import Foundation

struct LaneTranscript {
    let text: String
    let spans: [SpeechSpan]
    /// Character-weighted mean confidence, 0...1.
    let confidence: Double
}

/// One language of one request, whichever Apple model runs it.
protocol TranscriptionLane: AnyObject {
    var language: String { get }
    /// Everything heard so far, including text that can still change.
    var partial: LaneTranscript? { get }
    var result: LaneTranscript? { get }
    var error: Error? { get }
    var isDone: Bool { get }
    /// Calls `onChange` on the main actor after each update.
    func start(rate: Double, onChange: @escaping () -> Void) throws
    func append(_ samples: [Float]) throws
    func end()
    func cancel()
}
