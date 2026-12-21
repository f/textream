import Foundation

nonisolated public enum VoiceAudioSource: String, Codable, CaseIterable, Sendable { case microphone, computerAudio }
nonisolated public enum LanguageMode: String, Codable, CaseIterable, Sendable { case fixed, multilingual }
nonisolated public enum VoiceMode: String, Codable, CaseIterable, Sendable { case single, labeled, plain }

nonisolated public struct KeyShortcut: Codable, Equatable, Sendable {
    /// Virtual key code, independent of the keyboard layout.
    public var keyCode: UInt32
    /// Carbon modifier flags.
    public var modifiers: UInt32

    public init(keyCode: UInt32, modifiers: UInt32) {
        self.keyCode = keyCode
        self.modifiers = modifiers
    }
}

/// Every option of the library in one value.
nonisolated public struct VoiceConfiguration: Codable, Equatable, Sendable {
    public static let clickWindowRange = 250...1200
    public static let thresholdRange = 0.80...0.97
    public static let defaultLineTemplate = "({speaker}): {text}"
    public static let defaultThreshold = 0.88
    public static let maximumLanguages = 3

    // Audio
    public var audioSource = VoiceAudioSource.microphone
    /// CoreAudio device UID. Empty uses the system default.
    public var microphoneUID = ""
    public var filterComputerPlayback = false

    // Speech
    public var speechModel = SpeechModel.automatic
    /// Keeps Apple Speech from sending audio to Apple. The other models always run on this Mac.
    public var onDeviceOnly = false
    public var punctuation = true
    /// Names and terms separated by commas or new lines.
    public var vocabulary = ""
    public var languageMode = LanguageMode.fixed
    /// Empty uses the system language.
    public var language = ""
    /// Languages followed in multilingual mode, in preference order.
    public var languages = [String]()

    // Speakers
    public var mode = VoiceMode.single
    public var recognitionEnabled = true
    public var labelsEnabled = true
    public var includeUnprofiled = true
    /// Gives every voice without a profile its own number.
    public var numberUnprofiled = true
    /// Names both speakers when two known voices talk at the same time.
    public var labelOverlaps = true
    /// Labeled output of one turn, with `{speaker}`, `{text}`, `{start}` and `{end}`.
    public var lineTemplate = VoiceConfiguration.defaultLineTemplate
    public var matchThreshold = VoiceConfiguration.defaultThreshold

    // Controls
    /// Nil is Control–Option and the key that types D on the current layout.
    public var shortcut: KeyShortcut?
    public var clickWindowMS = 500

    public init() {}

    /// Filtering needs separate turns even when the output has no labels.
    var segmentsSpeakers: Bool { mode != .single || (recognitionEnabled && !includeUnprofiled) }
    var numbersVoices: Bool { mode != .single && recognitionEnabled && includeUnprofiled && numberUnprofiled }
    var findsOverlaps: Bool { mode != .single && recognitionEnabled && labelOverlaps }
    var showsLabels: Bool { mode == .labeled && labelsEnabled }

    /// Apple Speech accepts at most 100 contextual phrases.
    public var vocabularyTerms: [String] {
        var seen = Set<String>()
        let terms = vocabulary.split(whereSeparator: { $0 == "," || $0.isNewline })
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty && seen.insert($0).inserted }
        return Array(terms.prefix(100))
    }

    /// Values outside the supported ranges can make matching or clicks impossible, and a
    /// template without `{text}` would lose the words.
    func validated() -> VoiceConfiguration {
        var copy = self
        copy.clickWindowMS = min(max(clickWindowMS, Self.clickWindowRange.lowerBound), Self.clickWindowRange.upperBound)
        copy.matchThreshold = matchThreshold.isFinite
            ? min(max(matchThreshold, Self.thresholdRange.lowerBound), Self.thresholdRange.upperBound)
            : Self.defaultThreshold
        copy.languages = Array(languages.prefix(Self.maximumLanguages))
        if !lineTemplate.contains("{text}") { copy.lineTemplate = Self.defaultLineTemplate }
        return copy
    }
}

nonisolated extension VoiceConfiguration {
    static let base = CodingUserInfoKey(rawValue: "textream.voice.base")!

    // Read each key separately. One missing or unknown value must not reset the rest.
    public init(from decoder: any Decoder) throws {
        var value = decoder.userInfo[Self.base] as? VoiceConfiguration ?? VoiceConfiguration()
        let keys = try decoder.container(keyedBy: CodingKeys.self)
        func read<T: Decodable>(_ key: CodingKeys, _ path: WritableKeyPath<VoiceConfiguration, T>) {
            if let decoded = try? keys.decode(T.self, forKey: key) { value[keyPath: path] = decoded }
        }
        read(.audioSource, \.audioSource)
        read(.microphoneUID, \.microphoneUID)
        read(.filterComputerPlayback, \.filterComputerPlayback)
        read(.speechModel, \.speechModel)
        read(.onDeviceOnly, \.onDeviceOnly)
        read(.punctuation, \.punctuation)
        read(.vocabulary, \.vocabulary)
        read(.languageMode, \.languageMode)
        read(.language, \.language)
        read(.languages, \.languages)
        read(.mode, \.mode)
        read(.recognitionEnabled, \.recognitionEnabled)
        read(.labelsEnabled, \.labelsEnabled)
        read(.includeUnprofiled, \.includeUnprofiled)
        read(.numberUnprofiled, \.numberUnprofiled)
        read(.labelOverlaps, \.labelOverlaps)
        read(.lineTemplate, \.lineTemplate)
        read(.matchThreshold, \.matchThreshold)
        read(.clickWindowMS, \.clickWindowMS)
        if let shortcut = try? keys.decode(KeyShortcut?.self, forKey: .shortcut) { value.shortcut = shortcut }
        self = value.validated()
    }

    /// Applies the keys present in `json` and keeps this value for the others.
    public func merging(_ json: Data) throws -> VoiceConfiguration {
        let decoder = JSONDecoder()
        decoder.userInfo[Self.base] = self
        return try decoder.decode(VoiceConfiguration.self, from: json)
    }
}
