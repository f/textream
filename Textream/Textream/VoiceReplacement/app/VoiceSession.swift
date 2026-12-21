import AppKit
import Observation
import AVFoundation
import Speech

@Observable final class VoiceSession {
    enum Phase { case ready, permission, recording, processing }
    static let idle = "Click or ⌃⌥D to dictate"
    private static let noComputerAudio = "No computer audio · check playback and recording access"
    private static let playbackSignalFloor: Float = 0.0001
    private static let configKey = "voiceReplacement.config"
    private static let profilesKey = "voiceReplacement.profiles"
    private let defaults = UserDefaults.standard
    var config: VoiceConfig {
        didSet { defaults.set(try? JSONEncoder().encode(config), forKey: Self.configKey) }
    }
    private(set) var profiles: [VoiceProfile] {
        didSet { defaults.set(try? JSONEncoder().encode(profiles), forKey: Self.profilesKey) }
    }
    var language = AppleTranscriber.language {
        didSet { defaults.set(language, forKey: "speechLocale") }
    }
    var languageMode = LanguageMode(rawValue: UserDefaults.standard.string(forKey: "speechLanguageMode") ?? "") ?? .fixed {
        didSet { defaults.set(languageMode.rawValue, forKey: "speechLanguageMode") }
    }
    /// Languages followed in multilingual mode, in preference order.
    var languages = UserDefaults.standard.stringArray(forKey: "speechLocales") ?? [AppleTranscriber.language] {
        didSet { defaults.set(languages, forKey: "speechLocales") }
    }
    private var activeLanguages: [String] {
        LanguageChoice.normalized(languageMode == .multilingual ? languages : [language],
                                  supported: AppleTranscriber.supported, fallback: language)
    }
    var audioSource = VoiceAudioSource(rawValue: UserDefaults.standard.string(forKey: "voiceReplacement.audioSource") ?? "") ?? .microphone {
        didSet { defaults.set(audioSource.rawValue, forKey: "voiceReplacement.audioSource") }
    }
    var input = UserDefaults.standard.string(forKey: "selectedMicUID") ?? "" {
        didSet { defaults.set(input, forKey: "selectedMicUID") }
    }
    var filterComputerPlayback = UserDefaults.standard.bool(forKey: "voiceReplacement.filterComputerPlayback") {
        didSet { defaults.set(filterComputerPlayback, forKey: "voiceReplacement.filterComputerPlayback") }
    }
    var devices = AudioInputDevice.allInputDevices()
    var profileName = ""
    /// First free "Speaker N" name, used when the name field is empty.
    var suggestedProfileName: String {
        let taken = Set(profiles.map { $0.name.lowercased() })
        var index = 1
        while taken.contains("speaker \(index)") { index += 1 }
        return "Speaker \(index)"
    }
    private(set) var phase = Phase.ready
    private(set) var surface = VoiceSurface.settings
    private(set) var status = VoiceSession.idle
    private(set) var shortcutReady = false
    private(set) var accessibility = false
    private(set) var micAllowed = false
    private(set) var speechAllowed = false
    private(set) var level = 0.0
    private var enrollment: (name: String, id: UUID?)?
    private var draft: (any DictationDraft)?
    private var writer: Task<Void, Never>?
    private var pending: String?
    private var finalizing = false
    private var generation = 0
    private var pump: Task<Void, Never>?
    private var timeout: Task<Void, Never>?
    private var capture: (any VoiceCapture)?
    private let speech: any VoiceTranscriber = AppleTranscriber()
    private let selection: any SelectionAccess = ActiveSelection()
    private let pipeline = VoicePipeline()
    private var island: IslandPanel?
    private weak var window: NSWindow?
    @ObservationIgnored private lazy var shortcut = DictationShortcut { [weak self] in
        guard let self, self.enrollment == nil else { return }
        if self.surface == .settings {
            guard !NSApp.isActive, self.phase == .ready else { return }
            self.showIsland()
        }
        self.trigger()
    }
    private var clicks = IslandClicks()
    private var pendingClick: Task<Void, Never>?
    @ObservationIgnored private var samples = [Float]()
    private var rate = 0.0
    private var ending = false
    private var retries = 0
    private var tail: Recording?
    private var quiet = 0.0
    private var listening: String {
        if languageMode == .multilingual, let id = speech.activeLanguage {
            return "Listening · " + AppleTranscriber.name(id)
        }
        return audioSource == .computerAudio ? "Listening · computer audio" : "Listening · live typing"
    }
    private var partial = [SpeechSpan]()
    private var parts = [VoiceTurn]()

