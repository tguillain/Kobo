import Foundation

/// Starts the workflows whose trigger isn't manual: at a time of day, on a new commit, or when a session
/// of the project finishes a turn. Only while Kōbō runs, and never twice at once in a project.
@MainActor
final class WorkflowTriggers {
    private static let dailyKey = "workflowDailyFired"
    /// A daily start is caught up to this long after its time, for a Mac that was asleep or a Kōbō opened late.
    private static let dailyGrace: TimeInterval = 15 * 60
    private static let pollInterval: Duration = .seconds(60)

    private unowned let store: SessionStore
    private var task: Task<Void, Never>?
    /// The last commit seen on each repository's branch; the first look only records it.
    private var heads: [String: String] = [:]
    /// The last turn seen of each session; the first scan only records it.
    private var turns: [String: (LastTurn, Date)]?
    /// When the first scan was recorded: a session first seen already finished, but active after it, just finished.
    private var watchingSince: Date?

    init(store: SessionStore) {
        self.store = store
    }

    func start() {
        guard task == nil else {
            return
        }
        task = Task { [weak self] in
            while !Task.isCancelled {
                await self?.poll()
                try? await Task.sleep(for: Self.pollInterval)
            }
        }
    }

    // MARK: Time and commits

    private func poll() async {
        for path in store.projects.map(\.path) {
            guard let workflow = WorkflowDocument.read(in: path), workflow.hasSteps, let trigger = workflow.trigger else {
                continue
            }
            switch trigger.startMode {
            case .daily:
                checkDaily(workflow, trigger: trigger, in: path, at: Date())
            case .commit:
                await checkCommit(workflow, in: path)
            case .manual, .sessionEnd:
                continue
            }
        }
    }

    func checkDaily(_ workflow: Workflow, trigger: WorkflowBlock, in path: String, at now: Date) {
        let calendar = Calendar.current
        if trigger.weekdaysOnly == true, calendar.isDateInWeekend(now) {
            return
        }
        let minutes = trigger.startMinutes ?? 9 * 60
        guard let time = calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: now),
              now >= time, now.timeIntervalSince(time) < Self.dailyGrace else {
            return
        }
        let day = now.formatted(.iso8601.year().month().day())
        var fired = UserDefaults.standard.dictionary(forKey: Self.dailyKey) as? [String: String] ?? [:]
        guard fired[path] != day else {
            return
        }
        fired[path] = day
        UserDefaults.standard.set(fired, forKey: Self.dailyKey)
        start(workflow, in: path, request: trigger.detail.isEmpty ? "Exécution du \(now.formatted(date: .long, time: .omitted))" : trigger.detail)
    }

    private func checkCommit(_ workflow: Workflow, in path: String) async {
        guard let head = await Self.git(["log", "-1", "--format=%H%n%s"], in: path) else {
            return
        }
        let lines = head.split(separator: "\n", maxSplits: 1).map(String.init)
        guard let hash = lines.first else {
            return
        }
        let subject = lines.count > 1 ? lines[1] : ""
        let previous = heads[path]
        heads[path] = hash
        guard let previous, previous != hash else {
            return
        }
        // A workflow merging its own work must not start the next one.
        guard !subject.hasPrefix("Fusion de la copie de travail") else {
            return
        }
        start(workflow, in: path, request: "Nouveau commit \(hash.prefix(7)) : \(subject)")
    }

    // MARK: Sessions

    /// Called after each scan of the sessions: a session whose last turn just became Claude's finished answer starts
    /// the workflow of its repository, unless it is a workflow's own session.
    func sessionsScanned(_ sessions: [SessionSummary]) {
        let current = Dictionary(sessions.map { ($0.id, ($0.lastTurn, $0.lastActivity)) }, uniquingKeysWith: { first, _ in first })
        defer { turns = current }
        guard let previous = turns, let watchingSince else {
            watchingSince = Date()
            return
        }
        let workflowSessions = Set(store.workflowRuns.compactMap(\.sessionID))
        for session in sessions where session.lastTurn == .assistantFinished && !workflowSessions.contains(session.id) {
            // A short turn can start and end between two scans: a session not seen yet counts when it was active since.
            if let before = previous[session.id] {
                guard before.0 != .assistantFinished else {
                    continue
                }
            } else if session.lastActivity <= watchingSince {
                continue
            }
            let path = session.repositoryPath
            guard let workflow = WorkflowDocument.read(in: path), workflow.hasSteps, workflow.trigger?.startMode == .sessionEnd else {
                continue
            }
            var request = "La session « \(session.title) » vient de finir."
            if let reply = session.lastAssistantText, !reply.isEmpty {
                request += " Son dernier message : \(reply.prefix(600))"
            }
            start(workflow, in: path, request: request)
        }
    }

    // MARK: Starting

    private func start(_ workflow: Workflow, in path: String, request: String) {
        guard store.latestRun(in: path)?.isActive != true else {
            return
        }
        store.startRun(of: workflow, request: request, in: path)
    }

    private static func git(_ arguments: [String], in directory: String) async -> String? {
        await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = arguments
            process.currentDirectoryURL = URL(fileURLWithPath: directory)
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            do {
                try process.run()
            } catch {
                return nil
            }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                return nil
            }
            return String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        }.value
    }
}
