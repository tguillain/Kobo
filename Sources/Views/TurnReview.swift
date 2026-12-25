import AppKit
import CryptoKit
import SwiftUI

/// Claude's last turn: when it started and the files it wrote with its edit tools.
/// Files changed another way (a shell command…) are found in git, see `GitState`.
struct TurnChanges: Equatable {
    /// The item of your message that started the turn, to tell turns apart.
    let id: Int
    let start: Date?
    let toolFiles: [String]

    /// The turn since the last message you sent, nil when Claude used no tool in it.
    static func last(in items: [ChatItem]) -> TurnChanges? {
        var files: [String] = []
        var usedTools = false
        for item in items.reversed() {
            switch item.kind {
            case .tools(let tools):
                usedTools = true
                for path in tools.compactMap(\.filePath).reversed() where !files.contains(path) {
                    files.insert(path, at: 0)
                }
            case .user:
                return usedTools ? TurnChanges(id: item.id, start: item.date, toolFiles: files) : nil
            default:
                continue
            }
        }
        return nil
    }
}

/// The repository around the turn: what changed in it since the turn started, and what waits for a commit.
struct GitState: Equatable {
    var isRepository = false
    /// Every file that differs from the last commit or isn't tracked, as git names it under the repository.
    var uncommitted: [String] = []
    /// Of those, the ones changed since the turn started.
    var touched: [String] = []
    /// Of those, the ones that didn't exist before the turn.
    var created: [String] = []

    /// One way to write a path, so /tmp and /private/tmp or a trailing ./ compare equal.
    static func key(_ path: String) -> String {
        URL(fileURLWithPath: path).resolvingSymlinksInPath().standardizedFileURL.path
    }

    func isUncommitted(_ path: String) -> Bool {
        uncommitted.contains { Self.key($0) == Self.key(path) }
    }

    static func load(since start: Date?, in folder: String) async -> GitState {
        guard let output = await Git.run(["status", "--porcelain", "-uall"], in: folder),
              let root = await Git.run(["rev-parse", "--show-toplevel"], in: folder)?
                .trimmingCharacters(in: .whitespacesAndNewlines) else {
            return GitState()
        }
        var state = GitState(isRepository: true)
        // A little slack: the message's time and the file system's clock are not the same instant.
        let since = start?.addingTimeInterval(-2)
        for line in output.split(separator: "\n") where line.count > 3 {
            let status = line.prefix(2)
            var relative = String(line.dropFirst(3))
            if let arrow = relative.range(of: " -> ") {
                relative = String(relative[arrow.upperBound...])
            }
            relative = relative.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
            let path = URL(fileURLWithPath: root).appending(path: relative).path
            state.uncommitted.append(path)
            guard let since,
                  let attributes = try? FileManager.default.attributesOfItem(atPath: path),
                  let modified = attributes[.modificationDate] as? Date, modified >= since else {
                continue
            }
            state.touched.append(path)
            if status == "??", let created = attributes[.creationDate] as? Date, created >= since {
                state.created.append(path)
            }
        }
        return state
    }
}

enum Git {
    /// Runs git in a folder; nil when it fails (not a repository, git missing…).
    static func run(_ arguments: [String], in folder: String) async -> String? {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = arguments
            process.currentDirectoryURL = URL(fileURLWithPath: folder)
            let output = Pipe()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { process in
                let data = output.fileHandleForReading.readDataToEndOfFile()
                continuation.resume(returning: process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil)
            }
            do {
                try process.run()
            } catch {
                continuation.resume(returning: nil)
            }
        }
    }

    /// The changes of some files against the last commit, new files included.
    static func diff(files: [String], in folder: String) async -> String {
        var parts: [String] = []
        if let tracked = await run(["diff", "HEAD", "--"] + files, in: folder), !tracked.isEmpty {
            parts.append(tracked)
        }
        let untracked = await run(["ls-files", "--others", "--exclude-standard", "--full-name", "--"] + files, in: folder) ?? ""
        let root = await run(["rev-parse", "--show-toplevel"], in: folder)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? folder
        for path in untracked.split(separator: "\n") {
            // `git diff --no-index` exits with 1 when the files differ, which they always do here.
            if let text = await runAllowingDifferences(["diff", "--no-index", "--", "/dev/null", String(path)], in: root) {
                parts.append(text)
            }
        }
        return parts.joined(separator: "\n")
    }

    private static func runAllowingDifferences(_ arguments: [String], in folder: String) async -> String? {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = arguments
            process.currentDirectoryURL = URL(fileURLWithPath: folder)
            let output = Pipe()
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            process.terminationHandler = { _ in
                continuation.resume(returning: String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self))
            }
            do {
                try process.run()
            } catch {
                continuation.resume(returning: nil)
            }
        }
    }
}

