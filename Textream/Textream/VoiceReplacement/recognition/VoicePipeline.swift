import Foundation

typealias SpeakerEmbedding = (_ from: Double, _ to: Double) -> [Float]?

protocol SpeakerModel {
    func analyze(_ audio: Recording) -> SpeakerEmbedding
}

protocol TurnFilter {
    func accepts(_ turn: VoiceTurn, config: VoiceConfig) -> Bool
}

struct ProfileFilter: TurnFilter {
    func accepts(_ turn: VoiceTurn, config: VoiceConfig) -> Bool {
        !config.recognitionEnabled || config.includeUnprofiled || turn.speaker != nil
    }
}

struct VoicePipeline {
    var model: any SpeakerModel = CepstralModel()
    var filters: [any TurnFilter] = [ProfileFilter()]

    func enroll(_ audio: Recording, name: String, id: UUID = UUID()) -> VoiceProfile? {
        guard audio.duration >= 3 else { return nil }
        let embedding = model.analyze(audio)
        guard let vector = embedding(0, audio.duration) else { return nil }
        // Keep examples with the same duration as a typical turn. The full recording
        // still provides a reference across different sounds from the same speaker.
        let windowCount = min(8, max(2, Int(audio.duration / 1.4)))
        let window = audio.duration / Double(windowCount)
        let examples = (0..<windowCount).compactMap { index in
            embedding(Double(index) * window, Double(index + 1) * window)
        }
        guard examples.count >= 2 else { return nil }
        return VoiceProfile(id: id, name: name, vector: vector, examples: examples)
    }

    func turns(_ spans: [SpeechSpan], audio: Recording, profiles: [VoiceProfile], config: VoiceConfig) -> [VoiceTurn] {
        guard !spans.isEmpty else { return [] }
        let matcher = config.recognitionEnabled
            ? SpeakerMatcher(embedding: model.analyze(audio), profiles: profiles, threshold: Float(config.matchThreshold))
            : nil
        return groups(spans, duration: audio.duration, mode: config.mode).flatMap { group in
            let parts = config.mode == .single ? [group] : split(group, duration: audio.duration, matcher: matcher)
            return parts.compactMap { part -> VoiceTurn? in
                let text = part.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
                guard !text.isEmpty else { return nil }
                let ranges = part.compactMap { timing($0, duration: audio.duration) }
                let from = ranges.map(\.lowerBound).min() ?? 0
                let to = ranges.map(\.upperBound).max() ?? audio.duration
                let turn = VoiceTurn(text: text, speaker: matcher?.speaker(from: from, to: to))
                return filters.allSatisfy { $0.accepts(turn, config: config) } ? turn : nil
            }
        }
    }

    func format(_ turns: [VoiceTurn], config: VoiceConfig) -> String {
        guard config.mode == .labeled && config.labelsEnabled else {
            return turns.map(\.text).joined(separator: " ")
        }
        var lines = [String]()
        var previousSpeaker: String?
        for turn in turns {
            if let speaker = turn.speaker, speaker == previousSpeaker, let last = lines.indices.last {
                lines[last] += " " + turn.text
            } else {
                lines.append("(\(turn.speaker ?? "unprofiled")): \(turn.text)")
            }
            previousSpeaker = turn.speaker
        }
        return lines.joined(separator: "\n")
    }

    private func groups(_ spans: [SpeechSpan], duration: Double, mode: VoiceMode) -> [[SpeechSpan]] {
        guard !spans.isEmpty else { return [] }
        guard mode != .single else { return [spans] }
        var groups: [[SpeechSpan]] = [[]]
        var lastEnd: Double?
        for span in spans {
            if let range = timing(span, duration: duration) {
                if let lastEnd, range.lowerBound - lastEnd >= 0.38 { groups.append([]) }
                lastEnd = max(lastEnd ?? 0, range.upperBound)
            }
            groups[groups.count - 1].append(span)
        }
        return groups
    }

    private func timing(_ span: SpeechSpan, duration: Double) -> Range<Double>? {
        let end = span.start + span.duration
        guard span.start.isFinite, end.isFinite, span.start >= 0,
              min(end, duration) > span.start else { return nil }
        return span.start..<min(end, duration)
    }

