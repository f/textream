import Foundation

/// Where an engine keeps its configuration and speaker profiles.
public protocol VoiceStorage {
    func loadConfiguration() -> VoiceConfiguration
    func save(_ configuration: VoiceConfiguration)
    func loadProfiles() -> [VoiceProfile]
    func save(_ profiles: [VoiceProfile])
}

/// Keeps nothing after the process ends.
public final class MemoryVoiceStorage: VoiceStorage {
    private var configuration: VoiceConfiguration
    private var profiles: [VoiceProfile]

    public init(configuration: VoiceConfiguration = VoiceConfiguration(), profiles: [VoiceProfile] = []) {
        self.configuration = configuration
        self.profiles = profiles
    }

    public func loadConfiguration() -> VoiceConfiguration { configuration }
    public func save(_ configuration: VoiceConfiguration) { self.configuration = configuration }
    public func loadProfiles() -> [VoiceProfile] { profiles }
    public func save(_ profiles: [VoiceProfile]) { self.profiles = profiles }
}

public final class DefaultsVoiceStorage: VoiceStorage {
    static let configurationKey = "voiceReplacement.config"
    static let profilesKey = "voiceReplacement.profiles"
    private let defaults: UserDefaults

    public init(_ defaults: UserDefaults = .standard) { self.defaults = defaults }

    public func loadConfiguration() -> VoiceConfiguration {
        // Builds before the library kept these options under separate keys.
        var base = VoiceConfiguration()
        base.language = defaults.string(forKey: "speechLocale") ?? ""
        base.languages = defaults.stringArray(forKey: "speechLocales") ?? []
        base.languageMode = defaults.string(forKey: "speechLanguageMode").flatMap(LanguageMode.init) ?? .fixed
        base.audioSource = defaults.string(forKey: "voiceReplacement.audioSource").flatMap(VoiceAudioSource.init) ?? .microphone
        base.microphoneUID = defaults.string(forKey: "selectedMicUID") ?? ""
        base.filterComputerPlayback = defaults.bool(forKey: "voiceReplacement.filterComputerPlayback")
        guard let data = defaults.data(forKey: Self.configurationKey) else { return base }
        return (try? base.merging(data)) ?? base
    }

    public func save(_ configuration: VoiceConfiguration) {
        if let data = try? JSONEncoder().encode(configuration) { defaults.set(data, forKey: Self.configurationKey) }
    }

    public func loadProfiles() -> [VoiceProfile] {
        guard let data = defaults.data(forKey: Self.profilesKey) else { return [] }
        let result = ProfileArchive.load(data)
        // The next save replaces the original, so keep entries this build cannot read.
        if result.damaged { defaults.set(data, forKey: Self.profilesKey + ".backup") }
        return result.profiles
    }

    public func save(_ profiles: [VoiceProfile]) {
        if let data = try? JSONEncoder().encode(profiles) { defaults.set(data, forKey: Self.profilesKey) }
    }
}
