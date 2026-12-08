import Foundation
import FoundationModels
import Observation

/// What the local AI made of an idea before it becomes a session: the request for Claude, the files it will likely touch, its size.
struct IdeaPreparation: Codable, Hashable, Sendable {
    var prompt: String
    var files: [String]
    var size: String
}

/// The AI that runs on this Mac (Apple's on-device model), for small jobs Claude doesn't need to do:
/// summing up where a project stands, turning an idea into a clear request.
@Observable
@MainActor
final class LocalAI {
    enum Status: Equatable {
        case ready
        /// Apple Intelligence is on but its model is still downloading.
        case preparing
        case unavailable(String)
    }

    private(set) var status: Status = .preparing
    private var summaries: [String: [String]]

    @ObservationIgnored private var watch: Task<Void, Never>?
    private static let summariesKey = "aiSummaries"
    /// Apple's model reads about 4 000 tokens at once, answer included: inputs are cut well below.
    private static let inputLimit = 5_000

    init() {
        summaries = UserDefaults.standard.dictionary(forKey: Self.summariesKey) as? [String: [String]] ?? [:]
        refresh()
        watch = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(20))
                self?.refresh()
            }
        }
    }

    var isReady: Bool {
        status == .ready
    }

    /// One line to show where the AI is missing.
    var statusText: String? {
        switch status {
        case .ready: nil
        case .preparing: "IA locale en préparation : le modèle d'Apple se télécharge."
        case .unavailable(let reason): reason
        }
    }

    func refresh() {
        let next: Status = switch SystemLanguageModel.default.availability {
        case .available:
            .ready
        case .unavailable(.modelNotReady):
            .preparing
        case .unavailable(.appleIntelligenceNotEnabled):
            .unavailable("IA locale éteinte : active Apple Intelligence dans les Réglages Système.")
        case .unavailable(.deviceNotEligible):
            .unavailable("Ce Mac ne peut pas faire tourner le modèle d'Apple.")
        case .unavailable:
            .unavailable("IA locale indisponible pour l'instant.")
        }
        if next != status {
            status = next
        }
    }

    // MARK: Où on en est

    /// The last summary made for this project, if the journal hasn't moved since (`key` changes with the journal).
    func cachedSummary(of repositoryPath: String, key: String) -> String? {
        guard let stored = summaries[repositoryPath], stored.count == 2, stored[0] == key else {
            return nil
        }
        return stored[1]
    }

    /// Two or three sentences on where the project stands, from what its last sessions said.
    func summarize(journal: String, projectName: String, repositoryPath: String, key: String) async throws -> String {
        let session = LanguageModelSession(instructions: """
            Tu tiens le carnet d'un développeur qui travaille sur le projet « \(projectName) » avec Claude Code. \
            On te donne ce que les dernières sessions ont dit, de la plus récente à la plus ancienne. \
            Tout ce que le texte décrit comme fait, ajouté, retiré, corrigé, commité ou poussé est terminé : ce n'est pas à faire. \
            Écris en français, au présent, simplement, sans jargon ni liste, sans citer de noms de fichiers ni de commits, et n'invente rien.
            """)
        let status: ProjectStatus
        do {
            status = try await session.respond(to: String(journal.prefix(Self.inputLimit)), generating: ProjectStatus.self).content
        } catch {
            throw Self.explain(error)
        }
        let done = status.fait.trimmingCharacters(in: .whitespacesAndNewlines)
        // The small model tends to invent work left; keep that part only when the sessions speak of some.
        let left = Self.mentionsWorkLeft(journal) ? status.reste.trimmingCharacters(in: .whitespacesAndNewlines) : ""
        let text = left.isEmpty ? done : "\(done) \(left)"
        summaries[repositoryPath] = [key, text]
        UserDefaults.standard.set(summaries, forKey: Self.summariesKey)
        return text
    }

    private static let workLeftWords = ["il reste", "reste à", "restent", "à faire", "pas encore", "prochaine étape", "ensuite", "il faudra", "il manque", "todo", "à venir", "plus tard"]

    private static func mentionsWorkLeft(_ text: String) -> Bool {
        let lowered = text.lowercased()
        return workLeftWords.contains { lowered.contains($0) }
    }

    // MARK: Questions

    /// The conversation of the ⌘K bar, kept while it stays open so a follow-up question knows what came before.
    @ObservationIgnored private var conversation: LanguageModelSession?

    func endConversation() {
        conversation = nil
    }

    /// Answers a question about the projects from what Kōbō knows of them, briefly, in French.
    func ask(_ question: String, context: AskContext) async throws -> String {
        let prompt = "\(context.text)\nQuestion : \(question)"
        do {
            return try await answer(prompt, in: conversation ?? newConversation())
        } catch LanguageModelError.contextSizeExceeded {
            // A long conversation filled the model's memory: start again with this question alone.
            return try await answer(prompt, in: newConversation())
        } catch {
            throw Self.explain(error)
        }
    }

    private func newConversation() -> LanguageModelSession {
        let session = LanguageModelSession(instructions: """
            Tu es l'assistant de Kōbō, l'app où un développeur suit ses projets et ses sessions Claude Code. \
            À chaque question, on te donne l'état de ses projets : réponds seulement d'après ces informations, \
            en français, en deux à quatre phrases simples, en le tutoyant. Si l'information n'y est pas, dis-le simplement. \
            Ne cite pas de noms de fichiers ni de commits, sauf s'il les demande.
            """)
        conversation = session
        return session
    }

    private func answer(_ prompt: String, in session: LanguageModelSession) async throws -> String {
        try await session.respond(to: prompt).content.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    // MARK: Idées

    /// Turns a short idea into a request Claude can act on, with the files it will likely touch among `files`.
    func prepare(idea: String, projectName: String, rules: String, journal: String, files: [String]) async throws -> IdeaPreparation {
        let session = LanguageModelSession(instructions: """
            Tu aides un développeur à transformer une idée courte en consigne claire pour Claude Code, \
            un assistant qui code dans le dépôt « \(projectName) ». Écris en français, à l'impératif, \
            en deux à quatre phrases concrètes : ce qu'il faut faire, où, et comment savoir que c'est fini. \
            Ne promets rien que l'idée ne dit pas. Pour les fichiers, choisis seulement dans la liste donnée.
            """)
        var context = "Idée : \(idea)\n"
        if !rules.isEmpty {
            context += "\nCLAUDE.md du projet (extrait) :\n\(rules.prefix(1_200))\n"
        }
        if !journal.isEmpty {
            context += "\nDernières sessions (extrait) :\n\(journal.prefix(900))\n"
        }
        let budget = max(0, Self.inputLimit - context.count - 200)
        var list = ""
        for file in files where list.count + file.count + 1 < budget {
            list += file + "\n"
        }
        if !list.isEmpty {
            context += "\nFichiers du dépôt :\n\(list)"
        }
        let answer: PreparedIdea
        do {
            answer = try await session.respond(to: context, generating: PreparedIdea.self).content
        } catch {
            throw Self.explain(error)
        }
        let known = Set(files)
        let chosen = answer.fichiers.compactMap { name -> String? in
            if known.contains(name) {
                return name
            }
            return files.first { $0.hasSuffix("/" + name) }
        }
        return IdeaPreparation(
            prompt: answer.consigne.trimmingCharacters(in: .whitespacesAndNewlines),
            files: Array(chosen.reduce(into: [String]()) { if !$0.contains($1) { $0.append($1) } }.prefix(4)),
            size: answer.taille.label
        )
    }

    // MARK: Model

    private static func explain(_ error: Error) -> Error {
        guard let failure = error as? LanguageModelError else {
            return error
        }
        let message = switch failure {
        case .contextSizeExceeded: "Trop de texte pour l'IA locale."
        case .guardrailViolation, .refusal: "L'IA locale a refusé de répondre à ça."
        case .unsupportedLanguageOrLocale: "L'IA locale ne gère pas cette langue."
        case .rateLimited: "L'IA locale est occupée, réessaie dans un instant."
        case .timeout: "L'IA locale a mis trop de temps à répondre."
        default: "L'IA locale n'a pas pu répondre."
        }
        return NSError(domain: "Kobo.LocalAI", code: 1, userInfo: [NSLocalizedDescriptionKey: message])
    }
}

