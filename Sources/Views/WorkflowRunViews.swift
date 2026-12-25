import SwiftUI

/// What a workflow run asks before it starts: the request its steps work from.
struct WorkflowLaunchForm: View {
    let workflow: Workflow
    let onLaunch: (String) -> Void
    let onCancel: () -> Void
    @State private var request = ""
    @FocusState private var isFocused: Bool

    private var hint: String {
        workflow.orderedBlocks.first { $0.kind == .trigger }?.detail ?? "Ce que le workflow doit faire"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Lancer « \(workflow.name) »")
                .typography(15, 20, .bold)
            Text(hint)
                .typography(13, 18)
                .foregroundStyle(Theme.secondaryText)
            TextField("Ta demande", text: $request, prompt: Text("Ta demande").foregroundStyle(Theme.secondaryText), axis: .vertical)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .lineLimit(3...8)
                .padding(12)
                .background(Theme.code, in: .rect(cornerRadius: 12, style: .continuous))
                .focused($isFocused)
            Text("Kōbō travaille dans une copie de travail : ton dossier ne change qu'à la fusion.")
                .typography(12, 16)
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Annuler", action: onCancel)
                    .buttonStyle(.kobo(.secondary, fillsWidth: true))
                    .keyboardShortcut(.cancelAction)
                Button("Lancer") {
                    onLaunch(request.trimmingCharacters(in: .whitespacesAndNewlines))
                }
                .buttonStyle(.kobo(.primary, fillsWidth: true))
                .keyboardShortcut(.defaultAction)
                .disabled(request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .padding(.top, 4)
        }
        .padding(20)
        .frame(width: 360)
        .onAppear { isFocused = true }
    }
}

extension WorkflowRun {
    /// « 4 min 12 s ».
    func duration(at date: Date) -> String {
        let seconds = max(0, Int((endedAt ?? date).timeIntervalSince(startedAt)))
        return seconds < 60 ? "\(seconds) s" : "\(seconds / 60) min \(seconds % 60) s"
    }

    /// How it ended, nil while it runs.
    var ending: String? {
        switch status {
        case .running: nil
        case .finished: "Terminé"
        case .failed: "Échec"
        case .stopped: "Arrêté"
        }
    }
}

/// At the top of the graph: the request being worked on and for how long, or the button that starts a run.
struct WorkflowRunPill: View {
    @Environment(SessionStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    let document: WorkflowDocument
    let workflow: Workflow
    let run: WorkflowRun?
    let onLaunched: () -> Void

    @State private var isLaunching = false

    var body: some View {
        Group {
            if let run {
                HStack(spacing: 8) {
                    Text(run.request)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .help(run.request)
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text([run.ending, run.duration(at: context.date)].compactMap { $0 }.joined(separator: ", "))
                            .font(.system(size: 12))
                            .monospacedDigit()
                            .foregroundStyle(Theme.secondaryText)
                            .fixedSize()
                    }
                    HStack(spacing: 0) {
                        if let sessionID = run.sessionID {
                            IconButton(title: "Ouvrir la conversation", symbol: "bubble.left", size: 32, iconSize: 14, help: "Ouvrir la conversation de Claude pour ce workflow") {
                                openWindow.session(sessionID)
                            }
                        }
                        if run.isActive {
                            IconButton(title: "Arrêter le workflow", symbol: "stop", size: 32, iconSize: 13, action: run.stop)
                        } else {
                            if workflow.hasSteps {
                                IconButton(title: "Relancer", symbol: "play", size: 32, iconSize: 13, help: "Faire tourner le workflow sur une autre demande") {
                                    isLaunching = true
                                }
                            }
                            IconButton(title: "Retirer ce suivi", symbol: "xmark", size: 32, iconSize: 12) {
                                store.dismissRun(run)
                            }
                        }
                    }
                }
                .padding(.leading, 16)
                .padding(.trailing, 4)
                .frame(minWidth: 160, idealWidth: 380, maxWidth: 380)
                .frame(height: Theme.buttonHeight)
                .glassBar(in: .capsule)
                .accessibilityElement(children: .contain)
                .accessibilityLabel("Exécution du workflow")
            } else if workflow.hasSteps {
                Button {
                    isLaunching = true
                } label: {
                    Label("Lancer", systemImage: "play")
                        .padding(.horizontal, 16)
                }
                .buttonStyle(GlassCapsuleStyle())
                .help("Faire tourner le workflow sur une demande")
            }
        }
        .popover(isPresented: $isLaunching, arrowEdge: .bottom) {
            WorkflowLaunchForm(workflow: workflow) { request in
                isLaunching = false
                store.startRun(of: workflow, request: request, in: document.repositoryPath)
                onLaunched()
            } onCancel: {
                isLaunching = false
            }
        }
    }
}

