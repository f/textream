import AppKit
import AVFoundation
import Observation
import Speech

/// Dictation, speech models, speaker profiles and settings without any interface.
///
/// ```swift
/// let voice = VoiceEngine()
/// voice.configuration.language = "tr-TR"
/// voice.enableShortcut()                          // types in the focused editor
/// for try await update in voice.transcripts() { } // or hands you the text
/// let transcript = try await voice.transcribe(url)
/// ```
@Observable public final class VoiceEngine {
    public enum Phase: Sendable { case ready, preparing, recording, processing }

    public enum Enrollment: Equatable, Sendable {
        case newProfile(name: String)
        /// Replaces every sample of a profile.
        case replace(UUID)
        /// Adds the current input to a profile, or refreshes its sample for that input.
        case addSample(UUID)
    }

    public struct Permissions: Equatable, Sendable {
        /// Needed to type in other apps.
        public internal(set) var accessibility = false
        public internal(set) var microphone = false
        /// Needed by Apple Speech only. On-device models work without it.
        public internal(set) var speechRecognition = false
    }

    private enum Job {
        case dictation(any DictationDraft)
        case enrollment(Enrollment)
    }

    // MARK: State

    /// Every option. Changes are saved at once and apply to the next session.
    public var configuration: VoiceConfiguration {
        didSet {
            guard configuration != oldValue else { return }
            storage.save(configuration)
            if configuration.shortcut != oldValue.shortcut, shortcutEnabled { enableShortcut() }
        }
    }
    public private(set) var profiles: [VoiceProfile] { didSet { storage.save(profiles) } }
    public private(set) var phase = Phase.ready
    /// Short message for the user, or nil when idle.
    public private(set) var status: String?
    /// Input level, 0...1.
    public private(set) var level = 0.0
    public private(set) var permissions = Permissions()
    public private(set) var microphones = [AudioInputDevice]()
    /// False when another app already uses the shortcut.
    public private(set) var shortcutReady = false
    public private(set) var isEnrolling = false
    public let models = SpeechModelLibrary()

    /// Runs when the shortcut is pressed. Defaults to `toggle()`.
    @ObservationIgnored public var shortcutAction: (() -> Void)?

    // MARK: Session

    private static let playbackSignalFloor: Float = 0.0001
    private static let noComputerAudio = "No computer audio · check playback and recording access"
    @ObservationIgnored private let storage: any VoiceStorage
    @ObservationIgnored private let speech: any VoiceTranscriber
    @ObservationIgnored private let selection: any SelectionAccess
    @ObservationIgnored private let openInput: (VoiceConfiguration) -> any VoiceCapture
    @ObservationIgnored private let pipeline = VoicePipeline()
    @ObservationIgnored private lazy var shortcut = DictationShortcut { [weak self] in
        guard let self else { return }
        if let action = self.shortcutAction { action() } else { self.toggle() }
    }
    @ObservationIgnored private var shortcutEnabled = false
    @ObservationIgnored private var deviceMonitor: AudioDeviceMonitor?
    /// Settings of the running session. `configuration` can change meanwhile.
    @ObservationIgnored private var active = VoiceConfiguration()
    @ObservationIgnored private var plan = SpeechPlan(model: .classic, languages: [])
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var job: Job?
    @ObservationIgnored private var finished: ((Result<VoiceTranscript?, Error>) -> Void)?
    @ObservationIgnored private var writer: DraftWriter?
    @ObservationIgnored private var makeCapture: () -> any VoiceCapture = { FileCapture(url: URL(filePath: "/")) }
    @ObservationIgnored private var capture: (any VoiceCapture)?
    @ObservationIgnored private var pump: Task<Void, Never>?
    @ObservationIgnored private var timeout: Task<Void, Never>?
    @ObservationIgnored private var waitingForPlayback = false
    @ObservationIgnored private var started = ContinuousClock.now
    /// Audio that no request has received yet.
    @ObservationIgnored private var queue = [Recording]()
    /// Audio of the open request.
    @ObservationIgnored private var samples = [Float]()
    @ObservationIgnored private var rate = 0.0
    @ObservationIgnored private var ending = false
    @ObservationIgnored private var quiet = 0.0
    /// Seconds above the silence level in the open request.
    @ObservationIgnored private var voiced = 0.0
    /// Files arrive faster than live text, so only their audio shows that someone spoke.
    @ObservationIgnored private var readsFile = false
    @ObservationIgnored private var retries = 0
    @ObservationIgnored private var retryAt: ContinuousClock.Instant?
    @ObservationIgnored private var publishing = false
    @ObservationIgnored private var incompleteReason: String?
    @ObservationIgnored private var partial = [SpeechSpan]()
    /// Live text of a failed request, in case repeating it fails too.
    @ObservationIgnored private var fallback = [SpeechSpan]()
    @ObservationIgnored private var turns = [VoiceTurn]()
    @ObservationIgnored private var voices = UnprofiledVoices()
    /// Seconds of audio in the requests that are done.
    @ObservationIgnored private var elapsed = 0.0

