import AppKit
import SwiftUI

/// A command or skill Claude Code offers in a project, typed as « /name » at the start of a message.
struct SlashCommand: Identifiable, Hashable, Sendable {
    let name: String
    let description: String
    let argumentHint: String

    var id: String { name }

    /// Kōbō's own command: a mockup drawn by GPT, through Claude.
    static let mockup = SlashCommand(
        name: "maquette",
        description: "Faire dessiner une maquette de l'écran par GPT (Kōbō)",
        argumentHint: "<l'écran à dessiner>"
    )

    /// What « /maquette … » becomes when sent: a request Claude turns into a brief for GPT.
    static func expandingMockup(_ text: String) -> String {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard GPTDesigner.isAvailable, trimmed == "/maquette" || trimmed.hasPrefix("/maquette ") else {
            return text
        }
        let subject = trimmed.dropFirst("/maquette".count).trimmingCharacters(in: .whitespacesAndNewlines)
        return subject.isEmpty
            ? "Fais dessiner par GPT une maquette de l'écran sur lequel on travaille."
            : "Fais dessiner par GPT une maquette : \(subject)"
    }

    /// Commands that only make sense in Claude Code's own terminal, or that Kōbō does another way.
    private static let terminalOnly: Set<String> = [
        "clear", "color", "config", "output-style", "heapdump", "mcp", "model", "effort", "fast", "focus",
        "agents", "import", "reload-plugins", "reload-skills", "rename", "usage", "usage-credits", "extra-usage",
        "insights", "auto-mode-setup", "design-consent", "design-revoke", "list-agents", "team-onboarding",
        "__remote-workflow", "workflow-launch-exec", "autocompact", "doctor", "advisor", "ultrareview",
    ]

    /// Asks Claude Code, without sending any message, for the commands it offers in a folder.
    static func load(in folder: String) async -> [SlashCommand] {
        await withCheckedContinuation { continuation in
            let process = Process()
            process.executableURL = KoboPaths.claudeExecutable
            process.currentDirectoryURL = URL(fileURLWithPath: folder)
            process.arguments = ["-p", "--input-format", "stream-json", "--output-format", "stream-json", "--verbose", "--no-session-persistence"]
            var environment = ProcessInfo.processInfo.environment
            let localBin = KoboPaths.claudeExecutable.deletingLastPathComponent().path
            environment["PATH"] = ([localBin, "/opt/homebrew/bin", "/usr/local/bin"] + [environment["PATH"] ?? "/usr/bin:/bin"]).joined(separator: ":")
            environment.removeValue(forKey: "TERM_PROGRAM")
            process.environment = environment
            let input = Pipe()
            let output = Pipe()
            process.standardInput = input
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice

            let finish = OnceBox<[SlashCommand]> { commands in
                output.fileHandleForReading.readabilityHandler = nil
                if process.isRunning {
                    process.terminate()
                }
                continuation.resume(returning: commands)
            }
            output.fileHandleForReading.readabilityHandler = PipeLines.handler { line in
                guard let object = try? JSONSerialization.jsonObject(with: Data(line.utf8)) as? [String: Any],
                      object["type"] as? String == "control_response",
                      let response = (object["response"] as? [String: Any])?["response"] as? [String: Any],
                      let commands = response["commands"] as? [[String: Any]] else {
                    return
                }
                finish.run(commands.compactMap(parse))
            }
            do {
                try process.run()
                let request = #"{"type":"control_request","request_id":"kobo-commands","request":{"subtype":"initialize"}}"# + "\n"
                input.fileHandleForWriting.write(Data(request.utf8))
            } catch {
                finish.run([])
                return
            }
            DispatchQueue.global().asyncAfter(deadline: .now() + 15) {
                finish.run([])
            }
        }
    }

    private static func parse(_ object: [String: Any]) -> SlashCommand? {
        guard let name = object["name"] as? String, !terminalOnly.contains(name) else {
            return nil
        }
        var description = object["description"] as? String ?? ""
        if let ending = object["descriptionEnding"] as? String, description.hasSuffix(ending) {
            description = String(description.dropLast(ending.count))
        }
        return SlashCommand(name: name, description: description, argumentHint: object["argumentHint"] as? String ?? "")
    }

