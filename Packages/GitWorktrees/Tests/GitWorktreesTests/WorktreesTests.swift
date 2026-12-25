import Foundation
import Testing
@testable import GitWorktrees

/// A repository in a temporary folder, with one worktree made the way Claude Code does.
private struct Repository {
    let path: String
    let name = "essai"

    init() async throws {
        path = FileManager.default.temporaryDirectory.appending(path: "kobo-git-\(UUID().uuidString)").path
        try FileManager.default.createDirectory(atPath: path, withIntermediateDirectories: true)
        try await git("init", "-q", "-b", "main")
        try await git("config", "user.name", "Test")
        try await git("config", "user.email", "test@example.com")
        try await git("config", "commit.gpgsign", "false")
        try write("notes.txt", "un\n")
        try write(".gitignore", ".env\nproduits/\n.claude/\n")
        try await git("add", ".")
        try await git("commit", "-q", "-m", "Départ")
        _ = try await Worktrees.create(repositoryPath: path, name: name)
    }

    var copy: String { Worktrees.path(repositoryPath: path, name: name) }

    func remove() {
        try? FileManager.default.removeItem(atPath: path)
    }

    @discardableResult
    func git(_ arguments: String..., inCopy: Bool = false) async throws -> String {
        let output = await Git.run(arguments, in: inCopy ? copy : path)
        guard output.succeeded else {
            throw WorktreeError.git(output.message)
        }
        return output.text
    }

    func write(_ file: String, _ text: String, inCopy: Bool = false) throws {
        let url = URL(fileURLWithPath: inCopy ? copy : path).appending(path: file)
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    func read(_ file: String) throws -> String {
        try String(contentsOf: URL(fileURLWithPath: path).appending(path: file), encoding: .utf8)
    }

    func state() async -> WorktreeState {
        await Worktrees.state(repositoryPath: path, name: name)
    }

    func status() async throws -> WorktreeStatus {
        try #require(await state().status)
    }

    /// A commit of the file in the copy and another one in the repository, that don't agree.
    func makeConflict() async throws {
        try write("notes.txt", "deux, dans la copie\n", inCopy: true)
        try await git("commit", "-q", "-am", "Copie", inCopy: true)
        try write("notes.txt", "deux, dans main\n")
        try await git("commit", "-q", "-am", "Main")
    }
}

private func withRepository(_ body: (Repository) async throws -> Void) async throws {
    let repository = try await Repository()
    defer { repository.remove() }
    try await body(repository)
}

struct WorktreesTests {
    @Test func countsWhatTheBaseBranchDoesNotHave() async throws {
        try await withRepository { repository in
            #expect(try await repository.status().hasWork == false)

            try repository.write("vue.swift", "a\n", inCopy: true)
            try await repository.git("add", ".", inCopy: true)
            try await repository.git("commit", "-q", "-m", "Vue", inCopy: true)
            try repository.write("notes.txt", "deux\n", inCopy: true)
            try repository.write("dossier/neuf.txt", "neuf\n", inCopy: true)

            let status = try await repository.status()
            #expect(status.commitsAhead == 1)
            #expect(status.uncommittedFiles == 2)
            #expect(status.changedFiles == 3)
            #expect(status.work == "1 commit et 3 fichiers modifiés")
        }
    }

    @Test func saysThatACommitChangesNoFile() async throws {
        try await withRepository { repository in
            try await repository.git("commit", "-q", "--allow-empty", "-m", "Rien", inCopy: true)
            #expect(try await repository.status().summary == "1 commit et aucun fichier modifié, pas encore dans main")
        }
    }

    @Test func mergesCommitsAndWhatWasNotCommitted() async throws {
        try await withRepository { repository in
            try repository.write("notes.txt", "deux\n", inCopy: true)
            try await Worktrees.merge(try await repository.status(), title: "Essai")

            #expect(try repository.read("notes.txt") == "deux\n")
            #expect(try await repository.status().hasWork == false)
        }
    }

