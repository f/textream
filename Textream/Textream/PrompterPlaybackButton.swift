import SwiftUI

/// Pauses and resumes the read in every guidance mode, so the speaker can go
/// off-script and carry on from the same word.
struct PrompterPlaybackButton: View {
    @Bindable var speechRecognizer: SpeechRecognizer
    var size: CGFloat = 24

    private var isPaused: Bool { speechRecognizer.isReadingPaused }

    var body: some View {
        let label = isPaused ? "Resume (Space)" : "Pause (Space)"
        Button {
            speechRecognizer.togglePlayback()
        } label: {
            Group {
                if speechRecognizer.isStarting {
                    ProgressView()
                        .controlSize(size > 30 ? .small : .mini)
                        .tint(.white.opacity(0.8))
                } else {
                    Image(systemName: isPaused ? "play.fill" : "pause.fill")
                        .font(.system(size: size * 0.42, weight: .bold))
                }
            }
            .foregroundStyle(isPaused ? .black : .yellow.opacity(0.8))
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
