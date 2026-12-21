import Foundation

private final class WindowSpeakerModel: SpeakerModel {
    private(set) var windows: [(from: Double, to: Double)] = []
    private(set) var analysisCount = 0
    let identifier = VoicePipeline.firstModel

    func analyze(_ audio: Recording) -> SpeakerEmbedding {
        analysisCount += 1
        return { from, to in
            guard to > from else { return nil }
            self.windows.append((from, to))
            let mid = (from + to) / 2
            return mid < 2.0 ? [1, 0] : [0, 1]
        }
    }
}

private struct VoteModel: SpeakerModel {
    let identifier = VoicePipeline.firstModel
    let votes: [[Float]]

    func analyze(_ audio: Recording) -> SpeakerEmbedding {
        { from, to in to - from > 2 ? [1, 0] : votes[Int((from + to) / 2 / 1.2)] }
    }
}

@main struct VoicePipelineChecks {
    static func main() throws {
        let model = WindowSpeakerModel()
        let pipeline = VoicePipeline(model: model)
        let profiles = [
            VoiceProfile(name: "EFE", vector: [1, 0]),
            VoiceProfile(name: "Murat", vector: [0, 1]),
        ]
        var config = VoiceConfiguration()
        config.mode = .labeled
        let audio = Recording(samples: [Float](repeating: 0.1, count: 48_000 * 4), rate: 48_000)

        func render(_ spans: [SpeechSpan], profiles: [VoiceProfile], audio: Recording = audio) -> String {
            var voices = UnprofiledVoices()
            return pipeline.format(pipeline.turns(spans, audio: audio, profiles: profiles, config: config, voices: &voices), config: config)
        }

        let punctuated = [
            SpeechSpan(text: "Merhaba", start: 0.3, duration: 0.5),
            SpeechSpan(text: ",", start: 0, duration: 0),
            SpeechSpan(text: " nasılsın", start: 0.9, duration: 0.6),
            SpeechSpan(text: "?", start: 0, duration: 0),
        ]
        precondition(render(punctuated, profiles: profiles) == "(EFE): Merhaba, nasılsın?",
                     "Untimed punctuation should stay with the spoken words")
        precondition(model.windows.count == 1 && model.windows[0].from == 0.3 && model.windows[0].to == 1.5,
                     "Untimed punctuation should be excluded from the embedding window")

        let untimed = [SpeechSpan(text: "Kısa cümle.", start: 0, duration: 0)]
        let shortAudio = Recording(samples: [Float](repeating: 0.1, count: 48_000), rate: 48_000)
        precondition(render(untimed, profiles: profiles, audio: shortAudio) == "(EFE): Kısa cümle.",
                     "Untimed speech should use the full recording when it contains one speaker")
        precondition(model.windows.last?.from == 0 && model.windows.last?.to == 1)
        precondition(render(untimed, profiles: profiles) == "(unprofiled): Kısa cümle.",
                     "Untimed speech containing conflicting speaker matches should stay unprofiled")

        let paused = [
            SpeechSpan(text: "Ben Efe.", start: 0.2, duration: 0.9),
            SpeechSpan(text: " Ben de Murat.", start: 2.3, duration: 1.0),
        ]
        precondition(render(paused, profiles: profiles) == "(EFE): Ben Efe.\n(Murat): Ben de Murat.",
                     "Pause-separated turns should retain their speaker labels")

        let rapid = [
            SpeechSpan(text: "Ben Efe", start: 0.4, duration: 1.6),
            SpeechSpan(text: ".", start: 0, duration: 0),
            SpeechSpan(text: " Ben de Murat.", start: 2, duration: 1.6),
        ]
        let analysesBeforeRapid = model.analysisCount
        precondition(render(rapid, profiles: profiles) == "(EFE): Ben Efe.\n(Murat): Ben de Murat.",
                     "A change of speaker without a pause should split at a word boundary")
        precondition(model.analysisCount == analysesBeforeRapid + 1,
                     "All speaker windows in the request should reuse one audio analysis")

        let onlyEfe = [profiles[0]]
        precondition(render(rapid, profiles: onlyEfe) == "(EFE): Ben Efe.\n(unprofiled 1): Ben de Murat.",
                     "An unprofiled speaker following a known speaker should retain a separate turn")
        precondition(render(rapid, profiles: []) == "(unprofiled 1): Ben Efe.\n(unprofiled 2): Ben de Murat.",
                     "Distinct, stable voices should split and get their own numbers when there are no profiles")
        config.numberUnprofiled = false
        precondition(render(rapid, profiles: []) == "(unprofiled): Ben Efe.\n(unprofiled): Ben de Murat.", "Numbers must be optional")
        config.numberUnprofiled = true
        checkNumbers()
        config.includeUnprofiled = false
        precondition(render(rapid, profiles: onlyEfe) == "(EFE): Ben Efe.",
                     "Excluding unprofiled speech should retain only matched turns")
        config.recognitionEnabled = false
        config.labelsEnabled = false
        let analysesBeforeDisabled = model.analysisCount
        precondition(render(paused, profiles: onlyEfe) == "Ben Efe. Ben de Murat.",
                     "Disabling recognition should bypass profile filtering")
        precondition(model.analysisCount == analysesBeforeDisabled, "Disabling recognition should skip audio analysis")

        config = VoiceConfiguration()
        config.mode = .plain
        precondition(render(paused, profiles: profiles) == "Ben Efe. Ben de Murat.",
                     "Plain mode should join turns without labels")
        config.mode = .labeled
        let sameSpeaker = [
            SpeechSpan(text: "Merhaba.", start: 0.1, duration: 0.55),
            SpeechSpan(text: " Nasılsın?", start: 1.2, duration: 0.55),
        ]
        precondition(render(sameSpeaker, profiles: profiles) == "(EFE): Merhaba. Nasılsın?",
                     "Adjacent turns with the same confirmed profile should share a label")

        let ambiguous = [profiles[0], VoiceProfile(name: "Similar", vector: [0.995, 0.1])]
        let twoSeconds = Recording(samples: [Float](repeating: 0.1, count: 96_000), rate: 48_000)
        precondition(render(untimed, profiles: ambiguous, audio: twoSeconds).hasPrefix("(unprofiled):"),
                     "Nearly tied profiles should leave the speaker unmatched")
        let borderline = [VoiceProfile(name: "Borderline", vector: [0.86, 0.51])]
        precondition(render(untimed, profiles: borderline, audio: twoSeconds).hasPrefix("(unprofiled):"),
                     "Long turns should require the configured similarity threshold")
        precondition(render(untimed, profiles: borderline, audio: shortAudio).hasPrefix("(Borderline):"),
                     "Short turns should use the relaxed similarity threshold")
        let incompatible = [VoiceProfile(name: "Different model", vector: [1, 0, 0])]
        precondition(render(untimed, profiles: incompatible, audio: shortAudio).hasPrefix("(unprofiled):"),
                     "Incompatible embedding dimensions should be ignored")

        let oldProfile = try JSONDecoder().decode(VoiceProfile.self, from: Data("""
        {"id":"FE4CC998-797D-492B-8F3F-17376157709C","name":"Legacy","vector":[1,0]}
        """.utf8))
        precondition(oldProfile.examples == nil && render(untimed, profiles: [oldProfile], audio: shortAudio).hasPrefix("(Legacy):"),
                     "Saved profiles without short examples must still match")
        let betterReference = VoiceProfile(name: "Legacy", vector: [0.79, 0.61], examples: [[1, 0], [0.99, 0.14]])
        precondition(render(untimed, profiles: [betterReference], audio: shortAudio).hasPrefix("(Legacy):"),
                     "Representative short enrollment examples should support a borderline overall match")
        let voice = Recording(samples: (0..<192_000).map { $0 / 100 % 2 == 0 ? 0.1 : -0.1 }, rate: 48_000)
        let refreshed = VoiceProfile(id: oldProfile.id, name: oldProfile.name, sample: pipeline.sample(voice, source: "microphone:a")!)
        precondition(refreshed.id == oldProfile.id && refreshed.examples?.count == 2,
                     "Re-recording should retain the profile identity and save short examples")

        // A second input adds a sample, and either one can match.
        let other = VoiceSample(vector: [0, 1], examples: nil, source: "microphone:b", model: VoicePipeline.firstModel)
        let first = VoiceSample(vector: [1, 0], examples: nil, source: "microphone:a", model: VoicePipeline.firstModel)
        let both = VoiceProfile(name: "Both", sample: first).adding(other)
        precondition(both.samples.count == 2 && both.adding(other).samples.count == 2 && both.covers("microphone:b") && !both.covers("computer"))
        precondition(render(paused, profiles: [both]) == "(Both): Ben Efe. Ben de Murat.", "Every sample should be able to match")
        let foreign = VoiceProfile(name: "Foreign", sample: VoiceSample(vector: [1, 0], examples: nil, source: nil, model: "other"))
        precondition(!pipeline.canMatch([foreign]) && render(untimed, profiles: [foreign], audio: shortAudio).hasPrefix("(unprofiled):"),
                     "Vectors of another speaker model must not be compared")

        // Profiles from older builds keep matching until a new sample replaces the old model.
        let speech = Recording(samples: (0..<64_000).map { frame -> Float in
            let time = Double(frame) / 16_000
            return Float(0.1 * sin(900 * time) + 0.06 * sin((2600 + 900 * sin(9 * time)) * time) + 0.02 * sin(7000 * time))
        }, rate: 16_000)
        let phrase = [SpeechSpan(text: "Merhaba.", start: 0.2, duration: 2)]
        let old = VoiceProfile(name: "Old", sample: VoicePipeline(model: CepstralModel()).sample(speech)!)
        let current = VoicePipeline()
        func name(_ profile: VoiceProfile) -> String? {
            var voices = UnprofiledVoices()
            return current.turns(phrase, audio: speech, profiles: [profile], config: config, voices: &voices).first?.speaker
        }
        precondition(old.isOutdated && name(old) == "Old",
                     "Profiles from older builds must still match")
        let updated = old.adding(current.sample(speech, source: "microphone:a")!)
        precondition(!updated.isOutdated && updated.samples.count == 1, "A new sample should replace samples of the older model")
        precondition(name(updated) == "Old",
                     "Profiles of the current model must match")
        let silent = CepstralFrames(Recording(samples: [Float](repeating: 0, count: 16_000), rate: 16_000))
        precondition(silent?.voiced(from: 0, to: 1) == nil, "Silence must not describe a voice")

        // Filtering has to separate voices even in single speaker mode.
        config = VoiceConfiguration()
        config.includeUnprofiled = false
        precondition(render(rapid, profiles: onlyEfe) == "Ben Efe.", "Single speaker filtering should drop only the other voice")

        let noise = Recording(samples: (0..<128_000).map { $0 % 2 == 0 ? 0.0005 : -0.0005 }, rate: 16_000)
        precondition(VoicePipeline().sample(noise) == nil, "A silent room must not become a profile")
        checkVotes()

        checkCepstralWindows()
        print("Voice pipeline speaker checks passed")
    }

