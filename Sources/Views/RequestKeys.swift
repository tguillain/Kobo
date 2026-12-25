import AppKit
import Permissions
import SwiftUI
import WebKit

/// Return, Escape and Tab while a request waits in a session's window (`AnswerKeys`), and the click that turns to it.
/// It covers the request, and sees the keys before the field or the text they go to.
struct RequestKeys: NSViewRepresentable {
    let isDraftFocused: Bool
    let isArmed: Bool
    let isOpen: Bool
    let refusesQuickApproval: Bool
    let onOutcome: (AnswerKeys.Outcome) -> Void

    func makeNSView(context: Context) -> KeysView {
        KeysView()
    }

    func updateNSView(_ view: KeysView, context: Context) {
        view.keys = self
    }

    static func dismantleNSView(_ view: KeysView, coordinator: ()) {
        view.stopMonitoring()
    }

    final class KeysView: NSView {
        var keys: RequestKeys?
        private var monitor: Any?

        override func hitTest(_ point: NSPoint) -> NSView? {
            nil
        }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopMonitoring()
            guard window != nil else {
                return
            }
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .leftMouseDown]) { [weak self] event in
                guard let self, event.window === self.window, let keys = self.keys else {
                    return event
                }
                return self.keeps(event, keys) ? nil : event
            }
        }

        func stopMonitoring() {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
            monitor = nil
        }

        private func keeps(_ event: NSEvent, _ keys: RequestKeys) -> Bool {
            if event.type == .leftMouseDown {
                if bounds.contains(convert(event.locationInWindow, from: nil)) {
                    takeOver(keys)
                }
                return false
            }
            PressedInputs.shared.hear(event)
            // An accent or a Japanese word being composed keeps its own keys.
            if let text = window?.firstResponder as? NSTextView, text.hasMarkedText() {
                return false
            }
            guard event.modifierFlags.isDisjoint(with: [.command, .option, .control, .shift]), let key = AnswerKeys.Key(event.keyCode) else {
                return false
            }
            let outcome = AnswerKeys.outcome(
                of: key, isRepeat: event.isARepeat, focus: focus(keys), isArmed: keys.isArmed, isOpen: keys.isOpen,
                refusesQuickApproval: keys.refusesQuickApproval
            )
            switch outcome {
            case .pass: return false
            case .takeOver: takeOver(keys)
            case .ignore: break
            case .allow, .deny: keys.onOutcome(outcome)
            }
            return true
        }

        /// The typing leaves the message or the page it was going to.
        private func takeOver(_ keys: RequestKeys) {
            if focus(keys) != .request {
                window?.makeFirstResponder(nil)
            }
            keys.onOutcome(.takeOver)
        }

        private func focus(_ keys: RequestKeys) -> AnswerKeys.Focus {
            switch window?.firstResponder {
            case let text as NSTextView where text.isEditable: keys.isDraftFocused ? .draft : .elsewhere
            case is WKWebView: .elsewhere
            default: .request
            }
        }
    }
}

extension AnswerKeys.Key {
    init?(_ code: UInt16) {
        switch code {
        case 36, 76: self = .enter
        case 53: self = .escape
        case 48: self = .tab
        default: return nil
        }
    }
}

/// Puts the caret after the last word of the field being edited each time `count` goes up: a field that gets the
/// keyboard back selects all its text, and the next key would erase it.
struct CaretAtEnd: NSViewRepresentable {
    let count: Int

    func makeCoordinator() -> Coordinator {
        Coordinator(count: count)
    }

    func makeNSView(context: Context) -> NSView {
        NSView()
    }

    func updateNSView(_ view: NSView, context: Context) {
        guard context.coordinator.count != count else {
            return
        }
        context.coordinator.count = count
        Task { [weak view] in
            // The field gets the keyboard a little after it is asked to.
            for _ in 0..<20 {
                if let editor = view?.window?.firstResponder as? NSTextView, editor.isEditable {
                    editor.setSelectedRange(NSRange(location: (editor.string as NSString).length, length: 0))
                    return
                }
                try? await Task.sleep(for: .milliseconds(20))
            }
        }
    }

    final class Coordinator {
        var count: Int

        init(count: Int) {
            self.count = count
        }
    }
}
