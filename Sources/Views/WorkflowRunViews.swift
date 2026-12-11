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
                .font(.system(size: 15, weight: .semibold))
            Text(hint)
                .font(.callout)
                .foregroundStyle(Theme.secondaryText)
            TextField("Ta demande", text: $request, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(3...8)
                .padding(10)
                .background(Theme.raised, in: .rect(cornerRadius: 10))
                .focused($isFocused)
            Text("Kōbō travaille dans une copie de travail : ton dossier ne change qu'à la fusion.")
                .font(.system(size: 11))
                .foregroundStyle(Theme.secondaryText)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                Button("Annuler", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Button("Lancer") {
                    onLaunch(request.trimmingCharacters(in: .whitespacesAndNewlines))
                }
                .keyboardShortcut(.defaultAction)
                .buttonStyle(.borderedProminent)
                .tint(Color(hex: 0x6E6BE8))
                .disabled(request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
            .buttonBorderShape(.capsule)
        }
        .font(.system(size: 13))
        .padding(16)
        .frame(width: 360)
        .onAppear { isFocused = true }
    }
}

/// The run of a workflow as it goes, over the graph: where it is, the validation it waits for, and how it ended.
struct WorkflowRunBar: View {
    @Environment(SessionStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    let run: WorkflowRun

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                icon
                    .frame(width: 22, height: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    TimelineView(.periodic(from: .now, by: 1)) { context in
                        Text(subtitle(at: context.date))
                            .font(.system(size: 11))
                            .foregroundStyle(Theme.secondaryText)
                            .lineLimit(1)
                    }
                }
                Spacer(minLength: 12)
                if let sessionID = run.sessionID {
                    Button("Session", systemImage: "bubble.left.and.text.bubble.right") {
                        openWindow.session(sessionID)
                    }
                    .labelStyle(.iconOnly)
                    .help("Ouvrir la conversation de Claude pour ce workflow")
                }
                if run.isActive {
                    Button("Arrêter", systemImage: "stop.fill") {
                        run.stop()
                    }
                } else {
                    Button("Fermer", systemImage: "xmark") {
                        store.dismissRun(run)
                    }
                    .labelStyle(.iconOnly)
                    .help("Retirer ce suivi")
                }
            }
            if let validation = run.pendingValidation, let live = run.live {
                if !validation.validationSummary.isEmpty {
                    ScrollView {
                        Text(validation.validationSummary)
                            .font(.system(size: 12))
                            .textSelection(.enabled)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .frame(maxHeight: 110)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(10)
                    .background(Color.black.opacity(0.25), in: .rect(cornerRadius: 10, style: .continuous))
                }
                HStack {
                    Spacer()
                    Button("Refuser") {
                        live.deny(validation)
                    }
                    Button("Valider") {
                        live.allow(validation)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(Color(hex: 0xD4577F))
                }
            }
        }
        .buttonBorderShape(.capsule)
        .controlSize(.small)
        .padding(14)
        .frame(width: 460)
        .background(Theme.card, in: .rect(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(accent.opacity(0.5), lineWidth: 1)
        }
        .shadow(color: .black.opacity(0.35), radius: 16, y: 6)
    }

    private var accent: Color {
        if run.pendingValidation != nil {
            return Color(hex: 0xFF8FB1)
        }
        switch run.status {
        case .running: return Color(hex: 0xC9C8FF)
        case .finished: return Color(hex: 0x7FD18B)
        case .failed: return Color(hex: 0xFF8A80)
        case .stopped: return Color(hex: 0x8E8E93)
        }
    }

    @ViewBuilder private var icon: some View {
        if run.pendingValidation != nil {
            Image(systemName: "person.fill").foregroundStyle(accent)
        } else {
            switch run.status {
            case .running: ProgressView().controlSize(.small)
            case .finished: Image(systemName: "checkmark.circle.fill").foregroundStyle(accent)
            case .failed: Image(systemName: "xmark.circle.fill").foregroundStyle(accent)
            case .stopped: Image(systemName: "stop.circle.fill").foregroundStyle(accent)
            }
        }
    }

    private var title: String {
        if run.pendingValidation != nil, let block = run.currentBlock {
            return "Attend ta validation · « \(block.title) »"
        }
        switch run.status {
        case .running:
            if let block = run.currentBlock {
                return "En cours · « \(block.title) »"
            }
            return "Préparation de la copie de travail…"
        case .finished: return "Terminé"
        case .failed(let reason): return reason
        case .stopped: return "Arrêté"
        }
    }

    private func subtitle(at date: Date) -> String {
        let seconds = Int((run.endedAt ?? date).timeIntervalSince(run.startedAt))
        let duration = seconds < 60 ? "\(seconds) s" : "\(seconds / 60) min \(seconds % 60) s"
        return "\(duration) · \(run.request)"
    }
}

/// The small mark a block wears during a run: working, waiting for the user, done or failed.
struct WorkflowRunBadge: View {
    let state: WorkflowRun.StepState
    @State private var pulse = false

