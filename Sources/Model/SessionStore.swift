import AppKit
import Foundation
import Observation

@Observable
@MainActor
final class SessionStore {
    private static let showDesktopKey = "showClaudeDesktopSessions"
    private static let pinnedPreviewsKey = "pinnedPreviews"
    private static let showPinnedKey = "showPinnedPreviews"
    private static let titlesKey = "sessionTitles"
    private static let archivedKey = "archivedSessions"
    private static let refreshInterval: Duration = .seconds(2)

    /// Every session found, with the names given in Kōbō applied.
    private(set) var sessions: [SessionSummary] = []
    @ObservationIgnored private var scannedSessions: [SessionSummary] = []

    /// Names given in Kōbō: session id → title. Kept apart from Claude's files, where Claude Desktop writes back its own.
    private(set) var customTitles: [String: String] {
        didSet {
            UserDefaults.standard.set(customTitles, forKey: Self.titlesKey)
            applyTitles()
        }
    }

    /// Sessions put away: session id → when. A session that moves again after that comes back by itself.
    private(set) var archivedAt: [String: Date] {
        didSet {
            UserDefaults.standard.set(archivedAt.mapValues(\.timeIntervalSince1970), forKey: Self.archivedKey)
        }
    }
    private(set) var now = Date()
    private(set) var hasScanned = false
    private(set) var live: [String: LiveSession] = [:]
    let ideas = IdeaBoard()
    let layout = ToileLayout()
    let looks = ProjectLooks()
    let ai = LocalAI()
    @ObservationIgnored private(set) lazy var triggers = WorkflowTriggers(store: self)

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
        let root = KoboPaths.claudeProjects
        scanner = SessionScanner(root: root)
        showClaudeDesktopSessions = UserDefaults.standard.bool(forKey: Self.showDesktopKey)
        pinnedPreviews = UserDefaults.standard.dictionary(forKey: Self.pinnedPreviewsKey) as? [String: String] ?? [:]
        showPinnedPreviews = UserDefaults.standard.object(forKey: Self.showPinnedKey) as? Bool ?? true
        customTitles = UserDefaults.standard.dictionary(forKey: Self.titlesKey) as? [String: String] ?? [:]
        archivedAt = (UserDefaults.standard.dictionary(forKey: Self.archivedKey) as? [String: Double] ?? [:])
            .mapValues { Date(timeIntervalSince1970: $0) }
    }

    func start() {
        guard refreshTask == nil else {
            return
        }
        triggers.start()
        LiveSession.attentionHandler = { [weak self] live, attention in
            self?.sessionNeedsAttention(live, attention)
        }
        NotificationCenter.default.addObserver(forName: .koboAnswerPermission, object: nil, queue: .main) { [weak self] note in
            guard let info = note.userInfo, let sessionID = info["sessionID"] as? String,
                  let permissionID = info["permissionID"] as? String else {
                return
            }
            let allow = info["allow"] as? Bool == true
            MainActor.assumeIsolated {
                self?.answerPermission(sessionID: sessionID, permissionID: permissionID, allow: allow)
            }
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
        scannedSessions = scanned
        applyTitles()
        now = Date()
        hasScanned = true
        triggers.sessionsScanned(scanned)
    }

    private func applyTitles() {
        sessions = scannedSessions.map { session in
            guard let title = customTitles[session.id] else {
                return session
            }
            var renamed = session
            renamed.title = title
            return renamed
        }
    }

    /// Sessions shown on the canvas and in the project pages, archived ones left out.
    var visibleSessions: [SessionSummary] {
        shownSessions.filter { !isArchived($0) }
    }

    private var shownSessions: [SessionSummary] {
        sessions.filter { session in
            !session.isScratchWorkspace && (showClaudeDesktopSessions || !session.isFromClaudeDesktop)
        }
    }

    func isArchived(_ session: SessionSummary) -> Bool {
        guard let date = archivedAt[session.id], live[session.id]?.isRunning != true else {
            return false
        }
        return session.lastActivity <= date
    }

    func archivedSessions(in repositoryPath: String) -> [SessionSummary] {
        shownSessions
            .filter { $0.repositoryPath == repositoryPath && isArchived($0) }
            .sorted { $0.lastActivity > $1.lastActivity }
    }

    func archive(_ sessions: [SessionSummary]) {
        for session in sessions {
            archivedAt[session.id] = max(Date(), session.lastActivity)
        }
    }

    func unarchive(_ session: SessionSummary) {
        archivedAt[session.id] = nil
    }

    func hasCustomTitle(_ session: SessionSummary) -> Bool {
        customTitles[session.id] != nil
    }

    /// Names the session in Kōbō; an empty name gives it back the one Claude chose.
    func rename(_ session: SessionSummary, to title: String) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        customTitles[session.id] = trimmed.isEmpty ? nil : trimmed
    }

    var hiddenDesktopSessionCount: Int {
        sessions.filter { $0.isFromClaudeDesktop && !$0.isScratchWorkspace }.count
    }

    /// Projects on the canvas: those with sessions, and those that only have ideas so far.
    var projects: [ProjectGroup] {
        var grouped = Dictionary(grouping: visibleSessions, by: \.repositoryPath)
        let archivedProjects = shownSessions.filter(isArchived).map(\.repositoryPath)
        for path in ideas.projectPaths + archivedProjects where grouped[path] == nil {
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

    /// Turns an idea into a session of its project, its text (or the request the AI made of it) as the first message.
    /// When the project has a workflow, the idea starts a run of it instead. Returns the session to open.
    func launch(_ idea: Idea) -> String? {
        guard let projectPath = idea.projectPath else {
            return nil
        }
        let request = idea.preparation?.prompt ?? idea.text
        if let workflow = WorkflowDocument.read(in: projectPath), workflow.hasSteps {
            let run = startRun(of: workflow, request: request, in: projectPath)
            if let id = run.sessionID {
                ideas.update(idea.id) { $0.sessionID = id }
            } else {
                // No session to point to: the idea lives on as the run, kept in the history with its text.
                ideas.remove(idea.id)
            }
            return run.sessionID
        }
        let id = newSession(in: projectPath)
        live[id]?.send(request, resume: false)
        ideas.update(idea.id) { $0.sessionID = id }
        return id
    }

    // MARK: Workflow runs

    /// Every run of this launch of the app, the latest last.
    private(set) var workflowRuns: [WorkflowRun] = []
    let workflowHistory = WorkflowHistory()
    /// Bumped when a run ends, so views showing the history read it again.
    private(set) var workflowHistoryVersion = 0

    func workflowFinished(_ run: WorkflowRun) {
        workflowHistory.add(run.record)
        workflowHistoryVersion += 1
        WorkflowNotifier.shared.notify(run)
    }

    @discardableResult
    func startRun(of workflow: Workflow, request: String, in repositoryPath: String) -> WorkflowRun {
        let run = WorkflowRun(workflow: workflow, request: request, repositoryPath: repositoryPath, store: self)
        workflowRuns.append(run)
        WorkflowNotifier.shared.requestPermission()
        run.start()
        return run
    }

    func latestRun(in repositoryPath: String) -> WorkflowRun? {
        workflowRuns.last { $0.repositoryPath == repositoryPath }
    }

    func dismissRun(_ run: WorkflowRun) {
        workflowRuns.removeAll { $0.id == run.id }
    }

    /// The session a workflow run gives Claude's steps: in the run's folder, allowed to report checks,
    /// with the run's instructions and the project journal in its system prompt.
    func newWorkflowSession(in workingPath: String, repositoryPath: String, prompt: String) -> String {
        let id = UUID().uuidString.lowercased()
        pendingNewSessions[id] = workingPath
        let session = liveSession(for: id, projectPath: workingPath)
        session.extraAllowedTools = [NextStepServer.fullCheckToolName]
        session.permissionMode = newSessionPermissionMode
        // Whatever the mode, the user's go-ahead on a « Toi » step must be asked for.
        session.alwaysAskTools = [NextStepServer.fullValidationToolName]
        var appended = prompt
        if sharesJournal(of: repositoryPath), let journal = ProjectJournal(store: self, repositoryPath: repositoryPath).prompt {
            appended += "\n\n" + journal
        }
        session.appendedPrompt = appended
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
        if notifiesWhenSessionWaits {
            WorkflowNotifier.shared.requestPermission()
        }
        session.sessionFile = self.session(id: sessionID)?.fileURL
        session.model = runSettings[sessionID]?["model"]
        session.effort = runSettings[sessionID]?["effort"]
        live[sessionID] = session
        return session
    }

    /// Sends what the user answers to a session, from its window or from its card on the canvas.
    func reply(_ text: String, images: [MessageImage] = [], to session: SessionSummary) {
        liveSession(for: session.id, projectPath: session.projectPath)
            .send(text, images: images, resume: self.session(id: session.id) != nil)
    }

    // MARK: Notifications

    private static let notifyKey = "notifyWhenSessionWaits"

    /// Tell with a notification when a session Kōbō runs asks for a permission or ends its turn.
    var notifiesWhenSessionWaits: Bool = UserDefaults.standard.object(forKey: SessionStore.notifyKey) as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(notifiesWhenSessionWaits, forKey: Self.notifyKey)
        }
    }

    /// The window showing each session, to keep quiet about the one in front of the user.
    @ObservationIgnored private var sessionWindows: [String: WeakWindow] = [:]

    func register(window: NSWindow?, for sessionID: String) {
        sessionWindows[sessionID] = WeakWindow(window: window)
    }

    private func isInFront(_ sessionID: String) -> Bool {
        guard NSApp.isActive, let window = sessionWindows[sessionID]?.window else {
            return false
        }
        return window.isKeyWindow
    }

    private func sessionNeedsAttention(_ live: LiveSession, _ attention: LiveSession.Attention) {
        let id = live.sessionID
        guard case .answered = attention else {
            guard notifiesWhenSessionWaits, !isInFront(id),
                  !workflowRuns.contains(where: { $0.sessionID == id }) else {
                return
            }
            let summary = session(id: id)
            let title = [summary?.title ?? "Session", URL(fileURLWithPath: live.projectPath).lastPathComponent]
                .joined(separator: " · ")
            switch attention {
            case .permission(let request):
                WorkflowNotifier.shared.notifyPermission(request, sessionID: id, title: title)
            case .turnEnded(let text, let isError):
                let reply = text.trimmingCharacters(in: .whitespacesAndNewlines)
                let body = isError ? "S'est arrêtée : \(reply)" : (reply.isEmpty ? "Claude a fini, à toi." : String(reply.prefix(240)))
                WorkflowNotifier.shared.notifySession(id: id, title: title, body: body)
            case .answered:
                break
            }
            return
        }
        WorkflowNotifier.shared.clearSession(id: id)
    }

    private func answerPermission(sessionID: String, permissionID: String, allow: Bool) {
        guard let live = live[sessionID], let request = live.permissions.first(where: { $0.id == permissionID }) else {
            return
        }
        if allow {
            live.allow(request)
        } else {
            live.deny(request)
        }
    }

    // MARK: Slash commands

    /// The commands Claude Code offers in each folder, asked once per run of Kōbō.
    private(set) var slashCommands: [String: [SlashCommand]] = [:]
    @ObservationIgnored private var loadingSlashCommands: Set<String> = []

    func isLoadingSlashCommands(in folder: String) -> Bool {
        loadingSlashCommands.contains(folder) && slashCommands[folder] == nil
    }

    func loadSlashCommands(in folder: String) {
        guard slashCommands[folder] == nil, !loadingSlashCommands.contains(folder) else {
            return
        }
        loadingSlashCommands.insert(folder)
        Task {
            let commands = await SlashCommand.load(in: folder)
            slashCommands[folder] = commands
            if commands.isEmpty {
                // Nothing came back (Claude Code missing or slow): try again next time « / » is typed.
                slashCommands[folder] = nil
            }
            loadingSlashCommands.remove(folder)
        }
    }

    // MARK: Model and effort

    private static let runSettingsKey = "sessionRunSettings"

    /// The model and effort chosen for a session in Kōbō: session id → ["model": "opus", "effort": "high"].
    private(set) var runSettings: [String: [String: String]] = UserDefaults.standard.dictionary(forKey: SessionStore.runSettingsKey) as? [String: [String: String]] ?? [:] {
        didSet {
            UserDefaults.standard.set(runSettings, forKey: Self.runSettingsKey)
        }
    }

    func chosenModel(for sessionID: String) -> String? {
        runSettings[sessionID]?["model"]
    }

    func chosenEffort(for sessionID: String) -> String? {
        runSettings[sessionID]?["effort"]
    }

    /// Picks the model (nil: Claude Code's default) for a session; it applies from the next message.
    func setModel(_ model: String?, for sessionID: String) {
        runSettings[sessionID, default: [:]]["model"] = model
        live[sessionID]?.model = model
    }

    func setEffort(_ effort: String?, for sessionID: String) {
        runSettings[sessionID, default: [:]]["effort"] = effort
        live[sessionID]?.effort = effort
    }

    // MARK: Permissions

    private static let newSessionModeKey = "newSessionPermissionMode"

    /// The permission mode of the sessions Kōbō starts: « auto » like Claude Desktop unless the user picks another.
    var newSessionPermissionMode: String = UserDefaults.standard.string(forKey: SessionStore.newSessionModeKey) ?? "auto" {
        didSet {
            UserDefaults.standard.set(newSessionPermissionMode, forKey: Self.newSessionModeKey)
        }
    }

    /// Prepares a brand-new session in `projectPath` and returns its id; its window opens before its file exists.
    /// When another session of the project is running, the new one gets its own Git worktree so they don't edit the same files;
    /// when the project shares its journal, the journal goes into the new session's system prompt.
    func newSession(in projectPath: String) -> String {
        let id = UUID().uuidString.lowercased()
        pendingNewSessions[id] = projectPath
        let session = liveSession(for: id, projectPath: projectPath)
        session.permissionMode = newSessionPermissionMode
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
        let fileURL = KoboPaths.claudeProjects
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
        for run in workflowRuns where run.isActive {
            run.stop()
        }
        for session in live.values {
            session.stop()
        }
    }
}

struct WeakWindow {
    weak var window: NSWindow?
}
