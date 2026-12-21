import Foundation

/// One enrollment recording. Microphones, voice processing and playback color a
/// voice differently, so a profile can hold a sample for each kind of input.
nonisolated public struct VoiceSample: Codable, Sendable {
    let vector: [Float]
    var examples: [[Float]]? = nil
    /// Input the sample was recorded with. Nil in profiles from older builds.
    public internal(set) var source: String? = nil
    /// Speaker model that made the vectors. Nil means the first released model.
    var model: String? = nil

    var modelIdentifier: String { model ?? VoicePipeline.firstModel }
}

nonisolated public struct VoiceProfile: Codable, Identifiable, Sendable {
    public static let maximumSamples = 4

    public let id: UUID
    public internal(set) var name: String
    // The first sample stays at the top level so older builds can still read it.
    let vector: [Float]
    let examples: [[Float]]?
    let source: String?
    let model: String?
    let additional: [VoiceSample]?

    public var samples: [VoiceSample] {
        [VoiceSample(vector: vector, examples: examples, source: source, model: model)] + (additional ?? [])
    }

    init(id: UUID = UUID(), name: String, sample: VoiceSample, additional: [VoiceSample] = []) {
        self.id = id
        self.name = name
        vector = sample.vector
        examples = sample.examples
        source = sample.source
        model = sample.model
        self.additional = additional.isEmpty ? nil : additional
    }

    init(id: UUID = UUID(), name: String, vector: [Float], examples: [[Float]]? = nil) {
        self.init(id: id, name: name, sample: VoiceSample(vector: vector, examples: examples))
    }

    /// Whether every sample is from an older, less accurate speaker model. Recording one new sample updates the profile.
    public var isOutdated: Bool { !samples.contains { $0.modelIdentifier == MixtureModel.name } }

    /// Replaces the sample from the same input, or drops the oldest when the profile is full.
    /// Samples from another speaker model go too, because the weaker one would decide matches.
    func adding(_ sample: VoiceSample) -> VoiceProfile {
        var list = samples.filter { $0.modelIdentifier == sample.modelIdentifier && ($0.source == nil || $0.source != sample.source) }
        if list.count >= Self.maximumSamples { list.removeFirst() }
        list.append(sample)
        return VoiceProfile(id: id, name: name, sample: list[0], additional: Array(list.dropFirst()))
    }

    /// Whether a sample was recorded with this input. Old samples do not say.
    public func covers(_ source: String) -> Bool { samples.contains { $0.source == nil || $0.source == source } }

    static func nameIsValid(_ name: String, id: UUID?, among profiles: [VoiceProfile]) -> Bool {
        !name.isEmpty && name.count <= 32 && name.range(of: #"^unprofiled( \d+)?$"#, options: [.regularExpression, .caseInsensitive]) == nil
            && name.rangeOfCharacter(from: CharacterSet(charactersIn: "():").union(.newlines)) == nil
            // Labels join two speakers with a plus sign.
            && !name.contains(" + ")
            && !profiles.contains { $0.id != id && $0.name.lowercased() == name.lowercased() }
    }
}

nonisolated enum ProfileArchive {
    private struct Entry: Decodable {
        let profile: VoiceProfile?
        init(from decoder: any Decoder) throws { profile = try? VoiceProfile(from: decoder) }
    }

    /// Keeps every readable profile. `damaged` tells the caller to back up the original data.
    static func load(_ data: Data) -> (profiles: [VoiceProfile], damaged: Bool) {
        guard let entries = try? JSONDecoder().decode([Entry].self, from: data) else { return ([], true) }
        let profiles = entries.compactMap(\.profile)
        return (profiles, profiles.count != entries.count)
    }
}
