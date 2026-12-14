import Foundation
import Observation

/// A tool Claude asks to use, waiting for the user's answer in the session window.
struct PermissionRequest: Identifiable, @unchecked Sendable {
    let id: String
    let toolName: String
    /// The tool's own name, `mcp__kobo__request_validation` for a workflow validation.
    var rawToolName = ""
    let input: [String: Any]
    let description: String?
    let suggestions: [Any]

    var summary: String? {
        for key in ["command", "file_path", "url", "pattern", "query", "path"] {
            if let value = input[key] as? String, !value.isEmpty {
                return value
            }
        }
        return nil
    }

    var explanation: String? {
        (input["description"] as? String) ?? description
    }

    /// A workflow step waiting for the user's go-ahead rather than a tool to allow.
    var isValidation: Bool {
        rawToolName == NextStepServer.fullValidationToolName
    }

    var validationSummary: String {
        (input["summary"] as? String) ?? ""
    }
}

/// How a turn ended, for a workflow waiting on it.
struct TurnResult {
    var text: String
    var isError: Bool
}

/// A check's verdict, as Claude gave it with `report_check`.
struct CheckReport {
    var passed: Bool
    var summary: String
}

/// One `claude` process driven over stream-json: sends the user's messages and answers its permission requests.
/// The conversation itself is still read from the session file, which the process keeps writing.
@Observable
@MainActor
final class LiveSession {
    let sessionID: String
    let projectPath: String
    /// For a new session: run it in its own Git worktree with this name.
    var worktreeName: String?
    /// For a new session: text added to Claude's system prompt, the project journal.
    var appendedPrompt: String?
    /// The permission mode Claude Code runs in (`auto`, `acceptEdits`…); nil keeps Claude Code's own default.
    /// For a resumed session, the mode it last ran in is read from `sessionFile` when this is nil.
    var permissionMode: String?
    /// The model and effort chosen in Kōbō (`opus`, `high`…); nil keeps Claude Code's own.
    /// A change while the process runs takes effect with the next message, which restarts it on the same conversation.
    var model: String?
    var effort: String?
    @ObservationIgnored private var launchedWith: (model: String?, effort: String?)?
    var sessionFile: URL?
    /// For a workflow's session: tools that must still be asked for, whatever the mode.
    var alwaysAskTools: [String] = []
    /// For a workflow's session: tools allowed without asking, besides the « prochaine étape » box.
    var extraAllowedTools: [String] = []
    /// Called when the user answers a permission request: the request and whether it was allowed.
    @ObservationIgnored var onPermissionAnswer: ((PermissionRequest, Bool) -> Void)?
    /// Called when Claude asks for a permission.
    @ObservationIgnored var onPermissionRequest: ((PermissionRequest) -> Void)?

    /// The last verdict Claude gave with `report_check`; a workflow clears it before a check.
    var lastCheckReport: CheckReport?

    private(set) var isRunning = false
    private(set) var isBusy = false
    private(set) var permissions: [PermissionRequest] = []
    private(set) var lastError: String?
    private(set) var lastTurnEnded: Date?

    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var input: FileHandle?

    static var claudeExecutable: URL { KoboPaths.claudeExecutable }

    init(sessionID: String, projectPath: String) {
        self.sessionID = sessionID
        self.projectPath = projectPath
    }

    var needsAnswer: Bool {
        !permissions.isEmpty
    }

    /// Sends a message, starting the process first if needed. `resume` is false only for a session whose file doesn't exist yet.
    func send(_ text: String, images: [MessageImage] = [], resume: Bool) {
        var trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty, !images.isEmpty {
            trimmed = images.count == 1 ? "Regarde cette image." : "Regarde ces images."
        }
        guard !trimmed.isEmpty else {
            return
        }
        let mustRelaunch = isRunning && (launchedWith?.model != model || launchedWith?.effort != effort)
        if mustRelaunch {
            stop()
        }
        if !isRunning {
            do {
                try launch(resume: resume || mustRelaunch)
            } catch {
                lastError = "Impossible de lancer Claude Code : \(error.localizedDescription)"
                return
            }
        }
        lastError = nil
        isBusy = true
        if images.isEmpty {
            write(["type": "user", "message": ["role": "user", "content": trimmed]])
        } else {
            let blocks: [[String: Any]] = images.map { image in
                ["type": "image", "source": ["type": "base64", "media_type": image.mediaType, "data": image.data.base64EncodedString()]]
            } + [["type": "text", "text": trimmed]]
            write(["type": "user", "message": ["role": "user", "content": blocks]])
        }
    }

    /// Sends a message and waits until Claude's turn ends.
    func sendAndWait(_ text: String, resume: Bool) async -> TurnResult {
        send(text, resume: resume)
        guard isRunning else {
            return TurnResult(text: lastError ?? "Claude Code n'a pas démarré.", isError: true)
        }
        return await withCheckedContinuation { continuation in
            turnWaiters.append(continuation)
        }
    }

    @ObservationIgnored private var turnWaiters: [CheckedContinuation<TurnResult, Never>] = []