    var body: some View {
        Group {
            switch state {
            case .running:
                ProgressView()
                    .controlSize(.mini)
                    .frame(width: 20, height: 20)
                    .background(Theme.floating, in: .circle)
            case .needsYou:
                symbol("person.fill", color: Color(hex: 0xFF8FB1))
                    .scaleEffect(pulse ? 1.15 : 1)
                    .onAppear {
                        withAnimation(.easeInOut(duration: 0.8).repeatForever()) { pulse = true }
                    }
            case .done:
                symbol("checkmark", color: Color(hex: 0x7FD18B))
            case .failed:
                symbol("xmark", color: Color(hex: 0xFF8A80))
            case .skipped:
                EmptyView()
            }
        }
        .offset(x: 7, y: -7)
    }

    private func symbol(_ name: String, color: Color) -> some View {
        Image(systemName: name)
            .font(.system(size: 10, weight: .heavy))
            .foregroundStyle(.black.opacity(0.7))
            .frame(width: 20, height: 20)
            .background(color, in: .circle)
    }

    static func border(for state: WorkflowRun.StepState?) -> Color? {
        switch state {
        case .running?: Color(hex: 0xC9C8FF)
        case .needsYou?: Color(hex: 0xFF8FB1)
        case .failed?: Color(hex: 0xFF8A80)
        default: nil
        }
    }
}

/// A past run in the project page: how it ended, and what each step gave when unfolded.
struct WorkflowHistoryRow: View {
    @Environment(\.openWindow) private var openWindow
    let record: WorkflowRunRecord
    @State private var isOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 10) {
                Image(systemName: record.succeeded ? "checkmark.circle.fill" : record.outcome == "Arrêté" ? "stop.circle.fill" : "xmark.circle.fill")
                    .foregroundStyle(record.succeeded ? Color(hex: 0x7FD18B) : record.outcome == "Arrêté" ? Color(hex: 0x8E8E93) : Color(hex: 0xFF8A80))
                VStack(alignment: .leading, spacing: 2) {
                    Text(record.request)
                        .font(.system(size: 13, weight: .medium))
                        .lineLimit(1)
                    Text("\(record.workflowName) · \(record.startedAt.formatted(.relative(presentation: .named).locale(Locale(identifier: "fr_FR")))) · \(duration) · \(record.outcome)")
                        .font(.system(size: 11))
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if let sessionID = record.sessionID {
                    Button {
                        openWindow.session(sessionID)
                    } label: {
                        Image(systemName: "bubble.left.and.text.bubble.right")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.secondaryText)
                    .help("Ouvrir la conversation de Claude")
                }
                Image(systemName: "chevron.right")
                    .font(.system(size: 10, weight: .bold))
                    .foregroundStyle(Theme.secondaryText)
                    .rotationEffect(.degrees(isOpen ? 90 : 0))
            }
            .contentShape(.rect)
            .onTapGesture {
                withAnimation(.snappy) { isOpen.toggle() }
            }
            if isOpen {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(record.steps.enumerated()), id: \.offset) { _, step in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            WorkflowKindTile(kind: step.kind, size: 16)
                            VStack(alignment: .leading, spacing: 2) {
                                Text("\(step.title) · \(step.outcome)")
                                    .font(.system(size: 12, weight: .medium))
                                if let output = step.output, !output.isEmpty {
                                    Text(output)
                                        .font(.system(size: 11))
                                        .foregroundStyle(Theme.secondaryText)
                                        .lineLimit(3)
                                        .textSelection(.enabled)
                                }
                            }
                        }
                    }
                }
                .padding(.leading, 28)
            }
        }
        .padding(12)
        .background(Theme.card, in: .rect(cornerRadius: 14, style: .continuous))
    }

    private var duration: String {
        let seconds = Int(record.endedAt.timeIntervalSince(record.startedAt))
        return seconds < 60 ? "\(seconds) s" : "\(seconds / 60) min"
    }
}

/// Under a project's name on the canvas: the workflow running, the step waiting for the user, or why it stopped.
struct WorkflowRunChip: View {
    @Environment(\.openWindow) private var openWindow
    let run: WorkflowRun

    var body: some View {
        Button {
            openWindow(value: WorkflowReference(repositoryPath: run.repositoryPath))
        } label: {
            HStack(spacing: 7) {
                icon
                    .frame(width: 14, height: 14)
                Text(text)
                    .lineLimit(1)
            }
            .font(.system(size: 12, weight: .medium))
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(Theme.card, in: .capsule)
            .overlay(Capsule().strokeBorder(color.opacity(0.45), lineWidth: 1))
        }
        .buttonStyle(.plain)
        .help("Ouvrir le workflow")
    }

    private var color: Color {
        if run.pendingValidation != nil {
            return Color(hex: 0xFF8FB1)
        }
        return run.isActive ? Color(hex: 0xC9C8FF) : Color(hex: 0xFF8A80)
    }

    @ViewBuilder private var icon: some View {
        if run.pendingValidation != nil {
            Image(systemName: "person.fill").foregroundStyle(color)
        } else if run.isActive {
            ProgressView().controlSize(.mini)
        } else {
            Image(systemName: "xmark.circle.fill").foregroundStyle(color)
        }
    }

    private var text: String {
        let step = run.currentBlock.map { "« \($0.title) »" } ?? ""
        if run.pendingValidation != nil {
            return "\(run.workflow.name) · t'attend \(step)"
        }
        if run.isActive {
            return "\(run.workflow.name) · \(step.isEmpty ? "démarre" : step)"
        }
        return "\(run.workflow.name) · échec \(step)"
    }
}
