import SwiftUI
import AppKit
import ApplicationServices

struct VoiceSettings: View {
    @Bindable var session: VoiceSession
    private let languages = AppleTranscriber.languages

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text("Voice dictation").font(.title2.bold())
                    Text(session.shortcutReady ? "⌃⌥D  ·  Start and stop in any editor" : "Shortcut in use · click the island")
                        .foregroundStyle(.secondary)
                }
                Spacer()
                Button("Switch to Dynamic Island Mode") { session.showIsland() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                    .disabled(session.phase != .ready)
            }
            .padding(20)
            Divider()
            Form {
                Section("Dictation") {
                    Text("Place the cursor or select text in another app. Press Control–Option–D or click the island to type live. Repeat to finish. Triple-click to stop and return here. Text already typed stays in the field.")
                    Picker("Audio source", selection: $session.audioSource) {
                        Text("Microphone").tag(VoiceAudioSource.microphone)
                        Text("Computer audio").tag(VoiceAudioSource.computerAudio)
                    }
                    .pickerStyle(.segmented)
                    if session.audioSource == .microphone {
                        Picker("Microphone", selection: $session.input) {
                            Text("System default").tag("")
                            ForEach(session.devices) { Text($0.name).tag($0.uid) }
                            if !session.input.isEmpty && !session.devices.contains(where: { $0.uid == session.input }) {
                                Text("Disconnected").tag(session.input)
                            }
                        }
                        Toggle("Filter computer playback", isOn: $session.filterComputerPlayback)
                            .help("Reduce audio from this Mac’s speakers that the microphone picks up.")
                    }
                    Picker("Language mode", selection: $session.languageMode) {
                        Text("Fixed").tag(LanguageMode.fixed)
                        Text("Multilingual").tag(LanguageMode.multilingual)
                    }
                    .pickerStyle(.segmented)
                    if session.languageMode == .fixed {
                        Picker("Language", selection: $session.language) {
                            ForEach(languages, id: \.self) { Text(AppleTranscriber.name($0)).tag($0) }
                        }
                    } else {
                        ForEach(session.languages, id: \.self) { id in
                            HStack {
                                Text(AppleTranscriber.name(id))
                                Spacer()
                                Button("Remove") { session.languages.removeAll { $0 == id } }
                                    .disabled(session.languages.count <= 1)
                            }
                        }
                        if session.languages.count < LanguageChoice.maximum {
                            Picker("Add language", selection: Binding(get: { "" }, set: { id in
                                if !id.isEmpty && !session.languages.contains(id) { session.languages.append(id) }
                            })) {
                                Text("Choose…").tag("")
                                ForEach(languages.filter { !session.languages.contains($0) }, id: \.self) {
                                    Text(AppleTranscriber.name($0)).tag($0)
                                }
                            }
                        }
                        Text(session.languages.count < 2
                             ? "Add a second language to follow language changes."
                             : "Each phrase is recognized in all \(session.languages.count) languages and typed in the one Apple Speech is most confident about. After a switch, the first words can appear in the previous language and are corrected at the next short pause.")
                            .foregroundStyle(.secondary)
                    }
                    Stepper("Triple-click window · \(session.config.clickWindowMS) ms",
                            value: $session.config.clickWindowMS, in: 250...1200, step: 50)
                }.disabled(session.phase != .ready)
                Section("Permissions") {
                    HStack {
                        Label("Automatic insertion", systemImage: session.accessibility ? "checkmark.circle.fill" : "exclamationmark.circle")
                        Spacer()
                        if session.accessibility { Text("Enabled").foregroundStyle(.secondary) }
                        else {
                            Button("Enable Accessibility…") {
                                _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
                                openPrivacy("Accessibility")
                            }
                        }
                    }
                    if !session.accessibility {
                        Text("Direct typing requires Accessibility. Enable this copy of Textream Voice, then return here.")
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        if session.audioSource == .microphone {
                            Button(session.micAllowed ? "✓ Microphone" : "Microphone…") { openPrivacy("Microphone") }
                        } else {
                            Button("System Audio Recording…") { openPrivacy("ScreenCapture") }
                        }
                        Button(session.speechAllowed ? "✓ Speech Recognition" : "Speech Recognition…") { openPrivacy("SpeechRecognition") }
                        Spacer()
                        if !session.speechAllowed || (session.audioSource == .microphone && !session.micAllowed) {
                            Button("Request access") { session.requestPermissions() }.disabled(session.phase != .ready)
                        }
                    }
                    if session.audioSource == .computerAudio {
                        Text("macOS requests system audio access the first time you start recording.").foregroundStyle(.secondary)
                    }
                    Text("Apple Speech may process audio remotely.").foregroundStyle(.secondary)
                }
                Section("Speaker output") {
                    Picker("Mode", selection: $session.config.mode) {
                        Text("Single speaker").tag(VoiceMode.single)
                        Text("Multiple · labeled").tag(VoiceMode.labeled)
                        Text("Multiple · plain").tag(VoiceMode.plain)
                    }
                    Toggle("Recognize speakers", isOn: $session.config.recognitionEnabled)
                    if session.config.mode == .labeled {
                        Toggle("Show labels", isOn: $session.config.labelsEnabled)
                    }
                    if session.config.recognitionEnabled {
                        Toggle("Include unprofiled speech", isOn: $session.config.includeUnprofiled)
                        if !session.config.includeUnprofiled {
                            Text("Filtering waits for speaker matching before typing.").foregroundStyle(.secondary)
                        }
                        Slider(value: $session.config.matchThreshold, in: 0.5...1, step: 0.01) {
                            Text("Match threshold \(Int((session.config.matchThreshold * 100).rounded()))%")
                        }
                    }
                }
                Section("Local voice profiles") {
                    ForEach(session.profiles) { profile in
                        HStack {
                            Text(profile.name)
                            Spacer()
                            Button("Re-record") { session.trigger(profile: profile.name, replacing: profile.id) }
                                .disabled(session.phase != .ready)
                            Button("Remove", role: .destructive) { session.remove(profile.id) }
                                .disabled(session.phase != .ready)
                        }
                    }
                    HStack {
                        TextField("Speaker name", text: $session.profileName, prompt: Text(session.suggestedProfileName))
                            .disabled(session.phase != .ready)
                        Button(session.phase == .recording ? "Stop and save" : "Record profile") {
                            let name = session.profileName.trimmingCharacters(in: .whitespacesAndNewlines)
                            session.trigger(profile: name.isEmpty ? session.suggestedProfileName : name)
                        }
                        .disabled(session.phase != .recording && session.phase != .ready)
                        if session.phase != .ready { Button("Cancel") { session.cancel() } }
                    }
                    if session.status != VoiceSession.idle { Text(session.status) }
                }
            }
            .formStyle(.grouped)
        }
    }

    private func openPrivacy(_ pane: String) {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_" + pane) {
            NSWorkspace.shared.open(url)
        }
    }
}
