import Foundation
import Observation

/// What a block of a workflow does.
enum WorkflowBlockKind: String, Codable, CaseIterable, Identifiable {
    case trigger
    case claude
    case localAI
    case check
    case human
    case action

    var id: String { rawValue }

    var title: String {
        switch self {
        case .trigger: "Déclencheur"
        case .claude: "Étape Claude"
        case .localAI: "IA locale"
        case .check: "Contrôle"
        case .human: "Toi"
        case .action: "Action"
        }
    }

    /// The name of its `Icon`; a step of Claude is drawn as a companion instead.
    var symbol: String? {
        switch self {
        case .trigger: "bolt"
        case .claude: nil
        case .localAI: Icon.spark
        case .check: "checkmark"
        case .human: "person"
        case .action: "gearshape"
        }
    }

    /// What the block's detail holds, as the label of its field.
    var detailLabel: String {
        switch self {
        case .trigger: "Quand"
        case .claude, .localAI: "Consigne"
        case .check, .action: "Commande"
        case .human: "Ce que tu valides"
        }
    }

    var defaultTitle: String {
        switch self {
        case .trigger: "Quand…"
        case .claude: "Étape Claude"
        case .localAI: "IA locale"
        case .check: "Contrôle"
        case .human: "Valider"
        case .action: "Action"
        }
    }
}

/// How a workflow starts: by hand, or by itself on an event Kōbō watches while it runs.
enum WorkflowStart: String, Codable, CaseIterable, Identifiable {
    case manual
    case daily
    case commit
    case sessionEnd

    var id: String { rawValue }

    var title: String {
        switch self {
        case .manual: "À la main"
        case .daily: "Chaque jour"
        case .commit: "À chaque commit"
        case .sessionEnd: "Quand une session finit"
        }
    }
}

struct WorkflowBlock: Codable, Identifiable, Hashable {
    var id = UUID()
    var kind: WorkflowBlockKind
    var title: String
    var detail: String
    var x: Double = 0
    var y: Double = 0
    var isDisabled = false
    /// For a trigger: how the workflow starts, by hand when nil. Optional so older workflow.json files still read.
    var start: WorkflowStart?
    /// For a daily start: the time, in minutes after midnight.
    var startMinutes: Int?
    var weekdaysOnly: Bool?

    var startMode: WorkflowStart {
        start ?? .manual
    }

    /// What fits under the trigger's title on its card.
    var startCardSummary: String {
        switch startMode {
        case .daily:
            let minutes = startMinutes ?? 9 * 60
            let time = String(format: "%d:%02d", minutes / 60, minutes % 60)
            return weekdaysOnly == true ? "En semaine, \(time)" : "Quotidien, \(time)"
        case .sessionEnd:
            return "Fin de session"
        case .manual, .commit:
            return startMode.title
        }
    }

    /// « Chaque jour à 9:00 », « En semaine à 9:00 », « À chaque commit »…
    var startSummary: String {
        switch startMode {
        case .daily:
            let minutes = startMinutes ?? 9 * 60
            let time = String(format: "%d:%02d", minutes / 60, minutes % 60)
            return weekdaysOnly == true ? "En semaine à \(time)" : "Chaque jour à \(time)"
        case .manual, .commit, .sessionEnd:
            return startMode.title
        }
    }

    static let size = CGSize(width: 168, height: 64)

    var origin: CGPoint {
        get { CGPoint(x: x, y: y) }
        set { x = newValue.x; y = newValue.y }
    }

    var frame: CGRect {
        CGRect(origin: origin, size: Self.size)
    }
}

/// An arrow between two blocks: the next step, or where to go back when a check fails.
struct WorkflowLink: Codable, Identifiable, Hashable {
    var from: UUID
    var to: UUID
    var onFailure = false
    /// How many tries before giving up, for a failure link.
    var retries = 3

    var id: String { "\(from.uuidString)>\(to.uuidString)\(onFailure ? "!" : "")" }
}

/// A project's workflow, kept as workflow.json at the root of the repository.
struct Workflow: Codable, Equatable {
    var name: String
    var blocks: [WorkflowBlock] = []
    var links: [WorkflowLink] = []