    private static func checkNumbers() {
        let one: [Float] = [1, 0, 0], two: [Float] = [0, 1, 0], three: [Float] = [0, 0, 1]
        var voices = UnprofiledVoices()
        let numbers = [(one, 2.0), (two, 3), (one, 0.5), (three, 0.9), (three, 2), (two, 1), (one, 4)].map { voices.number(of: $0.0, seconds: $0.1) }
        precondition(numbers == [1, 2, 1, nil, 3, 2, 1], "A voice should keep its number, and a short sound must not add a person")
        // Two seconds of one voice agree by about 0.5, so 0.31 falls between the limits.
        var unsure = UnprofiledVoices()
        precondition(unsure.number(of: [1, 0], seconds: 2) == 1 && unsure.number(of: [0.31, 0.95], seconds: 2) == nil,
                     "A turn between two voices should stay without a number")

        var pair = UnprofiledVoices()
        precondition(pair.number(of: [1, 0, 0], seconds: 3) == 1 && pair.number(of: [0, 1, 0], seconds: 3) == 2)
        precondition(pair.number(of: [0.2, 0.2, 0.96], seconds: 3) == nil, "Two people at once must not become a third person")

        // Numbers carry over between requests, and turns of one person join.
        let pipeline = VoicePipeline(model: WindowSpeakerModel())
        var config = VoiceConfiguration()
        config.mode = .labeled
        let audio = Recording(samples: [Float](repeating: 0.1, count: 48_000 * 4), rate: 48_000)
        func turns(_ spans: [SpeechSpan], _ voices: inout UnprofiledVoices) -> [VoiceTurn] {
            pipeline.turns(spans, audio: audio, profiles: [], config: config, voices: &voices)
        }
        var session = UnprofiledVoices()
        let first = SpeechSpan(text: "Bir.", start: 0.2, duration: 1.5), second = SpeechSpan(text: "İki.", start: 2.2, duration: 1.5)
        let all = turns([second], &session) + turns([first], &session) + turns([first, second], &session)
        precondition(pipeline.format(all, config: config) == "(unprofiled 1): İki.\n(unprofiled 2): Bir. Bir.\n(unprofiled 1): İki.",
                     "Numbers must stay the same between requests")
        checkOverlaps()
        config.mode = .plain
        precondition(pipeline.format(all, config: config) == "İki. Bir. Bir. İki.")
    }

