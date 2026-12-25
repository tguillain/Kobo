import Foundation
import GitWorktrees
import Observation
import Permissions

/// One run of a project's workflow: Kōbō goes from block to block along the links. Claude's steps share one
/// session, in a worktree of its own; checks and actions that are plain commands run in that folder; the steps
/// where the user validates come as a permission request of that session, so Island shows them too.
@Observable
@MainActor
final class WorkflowRun: Identifiable {
    enum StepState {
        case running
        case needsYou
        case done
        case failed
        case skipped
    }

    enum Status: Equatable {
        case running
        case finished
        case failed(String)
        case stopped
    }

    struct Entry: Identifiable {
        let id = UUID()
        let date = Date()
        let blockID: UUID?
        let text: String
        var isFailure = false
    }

    let id = UUID()
    let repositoryPath: String
    let workflow: Workflow
    let request: String
    let startedAt = Date()
    private(set) var endedAt: Date?
    private(set) var status: Status = .running
    private(set) var states: [UUID: StepState] = [:]
    /// What each step gave: Claude's last message, the AI's text, a command's output.
    private(set) var outputs: [UUID: String] = [:]
    private(set) var log: [Entry] = []
    private(set) var currentBlockID: UUID?
    /// The session Claude's steps run in, created with the run when the workflow has any.
    private(set) var sessionID: String?
    /// Where the run works: its worktree, or the project itself when it isn't a Git repository.
    let workingPath: String
    let worktreeName: String?

    @ObservationIgnored private unowned let store: SessionStore
    @ObservationIgnored private var task: Task<Void, Never>?
    @ObservationIgnored private var hasSentToClaude = false
    @ObservationIgnored private var validationAnswer: Bool?

    init(workflow: Workflow, request: String, repositoryPath: String, store: SessionStore) {
        self.workflow = workflow
        self.request = request
        self.repositoryPath = repositoryPath
        self.store = store
        let isRepository = FileManager.default.fileExists(atPath: URL(fileURLWithPath: repositoryPath).appending(path: ".git").path)
        if isRepository {
            let name = "kobo-wf-" + UUID().uuidString.lowercased().prefix(6)
            worktreeName = name
            workingPath = Worktrees.path(repositoryPath: repositoryPath, name: name)
        } else {
            worktreeName = nil
            workingPath = repositoryPath
        }
        if workflow.blocks.contains(where: { !$0.isDisabled && Self.needsClaude($0) }) {
            sessionID = store.newWorkflowSession(in: workingPath, repositoryPath: repositoryPath, prompt: instructions)
            live?.onPermissionAnswer = { [weak self] request, allowed in
                if request.isValidation {
                    self?.validationAnswer = allowed
                    self?.reportToIsland()
                }
            }
            live?.onPermissionRequest = { [weak self] request in
                if request.isValidation {
                    self?.reportToIsland(waitingForYou: true)
                }
            }
        }
    }

    var live: LiveSession? {
        sessionID.flatMap { store.live[$0] }
    }

    var isActive: Bool {
        status == .running
    }

    var hasFailed: Bool {
        if case .failed = status { true } else { false }
    }

    /// Where the run is, in a line: « Correction de bug, étape « Tests OK ? » ».
    var shortDescription: String {
        let step = currentBlock.map { "« \($0.title) »" }
        if hasFailed {
            return "\(workflow.name), " + (step.map { "échec à l'étape \($0)" } ?? "échec au départ")
        }
        return "\(workflow.name), " + (step.map { "étape \($0)" } ?? "démarrage")
    }

    /// The validation the run waits for, to answer from the workflow window as well.
    var pendingValidation: PermissionRequest? {
        live?.permissions.first { $0.isValidation }
    }

    var currentBlock: WorkflowBlock? {
        currentBlockID.flatMap(workflow.block)
    }

    func state(of blockID: UUID) -> StepState? {
        if blockID == currentBlockID, status == .running, pendingValidation != nil {
            return .needsYou
        }
        return states[blockID]
    }

    func start() {
        guard task == nil else {
            return
        }
        task = Task { [weak self] in
            await self?.run()
        }
    }

    func stop() {
        guard isActive else {
            return
        }
        task?.cancel()
        if let live, live.isBusy {
            if let validation = pendingValidation {
                live.deny(validation)
            }
            live.interrupt()
        }
        if let currentBlockID, states[currentBlockID] == .running {
            states[currentBlockID] = .failed
        }
        finish(.stopped)
        note("Arrêté.", block: nil)
    }

    // MARK: Running

    private enum Outcome {
        case success(String)
        case failure(String)
        case refused
    }

