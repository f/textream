//
//  ExternalDisplayController.swift
//  Textream
//
//  Created by Fatih Kadir Akın on 8.02.2026.
//

import AppKit
import SwiftUI
import Combine

class ExternalDisplayController {
    private var panel: NSPanel?
    private var cancellables = Set<AnyCancellable>()
    let overlayContent = OverlayContent()

    var isShowing: Bool { panel != nil }

    /// Find the target external screen based on saved screen ID, or first non-main screen
    func targetScreen() -> NSScreen? {
        let settings = NotchSettings.shared
        let screens = NSScreen.screens.filter { $0 != NSScreen.main }
        guard !screens.isEmpty else { return nil }

        // Try to find saved screen
        if settings.externalScreenID != 0 {
            if let match = screens.first(where: { $0.displayID == settings.externalScreenID }) {
                return match
            }
        }
        return screens.first
    }

    func show(
        speechRecognizer: SpeechRecognizer,
        words: [String],
        totalCharCount: Int,
        paragraphBreakBeforeWordIndices: Set<Int> = [],
        hasNextPage: Bool = false
    ) {
        let settings = NotchSettings.shared
        guard settings.externalDisplayMode != .off else { return }
        guard let screen = targetScreen() else { return }

        dismiss()

        overlayContent.words = words
        overlayContent.paragraphBreakBeforeWordIndices = paragraphBreakBeforeWordIndices
        overlayContent.totalCharCount = totalCharCount
        overlayContent.hasNextPage = hasNextPage

        let mirrorAxis = settings.externalDisplayMode == .mirror ? settings.mirrorAxis : nil
        let screenFrame = screen.frame

        let content = ExternalDisplayView(
            content: overlayContent,
            speechRecognizer: speechRecognizer,
            mirrorAxis: mirrorAxis,
            handlesAutoNextPage: false,
            usesExternalTextArea: true
        )

        let hostingView = NSHostingView(rootView: content)

        let panel = PrompterPanel(
            contentRect: screenFrame,
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.isOpaque = true
        panel.backgroundColor = .black
        panel.hasShadow = false
        panel.level = .screenSaver
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.contentView = hostingView
        panel.setFrame(screenFrame, display: true)
        panel.orderFront(nil)
        self.panel = panel

        // Poll for dismiss signal
        Timer.publish(every: 0.1, on: .main, in: .common)
            .autoconnect()
            .sink { [weak self] _ in
                guard let self, speechRecognizer.shouldDismiss else { return }
                self.cancellables.removeAll()
                DispatchQueue.main.asyncAfter(deadline: .now() + 1.0) {
                    self.dismiss()
                }
            }
            .store(in: &cancellables)
    }

    func dismiss() {
        panel?.orderOut(nil)
        panel = nil
        cancellables.removeAll()
    }
}

// MARK: - NSScreen extension to get display ID

extension NSScreen {
    var displayID: UInt32 {
        guard let screenNumber = deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber else {
            return 0
        }
        return screenNumber.uint32Value
    }

    var displayName: String {
        return localizedName
    }
}

// MARK: - External Display SwiftUI View

struct ExternalDisplayView: View {
    @Bindable var content: OverlayContent
    @Bindable var speechRecognizer: SpeechRecognizer
    let mirrorAxis: MirrorAxis?
    let handlesAutoNextPage: Bool
    /// When true, the text area is sized by the External settings' width/height.
    var usesExternalTextArea: Bool = false
    /// Text area size actually applied to the layout. Lags behind the settings
    /// slightly so dragging a slider doesn't re-lay out the whole script on every tick.
    @State private var appliedLayout = ExternalTextLayout.current

    private var words: [String] { content.words }
    private var totalCharCount: Int { content.totalCharCount }
    private var hasNextPage: Bool { content.hasNextPage }

