import AVFoundation
import Carbon.HIToolbox
import Foundation

private final class FakeCapture: VoiceCapture {
    var isInterrupted = false
    var isFinished = false
    var pending: [Float]
    let rate: Double
    let disconnected: Bool
    init(_ pending: [Float], rate: Double, disconnected: Bool = false) {
        self.pending = pending
        self.rate = rate
        self.disconnected = disconnected
    }
    func start() throws { if disconnected { throw VoiceFailure("Unplugged.") } }
    func drain() -> Recording { defer { pending = [] }; return Recording(samples: pending, rate: rate) }
    func stop() -> Recording { drain() }
}

/// Answers each request from a script when it ends.
private final class FakeSpeech: VoiceTranscriber {
    enum Step { case text(String), fails, silence, refuses }
    var activeLanguage: String?
    var steps: [Step]
    var requests = [(rate: Double, samples: Int)]()
    private var completion: ((Result<[SpeechSpan], Error>) -> Void)?
    init(_ steps: [Step]) { self.steps = steps }

    func begin(rate: Double, plan: SpeechPlan, partial: @escaping ([SpeechSpan]) -> Void,
               completion: @escaping (Result<[SpeechSpan], Error>) -> Void) throws {
        if case .refuses? = steps.first { throw VoiceFailure("Offline.") }
        requests.append((rate, 0))
        self.completion = completion
    }
    func append(_ samples: [Float]) throws { requests[requests.count - 1].samples += samples.count }
    func end() {
        let step = steps.isEmpty ? .silence : steps.removeFirst()
        let completion = completion
        Task {
            switch step {
            case .text(let text): completion?(.success([SpeechSpan(text: text, start: 0, duration: 0.5)]))
            case .fails, .refuses: completion?(.failure(VoiceFailure("Network lost.")))
            case .silence: completion?(.failure(NSError(domain: "kAFAssistantErrorDomain", code: 1110)))
            }
        }
    }
    func cancel() { completion = nil }
}

private final class FakeLane: TranscriptionLane {
    let language: String
    var partial: LaneTranscript?, result: LaneTranscript?, error: Error?, isDone = false
    private var change: () -> Void = {}
    init(_ language: String) { self.language = language }
    static func transcript(_ text: String, _ confidence: Double) -> LaneTranscript {
        LaneTranscript(text: text, spans: [SpeechSpan(text: text, start: 0, duration: 1)], confidence: confidence)
    }
    func start(rate: Double, onChange: @escaping () -> Void) throws { change = onChange }
    func append(_ samples: [Float]) throws {}
    func end() {}
    func cancel() {}
    func hear(_ text: String) { partial = Self.transcript(text, 0); change() }
    func finish(_ text: String, _ confidence: Double) { result = Self.transcript(text, confidence); isDone = true; change() }
    func fail() { error = VoiceFailure("Lost."); isDone = true; change() }
}

/// Sends live text while audio arrives, and one word too many after the final text.
private final class LiveSpeech: VoiceTranscriber {
    var activeLanguage: String?
    var requests = 0
    private(set) var partial: (([SpeechSpan]) -> Void)?
    private var completion: ((Result<[SpeechSpan], Error>) -> Void)?

    func begin(rate: Double, plan: SpeechPlan, partial: @escaping ([SpeechSpan]) -> Void,
               completion: @escaping (Result<[SpeechSpan], Error>) -> Void) throws {
        requests += 1
        self.partial = partial
        self.completion = completion
    }
    func append(_ samples: [Float]) throws {
        if requests < 3, samples.contains(where: { $0 != 0 }) { partial?([SpeechSpan(text: "Hello.", start: 0, duration: 1)]) }
    }
    func end() {
        let completion = completion
        Task { completion?(.success([SpeechSpan(text: "Hello.", start: 0, duration: 1)])) }
    }
    // Keeps its callback, like a result that was already on its way.
    func cancel() {}
}

