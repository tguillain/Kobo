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

    // MARK: Workflow

    /// Does a workflow's local AI step: writes the text its instruction asks for, from the run's request,
    /// the previous step's result and, when asked, the project journal.
    func runStep(instruction: String, request: String, previous: String?, journal: String?) async throws -> String {
        let session = LanguageModelSession(instructions: """
            Tu fais une étape d'un workflow de développement dans Kōbō. Écris directement le texte demandé, \
            en français, sans préambule ni conclusion.
            """)
        var prompt = "Consigne : \(instruction)"
        if !request.isEmpty {
            prompt += "\nDemande de départ : \(request.prefix(800))"
        }
        if let previous, !previous.isEmpty {
            prompt += "\n\nRésultat de l'étape précédente :\n\(previous.prefix(2500))"
        }
        if let journal, !journal.isEmpty {
            prompt += "\n\nJournal du projet :\n\(journal.prefix(3500))"
        }
        do {
            return try await answer(prompt, in: session)
        } catch {
            throw Self.explain(error)
        }
    }

    // MARK: Idées en vrac

    /// A theme the AI found among the loose ideas, with the ideas it holds.
    struct IdeaGroup: Hashable, Codable {
        let title: String
        let ideaIDs: [UUID]
    }

    private static let ideaGroupsKey = "aiIdeaGroups"

    /// The last grouping of the loose ideas, kept until it is undone; nil shows them as a plain list.
    private(set) var ideaGroups: [IdeaGroup]? = UserDefaults.standard.data(forKey: LocalAI.ideaGroupsKey)
        .flatMap { try? JSONDecoder().decode([IdeaGroup].self, from: $0) } {
        didSet {
            if let ideaGroups, let data = try? JSONEncoder().encode(ideaGroups) {
                UserDefaults.standard.set(data, forKey: Self.ideaGroupsKey)
            } else {
                UserDefaults.standard.removeObject(forKey: Self.ideaGroupsKey)
            }
        }
    }

    @ObservationIgnored private var groupCache: (key: String, groups: [IdeaGroup])?

    /// Groups the loose ideas and keeps the result for the canvas. `fresh` asks for another try
    /// rather than the same answer again.
    func groupLooseIdeas(_ ideas: [Idea], fresh: Bool = false) async throws {
        if fresh {
            groupCache = nil
        }
        ideaGroups = try await group(ideas)
    }

    func ungroupLooseIdeas() {
        ideaGroups = nil
    }

    /// Sorts loose ideas into a few named themes. Every idea lands in exactly one group;
    /// the ones the model forgets go under « Autres ».
    func group(_ ideas: [Idea]) async throws -> [IdeaGroup] {
        let key = Self.groupKey(ideas)
        if let cache = groupCache, cache.key == key {
            return cache.groups
        }
        let list = ideas.enumerated().map { "\($0.offset + 1). \($0.element.text)" }.joined(separator: "\n")
        let titles: [String]
        let choices: [(number: Int, theme: String)]
        do {
            // First the themes, then each idea placed into one of them: a closed choice keeps
            // the model from inventing a new theme per idea.
            let proposer = LanguageModelSession(instructions: """
                Tu regroupes les idées d'un développeur. Note d'abord le sujet de chaque idée, \
                puis propose de deux à quatre thèmes : un thème réunit au moins deux idées au sujet proche \
                (par exemple deux jeux, deux idées sur l'apparence, deux idées sur les captures d'écran). \
                Titres courts en français, un à trois mots, au pluriel si possible. \
                Pas de thème fourre-tout comme « Outils », « Applications » ou « Divers ».
                """)
            let proposed = try await proposer.respond(to: "Idées :\n\(list)", generating: IdeaThemeTitles.self).content.titres
            var seen = Set<String>()
            titles = proposed
                .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                .filter { !$0.isEmpty && $0.lowercased() != "autres" && seen.insert($0.lowercased()).inserted }
            guard !titles.isEmpty else {
                return [IdeaGroup(title: "Autres", ideaIDs: ideas.map(\.id))]
            }
            let sorter = LanguageModelSession(instructions: """
                Tu ranges chaque idée dans le thème qui lui correspond le mieux. \
                Choisis « Autres » seulement si l'idée n'a vraiment rien à voir avec aucun thème.
                """)
            let schema = try Self.placementSchema(themes: titles + ["Autres"])
            let content = try await sorter.respond(
                to: "Thèmes : \(titles.joined(separator: ", ")), Autres\n\nIdées :\n\(list)",
                schema: schema
            ).content
            choices = try content.value([GeneratedContent].self, forProperty: "idees").map {
                (try $0.value(Int.self, forProperty: "numero"), try $0.value(String.self, forProperty: "theme"))
            }
        } catch {
            throw Self.explain(error)
        }
        var byTheme: [String: [UUID]] = [:]
        var placed = Set<Int>()
        for choice in choices where (1...ideas.count).contains(choice.number) && placed.insert(choice.number).inserted {
            byTheme[choice.theme, default: []].append(ideas[choice.number - 1].id)
        }
        var groups: [IdeaGroup] = []
        var others = byTheme["Autres"] ?? []
        for theme in titles {
            let ids = byTheme[theme] ?? []
            if ids.count > 1 {
                groups.append(IdeaGroup(title: theme, ideaIDs: ids))
            } else {
                others += ids
            }
        }
        others += ideas.indices.filter { !placed.contains($0 + 1) }.map { ideas[$0].id }
        if !others.isEmpty {
            groups.append(IdeaGroup(title: "Autres", ideaIDs: others))
        }
        groupCache = (key, groups)
        return groups
    }

    /// One entry per idea: its number and a theme picked from `themes` only.
    private static func placementSchema(themes: [String]) throws -> GenerationSchema {
        let entry = DynamicGenerationSchema(
            name: "Placement",
            properties: [
                .init(name: "numero", description: "Le numéro de l'idée.", schema: DynamicGenerationSchema(type: Int.self)),
                .init(name: "theme", description: "Son thème.", schema: DynamicGenerationSchema(name: "Theme", anyOf: themes)),
            ]
        )
        let root = DynamicGenerationSchema(
            name: "Rangement",
            properties: [
                .init(name: "idees", description: "Une entrée par idée, dans l'ordre.", schema: DynamicGenerationSchema(arrayOf: entry)),
            ]
        )
        return try GenerationSchema(root: root, dependencies: [])
    }

    private static func groupKey(_ ideas: [Idea]) -> String {
        ideas.map { "\($0.id.uuidString):\($0.text)" }.sorted().joined(separator: "|")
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

    // MARK: Workflow

    /// Turns a request in plain words into a change of the workflow, applied to a copy for the user to accept.
    /// The model first says what kind of change is asked, then fills only that one, picking blocks and
    /// positions from closed lists: left free, it changed blocks nobody asked about.
    func proposeChange(to workflow: Workflow, request: String) async throws -> WorkflowProposal {
        let context = """
            Un workflow est une suite de blocs qui s'enchaînent. Types de blocs : Déclencheur (ce qui lance le workflow), \
            Étape Claude (Claude Code fait un travail), IA locale (un petit texte écrit sur le Mac), \
            Contrôle (une commande qui réussit ou échoue, comme les tests), Toi (le développeur valide), \
            Action (une commande ou une notification, comme git merge). Réponds en français, avec des textes courts.
            """
        let prompt = "Workflow actuel :\n\(workflow.description)\n\nDemande : \(request)"
        let titles = workflow.orderedBlocks.map(\.title)
        do {
            let intent = try await LanguageModelSession(instructions: context + " Dis quel genre de changement la demande veut.")
                .respond(to: prompt, generating: WorkflowIntent.self).content.action
            let session = LanguageModelSession(instructions: context + " Fais seulement ce que la demande dit.")
            var edits = WorkflowEdits()
            switch intent {
            case .ajouter:
                let positions = titles.flatMap { ["avant « \($0) »", "après « \($0) »"] }
                var properties: [DynamicGenerationSchema.Property] = [
                    .init(name: "explication", description: "Une phrase qui dit ce que tu ajoutes.", schema: .init(type: String.self)),
                    .init(name: "titre", description: "Titre court du nouveau bloc, deux ou trois mots.", schema: .init(type: String.self)),
                    .init(name: "type", description: "Le type du nouveau bloc.", schema: .init(name: "Type", anyOf: WorkflowBlockKind.allCases.map(\.aiChoice))),
                    .init(name: "consigne", description: "La consigne ou la commande du bloc, une phrase.", schema: .init(type: String.self)),
                ]
                if !positions.isEmpty {
                    properties.append(.init(name: "position", description: "Où le placer, d'après les mots de la demande.", schema: .init(name: "Position", anyOf: positions)))
                }
                let content = try await session.respond(to: prompt, schema: GenerationSchema(root: .init(name: "Ajout", properties: properties), dependencies: [])).content
                edits.explanation = try content.value(String.self, forProperty: "explication")
                let typeTitle = try content.value(String.self, forProperty: "type")
                var position: (before: Bool, title: String)?
                if !positions.isEmpty {
                    let chosen = try content.value(String.self, forProperty: "position")
                    if let index = positions.firstIndex(of: chosen) {
                        position = (index % 2 == 0, titles[index / 2])
                    }
                }
                edits.added.append(.init(
                    title: try content.value(String.self, forProperty: "titre"),
                    kind: WorkflowBlockKind.allCases.first { $0.aiChoice == typeTitle } ?? .claude,
                    detail: try content.value(String.self, forProperty: "consigne"),
                    position: position
                ))
            case .supprimer, .desactiver, .reactiver:
                guard !titles.isEmpty else {
                    break
                }
                // One yes/no per block: asked for a list, the model returned the blocks it was not asked about.
                var properties: [DynamicGenerationSchema.Property] = [
                    .init(name: "explication", description: "Une phrase qui dit ce que tu changes, avec le titre exact de chaque bloc entre « ».", schema: .init(type: String.self)),
                ]
                let verb = switch intent {
                case .supprimer: "supprimer"
                case .desactiver: "désactiver"
                default: "réactiver"
                }
                for (index, title) in titles.enumerated() {
                    properties.append(.init(name: "bloc\(index + 1)", description: "Vrai si la demande veut \(verb) le bloc « \(title) », faux s'il doit rester tel quel.", schema: .init(type: Bool.self)))
                }
                let content = try await session.respond(to: prompt, schema: GenerationSchema(root: .init(name: "Blocs", properties: properties), dependencies: [])).content
                edits.explanation = try content.value(String.self, forProperty: "explication")
                // The sentence names the right blocks far more reliably than the yes/no answers do.
                let quoted = Self.blocksQuoted(in: edits.explanation, among: titles)
                let blocks = try quoted.isEmpty
                    ? titles.indices.filter { try content.value(Bool.self, forProperty: "bloc\($0 + 1)") }.map { titles[$0] }
                    : quoted
                switch intent {
                case .supprimer: edits.removed = blocks
                case .desactiver: edits.disabled = blocks
                default: edits.enabled = blocks
                }
            case .modifier:
                guard !titles.isEmpty else {
                    break
                }
                let root = DynamicGenerationSchema(name: "Modification", properties: [
                    .init(name: "explication", description: "Une phrase qui dit ce que tu changes.", schema: .init(type: String.self)),
                    .init(name: "bloc", description: "Le bloc dont parle la demande.", schema: .init(name: "Bloc", anyOf: titles)),
                    .init(name: "nouveauTitre", description: "Son nouveau titre, ou vide pour le garder.", schema: .init(type: String.self)),
                    .init(name: "nouvelleConsigne", description: "Sa nouvelle consigne ou commande, ou vide pour la garder.", schema: .init(type: String.self)),
                ])
                let content = try await session.respond(to: prompt, schema: GenerationSchema(root: root, dependencies: [])).content
                edits.explanation = try content.value(String.self, forProperty: "explication")
                edits.modified.append(.init(
                    block: try content.value(String.self, forProperty: "bloc"),
                    title: try content.value(String.self, forProperty: "nouveauTitre"),
                    detail: try content.value(String.self, forProperty: "nouvelleConsigne")
                ))
            case .autre:
                break
            }
            return WorkflowProposal(edits: edits, base: workflow)
        } catch {
            throw Self.explain(error)
        }
    }

    /// The block titles written between « » in `text`, in the workflow's order.
    private static func blocksQuoted(in text: String, among titles: [String]) -> [String] {
        let quotes = text.components(separatedBy: "«").dropFirst().compactMap { $0.components(separatedBy: "»").first }
            .map { Workflow.normalized($0) }
        return titles.filter { quotes.contains(Workflow.normalized($0)) }
    }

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
enum WorkflowIntentKind {
    case ajouter
    case supprimer
    case modifier
    case desactiver
    case reactiver
    case autre
}

@Generable
struct WorkflowIntent {
    @Guide(description: "Ajouter un bloc, supprimer des blocs, modifier le titre ou la consigne d'un bloc, désactiver ou réactiver des blocs, ou autre chose.")
    var action: WorkflowIntentKind
}

/// What the local AI asked to change, in its own words, before it is applied.
struct WorkflowEdits {
    struct Added {
        let title: String
        let kind: WorkflowBlockKind
        let detail: String
        /// Before or after which block; nil puts it at the end.
        let position: (before: Bool, title: String)?
    }

    struct Modified {
        let block: String
        let title: String
        let detail: String
    }

    var explanation = ""
    var added: [Added] = []
    var removed: [String] = []
    var modified: [Modified] = []
    var disabled: [String] = []
    var enabled: [String] = []
}

/// A change the local AI proposed, already applied to a copy of the workflow.
struct WorkflowProposal {
    let explanation: String
    let result: Workflow
    let added: Set<UUID>
    let changed: Set<UUID>
    let summary: [String]
    let details: [String]

    init(edits: WorkflowEdits, base: Workflow) {
        var workflow = base
        var added = Set<UUID>()
        var changed = Set<UUID>()
        var summary: [String] = []
        var details: [String] = []

        for item in edits.modified {
            guard let block = workflow.blockNamed(item.block), let index = workflow.blocks.firstIndex(where: { $0.id == block.id }) else {
                continue
            }
            let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let detail = item.detail.trimmingCharacters(in: .whitespacesAndNewlines)
            var didChange = false
            if !title.isEmpty, title != block.title {
                workflow.blocks[index].title = title
                didChange = true
            }
            if !detail.isEmpty, detail != block.detail {
                workflow.blocks[index].detail = detail
                details.append("\(block.kind.detailLabel) : « \(detail) »")
                didChange = true
            }
            if didChange {
                changed.insert(block.id)
                summary.append(title.isEmpty || title == block.title ? "~ \(block.title) modifié" : "~ \(block.title) → \(title)")
            }
        }
        for (names, disable) in [(edits.disabled, true), (edits.enabled, false)] {
            for name in names {
                guard let block = workflow.blockNamed(name), block.isDisabled != disable,
                      let index = workflow.blocks.firstIndex(where: { $0.id == block.id }) else {
                    continue
                }
                workflow.blocks[index].isDisabled = disable
                changed.insert(block.id)
                summary.append("~ \(block.title) \(disable ? "désactivé" : "réactivé")")
            }
        }
        for name in edits.removed {
            guard let block = workflow.blockNamed(name) else {
                continue
            }
            workflow.remove(block.id)
            changed.remove(block.id)
            summary.append("− \(block.title)")
        }
        for item in edits.added {
            let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !title.isEmpty else {
                continue
            }
            let block = WorkflowBlock(kind: item.kind, title: title, detail: item.detail.trimmingCharacters(in: .whitespacesAndNewlines))
            if let position = item.position, let anchor = workflow.blockNamed(position.title) {
                if position.before {
                    workflow.insert(block, before: anchor.id)
                } else {
                    workflow.insert(block, after: anchor.id)
                }
            } else if let last = workflow.orderedBlocks.last {
                workflow.insert(block, after: last.id)
            } else {
                workflow.blocks.append(block)
            }
            added.insert(block.id)
            summary.append("+ \(title) (\(item.kind.title))")
            if !block.detail.isEmpty {
                details.append("\(block.kind.detailLabel) : « \(block.detail) »")
            }
        }

        // A graph still in the tidy rows stays tidy; one the user arranged by hand keeps its places.
        var tidy = base
        tidy.arrange()
        if tidy.blocks.map(\.origin) == base.blocks.map(\.origin) {
            workflow.arrange()
        }

        explanation = edits.explanation.trimmingCharacters(in: .whitespacesAndNewlines)
        result = workflow
        self.added = added
        self.changed = changed
        self.summary = summary
        self.details = details
    }

    var isEmpty: Bool {
        summary.isEmpty
    }
}

@Generable
struct IdeaThemeTitles {
    @Guide(description: "Pour chaque idée, dans l'ordre, son sujet en quelques mots (ce dont elle parle vraiment).")
    var sujets: [String]
    @Guide(description: "Deux à quatre titres de thèmes qui regroupent des sujets proches.", .count(2...4))
    var titres: [String]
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
