import Foundation
#if canImport(TextreamVoice)
import TextreamVoice
#endif

/// Command line access to every feature of `VoiceEngine`.
struct VoiceCommand {
    enum Action: Equatable {
        case run, dictate, transcribe(URL), enroll(String), removeProfile(String)
        case install(SpeechModel, String)
        case listModels, listMicrophones, listProfiles, showConfiguration, help
    }

    struct UsageError: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message + "\nUse --help for the options." }
    }

    static let usage = """
    Usage: textream-voice [-UI] [command] [options]

    Without a command, dictation types in the focused editor when you press the shortcut.

      -UI, --ui                 Open the settings window and the island
      --dictate                 Print dictation from the selected input. Return finishes.
      --file <audio>            Print the transcript of an audio file
      --enroll <name>           Record a speaker profile for up to 12 seconds
      --remove-profile <name>   Delete a speaker profile
      --install <model:lang>    Download an on-device model, such as dictation:tr-TR
      --models, --microphones, --profiles, --show-config
                                List what this Mac offers and what is saved
    Options:
      --config <file.json>      Apply options from a JSON file
      --set <option=value>      Apply one option. Repeat for more.
      --save                    Keep options from --config and --set for later runs
      --json                    Print transcripts with speakers and times as JSON
      --chat                    Print transcripts as chat messages for a language model
    """

    private(set) var action = Action.run
    private(set) var showsUI = false
    /// Alternatives for each override, tried in order.
    private var overrides = [[Data]]()
    private var saves = false
    private enum Format { case text, json, chat }
    private var format = Format.text

    init(_ arguments: [String]) throws {
        var rest = arguments[...]
        func value(_ option: String) throws -> String {
            guard let value = rest.popFirst() else { throw UsageError("\(option) needs a value.") }
            return value
        }
        func select(_ next: Action) throws {
            guard action == .run else { throw UsageError("Use one command at a time.") }
            action = next
        }
        while let option = rest.popFirst() {
            switch option {
            case "-UI", "-ui", "--ui", "--UI": showsUI = true
            case "--dictate": try select(.dictate)
            case "--file": try select(.transcribe(URL(filePath: try value(option))))
            case "--enroll": try select(.enroll(try value(option)))
            case "--remove-profile": try select(.removeProfile(try value(option)))
            case "--install":
                let parts = try value(option).split(separator: ":", maxSplits: 1).map(String.init)
                guard parts.count == 2, let model = SpeechModel(rawValue: parts[0]) else { throw UsageError("Use --install dictation:tr-TR.") }
                try select(.install(model, parts[1]))
            case "--models": try select(.listModels)
            case "--microphones": try select(.listMicrophones)
            case "--profiles": try select(.listProfiles)
            case "--show-config": try select(.showConfiguration)
            case "--help", "-h": try select(.help)
            case "--config": overrides.append([try Data(contentsOf: URL(filePath: try value(option)))])
            case "--set": overrides.append(try Self.option(try value(option)))
            case "--save": saves = true
            case "--json": format = .json
            case "--chat": format = .chat
            // Xcode and Finder add Cocoa defaults such as -NSDocumentRevisionsDebugMode YES.
            case _ where option.hasPrefix("-NS") || option.hasPrefix("-Apple"): _ = rest.popFirst()
            case _ where option.hasPrefix("-psn"): break
            default: throw UsageError("Unknown option \(option).")
            }
        }
        guard !showsUI || action == .run else { throw UsageError("-UI cannot be combined with a command.") }
    }

    /// Turns `matchThreshold=0.9` or `languages=["en-US","tr-TR"]` into JSON.
    static func option(_ text: String) throws -> [Data] {
        let parts = text.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 2 else { throw UsageError("Use --set option=value.") }
        // Strings need no quotes on the command line, even when they look like a number.
        let parsed = try? JSONSerialization.jsonObject(with: Data(parts[1].utf8), options: .fragmentsAllowed)
        return try [parsed, parts[1]].compactMap { $0 }.map { try JSONSerialization.data(withJSONObject: [parts[0]: $0]) }
    }

    /// Applies one JSON object and reports names or values the library would ignore.
    static func apply(_ json: Data, to configuration: VoiceConfiguration) throws -> VoiceConfiguration {
        guard let wanted = try? JSONSerialization.jsonObject(with: json) as? [String: Any] else { throw UsageError("Options must be a JSON object.") }
        let result = try configuration.merging(json)
        let applied = try JSONSerialization.jsonObject(with: JSONEncoder().encode(result)) as? [String: Any] ?? [:]
        let names = Set(applied.keys).union(["shortcut"])
        for (name, value) in wanted.sorted(by: { $0.key < $1.key }) {
            guard names.contains(name) else { throw UsageError("Unknown option \(name).") }
            if name == "shortcut", value is NSNull { continue }
            guard (applied[name] as? NSObject)?.isEqual(value) == true else { throw UsageError("Invalid value for \(name).") }
        }
        return result
    }

    private static func apply(_ alternatives: [Data], to configuration: VoiceConfiguration) throws -> VoiceConfiguration {
        for json in alternatives.dropLast() { if let result = try? apply(json, to: configuration) { return result } }
        return try apply(alternatives[alternatives.count - 1], to: configuration)
    }

    func makeEngine() throws -> VoiceEngine {
        let saved = DefaultsVoiceStorage()
        let configuration = try overrides.reduce(saved.loadConfiguration()) { try Self.apply($1, to: $0) }
        guard !saves, !overrides.isEmpty else {
            if saves { saved.save(configuration) }
            return VoiceEngine(storage: saved)
        }
        let storage = SessionStorage(configuration: configuration, saved: saved)
        let engine = VoiceEngine(storage: storage)
        // The engine completes language identifiers. That is not a change by the user.
        storage.configuration = engine.configuration
        return engine
    }

    func run(_ engine: VoiceEngine) async {
        do {
            switch action {
            case .run:
                if !engine.permissions.accessibility { engine.requestAccessibility() }
                guard engine.enableShortcut() else { throw UsageError("Another app uses this shortcut. Set another one with -UI.") }
                Self.note("Press \((engine.configuration.shortcut ?? .standard).label) to start and stop dictation. Control-C quits.")
                return
            case .help: print(Self.usage)
            case .dictate:
                let updates = engine.transcripts()
                let prompt = Task { await Self.prompt("Listening. Press Return to finish.", engine) }
                defer { prompt.cancel() }
                var last: VoiceTranscript?
                for try await update in updates { last = update }
                try output(last)
            case .transcribe(let file): try output(try await engine.transcribe(file))
            case .enroll(let name):
                let existing = Set(engine.profiles.map(\.id))
                engine.enroll(.newProfile(name: name))
                await Self.prompt("Speak naturally for 5–10 seconds. Press Return to finish.", engine)
                while engine.phase != .ready { try await Task.sleep(for: .milliseconds(100)) }
                guard engine.profiles.contains(where: { !existing.contains($0.id) }) else { throw UsageError(engine.status ?? "Not saved.") }
                Self.note(engine.status ?? "Profile saved.")
            case .removeProfile(let name):
                guard let profile = engine.profiles.first(where: { $0.name.lowercased() == name.lowercased() }) else {
                    throw UsageError("No profile named \(name).")
                }
                engine.removeProfile(profile.id)
            case .install(let model, let language):
                await engine.models.refresh()
                Self.note("Downloading \(SpeechModelLibrary.name(language))…")
                try await engine.models.install(model, language: language)
            case .listModels:
                await engine.models.refresh()
                for model in engine.models.models where model != .automatic {
                    let languages = engine.models.languages(for: model)
                    let installed = languages.filter { engine.models.state(of: model, language: $0) == .installed }
                    print("\(model.rawValue): \(languages.sorted().joined(separator: " "))")
                    if model != .classic { print("  installed: \(installed.sorted().joined(separator: " "))") }
                }
            case .listMicrophones: for device in engine.microphones { print("\(device.uid)\t\(device.name)") }
            case .listProfiles: for profile in engine.profiles { print("\(profile.name)\t\(profile.samples.count)") }
            case .showConfiguration:
                let encoder = JSONEncoder()
                // Show the default shortcut as null so the output resets it when applied.
                var options = try JSONSerialization.jsonObject(with: encoder.encode(engine.configuration)) as? [String: Any] ?? [:]
                options["shortcut"] = options["shortcut"] ?? NSNull()
                let json = try JSONSerialization.data(withJSONObject: options, options: [.prettyPrinted, .sortedKeys])
                print(String(decoding: json, as: UTF8.self))
            }
            engine.shutdown()
            Foundation.exit(0)
        } catch { Self.exit(with: error) }
    }

    private func output(_ transcript: VoiceTranscript?) throws {
        guard let transcript, transcript.isFinal else { throw UsageError("No transcript.") }
        defer {
            if let reason = transcript.incompleteReason {
                Self.note("Incomplete: " + reason)
                Foundation.exit(1)
            }
        }
        switch format {
        case .text: print(transcript.text)
        case .json: print(String(decoding: try transcript.json(), as: UTF8.self))
        case .chat:
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
            print(String(decoding: try encoder.encode(transcript.chatMessages), as: UTF8.self))
        }
    }

    static func exit(with error: Error) -> Never {
        note(error.localizedDescription)
        Foundation.exit(1)
    }

    private static func note(_ text: String) { FileHandle.standardError.write(Data((text + "\n").utf8)) }

    private static var interrupts = [any DispatchSourceSignal]()

    /// Waits for the recording to start. Return, Control-C or a termination signal finishes it.
    private static func prompt(_ text: String, _ engine: VoiceEngine) async {
        while engine.phase == .preparing, !Task.isCancelled { try? await Task.sleep(for: .milliseconds(50)) }
        guard engine.phase == .recording else { return }
        note(text)
        for number in [SIGINT, SIGTERM] {
            signal(number, SIG_IGN)
            let source = DispatchSource.makeSignalSource(signal: number, queue: .main)
            source.setEventHandler { MainActor.assumeIsolated { engine.stop() } }
            source.resume()
            interrupts.append(source)
        }
        Thread.detachNewThread { @Sendable in
            // Input that is closed, as in a background job, is not a key press.
            guard readLine() != nil else { return }
            Task { @MainActor in engine.stop() }
        }
    }
}

/// Keeps temporary options out of the saved configuration. Options changed later, for
/// example in the settings window, and profiles are saved.
private final class SessionStorage: VoiceStorage {
    var configuration: VoiceConfiguration
    private let saved: any VoiceStorage

    init(configuration: VoiceConfiguration, saved: any VoiceStorage) {
        self.configuration = configuration
        self.saved = saved
    }

    func loadConfiguration() -> VoiceConfiguration { configuration }

    func save(_ next: VoiceConfiguration) {
        let old = Self.options(configuration), new = Self.options(next)
        configuration = next
        var changes = [String: Any]()
        for name in Set(old.keys).union(new.keys) where (old[name] as? NSObject) != (new[name] as? NSObject) {
            changes[name] = new[name] ?? NSNull()
        }
        guard let json = try? JSONSerialization.data(withJSONObject: changes),
              let merged = try? saved.loadConfiguration().merging(json) else { return }
        saved.save(merged)
    }

    func loadProfiles() -> [VoiceProfile] { saved.loadProfiles() }
    func save(_ list: [VoiceProfile]) { saved.save(list) }

    private static func options(_ configuration: VoiceConfiguration) -> [String: Any] {
        (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(configuration))) as? [String: Any] ?? [:]
    }
}
