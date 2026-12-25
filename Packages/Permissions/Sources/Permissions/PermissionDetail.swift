import Foundation

/// One part of what a tool is asked to do. The label says what the value is, and is drawn apart from it
/// so that no value can pass for another argument.
public struct PermissionDetail: Sendable, Equatable {
    public let label: String?
    public let value: String
    /// A label that stands alone, such as the one that opens each edit of a MultiEdit.
    public private(set) var isHeading = false

    init(_ label: String?, _ value: String, isFileContent: Bool = false) {
        var label = label.map { VisibleText.escaping($0, as: .name) }
        var value = value
        // Said once rather than on every line, and only when every line ends that way.
        if isFileContent, Self.endsEveryLineWithCRLF(value) {
            value = value.replacingOccurrences(of: "\r\n", with: "\n")
            label = label.map { "\($0) (fins de ligne CRLF)" }
        }
        self.label = label
        self.value = VisibleText.escaping(value, as: isFileContent ? .fileContent : .command)
    }

    private static func heading(_ title: String) -> PermissionDetail {
        var detail = PermissionDetail(title, "")
        detail.isHeading = true
        return detail
    }

    private static func endsEveryLineWithCRLF(_ text: String) -> Bool {
        var previous: Unicode.Scalar?
        var hasLineEnd = false
        for scalar in text.unicodeScalars {
            if scalar == "\n" {
                guard previous == "\r" else {
                    return false
                }
                hasLineEnd = true
            }
            previous = scalar
        }
        return hasLineEnd
    }

    /// What is written before the value: « Fichier : », or « Contenu : » on a line of its own above a text.
    public var prefix: String {
        guard let label else {
            return ""
        }
        return isHeading ? label : label + (value.contains("\n") ? " :\n" : " : ")
    }

    var text: String {
        prefix + value
    }

    // MARK: Arguments

    /// Every argument of the tool: nothing is left out, unknown ones included, except those in `known`
    /// that are already told another way.
    static func list(toolName: String, input: [String: Any], known: Set<String> = []) -> [PermissionDetail] {
        var input = input.filter { !known.contains($0.key) }
        var details: [PermissionDetail] = []

        func take(_ key: String, as label: String?, isFileContent: Bool = false) {
            guard let value = input.removeValue(forKey: key) else {
                return
            }
            details.append(PermissionDetail(label, describe(value), isFileContent: isFileContent))
        }

        /// A switch that widens what the call does, said in words with its real name.
        func takeSwitch(_ key: String, as label: String) {
            guard let value = input[key], isBoolean(value) else {
                return
            }
            input.removeValue(forKey: key)
            if value as? Bool == true {
                details.append(PermissionDetail(label, "oui (\(key))"))
            }
        }

        switch toolName {
        case "Bash":
            if let command = input["command"] as? String {
                input.removeValue(forKey: "command")
                // Only plain blanks: a wider set would drop zero-width spaces without a word.
                details.append(PermissionDetail(nil, describe(command.trimmingCharacters(in: CharacterSet(charactersIn: " \t\n")))))
            }
            takeSwitch("dangerouslyDisableSandbox", as: "Hors du bac à sable")
            takeSwitch("run_in_background", as: "Continue en arrière-plan")
            if let timeout = input["timeout"] as? NSNumber, !isBoolean(timeout) {
                input.removeValue(forKey: "timeout")
                details.append(PermissionDetail("Délai maximal", "\(timeout) ms"))
            }
        case "Edit":
            take("file_path", as: "Fichier")
            take("old_string", as: "Ancien texte", isFileContent: true)
            take("new_string", as: "Nouveau texte", isFileContent: true)
            takeSwitch("replace_all", as: "Remplace partout dans le fichier")
        case "MultiEdit":
            take("file_path", as: "Fichier")
            if let edits = input["edits"] as? [[String: Any]] {
                input.removeValue(forKey: "edits")
                for (index, edit) in edits.enumerated() {
                    details.append(.heading("Modification \(index + 1) sur \(edits.count)"))
                    details += list(toolName: "Edit", input: edit)
                }
            }
        case "Write":
            take("file_path", as: "Fichier")
            take("content", as: "Contenu", isFileContent: true)
        case "NotebookEdit":
            take("notebook_path", as: "Notebook")
            take("new_source", as: "Nouveau contenu", isFileContent: true)
        case "Read":
            take("file_path", as: "Fichier")
        case "WebFetch":
            take("url", as: "Adresse")
            take("prompt", as: "Consigne", isFileContent: true)
        case "WebSearch":
            take("query", as: "Recherche")
        default:
            break
        }
        for key in input.keys.sorted() {
            take(key, as: key)
        }
        return details
    }

    private static func isBoolean(_ value: Any) -> Bool {
        (value as? NSNumber).map { CFGetTypeID($0) == CFBooleanGetTypeID() } ?? false
    }

    static func describe(_ value: Any) -> String {
        if let string = value as? String {
            return string.isEmpty ? "(vide)" : string
        }
        if isBoolean(value) {
            return value as? Bool == true ? "true" : "false"
        }
        let options: JSONSerialization.WritingOptions = [.fragmentsAllowed, .sortedKeys, .withoutEscapingSlashes]
        guard let data = try? JSONSerialization.data(withJSONObject: value, options: options) else {
            return String(describing: value)
        }
        return String(decoding: data, as: UTF8.self)
    }
}