    /// The commands matching what follows the « / »: names that start with it first, then those that contain it.
    static func matching(_ query: String, in commands: [SlashCommand]) -> [SlashCommand] {
        let query = query.lowercased()
        guard !query.isEmpty else {
            return commands
        }
        let starts = commands.filter {
            $0.name.lowercased().hasPrefix(query) || $0.name.lowercased().split(separator: ":").last?.hasPrefix(query) == true
        }
        let contains = commands
            .filter { !starts.contains($0) && $0.name.lowercased().contains(query) }
            .sorted { $0.name.count < $1.name.count }
        return starts + contains
    }
}

/// Runs a closure once, whichever of several callers gets there first.
private final class OnceBox<Value>: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false
    private let action: (Value) -> Void

    init(_ action: @escaping (Value) -> Void) {
        self.action = action
    }

    func run(_ value: Value) {
        lock.lock()
        let first = !done
        done = true
        lock.unlock()
        if first {
            action(value)
        }
    }
}

/// The list over the composer while a message starts with « / »: arrows to move, Tab or Return to pick, Escape to close.
struct SlashCommandList: View {
    let commands: [SlashCommand]
    let selection: Int
    let isLoading: Bool
    let accent: Color
    let onPick: (SlashCommand) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if commands.isEmpty {
                Text(isLoading ? "Chargement des commandes…" : "Aucune commande ne correspond.")
                    .font(.callout)
                    .foregroundStyle(Theme.secondaryText)
                    .padding(14)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        // Each row is known by its command, not its place: a row moved by the filter must redraw.
                        VStack(alignment: .leading, spacing: 2) {
                            ForEach(Array(commands.enumerated()), id: \.element.id) { index, command in
                                row(command, isSelected: index == selection)
                                    .onTapGesture { onPick(command) }
                            }
                        }
                        .padding(6)
                    }
                    .onChange(of: selection) { _, index in
                        if commands.indices.contains(index) {
                            proxy.scrollTo(commands[index].id)
                        }
                    }
                }
            }
        }
        .frame(maxHeight: 280)
        .fixedSize(horizontal: false, vertical: true)
        .background(Theme.raised, in: .rect(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(.white.opacity(0.08)))
        .shadow(color: .black.opacity(0.35), radius: 18, y: 8)
    }

    private func row(_ command: SlashCommand, isSelected: Bool) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("/" + command.name)
                .font(.system(size: 13, weight: .semibold, design: .monospaced))
                .lineLimit(1)
                .layoutPriority(1)
            if !command.argumentHint.isEmpty {
                Text(command.argumentHint)
                    .font(.system(size: 12, design: .monospaced))
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(1)
            }
            Text(command.description)
                .font(.system(size: 12))
                .foregroundStyle(Theme.secondaryText)
                .lineLimit(1)
                .truncationMode(.tail)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(isSelected ? accent.opacity(0.28) : .clear, in: .rect(cornerRadius: 10, style: .continuous))
        .contentShape(.rect)
    }
}

/// While the command list is open, catches the keys that drive it before the text field sees them.
struct SlashKeysMonitor: NSViewRepresentable {
    enum Key {
        case up, down, pick, close
    }

    let isActive: Bool
    let onKey: (Key) -> Void

    final class Coordinator {
        var monitor: Any?
        var isActive = false
        var onKey: (Key) -> Void = { _ in }
        weak var view: NSView?

        deinit {
            if let monitor {
                NSEvent.removeMonitor(monitor)
            }
        }
    }

    func makeCoordinator() -> Coordinator {
        Coordinator()
    }

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let coordinator = context.coordinator
        coordinator.view = view
        coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak coordinator] event in
            guard let coordinator, coordinator.isActive, event.window === coordinator.view?.window,
                  event.modifierFlags.intersection([.command, .option, .control]).isEmpty else {
                return event
            }
            let key: Key? = switch event.keyCode {
            case 126: .up
            case 125: .down
            case 48, 36, 76: .pick
            case 53: .close
            default: nil
            }
            guard let key else {
                return event
            }
            coordinator.onKey(key)
            return nil
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.isActive = isActive
        context.coordinator.onKey = onKey
    }
}
