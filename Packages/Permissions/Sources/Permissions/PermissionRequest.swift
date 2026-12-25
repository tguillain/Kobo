import Foundation

/// A tool Claude asks to use, waiting for the user's answer: what is shown of it, and what goes back with the answer.
public struct PermissionRequest: Identifiable, @unchecked Sendable {
    public let id: String
    /// The tool's real name (`Bash`, `mcp__mail__send_message`), shown with every request.
    public let toolName: String
    /// What Claude wants to do, in words: « Lancer les tests du cache », « Modifier MapView.swift ». For a command they are
    /// Claude's own words, so they never stand alone: the tool and its arguments are always beside them.
    public let title: String
    /// Everything the user is asked to accept, unprinted characters made visible.
    public let details: [PermissionDetail]
    /// Too long to lay out in one go: it is then drawn as it is scrolled through.
    public let isLarge: Bool
    /// The arguments as they came, sent back unchanged with an approval.
    public let input: [String: Any]
    /// The rules Claude Code proposes to keep, sent back as they came by « Toujours autoriser ».
    public let suggestions: [Any]
    /// Claude Code asks that no single key approves this request.
    public let refusesQuickApproval: Bool
    /// A workflow step waiting for the user's go-ahead rather than a tool to allow.
    public let isValidation: Bool

    /// Words of Claude's longer than this would push the command away: they are listed with the arguments instead.
    private static let longestTitle = 120

    /// `request` is the body of a `can_use_tool` control request; `validationTool`, the name of the tool a workflow
    /// validation comes through.
    public init(id: String, request: [String: Any], validationTool: String) {
        let rawName = (request["tool_name"] as? String) ?? ""
        let displayName = (request["display_name"] as? String) ?? (rawName.isEmpty ? "Outil" : rawName)
        let input = (request["input"] as? [String: Any]) ?? [:]
        let commandWords = rawName == "Bash" ? Self.short(input["description"] as? String) : nil

        self.id = id
        toolName = VisibleText.escaping(rawName.isEmpty ? displayName : rawName, as: .name)
        title = rawName == validationTool ? "Valider cette étape" : commandWords
            ?? Self.title(toolName: rawName, displayName: displayName, input: input, words: Self.short(request["description"] as? String))
        details = PermissionDetail.list(toolName: rawName, input: input, known: commandWords == nil ? [] : ["description"])
        isLarge = Self.isTooLargeToLayOutAtOnce(details)
        self.input = input
        refusesQuickApproval = request["default_to_no"] as? Bool == true
        suggestions = request["suppress_always_allow_rule"] as? Bool == true ? [] : (request["permission_suggestions"] as? [Any]) ?? []
        isValidation = rawName == validationTool
    }

    private static func title(toolName: String, displayName: String, input: [String: Any], words: String?) -> String {
        func file(_ key: String = "file_path") -> String? {
            (input[key] as? String).flatMap { path in
                short(URL(fileURLWithPath: path).lastPathComponent)
            }
        }
        switch toolName {
        case "Bash":
            return words ?? "Lancer une commande"
        case "Write":
            return file().map { "Écrire \($0)" } ?? "Écrire un fichier"
        case "Edit", "MultiEdit":
            return file().map { "Modifier \($0)" } ?? "Modifier un fichier"
        case "NotebookEdit":
            return file("notebook_path").map { "Modifier \($0)" } ?? "Modifier un notebook"
        case "Read":
            return file().map { "Lire \($0)" } ?? "Lire un fichier"
        case "WebFetch":
            return (input["url"] as? String).flatMap { short(URL(string: $0)?.host()) }.map { "Ouvrir \($0)" } ?? "Ouvrir une page web"
        case "WebSearch":
            return short(input["query"] as? String).map { "Chercher « \($0) » sur le web" } ?? "Chercher sur le web"
        default:
            return words ?? short(displayName).map { "Utiliser « \($0) »" } ?? "Utiliser un outil"
        }
    }

    /// Words fit for a title, their unprinted characters visible; nil when they are missing or too long.
    private static func short(_ words: String?) -> String? {
        guard let words = words?.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n")), !words.isEmpty else {
            return nil
        }
        let visible = VisibleText.escaping(words, as: .name)
        return visible.count <= longestTitle ? visible : nil
    }

    private static func isTooLargeToLayOutAtOnce(_ details: [PermissionDetail]) -> Bool {
        var length = 0
        var lines = 0
        for detail in details {
            length += detail.value.utf8.count
            lines += 1 + detail.value.utf8.count { $0 == UInt8(ascii: "\n") }
        }
        return length > 6000 || lines > 120
    }

    /// What there is to validate, for a workflow step.
    public var validationSummary: String {
        VisibleText.escaping((input["summary"] as? String) ?? "", as: .fileContent)
    }

    /// The whole request on a few lines, when it is short enough for a notification to show all of it.
    public var brief: String? {
        guard !isLarge else {
            return nil
        }
        let text = details.map(\.text).joined(separator: "\n")
        return text.count <= 120 && !text.contains("\n") ? text : nil
    }

    /// What is said of the requests behind the first one.
    public static func queue(_ count: Int) -> String? {
        switch count {
        case ...0: nil
        case 1: "une autre demande suit"
        default: "\(count) autres demandes suivent"
        }
    }
}
