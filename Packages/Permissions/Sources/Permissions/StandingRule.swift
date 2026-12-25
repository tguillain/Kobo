import Foundation

/// One thing « Toujours autoriser » changes for good, as it will be written, and where.
public struct StandingRule: Sendable, Hashable {
    public enum Place: Sendable, Hashable {
        case file(String)
        /// Kept by the running session only.
        case session
        case unknown(String)
    }

    /// « Règle », « Dossier accessible »…
    public let kind: String
    /// The rule in Claude Code's own terms: `Bash(swift test:*)`.
    public let text: String
    public let place: Place

    /// Reads the changes Claude Code proposes with a request. One of a kind Kōbō doesn't know is shown as it came.
    /// Local rules are saved at the root of the main checkout, for a session in a worktree too.
    public static func list(suggestions: [Any], repositoryPath: String, home: String) -> [StandingRule] {
        suggestions.flatMap { suggestion -> [StandingRule] in
            guard let change = suggestion as? [String: Any] else {
                return [StandingRule("Changement", PermissionDetail.describe(suggestion), .unknown(""))]
            }
            let place = place(of: change["destination"] as? String, repositoryPath: repositoryPath, home: home)
            switch change["type"] as? String {
            case "addRules", "replaceRules", "removeRules":
                guard let rules = change["rules"] as? [[String: Any]], !rules.isEmpty else {
                    break
                }
                let kind = kind(of: change)
                return rules.map { StandingRule(kind, text(of: $0), place) }
            case "addDirectories", "removeDirectories":
                guard let folders = change["directories"] as? [String], !folders.isEmpty else {
                    break
                }
                let kind = change["type"] as? String == "addDirectories" ? "Dossier accessible" : "Dossier retiré"
                return folders.map { StandingRule(kind, $0, place) }
            case "setMode":
                if let mode = change["mode"] as? String {
                    return [StandingRule("Mode de permission", mode, place)]
                }
            default:
                break
            }
            return [StandingRule("Changement", PermissionDetail.describe(change), place)]
        }
    }

    private init(_ kind: String, _ text: String, _ place: Place) {
        self.kind = kind
        self.text = VisibleText.escaping(text, as: .name)
        self.place = place
    }

    private static func kind(of change: [String: Any]) -> String {
        let behavior = switch change["behavior"] as? String {
        case "allow": "Autorise"
        case "deny": "Refuse"
        case "ask": "Demande toujours pour"
        default: "Règle"
        }
        return switch change["type"] as? String {
        case "removeRules": "\(behavior) (règle retirée)"
        case "replaceRules": "\(behavior) (remplace les règles)"
        default: behavior
        }
    }

    private static func text(of rule: [String: Any]) -> String {
        guard let tool = rule["toolName"] as? String, Set(rule.keys).isSubset(of: ["toolName", "ruleContent"]) else {
            return PermissionDetail.describe(rule)
        }
        return (rule["ruleContent"] as? String).map { "\(tool)(\($0))" } ?? "\(tool) (toutes ses demandes)"
    }

    private static func place(of destination: String?, repositoryPath: String, home: String) -> Place {
        switch destination {
        case "localSettings": .file(repositoryPath + "/.claude/settings.local.json")
        case "projectSettings": .file(repositoryPath + "/.claude/settings.json")
        case "userSettings": .file(home + "/.claude/settings.json")
        case "session", "cliArg": .session
        default: .unknown(destination ?? "")
        }
    }
}
