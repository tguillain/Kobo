import Foundation

/// One meaningful line of a Claude Code session file (`~/.claude/projects/<dossier>/<id>.jsonl`).
/// Every other line type (api requests, snapshots, attachments…) is ignored.
enum TranscriptEntry {
    case title(String)
    case user(UserLine)
    case assistant(AssistantLine)

    struct UserLine {
        let text: String?
        let imageCount: Int
        /// The pictures sent with the message, base64 as the file keeps them.
        var images: [String] = []
        let isToolResult: Bool
        let cwd: String?
        let entrypoint: String?
        let gitBranch: String?
        let timestamp: Date?
    }

    struct AssistantLine {
        let texts: [String]
        let tools: [ToolUse]
        var nextStep: NextStep? = nil
        let stopReason: String?
        let timestamp: Date?
        /// The model that wrote the line, like claude-opus-5-5.
        var model: String? = nil
    }

    private static let needles: [Data] = [
        Data(#""type":"user""#.utf8),
        Data(#""type":"assistant""#.utf8),
        Data(#""type":"custom-title""#.utf8),
    ]

    private static let timestampStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    static func parse(line: Data) -> TranscriptEntry? {
        guard needles.contains(where: { line.range(of: $0) != nil }) else {
            return nil
        }
        guard
            let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
            let type = object["type"] as? String
        else {
            return nil
        }
        if object["isSidechain"] as? Bool == true {
            return nil
        }
        switch type {
        case "custom-title":
            guard let title = object["customTitle"] as? String, !title.isEmpty else {
                return nil
            }
            return .title(title)
        case "user":
            if object["isMeta"] as? Bool == true {
                return nil
            }
            return .user(parseUser(object))
        case "assistant":
            return .assistant(parseAssistant(object))
        default:
            return nil
        }
    }

    private static func parseUser(_ object: [String: Any]) -> UserLine {
        let message = object["message"] as? [String: Any]
        var texts: [String] = []
        var imageCount = 0
        var images: [String] = []
        var isToolResult = false

        if let content = message?["content"] as? String {
            texts.append(content)
        } else if let blocks = message?["content"] as? [[String: Any]] {
            for block in blocks {
                switch block["type"] as? String {
                case "text":
                    if let text = block["text"] as? String {
                        texts.append(text)
                    }
                case "image":
                    imageCount += 1
                    if let data = (block["source"] as? [String: Any])?["data"] as? String {
                        images.append(data)
                    }
                case "tool_result":
                    isToolResult = true
                default:
                    break
                }
            }
        }

        let visibleTexts = texts.map(commandText).filter { !isMachineText($0) }
        let joined = visibleTexts.joined(separator: "\n\n").trimmingCharacters(in: .whitespacesAndNewlines)

        return UserLine(
            text: joined.isEmpty ? nil : joined,
            imageCount: imageCount,
            images: images,
            isToolResult: isToolResult,
            cwd: object["cwd"] as? String,
            entrypoint: object["entrypoint"] as? String,
            gitBranch: object["gitBranch"] as? String,
            timestamp: date(from: object["timestamp"])
        )
    }

    private static func parseAssistant(_ object: [String: Any]) -> AssistantLine {
        let message = object["message"] as? [String: Any]
        var texts: [String] = []
        var tools: [ToolUse] = []
        var nextStep: NextStep?

        for block in message?["content"] as? [[String: Any]] ?? [] {
            switch block["type"] as? String {
            case "text":
                if let text = block["text"] as? String,
                   !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                    texts.append(text)
                }
            case "tool_use":
                let name = block["name"] as? String ?? "Outil"
                let input = block["input"] as? [String: Any]
                if let step = Self.nextStep(tool: name, input: input) {
                    nextStep = step
                    continue
                }
                // Loading the box's tool is plumbing, not work worth a chip.
                if name == "ToolSearch", let query = input?["query"] as? String,
                   query.contains("propose_next_step") || query.contains("wrap_up") {
                    continue
                }
                let writesFile = ["Write", "Edit", "MultiEdit", GPTDesigner.fullToolName].contains(name)
                tools.append(ToolUse(
                    name: displayName(forTool: name),
                    detail: toolDetail(input),
                    filePath: writesFile ? input?["file_path"] as? String : nil
                ))
            default:
                break
            }
        }

        return AssistantLine(
            texts: texts,
            tools: tools,
            nextStep: nextStep,
            stopReason: message?["stop_reason"] as? String,
            timestamp: date(from: object["timestamp"]),
            model: (message?["model"] as? String).flatMap { $0.hasPrefix("claude-") ? $0 : nil }
        )
    }

    /// Kōbō's own « prochaine étape » tool, and the box Claude Desktop sessions leave with theirs.
    static let nextStepTools: Set<String> = ["mcp__kobo__propose_next_step", "mcp__ccd_turn__wrap_up"]

    private static func nextStep(tool name: String, input: [String: Any]?) -> NextStep? {
        guard nextStepTools.contains(name), let input,
              let recap = (input["recap"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !recap.isEmpty else {
            return nil
        }
        let question = ((input["question"] ?? input["ask"]) as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
        var choices = input["choices"] as? [String] ?? []
        if choices.isEmpty, let actions = input["actions"] as? [[String: Any]] {
            // Claude Desktop buttons that run an app action (commit, PR…) have no meaning here: keep the replies.
            choices = actions.filter { $0["action"] == nil }.compactMap { $0["label"] as? String }
        }
        return NextStep(recap: recap, question: question?.isEmpty == true ? nil : question, choices: Array(choices.prefix(3)))
    }

    /// A slash command as Claude Code records it (`<command-name>/hello</command-name><command-args>…`),
    /// written back the way it was typed: « /hello … ».
    private static func commandText(_ text: String) -> String {
        guard let name = tag("command-name", in: text) else {
            return text
        }
        let arguments = tag("command-args", in: text) ?? ""
        return arguments.isEmpty ? name : "\(name) \(arguments)"
    }

    private static func tag(_ name: String, in text: String) -> String? {
        guard let start = text.range(of: "<\(name)>"),
              let end = text.range(of: "</\(name)>", range: start.upperBound..<text.endIndex) else {
            return nil
        }
        let value = text[start.upperBound..<end.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty ? nil : value
    }

    /// Text injected by the harness rather than typed by a person.
    private static func isMachineText(_ text: String) -> Bool {
        text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("<")
    }

    private static func displayName(forTool name: String) -> String {
        if name == GPTDesigner.fullToolName {
            return GPTDesigner.displayName
        }
        if name.hasPrefix("mcp__") {
            return name.split(separator: "__").last.map(String.init) ?? name
        }
        return name
    }

    private static func toolDetail(_ input: Any?) -> String? {
        guard let input = input as? [String: Any] else {
            return nil
        }
        let candidates: [String?] = [
            input["description"] as? String,
            (input["file_path"] as? String).map { URL(fileURLWithPath: $0).lastPathComponent },
            input["command"] as? String,
            input["pattern"] as? String,
            input["query"] as? String,
        ]
        guard let detail = candidates.compactMap({ $0 }).first(where: { !$0.isEmpty }) else {
            return nil
        }
        let singleLine = detail.replacingOccurrences(of: "\n", with: " ")
        return singleLine.count > 80 ? String(singleLine.prefix(79)) + "…" : singleLine
    }

    private static func date(from value: Any?) -> Date? {
        guard let string = value as? String else {
            return nil
        }
        return try? timestampStyle.parse(string)
    }
}
