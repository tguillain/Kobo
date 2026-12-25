import Foundation

/// What happened in a project, session by session: each session's last message from Claude and the files it wrote.
/// It is rebuilt from the session files, so it lives in the app and never in the repository.
@MainActor
struct ProjectJournal {
    struct Entry: Identifiable {
        let session: SessionSummary
        let state: SessionState

        var id: String { session.id }
    }

    struct Day: Identifiable {
        let title: String
        let entries: [Entry]

        var id: String { title }
    }

    let repositoryPath: String
    let entries: [Entry]

    private static let promptEntryLimit = 12
    private static let promptReplyLimit = 500

    init(store: SessionStore, repositoryPath: String) {
        self.repositoryPath = repositoryPath
        entries = store.sessions(ofRepository: repositoryPath).map { Entry(session: $0, state: store.state(of: $0)) }
    }

    /// The last thing Claude said in the most recent session that finished a turn: where the project stands, until the local AI summarises it.
    var latestReply: Entry? {
        entries.first { $0.session.lastReply != nil }
    }

    var days: [Day] {
        let calendar = Calendar.current
        let grouped = Dictionary(grouping: entries) { calendar.startOfDay(for: $0.session.lastActivity) }
        return grouped.keys.sorted(by: >).map { day in
            Day(title: Self.title(for: day), entries: grouped[day] ?? [])
        }
    }

    /// The journal as handed to a new session, after Claude's own system prompt.
    var prompt: String? {
        let recent = entries.filter { $0.session.lastReply != nil }.prefix(Self.promptEntryLimit)
        guard !recent.isEmpty else {
            return nil
        }
        let lines = recent.map { entry -> String in
            let session = entry.session
            let date = session.lastActivity.formatted(.dateTime.day().month(.abbreviated).hour().minute().locale(Locale(identifier: "fr_FR")))
            var reply = (session.lastReply ?? "").replacingOccurrences(of: "\n", with: " ")
            if reply.count > Self.promptReplyLimit {
                reply = String(reply.prefix(Self.promptReplyLimit - 1)) + "…"
            }
            let files = session.changedFiles.map { URL(fileURLWithPath: $0).lastPathComponent }
            let place = session.worktreeName.map { " (copie de travail \($0))" } ?? ""
            return "- \(date) · « \(session.title) »\(place) : \(reply)" + (files.isEmpty ? "" : " Fichiers : \(files.joined(separator: ", ")).")
        }
        return """
        Journal du projet tenu par Kōbō : ce que les sessions précédentes ont fait dans ce dépôt, de la plus récente à la plus ancienne. \
        Sers-t'en pour reprendre où on en était ; il ne remplace pas CLAUDE.md, et peut être en retard sur le code.
        \(lines.joined(separator: "\n"))
        """
    }

    private static func title(for day: Date) -> String {
        let calendar = Calendar.current
        if calendar.isDateInToday(day) {
            return "Aujourd'hui"
        }
        if calendar.isDateInYesterday(day) {
            return "Hier"
        }
        let french = Locale(identifier: "fr_FR")
        let age = calendar.dateComponents([.day], from: day, to: calendar.startOfDay(for: .now)).day ?? 0
        let style: Date.FormatStyle = age < 7 ? .dateTime.weekday(.wide) : .dateTime.weekday(.wide).day().month(.wide)
        let title = day.formatted(style.locale(french))
        return title.prefix(1).uppercased(with: french) + title.dropFirst()
    }
}

/// The CLAUDE.md at the root of a project: the rules every session reads on its own.
struct ProjectRules {
    let url: URL

    init(repositoryPath: String) {
        url = URL(fileURLWithPath: repositoryPath).appending(path: "CLAUDE.md")
    }

    var exists: Bool {
        FileManager.default.fileExists(atPath: url.path)
    }

    func read() -> String {
        (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    func write(_ text: String) throws {
        try text.write(to: url, atomically: true, encoding: .utf8)
    }

    static func starter(projectName: String) -> String {
        """
        # \(projectName)

        ## Règles
        -

        ## Commandes
        - Build :
        - Tests :
        """
    }
}

/// The branch checked out in a repository, read from .git/HEAD.
enum GitInfo {
    static func branch(at repositoryPath: String) -> String? {
        let head = URL(fileURLWithPath: repositoryPath).appending(path: ".git/HEAD")
        guard let text = try? String(contentsOf: head, encoding: .utf8) else {
            return nil
        }
        let prefix = "ref: refs/heads/"
        let line = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return line.hasPrefix(prefix) ? String(line.dropFirst(prefix.count)) : nil
    }
}