/// Puts the turn's files back as they were before it, from the copies Claude Code keeps in
/// ~/.claude/file-history/<session>/<hash>@v<n>: the first copy made during the turn is the file as it was before.
/// A file goes to the Trash only when git says it is untracked and was created during the turn; anything else is left alone.
enum TurnUndo {
    struct Plan {
        var restore: [(path: String, from: URL)] = []
        var trash: [String] = []
        /// Files whose earlier state Claude Code didn't keep (changed by a shell command, for instance).
        var unknown: [String] = []

        var isEmpty: Bool { restore.isEmpty && trash.isEmpty }
    }

    static func plan(files: [String], start: Date?, sessionID: String, created: [String]) -> Plan {
        var plan = Plan()
        guard let start else {
            plan.unknown = files
            return plan
        }
        let since = start.addingTimeInterval(-2)
        let folder = KoboPaths.fileHistory.appending(path: sessionID)
        let kept = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.creationDateKey])) ?? []
        for path in files {
            if let copy = firstCopy(of: path, in: kept, since: since) {
                plan.restore.append((path, copy))
            } else if created.contains(where: { GitState.key($0) == GitState.key(path) }) {
                plan.trash.append(path)
            } else {
                plan.unknown.append(path)
            }
        }
        return plan
    }

    /// Claude Code names a copy after the first 16 hex digits of the SHA-256 of the file's path, as it wrote it.
    private static func firstCopy(of path: String, in kept: [URL], since: Date) -> URL? {
        let resolved = URL(fileURLWithPath: path).resolvingSymlinksInPath().path
        let spellings = Set([path, resolved, "/private" + resolved])
        let prefixes = spellings.map { spelling in
            SHA256.hash(data: Data(spelling.utf8)).map { String(format: "%02x", $0) }.joined().prefix(16) + "@v"
        }
        return kept
            .filter { url in prefixes.contains { url.lastPathComponent.hasPrefix($0) } }
            .compactMap { url -> (URL, Date)? in
                guard let date = try? url.resourceValues(forKeys: [.creationDateKey]).creationDate, date >= since else {
                    return nil
                }
                return (url, date)
            }
            .min { $0.1 < $1.1 }?
            .0
    }

    static func apply(_ plan: Plan) -> [String] {
        var failed: [String] = []
        for item in plan.restore {
            do {
                let data = try Data(contentsOf: item.from)
                try data.write(to: URL(fileURLWithPath: item.path), options: .atomic)
            } catch {
                failed.append(item.path)
            }
        }
        for path in plan.trash where FileManager.default.fileExists(atPath: path) {
            do {
                try FileManager.default.trashItem(at: URL(fileURLWithPath: path), resultingItemURL: nil)
            } catch {
                failed.append(path)
            }
        }
        return failed
    }
}

/// One quiet line under Claude's answer when its turn changed files: how many, to look at them or put them back.
struct TurnReviewLine: View {
    let changes: TurnChanges
    let projectPath: String
    let sessionID: String
    let onShowFile: (String) -> Void

    @State private var git: GitState?

    /// What the turn wrote with its edit tools, and what else changed in the repository meanwhile.
    private var files: [String] {
        var files = changes.toolFiles
        for path in git?.touched ?? [] where !files.contains(where: { GitState.key($0) == GitState.key(path) }) {
            files.append(path)
        }
        return files
    }
    @State private var diff: String?
    @State private var confirmsUndo = false
    @State private var undoNote: String?

    var body: some View {
        // Something always on screen: the git check below has to run before there is a card to show.
        VStack(spacing: 0) {
            Color.clear.frame(height: 0)
            if git != nil, !files.isEmpty {
                line
            }
        }
        .task(id: changes) {
            await refreshGit()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            Task { await refreshGit() }
        }
        .sheet(isPresented: Binding(get: { diff != nil }, set: { if !$0 { diff = nil } })) {
            DiffSheet(text: diff ?? "", onClose: { diff = nil })
        }
        .confirmationDialog(undoTitle, isPresented: $confirmsUndo) {
            Button("Remettre comme avant", role: .destructive, action: undo)
            Button("Garder", role: .cancel) {}
        } message: {
            Text(undoMessage)
        }
    }