    public convenience init(storage: any VoiceStorage = DefaultsVoiceStorage()) {
        self.init(storage: storage, speech: LaneTranscriber(), selection: ActiveSelection())
    }

    init(storage: any VoiceStorage, speech: any VoiceTranscriber, selection: any SelectionAccess,
         openInput: @escaping (VoiceConfiguration) -> any VoiceCapture = VoiceEngine.openMicrophoneOrPlayback) {
        self.openInput = openInput
        self.storage = storage
        self.speech = speech
        self.selection = selection
        configuration = Self.resolved(storage.loadConfiguration())
        profiles = storage.loadProfiles()
        refresh()
        deviceMonitor = AudioDeviceMonitor { [weak self] in self?.microphones = AudioInputDevice.allInputDevices() }
    }

    /// Restores every option to its default. Speaker profiles stay.
    public func resetConfiguration() { configuration = Self.resolved(VoiceConfiguration()) }

    /// Fills empty languages from the system and maps older identifiers to supported ones.
    private static func resolved(_ configuration: VoiceConfiguration) -> VoiceConfiguration {
        var result = configuration.validated()
        result.languageMode = .fixed
        result.language = SpeechModelLibrary.languages(result)[0]
        result.languageMode = .multilingual
        result.languages = SpeechModelLibrary.languages(result)
        result.languageMode = configuration.languageMode
        return result
    }

    /// Stops the session and releases the shortcut and system listeners.
    public func shutdown() {
        disableShortcut()
        deviceMonitor?.stop()
        deviceMonitor = nil
        cancel()
    }

    // MARK: Permissions and shortcut

    public func refresh() {
        permissions = Permissions(accessibility: AXIsProcessTrusted(),
                                  microphone: AVCaptureDevice.authorizationStatus(for: .audio) == .authorized,
                                  speechRecognition: SFSpeechRecognizer.authorizationStatus() == .authorized)
        microphones = AudioInputDevice.allInputDevices()
    }

    /// Asks for the permissions the current configuration needs, except Accessibility.
    public func requestPermissions() async {
        guard phase == .ready else { return }
        phase = .preparing
        let token = generation
        if configuration.audioSource == .microphone { _ = await AVCaptureDevice.requestAccess(for: .audio) }
        if usesAppleSpeech(configuration) { _ = await Self.authorizeSpeech() }
        refresh()
        if token == generation { phase = .ready }
    }

