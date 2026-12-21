import Foundation

/// Finds stretches where two voices the session already knows talk at the same time.
/// Speech of two people looks like a blend of both voices, and one voice alone does not explain it.
struct OverlapDetector {
    struct Reference {
        let speaker: VoiceSpeaker
        let vectors: [[Float]]
        /// Speech behind the vectors.
        let seconds: Double
    }

    /// Speech around a word that decides whether it overlaps.
    private static let window = 2.0
    /// A change of speaker looks like a short overlap.
    private static let shortest = 1.6
    // Chosen with `Tests/run-speaker-accuracy.sh overlap`. Overlaps are rare, so these limits
    // miss many of them to avoid marking the speech of one person.
    private static let minimumGain: Float = 0.08
    private static let minimumFit: Float = 0.60
    private static let minimumShare: Float = 0.30

    let embedding: SpeakerEmbedding
    let references: [Reference]

    /// The two speakers of each word, louder one first, or nil for ordinary words.
    func speakers(of words: [Range<Double>]) -> [[VoiceSpeaker]?] {
        var result = [[VoiceSpeaker]?](repeating: nil, count: words.count)
        guard references.count >= 2, let from = words.map(\.lowerBound).min(), let to = words.map(\.upperBound).max(),
              to - from >= Self.shortest else { return result }
        let found = words.map { word -> [Int]? in
            let middle = (word.lowerBound + word.upperBound) / 2
            let start = max(from, min(middle - Self.window / 2, to - Self.window))
            return blend(start..<min(to, start + Self.window)).map { [$0.first, $0.second] }
        }
        var index = 0
        while index < words.count {
            guard let pair = found[index] else { index += 1; continue }
            var end = index + 1
            while end < words.count, let next = found[end], Set(next) == Set(pair) { end += 1 }
            if words[end - 1].upperBound - words[index].lowerBound >= Self.shortest {
                // The voice that is louder around most of the words comes first.
                let same = found[index..<end].count { $0 == pair }
                let order = same * 2 >= end - index ? pair : pair.reversed()
                for word in index..<end { result[word] = order.map { references[$0].speaker } }
            }
            index = end
        }
        return result
    }

    private func blend(_ range: Range<Double>) -> (first: Int, second: Int)? {
        let seconds = range.upperBound - range.lowerBound
        guard let voice = embedding(range.lowerBound, range.upperBound),
              let best = mix(voice, seconds: seconds, among: Array(references.indices)),
              best.gain >= Self.minimumGain, best.fit >= Self.minimumFit, best.share >= Self.minimumShare else { return nil }
        // When people take turns inside the window, each half holds only one of them.
        let middle = (range.lowerBound + range.upperBound) / 2
        for half in [range.lowerBound..<middle, middle..<range.upperBound] {
            guard let part = embedding(half.lowerBound, half.upperBound),
                  let mix = mix(part, seconds: seconds / 2, among: [best.first, best.second]), mix.share >= Self.minimumShare / 2 else { return nil }
        }
        return (best.first, best.second)
    }

    /// The pair whose blend explains the voice better than any single reference.
    private func mix(_ voice: [Float], seconds: Double, among candidates: [Int]) -> (first: Int, second: Int, gain: Float, fit: Float, share: Float)? {
        // One vector per reference: the sample that sounds most like this input.
        let near = candidates.compactMap { index -> (index: Int, vector: [Float], score: Float)? in
            references[index].vectors.compactMap { vector in SpeakerMatcher.cosine(voice, vector).map { (index, vector, $0) } }.max { $0.2 < $1.2 }
        }
        guard let single = near.map(\.score).max() else { return nil }
        var best: (first: Int, second: Int, gain: Float, fit: Float, share: Float)?
        for (place, a) in near.enumerated() {
            for b in near[(place + 1)...] {
                guard let common = SpeakerMatcher.cosine(a.vector, b.vector),
                      // Voices this close may be one person with two entries.
                      common < 0.5 * SpeakerMatcher.agreement(references[a.index].seconds, references[b.index].seconds) else { continue }
                let scale = 1 - common * common
                let one = (a.score - common * b.score) / scale, two = (b.score - common * a.score) / scale
                guard one > 0, two > 0 else { continue }
                let expected = SpeakerMatcher.agreement(seconds, min(references[a.index].seconds, references[b.index].seconds))
                let fit = sqrt(one * a.score + two * b.score)
                let gain = (fit - single) / expected
                if gain > best?.gain ?? -1 {
                    best = (one >= two ? a.index : b.index, one >= two ? b.index : a.index, gain, fit / expected, min(one, two) / max(one, two))
                }
            }
        }
        return best
    }
}
