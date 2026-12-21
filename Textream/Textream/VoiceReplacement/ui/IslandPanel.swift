import SwiftUI
import AppKit
#if canImport(TextreamVoice)
import TextreamVoice
#endif

final class IslandPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
    private weak var interface: VoiceInterface?
    private var screenObserver: (any NSObjectProtocol)?

    init(interface: VoiceInterface) {
        self.interface = interface
        super.init(contentRect: NSRect(x: 0, y: 0, width: 330, height: 48), styleMask: [.borderless, .nonactivatingPanel],
                   backing: .buffered, defer: false)
        backgroundColor = .clear
        isOpaque = false
        level = .statusBar
        hidesOnDeactivate = false
        collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        contentView = NSHostingView(rootView: VoiceIsland(interface: interface))
        place(on: NSScreen.main)
        screenObserver = NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                                                object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.place(on: self?.screen ?? NSScreen.main) }
        }
    }

    isolated deinit {
        if let screenObserver { NotificationCenter.default.removeObserver(screenObserver) }
    }

    private func place(on screen: NSScreen?) {
        guard let area = screen?.visibleFrame else { return }
        setFrameOrigin(NSPoint(x: area.midX - frame.width / 2, y: area.maxY - frame.height - 5))
    }

    override func sendEvent(_ event: NSEvent) {
        switch event.type {
        case .leftMouseDown:
            if event.locationInWindow.x > frame.width - 44 { interface?.showSettings() }
            else { interface?.click(at: event.timestamp) }
        case .leftMouseUp: break
        default: super.sendEvent(event)
        }
    }
}

private struct VoiceIsland: View {
    let interface: VoiceInterface
    private var session: VoiceEngine { interface.engine }
    var body: some View {
        HStack {
            Image(systemName: session.phase == .recording ? "stop.circle.fill" : "mic.fill")
                .scaleEffect(1 + session.level * 0.3)
                .foregroundStyle(session.phase == .recording ? Color.red : Color.mint)
            Text(interface.islandText).font(.callout).lineLimit(2)
            Spacer()
            Image(systemName: "gearshape").foregroundStyle(.secondary)
        }
        .foregroundStyle(.white)
        .padding(.horizontal, 18)
        .frame(width: 330, height: 48)
        .background(.black, in: Capsule())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(interface.islandText)
        .help("\(interface.islandText) · \(interface.shortcutLabel) to dictate · Triple-click for Settings")
        .accessibilityAction { interface.toggle() }
        .accessibilityAction(named: "Settings") { interface.showSettings() }
    }
}