private final class SlowDraft: DictationDraft, SelectionAccess {
    let canRevise = true
    var text = ""
    func capture() async throws -> any DictationDraft { self }
    func update(_ text: String) async throws {
        try await Task.sleep(for: .milliseconds(200))
        self.text = text
    }
}

private struct NoSelection: SelectionAccess {
    func capture() async throws -> any DictationDraft { throw DictationTargetError.unsupported }
}

@main struct VoiceEngineChecks {
    static func main() async throws {
        try configuration()
        profiles()
        try models()
        channels()
        shortcuts()
        try await lanes()
        try await sessions()
        try await lateText()
        try await failures()
        try stereoFile()
        print("Voice engine, settings and model checks passed")
    }

    static func configuration() throws {
        let partial = Data(#"{"includeUnprofiled":false,"mode":"future","matchThreshold":9,"clickWindowMS":-5}"#.utf8)
        let config = try JSONDecoder().decode(VoiceConfiguration.self, from: partial)
        precondition(!config.includeUnprofiled && config.mode == .single, "Unknown values must not reset other options")
        precondition(config.matchThreshold == 0.97 && config.clickWindowMS == 250, "Stored values need valid ranges")

        let name = "textream.voice.checks.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        defaults.set("tr-TR", forKey: "speechLocale")
        defaults.set("multilingual", forKey: "speechLanguageMode")
        defaults.set(["en_US", "tr-TR"], forKey: "speechLocales")
        defaults.set("mic-1", forKey: "selectedMicUID")
        defaults.set(Data(#"{"mode":"labeled"}"#.utf8), forKey: DefaultsVoiceStorage.configurationKey)
        let storage = DefaultsVoiceStorage(defaults)
        var migrated = storage.loadConfiguration()
        precondition(migrated.language == "tr-TR" && migrated.microphoneUID == "mic-1" && migrated.mode == .labeled, "Older options must be kept")
        precondition(SpeechModelLibrary.languages(migrated) == ["en-US", "tr-TR"], "Both identifier forms must be recognized")
        migrated.language = "de-DE"
        migrated.vocabulary = "Efe, Textream\nEfe"
        storage.save(migrated)
        precondition(storage.loadConfiguration() == migrated && migrated.vocabularyTerms == ["Efe", "Textream"])

        let good = VoiceProfile(name: "Efe", vector: [1, 0])
        let encoded = String(decoding: try JSONEncoder().encode(good), as: UTF8.self)
        let damaged = Data("[\(encoded),{\"name\":\"Broken\"}]".utf8)
        defaults.set(damaged, forKey: DefaultsVoiceStorage.profilesKey)
        precondition(storage.loadProfiles().map(\.name) == ["Efe"], "One damaged profile must not hide the others")
        precondition(defaults.data(forKey: DefaultsVoiceStorage.profilesKey + ".backup") == damaged)
    }

    static func profiles() {
        let list = [VoiceProfile(name: "Efe", vector: [1])]
        precondition(!VoiceProfile.nameIsValid("efe", id: nil, among: list) && VoiceProfile.nameIsValid("efe", id: list[0].id, among: list))
        precondition(!VoiceProfile.nameIsValid("a:b", id: nil, among: list) && !VoiceProfile.nameIsValid("Unprofiled", id: nil, among: list)
                     && !VoiceProfile.nameIsValid("unprofiled 2", id: nil, among: list)
                     && !VoiceProfile.nameIsValid("Efe + Murat", id: nil, among: list) && VoiceProfile.nameIsValid("C++", id: nil, among: list))
        let deletion = DraftEdit(selection: NSRange(location: 5, length: 0), previous: "Hey 👋 please", next: "Hey 👋")
        let typed = deletion.retypingLastCharacter(of: "Hey 👋")
        precondition(deletion.replacement.isEmpty && typed.replacement == "👋" && typed.range == NSRange(location: 9, length: 9))
    }

    static func models() throws {
        var support = SpeechSupport(supported: [.classic: ["en-US", "tr-TR"], .dictation: ["en-US", "tr-TR"], .transcriber: ["en-US"]],
                                    installed: [.dictation: ["tr-TR"], .classic: ["en-US"]],
                                    classicAvailable: ["en-US", "tr-TR"], classicAuthorized: true)
        func choice(onDevice: Bool) -> SpeechModel? {
            try? support.resolve(.automatic, languages: ["tr-TR"], onDeviceOnly: onDevice)
        }
        func error(_ model: SpeechModel, _ languages: [String], onDevice: Bool = false) -> SpeechPlanError? {
            do { _ = try support.resolve(model, languages: languages, onDeviceOnly: onDevice); return nil } catch { return error }
        }
        precondition(choice(onDevice: false) == .classic)
        precondition(choice(onDevice: true) == .dictation)
        precondition(error(.classic, ["tr-TR"], onDevice: true) == .notInstalled(.classic, "tr-TR"))
        precondition(error(.transcriber, ["tr-TR"]) == .unsupported(.transcriber, "tr-TR"))
        precondition(error(.dictation, ["tr-TR", "en-US"]) == .notInstalled(.dictation, "en-US"))
        support.classicAuthorized = false
        precondition(choice(onDevice: false) == .dictation)
        precondition(error(.classic, ["en-US"]) == .notAuthorized)
    }

    static func channels() {
        let store = SampleStore()
        let speech = (0..<480).map { Float(0.1 * sin(Double($0) / 5)) }
        let silent = [Float](repeating: 0, count: 480)
        func append(_ list: [[Float]], first: Bool = false) {
            let buffers = list.map { data -> UnsafeMutableBufferPointer<Float> in
                let copy = UnsafeMutableBufferPointer<Float>.allocate(capacity: data.count)
                _ = copy.initialize(from: data)
                return copy
            }
            store.append(buffers.map { UnsafeBufferPointer($0) }, firstChannelOnly: first)
            buffers.forEach { $0.deallocate() }
        }
        append([silent, silent, silent, speech])
        precondition(store.drain() == speech, "A microphone on one of several inputs must keep its level")
        let offset = [Float](repeating: 0.5, count: 480)
        append([offset, speech, silent])
        precondition(store.drain() == speech, "A constant offset is not a voice")
        append([silent, speech], first: true)
        precondition(store.drain() == silent, "Voice processing delivers the clean voice on the first channel")
    }

    static func shortcuts() {
        // A combination nobody uses. The event stays inside this process.
        let keys = KeyShortcut(keyCode: UInt32(kVK_F20), modifiers: UInt32(controlKey | optionKey | cmdKey | shiftKey))
        func press() -> OSStatus {
            var event: EventRef?
            CreateEvent(nil, OSType(kEventClassKeyboard), UInt32(kEventHotKeyReleased), 0, EventAttributes(kEventAttributeNone), &event)
            var id = EventHotKeyID(signature: 0x54525643, id: 1)
            SetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), MemoryLayout<EventHotKeyID>.size, &id)
            defer { ReleaseEvent(event) }
            return SendEventToEventTarget(event, GetApplicationEventTarget())
        }
        var count = 0
        var shortcut: DictationShortcut? = DictationShortcut { count += 1 }
        precondition(shortcut!.register(keys) && press() == noErr && count == 1)
        shortcut = nil
        precondition(press() == OSStatus(eventNotHandledErr) && count == 1, "A released shortcut must not be called")
        shortcut = DictationShortcut { count += 10 }
        precondition(shortcut!.register(keys) && press() == noErr && count == 11, "The keys must be free again")
        shortcut!.unregister()
        precondition(press() == OSStatus(eventNotHandledErr) && count == 11)
    }

    static func lanes() async throws {
        var open = [String: FakeLane]()
        let speech = LaneTranscriber(grace: .milliseconds(100)) { language, _ in
            let lane = FakeLane(language)
            open[language] = lane
            return lane
        }
        let plan = SpeechPlan(model: .classic, languages: ["en-US", "tr-TR"])
        var results = [String]()
        func begin() throws {
            try speech.begin(rate: 16_000, plan: plan, partial: { _ in }) { result in
                results.append((try? result.get())?.map(\.text).joined() ?? "failed")
            }
        }
        try begin()
        open["en-US"]!.finish("Bono not all low then.", 0.4)
        open["tr-TR"]!.finish("Bunu not al lütfen.", 0.9)
        precondition(results == ["Bunu not al lütfen."] && speech.activeLanguage == "tr-TR")

        // Another lane answering first must not take over the previous winner.
        try begin()
        open["en-US"]!.hear("Boo")
        open["tr-TR"]!.hear("Bu")
        precondition(speech.activeLanguage == "tr-TR")

        // A lost connection keeps its text unless another language is convincing.
        open["tr-TR"]!.hear("Bu cümle doğru yazıldı.")
        open["tr-TR"]!.fail()
        open["en-US"]!.finish("Boo jump lay door.", 0.2)
        precondition(results.last == "Bu cümle doğru yazıldı.")

        // Live text of another language must not take the advantage of the previous winner.
        try begin()
        open["en-US"]!.hear("Hello")
        precondition(speech.activeLanguage == "en-US")
        open["en-US"]!.finish("Hello", 0.80)
        open["tr-TR"]!.finish("Merhaba", 0.79)
        precondition(results.last == "Merhaba" && speech.activeLanguage == "tr-TR", "Near ties must keep the previous language")

        // A stalled lane must not hold back a finished one.
        try begin()
        open["tr-TR"]!.finish("Bir sonraki cümle.", 0.9)
        speech.end()
        try await Task.sleep(for: .milliseconds(400))
        precondition(results.last == "Bir sonraki cümle.")
    }

    static func stereoFile() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "textream-\(UUID().uuidString).caf")
        defer { try? FileManager.default.removeItem(at: url) }
        let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 2)!
        do {
            let buffer = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 32_000)!
            buffer.frameLength = 32_000
            for frame in 0..<32_000 {
                buffer.floatChannelData![0][frame] = frame < 16_000 ? 0.4 : 0
                buffer.floatChannelData![1][frame] = frame < 16_000 ? 0 : 0.4
            }
            try AVAudioFile(forWriting: url, settings: format.settings).write(from: buffer)
        }
        let capture = FileCapture(url: url)
        try capture.start()
        var samples = [Float]()
        while !capture.isFinished { samples += capture.drain().samples }
        precondition(samples.count == 32_000 && samples.allSatisfy { abs($0 - 0.2) < 0.001 }, "Speakers on separate channels must both be kept")
    }

    static func lateText() async throws {
        let phrase = [Float](repeating: 0.1, count: 32_000) + [Float](repeating: 0, count: 10_000)
        let capture = FakeCapture(phrase + phrase + [Float](repeating: 0, count: 8_000), rate: 16_000)
        var configuration = VoiceConfiguration()
        configuration.speechModel = .dictation
        configuration.language = "en-US"
        configuration.mode = .plain
        let speech = LiveSpeech(), draft = SlowDraft()
        let engine = VoiceEngine(storage: MemoryVoiceStorage(configuration: configuration), speech: speech, selection: draft) { _ in capture }
        engine.models.assumeInstalled(.dictation, ["en-US"])
        engine.start()
        for _ in 0..<50 where speech.requests < 3 { try await Task.sleep(for: .milliseconds(100)) }
        precondition(speech.requests == 3, "Two phrases and one silent request were expected")
        engine.stop()
        for _ in 0..<20 where engine.phase == .processing {
            speech.partial?([SpeechSpan(text: "you", start: 0, duration: 0.2)])
            try await Task.sleep(for: .milliseconds(50))
        }
        try await Task.sleep(for: .milliseconds(400))
        precondition(draft.text == "Hello. Hello." && engine.status == "Done", "Late live text must not replace the final text")

        let file = FakeCapture(phrase + phrase, rate: 16_000)
        file.isFinished = true
        let reader = VoiceEngine(storage: MemoryVoiceStorage(configuration: configuration), speech: LiveSpeech(), selection: NoSelection()) { _ in file }
        reader.models.assumeInstalled(.dictation, ["en-US"])
        var last: VoiceTranscript?
        for try await update in reader.transcripts() { last = update }
        let starts = last?.turns.map(\.start) ?? []
        precondition(starts.count == 2 && starts[0] == 0 && starts[1] > 2.4 && starts[1] < 2.7, "Turn times must continue between requests")
    }

    /// Requests that fail after live text, between silent requests, or with a quiet last phrase.
    static func failures() async throws {
        final class Script: VoiceTranscriber {
            enum Step { case text(String), fails(live: String?), silence }
            var activeLanguage: String?
            var steps: [Step]
            var requests = 0
            /// Requests without any sound answer with silence and use no step.
            var hasSound = false
            var completion: ((Result<[SpeechSpan], Error>) -> Void)?
            var partial: (([SpeechSpan]) -> Void)?
            init(_ steps: [Step]) { self.steps = steps }
            func begin(rate: Double, plan: SpeechPlan, partial: @escaping ([SpeechSpan]) -> Void,
                       completion: @escaping (Result<[SpeechSpan], Error>) -> Void) throws {
                requests += 1
                hasSound = false
                self.partial = partial
                self.completion = completion
            }
            func append(_ samples: [Float]) throws { if samples.contains(where: { $0 != 0 }) { hasSound = true } }
            func end() {
                let step = steps.isEmpty || !hasSound ? .silence : steps.removeFirst(), completion = completion, partial = partial
                Task {
                    switch step {
                    case .text(let text): completion?(.success([SpeechSpan(text: text, start: 0, duration: 1)]))
                    case .fails(let live):
                        if let live { partial?([SpeechSpan(text: live, start: 0, duration: 1)]) }
                        completion?(.failure(VoiceFailure("Network lost.")))
                    case .silence: completion?(.failure(NSError(domain: "kAFAssistantErrorDomain", code: 1110)))
                    }
                }
            }
            func cancel() { completion = nil }
        }
        func run(_ steps: [Script.Step], _ samples: [Float]) async throws -> (result: VoiceTranscript?, requests: Int) {
            var configuration = VoiceConfiguration()
            configuration.speechModel = .dictation
            configuration.language = "en-US"
            configuration.mode = .plain
            // A real file, because only file input is cut at pauses without live text.
            let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".wav")
            defer { try? FileManager.default.removeItem(at: url) }
            let format = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1)!
            do {
                let file = try AVAudioFile(forWriting: url, settings: format.settings)
                try file.write(from: AVAudioPCMBuffer(mono: samples[...], format: format)!)
            }
            let speech = Script(steps)
            let engine = VoiceEngine(storage: MemoryVoiceStorage(configuration: configuration), speech: speech, selection: NoSelection()) { _ in FileCapture(url: url) }
            engine.models.assumeInstalled(.dictation, ["en-US"])
            var last: VoiceTranscript?
            for try await update in engine.transcripts() { last = update }
            return (last, speech.requests)
        }
        let loud = [Float](repeating: 0.1, count: 32_000)
        let repeated = try await run([.fails(live: "Hello"), .text("Hello there.")], loud)
        precondition(repeated.result?.text == "Hello there." && repeated.result?.incompleteReason == nil && repeated.requests == 2,
                     "A request that fails after live text must be repeated")
        let lost = try await run([.fails(live: "Hello"), .fails(live: nil), .fails(live: nil)], loud)
        precondition(lost.result?.text == "Hello" && lost.result?.incompleteReason != nil, "Live text must be kept and marked incomplete")

        let pause = [Float](repeating: 0, count: 10_400), phrase = loud + pause
        let apart = try await run([.fails(live: nil), .silence, .fails(live: nil), .silence, .fails(live: nil), .text("End.")], phrase + phrase + phrase)
        precondition(apart.result?.text == "End." && apart.result?.incompleteReason == nil, "Failures with answers between them must not add up")

        let quiet = [Float](repeating: 0, count: 320_000) + [Float](repeating: 0.02, count: 16_000)
        let last = try await run([.text("First."), .fails(live: nil), .text("Goodbye.")], loud + quiet)
        precondition(last.result?.text == "First. Goodbye.", "A quiet last phrase must survive a repeated request")
    }

    static func sessions() async throws {
        let speech = [Float](repeating: 0.1, count: 16_000)
        func run(_ steps: [FakeSpeech.Step], captures: [FakeCapture], during: ((VoiceEngine) async throws -> Void)? = nil) async throws
            -> (text: String?, error: String?, speech: FakeSpeech, status: String?) {
            var remaining = captures
            let fake = FakeSpeech(steps)
            var configuration = VoiceConfiguration()
            configuration.speechModel = .dictation
            configuration.language = "en-US"
            let engine = VoiceEngine(storage: MemoryVoiceStorage(configuration: configuration), speech: fake, selection: NoSelection()) { _ in
                remaining.count > 1 ? remaining.removeFirst() : remaining[0]
            }
            engine.models.assumeInstalled(.dictation, ["en-US"])
            var text: String?, failure: String?
            let task = Task {
                do { for try await update in engine.transcripts() where update.isFinal { text = update.text } }
                catch { failure = error.localizedDescription }
            }
            try await Task.sleep(for: .milliseconds(400))
            try await during?(engine)
            engine.stop()
            await task.value
            let status = engine.status
            precondition(engine.phase == .ready)
            engine.shutdown()
            return (text, failure, fake, status)
        }

        let plain = try await run([.text("Hello.")], captures: [FakeCapture(speech, rate: 16_000)])
        precondition(plain.text == "Hello." && plain.status == "Done")

        let retried = try await run([.fails, .text("Hello.")], captures: [FakeCapture(speech, rate: 16_000)])
        precondition(retried.text == "Hello." && retried.speech.requests.map(\.samples) == [16_000, 16_000],
                     "A failed request must be repeated with the same audio")

        let silent = try await run([.silence], captures: [FakeCapture(speech, rate: 16_000)])
        precondition(silent.text == nil && silent.error != nil && silent.speech.requests.count == 1)

        // Headphones connect: the route changes from 16 to 48 kHz during a session.
        let old = FakeCapture(speech, rate: 16_000)
        let new = FakeCapture([Float](repeating: 0.1, count: 48_000), rate: 48_000)
        let moved = try await run([.text("Before."), .text("After.")], captures: [old, new]) { _ in
            old.pending = speech
            old.isInterrupted = true
            try await Task.sleep(for: .milliseconds(500))
        }
        precondition(moved.text == "Before. After.", "Changing the input must not lose speech")
        precondition(moved.speech.requests.map(\.rate) == [16_000, 48_000] && moved.speech.requests.map(\.samples) == [32_000, 48_000])

        // The microphone is unplugged for good while a request is open.
        let gone = FakeCapture(speech, rate: 16_000)
        let lost = try await run([.text("Heard.")], captures: [gone, FakeCapture([], rate: 16_000, disconnected: true)]) { _ in
            gone.isInterrupted = true
            try await Task.sleep(for: .milliseconds(2600))
        }
        precondition(lost.text == "Heard." && lost.status == "Stopped early · Unplugged.", "Speech before a disconnect must be kept")

        // The service refuses the next request after text was recognized.
        let first = FakeCapture(speech, rate: 16_000)
        let kept = try await run([.text("Kept."), .refuses], captures: [first, new]) { _ in
            new.pending = speech
            first.isInterrupted = true
            try await Task.sleep(for: .milliseconds(500))
        }
        precondition(kept.text == "Kept." && kept.status == "Stopped early · Offline.", "Recognized text must survive a failure")
    }
}
