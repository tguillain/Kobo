import CoreGraphics
import Foundation
import Testing
@testable import Permissions

private let start = Date(timeIntervalSinceReferenceDate: 0)

struct AnswerGateTests {
    @Test func opensAfterAMomentOnceNothingIsPressed() {
        var gate = AnswerGate(shownAt: start)
        gate.update(now: start.addingTimeInterval(0.35), isPressing: false)
        #expect(!gate.isOpen)
        gate.update(now: start.addingTimeInterval(3), isPressing: true)
        #expect(!gate.isOpen)
        gate.update(now: start.addingTimeInterval(3.05), isPressing: false)
        #expect(gate.isOpen)
        gate.update(now: start.addingTimeInterval(3.1), isPressing: true)
        #expect(gate.isOpen)
    }

    @Test func forgetsAKeyWhoseReleaseWasNeverHeard() {
        var keys = HeldKeys()
        keys.press(36, at: start)
        #expect(keys.isHolding(at: start.addingTimeInterval(0.5)))
        keys.press(36, at: start.addingTimeInterval(1.9))
        #expect(keys.isHolding(at: start.addingTimeInterval(3)))
        #expect(!keys.isHolding(at: start.addingTimeInterval(4)))
        keys.press(36, at: start.addingTimeInterval(5))
        keys.release(36)
        #expect(!keys.isHolding(at: start.addingTimeInterval(5)))
    }
}

struct AnswerKeysTests {
    private func outcome(_ key: AnswerKeys.Key, isRepeat: Bool = false, focus: AnswerKeys.Focus = .request, isArmed: Bool = true, isOpen: Bool = true, refuses: Bool = false) -> AnswerKeys.Outcome {
        AnswerKeys.outcome(of: key, isRepeat: isRepeat, focus: focus, isArmed: isArmed, isOpen: isOpen, refusesQuickApproval: refuses)
    }

    @Test func answersWhenNothingIsBeingWritten() {
        #expect(outcome(.enter) == .allow)
        #expect(outcome(.escape) == .deny)
        #expect(outcome(.tab) == .pass)
    }

    @Test func ignoresAHeldKeyAndARequestJustShown() {
        #expect(outcome(.enter, isRepeat: true) == .ignore)
        #expect(outcome(.escape, isRepeat: true) == .ignore)
        #expect(outcome(.enter, isOpen: false) == .ignore)
        #expect(outcome(.escape, isOpen: false) == .ignore)
    }

    @Test func leavesTheMessageItsKeysUntilTabOrAClick() {
        #expect(outcome(.enter, focus: .draft, isArmed: false) == .ignore)
        #expect(outcome(.enter, focus: .draft, isArmed: true) == .ignore)
        #expect(outcome(.escape, focus: .draft, isArmed: false) == .pass)
        #expect(outcome(.tab, focus: .draft, isArmed: false) == .takeOver)
        #expect(outcome(.enter, isArmed: false) == .ignore)
        #expect(outcome(.escape, isArmed: false) == .ignore)
        #expect(outcome(.tab, isArmed: false) == .takeOver)
    }

    @Test func leavesOtherFieldsAlone() {
        for key in [AnswerKeys.Key.enter, .escape, .tab] {
            #expect(outcome(key, focus: .elsewhere) == .pass)
        }
    }

    @Test func neverApprovesWithOneKeyWhenClaudeCodeForbidsIt() {
        #expect(outcome(.enter, refuses: true) == .ignore)
        #expect(outcome(.escape, refuses: true) == .deny)
    }

    @Test func knowsWhenTheUserIsWriting() {
        #expect(AnswerKeys.isWriting(hasDraft: true, lastTyped: nil, now: start))
        #expect(AnswerKeys.isWriting(hasDraft: false, lastTyped: start, now: start.addingTimeInterval(1)))
        #expect(!AnswerKeys.isWriting(hasDraft: false, lastTyped: start, now: start.addingTimeInterval(4)))
        #expect(!AnswerKeys.isWriting(hasDraft: false, lastTyped: nil, now: start))
    }
}

struct RequestVisibilityTests {
    private let area = CGRect(x: 0, y: 0, width: 1000, height: 800)

    @Test func needsTheWholeRequestInViewAndLargeEnough() {
        let frame = CGRect(x: 100, y: 100, width: 280, height: 90)
        #expect(RequestVisibility.isReadable(frame, within: area, scale: 1))
        #expect(!RequestVisibility.isReadable(frame.offsetBy(dx: 0, dy: -120), within: area, scale: 1))
        #expect(!RequestVisibility.isReadable(frame, within: area, scale: 0.5))
        #expect(!RequestVisibility.isReadable(.zero, within: area, scale: 1))
    }
}
