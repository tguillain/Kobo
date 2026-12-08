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

    var projects: [ProjectGroup] {
        Dictionary(grouping: visibleSessions, by: \.projectPath)
            .map { path, sessions in
                ProjectGroup(path: path, sessions: sessions.sorted { $0.lastActivity > $1.lastActivity })
            }
            .sorted { $0.lastActivity > $1.lastActivity }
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
    func newSession(in projectPath: String) -> String {
        let id = UUID().uuidString.lowercased()
        pendingNewSessions[id] = projectPath
        _ = liveSession(for: id, projectPath: projectPath)
        return id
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