    private func run() async {
        if let worktreeName {
            do {
                _ = try await Worktrees.create(repositoryPath: repositoryPath, name: worktreeName)
                note("Copie de travail \(worktreeName) créée.", block: nil)
            } catch {
                finish(.failed("Impossible de créer la copie de travail : \(error.localizedDescription)"))
                return
            }
        }
        var current = workflow.orderedBlocks.first?.id
        var previous: String? = nil
        var attempts: [String: Int] = [:]
        while let blockID = current, let block = workflow.block(blockID) {
            guard !Task.isCancelled, isActive else {
                return
            }
            currentBlockID = blockID
            if !block.isDisabled {
                reportToIsland()
            }
            if block.isDisabled || ([.check, .action].contains(block.kind) && block.detail.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty) {
                if !block.isDisabled {
                    note("Rien à lancer : étape passée.", block: nil)
                }
                states[blockID] = .skipped
                current = workflow.next(of: blockID).first
                continue
            }
            states[blockID] = .running
            let outcome = await execute(block, previous: previous)
            guard !Task.isCancelled, isActive else {
                return
            }
            switch outcome {
            case .success(let output):
                states[blockID] = .done
                outputs[blockID] = output
                note(output.isEmpty ? "Fait." : output, block: blockID)
                previous = output
                current = workflow.next(of: blockID).first
            case .failure(let reason):
                states[blockID] = .failed
                outputs[blockID] = reason
                note(reason, block: blockID, failure: true)
                if let link = workflow.links.first(where: { $0.from == blockID && $0.onFailure }),
                   attempts[link.id, default: 0] < link.retries {
                    attempts[link.id, default: 0] += 1
                    let target = workflow.block(link.to)?.title ?? ""
                    note("Retour à « \(target) », essai \(attempts[link.id]!) sur \(link.retries).", block: nil)
                    previous = "L'étape « \(block.title) » a échoué : \(reason)\nCorrige le problème."
                    current = link.to
                } else {
                    finish(.failed("« \(block.title) » a échoué : \(reason)"))
                    return
                }
            case .refused:
                states[blockID] = .failed
                note("Tu as refusé.", block: blockID, failure: true)
                finish(.failed("Tu as refusé « \(block.title) »."))
                return
            }
        }
        currentBlockID = nil
        finish(.finished)
    }

    private func execute(_ block: WorkflowBlock, previous: String?) async -> Outcome {
        let detail = block.detail.trimmingCharacters(in: .whitespacesAndNewlines)
        switch block.kind {
        case .trigger:
            return .success(request)

        case .claude:
            var message: String
            if detail.hasPrefix("/") {
                // A slash command: the run's request goes along the first time Claude hears of it.
                message = hasSentToClaude ? detail : "\(detail) \(request)"
            } else {
                message = "Étape « \(block.title) » : \(detail.isEmpty ? block.title : detail)"
                if !hasSentToClaude {
                    message += "\n\nDemande de départ : \(request)"
                }
            }
            if let previous, !previous.isEmpty, !(lastKind == .claude) {
                message += "\n\nRésultat de l'étape précédente :\n\(previous)"
            }
            return await claudeTurn(message)

        case .localAI:
            guard store.ai.isReady else {
                return .failure(store.ai.statusText ?? "L'IA locale n'est pas disponible.")
            }
            let journal = Workflow.normalized(detail).contains("journal")
                ? ProjectJournal(store: store, repositoryPath: repositoryPath).prompt
                : nil
            do {
                let text = try await store.ai.runStep(instruction: detail.isEmpty ? block.title : detail, request: request, previous: previous, journal: journal)
                return .success(text)
            } catch {
                return .failure(error.localizedDescription)
            }

        case .check:
            if await Self.isCommand(detail) {
                let result = await Self.shell(detail, in: workingPath)
                return result.status == 0 ? .success(result.output) : .failure(result.output.isEmpty ? "La commande a échoué (code \(result.status))." : result.output)
            }
            guard let live else {
                return .failure("Ce contrôle n'est pas une commande, et le workflow n'a pas de session Claude.")
            }
            live.lastCheckReport = nil
            var message = """
                Contrôle « \(block.title) » : \(detail.isEmpty ? block.title : detail).
                Vérifie-le en lançant ce qu'il faut, sans rien modifier, puis appelle l'outil \(NextStepServer.fullCheckToolName) avec ton verdict.
                """
            if let previous, !previous.isEmpty, lastKind != .claude {
                message += "\n\nRésultat de l'étape précédente :\n\(previous)"
            }
            let turn = await claudeTurn(message)
            if case .failure = turn {
                return turn
            }
            guard let report = live.lastCheckReport else {
                return .failure("Claude n'a pas donné de verdict.")
            }
            return report.passed ? .success(report.summary) : .failure(report.summary)

        case .human:
            guard let live else {
                return .failure("L'étape de validation a besoin d'une session Claude.")
            }
            validationAnswer = nil
            var message = """
                Validation « \(block.title) » : l'utilisateur doit valider \(detail.isEmpty ? "l'étape précédente" : detail).
                Résume-lui en quelques phrases ce qu'il valide, puis appelle l'outil \(NextStepServer.fullValidationToolName) avec ce résumé. Ne fais rien d'autre.
                """
            if let previous, !previous.isEmpty, lastKind != .claude {
                message += "\n\nCe qu'il valide :\n\(previous)"
            }
            var turn = await claudeTurn(message)
            if validationAnswer == nil, !Task.isCancelled, isActive {
                turn = await claudeTurn("Appelle maintenant l'outil \(NextStepServer.fullValidationToolName), l'utilisateur attend.")
            }
            switch validationAnswer {
            case true?:
                return .success(previous ?? "Validé.")
            case false?:
                return .refused
            case nil:
                if case .failure = turn {
                    return turn
                }
                return .failure("Claude n'a pas demandé la validation.")
            }

        case .action:
            if Workflow.normalized(detail).hasPrefix("git merge"), worktreeName != nil {
                return await mergeWorktree()
            }
            if await Self.isCommand(detail) {
                let result = await Self.shell(detail, in: workingPath)
                return result.status == 0 ? .success(result.output) : .failure(result.output.isEmpty ? "La commande a échoué (code \(result.status))." : result.output)
            }
            return await claudeTurn("Action « \(block.title) » : \(detail.isEmpty ? block.title : detail)")
        }
    }