    private func split(_ spans: [SpeechSpan], duration: Double, matcher: SpeakerMatcher?) -> [[SpeechSpan]] {
        guard let matcher else { return [spans] }
        let words = spans.enumerated().compactMap { index, span in
            timing(span, duration: duration).map { (index: index, time: $0) }
        }
        guard words.count >= 2, let first = words.first, let last = words.last else { return [spans] }
        // Compare separate windows on either side of each word boundary. Rank nearby
        // cuts together so several words near one voice change do not create extra turns.
        let cuts = zip(words, words.dropFirst()).compactMap { left, right -> (index: Int, time: Double, strength: Float)? in
            let end = min(left.time.upperBound, right.time.lowerBound)
            let start = right.time.lowerBound
            let before = max(first.time.lowerBound, end - 1.2)
            let after = min(last.time.upperBound, start + 1.2)
            guard end - before >= 0.60, after - start >= 0.60,
                  let strength = matcher.change(before: before..<end, after: start..<after) else { return nil }
            let textBeforeCut = spans[left.index..<right.index].map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
            let sentenceEnd = textBeforeCut.last.map { ".!?…".contains($0) } ?? false
            return (right.index, start, strength + (sentenceEnd ? 0.12 : 0))
        }.sorted {
            $0.strength == $1.strength ? $0.index < $1.index : $0.strength > $1.strength
        }
        var selected: [(index: Int, time: Double)] = []
        for cut in cuts where !selected.contains(where: { abs($0.time - cut.time) < 0.70 }) {
            selected.append((cut.index, cut.time))
        }
        let edges = [0] + selected.map(\.index).sorted() + [spans.count]
        return zip(edges, edges.dropFirst()).map { Array(spans[$0..<$1]) }
    }
}

private struct SpeakerMatcher {
    let embedding: SpeakerEmbedding
    let profiles: [VoiceProfile]
    let threshold: Float

    func speaker(from: Double, to: Double) -> String? {
        guard !profiles.isEmpty, let vector = embedding(from, to) else { return nil }
        let whole = match(vector, duration: to - from)
        guard to - from >= 2.4 else { return whole }
        let windowCount = Int((to - from) / 1.2)
        let width = (to - from) / Double(windowCount)
        let votes = (0..<windowCount).compactMap { index in
            let start = from + Double(index) * width
            return embedding(start, start + width).flatMap { match($0, duration: width) }
        }
        let distinct = Set(votes)
        // A whole-turn match can be misleading when several voices contributed to it.
        guard distinct.count <= 1 else { return nil }
        if let whole, distinct.isEmpty || distinct.contains(whole) { return whole }
        return votes.count >= 2 && votes.count * 2 >= windowCount ? votes.first : nil
    }

    func change(before: Range<Double>, after: Range<Double>) -> Float? {
        guard let left = embedding(before.lowerBound, before.upperBound),
              let right = embedding(after.lowerBound, after.upperBound),
              let similarity = Self.cosine(left, right) else { return nil }
        let leftName = match(left, duration: before.upperBound - before.lowerBound)
        let rightName = match(right, duration: after.upperBound - after.lowerBound)
        if let leftName, let rightName {
            guard leftName != rightName, similarity < 0.88 else { return nil }
            return 1.2 - similarity + boundaryAgreement(before: before, after: after, left: left, right: right)
        }

        // Missing a profile match is not itself a speaker change. Require stronger
        // acoustic separation and a consistent voice on the side with no match.
        let limit: Float = leftName == nil && rightName == nil ? 0.57 : 0.73
        guard similarity < limit,
              leftName != nil || internallySimilar(before),
              rightName != nil || internallySimilar(after) else { return nil }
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

    private func internallySimilar(_ range: Range<Double>) -> Bool {
        let middle = (range.lowerBound + range.upperBound) / 2
        guard let start = embedding(range.lowerBound, middle),
              let end = embedding(middle, range.upperBound),
              let similarity = Self.cosine(start, end) else { return false }
        return similarity >= 0.72
    }

    private func match(_ vector: [Float], duration: Double) -> String? {
        let ranked = profiles.compactMap { profile -> (String, Float)? in
            guard let overall = Self.cosine(vector, profile.vector) else { return nil }
            let examples = (profile.examples ?? []).compactMap { Self.cosine(vector, $0) }.sorted(by: >).prefix(2)
            let score = examples.isEmpty ? overall : max(overall, overall * 0.55 + examples.reduce(0, +) / Float(examples.count) * 0.45)
            return (profile.name, score)
        }.sorted { $0.1 > $1.1 }
        let slack: Float = duration < 1.8 ? 0.04 : 0
        guard let best = ranked.first, best.1 >= max(0.5, threshold - slack),
              best.1 - (ranked.dropFirst().first?.1 ?? -1) >= 0.02 else { return nil }
        return best.0
    }

    private static func cosine(_ a: [Float], _ b: [Float]) -> Float? {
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
