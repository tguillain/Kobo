import Foundation

public struct GitCheckoutChannel: UpdateChannel {
    private static let git = "/usr/bin/git"
    private static let shell = "/bin/zsh"
    private static let branch = "main"
    private static let remoteBranch = "origin/main"

    private let repository: URL
    private let installedCommit: @Sendable () -> String?
    private let runner: any CommandRunner

    public init(repository: URL, installedCommit: @escaping @Sendable () -> String?, runner: any CommandRunner = ProcessCommandRunner()) {
        self.repository = repository
        self.installedCommit = installedCommit
        self.runner = runner
    }

    public func latestUpdate() async throws -> AvailableUpdate? {
        _ = try await git("fetch", "--quiet", "origin", Self.branch)
        let remote = try await git("rev-parse", Self.remoteBranch)
        guard let installed = installedCommit() else {
            throw UpdateFailure("Install with scripts/install.sh to track updates")
        }
        guard installed != remote else {
            return nil
        }
        let count = try? await Int(git("rev-list", "--count", "\(installed)..\(Self.remoteBranch)"))
        guard count != 0 else {
            return nil
        }
        let subject = try await git("log", "-1", "--format=%s", Self.remoteBranch)
        return AvailableUpdate(identifier: remote, commitCount: count, latestSubject: subject)
    }

    public func install(_ update: AvailableUpdate, logFile: URL) async throws -> InstallOutcome {
        guard try await git("rev-parse", "--abbrev-ref", "HEAD") == Self.branch else {
            throw UpdateFailure("The repository isn't on \(Self.branch)")
        }
        guard try await git("status", "--porcelain").isEmpty else {
            throw UpdateFailure("The repository has local changes")
        }
        _ = try await git("merge", "--ff-only", Self.remoteBranch)
        let command = "nohup scripts/install.sh >> \(ShellQuoting.quoted(logFile.path)) 2>&1 &"
        _ = try await runner.run(Self.shell, ["-c", command], in: repository)
        return .restartsItself
    }

    private func git(_ arguments: String...) async throws -> String {
        try await runner.run(Self.git, arguments, in: repository)
    }
}