    /// The kind of the step that ran last, to know whether Claude already saw its result.
    private var lastKind: WorkflowBlockKind? {
        let done = log.compactMap(\.blockID).last
        return done.flatMap(workflow.block)?.kind
    }

    private func claudeTurn(_ message: String) async -> Outcome {
        guard let live else {
            return .failure("Pas de session Claude pour cette étape.")
        }
        let result = await live.sendAndWait(message, resume: hasSentToClaude)
        hasSentToClaude = true
        return result.isError ? .failure(result.text.isEmpty ? "Claude s'est arrêté sur une erreur." : result.text) : .success(result.text)
    }

    private func mergeWorktree() async -> Outcome {
        guard let worktreeName else {
            return .failure("Ce workflow n'a pas de copie de travail.")
        }
        let state = await Worktrees.state(repositoryPath: repositoryPath, name: worktreeName)
        guard let status = state.status else {
            return .failure(state == .missing ? "La copie de travail n'existe plus." : state.summary)
        }
        guard status.hasWork else {
            return .success("Rien à fusionner : \(status.summary.lowercased()).")
        }
        do {
            try await Worktrees.merge(status, title: "\(workflow.name) : \(request.prefix(60))")
            return .success("Fusionné dans \(status.baseBranch).")
        } catch {
            return .failure(error.localizedDescription)
        }
    }

    private func finish(_ status: Status) {
        guard self.status == .running else {
            return
        }
        self.status = status
        endedAt = Date()
        if case .failed(let reason) = status {
            note(reason, block: nil, failure: true)
        }
        store.workflowFinished(self)
        reportToIsland()
    }

    // MARK: Island

    /// Tells Island, the notch app, where the run is. Nothing happens when Island isn't running.
    private func reportToIsland(waitingForYou: Bool = false) {
        let steps = workflow.orderedBlocks.filter { $0.kind != .trigger && !$0.isDisabled }
        let status: String = switch self.status {
        case .running: waitingForYou ? "needs_you" : "running"
        case .finished: "finished"
        case .failed: "failed"
        case .stopped: "stopped"
        }
        var event: [String: Any] = [
            "run_id": id.uuidString,
            "workflow": workflow.name,
            "project": URL(fileURLWithPath: repositoryPath).lastPathComponent,
            "repository_path": repositoryPath,
            "status": status,
            "step_count": steps.count,
        ]
        if let block = currentBlock, block.kind != .trigger {
            event["step"] = block.title
            event["step_index"] = (steps.firstIndex { $0.id == block.id } ?? 0) + 1
        }
        if case .failed(let reason) = self.status {
            event["message"] = reason
        }
        event["session_id"] = sessionID
        IslandReporter.post(event)
    }

    private func note(_ text: String, block: UUID?, failure: Bool = false) {
        log.append(Entry(blockID: block, text: text, isFailure: failure))
    }

