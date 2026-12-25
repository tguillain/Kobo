import Foundation

/// Runs the `git` command and waits for its answer.
enum Git {
    struct Output: Sendable {
        let status: Int32
        let text: String
        let error: String

        var succeeded: Bool { status == 0 }
        var message: String {
            let message = error.isEmpty ? text : error
            return message.isEmpty ? "git a échoué (code \(status))." : message
        }
    }

    static func runChecked(_ arguments: [String], in directory: String) async throws {
        let output = await run(arguments, in: directory)
        guard output.succeeded else {
            throw WorktreeError.git(output.message)
        }
    }

    static func run(_ arguments: [String], in directory: String) async -> Output {
        await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = arguments
            process.currentDirectoryURL = URL(fileURLWithPath: directory)
            let out = Pipe()
            let err = Pipe()
            process.standardOutput = out
            process.standardError = err
            do {
                try process.run()
            } catch {
                return Output(status: -1, text: "", error: error.localizedDescription)
            }
            let text = out.fileHandleForReading.readDataToEndOfFile()
            let error = err.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return Output(
                status: process.terminationStatus,
                text: String(decoding: text, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines),
                error: String(decoding: error, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            )
        }.value
    }
}
