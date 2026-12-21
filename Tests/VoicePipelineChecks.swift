import Foundation

private final class WindowSpeakerModel: SpeakerModel {
    private(set) var windows: [(from: Double, to: Double)] = []
    private(set) var analysisCount = 0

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

@main struct VoicePipelineChecks {
    static func main() throws {
        let model = WindowSpeakerModel()
        let pipeline = VoicePipeline(model: model)
        let profiles = [
            VoiceProfile(name: "EFE", vector: [1, 0]),
            VoiceProfile(name: "Murat", vector: [0, 1]),
        ]
        var config = VoiceConfig()
        config.mode = .labeled
        let audio = Recording(samples: [Float](repeating: 0.1, count: 48_000 * 4), rate: 48_000)

        func render(_ spans: [SpeechSpan], profiles: [VoiceProfile], audio: Recording = audio) -> String {
            pipeline.format(pipeline.turns(spans, audio: audio, profiles: profiles, config: config), config: config)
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
        precondition(render(rapid, profiles: onlyEfe) == "(EFE): Ben Efe.\n(unprofiled): Ben de Murat.",
                     "An unprofiled speaker following a known speaker should retain a separate turn")
        precondition(render(rapid, profiles: []) == "(unprofiled): Ben Efe.\n(unprofiled): Ben de Murat.",
                     "Distinct, stable voices should split even when there are no profiles")
        config.includeUnprofiled = false
        precondition(render(rapid, profiles: onlyEfe) == "(EFE): Ben Efe.",
                     "Excluding unprofiled speech should retain only matched turns")
        config.recognitionEnabled = false
        config.labelsEnabled = false
        let analysesBeforeDisabled = model.analysisCount
        precondition(render(paused, profiles: onlyEfe) == "Ben Efe. Ben de Murat.",
                     "Disabling recognition should bypass profile filtering")
        precondition(model.analysisCount == analysesBeforeDisabled, "Disabling recognition should skip audio analysis")

        config = VoiceConfig()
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
        let refreshed = pipeline.enroll(audio, name: oldProfile.name, id: oldProfile.id)
        precondition(refreshed?.id == oldProfile.id && refreshed?.examples?.count == 2,
                     "Re-recording should retain the profile identity and save short examples")

        checkCepstralWindows()
        print("Voice pipeline speaker checks passed")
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
        precondition(embedding(0.8, 1) == nil && embedding(-1, -0.5) == nil,
                     "Silent and invalid windows must not produce speaker embeddings")
    }
}