    @Test func undoesItsOwnMergeOnAConflict() async throws {
        try await withRepository { repository in
            try await repository.makeConflict()
            let before = try await repository.git("rev-parse", "HEAD")

            await #expect(throws: WorktreeError.conflicts(["notes.txt"])) {
                try await Worktrees.merge(try await repository.status(), title: "Essai")
            }
            #expect(try await repository.git("rev-parse", "HEAD") == before)
            #expect(try await repository.git("status", "--porcelain") == "")
            #expect(try repository.read("notes.txt") == "deux, dans main\n")
        }
    }

    /// The user is in the middle of a merge of their own, with a conflict already solved by hand.
    @Test func leavesAMergeOfTheUserAlone() async throws {
        try await withRepository { repository in
            try await repository.git("branch", "autre")
            try await repository.makeConflict()
            try await repository.git("checkout", "-q", "autre")
            try repository.write("notes.txt", "deux, ailleurs\n")
            try await repository.git("commit", "-q", "-am", "Autre")
            try await repository.git("checkout", "-q", "main")
            _ = try? await repository.git("merge", "autre")
            try repository.write("notes.txt", "résolu à la main\n")
            try await repository.git("add", "notes.txt")
            let copyBefore = try await repository.git("rev-parse", "HEAD", inCopy: true)
            try repository.write("vue.swift", "a\n", inCopy: true)

            await #expect(throws: WorktreeError.unfinished(.merge, place: "le dépôt principal")) {
                try await Worktrees.merge(try await repository.status(), title: "Essai")
            }
            #expect(try repository.read("notes.txt") == "résolu à la main\n")
            #expect(try await repository.git("rev-parse", "--verify", "MERGE_HEAD").isEmpty == false)
            // Nothing was committed in the copy either.
            #expect(try await repository.git("rev-parse", "HEAD", inCopy: true) == copyBefore)
        }
    }

    @Test func refusesWhileTheRepositoryIsBeingRebased() async throws {
        try await withRepository { repository in
            try await repository.git("branch", "autre")
            try await repository.makeConflict()
            try await repository.git("checkout", "-q", "autre")
            try repository.write("notes.txt", "deux, ailleurs\n")
            try await repository.git("commit", "-q", "-am", "Autre")
            try await repository.git("checkout", "-q", "main")
            _ = try? await repository.git("rebase", "autre")

            #expect(await Worktrees.operation(in: repository.path) == .rebase)
            // On no branch while it lasts: the base branch isn't known either.
            await #expect(throws: WorktreeError.noBaseBranch) {
                try await Worktrees.merge(try await repository.status(), title: "Essai")
            }
            #expect(await Worktrees.operation(in: repository.path) == .rebase)
        }
    }

    @Test func refusesWhileACommitIsBeingCherryPicked() async throws {
        try await withRepository { repository in
            try await repository.makeConflict()
            _ = try? await repository.git("cherry-pick", "worktree-essai")

            await #expect(throws: WorktreeError.unfinished(.cherryPick, place: "le dépôt principal")) {
                try await Worktrees.merge(try await repository.status(), title: "Essai")
            }
            #expect(await Worktrees.operation(in: repository.path) == .cherryPick)
        }
    }

    /// The conflict was settled with a commit: the next ones of the series are still to come.
    @Test func refusesBetweenTwoCommitsOfASeries() async throws {
        try await withRepository { repository in
            try await repository.makeConflict()
            try repository.write("suite.txt", "un\n", inCopy: true)
            try await repository.git("add", ".", inCopy: true)
            try await repository.git("commit", "-q", "-m", "Suite", inCopy: true)
            _ = try? await repository.git("cherry-pick", "main..worktree-essai")
            try repository.write("notes.txt", "réglé\n")
            try await repository.git("commit", "-q", "-am", "Réglé")

            #expect(await Worktrees.operation(in: repository.path) == .cherryPick)
        }
    }

    @Test func listsOnlyItsOwnCopies() async throws {
        try await withRepository { repository in
            let second = repository.path + "-seconde"
            defer { try? FileManager.default.removeItem(atPath: second) }
            try await repository.git("worktree", "add", "-q", "-b", "seconde", second)
            _ = try await Worktrees.create(repositoryPath: second, name: "autre")

            #expect(await Worktrees.names(in: repository.path) == ["essai"])
            #expect(await Worktrees.names(in: second) == ["autre"])
        }
    }

    @Test func keepsACopyThatLeftItsBranch() async throws {
        try await withRepository { repository in
            let old = try await repository.status()
            try await repository.git("checkout", "-q", "--detach", inCopy: true)
            try await repository.git("commit", "-q", "--allow-empty", "-m", "Sans branche", inCopy: true)

            await #expect(throws: WorktreeError.self) {
                try await Worktrees.remove(old, discardingWork: false)
            }
            #expect(await repository.state() == .detached(nil))
        }
    }

    /// Claude is solving conflicts in the copy: its half-solved files must not be committed.
    @Test func refusesWhileTheCopyIsMerging() async throws {
        try await withRepository { repository in
            try await repository.makeConflict()
            _ = try? await repository.git("merge", "main", inCopy: true)
            let status = try await repository.status()

            await #expect(throws: WorktreeError.unfinished(.merge, place: "la copie de travail")) {
                try await Worktrees.merge(status, title: "Essai")
            }
            #expect(await Worktrees.operation(in: repository.copy) == .merge)
        }
    }

    @Test func refusesToOverwriteWhatIsBeingEdited() async throws {
        try await withRepository { repository in
            try repository.write("notes.txt", "deux\n", inCopy: true)
            try repository.write("notes.txt", "pas encore commité\n")

            await #expect(throws: WorktreeError.self) {
                try await Worktrees.merge(try await repository.status(), title: "Essai")
            }
            #expect(try repository.read("notes.txt") == "pas encore commité\n")
        }
    }

    @Test func tellsADetachedCopyFromAMissingOne() async throws {
        try await withRepository { repository in
            try await repository.git("checkout", "-q", "--detach", inCopy: true)
            #expect(await repository.state() == .detached(nil))
            #expect(await Worktrees.names(in: repository.path) == ["essai"])

            try await repository.git("checkout", "-q", "worktree-essai", inCopy: true)
            try await repository.makeConflict()
            _ = try? await repository.git("rebase", "main", inCopy: true)
            #expect(await repository.state() == .detached(.rebase))

            try FileManager.default.removeItem(atPath: repository.copy)
            #expect(await repository.state() == .missing)
            #expect(await Worktrees.names(in: repository.path) == [])
        }
    }

    @Test func listsTheIgnoredFilesThatGoWithTheFolder() async throws {
        try await withRepository { repository in
            try repository.write("produits/app.o", "", inCopy: true)
            try repository.write(".env", "CLE=1\n", inCopy: true)
            try repository.write("réglages/.env", "CLE=2\n", inCopy: true)
            try repository.write("neuf.txt", "suivi par le compte\n", inCopy: true)

            #expect(await Worktrees.ignoredFiles(in: try await repository.status()) == [".env", "réglages/.env", "produits/"])
        }
    }

    @Test func removesOnlyAMergedCopyUnlessToldOtherwise() async throws {
        try await withRepository { repository in
            let old = try await repository.status()
            try repository.write("neuf.txt", "écrit après la lecture\n", inCopy: true)
            await #expect(throws: WorktreeError.self) {
                try await Worktrees.remove(old, discardingWork: false)
            }
            #expect(await repository.state().status != nil)

            try await Worktrees.remove(old, discardingWork: true)
            #expect(await repository.state() == .missing)
            #expect(try await repository.git("branch", "--list", "worktree-essai") == "")
        }
    }
}