    func block(_ id: UUID) -> WorkflowBlock? {
        blocks.first { $0.id == id }
    }

    /// The trigger that starts the workflow: the first one in running order that isn't turned off.
    var trigger: WorkflowBlock? {
        orderedBlocks.first { $0.kind == .trigger && !$0.isDisabled }
    }

    /// The workflow has steps to run, not just its trigger.
    var hasSteps: Bool {
        blocks.contains { !$0.isDisabled && $0.kind != .trigger }
    }

    func next(of id: UUID) -> [UUID] {
        links.filter { $0.from == id && !$0.onFailure }.map(\.to)
    }

    func previous(of id: UUID) -> [UUID] {
        links.filter { $0.to == id && !$0.onFailure }.map(\.from)
    }

    /// The blocks in the order they run: from the blocks nothing leads to, along the next-step links,
    /// then any block left out.
    var orderedBlocks: [WorkflowBlock] {
        var seen = Set<UUID>()
        var order: [WorkflowBlock] = []
        let starts = blocks.filter { previous(of: $0.id).isEmpty }
        var queue = starts.map(\.id)
        while !queue.isEmpty {
            let id = queue.removeFirst()
            guard seen.insert(id).inserted, let block = block(id) else {
                continue
            }
            order.append(block)
            queue.insert(contentsOf: next(of: id), at: 0)
        }
        order += blocks.filter { !seen.contains($0.id) }
        return order
    }

    private static let blocksPerRow = 4

    /// Lays the blocks out in rows of four, each read from left to right.
    mutating func arrange() {
        place { index in
            CGPoint(x: Double(index % Self.blocksPerRow) * 216, y: Double(index / Self.blocksPerRow) * 200)
        }
    }

    /// Whether the blocks are where Kōbō used to put them, in rows that turned back on themselves, never moved since.
    var hasFormerArrangement: Bool {
        var former = self
        former.place { index in
            let row = index / Self.blocksPerRow
            let column = index % Self.blocksPerRow
            return CGPoint(x: 40 + Double(row % 2 == 1 ? Self.blocksPerRow - 1 - column : column) * 220, y: 60 + Double(row) * 190)
        }
        return !blocks.isEmpty && former.blocks == blocks
    }

    private mutating func place(_ position: (Int) -> CGPoint) {
        for (order, block) in orderedBlocks.enumerated() {
            if let index = blocks.firstIndex(where: { $0.id == block.id }) {
                blocks[index].origin = position(order)
            }
        }
    }

    mutating func remove(_ id: UUID) {
        let before = previous(of: id)
        let after = next(of: id)
        blocks.removeAll { $0.id == id }
        links.removeAll { $0.from == id || $0.to == id }
        // Keep the chain whole: what led to the block now leads to what came after it.
        for from in before {
            for to in after where !links.contains(where: { $0.from == from && $0.to == to && !$0.onFailure }) {
                links.append(WorkflowLink(from: from, to: to))
            }
        }
    }

    /// Puts `block` right after `anchor`, between it and its next steps.
    mutating func insert(_ block: WorkflowBlock, after anchor: UUID) {
        var block = block
        let following = next(of: anchor)
        links.removeAll { $0.from == anchor && !$0.onFailure }
        links.append(WorkflowLink(from: anchor, to: block.id))
        for to in following {
            links.append(WorkflowLink(from: block.id, to: to))
        }
        if let anchorBlock = self.block(anchor) {
            block.origin = CGPoint(x: anchorBlock.x + 40, y: anchorBlock.y + 100)
        }
        blocks.append(block)
    }

    /// Puts `block` right before `anchor`.
    mutating func insert(_ block: WorkflowBlock, before anchor: UUID) {
        let previous = previous(of: anchor)
        if let first = previous.first {
            insert(block, after: first)
            return
        }
        var block = block
        if let anchorBlock = self.block(anchor) {
            block.origin = CGPoint(x: anchorBlock.x - 40, y: anchorBlock.y + 100)
        }
        blocks.append(block)
        links.append(WorkflowLink(from: block.id, to: anchor))
    }