    private static func checkOverlaps() {
        // Efe until 4 s, both until 8 s, then Murat.
        let detector = OverlapDetector(embedding: { from, to in
            let middle = (from + to) / 2
            return middle < 4 ? [1, 0, 0] : middle < 8 ? [0.8, 0.6, 0] : [0, 1, 0]
        }, references: [.init(speaker: .profile("Efe"), vectors: [[0, 0, 1], [1, 0, 0]], seconds: 8),
                        .init(speaker: .unprofiled(1), vectors: [[0, 1, 0]], seconds: 8)])
        let words = (0..<30).map { Double($0) * 0.4..<Double($0) * 0.4 + 0.36 }
        let found = detector.speakers(of: words)
        precondition(found[2] == nil && found[15] == [.profile("Efe"), .unprofiled(1)] && found[27] == nil, "Only the blended stretch overlaps")
        precondition(detector.speakers(of: []).isEmpty && detector.speakers(of: [words[15]]) == [nil], "A short sound must not overlap")
        let alone = OverlapDetector(embedding: detector.embedding, references: [detector.references[0]])
        precondition(alone.speakers(of: words).allSatisfy { $0 == nil }, "An overlap needs two known voices")

        // The first reference is quieter, and the text starts with a mark that has no time.
        let quiet = OverlapDetector(embedding: { _, _ in [0.6, 0.8, 0] }, references: [detector.references[0], detector.references[1]])
        precondition(quiet.speakers(of: words)[3] == [.unprofiled(1), .profile("Efe")], "The louder voice comes first")

        let turns = [VoiceTurn(text: "Bir {end}", speakers: [.profile("Efe")], start: 0, end: 2),
                     VoiceTurn(text: "iki", speakers: [.profile("Efe"), .unprofiled(1)], start: 2, end: 4),
                     VoiceTurn(text: "üç", speakers: [.unprofiled(1), .profile("Efe")], start: 4, end: 61),
                     VoiceTurn(text: "dört", speakers: [], start: 3700, end: 3701)]
        var config = VoiceConfiguration()
        config.mode = .labeled
        precondition(VoicePipeline().format(turns, config: config)
                     == "(Efe): Bir {end}\n(Efe + unprofiled 1): iki üç\n(unprofiled): dört", "Overlaps need both names")
        config.lineTemplate = "[{start}-{end}] {speaker} {x} - {text}"
        precondition(VoicePipeline().format(turns, config: config).hasPrefix("[0:00-0:02] Efe {x} - Bir {end}\n[0:02-1:01] Efe + unprofiled 1 {x} - iki üç\n[1:01:40"))
        let same = [turns[1], turns[2]]
        precondition(VoicePipeline().format(same, config: config, appends: true).hasPrefix(VoicePipeline().format([turns[1]], config: config, appends: true) + "\n"),
                     "A field that cannot be corrected must only receive new text")
        config.lineTemplate = "{speaker}"
        precondition(config.validated().lineTemplate == VoiceConfiguration.defaultLineTemplate, "A template must keep the words")
        let transcript = VoiceTranscript(text: "x", turns: turns, isFinal: true)
        precondition(transcript.chatMessages.map(\.name) == ["Efe", "Efe + unprofiled 1", "unprofiled"] && transcript.chatMessages[1].content == "iki üç")
        let json = try! JSONSerialization.jsonObject(with: transcript.json()) as! [String: Any]
        let list = json["turns"] as! [[String: Any]]
        precondition(json["version"] as? Int == 1 && list.count == 4 && list[1]["overlap"] as? Bool == true && list[3]["start"] as? Double == 3700)
    }

