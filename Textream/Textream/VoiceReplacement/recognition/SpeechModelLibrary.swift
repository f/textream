import Foundation
import Observation
import Speech

/// The speech models and languages this Mac can use, and their downloads.
@Observable public final class SpeechModelLibrary {
    public enum State: Equatable, Sendable {
        case unsupported, notInstalled, downloading(Double), installed
    }

    private var support = SpeechSupport()
    private var downloads = [String: Double]()
    /// False until `refresh()` has asked macOS for the current models.
    public private(set) var isLoaded = false

    init() {
        support.supported[.classic] = Self.classicLanguages
    }

    /// Models this macOS version offers.
    public var models: [SpeechModel] {
        guard #available(macOS 26, *) else { return [.automatic, .classic] }
        return SpeechModel.allCases.filter { $0 != .transcriber || SpeechTranscriber.isAvailable }
    }

    /// Language identifiers such as `tr-TR`, sorted by their localized names.
    public func languages(for model: SpeechModel) -> [String] {
        Self.sorted(model == .automatic
            ? support.supported.values.reduce(into: Set<String>()) { $0.formUnion($1) }
            : support.supported[model] ?? [])
    }

    public func state(of model: SpeechModel, language: String) -> State {
        if let progress = downloads[Self.key(model, language)] { return .downloading(progress) }
        if support.installed[model]?.contains(language) == true { return .installed }
        return support.supported[model]?.contains(language) == true ? .notInstalled : .unsupported
    }

    public func refresh() async {
        guard #available(macOS 26, *) else { isLoaded = true; return }
        let dictation = await (DictationTranscriber.supportedLocales, DictationTranscriber.installedLocales)
        support.supported[.dictation] = Self.identifiers(dictation.0)
        support.installed[.dictation] = Self.identifiers(dictation.1)
        if SpeechTranscriber.isAvailable {
            let transcriber = await (SpeechTranscriber.supportedLocales, SpeechTranscriber.installedLocales)
            support.supported[.transcriber] = Self.identifiers(transcriber.0)
            support.installed[.transcriber] = Self.identifiers(transcriber.1)
        }
        isLoaded = true
    }

    /// Downloads an on-device model from Apple. macOS manages Apple Speech's own models.
    public func install(_ model: SpeechModel, language: String) async throws {
        guard #available(macOS 26, *), model == .dictation || model == .transcriber else {
            throw VoiceFailure("macOS manages this model. Add the language under System Settings → Keyboard → Dictation.")
        }
        let key = Self.key(model, language)
        guard downloads[key] == nil else { return }
        downloads[key] = 0
        defer { downloads[key] = nil }
        let locale = Locale(identifier: language)
        let module: any SpeechModule = model == .transcriber
            ? SpeechTranscriber(locale: locale, preset: .progressiveTranscription)
            : DictationTranscriber(locale: locale, preset: .progressiveLongDictation)
        if let request = try await AssetInventory.assetInstallationRequest(supporting: [module]) {
            let monitor = Task {
                while !Task.isCancelled {
                    downloads[key] = request.progress.fractionCompleted
                    try? await Task.sleep(for: .milliseconds(200))
                }
            }
            defer { monitor.cancel() }
            try await request.downloadAndInstall()
        }
        await refresh()
    }

    /// Lets tests choose a model without depending on what this Mac has installed.
    func assumeInstalled(_ model: SpeechModel, _ languages: Set<String>) {
        support.supported[model] = languages
        support.installed[model] = languages
        isLoaded = true
    }

    func plan(for configuration: VoiceConfiguration, authorized: Bool) async throws -> SpeechPlan {
        if !isLoaded { await refresh() }
        let languages = Self.languages(configuration)
        var current = support
        current.classicAuthorized = authorized
        for language in languages {
            guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: language)) else { continue }
            if recognizer.isAvailable { current.classicAvailable.insert(language) }
            if recognizer.supportsOnDeviceRecognition { current.installed[.classic, default: []].insert(language) }
        }
        do {
            let model = try current.resolve(configuration.speechModel, languages: languages, onDeviceOnly: configuration.onDeviceOnly)
            return SpeechPlan(model: model, languages: languages, onDeviceOnly: configuration.onDeviceOnly,
                              punctuation: configuration.punctuation, vocabulary: configuration.vocabularyTerms)
        } catch { throw VoiceFailure(Self.message(error)) }
    }

    private static func message(_ error: SpeechPlanError) -> String {
        switch error {
        case .notAuthorized: "Allow Speech Recognition in System Settings."
        case .unavailable(let language): "\(name(language)) is unavailable. Check your network."
        case .unsupported(let model, let language): "\(model.title) does not support \(name(language))."
        case .notInstalled(.classic, let language): "\(name(language)) needs Apple’s servers. Turn off On-device only or choose another model."
        case .notInstalled(_, let language): "Download \(name(language)) for this model in Settings."
        }
    }

    // MARK: Languages

    public static func name(_ language: String) -> String { Locale.current.localizedString(forIdentifier: language) ?? language }

    static let classicLanguages = Set(SFSpeechRecognizer.supportedLocales().map { $0.identifier.replacingOccurrences(of: "_", with: "-") })

    /// Apple returns `en_US` for the system locale but lists `en-US` as supported. Other
    /// system locales, such as English in Türkiye, map to the closest supported one.
    static func canonical(_ identifier: String, supported: Set<String> = classicLanguages) -> String? {
        guard !identifier.isEmpty else { return nil }
        let hyphenated = identifier.replacingOccurrences(of: "_", with: "-")
        if supported.contains(hyphenated) { return hyphenated }
        let closest = SFSpeechRecognizer(locale: Locale(identifier: identifier))?.locale.identifier.replacingOccurrences(of: "_", with: "-")
        return closest.flatMap { supported.contains($0) ? $0 : nil }
    }

    static var systemLanguage: String { canonical(Locale.current.identifier) ?? "en-US" }

    /// Languages a session listens for, without duplicates.
    static func languages(_ configuration: VoiceConfiguration) -> [String] {
        // Languages only a newer model knows have no Apple Speech equivalent. Keep them as written.
        func resolve(_ language: String) -> String {
            language.isEmpty ? systemLanguage : canonical(language) ?? language.replacingOccurrences(of: "_", with: "-")
        }
        let chosen = configuration.languageMode == .multilingual ? configuration.languages.map(resolve) : []
        return LanguageChoice.normalized(chosen, supported: Set(chosen), fallback: resolve(configuration.language))
    }

    private static func identifiers(_ locales: [Locale]) -> Set<String> { Set(locales.map { $0.identifier(.bcp47) }) }
    private static func sorted(_ languages: Set<String>) -> [String] { languages.sorted { name($0).localizedStandardCompare(name($1)) == .orderedAscending } }
    private static func key(_ model: SpeechModel, _ language: String) -> String { model.rawValue + ":" + language }
}
