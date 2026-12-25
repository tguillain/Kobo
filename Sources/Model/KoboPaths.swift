import Foundation

/// Where Kōbō reads Claude Code's sessions and keeps its own data.
/// KOBO_HOME points it at another home folder, used to take the README pictures on demo projects.
enum KoboPaths {
    static let home: URL = {
        if let override = ProcessInfo.processInfo.environment["KOBO_HOME"], !override.isEmpty {
            return URL(fileURLWithPath: override, isDirectory: true)
        }
        return FileManager.default.homeDirectoryForCurrentUser
    }()

    static let claudeProjects = home.appending(path: ".claude/projects")
    static let fileHistory = home.appending(path: ".claude/file-history")

    static let appSupport: URL = {
        let folder = home.appending(path: "Library/Application Support/Kobo")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        return folder
    }()

    /// The claude command: the native installer's place first, then Homebrew, npm and the login shell's PATH.
    static let claudeExecutable: URL = {
        #if KOBO_DEMO
        return DemoStage.claudeExecutable
        #else
        let realHome = FileManager.default.homeDirectoryForCurrentUser
        let candidates = [
            realHome.appending(path: ".local/bin/claude"),
            realHome.appending(path: ".claude/local/claude"),
            URL(fileURLWithPath: "/opt/homebrew/bin/claude"),
            URL(fileURLWithPath: "/usr/local/bin/claude"),
            realHome.appending(path: ".npm-global/bin/claude"),
        ]
        if let found = candidates.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) }) {
            return found
        }
        if let path = loginShellLookup(), FileManager.default.isExecutableFile(atPath: path) {
            return URL(fileURLWithPath: path)
        }
        return candidates[0]
        #endif
    }()

    private static func loginShellLookup() -> String? {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/bin/zsh")
        process.arguments = ["-lc", "command -v claude"]
        let output = Pipe()
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else {
            return nil
        }
        process.waitUntilExit()
        let text = String(decoding: output.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        return text.split(separator: "\n").last.map { $0.trimmingCharacters(in: .whitespaces) }
    }
}
