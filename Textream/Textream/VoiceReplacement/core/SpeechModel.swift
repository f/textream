import Foundation

nonisolated public enum SpeechModel: String, Codable, CaseIterable, Identifiable, Sendable {
    /// Apple Speech, with an installed on-device model when Apple Speech cannot run.
    case automatic
    /// SFSpeechRecognizer. Uses Apple's servers or an on-device model.
    case classic
    /// DictationTranscriber, macOS 26 or later. Always on this Mac.
    case dictation
    /// SpeechTranscriber, macOS 26 or later. Always on this Mac, for fewer languages.
    case transcriber

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .automatic: "Automatic"
        case .classic: "Apple Speech"
        case .dictation: "On-device dictation"
        case .transcriber: "On-device transcription"
        }
    }
}

/// The settings for one session after the model and languages are resolved.
nonisolated struct SpeechPlan: Equatable, Sendable {
    var model: SpeechModel
    var languages: [String]
    var onDeviceOnly = false
    var punctuation = true
    var vocabulary = [String]()
}

nonisolated enum SpeechPlanError: Error, Equatable {
    case notAuthorized
    case unavailable(String)
    case unsupported(SpeechModel, String)
    case notInstalled(SpeechModel, String)
}

/// What this Mac can run right now, separate from the system calls so the choice can be tested.
nonisolated struct SpeechSupport {
    var supported: [SpeechModel: Set<String>] = [:]
    var installed: [SpeechModel: Set<String>] = [:]
    /// Languages Apple Speech can recognize now, by network or on this Mac.
    var classicAvailable = Set<String>()
    var classicAuthorized = false

    func resolve(_ choice: SpeechModel, languages: [String], onDeviceOnly: Bool) throws(SpeechPlanError) -> SpeechModel {
        switch choice {
        case .classic: return try classic(languages, onDeviceOnly)
        case .dictation, .transcriber: return try local(choice, languages)
        case .automatic:
            do { return try classic(languages, onDeviceOnly) } catch {
                for model in [SpeechModel.dictation, .transcriber] {
                    if let usable = try? local(model, languages) { return usable }
                }
                throw error
            }
        }
    }

    private func classic(_ languages: [String], _ onDeviceOnly: Bool) throws(SpeechPlanError) -> SpeechModel {
        guard classicAuthorized else { throw .notAuthorized }
        for language in languages {
            if supported[.classic]?.contains(language) != true { throw .unsupported(.classic, language) }
            if onDeviceOnly, installed[.classic]?.contains(language) != true { throw .notInstalled(.classic, language) }
            if !classicAvailable.contains(language) { throw .unavailable(language) }
        }
        return .classic
    }

    private func local(_ model: SpeechModel, _ languages: [String]) throws(SpeechPlanError) -> SpeechModel {
        for language in languages {
            if supported[model]?.contains(language) != true { throw .unsupported(model, language) }
            if installed[model]?.contains(language) != true { throw .notInstalled(model, language) }
        }
        return model
    }
}
