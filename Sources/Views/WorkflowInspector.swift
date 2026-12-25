import SwiftUI

/// The panel at the right of a workflow. It shows the block that is selected, or the one a run is at: what there is to
/// validate, its instructions, what comes next. The local AI's proposals take its place until they are answered.
struct WorkflowInspector: View {
    @Environment(SessionStore.self) private var store
    let document: WorkflowDocument
    let run: WorkflowRun?
    let color: Color
    @Binding var selection: UUID?
    @Binding var proposal: WorkflowProposal?

    /// The selected block, else the one the run waits on, works on or stopped at.
    private var shownBlock: WorkflowBlock? {
        (selection ?? run?.currentBlockID).flatMap { document.workflow?.block($0) }
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                Group {
                    if let proposal {
                        WorkflowProposalView(proposal: proposal, onRefuse: { self.proposal = nil }) {
                            document.replace(with: proposal.result)
                            self.proposal = nil
                        }
                    } else if let block = shownBlock {
                        WorkflowBlockSettings(document: document, blockID: block.id, run: run, color: color) {
                            selection = nil
                        }
                        .id(block.id)
                    } else if let workflow = document.workflow {
                        overview(workflow)
                    }
                }
                .padding(20)
            }
            .scrollBounceBehavior(.basedOnSize)
            if document.workflow != nil {
                WorkflowAIBar(document: document, proposal: $proposal)
                    .padding(12)
            }
        }
    }

    /// Nothing selected: the workflow itself.
    private func overview(_ workflow: Workflow) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            InspectorTitle(workflow.name) {
                Image(systemName: "square.stack")
                    .font(.system(size: 18))
            }
            Text(workflow.blocks.isEmpty
                 ? "Glisse un premier bloc depuis la gauche."
                 : "Clique un bloc pour le régler. Glisse-en un depuis la gauche pour l'ajouter, tire son bord droit pour le relier à un autre.")
                .typography(13, 19)
                .foregroundStyle(Theme.secondaryText)
                .padding(.top, 16)
            if let run, case .failed(let reason) = run.status {
                InspectorOutput(title: "Dernière exécution", text: reason)
                    .padding(.top, 18)
            }
            Hairline()
                .padding(.top, 20)
                .padding(.bottom, 16)
            VStack(spacing: 12) {
                InspectorRow("Blocs") { Text("\(workflow.blocks.count)") }
                if let trigger = workflow.trigger {
                    InspectorRow("Démarrage") { Text(trigger.startSummary) }
                }
            }
        }
    }
}

// MARK: Pieces

private struct InspectorTitle<Icon: View>: View {
    let title: String
    let icon: Icon

    init(_ title: String, @ViewBuilder icon: () -> Icon) {
        self.title = title
        self.icon = icon()
    }

    var body: some View {
        HStack(spacing: 10) {
            icon
                .frame(width: 24, height: 24)
                .accessibilityHidden(true)
            Text(title)
                .typography(17, 22, .bold)
                .accessibilityAddTraits(.isHeader)
            Spacer(minLength: 0)
        }
        .frame(minHeight: 28)
    }
}

private struct InspectorRow<Value: View>: View {
    let label: String
    let value: Value

    init(_ label: String, @ViewBuilder value: () -> Value) {
        self.label = label
        self.value = value()
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(label)
                .foregroundStyle(Theme.secondaryText)
                .layoutPriority(1)
            Spacer(minLength: 0)
            value
        }
        .typography(13, 18)
        .lineLimit(1)
    }
}

/// What a step gave, or why it failed, in full.
private struct InspectorOutput: View {
    let title: String
    let text: String

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title)
                .typography(12, 16)
                .foregroundStyle(Theme.secondaryText)
            ScrollView {
                Text(text)
                    .typography(12, 17)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(12)
            }
            .scrollBounceBehavior(.basedOnSize)
            .frame(maxHeight: 200)
            .fixedSize(horizontal: false, vertical: true)
            .background(Theme.code, in: .rect(cornerRadius: 12, style: .continuous))
        }
    }
}

