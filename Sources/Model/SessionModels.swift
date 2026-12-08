import Foundation

enum SessionState: Sendable, Hashable {
    case waiting
    case working
    case sleeping
}

enum LastTurn: Sendable, Hashable {
    case none
    case userPrompt
    case toolResult
    case assistantToolUse
    case assistantFinished
}

struct ToolUse: Sendable, Hashable {
    let name: String
    let detail: String?
    var filePath: String? = nil
}

struct SessionSummary: Identifiable, Hashable, Sendable {
    let id: String
    let fileURL: URL
    let projectPath: String
    let title: String
    let lastActivity: Date
    let lastTurn: LastTurn
    let entrypoint: String?
    let gitBranch: String?
    let lastAssistantText: String?
    let lastTool: ToolUse?

    private static let workingWindow: TimeInterval = 90
    private static let waitingWindow: TimeInterval = 20 * 60

    var projectName: String {
        URL(fileURLWithPath: projectPath).lastPathComponent
    }

    var isFromClaudeDesktop: Bool {
        entrypoint == "claude-desktop"
    }

    var isScratchWorkspace: Bool {
        projectPath.contains("/Library/Application Support/Claude/")
    }

    func state(at now: Date) -> SessionState {
        let age = now.timeIntervalSince(lastActivity)
        if lastTurn != .assistantFinished, age < Self.workingWindow {
            return .working
        }
        return age < Self.waitingWindow ? .waiting : .sleeping
    }
}

struct ProjectGroup: Identifiable {
    let path: String
    let sessions: [SessionSummary]

    var id: String { path }

    var name: String {
        URL(fileURLWithPath: path).lastPathComponent
    }

    var lastActivity: Date {
        sessions.map(\.lastActivity).max() ?? .distantPast
    }
}

enum ChatItemKind: Sendable {
    case user(text: String, imageCount: Int)
    case assistant(text: String)
    case tools([ToolUse])
}

struct ChatItem: Identifiable, Sendable {
    let id: Int
    let kind: ChatItemKind
}
