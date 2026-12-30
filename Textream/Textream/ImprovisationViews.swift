//
//  ImprovisationViews.swift
//  Textream
//
//  The prompter button, settings and test window for Improvisation Mode.
//

import SwiftUI

/// Shows whether Word Tracking is holding its position, and switches it by hand.
struct ImprovisationButton: View {
    let speechRecognizer: SpeechRecognizer
    var size: CGFloat = 24

    private var isImprovising: Bool { speechRecognizer.isImprovising }

    var body: some View {
        if NotchSettings.shared.listeningMode == .wordTracking,
           NotchSettings.shared.improvisationEnabled,
           speechRecognizer.isListening {
            Button {
                speechRecognizer.toggleImprovising()
            } label: {
                HStack(spacing: size / 6) {
                    Image(systemName: isImprovising ? "play.fill" : "text.bubble")
                    if isImprovising {
                        Text("Improvising")
                            .lineLimit(1)
                            .fixedSize()
                    }
                }
                .font(.system(size: size * 0.42, weight: .bold))
                .foregroundStyle(isImprovising ? .black : .white.opacity(0.6))
                .padding(.horizontal, isImprovising ? size / 3 : 0)
                .frame(minWidth: size, minHeight: size)
                .background(isImprovising ? AnyShapeStyle(.yellow) : AnyShapeStyle(.white.opacity(0.15)))
                .clipShape(Capsule())
            }
            .buttonStyle(.plain)
            .help(isImprovising ? "Continue reading from here" : "Improvise without moving the script")
            .accessibilityLabel(isImprovising ? "Improvising. Continue reading" : "Start improvising")
        }
    }
}

struct ImprovisationWordSteppers: View {
    @Bindable var settings: NotchSettings

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Stepper(value: $settings.improvisationPauseWords, in: NotchSettings.improvisationPauseRange) {
                Text("Pause after \(settings.improvisationPauseWords) words that are not in the script")
            }
            Stepper(value: $settings.improvisationResumeWords, in: NotchSettings.improvisationResumeRange) {
                Text("Resume after \(settings.improvisationResumeWords) exact script words in a row")
            }
        }
        .font(.system(size: 12))
    }
}

struct ImprovisationSettingsSection: View {
    @Bindable var settings: NotchSettings
    let isPrompterActive: Bool
    @State private var isTesting = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Toggle(isOn: $settings.improvisationEnabled) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Improvisation Mode")
                        .font(.system(size: 13, weight: .medium))
                    Text("Hold the script in place while you talk about something else. Read it again, press the play button or click a word to continue.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .toggleStyle(.checkbox)

            if settings.improvisationEnabled {
                ImprovisationWordSteppers(settings: settings)
                HStack {
                    Spacer()
                    Button {
                        isTesting = true
                    } label: {
                        Label("Test Improvisation", systemImage: "text.bubble")
                    }
                    .buttonStyle(.bordered)
                    .disabled(isPrompterActive)
                    .help(isPrompterActive
                          ? "Stop the active teleprompter before testing improvisation."
                          : "Try these values with your own text and voice.")
                }
            }
        }
        .sheet(isPresented: $isTesting) {
            ImprovisationTestSheet(settings: settings)
        }
    }
}

/// Runs the real Word Tracking recognizer on a short text.
struct ImprovisationTestSheet: View {
    @Bindable var settings: NotchSettings
    @Environment(\.dismiss) private var dismiss
    @State private var recognizer = SpeechRecognizer()
    @State private var script = "Welcome to my channel. Today I want to show you how to record a video while looking at the camera."
    @State private var preparedScript = ""

    private var isActive: Bool { recognizer.isListening || recognizer.isStarting }

    private var status: String {
        if let error = recognizer.error { return error }
        if recognizer.isStarting { return "Getting Ready…" }
        guard recognizer.isListening else { return "Edit the text, then start listening." }
        if recognizer.isImprovising { return "Improvising. The script is on hold." }
        return "Following the script. Unmatched words: \(recognizer.unmatchedWordCount) of \(settings.improvisationPauseWords)"
    }

    private var progressText: Text {
        let read = min(recognizer.recognizedCharCount, preparedScript.count)
        return Text(preparedScript.prefix(read)).foregroundStyle(.tertiary)
            + Text(preparedScript.dropFirst(read)).bold()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Test Improvisation")
                .font(.title3.weight(.semibold))
            Text("Read the text aloud, say something else, then read it again.")
                .font(.callout)
                .foregroundStyle(.secondary)

            GroupBox("Script") {
                if isActive {
                    ScrollView {
                        progressText
                            .frame(maxWidth: .infinity, alignment: .topLeading)
                            .padding(5)
                    }
                    .frame(height: 100)
                } else {
                    TextEditor(text: $script)
                        .font(.body)
                        .scrollContentBackground(.hidden)
                        .frame(height: 100)
                        .accessibilityLabel("Script")
                }
            }

            Label(status, systemImage: recognizer.isImprovising ? "text.bubble.fill" : "text.word.spacing")
                .font(.callout.weight(.medium))
                .foregroundStyle(recognizer.error != nil ? .red : recognizer.isImprovising ? .orange : .primary)

            Text(recognizer.lastSpokenText.isEmpty ? "Your words will appear here." : recognizer.lastSpokenText)
                .font(.callout)
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .truncationMode(.head)
                .frame(maxWidth: .infinity, minHeight: 34, alignment: .topLeading)

            ImprovisationWordSteppers(settings: settings)

            Spacer(minLength: 0)

            HStack {
                if recognizer.isListening {
                    Button(recognizer.isImprovising ? "Continue Reading" : "Improvise") {
                        recognizer.toggleImprovising()
                    }
                }
                Spacer()
                Button(isActive ? "Stop Listening" : "Start Listening") {
                    if isActive {
                        recognizer.stop()
                    } else {
                        preparedScript = splitTextIntoWords(script).joined(separator: " ")
                        recognizer.start(with: script)
                    }
                }
                .disabled(!isActive && script.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                Button("Done") { dismiss() }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
        }
        .padding(20)
        .frame(width: 480, height: 440)
        .onDisappear { recognizer.forceStop() }
    }
}
