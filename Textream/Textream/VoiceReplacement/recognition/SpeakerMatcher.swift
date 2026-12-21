import Foundation

struct SpeakerMatcher {
    private struct Reader {
        let model: any SpeakerModel
        let embedding: SpeakerEmbedding
    }

    /// Seconds compared on each side of a possible voice change.
    static let changeWindow = 1.8

    private let readers: [Reader]
    private let embedding: SpeakerEmbedding
    private let profiles: [VoiceProfile]
    private let threshold: Float

    init(_ audio: Recording, model: any SpeakerModel, envelope: any SpeakerModel, profiles: [VoiceProfile], threshold: Float) {
        let main = Reader(model: model, embedding: model.analyze(audio))
        embedding = main.embedding
        // Only profiles from older builds need the envelope.
        let needed = Set(profiles.flatMap { $0.samples.map(\.modelIdentifier) })
        let old = envelope.identifier != model.identifier && needed.contains(envelope.identifier)
        readers = old ? [main, Reader(model: envelope, embedding: envelope.analyze(audio))] : [main]
        self.profiles = profiles
        self.threshold = threshold
    }

    func speaker(from: Double, to: Double) -> String? {
        guard !profiles.isEmpty else { return nil }
        let whole = match(from..<to)
        guard to - from >= 2.4 else { return whole }
        let windowCount = Int((to - from) / 1.2)
        let width = (to - from) / Double(windowCount)
        var votes = [String: Int]()
        for index in 0..<windowCount {
            let start = from + Double(index) * width
            if let name = match(start..<(start + width)) {
                votes[name, default: 0] += 1
            }
        }
        guard let top = votes.max(by: { $0.value < $1.value }) else { return whole }
        // A whole-turn match can be misleading when several voices contributed to it.
        // One stray window in a long turn is normal, so require a clear majority.
        guard top.value * 4 >= votes.values.reduce(0, +) * 3 else { return nil }
        // Short windows alone are weak evidence. A stranger can pass several of them.
        return whole == top.key ? whole : nil
    }

    /// The voice of a turn without a profile. Nil when the turn is close to a profile,
    /// because it may be that person or a mix of voices.
    func unprofiledVoice(from: Double, to: Double) -> [Float]? {
        if let best = scores(from..<to).first, best.score >= limit(to - from) - 0.03 { return nil }
        return embedding(from, to)
    }

    /// How strongly the voice changes between two stretches, or nil when it does not.
    func change(before: Range<Double>, after: Range<Double>) -> Float? {
        guard let left = embedding(before.lowerBound, before.upperBound),
              let right = embedding(after.lowerBound, after.upperBound),
              let similarity = Self.cosine(left, right) else { return nil }
        let leftName = match(before)
        let rightName = match(after)
        if let leftName, let rightName {
            guard leftName != rightName else { return nil }
        } else {
            // One voice resembles itself less in short windows. Missing a profile match
            // is not itself a change, but a match on one side makes it more likely.
            let length = Float(min(before.upperBound - before.lowerBound, after.upperBound - after.lowerBound))
            let limit = 0.25 + 0.25 * (min(length, Float(Self.changeWindow)) - Float(Self.changeWindow))
            guard similarity < (leftName == rightName ? limit : limit + 0.08) else { return nil }
        }
        return 1 - similarity + boundaryAgreement(before: before, after: after, left: left, right: right)
    }

    private func boundaryAgreement(before: Range<Double>, after: Range<Double>, left: [Float], right: [Float]) -> Float {
        // The wider windows establish who was speaking. The audio immediately around
        // the cut helps keep the last word of a turn with the correct speaker.
        guard let nearLeft = embedding(max(before.lowerBound, before.upperBound - 0.42), before.upperBound),
              let nearRight = embedding(after.lowerBound, min(after.upperBound, after.lowerBound + 0.42)),
              let leftSame = Self.cosine(nearLeft, left), let rightSame = Self.cosine(nearRight, right),
              let leftAcross = Self.cosine(nearLeft, right), let rightAcross = Self.cosine(nearRight, left) else { return 0 }
        return 0.5 * (leftSame + rightSame - leftAcross - rightAcross)
    }

