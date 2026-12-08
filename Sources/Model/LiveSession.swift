import Foundation
import Observation

/// A tool Claude asks to use, waiting for the user's answer in the session window.
struct PermissionRequest: Identifiable, @unchecked Sendable {
    let id: String
    let toolName: String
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

    private(set) var isRunning = false
    private(set) var isBusy = false
    private(set) var permissions: [PermissionRequest] = []
    private(set) var lastError: String?
    private(set) var lastTurnEnded: Date?

    @ObservationIgnored private var process: Process?
    @ObservationIgnored private var input: FileHandle?

    static let claudeExecutable = FileManager.default.homeDirectoryForCurrentUser.appending(path: ".local/bin/claude")

    init(sessionID: String, projectPath: String) {
        self.sessionID = sessionID
        self.projectPath = projectPath
    }

    var needsAnswer: Bool {
        !permissions.isEmpty
    }

    /// Sends a message, starting the process first if needed. `resume` is false only for a session whose file doesn't exist yet.
    func send(_ text: String, resume: Bool) {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            return
        }
        if !isRunning {
            do {
                try launch(resume: resume)
            } catch {
                lastError = "Impossible de lancer Claude Code : \(error.localizedDescription)"
                return
            }
        }
        lastError = nil
        isBusy = true
        write(["type": "user", "message": ["role": "user", "content": trimmed]])
    }

    func allow(_ request: PermissionRequest, always: Bool = false) {
        var response: [String: Any] = ["behavior": "allow", "updatedInput": request.input]
        if always, !request.suggestions.isEmpty {
            response["updatedPermissions"] = request.suggestions
        }
        answer(request, with: response)
    }

    func deny(_ request: PermissionRequest) {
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
    }

    private func answer(_ request: PermissionRequest, with response: [String: Any]) {
        permissions.removeAll { $0.id == request.id }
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
        // Kōbō's « prochaine étape » box: the tool, allowed without asking, and when to use it.
        var systemPrompt = NextStepServer.instructions
        if !resume, let appendedPrompt, !appendedPrompt.isEmpty {
            systemPrompt += "\n\n" + appendedPrompt
        }
        process.arguments? += [
            "--mcp-config", NextStepServer.mcpConfig,
            "--allowedTools", NextStepServer.fullToolName,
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
            Task { @MainActor in
                self?.didTerminate(status: status)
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

    @ObservationIgnored private var outputs: [FileHandle] = []
    @ObservationIgnored private var lastErrorLine: String?

    private func didTerminate(status: Int32) {
        guard process != nil else {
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
            permissions.append(PermissionRequest(
                id: requestID,
                toolName: (request["display_name"] as? String) ?? (request["tool_name"] as? String) ?? "Outil",
                input: (request["input"] as? [String: Any]) ?? [:],
                description: request["description"] as? String,
                suggestions: (request["permission_suggestions"] as? [Any]) ?? []
            ))
        case "control_cancel_request":
            if let requestID = object["request_id"] as? String {
                permissions.removeAll { $0.id == requestID }
            }
        case "result":
            isBusy = false
            permissions = []
            lastTurnEnded = Date()
            if object["is_error"] as? Bool == true, let message = object["result"] as? String {
                lastError = message
            }
        default:
            return
        }
    }
}

/// Splits a pipe's output into lines as it arrives, keeping a partial last line until its end comes.
private final class PipeLines: @unchecked Sendable {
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
