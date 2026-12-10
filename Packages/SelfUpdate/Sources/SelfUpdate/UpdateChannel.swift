import Foundation

public enum InstallOutcome: Sendable, Equatable {
    case restartsItself
    case needsQuit
}

public struct UpdateFailure: Error, Equatable {
    public let message: String

    public init(_ message: String) {
        self.message = message
    }
}

public protocol UpdateChannel: Sendable {
    func latestUpdate() async throws -> AvailableUpdate?
    func install(_ update: AvailableUpdate, logFile: URL) async throws -> InstallOutcome
}

enum ShellQuoting {
    static func quoted(_ value: String) -> String {
        "'" + value.replacingOccurrences(of: "'", with: #"'\''"#) + "'"
    }
}
