import Foundation
import UniformTypeIdentifiers

/// How a file is shown in the preview panel.
enum PreviewKind: Sendable, Hashable {
    case web
    case image
    case markdown
    case text

    init(path: String) {
        let type = UTType(filenameExtension: URL(fileURLWithPath: path).pathExtension.lowercased())
        if let type, type.conforms(to: .html) || type.conforms(to: .pdf) || type.conforms(to: .svg) {
            self = .web
        } else if let type, type.conforms(to: .image) {
            self = .image
        } else if let type, type.identifier == "net.daringfireball.markdown" || ["md", "markdown"].contains(URL(fileURLWithPath: path).pathExtension.lowercased()) {
            self = .markdown
        } else {
            self = .text
        }
    }

    /// Something to look at rather than code: worth opening the preview for on its own.
    var isVisual: Bool {
        self == .web || self == .image
    }
}

/// One state of a file the session wrote: a backup Claude Code kept, or the file as it is now.
struct FileVersion: Identifiable, Hashable, Sendable {
    let number: Int
    let url: URL
    let date: Date?
    let isCurrent: Bool

    var id: Int { number }
}

/// A file the session created or edited, with every version Claude Code kept of it.
struct SessionFile: Identifiable, Hashable, Sendable {
    let path: String
    let lastTouched: Date
    let versions: [FileVersion]
    /// Every kept state in order, each carrying the number of the distinct version it shows; its date is when that state ended.
    var timeline: [FileVersion] = []
    /// When Claude created the file, if it did not exist before the session.
    var createdAt: Date? = nil
    var editTimes: [Date] = []

    /// The file as it was at `date`: nil if it did not exist yet.
    func version(at date: Date) -> FileVersion? {
        if let createdAt, date < createdAt {
            return nil
        }
        if let kept = timeline.first(where: { !$0.isCurrent && ($0.date ?? .distantPast) > date }) {
            return kept
        }
        return timeline.last(where: \.isCurrent) ?? timeline.last
    }

    var id: String { path }

    var url: URL {
        URL(fileURLWithPath: path)
    }

    var name: String {
        url.lastPathComponent
    }

    var kind: PreviewKind {
        PreviewKind(path: path)
    }

    var exists: Bool {
        versions.last?.isCurrent == true
    }

    func displayPath(relativeTo projectPath: String) -> String {
        let prefix = projectPath.hasSuffix("/") ? projectPath : projectPath + "/"
        if path.hasPrefix(prefix) {
            return String(path.dropFirst(prefix.count))
        }
        return path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }
}

/// A page the session published on claude.ai.
struct SessionArtifact: Identifiable, Hashable, Sendable {
    let url: URL
    let title: String
    let date: Date?

    var id: URL { url }
}

struct SessionOutputs: Sendable, Hashable {
    var files: [SessionFile] = []
    var artifacts: [SessionArtifact] = []

    /// Pages and pictures to look at, including those whose folder is gone (a session's temporary folder is
    /// emptied when it ends): their last kept version still shows them.
    var visualFiles: [SessionFile] {
        files.filter { $0.kind.isVisual && !$0.versions.isEmpty }
    }
}