    private var instructions: String {
        """
        Tu fais tourner le workflow « \(workflow.name) » de ce projet. Kōbō t'envoie les étapes une par une : \
        fais seulement l'étape demandée, puis termine ton tour par un message court qui dit ce que tu as fait. \
        Pour une étape de contrôle, donne ton verdict avec \(NextStepServer.fullCheckToolName). \
        Pour une étape de validation, appelle \(NextStepServer.fullValidationToolName) : l'utilisateur répond depuis Kōbō. \
        Pendant le workflow, n'appelle pas \(NextStepServer.fullToolName) : Kōbō montre lui-même où en est le workflow.
        """
    }

    // MARK: Commands

    /// A step whose detail starts with a program found on the PATH runs as a command; otherwise Claude does it.
    private static func needsClaude(_ block: WorkflowBlock) -> Bool {
        switch block.kind {
        case .claude, .human: true
        case .check, .action: !looksLikeCommand(block.detail)
        case .trigger, .localAI: false
        }
    }

    /// A quick guess before the run, without asking the shell: a lowercase first word with no accent.
    private static func looksLikeCommand(_ detail: String) -> Bool {
        guard let first = detail.split(separator: " ").first else {
            return false
        }
        return first == first.lowercased() && first.allSatisfy { $0.isASCII }
    }

    private static func isCommand(_ detail: String) async -> Bool {
        guard looksLikeCommand(detail), let first = detail.split(separator: " ").first else {
            return false
        }
        return await shell("command -v \(first)", in: NSHomeDirectory()).status == 0
    }

    private static func shell(_ command: String, in directory: String) async -> (status: Int32, output: String) {
        await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/bin/zsh")
            process.arguments = ["-lc", command]
            process.currentDirectoryURL = URL(fileURLWithPath: directory)
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = pipe
            process.standardInput = FileHandle.nullDevice
            do {
                try process.run()
            } catch {
                return (-1, error.localizedDescription)
            }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            let lines = String(decoding: data, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
                .split(separator: "\n", omittingEmptySubsequences: false)
            return (process.terminationStatus, lines.suffix(40).joined(separator: "\n"))
        }.value
    }
}

// MARK: History

/// What is kept of a finished run once the app quits: its outcome and what each step gave.
struct WorkflowRunRecord: Codable, Identifiable {
    struct Step: Codable {
        let title: String
        let kind: WorkflowBlockKind
        let outcome: String
        let output: String?
    }

    let id: UUID
    let repositoryPath: String
    let workflowName: String
    let request: String
    let startedAt: Date
    let endedAt: Date
    /// « Terminé », « Arrêté », or why it failed.
    let outcome: String
    let succeeded: Bool
    let sessionID: String?
    let steps: [Step]
}

extension WorkflowRun {
    var record: WorkflowRunRecord {
        let outcome: String = switch status {
        case .running: "En cours"
        case .finished: "Terminé"
        case .stopped: "Arrêté"
        case .failed(let reason): reason
        }
        return WorkflowRunRecord(
            id: id,
            repositoryPath: repositoryPath,
            workflowName: workflow.name,
            request: request,
            startedAt: startedAt,
            endedAt: endedAt ?? Date(),
            outcome: outcome,
            succeeded: status == .finished,
            sessionID: sessionID,
            steps: workflow.orderedBlocks.compactMap { block in
                guard let state = states[block.id] else {
                    return nil
                }
                let outcome = switch state {
                case .done: "fait"
                case .failed: "échoué"
                case .skipped: "passé"
                case .running, .needsYou: "interrompu"
                }
                return WorkflowRunRecord.Step(title: block.title, kind: block.kind, outcome: outcome, output: outputs[block.id].map { String($0.prefix(2000)) })
            }
        )
    }
}

/// The runs of every project, kept in the app's support folder, the newest last, a few per project.
@MainActor
final class WorkflowHistory {
    private(set) var records: [WorkflowRunRecord] = []
    private let fileURL: URL
    private static let perProject = 20

    init() {
        let folder = KoboPaths.appSupport
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        fileURL = folder.appending(path: "workflow-runs.json")
        if let data = try? Data(contentsOf: fileURL) {
            records = (try? JSONDecoder().decode([WorkflowRunRecord].self, from: data)) ?? []
        }
    }

    func records(in repositoryPath: String) -> [WorkflowRunRecord] {
        records.filter { $0.repositoryPath == repositoryPath }.reversed()
    }

    func add(_ record: WorkflowRunRecord) {
        records.removeAll { $0.id == record.id }
        records.append(record)
        let mine = records.filter { $0.repositoryPath == record.repositoryPath }
        if mine.count > Self.perProject {
            let dropped = Set(mine.prefix(mine.count - Self.perProject).map(\.id))
            records.removeAll { dropped.contains($0.id) }
        }
        if let data = try? JSONEncoder().encode(records) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