    /// The block whose title is closest to what the AI named, if any.
    func blockNamed(_ name: String) -> WorkflowBlock? {
        let wanted = Self.normalized(name)
        guard !wanted.isEmpty else {
            return nil
        }
        return blocks.first { Self.normalized($0.title) == wanted }
            ?? blocks.first { Self.normalized($0.title).contains(wanted) || wanted.contains(Self.normalized($0.title)) }
    }

    static func normalized(_ text: String) -> String {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: Locale(identifier: "fr_FR"))
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// The text the local AI reads: one numbered line per block, in running order.
    var description: String {
        orderedBlocks.enumerated().map { index, block in
            var line = "\(index + 1). « \(block.title) » (\(block.kind.title))"
            if !block.detail.isEmpty {
                line += " — \(block.detail)"
            }
            if block.isDisabled {
                line += " [désactivé]"
            }
            for link in links where link.from == block.id && link.onFailure {
                if let target = self.block(link.to) {
                    line += " ; en cas d'échec, retour à « \(target.title) » (\(link.retries) essais max)"
                }
            }
            return line
        }.joined(separator: "\n")
    }
}

// MARK: Templates

enum WorkflowTemplate: String, CaseIterable, Identifiable {
    case ideaToDelivery
    case specKit
    case bugFix
    case release

    var id: String { rawValue }

    var title: String {
        switch self {
        case .ideaToDelivery: "De l'idée à la livraison"
        case .specKit: "Cycle spec-kit"
        case .bugFix: "Correction de bug"
        case .release: "Sortie d'une version"
        }
    }

    func make() -> Workflow {
        typealias Step = (WorkflowBlockKind, String, String)
        let steps: [Step]
        var failure: (from: Int, to: Int)?
        switch self {
        case .ideaToDelivery:
            steps = [
                (.trigger, "Idée lancée", "Quand une idée du projet est lancée"),
                (.localAI, "Consigne", "Écris la consigne à partir de l'idée"),
                (.claude, "Planifier", "Propose un plan, sans coder"),
                (.human, "Valider le plan", "Le plan proposé"),
                (.claude, "Coder", "Code le plan dans une copie de travail"),
                (.check, "Tests OK ?", "Lancer les tests du projet"),
                (.human, "Valider la fusion", "Le diff, via Island"),
                (.action, "Fusion + journal", "git merge"),
            ]
            failure = (5, 4)
        case .specKit:
            steps = [
                (.trigger, "Nouvelle fonctionnalité", "Quand tu décris une fonctionnalité"),
                (.claude, "Spécifier", "/speckit.specify"),
                (.claude, "Clarifier", "/speckit.clarify"),
                (.human, "Valider la spec", "La spécification"),
                (.claude, "Planifier", "/speckit.plan"),
                (.claude, "Découper", "/speckit.tasks"),
                (.claude, "Implémenter", "/speckit.implement"),
                (.check, "Tests OK ?", "Lancer les tests du projet"),
                (.human, "Valider la fusion", "Le diff, via Island"),
            ]
            failure = (7, 6)
        case .bugFix:
            steps = [
                (.trigger, "Bug signalé", "Quand tu décris un bug"),
                (.claude, "Reproduire", "Écris un test qui échoue à cause du bug"),
                (.claude, "Corriger", "Corrige le bug sans toucher au reste"),
                (.check, "Test OK ?", "Lancer les tests du projet"),
                (.claude, "Relecture", "Relis le diff, signale les problèmes, ne modifie rien"),
                (.human, "Valider", "La correction"),
                (.action, "Fusion", "git merge"),
            ]
            failure = (3, 2)
        case .release:
            steps = [
                (.trigger, "Avant une version", "Quand tu prépares une version"),
                (.check, "Tests OK ?", "Lancer les tests du projet"),
                (.localAI, "Notes de version", "Résume le journal depuis la dernière version"),
                (.human, "Valider les notes", "Les notes de version"),
                (.action, "Tag de version", "git tag"),
                (.action, "Pousser le tag", "git push --tags"),
            ]
        }
        var workflow = Workflow(name: title)
        workflow.blocks = steps.map { WorkflowBlock(kind: $0.0, title: $0.1, detail: $0.2) }
        for index in workflow.blocks.indices.dropLast() {
            workflow.links.append(WorkflowLink(from: workflow.blocks[index].id, to: workflow.blocks[index + 1].id))
        }
        if let failure {
            workflow.links.append(WorkflowLink(from: workflow.blocks[failure.from].id, to: workflow.blocks[failure.to].id, onFailure: true))
        }
        workflow.arrange()
        return workflow
    }
}

