import Foundation

/// What the keys do while a request waits in a session's window. Return and Escape answer it, unless the user was writing:
/// they then keep going to the message until the request is clicked or reached with Tab.
public enum AnswerKeys {
    public enum Key: Sendable {
        case enter
        case escape
        case tab
    }

    /// Where the typing goes.
    public enum Focus: Sendable {
        /// Nowhere in particular: the request has the keyboard.
        case request
        /// The message being written under the request.
        case draft
        /// Another field or a web page.
        case elsewhere
    }

    public enum Outcome: Sendable, Equatable {
        case allow
        case deny
        /// The request takes the keyboard from the message.
        case takeOver
        /// The key does nothing at all.
        case ignore
        /// The key goes where it was going.
        case pass
    }

    /// `isArmed`: the keys answer, because nothing was being written or since the user turned to the request.
    /// `isOpen`: the request has been there long enough (`AnswerGate`).
    public static func outcome(of key: Key, isRepeat: Bool, focus: Focus, isArmed: Bool, isOpen: Bool, refusesQuickApproval: Bool = false) -> Outcome {
        switch focus {
        case .elsewhere:
            return .pass
        case .draft:
            // Claude is waiting, so Return can't send the message: left to the field, it would select all of it.
            return key == .escape ? .pass : key == .enter || isRepeat ? .ignore : .takeOver
        case .request:
            break
        }
        switch key {
        case .tab:
            return isArmed ? .pass : isRepeat ? .ignore : .takeOver
        case .enter, .escape:
            guard !isRepeat, isArmed, isOpen else {
                return .ignore
            }
            if key == .escape {
                return .deny
            }
            return refusesQuickApproval ? .ignore : .allow
        }
    }

    private static let recentTyping: TimeInterval = 3

    /// Whether a request finds the user writing: a message is started, or was typed a moment ago.
    public static func isWriting(hasDraft: Bool, lastTyped: Date?, now: Date) -> Bool {
        hasDraft || lastTyped.map { now.timeIntervalSince($0) < recentTyping } == true
    }
}