/// The current run in the project page: where it is, the validation it waits for, and how it ended.
struct WorkflowRunRow: View {
    @Environment(SessionStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    let run: WorkflowRun

    var body: some View {
        let validation = run.pendingValidation
        let state: SessionState = validation != nil ? .waiting : run.isActive ? .working : .sleeping

        SheetRow {
            CompanionView(state: state, color: store.looks.color(of: run.repositoryPath).color, size: 40)
        } content: {
            VStack(alignment: .leading, spacing: 3) {
                Text(run.request)
                    .typography(14, 20, .semibold)
                    .lineLimit(2)
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    Text("\(status), \(run.duration(at: context.date))")
                        .typography(12, 16)
                        .monospacedDigit()
                        .foregroundStyle(Theme.secondaryText)
                }
                if case .failed(let reason) = run.status {
                    Text(reason)
                        .typography(13, 19)
                        .foregroundStyle(Theme.bodyText)
                        .lineLimit(6)
                        .textSelection(.enabled)
                }
                if let validation, let live = run.live {
                    ValidationText(text: validation.validationSummary)
                        .padding(.top, 6)
                    PausedAnswers(for: validation.id) {
                        HStack(spacing: 8) {
                            Button("Refuser") { live.deny(validation) }
                                .buttonStyle(.kobo(.secondary, height: Theme.smallButtonHeight))
                            Button("Valider") { live.allow(validation) }
                                .buttonStyle(.kobo(.primary, height: Theme.smallButtonHeight))
                        }
                    }
                    .padding(.top, 10)
                }
            }
        } trailing: {
            HStack(spacing: 0) {
                if let sessionID = run.sessionID {
                    IconButton(title: "Ouvrir la conversation", symbol: "bubble.left", size: 32, iconSize: 14, help: "Ouvrir la conversation de Claude pour ce workflow") {
                        openWindow.session(sessionID)
                    }
                }
                if run.isActive {
                    IconButton(title: "Arrêter le workflow", symbol: "stop", size: 32, iconSize: 13, action: run.stop)
                } else {
                    IconButton(title: "Retirer ce suivi", symbol: "xmark", size: 32, iconSize: 12) {
                        store.dismissRun(run)
                    }
                }
            }
        }
    }

    private var status: String {
        let step = run.currentBlock.map { "« \($0.title) »" }
        if run.pendingValidation != nil {
            return "T'attend" + (step.map { " à l'étape \($0)" } ?? "")
        }
        if let ending = run.ending {
            return ending
        }
        return step.map { "Étape \($0)" } ?? "Préparation de la copie de travail"
    }
}

/// A past run in the project page: how it ended, and what each step gave when unfolded.
struct WorkflowHistoryRow: View {
    @Environment(\.openWindow) private var openWindow
    let record: WorkflowRunRecord
    @State private var isOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button {
                withAnimation(.snappy) { isOpen.toggle() }
            } label: {
                SheetRow(alignment: .center) {
                    Image(systemName: record.succeeded ? "checkmark" : record.outcome == "Arrêté" ? "stop" : "exclamationmark.triangle")
                        .font(.system(size: 15))
                        .foregroundStyle(Theme.secondaryText)
                        .frame(height: 34)
                } content: {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(record.request)
                            .typography(14, 20, .semibold)
                        Text("\(record.workflowName), \(record.startedAt.shortFrench), \(duration), \(record.outcome.prefix(1).lowercased() + record.outcome.dropFirst())")
                            .typography(12, 16)
                            .foregroundStyle(Theme.secondaryText)
                    }
                    .lineLimit(1)
                } trailing: {
                    HStack(spacing: 4) {
                        if let sessionID = record.sessionID {
                            IconButton(title: "Ouvrir la conversation", symbol: "bubble.left", size: 32, iconSize: 14, help: "Ouvrir la conversation de Claude") {
                                openWindow.session(sessionID)
                            }
                        }
                        Image(systemName: "chevron.right")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.secondaryText)
                            .rotationEffect(.degrees(isOpen ? 90 : 0))
                            .frame(width: 16)
                    }
                }
            }
            .buttonStyle(.plain)
            .accessibilityValue(isOpen ? "Déplié" : "Replié")
            if isOpen {
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(Array(record.steps.enumerated()), id: \.offset) { _, step in
                        HStack(alignment: .top, spacing: 8) {
                            WorkflowKindIcon(kind: step.kind, size: 16)
                                .foregroundStyle(Theme.secondaryText)
                                .frame(height: 18)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(step.title), \(step.outcome)")
                                    .typography(13, 18)
                                if let output = step.output, !output.isEmpty {
                                    Text(output)
                                        .typography(12, 16)
                                        .foregroundStyle(Theme.secondaryText)
                                        .lineLimit(3)
                                        .textSelection(.enabled)
                                }
                            }
                        }
                    }
                }
                .padding(.leading, 56)
                .padding(.bottom, 14)
            }
        }
    }

    private var duration: String {
        let seconds = Int(record.endedAt.timeIntervalSince(record.startedAt))
        return seconds < 60 ? "\(seconds) s" : "\(seconds / 60) min"
    }
}
