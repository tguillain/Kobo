import Foundation

/// Watches `~/.claude/projects` and keeps a summary of every session file, reading only what each file gained.
actor SessionScanner {
    private struct TrackedFile {
        var reader: LineReader
        var summary = SummaryAccumulator()
    }

    private let root: URL
    private var files: [URL: TrackedFile] = [:]

    init(root: URL) {
        self.root = root
    }

    func scan() -> [SessionSummary] {
        let fileManager = FileManager.default
        let keys: [URLResourceKey] = [.contentModificationDateKey, .fileSizeKey]
        guard let folders = try? fileManager.contentsOfDirectory(at: root, includingPropertiesForKeys: nil) else {
            return []
        }

        var seen = Set<URL>()
        var summaries: [SessionSummary] = []

        for folder in folders {
            guard let items = try? fileManager.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys) else {
                continue
            }
            for url in items where url.pathExtension == "jsonl" {
                seen.insert(url)
                let values = try? url.resourceValues(forKeys: Set(keys))
                let size = UInt64(values?.fileSize ?? 0)
                let modified = values?.contentModificationDate ?? .distantPast

                var tracked = files[url] ?? TrackedFile(reader: LineReader(url: url))
                if let lines = tracked.reader.readNewLines(fileSize: size) {
                    for line in lines {
                        if let entry = TranscriptEntry.parse(line: line) {
                            tracked.summary.add(entry)
                        }
                    }
                } else {
                    tracked = TrackedFile(reader: LineReader(url: url))
                }
                files[url] = tracked

                let sessionID = url.deletingPathExtension().lastPathComponent
                if let summary = tracked.summary.summary(id: sessionID, fileURL: url, modified: modified) {
                    summaries.append(summary)
                }
            }
        }

        files = files.filter { seen.contains($0.key) }
        return summaries
    }
}

struct SummaryAccumulator: Sendable {
    private var cwd: String?
    private var entrypoint: String?
    private var gitBranch: String?
    private var customTitle: String?
    private var firstPrompt: String?
    private var lastTurn: LastTurn = .none
    private var lastAssistantText: String?
    private var lastTool: ToolUse?
    private var model: String?
    private var changedFiles: [String] = []
    private var nextStep: NextStep?
    private static let replyLimit = 1200
    private static let fileLimit = 8

    mutating func add(_ entry: TranscriptEntry) {
        switch entry {
        case .title(let title):
            customTitle = title
        case .user(let line):
            cwd = line.cwd ?? cwd
            entrypoint = line.entrypoint ?? entrypoint
            gitBranch = line.gitBranch ?? gitBranch
            if line.isToolResult {
                lastTurn = .toolResult
            } else if let text = line.text {
                lastTurn = .userPrompt
                nextStep = nil
                if firstPrompt == nil {
                    firstPrompt = text
                }
            }
        case .assistant(let line):
            model = line.model ?? model
            if let text = line.texts.last {
                lastAssistantText = text
            }
            if let tool = line.tools.last {
                lastTool = tool
            }
            nextStep = line.nextStep ?? nextStep
            for path in line.tools.compactMap(\.filePath) {
                changedFiles.removeAll { $0 == path }
                changedFiles.append(path)
            }
            if changedFiles.count > Self.fileLimit {
                changedFiles.removeFirst(changedFiles.count - Self.fileLimit)
            }
            if line.stopReason == "end_turn" || line.stopReason == "stop_sequence" {
                lastTurn = .assistantFinished
            } else if !line.tools.isEmpty {
                lastTurn = .assistantToolUse
            }
        }
    }

    func summary(id: String, fileURL: URL, modified: Date) -> SessionSummary? {
        guard let cwd else {
            return nil
        }
        return SessionSummary(
            id: id,
            fileURL: fileURL,
            projectPath: cwd,
            title: title,
            lastActivity: modified,
            lastTurn: lastTurn,
            entrypoint: entrypoint,
            gitBranch: gitBranch,
            lastAssistantText: lastAssistantText.map(Self.firstLine),
            lastTool: lastTool,
            model: model,
            lastReply: lastAssistantText.map(Self.reply),
            changedFiles: changedFiles,
            nextStep: nextStep
        )
    }

    private var title: String {
        if let customTitle {
            return customTitle
        }
        if let firstPrompt {
            let line = Self.firstLine(firstPrompt)
            return line.count > 60 ? String(line.prefix(59)) + "…" : line
        }
        return "Session sans titre"
    }

    private static func reply(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.count > replyLimit ? String(trimmed.prefix(replyLimit - 1)) + "…" : trimmed
    }

    private static func firstLine(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.split(separator: "\n", maxSplits: 1).first.map(String.init) ?? trimmed
    }
}
