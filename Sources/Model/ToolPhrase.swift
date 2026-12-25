import Foundation

/// What Claude's tools did between two messages, said in one line: « A écrit 2 fichiers, modifié MapView.swift et lancé les tests ».
enum ToolPhrase {
    static func summary(of tools: [ToolUse]) -> String {
        var order: [Action] = []
        var grouped: [Action: [ToolUse]] = [:]
        for tool in tools {
            let action = Action(tool)
            if grouped[action] == nil {
                order.append(action)
            }
            grouped[action, default: []].append(tool)
        }
        // A file written then touched up is one thing done, not two.
        let written = Set((grouped[.write] ?? []).compactMap(target))
        if let edits = grouped[.edit] {
            let others = edits.filter { edit in target(edit).map { !written.contains($0) } ?? true }
            grouped[.edit] = others
            if others.isEmpty {
                order.removeAll { $0 == .edit }
            }
        }
        let parts = order.map { $0.phrase(for: grouped[$0] ?? []) }
        guard let last = parts.last else {
            return "A travaillé"
        }
        guard parts.count > 1 else {
            return "A \(last)"
        }
        return "A \(parts.dropLast().joined(separator: ", ")) et \(last)"
    }

    /// What a tool in progress is doing, for the card of a working session; nil when there is nothing better than its name.
    static func present(_ tool: ToolUse) -> String? {
        switch Action(tool) {
        case .read: tool.detail.map { "Lit \($0)" }
        case .search: tool.detail.map { "Cherche \($0)" }
        case .test: "Lance les tests"
        case .build: "Compile"
        case .commit: "Prépare un commit"
        case .command: tool.detail
        case .web: "Cherche sur le web"
        case .agent: "Travaille avec un sous-agent"
        case .plan: "Fait son plan"
        case .write, .edit, .other: nil
        }
    }

    /// The name of the file a tool worked on.
    private static func target(_ tool: ToolUse) -> String? {
        tool.filePath.map { URL(fileURLWithPath: $0).lastPathComponent } ?? tool.detail
    }

    private enum Action: Hashable {
        case read
        case search
        case write
        case edit
        case test
        case build
        case commit
        case command
        case web
        case agent
        case plan
        case other(String)

        init(_ tool: ToolUse) {
            switch tool.name {
            case "Read", "NotebookRead": self = .read
            case "Grep", "Glob", "LS": self = .search
            case "Write": self = .write
            case "Edit", "MultiEdit", "NotebookEdit": self = .edit
            case "Bash": self = Self.command(tool.command ?? tool.detail ?? "")
            case "WebFetch", "WebSearch": self = .web
            case "Task", "Agent": self = .agent
            case "TodoWrite", "TaskCreate", "TaskUpdate", "EnterPlanMode", "ExitPlanMode": self = .plan
            default: self = .other(tool.name)
            }
        }

        private static let testCommands = [
            "swift test", "npm test", "npm run test", "pnpm test", "yarn test", "cargo test", "go test", "pytest",
            "phpunit", "artisan test", "flutter test", "vitest", "jest", "xcodebuild test",
        ]
        private static let buildCommands = [
            "swift build", "npm run build", "pnpm build", "yarn build", "cargo build", "go build", "xcodebuild", "flutter build", "make",
        ]

        private static func command(_ text: String) -> Action {
            if testCommands.contains(where: text.contains) || text.contains("xcodebuild") && text.contains(" test") {
                return .test
            }
            if text.contains("git commit") {
                return .commit
            }
            let first = text.split(separator: " ").first.map(String.init)
            if buildCommands.contains(where: { $0.contains(" ") ? text.contains($0) : first == $0 }) {
                return .build
            }
            return .command
        }

        func phrase(for tools: [ToolUse]) -> String {
            var names: [String] = []
            for name in tools.compactMap(ToolPhrase.target) where !names.contains(name) {
                names.append(name)
            }
            let one = names.count == 1 ? names[0] : nil
            let count = max(names.count, 1)
            switch self {
            case .read: return one.map { "lu \($0)" } ?? "lu \(count) fichiers"
            case .search: return one.map { "cherché \($0) dans le projet" } ?? "fait \(count) recherches"
            case .write: return one.map { "écrit \($0)" } ?? "écrit \(count) fichiers"
            case .edit: return one.map { "modifié \($0)" } ?? "modifié \(count) fichiers"
            case .test: return "lancé les tests"
            case .build: return "compilé"
            case .commit: return "commité"
            case .command: return tools.count == 1 ? "lancé une commande" : "lancé \(tools.count) commandes"
            case .web: return "cherché sur le web"
            case .agent: return tools.count == 1 ? "lancé un sous-agent" : "lancé \(tools.count) sous-agents"
            case .plan: return "tenu son plan à jour"
            case .other(let name): return "utilisé \(name)"
            }
        }
    }
}
