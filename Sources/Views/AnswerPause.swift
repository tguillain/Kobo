import AppKit
import Permissions
import SwiftUI

/// What is being pressed right now, on the Mac and in the events Kōbō receives.
@MainActor
final class PressedInputs {
    static let shared = PressedInputs()

    private var keys = HeldKeys()
    private var monitor: Any?

    private init() {
        monitor = NSEvent.addLocalMonitorForEvents(matching: [.keyDown, .keyUp]) { [weak self] event in
            self?.hear(event)
            return event
        }
    }

    /// Also told by the monitors that keep an event for themselves.
    func hear(_ event: NSEvent) {
        if event.type == .keyDown {
            keys.press(event.keyCode, at: .now)
        } else {
            keys.release(event.keyCode)
        }
    }

    var isPressing: Bool {
        NSEvent.pressedMouseButtons != 0 || keys.isHolding(at: .now) || Self.isKeyDown
    }

    /// The first click of a double-click was meant for what it was made on: a page it closed, a card it moved. The second
    /// one answers nothing.
    static var isClickingAgain: Bool {
        guard let event = NSApp.currentEvent, [.leftMouseDown, .leftMouseUp].contains(event.type) else {
            return false
        }
        return event.clickCount > 1
    }

    /// Any key but the modifiers, Caps Lock among them (54 to 63).
    private static var isKeyDown: Bool {
        (0..<128).contains { key in
            !(54...63).contains(key) && CGEventSource.keyState(.combinedSessionState, key: CGKeyCode(key))
        }
    }
}

extension View {
    /// Sets `isOver` a moment after `trigger` was first shown, once nothing is pressed (`AnswerGate`): a double-click or
    /// a held key meant for what was there before must not answer what took its place.
    func answerPause(for trigger: some Hashable, isOver: Binding<Bool>) -> some View {
        task(id: AnyHashable(trigger)) {
            isOver.wrappedValue = false
            var gate = AnswerGate(shownAt: .now)
            while !gate.isOpen {
                try? await Task.sleep(for: .milliseconds(50))
                if Task.isCancelled {
                    return
                }
                gate.update(now: .now, isPressing: PressedInputs.shared.isPressing)
            }
            isOver.wrappedValue = true
        }
    }

    /// Buttons that don't answer yet: a little quieter, not as faded as those that can't be used.
    func paused(_ isPaused: Bool) -> some View {
        disabled(isPaused)
            .environment(\.isPaused, isPaused)
            .animation(.easeOut(duration: 0.15), value: isPaused)
    }
}

extension EnvironmentValues {
    @Entry var isPaused = false
}

/// The buttons that answer something, held back for a moment each time `trigger` changes.
struct PausedAnswers<Trigger: Hashable, Content: View>: View {
    let trigger: Trigger
    let content: Content
    @State private var isOver = false

    init(for trigger: Trigger, @ViewBuilder content: () -> Content) {
        self.trigger = trigger
        self.content = content()
    }

    var body: some View {
        content
            .paused(!isOver)
            .answerPause(for: trigger, isOver: $isOver)
    }
}
