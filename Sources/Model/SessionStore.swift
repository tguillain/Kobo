import Foundation
import Observation

@Observable
@MainActor
final class SessionStore {
    private static let showDesktopKey = "showClaudeDesktopSessions"
    private static let pinnedPreviewsKey = "pinnedPreviews"
    private static let showPinnedKey = "showPinnedPreviews"
    private static let refreshInterval: Duration = .seconds(2)

    private(set) var sessions: [SessionSummary] = []
    private(set) var now = Date()
    private(set) var hasScanned = false
    private(set) var live: [String: LiveSession] = [:]
    let ideas = IdeaBoard()
    let layout = ToileLayout()
    let ai = LocalAI()

    var showClaudeDesktopSessions: Bool {
        didSet {
            UserDefaults.standard.set(showClaudeDesktopSessions, forKey: Self.showDesktopKey)
        }
    }

    /// Mockups put on the canvas: session id → file path, shown on that session's card.
    private(set) var pinnedPreviews: [String: String] {
        didSet {
            UserDefaults.standard.set(pinnedPreviews, forKey: Self.pinnedPreviewsKey)
        }
    }

    var showPinnedPreviews: Bool {
        didSet {
            UserDefaults.standard.set(showPinnedPreviews, forKey: Self.showPinnedKey)
        }
    }

    @ObservationIgnored private let scanner: SessionScanner
    @ObservationIgnored private var refreshTask: Task<Void, Never>?

