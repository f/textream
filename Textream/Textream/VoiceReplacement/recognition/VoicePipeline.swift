import Foundation

typealias SpeakerEmbedding = (_ from: Double, _ to: Double) -> [Float]?

protocol SpeakerModel {
    /// Vectors are only comparable when they come from the same model.
    var identifier: String { get }
    func analyze(_ audio: Recording) -> SpeakerEmbedding
    /// How likely two vectors are the same speaker, on the scale of the match threshold.
    func similarity(_ a: [Float], _ b: [Float]) -> Float?
}

extension SpeakerModel {
    func similarity(_ a: [Float], _ b: [Float]) -> Float? { SpeakerMatcher.cosine(a, b) }
}

protocol TurnFilter {
    func accepts(_ turn: VoiceTurn, config: VoiceConfiguration) -> Bool
}

struct ProfileFilter: TurnFilter {
    func accepts(_ turn: VoiceTurn, config: VoiceConfiguration) -> Bool {
        !config.recognitionEnabled || config.includeUnprofiled || turn.speakers.contains { if case .profile = $0 { true } else { false } }
    }
}

struct VoicePipeline {
    /// Makes new profiles.
    var model: any SpeakerModel = MixtureModel()
    /// Matches profiles that `model` cannot read.
    var envelope: any SpeakerModel = CepstralModel()
    var filters: [any TurnFilter] = [ProfileFilter()]

    nonisolated static let firstModel = "cepstral-1"
    private static let speechFloor: Float = 0.003

    /// Nil unless the recording holds at least two seconds of audible speech.
    func sample(_ audio: Recording, source: String? = nil) -> VoiceSample? {
        guard audio.duration >= 3, let speech = speechRange(audio) else { return nil }
        let embedding = model.analyze(audio)
        guard let vector = embedding(speech.lowerBound, speech.upperBound) else { return nil }
        // Keep examples with the same duration as a typical turn. The full recording
        // still provides a reference across different sounds from the same speaker.
        let duration = speech.upperBound - speech.lowerBound
        let windowCount = min(8, max(2, Int(duration / 1.4)))
        let window = duration / Double(windowCount)
        let examples = (0..<windowCount).compactMap { index in
            embedding(speech.lowerBound + Double(index) * window, speech.lowerBound + Double(index + 1) * window)
        }
        guard examples.count >= 2 else { return nil }
        return VoiceSample(vector: vector, examples: examples, source: source, model: model.identifier)
    }

    func canMatch(_ profiles: [VoiceProfile]) -> Bool {
        profiles.contains { $0.samples.contains { [model.identifier, envelope.identifier].contains($0.modelIdentifier) } }
    }

    /// Another profile the matcher is likely to confuse with this sample.
    func similarProfile(to sample: VoiceSample, among profiles: [VoiceProfile]) -> VoiceProfile? {
        profiles.first { profile in
            profile.samples.contains { other in
                other.modelIdentifier == model.identifier
                    && (model.similarity(sample.vector, other.vector) ?? 0) >= Float(VoiceConfiguration.defaultThreshold)
            }
        }
    }

    /// The recording without leading and trailing room noise.
    private func speechRange(_ audio: Recording) -> ClosedRange<Double>? {
        let block = max(1, Int(audio.rate * 0.025))
        let audible = stride(from: 0, to: audio.samples.count, by: block).filter { start in
            let part = audio.samples[start..<min(start + block, audio.samples.count)]
            let mean = part.reduce(0, +) / Float(part.count)
            let power = part.reduce(Float.zero) { $0 + ($1 - mean) * ($1 - mean) } / Float(part.count)
            return power > Self.speechFloor * Self.speechFloor
        }
        guard Double(audible.count * block) / audio.rate >= 2, let first = audible.first, let last = audible.last else { return nil }
        return Double(first) / audio.rate...min(audio.duration, Double(last + block) / audio.rate)
    }

