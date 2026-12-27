import SwiftUI

/// Pauses and resumes the read in every guidance mode, so the speaker can go
/// off-script and carry on from the same word.
struct PrompterPlaybackButton: View {
    @Bindable var speechRecognizer: SpeechRecognizer
    var size: CGFloat = 24

    private var isPaused: Bool { speechRecognizer.isReadingPaused }
    private var hasFailed: Bool { speechRecognizer.hasListeningFailed }

    private var label: String {
        if hasFailed { return "Not listening. Try again (Space)" }
        return isPaused ? "Resume (Space)" : "Pause (Space)"
    }

    private var icon: String {
        if hasFailed { return "mic.slash.fill" }
        return isPaused ? "play.fill" : "pause.fill"
    }

    private var iconColor: Color {
        if hasFailed { return .red.opacity(0.9) }
        return isPaused ? .black : .yellow.opacity(0.8)
    }

    var body: some View {
        Button {
            speechRecognizer.togglePlayback()
        } label: {
            Group {
                if speechRecognizer.isStarting {
                    ProgressView()
                        .controlSize(size > 30 ? .small : .mini)
                        .tint(.white.opacity(0.8))
                } else {
                    Image(systemName: icon)
                        .font(.system(size: size * 0.42, weight: .bold))
                }
            }
            .foregroundStyle(iconColor)
            .frame(width: size, height: size)
            // A filled button makes the paused state obvious at a glance.
            .background(isPaused ? Color.yellow : Color.white.opacity(0.15))
            .clipShape(Circle())
            .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(label)
        .accessibilityLabel(label)
    }
}
