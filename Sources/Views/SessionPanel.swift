import AppKit
import SwiftUI

/// Whether the canvas window is in full screen, and the session shown over it when it is:
/// a session window would open on the ordinary desktop and pull the user out of the full-screen space.
@Observable @MainActor
final class ToilePresentation {
    static let shared = ToilePresentation()

    private(set) var isFullScreen = false
    var panelSessionID: String?
    @ObservationIgnored fileprivate weak var window: NSWindow?

    fileprivate func track(_ window: NSWindow?) {
        self.window = window
        isFullScreen = window?.styleMask.contains(.fullScreen) == true
    }

    fileprivate func fullScreenChanged(_ isFullScreen: Bool) {
        self.isFullScreen = isFullScreen
    }

    /// Shows the session over the canvas when it is in full screen; tells the caller to open a window otherwise.
    func showInPanel(_ sessionID: String) -> Bool {
        guard isFullScreen, let window else {
            return false
        }
        withAnimation(.spring(duration: 0.35, bounce: 0.12)) {
            panelSessionID = sessionID
        }
        window.makeKeyAndOrderFront(nil)
        NSApp.activate()
        return true
    }

    func closePanel() {
        withAnimation(.snappy) {
            panelSessionID = nil
        }
    }
}

extension OpenWindowAction {
    /// Opens a session: over the canvas when it is in full screen, in its own window otherwise.
    @MainActor
    func session(_ sessionID: String) {
        if !ToilePresentation.shared.showInPanel(sessionID) {
            self(value: sessionID)
        }
    }
}

/// The session over the full-screen canvas: a large panel, closed with Escape, its button or a click beside it.
struct SessionPanel: View {
    @Environment(SessionStore.self) private var store
    let sessionID: String
    let onClose: () -> Void

    var body: some View {
        ZStack {
            Color.black.opacity(0.5)
                .contentShape(.rect)
                .onTapGesture(perform: onClose)
            SessionWindow(sessionID: sessionID, isPanel: true)
                .overlay(alignment: .topLeading) {
                    IconButton(title: "Revenir à la toile", symbol: "xmark", iconSize: 14, backdrop: .glass, help: "Revenir à la toile (Échap)", action: onClose)
                        .padding(10)
                }
                .frame(maxWidth: 1180)
                .clipShape(.rect(cornerRadius: Theme.panelRadius, style: .continuous))
                .panelRing(Theme.panelRadius)
                .shadow(color: .black.opacity(0.5), radius: 32, y: 24)
                .padding(.horizontal, 56)
                .padding(.vertical, 36)
                .id(sessionID)
        }
        .background {
            // While Claude asks for a permission, Escape refuses it instead of leaving.
            if store.live[sessionID]?.needsAnswer != true {
                Button("Revenir à la toile", action: onClose)
                    .keyboardShortcut(.cancelAction)
                    .hidden()
            }
        }
        .transition(.opacity.combined(with: .scale(scale: 0.97)))
    }
}

/// Follows the canvas window in and out of full screen.
struct ToileWindowObserver: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        ObservingView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class ObservingView: NSView {
        private var observers: [Any] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            ToilePresentation.shared.track(window)
            guard let window else {
                return
            }
            for (name, isFullScreen) in [(NSWindow.didEnterFullScreenNotification, true), (NSWindow.didExitFullScreenNotification, false)] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { _ in
                    MainActor.assumeIsolated {
                        ToilePresentation.shared.fullScreenChanged(isFullScreen)
                    }
                })
            }
        }
    }
}