/// A value that opens a menu: plain text until the pointer is on it.
private struct ValueButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        Value(configuration: configuration)
    }

    private struct Value: View {
        let configuration: ButtonStyleConfiguration
        @State private var isHovered = false

        var body: some View {
            configuration.label
                .typography(13, 18)
                .lineLimit(1)
                .background {
                    if isHovered || configuration.isPressed {
                        Theme.control
                            .clipShape(.rect(cornerRadius: 6, style: .continuous))
                            .padding(.horizontal, -8)
                            .padding(.vertical, -3)
                    }
                }
                .contentShape(.rect)
                .onHover { isHovered = $0 }
        }
    }
}

// MARK: Block

private struct WorkflowBlockSettings: View {
    let document: WorkflowDocument
    let blockID: UUID
    let run: WorkflowRun?
    let color: Color
    let onRemoved: () -> Void

    /// The instructions of a block being validated give their place to what there is to validate, unless asked for.
    @State private var showsDetail = false
    /// One step back for everything typed while the block is shown.
    @State private var hasRecordedUndo = false

    var body: some View {
        if let workflow = document.workflow, let block = workflow.block(blockID) {
            let state = run?.state(of: blockID)

            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 10) {
                    WorkflowKindIcon(kind: block.kind, size: 24)
                    TextField("Titre", text: binding(\.title))
                        .textFieldStyle(.plain)
                        .font(.system(size: 17, weight: .bold))
                        .help("Renommer le bloc")
                    blockMenu(block, isWaiting: state == .needsYou)
                }

                if state == .needsYou, let validation = run?.pendingValidation, let live = run?.live {
                    ValidationText(text: validation.validationSummary)
                        .padding(.top, 16)
                    PausedAnswers(for: validation.id) {
                        HStack(spacing: 8) {
                            Button("Refuser") { live.deny(validation) }
                                .buttonStyle(.kobo(.secondary, fillsWidth: true))
                            Button("Valider") { live.allow(validation) }
                                .buttonStyle(.kobo(.primary, fillsWidth: true))
                        }
                    }
                    .padding(.top, 18)
                }
                if state != .needsYou || showsDetail {
                    detailField(block)
                        .padding(.top, 16)
                }
                if state != .needsYou, let output = run?.outputs[blockID], !output.isEmpty {
                    InspectorOutput(title: state == .failed ? "Pourquoi l'étape a échoué" : "Dernier résultat", text: output)
                        .padding(.top, 16)
                }

                Hairline()
                    .padding(.top, 20)
                    .padding(.bottom, 16)
                VStack(alignment: .leading, spacing: 12) {
                    InspectorRow("Type") {
                        Menu {
                            kindPicker
                        } label: {
                            Text(block.kind.title)
                        }
                        .menuStyle(.button)
                        .buttonStyle(ValueButtonStyle())
                        .menuIndicator(.hidden)
                        .fixedSize()
                    }
                    if block.kind == .trigger {
                        startRows(block)
                    }
                    ForEach(workflow.links.filter { $0.from == blockID }) { link in
                        linkRow(link, target: workflow.block(link.to)?.title ?? "?", canFail: block.kind == .check)
                    }
                    InspectorRow("Désactivé") {
                        Toggle("Désactivé", isOn: binding(\.isDisabled))
                            .labelsHidden()
                            .toggleStyle(.switch)
                            .controlSize(.small)
                            .tint(color)
                    }
                }
            }
        }
    }

    private var kindPicker: some View {
        Picker("Type", selection: binding(\.kind)) {
            ForEach(WorkflowBlockKind.allCases) { Text($0.title).tag($0) }
        }
        .pickerStyle(.inline)
        .labelsHidden()
    }

    private func blockMenu(_ block: WorkflowBlock, isWaiting: Bool) -> some View {
        Menu {
            if isWaiting {
                Toggle("Afficher la consigne du bloc", isOn: $showsDetail)
            }
            Menu("Type") { kindPicker }
            Toggle("Désactivé", isOn: binding(\.isDisabled))
            Divider()
            Button("Supprimer le bloc", systemImage: "trash", role: .destructive) {
                onRemoved()
                document.update { $0.remove(blockID) }
            }
        } label: {
            IconLabel(symbol: "ellipsis", size: 28, color: Theme.secondaryText)
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Réglages du bloc")
        .help("Réglages du bloc")
    }

    private func detailField(_ block: WorkflowBlock) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(block.kind.detailLabel)
                .typography(12, 16)
                .foregroundStyle(Theme.secondaryText)
            TextField(block.kind.detailLabel, text: binding(\.detail), prompt: Text(placeholder(block.kind)).foregroundStyle(Theme.secondaryText), axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13, design: block.kind == .check || block.kind == .action ? .monospaced : .default))
                .lineSpacing(3)
                .lineLimit(2...8)
                .padding(12)
                .background(Theme.code, in: .rect(cornerRadius: 12, style: .continuous))
        }
    }

    // MARK: Start

    /// How the workflow starts: by hand, or by itself while Kōbō runs.
    @ViewBuilder
    private func startRows(_ block: WorkflowBlock) -> some View {
        InspectorRow("Démarrage") {
            Menu {
                Picker("Démarrage", selection: Binding(
                    get: { block.startMode },
                    set: { mode in change { $0.start = mode == .manual ? nil : mode } }
                )) {
                    ForEach(WorkflowStart.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } label: {
                Text(block.startMode.title)
            }
            .menuStyle(.button)
            .buttonStyle(ValueButtonStyle())
            .menuIndicator(.hidden)
            .fixedSize()
        }
        if block.startMode == .daily {
            InspectorRow("Heure") {
                DatePicker("Heure", selection: Binding(
                    get: {
                        let minutes = block.startMinutes ?? 9 * 60
                        return Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: Date()) ?? Date()
                    },
                    set: { date in
                        let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                        change { $0.startMinutes = (parts.hour ?? 9) * 60 + (parts.minute ?? 0) }
                    }
                ), displayedComponents: .hourAndMinute)
                .labelsHidden()
                .controlSize(.small)
            }
            InspectorRow("En semaine seulement") {
                Toggle("En semaine seulement", isOn: Binding(
                    get: { block.weekdaysOnly == true },
                    set: { value in change { $0.weekdaysOnly = value } }
                ))
                .labelsHidden()
                .toggleStyle(.switch)
                .controlSize(.small)
                .tint(color)
            }
        }
        if let note = startNote(block.startMode) {
            Text(note)
                .typography(12, 17)
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func startNote(_ mode: WorkflowStart) -> String? {
        let always = "Seulement quand Kōbō est ouvert. Jamais deux exécutions en même temps."
        return switch mode {
        case .manual: nil
        case .daily: always
        case .commit: "Part quand un nouveau commit arrive sur la branche du projet, sauf les fusions faites par un workflow. \(always)"
        case .sessionEnd: "Part quand une session du projet finit de répondre, sauf la session du workflow lui-même. \(always)"
        }
    }

    // MARK: Links

    /// « Ensuite » or « En cas d'échec », with what can be done to the link in a menu.
    private func linkRow(_ link: WorkflowLink, target: String, canFail: Bool) -> some View {
        InspectorRow(link.onFailure ? "En cas d'échec" : "Ensuite") {
            Menu {
                if canFail || link.onFailure {
                    Picker("Suivre ce lien", selection: linkBinding(link, \.onFailure)) {
                        Text("Quand l'étape réussit").tag(false)
                        Text("Quand l'étape échoue").tag(true)
                    }
                    .pickerStyle(.inline)
                    if link.onFailure {
                        Picker("Essais avant d'abandonner", selection: linkBinding(link, \.retries)) {
                            ForEach(1..<10) { Text("\($0) essai\($0 > 1 ? "s" : "")").tag($0) }
                        }
                    }
                    Divider()
                }
                Button("Retirer ce lien", role: .destructive) {
                    document.update { $0.links.removeAll { $0.id == link.id } }
                }
            } label: {
                Text(link.onFailure ? "\(target), \(link.retries) essai\(link.retries > 1 ? "s" : "")" : target)
            }
            .menuStyle(.button)
            .buttonStyle(ValueButtonStyle())
            .menuIndicator(.hidden)
        }
    }

    private func placeholder(_ kind: WorkflowBlockKind) -> String {
        switch kind {
        case .trigger: "Quand une idée du projet est lancée"
        case .claude: "Ce que Claude doit faire"
        case .localAI: "Ce que l'IA locale doit écrire"
        case .check: "swift test"
        case .human: "Ce que tu dois valider"
        case .action: "git merge"
        }
    }

    // MARK: Changes

    private func change(_ change: (inout WorkflowBlock) -> Void) {
        if !hasRecordedUndo {
            document.recordUndo()
            hasRecordedUndo = true
        }
        document.update(undoable: false) { workflow in
            if let index = workflow.blocks.firstIndex(where: { $0.id == blockID }) {
                change(&workflow.blocks[index])
            }
        }
    }

    /// Reads the block afresh each time, falling back to its last known state: right after a delete,
    /// SwiftUI still reads the fields once while the panel changes.
    private func binding<Value>(_ keyPath: WritableKeyPath<WorkflowBlock, Value>) -> Binding<Value> {
        let lastKnown = document.workflow?.block(blockID)
        return Binding(
            get: { (document.workflow?.block(blockID) ?? lastKnown!)[keyPath: keyPath] },
            set: { value in change { $0[keyPath: keyPath] = value } }
        )
    }

    private func linkBinding<Value>(_ link: WorkflowLink, _ keyPath: WritableKeyPath<WorkflowLink, Value>) -> Binding<Value> {
        Binding(
            get: { (document.workflow?.links.first { $0.id == link.id } ?? link)[keyPath: keyPath] },
            set: { value in
                document.update { workflow in
                    if let index = workflow.links.firstIndex(where: { $0.id == link.id }) {
                        workflow.links[index][keyPath: keyPath] = value
                    }
                }
            }
        )
    }
}

/// What Claude sums up for a validation: paragraphs, its numbered or dashed points on a column of their own, and
/// quieter, the remark that follows them.
struct ValidationText: View {
    private struct Line: Identifiable {
        let id: Int
        var marker: String?
        var text: String
        var isRemark = false
    }

    private let lines: [Line]

    init(text: String) {
        var lines: [Line] = []
        for raw in text.split(separator: "\n") {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty else {
                continue
            }
            if let match = line.prefixMatch(of: /(\d+)[.)]\s+/) {
                lines.append(Line(id: lines.count, marker: "\(match.1).", text: String(line[match.range.upperBound...])))
            } else if let match = line.prefixMatch(of: /[-*•]\s+/) {
                lines.append(Line(id: lines.count, marker: "•", text: String(line[match.range.upperBound...])))
            } else {
                lines.append(Line(id: lines.count, text: line, isRemark: lines.contains { $0.marker != nil }))
            }
        }
        self.lines = lines
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(lines) { line in
                HStack(alignment: .firstTextBaseline, spacing: 0) {
                    if let marker = line.marker {
                        Text(marker)
                            .monospacedDigit()
                            .foregroundStyle(Theme.secondaryText)
                            .frame(width: 20, alignment: .leading)
                    }
                    Text(inlineMarkdown(line.text))
                        .foregroundStyle(line.isRemark ? Theme.secondaryText : Theme.text)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .typography(line.isRemark ? 12 : 13, line.isRemark ? 17 : 19)
                .padding(.top, line.id == 0 ? 0 : line.marker != nil && lines[line.id - 1].marker != nil ? 8 : 12)
            }
        }
        .textSelection(.enabled)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

// MARK: Local AI

/// What the local AI would change, already drawn on the graph, to accept or refuse.
private struct WorkflowProposalView: View {
    let proposal: WorkflowProposal
    let onRefuse: () -> Void
    let onAccept: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            InspectorTitle("Changement proposé") {
                Icon(Icon.spark, size: 19)
            }
            Text(proposal.explanation.isEmpty ? "Voici ce que je propose, le graphe le montre déjà." : proposal.explanation)
                .typography(13, 19)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.top, 16)
            VStack(alignment: .leading, spacing: 8) {
                ForEach(proposal.summary, id: \.self) { line in
                    HStack(alignment: .firstTextBaseline, spacing: 0) {
                        Text(line.prefix(1))
                            .foregroundStyle(Theme.secondaryText)
                            .frame(width: 20, alignment: .leading)
                        Text(line.dropFirst(2))
                    }
                    .typography(13, 19)
                }
            }
            .padding(.top, 12)
            ForEach(proposal.details, id: \.self) { line in
                Text(line)
                    .typography(12, 17)
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
            }
            HStack(spacing: 8) {
                Button("Refuser", action: onRefuse)
                    .buttonStyle(.kobo(.secondary, fillsWidth: true))
                    .keyboardShortcut(.cancelAction)
                Button("Accepter", action: onAccept)
                    .buttonStyle(.kobo(.primary, fillsWidth: true))
                    .keyboardShortcut(.defaultAction)
            }
            .padding(.top, 18)
            Text("⌘Z revient en arrière après avoir accepté.")
                .typography(12, 16)
                .foregroundStyle(Theme.secondaryText)
                .padding(.top, 12)
        }
        .textSelection(.enabled)
    }
}

