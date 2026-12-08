import Foundation
import Observation

/// Something to do later, written on the canvas as a sticky note, in a project or loose.
struct Idea: Identifiable, Codable, Hashable {
    let id: UUID
    var text: String
    /// The repository it belongs to; nil while it is loose ("En vrac").
    var projectPath: String?
    let createdAt: Date
    /// The session it became, once launched.
    var sessionID: String?
    /// The request the local AI wrote from it, sent to Claude in place of the bare idea.
    var preparation: IdeaPreparation?

    init(text: String = "", projectPath: String? = nil) {
        id = UUID()
        self.text = text
        self.projectPath = projectPath
        createdAt = Date()
    }

    var isLaunched: Bool {
        sessionID != nil
    }

    /// A folder name made from the first words of the idea, for a loose idea that needs a project.
    var suggestedFolderName: String {
        let skipped: Set<String> = ["un", "une", "le", "la", "les", "des", "de", "du", "d", "l", "pour", "avec", "dans", "et", "a", "an", "the", "petit", "petite"]
        let words = text
            .folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "fr_FR"))
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty && !skipped.contains($0.lowercased()) }
            .prefix(2)
        let name = words.map { $0.prefix(1).uppercased() + $0.dropFirst().lowercased() }.joined()
        return name.isEmpty ? "NouveauProjet" : name
    }
}

/// The ideas of the canvas, kept in the app's support folder rather than in any repository.
@Observable
@MainActor
final class IdeaBoard {
    private(set) var ideas: [Idea] = []
    /// The idea being written, whose note shows a text field.
    var editingID: UUID?

    @ObservationIgnored private let fileURL: URL

    init() {
        let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Kobo")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        fileURL = folder.appending(path: "ideas.json")
        if let data = try? Data(contentsOf: fileURL) {
            ideas = (try? Self.decoder().decode([Idea].self, from: data)) ?? []
        }
    }

    /// Ideas waiting on the canvas, newest first: loose ones when `projectPath` is nil.
    func pending(in projectPath: String?) -> [Idea] {
        ideas
            .filter { !$0.isLaunched && $0.projectPath == projectPath }
            .sorted { $0.createdAt > $1.createdAt }
    }

    /// Projects that only exist on the canvas through their ideas.
    var projectPaths: Set<String> {
        Set(ideas.filter { !$0.isLaunched }.compactMap(\.projectPath))
    }

    func idea(forSession sessionID: String) -> Idea? {
        ideas.first { $0.sessionID == sessionID }
    }

    @discardableResult
    func add(in projectPath: String?) -> Idea {
        let idea = Idea(projectPath: projectPath)
        ideas.append(idea)
        editingID = idea.id
        save()
        return idea
    }

    func update(_ id: UUID, change: (inout Idea) -> Void) {
        guard let index = ideas.firstIndex(where: { $0.id == id }) else {
            return
        }
        change(&ideas[index])
        save()
    }

    func remove(_ id: UUID) {
        ideas.removeAll { $0.id == id }
        if editingID == id {
            editingID = nil
        }
        save()
    }

    func move(_ id: UUID, to projectPath: String?) {
        update(id) { $0.projectPath = projectPath }
    }

    /// Ends the writing of a note: an empty one is thrown away.
    func finishEditing(_ id: UUID) {
        if editingID == id {
            editingID = nil
        }
        if let idea = ideas.first(where: { $0.id == id }), idea.text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            remove(id)
        }
    }

    private static func encoder() -> JSONEncoder {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        return encoder
    }

    private static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    private func save() {
        guard let data = try? Self.encoder().encode(ideas) else {
            return
        }
        try? data.write(to: fileURL, options: .atomic)
    }
}