    // Timer-based scroll for classic & silence-paused modes
    private var timerWordProgress: Double {
        get { speechRecognizer.playback.wordProgress }
        nonmutating set { speechRecognizer.playback.wordProgress = newValue }
    }
    private var isUserScrolling: Bool {
        get { speechRecognizer.playback.isUserScrolling }
        nonmutating set { speechRecognizer.playback.isUserScrolling = newValue }
    }
    @State private var countdownRemaining: Int = 0
    @State private var countdownTimer: Timer? = nil
    private let scrollTimer = Timer.publish(every: 0.05, on: .main, in: .common).autoconnect()

    private var listeningMode: ListeningMode {
        NotchSettings.shared.listeningMode
    }

    /// Convert fractional word index to char offset using actual word lengths
    private func charOffsetForWordProgress(_ progress: Double) -> Int {
        let wholeWord = Int(progress)
        let frac = progress - Double(wholeWord)
        var offset = 0
        for i in 0..<min(wholeWord, words.count) {
            offset += words[i].count + 1
        }
        if wholeWord < words.count {
            offset += Int(Double(words[wholeWord].count) * frac)
        }
        return min(offset, totalCharCount)
    }

    /// Convert char offset back to fractional word index (for taps)
    private func wordProgressForCharOffset(_ charOffset: Int) -> Double {
        var offset = 0
        for (i, word) in words.enumerated() {
            let end = offset + word.count
            if charOffset <= end {
                let frac = Double(charOffset - offset) / Double(max(1, word.count))
                return Double(i) + frac
            }
            offset = end + 1
        }
        return Double(words.count)
    }

    private var effectiveCharCount: Int {
        switch listeningMode {
        case .wordTracking:
            return speechRecognizer.recognizedCharCount
        case .classic, .silencePaused:
            return charOffsetForWordProgress(timerWordProgress)
        }
    }

    var isDone: Bool {
        totalCharCount > 0 && effectiveCharCount >= totalCharCount
    }

    private var isEffectivelyListening: Bool {
        switch listeningMode {
        case .wordTracking, .silencePaused:
            return speechRecognizer.isListening
        case .classic:
            return !speechRecognizer.playback.isPaused
        }
    }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()