/// Changing the workflow by saying it. What the AI answers when it has nothing to propose stays above the field.
private struct WorkflowAIBar: View {
    @Environment(SessionStore.self) private var store
    let document: WorkflowDocument
    @Binding var proposal: WorkflowProposal?

    @State private var request = ""
    @State private var asked: String?
    @State private var answer: String?

    private var isThinking: Bool {
        asked != nil && answer == nil && proposal == nil
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let asked, proposal == nil {
                VStack(alignment: .leading, spacing: 10) {
                    Text(asked)
                        .typography(13, 18)
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Theme.raised, in: .rect(cornerRadius: 16, style: .continuous))
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(.leading, 40)
                    HStack(alignment: .top, spacing: 8) {
                        if isThinking {
                            TypingDots()
                                .frame(height: 18)
                            Text("Je regarde le workflow…")
                        } else if let answer {
                            Text(answer)
                                .foregroundStyle(Theme.text)
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                            IconButton(title: "Effacer la réponse", symbol: "xmark", size: 24, iconSize: 11) {
                                self.asked = nil
                            }
                        }
                    }
                    .typography(13, 18)
                    .foregroundStyle(Theme.secondaryText)
                    .padding(.horizontal, 8)
                }
            }
            HStack(spacing: 12) {
                Icon(Icon.spark, size: 14)
                    .frame(width: 18)
                    .accessibilityHidden(true)
                TextField("Modifier avec l'IA locale", text: $request, prompt: Text(store.ai.isReady ? "Modifier avec l'IA locale…" : store.ai.statusText ?? "L'IA locale n'est pas disponible.").foregroundStyle(Theme.secondaryText), axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .lineLimit(1...4)
                    .onSubmit(send)
                    .disabled(!store.ai.isReady)
                    .help("Par exemple « Ajoute une relecture par Claude avant que je valide la fusion ». Le changement s'affiche sur le graphe avant que tu l'acceptes.")
                RoundAction(title: "Envoyer", symbol: "arrow.up", isReady: canSend, action: send)
                    .disabled(!canSend)
            }
            .padding(.leading, 14)
            .padding(.trailing, 6)
            .padding(.vertical, 6)
            .background(Theme.control, in: .rect(cornerRadius: 22, style: .continuous))
        }
    }

    private var canSend: Bool {
        !request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isThinking && store.ai.isReady
    }

    private func send() {
        guard canSend, let workflow = document.workflow else {
            return
        }
        let text = request.trimmingCharacters(in: .whitespacesAndNewlines)
        request = ""
        proposal = nil
        asked = text
        answer = nil
        Task {
            do {
                let ai = store.ai
                let result = try await ai.proposeChange(to: workflow, request: text)
                if result.isEmpty {
                    answer = "Je n'ai pas trouvé quoi changer. Essaie en nommant le bloc, par exemple « Supprime Planifier »."
                } else {
                    asked = nil
                    proposal = result
                }
            } catch {
                answer = error.localizedDescription
            }
        }
    }
}