    init() {
        config = UserDefaults.standard.data(forKey: Self.configKey).flatMap { try? JSONDecoder().decode(VoiceConfig.self, from: $0) } ?? VoiceConfig()
        profiles = UserDefaults.standard.data(forKey: Self.profilesKey).flatMap { try? JSONDecoder().decode([VoiceProfile].self, from: $0) } ?? []
        refresh()
    }

    func attach(_ window: NSWindow) {
        self.window = window
        shortcutReady = shortcut.register()
    }

    func refresh() {
        accessibility = AXIsProcessTrusted()
        micAllowed = AVCaptureDevice.authorizationStatus(for: .audio) == .authorized
        speechAllowed = SFSpeechRecognizer.authorizationStatus() == .authorized
        devices = AudioInputDevice.allInputDevices()
    }

    func requestPermissions() {
        guard phase == .ready else { return }
        phase = .permission
        let token = generation
        Task {
            if audioSource == .microphone { _ = await AVCaptureDevice.requestAccess(for: .audio) }
            guard generation == token else { return }
            _ = await speech.authorize()
            guard generation == token else { return }
            refresh()
            phase = .ready
        }
    }

    func remove(_ id: UUID) { profiles.removeAll { $0.id == id } }

    func showIsland() {
        guard phase == .ready, surface == .settings else { return }
        refresh()
        surface = .dynamicIsland
        window?.orderOut(nil)
        island = IslandPanel(session: self)
        island?.orderFrontRegardless()
        status = !accessibility ? "Enable Accessibility in Settings" :
            (shortcutReady ? Self.idle : "Click to dictate · shortcut in use")
    }

    func returnToSettings() {
        if surface == .dynamicIsland { cancel() }
        island?.orderOut(nil)
        island = nil
        surface = .settings
        refresh()
        NSApp.activate(ignoringOtherApps: true)
        window?.makeKeyAndOrderFront(nil)
    }

    func shutdown() {
        shortcut.unregister()
        cancel()
    }

    func click(at time: TimeInterval) {
        guard surface == .dynamicIsland else { return }
        pendingClick?.cancel()
        if clicks.register(time, windowMS: config.clickWindowMS) { returnToSettings(); return }
        guard phase == .ready || phase == .recording else { return }
        pendingClick = Task {
            try? await Task.sleep(for: .milliseconds(config.clickWindowMS))
            if !Task.isCancelled { trigger() }
        }
    }

