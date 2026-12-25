import Foundation

/// Reads, merges and removes the worktrees of a repository with the `git` command.
public enum Worktrees {
    private static let marker = "/.claude/worktrees/"

    /// The names of the worktrees Claude Code made in this repository and whose folder is still there.
    public static func names(in repositoryPath: String) async -> [String] {
        let output = await Git.run(["worktree", "list", "--porcelain"], in: repositoryPath)
        guard output.succeeded else {
            return []
        }
        // The list is that of every folder sharing the repository, which may be a worktree itself: only what is under
        // this one is its own.
        func comparable(_ path: String) -> String {
            URL(fileURLWithPath: path).resolvingSymlinksInPath().path.lowercased()
        }
        let folder = comparable(repositoryPath) + marker
        return output.text
            .split(separator: "\n")
            .compactMap { $0.hasPrefix("worktree ") ? String($0.dropFirst("worktree ".count)) : nil }
            .filter { comparable($0).hasPrefix(folder) && FileManager.default.fileExists(atPath: $0) }
            .map { URL(fileURLWithPath: $0).lastPathComponent }
    }

    public static func path(repositoryPath: String, name: String) -> String {
        URL(fileURLWithPath: repositoryPath).appending(path: ".claude/worktrees/\(name)").path
    }

    public static func state(repositoryPath: String, name: String) async -> WorktreeState {
        let path = path(repositoryPath: repositoryPath, name: name)
        guard FileManager.default.fileExists(atPath: path) else {
            return .missing
        }
        let head = await Git.run(["rev-parse", "--abbrev-ref", "HEAD"], in: path)
        let branch = head.text
        guard head.succeeded, !branch.isEmpty else {
            return .unreadable
        }
        guard branch != "HEAD" else {
            return .detached(await operation(in: path))
        }
        let base = await Git.run(["rev-parse", "--abbrev-ref", "HEAD"], in: repositoryPath).text
        let ahead = await Git.run(["rev-list", "--count", "\(base)..\(branch)"], in: repositoryPath).text
        let changes = await Git.run(["status", "--porcelain", "--untracked-files=all"], in: path).text.split(separator: "\n")
        // Against the commit the branch left from, so what moved on the base branch since then isn't counted.
        let origin = await Git.run(["merge-base", base, "HEAD"], in: path).text
        let differing = await Git.run(["diff", "--name-only", origin.isEmpty ? base : origin], in: path).text.split(separator: "\n")
        let untracked = changes.filter { $0.hasPrefix("??") }.count
        return .ready(WorktreeStatus(
            name: name,
            path: path,
            repositoryPath: repositoryPath,
            branch: branch,
            baseBranch: base,
            commitsAhead: Int(ahead) ?? 0,
            uncommittedFiles: changes.count,
            changedFiles: differing.count + untracked
        ))
    }

    /// What Git leaves out of its count and that goes with the folder: `.env`, build products. Files come first,
    /// then folders, which end with a « / ».
    public static func ignoredFiles(in worktree: WorktreeStatus) async -> [String] {
        let output = await Git.run(["status", "--porcelain", "-z", "--ignored=matching", "--untracked-files=all"], in: worktree.path)
        let paths = output.text.split(separator: "\0").compactMap { $0.hasPrefix("!! ") ? String($0.dropFirst(3)) : nil }
        return paths.filter { !$0.hasSuffix("/") }.sorted() + paths.filter { $0.hasSuffix("/") }.sorted()
    }