/// Follows a session file and collects what the session produced: files it wrote (with their kept versions) and artifacts it published.
actor SessionFilesReader {
    private static let editingTools: Set<String> = ["Write", "Edit", "MultiEdit", "NotebookEdit"]
    private static let needles: [Data] = [
        Data(#""tool_use""#.utf8),
        Data(#""tool_result""#.utf8),
        Data(#""file-history-snapshot""#.utf8),
    ]
    private static let timestampStyle = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    private var reader: LineReader
    private let historyFolder: URL

    private var touched: [String: Date] = [:]
    private var editTimes: [String: [Date]] = [:]
    private var createdInSession: Set<String> = []
    private var cache: [String: (key: String, versions: [FileVersion], timeline: [FileVersion])] = [:]
    private var backups: [String: [Int: (name: String, date: Date?)]] = [:]
    private var artifactTools: [String: String] = [:]
    private var artifacts: [URL: SessionArtifact] = [:]
    private var lastOutput: SessionOutputs?
    private var lastCheck: [String: Date] = [:]

    init(sessionFile: URL, sessionID: String) {
        reader = LineReader(url: sessionFile)
        historyFolder = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".claude/file-history")
            .appending(path: sessionID)
    }

    /// Returns the outputs when they changed since the last call (new lines, or a file changed on disk), nil otherwise.
    func update() -> SessionOutputs? {
        let size = (try? reader.url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(UInt64.init) ?? 0
        var hasNewLines = false
        if let lines = reader.readNewLines(fileSize: size) {
            for line in lines {
                ingest(line)
            }
            hasNewLines = !lines.isEmpty
        } else {
            touched = [:]
            editTimes = [:]
            createdInSession = []
            backups = [:]
            artifactTools = [:]
            artifacts = [:]
            cache = [:]
            lastOutput = nil
            return update()
        }
        let modified = currentModificationDates()
        guard hasNewLines || modified != lastCheck || lastOutput == nil else {
            return nil
        }

        let output = SessionOutputs(
            files: touched
                .map { path, date in
                    let history = versions(of: path, modified: modified[path])
                    return SessionFile(
                        path: path,
                        lastTouched: date,
                        versions: history.versions,
                        timeline: history.timeline,
                        createdAt: wasCreatedInSession(path) ? editTimes[path]?.first : nil,
                        editTimes: editTimes[path] ?? []
                    )
                }
                .sorted { $0.lastTouched > $1.lastTouched },
            artifacts: artifacts.values.sorted { ($0.date ?? .distantPast) > ($1.date ?? .distantPast) }
        )
        guard output != lastOutput || modified != lastCheck else {
            lastCheck = modified
            return nil
        }
        lastOutput = output
        lastCheck = modified
        return output
    }

    private func currentModificationDates() -> [String: Date] {
        var dates: [String: Date] = [:]
        for path in touched.keys {
            if let date = try? URL(fileURLWithPath: path).resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate {
                dates[path] = date
            }
        }
        return dates
    }

    /// A file that existed before the session has its first state kept as version 1; one Claude created has none.
    private func wasCreatedInSession(_ path: String) -> Bool {
        createdInSession.contains(path) || backups[path]?[1] == nil
    }

    /// The distinct versions of a file (for the version picker) and every kept state with the version it shows (for the board's timeline).
    private func versions(of path: String, modified: Date?) -> (versions: [FileVersion], timeline: [FileVersion]) {
        let kept = (backups[path] ?? [:]).sorted { $0.key < $1.key }
        let key = kept.map { "\($0.key)" }.joined(separator: ",") + "|\(modified?.timeIntervalSince1970 ?? 0)"
        if let cached = cache[path], cached.key == key {
            return (cached.versions, cached.timeline)
        }

        var versions: [FileVersion] = []
        var timeline: [FileVersion] = []
        var previous: Data?
        for (_, backup) in kept {
            let url = historyFolder.appending(path: backup.name)
            guard let data = try? Data(contentsOf: url) else {
                continue
            }
            if data != previous {
                versions.append(FileVersion(number: versions.count + 1, url: url, date: backup.date, isCurrent: false))
                previous = data
            }
            timeline.append(FileVersion(number: versions.count, url: url, date: backup.date, isCurrent: false))
        }
        let current = URL(fileURLWithPath: path)
        if let data = try? Data(contentsOf: current) {
            if data == previous {
                versions.removeLast()
            }
            let currentVersion = FileVersion(number: versions.count + 1, url: current, date: modified, isCurrent: true)
            versions.append(currentVersion)
            timeline.append(currentVersion)
        }
        cache[path] = (key, versions, timeline)
        return (versions, timeline)
    }

    private func ingest(_ line: Data) {
        guard Self.needles.contains(where: { line.range(of: $0) != nil }),
              let object = try? JSONSerialization.jsonObject(with: line) as? [String: Any],
              object["isSidechain"] as? Bool != true else {
            return
        }
        let date = (object["timestamp"] as? String).flatMap { try? Self.timestampStyle.parse($0) }

        if object["type"] as? String == "file-history-snapshot" {
            let snapshot = object["snapshot"] as? [String: Any]
            for (key, value) in snapshot?["trackedFileBackups"] as? [String: Any] ?? [:] {
                guard let backup = value as? [String: Any], let version = backup["version"] as? Int else {
                    continue
                }
                // Files inside the project are keyed relative to it; realParentDir gives their real folder.
                let path = (backup["realParentDir"] as? String).map {
                    URL(fileURLWithPath: $0).appending(path: URL(fileURLWithPath: key).lastPathComponent).path
                } ?? key
                guard let name = backup["backupFileName"] as? String else {
                    // No copy before the first version: the file did not exist, Claude created it.
                    if version == 1 {
                        createdInSession.insert(path)
                    }
                    continue
                }
                let backupDate = (backup["backupTime"] as? String).flatMap { try? Self.timestampStyle.parse($0) }
                backups[path, default: [:]][version] = (name, backupDate)
            }
            return
        }

        let message = object["message"] as? [String: Any]
        for block in message?["content"] as? [[String: Any]] ?? [] {
            switch block["type"] as? String {
            case "tool_use":
                let name = block["name"] as? String ?? ""
                let input = block["input"] as? [String: Any]
                if Self.editingTools.contains(name),
                   let path = (input?["file_path"] as? String) ?? (input?["notebook_path"] as? String) {
                    touched[path] = date ?? touched[path] ?? .distantPast
                    if let date {
                        editTimes[path, default: []].append(date)
                    }
                }
                if name.contains("claude-artifacts"), let id = block["id"] as? String {
                    artifactTools[id] = (input?["title"] as? String) ?? ""
                }
            case "tool_result":
                guard let id = block["tool_use_id"] as? String, let title = artifactTools[id] else {
                    continue
                }
                for text in resultTexts(block["content"]) {
                    recordArtifact(in: text, fallbackTitle: title, date: date)
                }
            default:
                continue
            }
        }
    }

    private func resultTexts(_ content: Any?) -> [String] {
        if let text = content as? String {
            return [text]
        }
        return (content as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }
    }

    private func recordArtifact(in text: String, fallbackTitle: String, date: Date?) {
        guard let data = text.data(using: .utf8),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let link = (object["url"] as? String) ?? (object["claude_url"] as? String),
              let url = URL(string: link), url.host()?.hasSuffix("claude.ai") == true else {
            return
        }
        let title = (object["title"] as? String) ?? (fallbackTitle.isEmpty ? (artifacts[url]?.title ?? "Artefact") : fallbackTitle)
        artifacts[url] = SessionArtifact(url: url, title: title, date: date ?? artifacts[url]?.date)
    }
}
