import AppKit
import SwiftUI

/// Gives a window without a title bar the height of a toolbar: the close, minimise and zoom buttons then line up with
/// the controls the app draws at the top. The toolbar itself is empty, clicks go through to the content.
struct WindowChrome: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        ChromeView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class ChromeView: NSView {
        private var observers: [Any] = []

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            observers.forEach(NotificationCenter.default.removeObserver)
            observers = []
            guard let window else {
                return
            }
            window.titlebarAppearsTransparent = true
            window.titleVisibility = .hidden
            window.titlebarSeparatorStyle = .none
            window.toolbar = NSToolbar(identifier: "kobo.empty")
            window.toolbarStyle = .unified
            window.toolbar?.isVisible = !window.styleMask.contains(.fullScreen)
            // In full screen the buttons are gone, and an empty toolbar would cover the top of the content.
            for (name, isVisible) in [(NSWindow.willEnterFullScreenNotification, false), (NSWindow.willExitFullScreenNotification, true)] {
                observers.append(NotificationCenter.default.addObserver(forName: name, object: window, queue: .main) { [weak window] _ in
                    MainActor.assumeIsolated {
                        window?.toolbar?.isVisible = isVisible
                    }
                })
            }
        }
    }
}

/// Lets a header move the window, its title bar being hidden.
struct WindowDragArea: View {
    var body: some View {
        Color.clear
            .contentShape(.rect)
            .gesture(WindowDragGesture())
    }
}
