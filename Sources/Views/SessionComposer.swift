import Permissions
import SwiftUI

/// The bottom of a session, where its companion is: what Claude asks (a permission, the next step) and the field to answer.
struct SessionComposer: View {
    @Environment(SessionStore.self) private var store
    let session: SessionSummary
    let nextStep: NextStep?
    @Binding var attachments: [Attachment]
    let onReply: (String, [Attachment]) -> Void
    let onDismissNextStep: () -> Void

    @State private var draft = ""
    @State private var slashSelection = 0
    @State private var slashDismissed: String?
    @FocusState private var isFocused: Bool
    @State private var lastTyped: Date?
    /// A request takes the place of the field, unless it comes while a message is being written: the field then stays
    /// under it, with its caret, and keeps the keyboard.
    @State private var hidesField = false
    /// The request that Return and Escape answer.
    @State private var armedRequest: String?
    @State private var caretMoves = 0
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var live: LiveSession? {
        store.live[session.id]
    }

    var body: some View {
        let state = store.state(of: session)
        let request = live?.permissions.first

        CompanionOnEdge(state: state, color: store.looks.color(of: session.repositoryPath).color, size: 72, inset: 20) {
            VStack(spacing: 0) {
                if let request, let live {
                    PermissionCard(
                        request: request, live: live, repositoryPath: session.repositoryPath, isArmed: armedRequest == request.id,
                        isDraftFocused: isFocused, onTakeOver: { armedRequest = request.id }
                    )
                    .id(request.id)
                } else if let nextStep {
                    NextStepContent(step: nextStep, onChoose: { onReply($0, []) }, onDismiss: onDismissNextStep)
                }
                if request == nil || !hidesField {
                    if request != nil || nextStep != nil {
                        Hairline()
                            .padding(.horizontal, 20)
                    }
                    composer(state: state, isUnderSomething: request != nil || nextStep != nil)
                }
            }
            .background(Theme.raised, in: .rect(cornerRadius: Theme.panelRadius, style: .continuous))
        }
        .padding(.top, 8)
        .animation(reduceMotion ? .easeInOut(duration: 0.2) : Theme.motion, value: state)
        .background(CaretAtEnd(count: caretMoves))
        .onChange(of: request?.id, initial: true) { old, new in
            let isWriting = AnswerKeys.isWriting(hasDraft: !draft.isEmpty || !attachments.isEmpty, lastTyped: lastTyped, now: .now)
            armedRequest = isWriting ? nil : new
            hidesField = new != nil && !isWriting
            if old != nil || isWriting, !hidesField, !isFocused {
                isFocused = true
                caretMoves += 1
            }
        }
        .onChange(of: attachments.count) { old, new in
            if new > old {
                isFocused = true
            }
        }
    }

    // MARK: Writing