            if isDone && (listeningMode == .wordTracking || hasNextPage) {
                doneView
            } else {
                prompterView
            }
        }
        .overlay(alignment: .topTrailing) {
            if NotchSettings.shared.showElapsedTime {
                ElapsedTimeView(fontSize: 24)
                    .padding(.top, 20)
                    .padding(.trailing, 40)
            }
        }
        .background {
            if usesExternalTextArea {
                ExternalTextLayoutObserver(applied: $appliedLayout)
            }
        }
        .scaleEffect(x: mirrorAxis?.scaleX ?? 1, y: mirrorAxis?.scaleY ?? 1)
        .animation(.easeInOut(duration: 0.5), value: isDone)
        .onChange(of: isDone) { _, done in
            if done {
                if listeningMode == .wordTracking {
                    speechRecognizer.stop()
                }
                if handlesAutoNextPage && hasNextPage && NotchSettings.shared.autoNextPage {
                    startCountdown()
                }
            } else {
                cancelCountdown()
            }
        }
        .onDisappear { cancelCountdown() }
        .onReceive(scrollTimer) { _ in
            // Secondary displays observe the primary clock.
            guard handlesAutoNextPage, !isDone, !isUserScrolling, !speechRecognizer.playback.isPaused else { return }
            let speed = NotchSettings.shared.scrollSpeed // words per second
            switch listeningMode {
            case .classic:
                timerWordProgress += speed * 0.05
            case .silencePaused:
                if speechRecognizer.isListening && speechRecognizer.isSpeaking {
                    timerWordProgress += speed * 0.05
                }
            case .wordTracking:
                break
            }
        }
        .onChange(of: content.currentPageIndex) { _, _ in
            timerWordProgress = 0
            isUserScrolling = false
            cancelCountdown()
        }
    }

    private var prompterView: some View {
        let widthScale = usesExternalTextArea ? appliedLayout.width : 1
        let heightScale = usesExternalTextArea ? appliedLayout.height : 1
        let fontScale = usesExternalTextArea ? appliedLayout.fontScale : 1

        return GeometryReader { screenGeo in
            let areaWidth = screenGeo.size.width * widthScale
            let areaHeight = screenGeo.size.height * heightScale
            let autoFontSize = max(usesExternalTextArea ? 24 : 48, min(96, areaWidth / 14))
            let fontSize = autoFontSize * fontScale
            let hPad: CGFloat = usesExternalTextArea ? 0 : max(40, areaWidth * 0.08)
            let insets = usesExternalTextArea
                ? EdgeInsets(
                    top: areaHeight * appliedLayout.paddingTop,
                    leading: areaWidth * appliedLayout.paddingLeft,
                    bottom: areaHeight * appliedLayout.paddingBottom,
                    trailing: areaWidth * appliedLayout.paddingRight
                )
                : EdgeInsets()

            VStack(spacing: 0) {
                Spacer().frame(height: 20)

                SpeechScrollView(
                    words: words,
                    highlightedCharCount: effectiveCharCount,
                    font: NotchSettings.shared.fontFamilyPreset.font(size: fontSize),
                    highlightColor: NotchSettings.shared.fontColorPreset.color,
                    cueColor: NotchSettings.shared.cueColorPreset.color,
                    cueUnreadOpacity: NotchSettings.shared.cueBrightness.unreadOpacity,
                    cueReadOpacity: NotchSettings.shared.cueBrightness.readOpacity,
                    onWordTap: { charOffset in
                        if listeningMode == .wordTracking {
                            speechRecognizer.jumpTo(charOffset: charOffset)
                            speechRecognizer.playback.seek(to: wordProgressForCharOffset(charOffset))
                        } else {
                            speechRecognizer.playback.seek(to: wordProgressForCharOffset(charOffset))
                        }
                    },
                    onManualScroll: { scrolling, newProgress in
                        isUserScrolling = scrolling
                        if !scrolling {
                            speechRecognizer.playback.seek(to: max(0, min(Double(words.count), newProgress)))
                        }
                    },
                    smoothScroll: listeningMode != .wordTracking,
                    smoothWordProgress: timerWordProgress,
                    isListening: isEffectivelyListening,
                    readingPosition: NotchSettings.shared.readingPosition,
                    centerSmoothScrolling: true,
                    navigationRevision: speechRecognizer.playback.positionRevision,
                    handlesNavigation: { !handlesAutoNextPage || !TextreamService.shared.externalDisplayController.isShowing },
                    paragraphBreakBeforeWordIndices: NotchSettings.shared.showParagraphDividers
                        ? content.paragraphBreakBeforeWordIndices
                        : []
                )
                .id(content.currentPageIndex)
                .padding(.horizontal, hPad)

                Spacer().frame(height: 20)

                HStack(alignment: .center, spacing: 16) {
                    AudioWaveformProgressView(
                        levels: speechRecognizer.audioLevels,
                        progress: totalCharCount > 0
                            ? Double(effectiveCharCount) / Double(totalCharCount)
                            : 0
                    )
                    .frame(width: 240, height: 32)

                    if listeningMode == .wordTracking,
                       NotchSettings.shared.showLastSpokenWords {
                        Text(speechRecognizer.lastSpokenText.split(separator: " ").suffix(5).joined(separator: " "))
                            .font(.system(size: 18, weight: .medium))
                            .foregroundStyle(.white.opacity(0.5))
                            .lineLimit(1)
                            .truncationMode(.head)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    } else {
                        Spacer()
                    }

                    PrompterNavigationControls(size: 40)

                    if listeningMode != .classic {
                        Button {
                            if speechRecognizer.isListening {
                                speechRecognizer.stop()
                            } else {
                                speechRecognizer.resume()
                            }
                        } label: {
                            Image(systemName: speechRecognizer.isListening ? "mic.fill" : "mic.slash.fill")
                                .font(.system(size: 16, weight: .bold))
                                .foregroundStyle(speechRecognizer.isListening ? .yellow.opacity(0.8) : .white.opacity(0.4))
                                .frame(width: 40, height: 40)
                                .background(.white.opacity(0.15))
                                .clipShape(Circle())
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, hPad)
                .padding(.bottom, heightScale < 1 ? 16 : 40)
            }
            .padding(insets)
            .frame(width: areaWidth, height: areaHeight)
            .offset(y: usesExternalTextArea
                ? (screenGeo.size.height - areaHeight) * (appliedLayout.verticalPosition - 0.5)
                : 0)
            .frame(width: screenGeo.size.width, height: screenGeo.size.height)
        }
    }

    private var doneView: some View {
        VStack(spacing: 12) {
            if hasNextPage {
                if countdownRemaining > 0 {
                    Text("\(countdownRemaining)")
                        .font(.system(size: 40, weight: .heavy, design: .rounded))
                        .foregroundStyle(.white)
                        .contentTransition(.numericText())
                        .animation(.easeInOut(duration: 0.3), value: countdownRemaining)
                }
                Button {
                    cancelCountdown()
                    speechRecognizer.shouldAdvancePage = true
                } label: {
                    HStack(spacing: 12) {
                        Image(systemName: "play.fill")
                            .font(.system(size: 28, weight: .bold))
                        Text("Next Page")
                            .font(.system(size: 28, weight: .bold))
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 32)
                    .padding(.vertical, 16)
                    .background(Color.accentColor)
                    .clipShape(Capsule())
                }
                .buttonStyle(.plain)
            } else {
                Image(systemName: "checkmark.circle.fill")
                    .font(.system(size: 60))
                    .foregroundStyle(.green)
                Text("Done!")
                    .font(.system(size: 32, weight: .bold))
                    .foregroundStyle(.white)
            }
        }
        .transition(.scale.combined(with: .opacity))
    }

    private func startCountdown() {
        countdownTimer?.invalidate()
        countdownRemaining = NotchSettings.shared.autoNextPageDelay
        guard countdownRemaining > 0 else {
            countdownTimer = nil
            DispatchQueue.main.async {
                speechRecognizer.shouldAdvancePage = true
            }
            return
        }
        countdownTimer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { timer in
            DispatchQueue.main.async {
                countdownRemaining -= 1
                if countdownRemaining <= 0 {
                    timer.invalidate()
                    countdownTimer = nil
                    speechRecognizer.shouldAdvancePage = true
                }
            }
        }
    }

    private func cancelCountdown() {
        countdownTimer?.invalidate()
        countdownTimer = nil
        countdownRemaining = 0
    }
}

/// Text area size and font scale for the external display.
private struct ExternalTextLayout: Equatable {
    var width: Double
    var height: Double
    var fontScale: Double
    var verticalPosition: Double
    var paddingTop: Double
    var paddingBottom: Double
    var paddingLeft: Double
    var paddingRight: Double

    static var current: ExternalTextLayout {
        let settings = NotchSettings.shared
        return ExternalTextLayout(
            width: settings.externalTextAreaWidth,
            height: settings.externalTextAreaHeight,
            fontScale: settings.externalFontScale,
            verticalPosition: settings.externalTextAreaVerticalPosition,
            paddingTop: settings.externalPaddingTop,
            paddingBottom: settings.externalPaddingBottom,
            paddingLeft: settings.externalPaddingLeft,
            paddingRight: settings.externalPaddingRight
        )
    }
}

/// Watches the external text layout settings in its own tiny view (so slider ticks
/// don't invalidate the prompter body) and applies them after a short pause.
private struct ExternalTextLayoutObserver: View {
    @Binding var applied: ExternalTextLayout

    var body: some View {
        let target = ExternalTextLayout.current
        Color.clear
            .frame(width: 0, height: 0)
            .task(id: target) {
                guard target != applied else { return }
                try? await Task.sleep(for: .milliseconds(250))
                guard !Task.isCancelled else { return }
                applied = target
            }
    }
}