    func trigger(profile: String? = nil, replacing id: UUID? = nil) {
        pendingClick?.cancel()
        clicks = IslandClicks()
        if phase == .recording { finish(); return }
        guard phase == .ready else { return }
        if let profile {
            let name = profile.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty, name.count <= 32, name.lowercased() != "unprofiled",
                  name.rangeOfCharacter(from: CharacterSet(charactersIn: "():").union(.newlines)) == nil,
                  !profiles.contains(where: { $0.id != id && $0.name.lowercased() == name.lowercased() }) else {
                cancel("Choose a unique short name.")
                return
            }
            enrollment = (name, id)
        } else {
            guard !config.recognitionEnabled || config.includeUnprofiled || !profiles.isEmpty else {
                cancel("Add a profile or include unprofiled speech.")
                return
            }
            do { draft = try selection.capture() }
            catch DictationTargetError.secure { cancel("Password fields are excluded."); return }
            catch DictationTargetError.missingAccess {
                accessibility = false
                cancel("Enable Accessibility for Textream Voice")
                return
            }
            catch { cancel("Click an editable field first, then press ⌃⌥D."); return }
        }
        phase = .permission
        status = "Checking permissions…"
        let token = generation
        let source = audioSource
        Task {
            if source == .microphone {
                let mic = await AVCaptureDevice.requestAccess(for: .audio)
                guard token == generation else { return }
                guard mic else { cancel("Allow Microphone in System Settings."); return }
            }
            let authorized = profile != nil ? true : await speech.authorize()
            guard token == generation else { return }
            guard authorized else { cancel("Allow Speech Recognition in System Settings."); return }
            do {
                let capture: any VoiceCapture = switch source {
                case .microphone: VoiceMicrophone(inputUID: input, filterComputerPlayback: filterComputerPlayback)
                case .computerAudio: ComputerAudioCapture()
                }
                try capture.start()
                self.capture = capture
                phase = .recording
                if enrollment != nil {
                    status = source == .computerAudio ? "Play 5–10 seconds of the speaker." : "Speak naturally for 5–10 seconds."
                    timeout = Task {
                        try? await Task.sleep(for: .seconds(12))
                        if !Task.isCancelled { finish() }
                    }
                    return
                }
                status = source == .computerAudio ? "Waiting for computer audio…" : listening
                pump = Task {
                    let started = ContinuousClock.now
                    var waitingForPlayback = source == .computerAudio
                    while !Task.isCancelled {
                        try? await Task.sleep(for: .milliseconds(100))
                        guard !Task.isCancelled, phase == .recording else { return }
                        if ending { continue }
                        let audio = capture.drain()
                        if waitingForPlayback {
                            guard audio.samples.contains(where: { abs($0) > Self.playbackSignalFloor }) else {
                                if started.duration(to: .now) >= .seconds(4) { status = Self.noComputerAudio }
                                continue
                            }
                            waitingForPlayback = false
                            status = listening
                        }
                        feed(audio)
                    }
                }
            } catch { cancel(error.localizedDescription) }
        }
    }

    private var requiresRevision: Bool {
        (config.mode == .labeled && config.labelsEnabled)
            || (languageMode == .multilingual && activeLanguages.count > 1)
    }

    private func feed(_ audio: Recording) {
        guard !audio.samples.isEmpty else { return }
        do {
            if samples.isEmpty {
                rate = audio.rate
                quiet = 0
                try speech.begin(rate: rate, languages: activeLanguages, partial: { [weak self] spans in
                    guard let self else { return }
                    self.partial = spans
                    if self.config.recognitionEnabled && !self.config.includeUnprofiled {
                        self.status = "Matching speaker…"
                    } else if self.requiresRevision && self.draft?.canRevise == false {
                        self.status = "Listening · types after the phrase"
                    } else {
                        let preview = spans.map(\.text).joined().trimmingCharacters(in: .whitespacesAndNewlines)
                        guard !preview.isEmpty else { return }
                        self.status = String(preview.suffix(65))
                        let prefix = self.parts.isEmpty ? "" : self.joined + self.separator
                        self.enqueue(prefix + preview)
                    }
                }, completion: { [weak self] result in self?.received(result) })
            }
            let peak = audio.samples.reduce(Float.zero) { max($0, abs($1)) }
            let rms = sqrt(audio.samples.reduce(Float.zero) { $0 + $1 * $1 } / Float(audio.samples.count))
            level = min(1, Double(peak) * 8)
            samples.append(contentsOf: audio.samples)
            try speech.append(audio.samples)
            // Rotate the Apple request during a pause. The tap continues buffering.
            // Multilingual and multi-speaker modes rotate at short pauses so each
            // phrase or turn gets its own language choice and speaker label.
            let seconds = Double(samples.count) / rate
            let duration = Double(audio.samples.count) / audio.rate
            let silent = peak < 0.015 || rms < 0.005
            quiet = silent ? quiet + duration : 0
            let hasSpeech = !partial.isEmpty
            let phrase = languageMode == .multilingual && activeLanguages.count > 1 && hasSpeech && seconds >= 4 && quiet >= 0.4
            let turn = config.mode != .single && hasSpeech && seconds >= 1.8 && quiet >= 0.5
            if phase == .processing || seconds >= 48 || (seconds >= 32 && silent) || phrase || turn {
                endRequest()
            }
        } catch { fail(error) }
    }

