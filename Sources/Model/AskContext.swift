import Foundation

/// What the local AI is told about the canvas to answer a question: every project in one line,
/// and in full the journals of the projects the question names (or, failing that, what is going on right now).
@MainActor
struct AskContext {
    let text: String
    /// The projects the question named, for a button to open their page.
    let namedProjects: [String]

    private static let limit = 12_000
    nonisolated private static let french = Locale(identifier: "fr_FR")


    init(question: String, store: SessionStore) {
        let projects = store.projects
        let wanted = Self.normalized(question)
        let named = projects.filter { project in
            let name = Self.normalized(project.name)
            return name.count >= 3 && wanted.contains(name)
        }

        var text = "Aujourd'hui : \(Date.now.formatted(.dateTime.weekday(.wide).day().month(.wide).hour().minute().locale(Self.french))).\n\nProjets sur la toile :\n"
        for project in projects.prefix(20) {
            text += "- " + Self.line(for: project, store: store) + "\n"
        }
        let loose = store.ideas.pending(in: nil)
        if !loose.isEmpty {
            text += "- Idées sans projet : " + loose.prefix(6).map { "« \($0.text) »" }.joined(separator: ", ") + "\n"
        }

        let detailed = named.isEmpty ? Array(projects.filter { Self.isBusy($0, store: store) }.prefix(3)) : named
        for project in detailed {
            var block = "\nProjet \(project.name) en détail :\n"
            for session in project.sessions.prefix(5) {
                let state = Self.label(store.state(of: session))
                let when = session.lastActivity.formatted(.relative(presentation: .named).locale(Self.french))
                var said = (session.lastReply ?? session.lastAssistantText ?? "").replacingOccurrences(of: "\n", with: " ")
                if said.count > 900 {
                    said = String(said.prefix(899)) + "…"
                }
                block += "- Session « \(session.title) » (\(state), \(when))" + (said.isEmpty ? "" : " : \(said)") + "\n"
            }
            let ideas = store.ideas.pending(in: project.path)
            if !ideas.isEmpty {
                block += "- Idées : " + ideas.prefix(6).map { "« \($0.text) »" }.joined(separator: ", ") + "\n"
            }
            guard text.count + block.count < Self.limit else {
                break
            }
            text += block
        }
        self.text = text
        namedProjects = named.map(\.path)
    }

    private static func line(for project: ProjectGroup, store: SessionStore) -> String {
        let states = project.sessions.map { store.state(of: $0) }
        var parts: [String] = []
        let waiting = states.filter { $0 == .waiting }.count
        let working = states.filter { $0 == .working }.count
        let sleeping = states.filter { $0 == .sleeping }.count
        if waiting > 0 { parts.append("\(waiting) session\(waiting > 1 ? "s" : "") qui t'attend\(waiting > 1 ? "ent" : "")") }
        if working > 0 { parts.append("\(working) qui travaille\(working > 1 ? "nt" : "")") }
        if sleeping > 0 { parts.append("\(sleeping) qui dor\(sleeping > 1 ? "ment" : "t")") }
        let ideas = store.ideas.pending(in: project.path).count
        if ideas > 0 { parts.append("\(ideas) idée\(ideas > 1 ? "s" : "")") }
        let when = project.lastActivity == .distantPast ? "" : ", dernière activité \(project.lastActivity.formatted(.relative(presentation: .named).locale(french)))"
        let latest = project.sessions.first.map { ", dernière session « \($0.title) »" } ?? ""
        return "\(project.name) : \(parts.isEmpty ? "rien en cours" : parts.joined(separator: ", "))\(when)\(latest)"
    }


    private static func isBusy(_ project: ProjectGroup, store: SessionStore) -> Bool {
        project.sessions.contains { store.state(of: $0) != .sleeping }
    }

    nonisolated private static func label(_ state: SessionState) -> String {
        switch state {
        case .waiting: "t'attend"
        case .working: "travaille"
        case .sleeping: "terminée"
        }
    }

    nonisolated static func normalized(_ text: String) -> String {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: french)
    }
}