    private var line: some View {
        HStack(spacing: 6) {
            Menu {
                ForEach(files, id: \.self) { path in
                    Button(URL(fileURLWithPath: path).lastPathComponent) {
                        onShowFile(path)
                    }
                }
            } label: {
                Text(files.count == 1 ? "1 fichier modifié" : "\(files.count) fichiers modifiés")
            }
            .menuStyle(.button)
            .buttonStyle(SubtitleButtonStyle())
            .menuIndicator(.hidden)
            .help(names(files))
            if git?.isRepository == true {
                dot
                Button("Voir") {
                    Task { diff = await Git.diff(files: files, in: projectPath) }
                }
                .buttonStyle(LineActionStyle())
                .help("Voir les changements")
            }
            if !undoPlan.isEmpty {
                dot
                Button("Annuler ce tour") {
                    confirmsUndo = true
                }
                .buttonStyle(LineActionStyle())
                .help("Remettre les fichiers comme avant ce tour")
            }
            if let undoNote {
                dot
                Text(undoNote)
                    .typography(12, 16)
            }
        }
        .foregroundStyle(Theme.secondaryText)
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var dot: some View {
        Text("·")
            .typography(12, 16)
            .accessibilityHidden(true)
    }

    /// The part of the line that does something.
    private struct LineActionStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .typography(12, 16, .medium)
                .foregroundStyle(Theme.text)
                .opacity(configuration.isPressed ? 0.6 : 1)
                .contentShape(.rect)
        }
    }

    private var undoPlan: TurnUndo.Plan {
        TurnUndo.plan(files: files, start: changes.start, sessionID: sessionID, created: git?.created ?? [])
    }

    private var undoTitle: String {
        "Remettre les fichiers comme avant ce tour ?"
    }

    private var undoMessage: String {
        let plan = undoPlan
        var lines: [String] = []
        if !plan.restore.isEmpty {
            lines.append("Reviennent à leur version d'avant : \(names(plan.restore.map(\.path))).")
        }
        if !plan.trash.isEmpty {
            lines.append("Vont à la corbeille, car ce tour les a créés : \(names(plan.trash)).")
        }
        if !plan.unknown.isEmpty {
            lines.append("Restent tels quels, faute de version d'avant : \(names(plan.unknown)).")
        }
        lines.append("Claude n'en est pas prévenu : dis-le-lui dans ton prochain message.")
        return lines.joined(separator: "\n")
    }

    private func names(_ paths: [String]) -> String {
        paths.map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: ", ")
    }

    private func undo() {
        let failed = TurnUndo.apply(undoPlan)
        undoNote = failed.isEmpty
            ? "Fichiers remis comme avant ce tour."
            : "Pas pu remettre : \(names(failed))."
        Task { await refreshGit() }
    }

    private func refreshGit() async {
        git = await GitState.load(since: changes.start, in: projectPath)
    }
}

/// The diff of the turn's files: added lines stand out, removed ones fade.
private struct DiffSheet: View {
    let text: String
    let onClose: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Changements par rapport au dernier commit")
                    .typography(15, 20, .bold)
                Spacer()
                IconButton(title: "Fermer", symbol: "xmark", iconSize: 14, backdrop: .filled, help: "Fermer (Échap)", action: onClose)
                    .keyboardShortcut(.cancelAction)
            }
            .padding(.leading, 20)
            .padding(.trailing, 12)
            .frame(height: 60)
            ScrollView([.vertical, .horizontal]) {
                if text.isEmpty {
                    Text("Aucune différence avec le dernier commit.")
                        .typography(13, 18)
                        .foregroundStyle(Theme.secondaryText)
                        .padding(20)
                } else {
                    VStack(alignment: .leading, spacing: 0) {
                        ForEach(Array(text.split(separator: "\n", omittingEmptySubsequences: false).enumerated()), id: \.offset) { _, line in
                            Text(line.isEmpty ? " " : String(line))
                                .foregroundStyle(color(for: line))
                                .fontWeight(line.hasPrefix("diff ") ? .semibold : .regular)
                                .padding(.horizontal, 20)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .background(isAdded(line) ? Theme.separator : .clear)
                        }
                    }
                    .typography(12, 18, design: .monospaced)
                    .textSelection(.enabled)
                    .padding(.vertical, 16)
                }
            }
            .background(Theme.code)
        }
        .foregroundStyle(Theme.text)
        .frame(minWidth: 760, minHeight: 520)
        .presentationBackground(Theme.sheet)
    }

    private func isAdded(_ line: Substring) -> Bool {
        line.hasPrefix("+") && !line.hasPrefix("+++")
    }

    private func color(for line: Substring) -> Color {
        if line.hasPrefix("diff ") || isAdded(line) {
            return Theme.text
        }
        if line.hasPrefix("+++") || line.hasPrefix("---") || line.hasPrefix("index ") || line.hasPrefix("@@") || line.hasPrefix("-") {
            return Theme.secondaryText
        }
        return Theme.bodyText
    }
}
