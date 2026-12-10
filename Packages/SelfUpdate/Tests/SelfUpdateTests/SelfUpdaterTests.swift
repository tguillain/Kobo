import Foundation
import Testing
@testable import SelfUpdate

private final class FakeRunner: CommandRunner, @unchecked Sendable {
    private let lock = NSLock()
    private var responses: [String: Result<String, CommandFailure>]
    private(set) var commands: [String] = []

    init(_ responses: [String: Result<String, CommandFailure>]) {
        self.responses = responses
    }

    func run(_ executable: String, _ arguments: [String], in directory: URL) async throws -> String {
        let command = arguments.joined(separator: " ")
        lock.withLock { commands.append(command) }
        return try (responses[command] ?? .success("")).get()
    }

    var recorded: [String] {
        lock.withLock { commands }
    }
}

@MainActor
struct SelfUpdaterTests {
    private static let repository = URL(fileURLWithPath: "/tmp/island")

    private func updater(installed: String?, _ responses: [String: Result<String, CommandFailure>]) -> (SelfUpdater, FakeRunner) {
        let runner = FakeRunner(responses)
        return (SelfUpdater(repository: Self.repository, installedCommit: { installed }, runner: runner), runner)
    }

    @Test func reportsUpToDateWhenInstalledMatchesRemote() async {
        let (updater, _) = updater(installed: "abc123", ["rev-parse origin/main": .success("abc123")])

        await updater.check()

        #expect(updater.status == .upToDate)
    }

    @Test func reportsAndAnnouncesNewCommitsOnce() async {
        let (updater, _) = updater(installed: "abc123", [
            "rev-parse origin/main": .success("def456"),
            "rev-list --count abc123..origin/main": .success("3"),
            "log -1 --format=%s origin/main": .success("Add battery"),
        ])
        var announced: [AvailableUpdate] = []
        updater.onUpdateFound = { announced.append($0) }

        await updater.check()
        await updater.check()

        let update = AvailableUpdate(identifier: "def456", commitCount: 3, latestSubject: "Add battery")
        #expect(updater.status == .available(update))
        #expect(update.summary == "3 new commits · Add battery")
        #expect(announced == [update])
    }

    @Test func asksForTheInstallScriptWhenNoCommitWasRecorded() async {
        let (updater, _) = updater(installed: nil, ["rev-parse origin/main": .success("def456")])

        await updater.check()

        #expect(updater.status == .failed("Install with scripts/install.sh to track updates"))
    }

    @Test func refusesToInstallOverLocalChanges() async {
        let (updater, runner) = updater(installed: "abc123", [
            "rev-parse origin/main": .success("def456"),
            "rev-list --count abc123..origin/main": .success("1"),
            "rev-parse --abbrev-ref HEAD": .success("main"),
            "status --porcelain": .success(" M README.md"),
        ])
        await updater.check()

        await updater.install(logFile: URL(fileURLWithPath: "/tmp/update.log"))

        #expect(updater.status == .failed("The repository has local changes"))
        #expect(!runner.recorded.contains("merge --ff-only origin/main"))
    }

    @Test func fastForwardsAndLaunchesTheInstallScript() async {
        let (updater, runner) = updater(installed: "abc123", [
            "rev-parse origin/main": .success("def456"),
            "rev-list --count abc123..origin/main": .success("1"),
            "rev-parse --abbrev-ref HEAD": .success("main"),
        ])
        await updater.check()

        await updater.install(logFile: URL(fileURLWithPath: "/tmp/update.log"))

        #expect(updater.status == .installing)
        #expect(runner.recorded.suffix(2) == ["merge --ff-only origin/main", "-c nohup scripts/install.sh >> '/tmp/update.log' 2>&1 &"])
    }

    @Test func reportsGitFailures() async {
        let (updater, _) = updater(installed: "abc123", ["fetch --quiet origin main": .failure(CommandFailure(output: "Could not resolve host"))])

        await updater.check()

        #expect(updater.status == .failed("Could not resolve host"))
    }
}
