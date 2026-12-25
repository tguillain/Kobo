import Foundation

/// Keeps a request that has just appeared from taking a click or a key meant for the one before it:
/// it can be answered after a short moment, once nothing is being pressed.
public struct AnswerGate: Sendable, Equatable {
    public static let delay: TimeInterval = 0.7

    private let shownAt: Date
    public private(set) var isOpen = false

    public init(shownAt: Date) {
        self.shownAt = shownAt
    }

    /// Once open, it stays open: a press that starts on a live button must reach it.
    public mutating func update(now: Date, isPressing: Bool) {
        if !isPressing, now.timeIntervalSince(shownAt) >= Self.delay {
            isOpen = true
        }
    }
}

/// The keys being held down, from the events the app receives. A key released in another app is never heard of again:
/// it counts for as long as the slowest repetition would take to tell it is still down.
public struct HeldKeys: Sendable {
    private static let silence: TimeInterval = 2
    private var lastHeard: [UInt16: Date] = [:]

    public init() {}

    public mutating func press(_ key: UInt16, at date: Date) {
        lastHeard[key] = date
    }

    public mutating func release(_ key: UInt16) {
        lastHeard[key] = nil
    }

    public func isHolding(at date: Date) -> Bool {
        lastHeard.values.contains { date.timeIntervalSince($0) < Self.silence }
    }
}
