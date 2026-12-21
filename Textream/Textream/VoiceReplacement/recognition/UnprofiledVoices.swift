import Foundation

/// Tells voices without a profile apart, so each keeps one number for a whole session.
struct UnprofiledVoices {
    private struct Voice {
        /// Sum of the turn vectors, weighted by their length.
        var sum: [Float]
        var seconds: Double
    }

    /// Longest turn that is too short to introduce a new voice.
    private static let shortTurn = 1.2
    // Chosen with `Tests/run-speaker-accuracy.sh strangers`. Turns between the limits get no number.
    private static let sameLimit: Float = 0.65
    private static let newLimit: Float = 0.60
    private static let blendLimit: Float = 0.25
    private var voices = [Voice]()

    /// The number of the voice, starting at 1. Nil when the turn is too short or falls between voices.
    mutating func number(of vector: [Float], seconds: Double) -> Int? {
        let ranked = voices.indices.compactMap { index -> (index: Int, score: Float)? in
            guard let similarity = SpeakerMatcher.cosine(vector, voices[index].sum) else { return nil }
            // Vectors of one voice agree more when both hold more speech. Dividing by the
            // agreement expected for these lengths allows one limit for all of them.
            return (index, similarity / SpeakerMatcher.agreement(seconds, voices[index].seconds))
        }.sorted { $0.score > $1.score }
        if let best = ranked.first, best.score >= Self.sameLimit {
            let voice = voices[best.index]
            voices[best.index] = Voice(sum: zip(voice.sum, vector).map { $0 + $1 * Float(seconds) }, seconds: voice.seconds + seconds)
            return best.index + 1
        }
        guard seconds > Self.shortTurn, (ranked.first?.score ?? 0) < Self.newLimit else { return nil }
        // Two people at once resemble both of them. That must not become a third person.
        if ranked.count > 1, ranked[1].score >= Self.blendLimit { return nil }
        voices.append(Voice(sum: vector.map { $0 * Float(seconds) }, seconds: seconds))
        return voices.count
    }

    var references: [OverlapDetector.Reference] {
        voices.enumerated().map { .init(speaker: .unprofiled($0.offset + 1), vectors: [$0.element.sum], seconds: $0.element.seconds) }
    }
}