    private static func checkVotes() {
        let profiles = [VoiceProfile(name: "A", vector: [1, 0]), VoiceProfile(name: "B", vector: [0, 1])]
        func speaker(_ votes: [[Float]]) -> String? {
            let model = VoteModel(votes: votes)
            let matcher = SpeakerMatcher(Recording(samples: [], rate: 48_000), model: model, envelope: model, profiles: profiles, threshold: 0.88)
            return matcher.speaker(from: 0, to: Double(votes.count) * 1.2)
        }
        precondition(speaker([[1, 0], [1, 0], [0, 1], [1, 0], [1, 0]]) == "A", "One stray window must not reject a long turn")
        precondition(speaker([[1, 0], [0, 1], [0, 1], [1, 0]]) == nil, "Mixed voices should stay unprofiled")
    }

    private static func checkCepstralWindows() {
        let rate = 16_000.0
        // Generate the same harmonic spectrum at two gains and put silence between them.
        let tone = (0..<12_800).map { frame -> Float in
            let angle = Double(frame) / rate * 2 * Double.pi
            return Float(0.1 * sin(140 * angle) + 0.08 * sin(420 * angle) + 0.05 * sin(980 * angle))
        }
        let silence = [Float](repeating: 0, count: 3_200)
        let recording = Recording(samples: tone + silence + tone.map { $0 * 0.05 }, rate: rate)
        let embedding = CepstralModel().analyze(recording)
        guard let loud = embedding(0, 0.8), let quiet = embedding(1, 1.8) else {
            preconditionFailure("The speaker model should accept both loud and quiet speech windows")
        }
        precondition(loud.count == 28 && quiet.count == loud.count)
        let similarity = zip(loud, quiet).reduce(Float.zero) { $0 + $1.0 * $1.1 }
        precondition(similarity > 0.95, "Gain changes should have little effect on the embedding")
        func cosine(_ samples: [Float], _ sampleRate: Double) -> Float {
            let other = CepstralModel().analyze(Recording(samples: samples, rate: sampleRate))(0, 0.8)!
            return zip(loud, other).reduce(Float.zero) { $0 + $1.0 * $1.1 }
        }
        precondition(cosine(tone.map { $0 + 0.02 }, rate) > 0.99, "A constant offset should not change the voice")
        var clicked = tone.map { $0 * 0.2 }
        for index in 6000..<6010 { clicked[index] = 0.95 }
        precondition(cosine(clicked, rate) > 0.5, "A click must not hide quiet speech")
        for other in [24_000.0, 44_100, 48_000, 96_000] {
            let resampled = (0..<Int(other * 0.8)).map { frame -> Float in
                let angle = Double(frame) / other * 2 * Double.pi
                return Float(0.1 * sin(140 * angle) + 0.08 * sin(420 * angle) + 0.05 * sin(980 * angle))
            }
            precondition(cosine(resampled, other) > 0.9, "The sample rate should have little effect at \(other) Hz")
        }
        precondition(embedding(0.8, 1) == nil && embedding(-1, -0.5) == nil,
                     "Silent and invalid windows must not produce speaker embeddings")
    }
}
