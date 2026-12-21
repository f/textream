import AppKit
import SwiftUI
#if canImport(TextreamVoice)
import TextreamVoice
#endif

/// Temporary state of the settings window. SwiftUI's `@State` needs a macro plugin that
/// only Xcode has, and this package also builds with the Command Line Tools.
@Observable final class SettingsState {
    var confirmsReset = false
    var installFailure: String?
    var profileName = ""
    var renaming: UUID?
    var newName = ""
    var keyMonitor: Any?
}

struct VoiceSettings: View {
    let interface: VoiceInterface

    var body: some View {
        @Bindable var engine = interface.engine
        @Bindable var state = interface.settings
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Voice dictation").font(.title2.bold())
                    Text(engine.shortcutReady ? "\(interface.shortcutLabel)  ·  Start and stop in any editor" : "Shortcut in use · choose another or click the island")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Switch to Dynamic Island Mode") { interface.showIsland() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(engine.phase != .ready)
            }
            .padding(20)
            Divider()
            Form {
                Group {
                    InputSection(engine: engine)
                    SpeechSection(engine: engine, state: state)
                    LanguageSection(engine: engine)
                    PermissionSection(engine: engine)
                    SpeakerSection(configuration: $engine.configuration)
                }
                .disabled(engine.phase != .ready)
                ProfileSection(engine: engine, state: state)
                ControlSection(interface: interface).disabled(engine.phase != .ready)
                Section {
                    Button("Reset all settings…", role: .destructive) { state.confirmsReset = true }
                        .disabled(engine.phase != .ready)
                        .confirmationDialog("Reset all settings?", isPresented: $state.confirmsReset) {
                            Button("Reset settings", role: .destructive) { engine.resetConfiguration() }
                        } message: { Text("Voice profiles and downloaded speech models are kept.") }
                }
            }
            .formStyle(.grouped)
        }
        .task { await engine.models.refresh() }
    }
}

private struct InputSection: View {
    @Bindable var engine: VoiceEngine

    var body: some View {
        Section("Dictation") {
            Text("Place the cursor or select text in another app, then use the shortcut or click the island to type live. Repeat to finish. Triple-click the island to stop and return here. Text already typed stays in the field.")
            Picker("Audio source", selection: $engine.configuration.audioSource) {
                Text("Microphone").tag(VoiceAudioSource.microphone)
                Text("Computer audio").tag(VoiceAudioSource.computerAudio)
            }
            .pickerStyle(.segmented)
            if engine.configuration.audioSource == .microphone {
                let selected = engine.configuration.microphoneUID
                Picker("Microphone", selection: $engine.configuration.microphoneUID) {
                    Text("System default").tag("")
                    ForEach(engine.microphones) { Text($0.name).tag($0.uid) }
                    if !selected.isEmpty && !engine.microphones.contains(where: { $0.uid == selected }) {
                        Text("Disconnected").tag(selected)
                    }
                }
                Toggle("Filter computer playback", isOn: $engine.configuration.filterComputerPlayback)
                    .help("Reduce audio from this Mac’s speakers that the microphone picks up.")
            }
        }
    }
}

private struct SpeechSection: View {
    @Bindable var engine: VoiceEngine
    let state: SettingsState

    private var configuration: VoiceConfiguration { engine.configuration }
    private var languages: [String] {
        configuration.languageMode == .multilingual ? configuration.languages : [configuration.language]
    }

    var body: some View {
        Section("Speech model") {
            Picker("Model", selection: $engine.configuration.speechModel) {
                ForEach(engine.models.models) { Text($0.title).tag($0) }
                if !engine.models.models.contains(configuration.speechModel) {
                    Text("\(configuration.speechModel.title) (needs macOS 26)").tag(configuration.speechModel)
                }
            }
            Text(explanation).foregroundStyle(.secondary)
            if configuration.speechModel == .dictation || configuration.speechModel == .transcriber {
                ForEach(languages, id: \.self) { language in
                    HStack {
                        Text(SpeechModelLibrary.name(language))
                        Spacer()
                        switch engine.models.state(of: configuration.speechModel, language: language) {
                        case .installed: Text("Installed").foregroundStyle(.secondary)
                        case .unsupported: Text("Not supported by this model").foregroundStyle(.secondary)
                        case .downloading(let progress): ProgressView(value: progress).frame(width: 120)
                        case .notInstalled: Button("Download from Apple") { install(language) }
                        }
                    }
                }
            } else {
                Toggle("On-device only", isOn: $engine.configuration.onDeviceOnly)
                    .help("Never send audio to Apple. Languages without a model on this Mac stop working.")
            }
            if let failure = state.installFailure { Text(failure).foregroundStyle(.red) }
            if configuration.speechModel != .transcriber {
                Toggle("Automatic punctuation", isOn: $engine.configuration.punctuation)
            }
            TextField("Vocabulary", text: $engine.configuration.vocabulary, prompt: Text("Names and terms, separated by commas"), axis: .vertical)
                .lineLimit(1...4)
        }
    }