    /// `voices` carries the numbers of voices without a profile from one request to the next.
    /// `offset` is the time in the session at which the recording starts.
    func turns(_ spans: [SpeechSpan], audio: Recording, profiles: [VoiceProfile], config: VoiceConfiguration,
               voices: inout UnprofiledVoices, offset: Double = 0) -> [VoiceTurn] {
        guard !spans.isEmpty else { return [] }
        let matcher = config.recognitionEnabled
            ? SpeakerMatcher(audio, model: model, envelope: envelope, profiles: profiles, threshold: Float(config.matchThreshold))
            : nil
        return groups(spans, duration: audio.duration, segmented: config.segmentsSpeakers).flatMap { group -> [VoiceTurn] in
            let parts = !config.segmentsSpeakers ? [group] : split(group, duration: audio.duration, matcher: matcher)
            return parts.flatMap { part -> [VoiceTurn] in
                let detector = config.findsOverlaps ? matcher?.overlaps(with: voices) : nil
                return overlaps(in: part, duration: audio.duration, detector: detector).compactMap { piece -> VoiceTurn? in
                    let text = piece.spans.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
                    guard !text.isEmpty else { return nil }
                    let ranges = piece.spans.compactMap { timing($0, duration: audio.duration) }
                    let from = ranges.map(\.lowerBound).min() ?? 0
                    let to = ranges.map(\.upperBound).max() ?? audio.duration
                    var speakers = piece.speakers ?? []
                    if speakers.isEmpty, let matcher {
                        if let name = matcher.speaker(from: from, to: to) {
                            speakers = [.profile(name)]
                        } else if config.numbersVoices, let voice = matcher.unprofiledVoice(from: from, to: to),
                                  let number = voices.number(of: voice, seconds: to - from) {
                            speakers = [.unprofiled(number)]
                        }
                    }
                    let turn = VoiceTurn(text: text, speakers: speakers, start: offset + from, end: offset + to)
                    return filters.allSatisfy { $0.accepts(turn, config: config) } ? turn : nil
                }
            }
        }
    }

    /// Separates the words that two known voices spoke at the same time.
    private func overlaps(in spans: [SpeechSpan], duration: Double, detector: OverlapDetector?) -> [(spans: [SpeechSpan], speakers: [VoiceSpeaker]?)] {
        guard let detector else { return [(spans, nil)] }
        let timed = spans.compactMap { timing($0, duration: duration) }
        var found = detector.speakers(of: timed)[...]
        var pieces = [(spans: [SpeechSpan], speakers: [VoiceSpeaker]?)]()
        for span in spans {
            // Text without a time belongs to the word before it, or to the first word.
            let speakers = timing(span, duration: duration) != nil ? found.removeFirst() : pieces.isEmpty ? found.first ?? nil : pieces[pieces.count - 1].speakers
            if pieces.isEmpty || pieces[pieces.count - 1].speakers != speakers { pieces.append(([], speakers)) }
            pieces[pieces.count - 1].spans.append(span)
        }
        return pieces
    }

    /// With `appends`, a new turn never changes the lines before it.
    func format(_ turns: [VoiceTurn], config: VoiceConfiguration, appends: Bool = false) -> String {
        guard config.showsLabels else {
            return turns.map(\.text).joined(separator: " ")
        }
        // Joining a turn to the line before changes everything after `{text}` and the end time.
        let rewrites = config.lineTemplate.contains("{end}") || !config.lineTemplate.hasSuffix("{text}")
        return (appends && rewrites ? turns : VoiceTurn.joined(turns)).map { $0.formatted(config.lineTemplate) }.joined(separator: "\n")
    }

    private func groups(_ spans: [SpeechSpan], duration: Double, segmented: Bool) -> [[SpeechSpan]] {
        guard !spans.isEmpty else { return [] }
        guard segmented else { return [spans] }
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
            let before = max(first.time.lowerBound, end - SpeakerMatcher.changeWindow)
            let after = min(last.time.upperBound, start + SpeakerMatcher.changeWindow)
            guard end - before >= 0.60, after - start >= 0.60,
                  let strength = matcher.change(before: before..<end, after: start..<after) else { return nil }
            let textBeforeCut = spans[left.index..<right.index].map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
            let sentenceEnd = textBeforeCut.last.map { ".!?…".contains($0) } ?? false
            return (right.index, start, strength + (sentenceEnd ? 0.12 : 0))
        }.sorted {
            $0.strength == $1.strength ? $0.index < $1.index : $0.strength > $1.strength
        }
        var selected: [(index: Int, time: Double)] = []
        for cut in cuts where !selected.contains(where: { abs($0.time - cut.time) < 1.2 }) {
            selected.append((cut.index, cut.time))
        }
        let edges = [0] + selected.map(\.index).sorted() + [spans.count]
        return zip(edges, edges.dropFirst()).map { Array(spans[$0..<$1]) }
    }
}
