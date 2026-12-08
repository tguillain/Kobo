import Foundation
import Observation

@Observable
@MainActor
final class SessionStore {
    private static let showDesktopKey = "showClaudeDesktopSessions"
    private static let refreshInterval: Duration = .seconds(2)

    private(set) var sessions: [SessionSummary] = []
    private(set) var now = Date()
    private(set) var hasScanned = false

    var showClaudeDesktopSessions: Bool {
        didSet {
            UserDefaults.standard.set(showClaudeDesktopSessions, forKey: Self.showDesktopKey)
        }
    }

    @ObservationIgnored private let scanner: SessionScanner
    @ObservationIgnored private var refreshTask: Task<Void, Never>?

    init() {
        let root = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".claude/projects")
        scanner = SessionScanner(root: root)
        showClaudeDesktopSessions = UserDefaults.standard.bool(forKey: Self.showDesktopKey)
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
        session.state(at: now)
    }
}