    private func composer(state: SessionState, isUnderSomething: Bool) -> some View {
        let isBusy = live?.isBusy == true
        let canSend = (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty) && !isBusy
        let matches = slashMatches

        return VStack(alignment: .leading, spacing: 6) {
            if !attachments.isEmpty {
                AttachmentStrip(attachments: $attachments)
                    .padding(.horizontal, 6)
            }
            HStack(alignment: .bottom, spacing: 6) {
                if state == .sleeping {
                    CompanionView(state: .sleeping, color: store.looks.color(of: session.repositoryPath).color, size: 32)
                        .frame(height: 32)
                        .padding(.horizontal, 6)
                }
                IconButton(
                    title: "Joindre des images ou des fichiers", symbol: "paperclip", size: 32, color: Theme.secondaryText,
                    help: "Joindre des images ou des fichiers (ou glisse-les, ou colle une image avec ⌘V)", action: chooseFiles
                )
                TextField("Message à Claude", text: $draft, prompt: Text(placeholder).foregroundStyle(Theme.secondaryText), axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 14))
                    .lineLimit(1...8)
                    .focused($isFocused)
                    .onSubmit(send)
                    .padding(.vertical, 7)
                    .frame(minHeight: 32)
                if isBusy {
                    RoundAction(title: "Arrêter Claude", symbol: "stop.fill", isReady: true, iconSize: 11) {
                        live?.interrupt()
                    }
                } else {
                    RoundAction(title: "Envoyer", symbol: "arrow.up", isReady: canSend, action: send)
                        .disabled(!canSend)
                        .keyboardShortcut(.return, modifiers: .command)
                }
            }
        }
        .padding(EdgeInsets(top: isUnderSomething ? 10 : 9, leading: 12, bottom: isUnderSomething ? 10 : 9, trailing: 12))
        .overlay(alignment: .top) {
            if let matches {
                SlashCommandList(
                    commands: matches,
                    selection: min(slashSelection, max(matches.count - 1, 0)),
                    isLoading: store.isLoadingSlashCommands(in: session.projectPath),
                    onPick: pickSlashCommand
                )
                // Over the conversation, its foot on the field.
                .alignmentGuide(.top) { $0[.bottom] + 8 }
            }
        }
        .background(PasteAttachmentsMonitor(isActive: isFocused) { pasted in
            withAnimation(.snappy) { attachments += pasted }
        })
        .background(SlashKeysMonitor(isActive: isFocused && matches != nil) { key in
            let count = matches?.count ?? 0
            switch key {
            case .up: slashSelection = max(0, min(slashSelection, count - 1) - 1)
            case .down: slashSelection = min(count - 1, slashSelection + 1)
            case .pick:
                if let matches, !matches.isEmpty {
                    pickSlashCommand(matches[min(slashSelection, matches.count - 1)])
                }
            case .close: slashDismissed = draft
            }
        })
        .onChange(of: draft) { _, text in
            lastTyped = .now
            slashSelection = 0
            if text.hasPrefix("/") {
                store.loadSlashCommands(in: session.projectPath)
            }
        }
        .onAppear { isFocused = true }
    }

    private var placeholder: String {
        if let nextStep {
            return nextStep.question == nil ? "Réponds à Claude…" : "Ou réponds autre chose…"
        }
        return "Réponds à Claude…"
    }

    private func send() {
        guard live?.isBusy != true,
              !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty else {
            // The field selects its text on Return, sent or not.
            caretMoves += 1
            return
        }
        onReply(draft, attachments)
        draft = ""
        attachments = []
    }

    private func chooseFiles() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = true
        panel.canChooseDirectories = false
        panel.message = "Images ou fichiers à joindre au message"
        panel.prompt = "Joindre"
        guard panel.runModal() == .OK else {
            return
        }
        let added = panel.urls.compactMap(Attachment.file)
        withAnimation(.snappy) { attachments += added }
    }

    // MARK: Slash commands

    /// The commands for what is typed after a leading « / », until a space; nil when the list is closed.
    private var slashMatches: [SlashCommand]? {
        guard live?.needsAnswer != true, draft.hasPrefix("/"), !draft.contains(" "), !draft.contains("\n"), slashDismissed != draft else {
            return nil
        }
        let commands = store.slashCommands[session.projectPath] ?? []
        return Array(SlashCommand.matching(String(draft.dropFirst()), in: commands).prefix(60))
    }

    private func pickSlashCommand(_ command: SlashCommand) {
        draft = "/\(command.name) "
        slashDismissed = nil
        isFocused = true
    }
}

/// The round button at the end of a field: light once there is something to send.
struct RoundAction: View {
    let title: String
    let symbol: String
    let isReady: Bool
    var iconSize: CGFloat = 14
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: iconSize, weight: .semibold))
                .foregroundStyle(isReady ? Theme.canvas : Theme.secondaryText)
                .frame(width: 32, height: 32)
                .background(isReady ? Theme.text : Theme.control, in: .circle)
                .contentShape(.circle)
        }
        .buttonStyle(DrawnButtonStyle())
        .accessibilityLabel(title)
        .help(title)
    }
}

/// « Prochaine étape »: what Claude says is now true, and the decision it leaves to the user with replies to send in one click.
private struct NextStepContent: View {
    let step: NextStep
    let onChoose: (String) -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(inlineMarkdown(step.recap))
                .typography(13, 19)
                .foregroundStyle(Theme.secondaryText)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.trailing, 32)
            if let question = step.question {
                Text(inlineMarkdown(question))
                    .typography(17, 22, .semibold)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 8)
                    .accessibilityAddTraits(.isHeader)
            }
            if !step.choices.isEmpty {
                PausedAnswers(for: step.choices) {
                    HStack(spacing: 8) {
                        Spacer(minLength: 0)
                        // The recommended reply, first in the list, comes last, where the action to take is.
                        ForEach(Array(step.choices.enumerated().reversed()), id: \.offset) { index, choice in
                            Button(choice) { onChoose(choice) }
                                .buttonStyle(.kobo(index == 0 ? .primary : .secondary))
                                .help("Répondre « \(choice) » à Claude")
                        }
                    }
                }
                .padding(.top, 14)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(EdgeInsets(top: 20, leading: 20, bottom: 16, trailing: 20))
        .overlay(alignment: .topTrailing) {
            IconButton(title: "Masquer", symbol: "xmark", size: 32, iconSize: 13, color: Theme.secondaryText, action: onDismiss)
                .padding(12)
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Prochaine étape")
    }
}