    /// Commits what is left in the worktree, then merges its branch into the repository's branch.
    /// On a conflict the merge is undone, so the repository is left exactly as it was. Nothing is done while a merge
    /// or a rebase somebody started is waiting to be finished, in the repository or in the worktree.
    public static func merge(_ worktree: WorktreeStatus, title: String) async throws {
        guard !worktree.baseBranch.isEmpty, worktree.baseBranch != "HEAD" else {
            throw WorktreeError.noBaseBranch
        }
        if let operation = await operation(in: worktree.repositoryPath) {
            throw WorktreeError.unfinished(operation, place: "le dépôt principal")
        }
        if let operation = await operation(in: worktree.path) {
            throw WorktreeError.unfinished(operation, place: "la copie de travail")
        }
        if worktree.uncommittedFiles > 0 {
            try await Git.runChecked(["add", "-A"], in: worktree.path)
            try await Git.runChecked(["commit", "-m", title], in: worktree.path)
        }
        let merged = await Git.run(["rev-parse", worktree.branch], in: worktree.repositoryPath).text
        let merge = await Git.run(
            ["merge", "--no-ff", "-m", "Fusion de la copie de travail \(worktree.name) : \(title)", worktree.branch],
            in: worktree.repositoryPath
        )
        guard !merge.succeeded else {
            return
        }
        // Git answers 1 for a merge it began and stopped on conflicts, 128 when another one was already there: only
        // what was begun just above, for this very commit, is undone.
        let begun = await Git.run(["rev-parse", "--verify", "--quiet", "MERGE_HEAD"], in: worktree.repositoryPath).text
        guard merge.status == 1, !merged.isEmpty, begun == merged else {
            throw WorktreeError.git(merge.message)
        }
        let conflicted = await Git.run(["diff", "--name-only", "--diff-filter=U"], in: worktree.repositoryPath).text
            .split(separator: "\n").map(String.init)
        try await Git.runChecked(["merge", "--abort"], in: worktree.repositoryPath)
        throw conflicted.isEmpty ? WorktreeError.git(merge.message) : WorktreeError.conflicts(conflicted)
    }

    /// Removes the worktree folder and its branch. Without `discardingWork`, Git refuses to drop a branch that isn't merged.
    public static func remove(_ worktree: WorktreeStatus, discardingWork: Bool) async throws {
        // Check before touching anything, so a refusal never leaves the folder gone and the branch behind.
        if !discardingWork {
            switch await state(repositoryPath: worktree.repositoryPath, name: worktree.name) {
            case .ready(let current) where current.hasWork:
                throw WorktreeError.git("La copie \(worktree.name) a du travail qui n'est pas dans \(current.baseBranch) : fusionne-la d'abord.")
            case .detached:
                throw WorktreeError.git("La copie \(worktree.name) n'est plus sur sa branche : elle a peut-être du travail qui n'est nulle part ailleurs.")
            case .ready, .missing, .unreadable:
                break
            }
        }
        _ = await Git.run(["worktree", "unlock", worktree.path], in: worktree.repositoryPath)
        if discardingWork {
            try await Git.runChecked(["worktree", "remove", "--force", worktree.path], in: worktree.repositoryPath)
        } else {
            try await Git.runChecked(["worktree", "remove", worktree.path], in: worktree.repositoryPath)
        }
        try await Git.runChecked(["branch", discardingWork ? "-D" : "-d", worktree.branch], in: worktree.repositoryPath)
    }

    /// Makes a worktree the way Claude Code does (folder under .claude/worktrees, branch worktree-<name>),
    /// from the repository's current commit, and returns its path.
    public static func create(repositoryPath: String, name: String) async throws -> String {
        let path = path(repositoryPath: repositoryPath, name: name)
        try await Git.runChecked(["worktree", "add", "-b", "worktree-\(name)", path, "HEAD"], in: repositoryPath)
        return path
    }

    /// The merge, rebase, cherry-pick or revert waiting to be finished in a folder.
    static func operation(in directory: String) async -> GitOperation? {
        // A rebase that stops on a conflict may leave CHERRY_PICK_HEAD as well: it is looked for first.
        let marks: [(String, GitOperation)] = [
            ("rebase-merge", .rebase), ("rebase-apply", .rebase),
            ("MERGE_HEAD", .merge), ("CHERRY_PICK_HEAD", .cherryPick), ("REVERT_HEAD", .revert),
        ]
        let paths = await Git.run(["rev-parse"] + marks.flatMap { ["--git-path", $0.0] }, in: directory).text.split(separator: "\n")
        for (path, mark) in zip(paths, marks) {
            let file = URL(fileURLWithPath: String(path), relativeTo: URL(fileURLWithPath: directory, isDirectory: true))
            if FileManager.default.fileExists(atPath: file.path) {
                return mark.1
            }
        }
        // Between two commits of a series, only what is left to do tells it.
        let sequence = await Git.run(["rev-parse", "--git-path", "sequencer/todo"], in: directory).text
        let file = URL(fileURLWithPath: sequence, relativeTo: URL(fileURLWithPath: directory, isDirectory: true))
        guard !sequence.isEmpty, let steps = try? String(contentsOf: file, encoding: .utf8) else {
            return nil
        }
        return steps.hasPrefix("revert") ? .revert : .cherryPick
    }
}