    private func endTurn(_ result: TurnResult) {
        let waiters = turnWaiters
        turnWaiters = []
        for waiter in waiters {
            waiter.resume(returning: result)
        }
    }

    /// What happened that may need the user: Kōbō's store turns it into a notification.
    enum Attention {
        case permission(PermissionRequest)
        case turnEnded(text: String, isError: Bool)
        /// A permission was answered: its notification can go.
        case answered
    }

    @ObservationIgnored nonisolated(unsafe) static var attentionHandler: (@MainActor (LiveSession, Attention) -> Void)?

    func allow(_ request: PermissionRequest, always: Bool = false) {
        onPermissionAnswer?(request, true)
        var response: [String: Any] = ["behavior": "allow", "updatedInput": request.input]
        if always, !request.suggestions.isEmpty {
            response["updatedPermissions"] = request.suggestions
        }
        answer(request, with: response)
    }

    func deny(_ request: PermissionRequest) {
        onPermissionAnswer?(request, false)
        answer(request, with: ["behavior": "deny", "message": "L'utilisateur a refusé depuis Kōbō."])
    }

    func interrupt() {
        guard isRunning else {
            return
        }
        write(["type": "control_request", "request_id": UUID().uuidString, "request": ["subtype": "interrupt"]])
    }

    func stop() {
        for output in outputs {
            output.readabilityHandler = nil
        }
        outputs = []
        try? input?.close()
        process?.terminate()
        process = nil
        input = nil
        isRunning = false
        isBusy = false
        permissions = []
        endTurn(TurnResult(text: "La session a été arrêtée.", isError: true))
    }

    private func answer(_ request: PermissionRequest, with response: [String: Any]) {
        permissions.removeAll { $0.id == request.id }
        Self.attentionHandler?(self, .answered)
        write([
            "type": "control_response",
            "response": ["subtype": "success", "request_id": request.id, "response": response],
        ])
    }

    private func launch(resume: Bool) throws {
        let process = Process()
        process.executableURL = Self.claudeExecutable
        process.currentDirectoryURL = URL(fileURLWithPath: projectPath)
        process.arguments = [
            "-p",
            "--input-format", "stream-json",
            "--output-format", "stream-json",
            "--verbose",
            "--permission-prompt-tool", "stdio",
            resume ? "--resume" : "--session-id", sessionID,
        ]
        if !resume, let worktreeName {
            process.arguments? += ["--worktree", worktreeName]
        }
        // Resumed in the mode it ran in, so a session started in Claude Desktop in auto mode doesn't ask for everything here.
        let mode = permissionMode ?? (resume ? sessionFile.flatMap(Self.lastPermissionMode(in:)) : nil)
        if let mode, mode != "default", mode != "manual" {
            process.arguments? += ["--permission-mode", mode]
        }
        if let model {
            process.arguments? += ["--model", model]
        }
        if let effort {
            process.arguments? += ["--effort", effort]
        }
        launchedWith = (model, effort)
        if !alwaysAskTools.isEmpty,
           let settings = try? JSONSerialization.data(withJSONObject: ["permissions": ["ask": alwaysAskTools]]) {
            process.arguments? += ["--settings", String(decoding: settings, as: UTF8.self)]
        }
        // Kōbō's « prochaine étape » box: the tool, allowed without asking, and when to use it.
        var systemPrompt = NextStepServer.instructions
        var allowedTools = [NextStepServer.fullToolName] + extraAllowedTools
        if GPTDesigner.isAvailable {
            systemPrompt += "\n\n" + GPTDesigner.instructions
            allowedTools.append(GPTDesigner.fullToolName)
        }
        if !resume, let appendedPrompt, !appendedPrompt.isEmpty {
            systemPrompt += "\n\n" + appendedPrompt
        }
        process.arguments? += [
            "--mcp-config", NextStepServer.mcpConfig,
            "--allowedTools", allowedTools.joined(separator: ","),
            "--append-system-prompt", systemPrompt,
        ]

        var environment = ProcessInfo.processInfo.environment
        let localBin = Self.claudeExecutable.deletingLastPathComponent().path
        environment["PATH"] = ([localBin, "/opt/homebrew/bin", "/usr/local/bin"] + [environment["PATH"] ?? "/usr/bin:/bin"]).joined(separator: ":")
        environment["__CFBundleIdentifier"] = Bundle.main.bundleIdentifier ?? "com.tguillain.kobo"
        environment.removeValue(forKey: "TERM_PROGRAM")
        process.environment = environment

        let stdin = Pipe()
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = stderr

        process.terminationHandler = { [weak self] finished in
            let status = finished.terminationStatus
            let id = ObjectIdentifier(finished)
            Task { @MainActor in
                self?.didTerminate(processID: id, status: status)
            }
        }

        try process.run()
        self.process = process
        input = stdin.fileHandleForWriting
        isRunning = true

        stdout.fileHandleForReading.readabilityHandler = PipeLines.handler { [weak self] line in
            Task { @MainActor in
                self?.handle(line: line)
            }
        }
        stderr.fileHandleForReading.readabilityHandler = PipeLines.handler { [weak self] line in
            Task { @MainActor in
                self?.lastErrorLine = line
            }
        }
        outputs = [stdout.fileHandleForReading, stderr.fileHandleForReading]
    }