    private func match(_ range: Range<Double>) -> String? {
        // Older models score strangers higher, so scores of two models cannot be ranked
        // together. An old profile only names a turn that no current profile fits.
        let all = scores(range)
        for reader in readers {
            let ranked = all.filter { $0.model == reader.model.identifier }
            guard let best = ranked.first, best.score >= limit(range.upperBound - range.lowerBound) else { continue }
            return best.score - (ranked.dropFirst().first?.score ?? -1) >= 0.02 ? best.name : nil
        }
        return nil
    }

    /// Scores of one voice are lower in short speech and higher in long speech.
    private func limit(_ duration: Double) -> Float {
        let slack: Float = duration < 1.8 ? 0.04 : duration < 3 ? 0 : -0.02
        return min(0.98, max(0.5, threshold - slack))
    }

    /// Every profile, most similar first.
    private func scores(_ range: Range<Double>) -> [(name: String, score: Float, model: String)] {
        let vectors = readers.compactMap { reader in
            reader.embedding(range.lowerBound, range.upperBound).map { (model: reader.model, vector: $0) }
        }
        return profiles.compactMap { profile -> (name: String, score: Float, model: String)? in
            profile.samples.compactMap { sample -> (name: String, score: Float, model: String)? in
                guard let voice = vectors.first(where: { $0.model.identifier == sample.modelIdentifier }),
                      let score = score(voice.vector, sample, voice.model) else { return nil }
                return (profile.name, score, sample.modelIdentifier)
            }.max { $0.score < $1.score }
        }.sorted { $0.score > $1.score }
    }

    private func score(_ vector: [Float], _ sample: VoiceSample, _ model: any SpeakerModel) -> Float? {
        guard let overall = model.similarity(vector, sample.vector) else { return nil }
        let examples = (sample.examples ?? []).compactMap { model.similarity(vector, $0) }.sorted(by: >).prefix(2)
        guard !examples.isEmpty else { return overall }
        return max(overall, overall * 0.55 + examples.reduce(0, +) / Float(examples.count) * 0.45)
    }

    /// Finds this recording's overlaps between profiles and the voices numbered so far.
    func overlaps(with voices: UnprofiledVoices) -> OverlapDetector {
        // Samples of older models describe voices in another way and cannot be blended.
        let known = profiles.compactMap { profile -> OverlapDetector.Reference? in
            let vectors = profile.samples.filter { $0.modelIdentifier == readers[0].model.identifier }.map(\.vector)
            return vectors.isEmpty ? nil : .init(speaker: .profile(profile.name), vectors: vectors, seconds: 8)
        }
        return OverlapDetector(embedding: embedding, references: known + voices.references)
    }

    /// Typical cosine of two vectors of one voice, for the length of speech behind each.
    static func agreement(_ a: Double, _ b: Double) -> Float {
        // Very short speech is noisy, and a small divisor would turn that noise into a match.
        func reliability(_ seconds: Double) -> Double { max(0.8, seconds) / (max(0.8, seconds) + 2) }
        return Float(sqrt(reliability(a) * reliability(b)))
    }

    static func cosine(_ a: [Float], _ b: [Float]) -> Float? {
        guard !a.isEmpty, a.count == b.count else { return nil }
        var dot: Float = 0
        var leftNorm: Float = 0
        var rightNorm: Float = 0
        for (left, right) in zip(a, b) {
            dot += left * right
            leftNorm += left * left
            rightNorm += right * right
        }
        let denominator = sqrt(leftNorm * rightNorm)
        guard dot.isFinite, denominator.isFinite, denominator > 0 else { return nil }
        return dot / denominator
    }
}