    private func received(_ result: Result<[SpeechSpan], Error>) {
        timeout?.cancel()
        speech.cancel()
        let spans: [SpeechSpan]
        switch result {
        case .success(let final) where !final.isEmpty:
            retries = 0
            spans = final
        case .failure(let error) where partial.isEmpty:
            if phase == .recording && (ending || retries < 2) {
                // A silent interval can end an Apple Speech request. Keep the tap
                // active and start the next request instead of losing prior turns.
                retries = ending ? 0 : retries + 1
                samples.removeAll()
                ending = false
                return
            }
            if phase == .processing, let tail, !tail.samples.isEmpty {
                self.tail = nil
                samples.removeAll()
                ending = false
                feed(tail)
                return
            }
            if !parts.isEmpty {
                if phase == .recording { pump?.cancel(); _ = stopCapture(); phase = .processing }
                publish()
            } else { fail(error) }
            return
        default:
            retries = 0
            spans = partial
        }
        let audio = Recording(samples: samples, rate: rate)
        parts.append(contentsOf: pipeline.turns(spans, audio: audio, profiles: profiles, config: config))
        samples.removeAll()
        partial.removeAll()
        ending = false
        if phase == .processing {
            if let tail, !tail.samples.isEmpty {
                self.tail = nil
                feed(tail)
            } else { publish() }
        } else {
            if !joined.isEmpty { enqueue(joined) }
            status = listening
        }
    }

    private func finish() {
        pump?.cancel()
        guard let audio = stopCapture() else { cancel(); return }
        phase = .processing
        if audioSource == .computerAudio, samples.isEmpty, parts.isEmpty,
           !audio.samples.contains(where: { abs($0) > Self.playbackSignalFloor }) {
            cancel(Self.noComputerAudio)
            return
        }
        if let enrollment {
            guard let profile = pipeline.enroll(audio, name: enrollment.name, id: enrollment.id ?? UUID()) else {
                cancel("Record 5–10 seconds of one speaker talking clearly.")
                return
            }
            if let index = profiles.firstIndex(where: { $0.id == profile.id }) { profiles[index] = profile }
            else { profiles.append(profile) }
            profileName = ""
            cancel("Profile saved.")
            return
        }
        status = "Finishing…"
        if ending { tail = audio }
        else if !audio.samples.isEmpty { feed(audio) }
        else if samples.isEmpty { publish() }
        else { endRequest() }
    }

    private func stopCapture() -> Recording? {
        defer { capture = nil }
        return capture?.stop()
    }

    private func endRequest() {
        ending = true
        timeout = Task {
            try? await Task.sleep(for: .seconds(12))
            if !Task.isCancelled { received(.failure(VoiceFailure("Speech timed out."))) }
        }
        speech.end()
    }

    private var separator: String {
        config.mode == .labeled && config.labelsEnabled ? "\n" : " "
    }

    private var joined: String { pipeline.format(parts, config: config) }

    private func fail(_ error: Error) {
        cancel(error.localizedDescription)
    }

    private func publish() {
        let text = joined
        guard !text.isEmpty else { cancel("No matching speech. Check input and filters."); return }
        finalizing = true
        enqueue(text)
    }

    // Serialize editor changes. When multiple partials arrive during a write,
    // only the most recent revision should reach the field.
    private func enqueue(_ text: String) {
        guard !text.isEmpty, let draft else { return }
        pending = text
        guard writer == nil else { return }
        let token = generation
        writer = Task { [weak self] in
            guard let self, self.generation == token else { return }
            do {
                while let next = self.pending {
                    self.pending = nil
                    try await draft.update(next)
                    guard self.generation == token else { return }
                }
                self.writer = nil
                if self.finalizing { self.cancel("Done · click to dictate") }
            } catch {
                guard self.generation == token else { return }
                self.writer = nil
                if case DictationTargetError.changed = error {
                    self.cancel("Focus or text changed · dictation stopped")
                } else {
                    self.cancel("Editor rejected typing · check the cursor")
                }
            }
        }
    }

    func cancel(_ message: String = VoiceSession.idle) {
        generation += 1
        timeout?.cancel()
        pump?.cancel()
        _ = stopCapture()
        speech.cancel()
        writer?.cancel()
        writer = nil
        pending = nil
        finalizing = false
        draft = nil
        enrollment = nil
        pendingClick?.cancel()
        clicks = IslandClicks()
        ending = false
        samples.removeAll()
        tail = nil
        quiet = 0
        partial.removeAll()
        parts.removeAll()
        level = 0
        phase = .ready
        status = message
    }
}