    init() {
        let root = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".claude/projects")
        scanner = SessionScanner(root: root)
        showClaudeDesktopSessions = UserDefaults.standard.bool(forKey: Self.showDesktopKey)
        pinnedPreviews = UserDefaults.standard.dictionary(forKey: Self.pinnedPreviewsKey) as? [String: String] ?? [:]
        showPinnedPreviews = UserDefaults.standard.object(forKey: Self.showPinnedKey) as? Bool ?? true
    }

    func start() {
        guard refreshTask == nil else {
            return
        }
        refreshTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.refresh()
                try? await Task.sleep(for: Self.refreshInterval)
            }
        }
    }

    func refresh() async {
        let scanned = await scanner.scan()
        sessions = scanned
        now = Date()
        hasScanned = true
    }

    var visibleSessions: [SessionSummary] {
        sessions.filter { session in
            !session.isScratchWorkspace && (showClaudeDesktopSessions || !session.isFromClaudeDesktop)
        }
    }

    var hiddenDesktopSessionCount: Int {
        sessions.filter { $0.isFromClaudeDesktop && !$0.isScratchWorkspace }.count
    }

    /// Projects on the canvas: those with sessions, and those that only have ideas so far.
    var projects: [ProjectGroup] {
        var grouped = Dictionary(grouping: visibleSessions, by: \.repositoryPath)
        for path in ideas.projectPaths where grouped[path] == nil {
            grouped[path] = []
        }
        return grouped
            .map { path, sessions in
                ProjectGroup(path: path, sessions: sessions.sorted { $0.lastActivity > $1.lastActivity })
            }
            .sorted { lastActivity(of: $0) > lastActivity(of: $1) }
    }

    private func lastActivity(of project: ProjectGroup) -> Date {
        let ideaDate = ideas.pending(in: project.path).map(\.createdAt).max() ?? .distantPast
        return max(project.lastActivity, ideaDate)
    }

    /// Turns an idea into a session of its project, its text (or the request the AI made of it) as the first message. Returns the new session's id.
    func launch(_ idea: Idea) -> String? {
        guard let projectPath = idea.projectPath else {
            return nil
        }
        let id = newSession(in: projectPath)
        live[id]?.send(idea.preparation?.prompt ?? idea.text, resume: false)
        ideas.update(idea.id) { $0.sessionID = id }
        return id
    }

    func session(id: String) -> SessionSummary? {
        sessions.first { $0.id == id }
    }

    func state(of session: SessionSummary) -> SessionState {
        if let live = live[session.id] {
            if live.needsAnswer {
                return .waiting
            }
            if live.isBusy {
                return .working
            }
            if live.isRunning {
                return .waiting
            }
        }
        return session.state(at: now)
    }

    /// The process driving this session, created on demand when the user writes in its window.
    func liveSession(for sessionID: String, projectPath: String) -> LiveSession {
        if let existing = live[sessionID] {
            return existing
        }
        let session = LiveSession(sessionID: sessionID, projectPath: projectPath)
        live[sessionID] = session
        return session
    }

    /// Prepares a brand-new session in `projectPath` and returns its id; its window opens before its file exists.
    /// When another session of the project is running, the new one gets its own Git worktree so they don't edit the same files;
    /// when the project shares its journal, the journal goes into the new session's system prompt.
    func newSession(in projectPath: String) -> String {
        let id = UUID().uuidString.lowercased()
        pendingNewSessions[id] = projectPath
        let session = liveSession(for: id, projectPath: projectPath)
        if needsWorktree(in: projectPath) {
            session.worktreeName = "kobo-" + id.prefix(6)
        }
        if sharesJournal(of: projectPath) {
            session.appendedPrompt = ProjectJournal(store: self, repositoryPath: projectPath).prompt
        }
        return id
    }

    /// Another session of this repository is running in Kōbō, and the folder is a Git repository.
    func needsWorktree(in projectPath: String) -> Bool {
        let isRepository = FileManager.default.fileExists(atPath: URL(fileURLWithPath: projectPath).appending(path: ".git").path)
        let othersRunning = live.values.contains { other in
            other.isRunning && (session(id: other.sessionID)?.repositoryPath ?? other.projectPath) == projectPath
        }
        return isRepository && othersRunning
    }

    // MARK: Projects

    /// A project page asked for by a link; the canvas opens it and clears it.
    var requestedProject: String?
    var requestedProjectTab: ProjectSheetTab?

    private static let journalOptOutKey = "journalOptOut"

    /// Projects whose journal is not passed to new sessions; sharing is on by default.
    private(set) var journalOptOut: Set<String> = Set(UserDefaults.standard.stringArray(forKey: SessionStore.journalOptOutKey) ?? []) {
        didSet {
            UserDefaults.standard.set(Array(journalOptOut), forKey: Self.journalOptOutKey)
        }
    }

    func sharesJournal(of repositoryPath: String) -> Bool {
        !journalOptOut.contains(repositoryPath)
    }

    func setSharesJournal(_ shares: Bool, of repositoryPath: String) {
        if shares {
            journalOptOut.remove(repositoryPath)
        } else {
            journalOptOut.insert(repositoryPath)
        }
    }

    /// Every session of a repository, worktrees included, most recent first, Claude Desktop ones too.
    func sessions(ofRepository repositoryPath: String) -> [SessionSummary] {
        sessions
            .filter { $0.repositoryPath == repositoryPath && !$0.isScratchWorkspace }
            .sorted { $0.lastActivity > $1.lastActivity }
    }

    private(set) var pendingNewSessions: [String: String] = [:]

    /// What a session window shows: the scanned session, or a placeholder for a new one not written to disk yet.
    func displayedSession(id: String) -> SessionSummary? {
        if let session = session(id: id) {
            return session
        }
        guard let projectPath = pendingNewSessions[id] else {
            return nil
        }
        let folder = String(projectPath.map { $0.isLetter && $0.isASCII || $0.isNumber && $0.isASCII ? $0 : "-" })
        let fileURL = FileManager.default.homeDirectoryForCurrentUser
            .appending(path: ".claude/projects")
            .appending(path: folder)
            .appending(path: "\(id).jsonl")
        return SessionSummary(
            id: id,
            fileURL: fileURL,
            projectPath: projectPath,
            title: "Nouvelle session",
            lastActivity: now,
            lastTurn: .none,
            entrypoint: "sdk-cli",
            gitBranch: nil,
            lastAssistantText: nil,
            lastTool: nil
        )
    }

    func pinnedPreview(for sessionID: String) -> String? {
        pinnedPreviews[sessionID]
    }

    func pinPreview(_ path: String?, for sessionID: String) {
        pinnedPreviews[sessionID] = path
    }

    func shutDownLiveSessions() {
        for session in live.values {
            session.stop()
        }
    }
}