    /// Shows the macOS prompt that leads to the Accessibility settings.
    public func requestAccessibility() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
    }

    @discardableResult public func enableShortcut() -> Bool {
        shortcutEnabled = true
        shortcut.onLayoutChange = { [weak self] in self?.shortcutReady = $0 }
        shortcutReady = shortcut.register(configuration.shortcut)
        return shortcutReady
    }

    public func disableShortcut() {
        shortcutEnabled = false
        shortcutReady = false
        shortcut.unregister()
    }

    private func usesAppleSpeech(_ configuration: VoiceConfiguration) -> Bool {
        configuration.speechModel == .automatic || configuration.speechModel == .classic
    }

    private static func authorizeSpeech() async -> Bool {
        let status = SFSpeechRecognizer.authorizationStatus()
        // macOS ends a process that asks without this key, such as a plain command line tool.
        guard status == .notDetermined,
              Bundle.main.object(forInfoDictionaryKey: "NSSpeechRecognitionUsageDescription") != nil else {
            return status == .authorized
        }
        return await withCheckedContinuation { continuation in
            SFSpeechRecognizer.requestAuthorization { @Sendable in continuation.resume(returning: $0 == .authorized) }
        }
    }

    // MARK: Dictation

    /// Types in the focused editor of the frontmost app.
    public func start() {
        guard phase == .ready else { return }
        status = "Preparing editor…"
        begin(openInput) { [selection] in .dictation(try await selection.capture()) }
    }

    public func stop() {
        switch phase {
        case .recording: finish()
        case .preparing: cancel()
        case .ready, .processing: break
        }
    }

    public func toggle() { phase == .ready ? start() : stop() }

    /// Ends the session at once. Text already typed stays in the field.
    public func cancel() { conclude(nil, .failure(CancellationError())) }

    /// Starts dictation and delivers live text, then one final transcript. Stop with `stop()`.
    public func transcripts() -> AsyncThrowingStream<VoiceTranscript, Error> { transcripts(openInput) }

    /// Live text and one final transcript for an audio file.
    public func transcripts(of file: URL) -> AsyncThrowingStream<VoiceTranscript, Error> {
        transcripts { _ in FileCapture(url: file) }
    }

    /// Transcribes an audio file with the current speech and speaker settings. Check
    /// `incompleteReason`: a failure after the first words keeps the text up to that point.
    public func transcribe(_ file: URL) async throws -> VoiceTranscript {
        var last: VoiceTranscript?
        for try await update in transcripts(of: file) { last = update }
        guard let last, last.isFinal else { throw CancellationError() }
        return last
    }

    private func transcripts(_ source: @escaping (VoiceConfiguration) -> any VoiceCapture) -> AsyncThrowingStream<VoiceTranscript, Error> {
        let (stream, output) = AsyncThrowingStream<VoiceTranscript, Error>.makeStream()
        guard phase == .ready else {
            output.finish(throwing: VoiceFailure("Another session is running."))
            return stream
        }
        let draft = CallbackDraft { [weak self] text in
            output.yield(VoiceTranscript(text: text, turns: self?.turns ?? [], isFinal: false))
        }
        begin(source, finished: { result in
            switch result {
            case .success(let transcript):
                if let transcript { output.yield(transcript) }
                output.finish()
            case .failure(let error): output.finish(throwing: error)
            }
        }) { .dictation(draft) }
        let token = generation
        output.onTermination = { [weak self] reason in
            guard case .cancelled = reason else { return }
            Task { @MainActor in if let self, self.generation == token { self.cancel() } }
        }
        return stream
    }

    static func openMicrophoneOrPlayback(_ configuration: VoiceConfiguration) -> any VoiceCapture {
        switch configuration.audioSource {
        case .microphone: VoiceMicrophone(inputUID: configuration.microphoneUID, filterComputerPlayback: configuration.filterComputerPlayback)
        case .computerAudio: ComputerAudioCapture()
        }
    }

    // MARK: Speaker profiles

    /// First free "Speaker N" name.
    public var suggestedProfileName: String {
        let taken = Set(profiles.map { $0.name.lowercased() })
        var index = 1
        while taken.contains("speaker \(index)") { index += 1 }
        return "Speaker \(index)"
    }

    /// Identifies the selected input in `VoiceProfile.covers(_:)`.
    public var currentSource: String { Self.source(configuration) }

    private static func source(_ configuration: VoiceConfiguration) -> String {
        guard configuration.audioSource == .microphone else { return "computer" }
        var uid = configuration.microphoneUID
        if uid.isEmpty {
            let id = AudioInputDevice.defaultDevice(kAudioHardwarePropertyDefaultInputDevice)
            uid = AudioInputDevice.allInputDevices().first { $0.id == id }?.uid ?? ""
        }
        return "microphone:" + uid + (configuration.filterComputerPlayback ? ":filtered" : "")
    }

    /// Records 5–10 seconds of one speaker. Call `stop()` to save, or wait 12 seconds.
    public func enroll(_ enrollment: Enrollment) {
        guard phase == .ready else { return }
        var request = enrollment
        switch enrollment {
        case .newProfile(let name):
            let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard VoiceProfile.nameIsValid(name, id: nil, among: profiles) else { status = "Choose a unique short name."; return }
            request = .newProfile(name: name)
        case .replace(let id), .addSample(let id):
            guard profiles.contains(where: { $0.id == id }) else { return }
        }
        begin(openInput) { .enrollment(request) }
    }

    @discardableResult public func renameProfile(_ id: UUID, to name: String) -> Bool {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let index = profiles.firstIndex(where: { $0.id == id }),
              VoiceProfile.nameIsValid(name, id: id, among: profiles) else { return false }
        profiles[index].name = name
        return true
    }

    public func removeProfile(_ id: UUID) { profiles.removeAll { $0.id == id } }

    private func save(_ enrollment: Enrollment, _ audio: Recording) {
        guard let sample = pipeline.sample(audio, source: Self.source(active)) else {
            fail(VoiceFailure("Record 5–10 seconds of one speaker talking clearly."))
            return
        }
        let saved: VoiceProfile
        switch enrollment {
        case .newProfile(let name):
            saved = VoiceProfile(name: name, sample: sample)
            profiles.append(saved)
        case .replace(let id), .addSample(let id):
            guard let index = profiles.firstIndex(where: { $0.id == id }) else { cancel(); return }
            if case .addSample = enrollment { saved = profiles[index].adding(sample) }
            else { saved = VoiceProfile(id: id, name: profiles[index].name, sample: sample) }
            profiles[index] = saved
        }
        let similar = pipeline.similarProfile(to: sample, among: profiles.filter { $0.id != saved.id })
        conclude(similar.map { "Profile saved. It sounds close to \($0.name), so matches can stay unprofiled." } ?? "Profile saved.",
                 .success(nil))
    }

    // MARK: Session start and end

    private func begin(_ source: @escaping (VoiceConfiguration) -> any VoiceCapture,
                       finished: ((Result<VoiceTranscript?, Error>) -> Void)? = nil,
                       prepare: @escaping () async throws -> Job) {
        reset()
        active = configuration.validated()
        phase = .preparing
        self.finished = finished
        let token = generation
        let settings = active
        makeCapture = { source(settings) }
        Task {
            do {
                // Read the focused field before a permission dialog can take the focus.
                let job = try await prepare()
                guard token == generation else { return }
                status = "Checking permissions…"
                let capture = makeCapture()
                if capture is VoiceMicrophone {
                    let allowed = await AVCaptureDevice.requestAccess(for: .audio)
                    guard token == generation else { return }
                    guard allowed else { throw VoiceFailure("Allow Microphone in System Settings.") }
                }
                if case .dictation(let draft) = job {
                    guard !active.recognitionEnabled || active.includeUnprofiled || pipeline.canMatch(profiles) else {
                        throw VoiceFailure("Add a profile or include unprofiled speech.")
                    }
                    let authorized = usesAppleSpeech(active) ? await Self.authorizeSpeech() : false
                    guard token == generation else { return }
                    let plan = try await models.plan(for: active, authorized: authorized)
                    guard token == generation else { return }
                    self.plan = plan
                    writer = makeWriter(draft)
                } else { isEnrolling = true }
                try capture.start()
                self.capture = capture
                self.job = job
                phase = .recording
                started = .now
                waitingForPlayback = capture is ComputerAudioCapture
                readsFile = capture is FileCapture
                status = isEnrolling
                    ? (waitingForPlayback ? "Play 5–10 seconds of the speaker." : "Speak naturally for 5–10 seconds.")
                    : (waitingForPlayback ? "Waiting for computer audio…" : listening)
                refresh()
                pump = Task {
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(100))
                        guard !Task.isCancelled, token == generation else { return }
                        await tick()
                    }
                }
            } catch {
                if token == generation { fail(error) }
            }
        }
    }

    private func makeWriter(_ draft: any DictationDraft) -> DraftWriter {
        let token = generation
        return DraftWriter(draft) { [weak self] error in
            guard let self, token == self.generation else { return }
            if let error { self.fail(error) } else { self.complete() }
        }
    }

    private func reset() {
        generation += 1
        timeout?.cancel()
        pump?.cancel()
        _ = stopCapture()
        speech.cancel()
        writer?.cancel()
        writer = nil
        job = nil
        finished = nil
        isEnrolling = false
        waitingForPlayback = false
        ending = false
        publishing = false
        incompleteReason = nil
        queue.removeAll()
        samples.removeAll()
        partial.removeAll()
        fallback.removeAll()
        turns.removeAll()
        voices = UnprofiledVoices()
        elapsed = 0
        retries = 0
        retryAt = nil
        quiet = 0
        level = 0
    }

    private func conclude(_ message: String?, _ result: Result<VoiceTranscript?, Error>) {
        let handler = finished
        reset()
        phase = .ready
        status = message
        handler?(result)
    }

    private func fail(_ error: Error) {
        if case DictationTargetError.missingAccess = error { permissions.accessibility = false }
        let message = (error as? DictationTargetError)?.message ?? error.localizedDescription
        conclude(message, .failure(VoiceFailure(message)))
    }

    private func complete() {
        conclude(incompleteReason.map { "Stopped early · " + $0 } ?? "Done",
                 .success(VoiceTranscript(text: joined, turns: turns, isFinal: true, incompleteReason: incompleteReason)))
    }

    private func stopCapture() -> Recording? {
        defer { capture = nil }
        return capture?.stop()
    }

    // MARK: Audio

    private func tick() async {
        guard let capture, phase == .recording else { advance(); return }
        if capture.isInterrupted { await restartCapture(); return }
        // The capture keeps buffering while a request ends.
        guard !ending, queue.isEmpty else { advance(); return }
        accept(capture.drain())
        guard phase == .recording, capture.isFinished else { advance(); return }
        incompleteReason = capture.failure?.localizedDescription
        finish()
    }

    private func accept(_ audio: Recording) {
        guard !audio.samples.isEmpty else { return }
        if waitingForPlayback {
            guard audio.samples.contains(where: { abs($0) > Self.playbackSignalFloor }) else {
                if started.duration(to: .now) >= .seconds(4) { status = Self.noComputerAudio }
                return
            }
            waitingForPlayback = false
            if !isEnrolling { status = listening }
        }
        if isEnrolling {
            samples.append(contentsOf: audio.samples)
            rate = audio.rate
            level = Self.level(audio.samples)
            if Double(samples.count) / rate >= 12, phase == .recording { finish() }
            return
        }
        queue.append(contentsOf: Self.pieces(audio))
    }

    /// Short pieces keep pauses and quiet phrases inside a long backlog visible.
    private static func pieces(_ audio: Recording) -> [Recording] {
        let size = max(1, Int(audio.rate / 10))
        guard audio.samples.count > size * 2 else { return [audio] }
        return stride(from: 0, to: audio.samples.count, by: size).map { start in
            Recording(samples: Array(audio.samples[start..<min(start + size, audio.samples.count)]), rate: audio.rate)
        }
    }

    /// Reopens the input after a route or format change. A new default device can take
    /// a moment to become usable.
    private func restartCapture() async {
        let token = generation
        let rest = stopCapture()
        if isEnrolling { fail(VoiceFailure("The input changed. Record the profile again.")); return }
        if let rest { accept(rest) }
        var failure: Error = VoiceFailure("Input disconnected.")
        for _ in 0..<6 {
            let next = makeCapture()
            do {
                try next.start()
                capture = next
                return
            } catch { failure = error }
            try? await Task.sleep(for: .milliseconds(300))
            guard token == generation, phase == .recording else { return }
        }
        // The open request still holds speech, so let it end normally.
        incompleteReason = failure.localizedDescription
        finish()
    }

    private func finish() {
        let rest = stopCapture()
        if let rest { accept(rest) }
        guard phase == .recording else { return }
        phase = .processing
        if waitingForPlayback { fail(VoiceFailure(Self.noComputerAudio)); return }
        if case .enrollment(let enrollment) = job {
            save(enrollment, Recording(samples: samples, rate: rate))
            return
        }
        status = "Finishing…"
        advance()
    }

    /// Sends queued audio to speech requests and publishes when nothing is left.
    private func advance() {
        guard !isEnrolling, !publishing, phase == .recording || phase == .processing else { return }
        if let retryAt {
            guard .now >= retryAt else { return }
            self.retryAt = nil
        }
        let token = generation
        while !ending, let next = queue.first {
            // One request has one rate. The next request takes audio from a new route.
            if !samples.isEmpty, next.rate != rate { endRequest(); break }
            queue.removeFirst()
            feed(next)
            guard token == generation, !publishing else { return }
        }
        guard phase == .processing, !ending, queue.isEmpty, retryAt == nil else { return }
        // Models can invent a word for the silence after the last phrase.
        let onlySilence = !turns.isEmpty && partial.isEmpty && voiced < 0.1
        if samples.isEmpty || onlySilence { publish() } else { endRequest() }
    }

    private func feed(_ audio: Recording) {
        do {
            if samples.isEmpty {
                rate = audio.rate
                quiet = 0
                voiced = 0
                try speech.begin(rate: rate, plan: plan, partial: { [weak self] in self?.heard($0) },
                                 completion: { [weak self] in self?.received($0) })
            }
            let peak = Self.peak(audio.samples)
            let rms = sqrt(audio.samples.reduce(Float.zero) { $0 + $1 * $1 } / Float(audio.samples.count))
            level = Self.level(audio.samples)
            samples.append(contentsOf: audio.samples)
            try speech.append(audio.samples)
            // End the request during a pause. The capture continues buffering. Languages,
            // speakers and fields that cannot be corrected need a result for each phrase.
            let seconds = Double(samples.count) / rate
            let silent = peak < 0.015 || rms < 0.005
            quiet = silent ? quiet + audio.duration : 0
            if !silent { voiced += audio.duration }
            let hasSpeech = !partial.isEmpty || (readsFile && voiced >= 0.5)
            let needsPhrases = plan.languages.count > 1 || writer?.canRevise == false
            let phrase = needsPhrases && hasSpeech && seconds >= 4 && quiet >= 0.4
            let turn = active.segmentsSpeakers && hasSpeech && seconds >= 1.8 && quiet >= 0.5
            if seconds >= 48 || (seconds >= 32 && silent) || phrase || turn { endRequest() }
        } catch { endEarly(error) }
    }

    private func endRequest() {
        ending = true
        timeout?.cancel()
        let token = generation
        timeout = Task {
            try? await Task.sleep(for: .seconds(12))
            if !Task.isCancelled, token == generation { received(.failure(VoiceFailure("Speech timed out."))) }
        }
        speech.end()
    }

    private static func peak(_ samples: [Float]) -> Float { samples.reduce(Float.zero) { max($0, abs($1)) } }
    private static func level(_ samples: [Float]) -> Double { min(1, Double(peak(samples)) * 8) }

    // MARK: Text

    private var listening: String {
        if plan.languages.count > 1 {
            let language = speech.activeLanguage.flatMap { plan.languages.contains($0) ? $0 : nil } ?? plan.languages[0]
            return "Listening · " + SpeechModelLibrary.name(language)
        }
        return active.audioSource == .computerAudio ? "Listening · computer audio" : "Listening · live typing"
    }

    private var joined: String { pipeline.format(turns, config: active, appends: writer?.canRevise == false) }

    private func heard(_ spans: [SpeechSpan]) {
        guard !publishing else { return }
        partial = spans
        if active.recognitionEnabled && !active.includeUnprofiled {
            status = "Matching speaker…"
        } else if writer?.canRevise == false {
            status = "Listening · types after the phrase"
        } else {
            let preview = spans.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
            guard !preview.isEmpty else { return }
            status = String(preview.suffix(65))
            writer?.write((turns.isEmpty ? "" : joined + (active.showsLabels ? "\n" : " ")) + preview)
        }
    }

    private func received(_ result: Result<[SpeechSpan], Error>) {
        timeout?.cancel()
        speech.cancel()
        let audio = Recording(samples: samples, rate: rate)
        let heard = partial.isEmpty ? fallback : partial
        let ended = ending
        samples.removeAll()
        partial.removeAll()
        ending = false
        var spans = heard
        switch result {
        case .success(let final): if !final.isEmpty { spans = final }
        case .failure(let error):
            // Live text can miss the end of the audio, so it only counts when nothing better comes.
            if heard.isEmpty || !Self.isSilence(error) {
                fallback = heard
                recover(from: error, audio: audio, ended: ended)
                return
            }
        }
        retries = 0
        fallback.removeAll()
        turns.append(contentsOf: pipeline.turns(spans, audio: audio, profiles: profiles, config: active, voices: &voices, offset: elapsed))
        elapsed += audio.duration
        guard phase == .recording else { return }
        writer?.write(joined)
        status = listening
    }

    /// Repeats a failed request with the same audio. Silence is not a failure.
    private func recover(from error: Error, audio: Recording, ended: Bool) {
        if Self.isSilence(error), ended || audio.duration >= 1 {
            elapsed += audio.duration
            retries = 0
            return
        }
        retries += 1
        guard retries <= (phase == .processing ? 1 : 2) else {
            (samples, rate, partial) = (audio.samples, audio.rate, fallback)
            endEarly(error)
            return
        }
        queue.insert(contentsOf: Self.pieces(audio), at: 0)
        retryAt = .now + .milliseconds(500 * retries)
    }

    private static func isSilence(_ error: Error) -> Bool {
        let error = error as NSError
        return error.domain == "kAFAssistantErrorDomain" && (error.code == 1110 || error.code == 216)
    }

    /// Stops after a failure but keeps the text recognized so far.
    private func endEarly(_ error: Error) {
        if !partial.isEmpty {
            turns.append(contentsOf: pipeline.turns(partial, audio: Recording(samples: samples, rate: rate), profiles: profiles, config: active, voices: &voices, offset: elapsed))
        }
        guard !turns.isEmpty else { fail(error); return }
        _ = stopCapture()
        timeout?.cancel()
        speech.cancel()
        queue.removeAll()
        samples.removeAll()
        partial.removeAll()
        ending = false
        phase = .processing
        incompleteReason = error.localizedDescription
        publish()
    }

    private func publish() {
        publishing = true
        // An open request could still send text and replace the final version.
        speech.cancel()
        let text = joined
        guard !text.isEmpty else { fail(VoiceFailure(incompleteReason ?? "No matching speech. Check input and filters.")); return }
        writer?.finish(with: text)
    }
}
