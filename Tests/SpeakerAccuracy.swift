import Accelerate
import AVFoundation

/// Measures speaker matching, or trains the bundled background. Audio is `<voice>.<A|B>.wav`.
@main struct SpeakerAccuracy {
    static let microphones = 0...2

    static func load(_ path: String) throws -> Recording {
        let file = try AVAudioFile(forReading: URL(fileURLWithPath: path))
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(file.length))!
        try file.read(into: buffer)
        return Recording(samples: Array(UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))),
                         rate: file.processingFormat.sampleRate)
    }

    /// Colors clean speech like a microphone in a room: tilt, resonance, echo and noise.
    static func record(_ audio: Recording, microphone: Int) -> Recording {
        guard microphone > 0 else { return audio }
        let first = microphone == 1
        var samples = audio.samples
        let tilt: Float = first ? 0.55 : -0.35
        var last: Float = 0
        for index in samples.indices {
            last = samples[index] + tilt * last
            samples[index] = last * (1 - abs(tilt))
        }
        let angle = 2 * Float.pi * (first ? 900 : 2300) / Float(audio.rate)
        var one: Float = 0, two: Float = 0
        for index in samples.indices {
            let next = samples[index] * 0.3 + 1.8 * cos(angle) * one - 0.81 * two
            (one, two) = (next, one)
            samples[index] += 0.35 * next
        }
        for index in (first ? 350 : 610)..<samples.count { samples[index] += 0.3 * samples[index - (first ? 350 : 610)] }
        let level = 0.05 * vDSP.rootMeanSquare(samples)
        var seed: UInt32 = 1
        for index in samples.indices {
            seed = seed &* 1_664_525 &+ 1_013_904_223
            samples[index] += level * (Float(seed >> 8) / 8_388_608 - 1) * 1.7
        }
        return Recording(samples: samples, rate: audio.rate)
    }

    static func train(_ recordings: [Recording], kinds: Int = 32) -> SpeakerBackground {
        let size = CepstralFrames.size
        let frames = recordings.flatMap { audio -> [[Float]] in
            guard let cepstrum = CepstralFrames(audio), let voiced = cepstrum.voiced(from: 0, to: audio.duration) else { return [] }
            return stride(from: 0, to: voiced.count, by: 2).map { cepstrum.frames[voiced[$0]].coefficients }
        }
        let count = Float(frames.count)
        let spread = (0..<size).map { index -> Float in
            let values = frames.map { $0[index] }
            let mean = vDSP.mean(values)
            return vDSP.sumOfSquares(values) / count - mean * mean
        }
        var weights = [Float](repeating: 1 / Float(kinds), count: kinds)
        var means = (0..<kinds).flatMap { frames[$0 * frames.count / kinds + 7] }
        var variances = (0..<kinds).flatMap { _ in spread }
        for _ in 0..<15 {
            var totals = [Float](repeating: 0.001, count: kinds)
            var sums = [Float](repeating: 0, count: kinds * size), squares = sums
            let offsets = (0..<kinds).map { kind in
                log(weights[kind]) - 0.5 * (0..<size).reduce(Float.zero) { $0 + log(variances[kind * size + $1]) }
            }
            for frame in frames {
                let scores = (0..<kinds).map { kind -> Float in
                    var distance: Float = 0
                    for index in 0..<size {
                        let step = frame[index] - means[kind * size + index]
                        distance += step * step / variances[kind * size + index]
                    }
                    return offsets[kind] - 0.5 * distance
                }
                let top = scores.max()!
                let relative = scores.map { exp($0 - top) }
                let total = vDSP.sum(relative)
                for kind in 0..<kinds where relative[kind] / total > 0.001 {
                    let share = relative[kind] / total
                    totals[kind] += share
                    for index in 0..<size {
                        sums[kind * size + index] += share * frame[index]
                        squares[kind * size + index] += share * frame[index] * frame[index]
                    }
                }
            }
            weights = totals.map { $0 / vDSP.sum(totals) }
            for index in means.indices {
                means[index] = sums[index] / totals[index / size]
                variances[index] = max(0.05 * spread[index % size], squares[index] / totals[index / size] - means[index] * means[index])
            }
        }
        return SpeakerBackground(weights: weights, means: means, variances: variances)
    }

    static func source(_ background: SpeakerBackground) -> String {
        func rows(_ values: [Float], _ digits: Int) -> String {
            stride(from: 0, to: values.count, by: CepstralFrames.size).map { start in
                "            " + values[start..<min(values.count, start + CepstralFrames.size)]
                    .map { String(format: "%.\(digits)f", $0) }.joined(separator: ", ")
            }.joined(separator: ",\n")
        }
        return """
        // Made by `Tests/run-speaker-accuracy.sh train`. Do not edit.
        extension SpeakerBackground {
            static let bundled = SpeakerBackground(
                weights: [
        \(rows(background.weights, 5)),
                ],
                means: [
        \(rows(background.means, 3)),
                ],
                variances: [
        \(rows(background.variances, 3)),
                ]
            )
        }

        """
    }

    static func main() async throws {
        let folder = CommandLine.arguments[2]
        let voices = Set(try FileManager.default.contentsOfDirectory(atPath: folder).compactMap { $0.split(separator: ".").first.map(String.init) }).sorted()
        func audio(_ voice: String, _ text: String) throws -> [Recording] {
            let clean = try load("\(folder)/\(voice).\(text).wav")
            return microphones.map { record(clean, microphone: $0) }
        }
        let first = try voices.map { try audio($0, "A") }, second = try voices.map { try audio($0, "B") }

        if CommandLine.arguments[1] == "train" {
            print(source(train((first + second).flatMap(\.self))), terminator: "")
            return
        }

        // Voices in a test never took part in training the background that judges them.
        let backgrounds = [0, 1].map { half in
            train(voices.indices.filter { $0 % 2 != half }.flatMap { first[$0] + second[$0] })
        }
        let envelope = CommandLine.arguments[1] == "envelope"
        let threshold = Float(CommandLine.arguments.count > 3 ? CommandLine.arguments[3] : "") ?? Float(VoiceConfiguration.defaultThreshold)
        /// Two people take turns without a pause. Counts words by the name they get.
        func conversation(_ name: String, _ length: Double, _ enrolled: Int, _ heard: Int) throws {
            var words = 0, right = 0, wrong = 0
            for known in [2, 1] {
                (words, right, wrong) = (0, 0, 0)
                for half in [0, 1] {
                    let model: any SpeakerModel = envelope ? CepstralModel() : MixtureModel(background: backgrounds[half])
                    let pipeline = VoicePipeline(model: model)
                    let group = voices.indices.filter { $0 % 2 == half }
                    var config = VoiceConfiguration()
                    config.mode = .labeled
                    for (place, one) in group.enumerated() {
                        for step in [1, 4] {
                            let other = group[(place + step) % group.count]
                            var samples = [Float](), spans = [SpeechSpan]()
                            for (turn, voice) in [one, other, one].enumerated() {
                                let audio = second[voice][heard], start = 8000 + turn * 24_000, offset = Double(samples.count) / audio.rate
                                samples += audio.samples[start..<(start + Int(length * audio.rate))]
                                spans += (0..<Int(length / 0.4)).map {
                                    SpeechSpan(text: voice == one ? " a" : " b", start: offset + Double($0) * 0.4 + 0.02, duration: 0.36)
                                }
                            }
                            let profiles = [(one, "a"), (other, "b")].prefix(known).map { voice, name in
                                let audio = first[voice][enrolled]
                                return VoiceProfile(name: name, sample: pipeline.sample(Recording(samples: Array(audio.samples.prefix(Int(audio.rate * 8))), rate: audio.rate))!)
                            }
                            var unprofiled = UnprofiledVoices()
                            for turn in pipeline.turns(spans, audio: Recording(samples: samples, rate: 16_000), profiles: Array(profiles), config: config, voices: &unprofiled) {
                                for word in turn.text.split(separator: " ").map(String.init) {
                                    let expected = known == 2 || word == "a" ? word : nil
                                    words += 1
                                    if turn.speaker == expected { right += 1 } else if turn.speaker != nil { wrong += 1 }
                                }
                            }
                        }
                    }
                }
                print(String(format: "%-26@ %.1f s   conversation, %d known: words right %5.1f%%   wrong name %5.1f%%", name as NSString, length, known,
                             100 * Double(right) / Double(words), 100 * Double(wrong) / Double(words)))
            }
        }

        /// People without profiles take turns with pauses. A word is right when its number
        /// belongs to the person that number was first given to.
        func strangers(_ people: Int, microphone: Int) {
            var words = 0, right = 0, wrong = 0, numbers = 0, meetings = 0
            var config = VoiceConfiguration()
            config.mode = .labeled
            for half in [0, 1] {
                let pipeline = VoicePipeline(model: MixtureModel(background: backgrounds[half]))
                let group = voices.indices.filter { $0 % 2 == half }
                for place in group.indices {
                    for step in [1, 2, 3] {
                        let present = (0..<people).map { group[(place + $0 * step) % group.count] }
                        var unprofiled = UnprofiledVoices(), owners = [Int: Int](), given = Set<Int>()
                        for turn in 0..<12 {
                            // An uneven order, and a different part of the recording for every turn.
                            let person = present[(turn * (turn + 1) / 2 + turn / 4) % people]
                            let audio = (turn % 2 == 0 ? first : second)[person][microphone]
                            let length = [1.4, 2.4, 4.0, 3.0][(turn + place) % 4]
                            let start = Int((0.2 + Double(turn) * 0.5) * audio.rate)
                            let part = Recording(samples: Array(audio.samples[start..<(start + Int(length * audio.rate))]), rate: audio.rate)
                            let spans = (0..<Int(length / 0.4)).map { SpeechSpan(text: " w", start: Double($0) * 0.4 + 0.02, duration: 0.36) }
                            for turn in pipeline.turns(spans, audio: part, profiles: [], config: config, voices: &unprofiled) {
                                let count = turn.text.split(separator: " ").count
                                words += count
                                guard let number = turn.unprofiledNumber else { continue }
                                given.insert(number)
                                if owners[number] == nil, !owners.values.contains(person) { owners[number] = person }
                                if owners[number] == person { right += count } else { wrong += count }
                            }
                        }
                        numbers += given.count
                        meetings += 1
                    }
                }
            }
            print(String(format: "microphone %d   %d unprofiled people: words right %5.1f%%   wrong number %5.1f%%   no number %5.1f%%   numbers used %.1f", microphone, people,
                         100 * Double(right) / Double(words), 100 * Double(wrong) / Double(words),
                         100 * Double(words - right - wrong) / Double(words), Double(numbers) / Double(meetings)))
        }
        /// One person, then both at once, then the other. Every other run has no overlap.
        func overlap(_ known: Int, microphone: Int, numbered: Bool) {
            var both = 0, found = 0, pair = 0, alone = 0, wrong = 0, strange = 0, strangeWrong = 0
            var config = VoiceConfiguration()
            config.mode = .labeled
            for half in [0, 1] {
                let pipeline = VoicePipeline(model: MixtureModel(background: backgrounds[half]))
                let group = voices.indices.filter { $0 % 2 == half }
                for place in group.indices {
                    for step in [1, 2, 3] {
                        let present = (0..<known).map { group[(place + $0 * step) % group.count] }
                        let outsider = group[(place + known * step) % group.count]
                        let rate = first[0][microphone].rate
                        func part(_ voice: Int, _ from: Double, _ length: Double) -> [Float] {
                            let samples = Array(second[voice][microphone].samples[Int(from * rate)..<Int((from + length) * rate)])
                            return vDSP.multiply(0.05 / vDSP.rootMeanSquare(samples), samples)
                        }
                        let profiled = numbered ? present.dropFirst() : present[...]
                        let profiles = profiled.map { voice in
                            VoiceProfile(name: voices[voice], sample: pipeline.sample(Recording(samples: Array(first[voice][microphone].samples.prefix(Int(8 * rate))), rate: rate))!)
                        }
                        func run(_ pieces: [(samples: [Float], word: String)], _ unprofiled: inout UnprofiledVoices) -> [VoiceTurn] {
                            var samples = [Float](), spans = [SpeechSpan]()
                            for piece in pieces {
                                let offset = Double(samples.count) / rate
                                samples += piece.samples
                                spans += (0..<Int((Double(piece.samples.count) / rate / 0.4).rounded(.down))).map {
                                    SpeechSpan(text: piece.word, start: offset + Double($0) * 0.4 + 0.02, duration: 0.36)
                                }
                            }
                            return pipeline.turns(spans, audio: Recording(samples: samples, rate: rate), profiles: profiles, config: config, voices: &unprofiled)
                        }
                        let one = present[0], two = present[1]
                        var session = UnprofiledVoices()
                        if numbered { _ = run([(part(one, 0.2, 3), " a")], &session) }
                        let expected: Set<VoiceSpeaker> = [numbered ? .unprofiled(1) : .profile(voices[one]), .profile(voices[two])]
                        for level in [Float(1), 0.5] {
                            let mixed = vDSP.add(part(one, 3.2, 3), vDSP.multiply(level, part(two, 0.2, 3)))
                            for turn in run([(part(one, 0.2, 3), " a"), (mixed, " m"), (part(two, 3.2, 3), " a")], &session) {
                                for word in turn.text.split(separator: " ") {
                                    if word == "m" { both += 1; if turn.isOverlapping { found += 1; if Set(turn.speakers) == expected { pair += 1 } } }
                                }
                            }
                        }
                        for turn in run([(part(one, 0.2, 4), " a"), (part(two, 0.2, 4), " a"), (part(one, 4.2, 4), " a")], &session) {
                            let count = turn.text.split(separator: " ").count
                            alone += count
                            if turn.isOverlapping { wrong += count }
                        }
                        for turn in run([(part(outsider, 0.2, 4), " a")], &session) + run([(part(outsider, 4.2, 4), " a")], &session) {
                            let count = turn.text.split(separator: " ").count
                            strange += count
                            if turn.isOverlapping { strangeWrong += count }
                        }
                    }
                }
            }
            print(String(format: "microphone %d   %d known%@: overlapped words found %5.1f%% (right pair %5.1f%%)   false: known voices %4.1f%%   new voice %4.1f%%", microphone, known,
                         (numbered ? ", one by number" : "") as NSString, 100 * Double(found) / Double(both), 100 * Double(pair) / Double(max(1, found)),
                         100 * Double(wrong) / Double(alone), 100 * Double(strangeWrong) / Double(strange)))
        }
        if !envelope, CommandLine.arguments[1] != "strangers" {
            for microphone in microphones { for known in 2...4 { overlap(known, microphone: microphone, numbered: known == 3) } }
            if CommandLine.arguments[1] == "overlap" { return }
        }
        /// Two numbered people talk at once, with a pause before and after. That must not add a person.
        func blend(microphone: Int) {
            var turns = 0, added = 0, after = 0, wrongAfter = 0
            var config = VoiceConfiguration()
            config.mode = .labeled
            for half in [0, 1] {
                let pipeline = VoicePipeline(model: MixtureModel(background: backgrounds[half]))
                let group = voices.indices.filter { $0 % 2 == half }
                for place in group.indices {
                    for step in 1...4 {
                        let one = group[place], two = group[(place + step) % group.count]
                        let rate = first[one][microphone].rate
                        func part(_ voice: Int, _ from: Double, _ length: Double) -> [Float] {
                            let samples = Array(second[voice][microphone].samples[Int(from * rate)..<Int((from + length) * rate)])
                            return vDSP.multiply(0.05 / vDSP.rootMeanSquare(samples), samples)
                        }
                        var session = UnprofiledVoices()
                        func run(_ samples: [Float]) -> [VoiceTurn] {
                            let spans = (0..<Int(Double(samples.count) / rate / 0.4)).map { SpeechSpan(text: " w", start: Double($0) * 0.4 + 0.02, duration: 0.36) }
                            return pipeline.turns(spans, audio: Recording(samples: samples, rate: rate), profiles: [], config: config, voices: &session)
                        }
                        _ = run(part(one, 0.2, 4)) + run(part(two, 0.2, 4))
                        let known = session.references.count
                        guard known == 2 else { continue }
                        for level in [Float(1), 0.6] {
                            _ = run(vDSP.add(part(one, 4.2, 3), vDSP.multiply(level, part(two, 5, 3))))
                            turns += 1
                        }
                        added += session.references.count - known
                        for (person, voice) in [(1, one), (2, two)] {
                            for turn in run(part(voice, 6, 3)) {
                                after += 1
                                if !turn.speakers.isEmpty, turn.speakers != [.unprofiled(person)] { wrongAfter += 1 }
                            }
                        }
                    }
                }
            }
            print(String(format: "microphone %d   two at once became a new person %5.1f%%   later turns with a wrong label %5.1f%%", microphone,
                         100 * Double(added) / Double(turns), 100 * Double(wrongAfter) / Double(after)))
        }
        if !envelope {
            for microphone in microphones { blend(microphone: microphone) }
            for microphone in microphones { for people in 1...4 { strangers(people, microphone: microphone) } }
            if CommandLine.arguments[1] == "strangers" { return }
        }

        for (name, enrolled, heard) in [("clean", 0, 0), ("microphone 1", 1, 1), ("microphone 2", 2, 2), ("clean, then microphone 1", 0, 1)] {
            for length in [1.2, 2.0, 4.0] {
                var strangers = 0, accepted = 0, own = 0, missed = 0, confused = 0, named = 0
                for half in [0, 1] {
                    let model: any SpeakerModel = envelope ? CepstralModel() : MixtureModel(background: backgrounds[half])
                    let pipeline = VoicePipeline(model: model)
                    let group = voices.indices.filter { $0 % 2 == half }
                    let profiles = group.map { index -> VoiceProfile in
                        let audio = first[index][enrolled]
                        let sample = pipeline.sample(Recording(samples: Array(audio.samples.prefix(Int(audio.rate * 8))), rate: audio.rate))!
                        return VoiceProfile(name: voices[index], sample: sample)
                    }
                    for index in group {
                        let audio = second[index][heard]
                        func names(_ profiles: [VoiceProfile]) -> [String?] {
                            let matcher = SpeakerMatcher(audio, model: model, envelope: CepstralModel(), profiles: profiles, threshold: threshold)
                            return stride(from: 0.2, through: audio.duration - length, by: length).map { matcher.speaker(from: $0, to: $0 + length) }
                        }
                        for profile in profiles {
                            let matches = names([profile])
                            let hits = matches.count { $0 != nil }
                            if profile.name == voices[index] { own += matches.count; missed += matches.count - hits }
                            else { strangers += matches.count; accepted += hits }
                        }
                        let all = names(profiles)
                        named += all.count
                        confused += all.count { $0 != nil && $0 != voices[index] }
                    }
                }
                if length > 1.2 { try conversation(name, length, enrolled, heard) }
                print(String(format: "%-26@ %.1f s   strangers accepted %5.1f%%   owner missed %5.1f%%   wrong name %5.1f%%", name as NSString, length,
                             100 * Double(accepted) / Double(strangers), 100 * Double(missed) / Double(own), 100 * Double(confused) / Double(named)))
            }
        }
    }
}