    /// The last permission mode other than the default one in the session's file: a turn Kōbō once resumed without
    /// a mode wrote « default », and must not hide the mode the session was really running in.
    nonisolated static func lastPermissionMode(in file: URL) -> String? {
        guard let handle = try? FileHandle(forReadingFrom: file) else {
            return nil
        }
        defer { try? handle.close() }
        let size = (try? handle.seekToEnd()) ?? 0
        let window: UInt64 = 4 * 1024 * 1024
        try? handle.seek(toOffset: size > window ? size - window : 0)
        guard let data = try? handle.readToEnd() else {
            return nil
        }
        let text = String(decoding: data, as: UTF8.self)
        var end = text.endIndex
        while let range = text.range(of: #""permissionMode":""#, options: .backwards, range: text.startIndex..<end) {
            let rest = text[range.upperBound...]
            if let quote = rest.firstIndex(of: "\""), case let mode = String(rest[..<quote]), mode != "default" {
                return mode
            }
            end = range.lowerBound
        }
        return nil
    }

    @ObservationIgnored private var outputs: [FileHandle] = []
    @ObservationIgnored private var lastErrorLine: String?

    private func didTerminate(processID: ObjectIdentifier, status: Int32) {
        // A process stopped to relaunch with another model ends after its successor started: not this one's end.
        guard let current = process, ObjectIdentifier(current) == processID else {
            return
        }
        process = nil
        input = nil
        isRunning = false
        isBusy = false
        permissions = []
        if status != 0 {
            lastError = lastErrorLine ?? "Claude Code s'est arrêté (code \(status))."
        }
        endTurn(TurnResult(text: lastError ?? "Claude Code s'est arrêté.", isError: true))
    }

    private func write(_ object: [String: Any]) {
        guard let input, var data = try? JSONSerialization.data(withJSONObject: object) else {
            return
        }
        data.append(0x0A)
        do {
            try input.write(contentsOf: data)
        } catch {
            lastError = "La session ne répond plus."
        }
    }

    private func handle(line: String) {
        guard let data = line.data(using: .utf8),
              let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let type = object["type"] as? String else {
            return
        }
        switch type {
        case "control_request":
            guard let requestID = object["request_id"] as? String,
                  let request = object["request"] as? [String: Any],
                  request["subtype"] as? String == "can_use_tool" else {
                return
            }
            let permission = PermissionRequest(
                id: requestID,
                toolName: (request["display_name"] as? String) ?? (request["tool_name"] as? String) ?? "Outil",
                rawToolName: (request["tool_name"] as? String) ?? "",
                input: (request["input"] as? [String: Any]) ?? [:],
                description: request["description"] as? String,
                suggestions: (request["permission_suggestions"] as? [Any]) ?? []
            )
            permissions.append(permission)
            onPermissionRequest?(permission)
            Self.attentionHandler?(self, .permission(permission))
        case "control_cancel_request":
            if let requestID = object["request_id"] as? String {
                permissions.removeAll { $0.id == requestID }
            }
        case "assistant":
            let content = (object["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
            for part in content where part["type"] as? String == "tool_use" && part["name"] as? String == NextStepServer.fullCheckToolName {
                let input = part["input"] as? [String: Any] ?? [:]
                lastCheckReport = CheckReport(passed: input["passed"] as? Bool ?? false, summary: input["summary"] as? String ?? "")
            }
        case "result":
            isBusy = false
            permissions = []
            lastTurnEnded = Date()
            let isError = object["is_error"] as? Bool == true
            let text = object["result"] as? String ?? ""
            if isError {
                lastError = text
            }
            endTurn(TurnResult(text: text, isError: isError))
            Self.attentionHandler?(self, .turnEnded(text: text, isError: isError))
        default:
            return
        }
    }
}

/// Splits a pipe's output into lines as it arrives, keeping a partial last line until its end comes.
final class PipeLines: @unchecked Sendable {
    private let lock = NSLock()
    private var pending = Data()
    private let onLine: @Sendable (String) -> Void

    private init(onLine: @escaping @Sendable (String) -> Void) {
        self.onLine = onLine
    }

    static func handler(_ onLine: @escaping @Sendable (String) -> Void) -> @Sendable (FileHandle) -> Void {
        let splitter = PipeLines(onLine: onLine)
        return { handle in
            let chunk = handle.availableData
            if chunk.isEmpty {
                handle.readabilityHandler = nil
                return
            }
            for line in splitter.append(chunk) {
                onLine(line)
            }
        }
    }

    private func append(_ chunk: Data) -> [String] {
        lock.lock()
        defer { lock.unlock() }
        pending.append(chunk)
        var lines: [String] = []
        while let newline = pending.firstIndex(of: 0x0A) {
            let line = pending[pending.startIndex..<newline]
            pending.removeSubrange(pending.startIndex...newline)
            if !line.isEmpty, let text = String(data: line, encoding: .utf8) {
                lines.append(text)
            }
        }
        return lines
    }
}