/// The files Git tracks in a repository, source first, for the AI to pick from.
enum ProjectFiles {
    private static let sourceExtensions: Set<String> = ["swift", "ts", "tsx", "js", "jsx", "vue", "py", "php", "go", "rs", "kt", "java", "cs", "rb", "html", "css", "json", "yml", "yaml", "md"]

    static func list(in repositoryPath: String) async -> [String] {
        await Task.detached {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.arguments = ["ls-files"]
            process.currentDirectoryURL = URL(fileURLWithPath: repositoryPath)
            let pipe = Pipe()
            process.standardOutput = pipe
            process.standardError = FileHandle.nullDevice
            guard (try? process.run()) != nil else {
                return []
            }
            let data = pipe.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return String(decoding: data, as: UTF8.self)
                .split(separator: "\n")
                .map(String.init)
                .filter { path in
                    sourceExtensions.contains(URL(fileURLWithPath: path).pathExtension.lowercased())
                        && !path.contains(".claude/") && !path.hasPrefix(".")
                }
                .sorted { ($0.components(separatedBy: "/").count, $0) < ($1.components(separatedBy: "/").count, $1) }
        }.value
    }
}

@Generable
struct ProjectStatus {
    @Guide(description: "Ce qui est fait ou marche maintenant, en une ou deux phrases.")
    var fait: String
    @Guide(description: "Ce que le texte dit explicitement qu'il reste à faire, en une phrase qui commence par « Il reste à ». Chaîne vide si le texte ne dit rien qui reste à faire.")
    var reste: String
}

@Generable
struct PreparedIdea {
    @Guide(description: "La consigne pour Claude Code : deux à quatre phrases à l'impératif, en français.")
    var consigne: String
    @Guide(description: "Jusqu'à quatre chemins de fichiers du dépôt que le travail touchera probablement, pris dans la liste donnée.", .maximumCount(4))
    var fichiers: [String]
    @Guide(description: "La taille du travail.")
    var taille: Taille
}

@Generable
enum Taille {
    case quelquesMinutes
    case uneHeure
    case uneSoiree
    case plusieursJours

    var label: String {
        switch self {
        case .quelquesMinutes: "quelques minutes"
        case .uneHeure: "une heure"
        case .uneSoiree: "une soirée"
        case .plusieursJours: "plusieurs jours"
        }
    }
}
