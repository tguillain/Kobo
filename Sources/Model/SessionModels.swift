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
    /// The file a tool wrote.
    var filePath: String? = nil
    /// The shell command, in full, of a Bash use.
    var command: String? = nil
}

struct SessionSummary: Identifiable, Hashable, Sendable {
    let id: String
    let fileURL: URL
    let projectPath: String
    var title: String
    let lastActivity: Date
    let lastTurn: LastTurn
    let entrypoint: String?
    let gitBranch: String?
    let lastAssistantText: String?
    let lastTool: ToolUse?
    /// The model of Claude's last answer, like claude-opus-5-5.
    var model: String? = nil
    /// Claude's last message in full (trimmed to a few paragraphs), used as the session's entry in the project journal.
    var lastReply: String? = nil
    /// Files the session wrote, most recent last.
    var changedFiles: [String] = []
    /// The box Claude left at the end of its last turn, as long as nobody has answered since.
    var nextStep: NextStep? = nil

    private static let worktreeMarker = "/.claude/worktrees/"

    /// The repository a session belongs to, even when it runs in one of the worktrees Claude Code creates inside it.
    var repositoryPath: String {
        guard let range = projectPath.range(of: Self.worktreeMarker) else {
            return projectPath
        }
        return String(projectPath[..<range.lowerBound])
    }

    /// The name of the worktree the session runs in, if any.
    var worktreeName: String? {
        guard let range = projectPath.range(of: Self.worktreeMarker) else {
            return nil
        }
        return projectPath[range.upperBound...].split(separator: "/").first.map(String.init)
    }

    private static let workingWindow: TimeInterval = 90
    private static let waitingWindow: TimeInterval = 20 * 60

    var projectName: String {
        URL(fileURLWithPath: repositoryPath).lastPathComponent
    }

    /// Where the session works, said under its title: « Atlas, branche main », « Atlas, copie de travail import-gpx ».
    func place(worktree: String? = nil) -> String {
        if let worktree = worktreeName ?? worktree {
            return "\(projectName), copie de travail \(worktree)"
        }
        guard let gitBranch, gitBranch != "HEAD" else {
            return projectName
        }
        return "\(projectName), branche \(gitBranch)"
    }

    /// What a working session is busy with: « Concentré sur ProfileView.swift », « Lance les tests ».
    var focus: String {
        guard let tool = lastTool else {
            return "Travaille…"
        }
        if let path = tool.filePath {
            return "Concentré sur \(URL(fileURLWithPath: path).lastPathComponent)"
        }
        if let phrase = ToolPhrase.present(tool) {
            return phrase
        }
        return tool.detail.map { "\(tool.name), \($0)" } ?? "Utilise \(tool.name)"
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

/// The box Claude leaves at the end of a turn: what is now true, and the decision that waits on the user with replies to pick from.
struct NextStep: Sendable, Hashable {
    let recap: String
    let question: String?
    /// Answers the user can send back as is, the recommended one first.
    let choices: [String]
}

enum ChatItemKind: Sendable {
    case user(text: String, images: [Data])
    case assistant(text: String)
    case tools([ToolUse])
    case nextStep(NextStep)
}

struct ChatItem: Identifiable, Sendable {
    let id: Int
    let kind: ChatItemKind
    /// When the line was written, if the file says.
    var date: Date? = nil
}