    private var explanation: String {
        switch configuration.speechModel {
        case .automatic: "Uses Apple Speech, and an installed on-device model when Apple Speech is not available."
        case .classic: configuration.onDeviceOnly ? "Runs on this Mac." : "Can send audio to Apple. Supports the most languages."
        case .dictation: "Runs on this Mac. Punctuation is not available in every language."
        case .transcriber: "Runs on this Mac and always adds punctuation. Supports fewer languages."
        }
    }

    private func install(_ language: String) {
        state.installFailure = nil
        let model = configuration.speechModel
        Task {
            do { try await engine.models.install(model, language: language) } catch { state.installFailure = error.localizedDescription }
        }
    }
}

private struct LanguageSection: View {
    @Bindable var engine: VoiceEngine

    var body: some View {
        let available = engine.models.languages(for: engine.configuration.speechModel)
        let chosen = engine.configuration.languages
        Section("Language") {
            Picker("Language mode", selection: $engine.configuration.languageMode) {
                Text("Fixed").tag(LanguageMode.fixed)
                Text("Multilingual").tag(LanguageMode.multilingual)
            }
            .pickerStyle(.segmented)
            if engine.configuration.languageMode == .fixed {
                Picker("Language", selection: $engine.configuration.language) {
                    ForEach(available, id: \.self) { Text(SpeechModelLibrary.name($0)).tag($0) }
                    if !available.contains(engine.configuration.language) {
                        Text("\(SpeechModelLibrary.name(engine.configuration.language)) (not supported)").tag(engine.configuration.language)
                    }
                }
            } else {
                ForEach(chosen, id: \.self) { id in
                    HStack {
                        Text(SpeechModelLibrary.name(id))
                        Spacer()
                        Button("Remove") { engine.configuration.languages.removeAll { $0 == id } }.disabled(chosen.count <= 1)
                    }
                }
                if chosen.count < VoiceConfiguration.maximumLanguages {
                    Picker("Add language", selection: Binding(get: { "" }, set: { id in
                        if !id.isEmpty && !chosen.contains(id) { engine.configuration.languages.append(id) }
                    })) {
                        Text("Choose…").tag("")
                        ForEach(available.filter { !chosen.contains($0) }, id: \.self) { Text(SpeechModelLibrary.name($0)).tag($0) }
                    }
                }
                Text(chosen.count < 2
                     ? "Add a second language to follow language changes."
                     : "Each phrase is recognized in all \(chosen.count) languages and typed in the most confident one. After a switch, the first words can appear in the previous language and are corrected at the next short pause.")
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct PermissionSection: View {
    let engine: VoiceEngine

    var body: some View {
        let permissions = engine.permissions
        let microphone = engine.configuration.audioSource == .microphone
        let model = engine.configuration.speechModel
        let appleSpeech = model == .automatic || model == .classic
        Section("Permissions") {
            HStack {
                Label("Automatic insertion", systemImage: permissions.accessibility ? "checkmark.circle.fill" : "exclamationmark.circle")
                Spacer()
                if permissions.accessibility { Text("Enabled").foregroundStyle(.secondary) }
                else {
                    Button("Enable Accessibility…") {
                        engine.requestAccessibility()
                        openPrivacy("Accessibility")
                    }
                }
            }
            if !permissions.accessibility {
                Text("Direct typing requires Accessibility. Enable this copy of Textream Voice, then return here.").foregroundStyle(.secondary)
            }
            HStack {
                if microphone {
                    Button(permissions.microphone ? "✓ Microphone" : "Microphone…") { openPrivacy("Microphone") }
                } else {
                    Button("System Audio Recording…") { openPrivacy("ScreenCapture") }
                }
                if appleSpeech {
                    Button(permissions.speechRecognition ? "✓ Speech Recognition" : "Speech Recognition…") { openPrivacy("SpeechRecognition") }
                }
                Spacer()
                if (appleSpeech && !permissions.speechRecognition) || (microphone && !permissions.microphone) {
                    Button("Request access") { Task { await engine.requestPermissions() } }
                }
            }
            if !microphone {
                Text("macOS requests system audio access the first time you start recording.").foregroundStyle(.secondary)
            }
        }
    }

    private func openPrivacy(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + pane) { NSWorkspace.shared.open(url) }
    }
}

private struct SpeakerSection: View {
    @Binding var configuration: VoiceConfiguration

    var body: some View {
        Section("Speaker output") {
            Picker("Mode", selection: $configuration.mode) {
                Text("Single speaker").tag(VoiceMode.single)
                Text("Multiple · labeled").tag(VoiceMode.labeled)
                Text("Multiple · plain").tag(VoiceMode.plain)
            }
            Toggle("Recognize speakers", isOn: $configuration.recognitionEnabled)
            if configuration.mode == .labeled {
                Toggle("Show labels", isOn: $configuration.labelsEnabled)
                if configuration.labelsEnabled {
                    TextField("Line template", text: $configuration.lineTemplate, prompt: Text(VoiceConfiguration.defaultLineTemplate))
                    Text(configuration.lineTemplate.contains("{text}") ? "Use {speaker}, {text}, {start} and {end}."
                         : "The template needs {text}. The default is used until then.").foregroundStyle(.secondary)
                }
            }
            if configuration.recognitionEnabled {
                Toggle("Include unprofiled speech", isOn: $configuration.includeUnprofiled)
                if configuration.includeUnprofiled, configuration.mode == .labeled {
                    Toggle("Number unprofiled speakers", isOn: $configuration.numberUnprofiled)
                }
                if configuration.mode == .labeled {
                    Toggle("Label overlapping speech", isOn: $configuration.labelOverlaps)
                }
                if !configuration.includeUnprofiled {
                    Text("Only profiled speakers are typed. Text appears after each phrase is matched.").foregroundStyle(.secondary)
                }
                Slider(value: $configuration.matchThreshold, in: VoiceConfiguration.thresholdRange, step: 0.01) {
                    Text("Match threshold \(Int((configuration.matchThreshold * 100).rounded()))%")
                }
                HStack {
                    Text("Higher values confuse fewer voices but leave more speech unprofiled.").foregroundStyle(.secondary)
                    Spacer()
                    Button("Reset to \(Int(VoiceConfiguration.defaultThreshold * 100))%") {
                        configuration.matchThreshold = VoiceConfiguration.defaultThreshold
                    }
                }
            }
        }
    }
}

private struct ProfileSection: View {
    let engine: VoiceEngine
    @Bindable var state: SettingsState

    var body: some View {
        Section("Local voice profiles") {
            ForEach(engine.profiles) { profile in
                HStack {
                    VStack(alignment: .leading) {
                        Text(profile.name)
                        Text(profile.isOutdated ? "Made by an older version. Re-record for more accurate matches."
                             : profile.covers(engine.currentSource)
                             ? "\(profile.samples.count) \(profile.samples.count == 1 ? "sample" : "samples")"
                             : "Not recorded with this input. Add a sample for better matches.")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("Add sample") { engine.enroll(.addSample(profile.id)) }
                    Menu("More") {
                        Button("Rename…") { state.newName = profile.name; state.renaming = profile.id }
                        Button("Re-record") { engine.enroll(.replace(profile.id)) }
                        Button("Remove", role: .destructive) { engine.removeProfile(profile.id) }
                    }
                    .fixedSize()
                }
                .disabled(engine.phase != .ready)
            }
            HStack {
                TextField("Speaker name", text: $state.profileName, prompt: Text(engine.suggestedProfileName)).disabled(engine.phase != .ready)
                Button(engine.isEnrolling ? "Stop and save" : "Record profile") {
                    if engine.isEnrolling { engine.stop(); return }
                    let typed = state.profileName.trimmingCharacters(in: .whitespacesAndNewlines)
                    engine.enroll(.newProfile(name: typed.isEmpty ? engine.suggestedProfileName : typed))
                }
                .disabled(engine.phase != .ready && !(engine.isEnrolling && engine.phase == .recording))
                if engine.phase != .ready { Button("Cancel") { engine.cancel() } }
            }
            if engine.isEnrolling { ProgressView(value: engine.level) }
            if let status = engine.status { Text(status) }
        }
        .onChange(of: engine.profiles.count) { old, new in if new > old { state.profileName = "" } }
        .alert("Rename profile", isPresented: Binding(get: { state.renaming != nil }, set: { if !$0 { state.renaming = nil } })) {
            TextField("Speaker name", text: $state.newName)
            Button("Rename") { if let id = state.renaming { engine.renameProfile(id, to: state.newName) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Use a unique name of up to 32 characters without parentheses or colons.") }
    }
}

private struct ControlSection: View {
    let interface: VoiceInterface
    private var isRecording: Bool { interface.settings.keyMonitor != nil }

    var body: some View {
        @Bindable var engine = interface.engine
        Section("Controls") {
            HStack {
                Text("Shortcut")
                Spacer()
                if !engine.shortcutReady && !isRecording { Text("In use by another app").foregroundStyle(.secondary) }
                Button(isRecording ? "Press keys · Esc to cancel" : interface.shortcutLabel) { isRecording ? interface.endShortcutRecording() : interface.recordShortcut() }
                if engine.configuration.shortcut != nil && !isRecording {
                    Button("Use default") { engine.configuration.shortcut = nil }
                }
            }
            Stepper("Triple-click window · \(engine.configuration.clickWindowMS) ms", value: $engine.configuration.clickWindowMS,
                    in: VoiceConfiguration.clickWindowRange, step: 50)
        }
    }
}