// MARK: Document

/// The workflow of one repository, saved to its workflow.json as it is edited, with undo.
@Observable
@MainActor
final class WorkflowDocument {
    let repositoryPath: String
    private(set) var workflow: Workflow?
    private(set) var loadError: String?
    private var undoStack: [Workflow?] = []
    @ObservationIgnored private var saveTask: Task<Void, Never>?

    init(repositoryPath: String) {
        self.repositoryPath = repositoryPath
        load()
    }

    var fileURL: URL {
        URL(fileURLWithPath: repositoryPath).appending(path: "workflow.json")
    }

    /// The workflow saved in a repository, read without keeping a document open.
    static func read(in repositoryPath: String) -> Workflow? {
        guard let data = try? Data(contentsOf: URL(fileURLWithPath: repositoryPath).appending(path: "workflow.json")) else {
            return nil
        }
        return try? JSONDecoder().decode(Workflow.self, from: data)
    }

    static func exists(in repositoryPath: String) -> Bool {
        FileManager.default.fileExists(atPath: URL(fileURLWithPath: repositoryPath).appending(path: "workflow.json").path)
    }

    var canUndo: Bool {
        !undoStack.isEmpty
    }

    func load() {
        guard let data = try? Data(contentsOf: fileURL) else {
            workflow = nil
            return
        }
        do {
            var saved = try JSONDecoder().decode(Workflow.self, from: data)
            if saved.hasFormerArrangement {
                saved.arrange()
            }
            workflow = saved
            loadError = nil
        } catch {
            loadError = "workflow.json n'a pas pu être lu : \(error.localizedDescription)"
        }
    }

    /// Changes the workflow; `undoable: false` for the many small steps of a drag, recorded once at its start.
    func update(undoable: Bool = true, _ change: (inout Workflow) -> Void) {
        guard var current = workflow else {
            return
        }
        if undoable {
            recordUndo()
        }
        change(&current)
        workflow = current
        scheduleSave()
    }

    func replace(with workflow: Workflow) {
        recordUndo()
        self.workflow = workflow
        scheduleSave()
    }

    func recordUndo() {
        if let last = undoStack.last, last == workflow {
            return
        }
        undoStack.append(workflow)
        if undoStack.count > 60 {
            undoStack.removeFirst()
        }
    }

    func undo() {
        guard let previous = undoStack.popLast() else {
            return
        }
        workflow = previous
        if previous == nil {
            try? FileManager.default.removeItem(at: fileURL)
        } else {
            scheduleSave()
        }
    }

    private func scheduleSave() {
        saveTask?.cancel()
        saveTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(300))
            guard !Task.isCancelled else {
                return
            }
            self?.save()
        }
    }

    func save() {
        guard let workflow else {
            return
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        if let data = try? encoder.encode(workflow) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}

/// Which project's workflow a window edits.
struct WorkflowReference: Hashable, Codable {
    let repositoryPath: String
}

extension WorkflowBlockKind {
    /// The type as the local AI picks it, with a hint of what goes there.
    var aiChoice: String {
        switch self {
        case .trigger: "Déclencheur (ce qui lance le workflow)"
        case .claude: "Étape Claude (Claude Code fait un travail)"
        case .localAI: "IA locale (un petit texte écrit sur le Mac)"
        case .check: "Contrôle (une vérification qui réussit ou échoue)"
        case .human: "Toi (tu valides)"
        case .action: "Action (une commande ou une notification)"
        }
    }
}
