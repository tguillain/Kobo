import SwiftUI

@Observable
@MainActor
final class TranscriptModel {
    private(set) var items: [ChatItem] = []
    private(set) var isLoaded = false

    @ObservationIgnored private let reader: TranscriptReader
    private static let refreshInterval: Duration = .seconds(1)

    init(fileURL: URL) {
        reader = TranscriptReader(url: fileURL)
    }

    func follow() async {
        while !Task.isCancelled {
            if let updated = await reader.update() {
                items = updated
            }
            isLoaded = true
            try? await Task.sleep(for: Self.refreshInterval)
        }
    }
}

struct SessionWindow: View {
    @Environment(SessionStore.self) private var store
    let sessionID: String

    var body: some View {
        if let session = store.displayedSession(id: sessionID) {
            SessionContent(session: session)
                .navigationTitle(session.title)
        } else if store.hasScanned {
            ContentUnavailableView("Session introuvable", systemImage: "questionmark.bubble", description: Text("Son fichier a peut-être été supprimé."))
        } else {
            ProgressView()
        }
    }
}

private struct SessionContent: View {
    @Environment(SessionStore.self) private var store
    let session: SessionSummary

    @State private var transcript: TranscriptModel?
    @State private var draft = ""
    @State private var attachments: [Attachment] = []
    @State private var slashSelection = 0
    @State private var slashDismissed: String?
    @State private var isDropTarget = false
    @FocusState private var composerFocused: Bool
    @State private var outputs: SessionOutputsModel?
    @State private var showsPreview: Bool?
    @State private var previewTab: PreviewTab = .preview
    @State private var previewPath: String?
    @State private var previewVersion: Int?
    @State private var dismissedNextStep: Int?
    @State private var dismissedReview: Int?
    /// The message just sent, shown at once until it appears in the session file.
    @State private var pendingMessage: (text: String, images: [Data], afterUserCount: Int)?

    private var live: LiveSession? {
        store.live[session.id]
    }

    var body: some View {
        let style = ProjectStyle(projectName: session.projectName)
        let state = store.state(of: session)

        VStack(spacing: 0) {
            header(style: style, state: state)
            Divider()
            if let worktree = session.worktreeName ?? live?.worktreeName {
                WorktreePanel(
                    repositoryPath: session.repositoryPath,
                    name: worktree,
                    title: session.title,
                    sessionID: session.id,
                    accent: style.color
                )
                .padding(.horizontal, 8)
                .background(Theme.card)
                Divider()
            }
            HSplitView {
                VStack(spacing: 0) {
                    conversation(style: style)
                    composer(style: style)
                }
                .frame(minWidth: 380, maxWidth: .infinity)
                .overlay {
                    if isDropTarget {
                        DropGlass(accent: style.color)
                            .transition(.opacity)
                    }
                }
                .animation(.easeOut(duration: 0.18), value: isDropTarget)
                .dropDestination(for: URL.self) { urls, _ in
                    let added = urls.compactMap(Attachment.file)
                    withAnimation(.snappy) { attachments += added }
                    composerFocused = true
                    return !added.isEmpty
                } isTargeted: { isDropTarget = $0 }
                if showsPreview == true, let outputs {
                    PreviewPanel(
                        session: session,
                        outputs: outputs.outputs,
                        accent: style.color,
                        tab: $previewTab,
                        selectedPath: $previewPath,
                        selectedVersion: $previewVersion
                    )
                    .frame(minWidth: 380, idealWidth: 560, maxWidth: .infinity)
                }
            }
        }
        .background(Color(hex: 0x1B1B1E))
        .background(WindowReader { window in
            store.register(window: window, for: session.id)
        })
        .task(id: session.id) {
            let model = TranscriptModel(fileURL: session.fileURL)
            transcript = model
            await model.follow()
        }
        .task(id: session.id) {
            let model = SessionOutputsModel(session: session)
            outputs = model
            await model.follow { previous, updated in
                revealNewVisualFile(previous: previous, updated: updated)
            }
        }
        .onChange(of: outputs?.isLoaded) {
            if showsPreview == nil, outputs?.isLoaded == true {
                let hasVisuals = outputs?.outputs.visualFiles.isEmpty == false
                showsPreview = hasVisuals
                if hasVisuals {
                    previewTab = .board
                }
            }
        }
    }

    /// Claude just wrote or changed something to look at: show it, like "J'ai une maquette à te montrer".
    private func revealNewVisualFile(previous: SessionOutputs, updated: SessionOutputs) {
        let before = Dictionary(previous.files.map { ($0.path, $0.versions.last?.date) }, uniquingKeysWith: { first, _ in first })
        guard let changed = updated.visualFiles.first(where: { before[$0.path] == nil || before[$0.path] != $0.versions.last?.date }) else {
            return
        }
        withAnimation(.snappy) {
            previewPath = changed.path
            previewVersion = nil
            previewTab = .preview
            showsPreview = true
        }
    }

    private func showFile(_ path: String) {
        withAnimation(.snappy) {
            previewPath = path
            previewVersion = nil
            previewTab = .preview
            showsPreview = true
        }
    }

    private func header(style: ProjectStyle, state: SessionState) -> some View {
        HStack(spacing: 14) {
            CompanionView(state: state, color: style.color, size: 46)
            VStack(alignment: .leading, spacing: 2) {
                Text(session.title)
                    .font(Theme.rounded(16))
                    .lineLimit(1)
                HStack(spacing: 6) {
                    ProjectTile(name: session.projectName, size: 16)
                    Text([session.projectName, session.gitBranch.flatMap { $0 == "HEAD" ? nil : $0 }].compactMap { $0 }.joined(separator: " · "))
                }
                .font(.caption)
                .foregroundStyle(Theme.secondaryText)
            }
            Spacer()
            ModelMenu(session: session)
            Button {
                withAnimation(.snappy) {
                    showsPreview = !(showsPreview ?? false)
                }
            } label: {
                Label(showsPreview == true ? "Masquer l'aperçu" : "Aperçu", systemImage: "sidebar.right")
            }
            .buttonStyle(.bordered)
            .buttonBorderShape(.capsule)
            .help("Montrer les fichiers et maquettes de la session")
            Text(stateLabel(state))
                .font(.caption.weight(.semibold))
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Theme.raised, in: .capsule)
                .foregroundStyle(state == .sleeping ? Theme.secondaryText : style.color.mix(with: .white, by: 0.4))
        }
        .padding(.horizontal, 22)
        .padding(.vertical, 14)
    }

    @ViewBuilder
    private func conversation(style: ProjectStyle) -> some View {
        if let transcript, transcript.isLoaded {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 16) {
                    ForEach(transcript.items) { item in
                        if case .nextStep = item.kind {
                        } else {
                            ChatItemView(item: item, accent: style.color, onShowFile: showFile)
                        }
                    }
                    if let pendingMessage, userCount(in: transcript.items) <= pendingMessage.afterUserCount {
                        ChatItemView(item: ChatItem(id: -1, kind: .user(text: pendingMessage.text, images: pendingMessage.images)), accent: style.color, onShowFile: showFile)
                            .opacity(0.7)
                    }
                    if live?.isBusy != true, pendingMessage == nil, let changes = TurnChanges.last(in: transcript.items), changes.id != dismissedReview {
                        TurnReviewCard(
                            changes: changes,
                            projectPath: session.projectPath,
                            sessionID: session.id,
                            accent: style.color,
                            onShowFile: showFile,
                            onCommit: { files in
                                let names = files.map { URL(fileURLWithPath: $0).lastPathComponent }.joined(separator: ", ")
                                reply("Commite les changements de ce tour (\(names)) avec un message qui suit les habitudes du dépôt. Ne pousse pas.")
                            },
                            onDismiss: { withAnimation(.snappy) { dismissedReview = changes.id } }
                        )
                    }
                    if live?.isBusy != true, pendingMessage == nil, let (id, step) = pendingNextStep(in: transcript.items), id != dismissedNextStep {
                        NextStepBox(step: step, accent: style.color, onChoose: reply) {
                            withAnimation(.snappy) { dismissedNextStep = id }
                        }
                    }
                    if transcript.items.isEmpty, live?.isBusy != true {
                        Text("Écris ta première demande pour \(session.projectName).")
                            .foregroundStyle(Theme.secondaryText)
                            .frame(maxWidth: .infinity)
                            .padding(.top, 60)
                    }
                    if let live {
                        ForEach(live.permissions) { request in
                            PermissionCard(request: request, accent: style.color, live: live)
                        }
                        if live.isBusy, live.permissions.isEmpty {
                            HStack(spacing: 10) {
                                CompanionView(state: .working, color: style.color, size: 26)
                                Text("Travaille…")
                                    .foregroundStyle(Theme.secondaryText)
                            }
                        }
                        if let error = live.lastError {
                            Label(error, systemImage: "exclamationmark.triangle")
                                .font(.callout)
                                .foregroundStyle(.orange)
                                .textSelection(.enabled)
                        }
                    }
                }
                .frame(maxWidth: 720)
                .padding(.horizontal, 32)
                .padding(.vertical, 24)
                .frame(maxWidth: .infinity)
            }
            .defaultScrollAnchor(.bottom)
            .onChange(of: userCount(in: transcript.items)) { _, count in
                if let pending = pendingMessage, count > pending.afterUserCount {
                    pendingMessage = nil
                }
            }
            .onChange(of: live?.lastError) { _, error in
                if error != nil {
                    pendingMessage = nil
                }
            }
        } else {
            ProgressView()
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    private func composer(style: ProjectStyle) -> some View {
        let isBusy = live?.isBusy == true
        let canSend = (!draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty) && !isBusy

        let matches = slashMatches
        return VStack(alignment: .leading, spacing: 6) {
            if let matches {
                SlashCommandList(
                    commands: matches,
                    selection: min(slashSelection, max(matches.count - 1, 0)),
                    isLoading: store.isLoadingSlashCommands(in: session.projectPath),
                    accent: style.color,
                    onPick: pickSlashCommand
                )
                .padding(.bottom, 4)
            }
            if !attachments.isEmpty {
                AttachmentStrip(attachments: $attachments)
            }
            HStack(alignment: .bottom, spacing: 10) {
            Button(action: chooseFiles) {
                Image(systemName: "paperclip")
                    .font(.system(size: 14, weight: .semibold))
                    .frame(width: 28, height: 32)
                    .foregroundStyle(Theme.secondaryText)
            }
            .buttonStyle(.plain)
            .help("Joindre des images ou des fichiers (ou glisse-les, ou colle une image avec ⌘V)")
            TextField("Répondre à Claude…", text: $draft, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...8)
                .focused($composerFocused)
                .onSubmit(send)
                .padding(.vertical, 7)
            if isBusy {
                Button {
                    live?.interrupt()
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.system(size: 11, weight: .bold))
                        .frame(width: 32, height: 32)
                        .background(Theme.card, in: .circle)
                        .foregroundStyle(.white)
                }
                .buttonStyle(.plain)
                .help("Arrêter Claude")
            } else {
                Button(action: send) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 13, weight: .bold))
                        .frame(width: 32, height: 32)
                        .background(canSend ? style.color : style.color.opacity(0.35), in: .circle)
                        .foregroundStyle(.white.opacity(canSend ? 1 : 0.6))
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .keyboardShortcut(.return, modifiers: .command)
                .help("Envoyer")
            }
            }
        }
        .background(PasteAttachmentsMonitor(isActive: composerFocused) { pasted in
            withAnimation(.snappy) { attachments += pasted }
        })
        .background(SlashKeysMonitor(isActive: composerFocused && matches != nil) { key in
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
            slashSelection = 0
            if text.hasPrefix("/") {
                store.loadSlashCommands(in: session.projectPath)
            }
        }
        .font(.body)
        .padding(.leading, 10)
        .padding(.trailing, 8)
        .padding(.vertical, 8)
        .background(Theme.raised, in: .rect(cornerRadius: 22, style: .continuous))
        .frame(maxWidth: 720)
        .padding(.horizontal, 32)
        .padding(.vertical, 16)
        .onAppear { composerFocused = true }
    }

    private func send() {
        guard live?.isBusy != true else {
            return
        }
        let text = draft
        guard !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || !attachments.isEmpty else {
            return
        }
        reply(text, attachments: attachments)
        draft = ""
        attachments = []
    }

    private func reply(_ text: String) {
        reply(text, attachments: [])
    }

    private func reply(_ text: String, attachments: [Attachment]) {
        guard live?.isBusy != true else {
            return
        }
        let images = attachments.images
        var message = attachments.text(adding: text).trimmingCharacters(in: .whitespacesAndNewlines)
        if message.isEmpty {
            message = images.count == 1 ? "Regarde cette image." : "Regarde ces images."
        }
        let resume = store.session(id: session.id) != nil
        pendingMessage = (message, images.map(\.data), userCount(in: transcript?.items ?? []))
        store.liveSession(for: session.id, projectPath: session.projectPath).send(message, images: images, resume: resume)
    }

    /// The commands for what is typed after a leading « / », until a space; nil when the list is closed.
    private var slashMatches: [SlashCommand]? {
        guard draft.hasPrefix("/"), !draft.contains(" "), !draft.contains("\n"), slashDismissed != draft else {
            return nil
        }
        let commands = store.slashCommands[session.projectPath] ?? []
        return Array(SlashCommand.matching(String(draft.dropFirst()), in: commands).prefix(60))
    }

    private func pickSlashCommand(_ command: SlashCommand) {
        draft = "/\(command.name) "
        slashDismissed = nil
        composerFocused = true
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
        composerFocused = true
    }

    private func userCount(in items: [ChatItem]) -> Int {
        items.reduce(0) { count, item in
            if case .user = item.kind { count + 1 } else { count }
        }
    }

    /// The box Claude left at the end of its last turn, as long as nobody has answered since.
    private func pendingNextStep(in items: [ChatItem]) -> (Int, NextStep)? {
        for item in items.reversed() {
            switch item.kind {
            case .nextStep(let step):
                return (item.id, step)
            case .user:
                return nil
            default:
                continue
            }
        }
        return nil
    }

    private func stateLabel(_ state: SessionState) -> String {
        switch state {
        case .waiting: "T'attend"
        case .working: "Travaille…"
        case .sleeping: "Fait sa sieste"
        }
    }
}

/// « Prochaine étape »: what Claude says is now true, and the decision it leaves to the user with replies to send in one click.
private struct NextStepBox: View {
    let step: NextStep
    let accent: Color
    let onChoose: (String) -> Void
    let onDismiss: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .top, spacing: 12) {
                Text(step.recap)
                    .foregroundStyle(Theme.secondaryText)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                Button(action: onDismiss) {
                    Image(systemName: "xmark")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.secondaryText)
                        .frame(width: 22, height: 22)
                        .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help("Masquer")
            }
            if let question = step.question {
                Text(question)
                    .fontWeight(.medium)
            }
            if !step.choices.isEmpty {
                HStack(spacing: 8) {
                    ForEach(Array(step.choices.enumerated()), id: \.offset) { index, choice in
                        Button {
                            onChoose(choice)
                        } label: {
                            Text(choice)
                                .font(.system(size: 13, weight: .medium))
                                .padding(.horizontal, 14)
                                .padding(.vertical, 7)
                                .background(index == 0 ? Color(hex: 0xECECEC) : Theme.raised, in: .rect(cornerRadius: 9, style: .continuous))
                                .foregroundStyle(index == 0 ? Theme.canvas : .white)
                        }
                        .buttonStyle(.plain)
                        .help("Répondre « \(choice) » à Claude")
                    }
                }
            }
        }
        .padding(18)
        .background(Theme.card, in: .rect(cornerRadius: 18, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .strokeBorder(Color.white.opacity(0.07))
        }
        .padding(.top, 4)
    }
}

private struct ChatItemView: View {
    let item: ChatItem
    let accent: Color
    let onShowFile: (String) -> Void

    var body: some View {
        switch item.kind {
        case .nextStep:
            EmptyView()
        case .user(let text, let images):
            VStack(alignment: .trailing, spacing: 6) {
                if !images.isEmpty {
                    SentImages(images: images)
                }
                Text(text)
                    .textSelection(.enabled)
                    .padding(.horizontal, 15)
                    .padding(.vertical, 10)
                    .background(accent.mix(with: Theme.card, by: 0.6), in: UnevenRoundedRectangle(
                        topLeadingRadius: 20, bottomLeadingRadius: 20, bottomTrailingRadius: 6, topTrailingRadius: 20, style: .continuous
                    ))
            }
            .frame(maxWidth: .infinity, alignment: .trailing)
            .padding(.leading, 80)

        case .assistant(let text):
            Text(markdown(text))
                .textSelection(.enabled)
                .lineSpacing(3)
                .frame(maxWidth: .infinity, alignment: .leading)

        case .tools(let tools):
            VStack(alignment: .leading, spacing: 8) {
                toolChips(tools)
                ForEach(visualFiles(in: tools), id: \.self) { path in
                    Button {
                        onShowFile(path)
                    } label: {
                        HStack(spacing: 10) {
                            Image(systemName: PreviewKind(path: path) == .image ? "photo" : "safari")
                                .font(.system(size: 15))
                                .frame(width: 34, height: 34)
                                .background(accent.opacity(0.25), in: .rect(cornerRadius: 9, style: .continuous))
                            VStack(alignment: .leading, spacing: 1) {
                                Text(URL(fileURLWithPath: path).lastPathComponent)
                                    .fontWeight(.semibold)
                                Text("Voir l'aperçu")
                                    .font(.caption)
                                    .foregroundStyle(Theme.secondaryText)
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(8)
                        .frame(maxWidth: 320, alignment: .leading)
                        .background(Theme.raised, in: .rect(cornerRadius: 14, style: .continuous))
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    private func visualFiles(in tools: [ToolUse]) -> [String] {
        var seen: [String] = []
        for path in tools.compactMap(\.filePath) where PreviewKind(path: path).isVisual && !seen.contains(path) {
            seen.append(path)
        }
        return seen
    }

    private func toolChips(_ tools: [ToolUse]) -> some View {
            FlowLayout(spacing: 6) {
                ForEach(Array(tools.enumerated()), id: \.offset) { _, tool in
                    HStack(spacing: 5) {
                        Text(tool.name).fontWeight(.semibold)
                        if let detail = tool.detail {
                            Text(detail).foregroundStyle(Theme.secondaryText)
                        }
                    }
                    .font(.caption)
                    .lineLimit(1)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(Theme.raised, in: .capsule)
                }
            }
    }

    private func markdown(_ text: String) -> AttributedString {
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        return (try? AttributedString(markdown: text, options: options)) ?? AttributedString(text)
    }
}

private struct PermissionCard: View {
    let request: PermissionRequest
    let accent: Color
    let live: LiveSession

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 8) {
                Image(systemName: request.isValidation ? "person.fill.checkmark" : "hand.raised.fill")
                    .foregroundStyle(accent.mix(with: .white, by: 0.3))
                Text(request.isValidation ? "Le workflow attend ta validation" : "Claude veut utiliser \(request.toolName)")
                    .font(.headline)
            }
            if request.isValidation {
                Text(request.validationSummary)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            } else if let explanation = request.explanation {
                Text(explanation)
                    .foregroundStyle(Theme.secondaryText)
            }
            if !request.isValidation, let summary = request.summary {
                Text(summary)
                    .font(.system(.callout, design: .monospaced))
                    .lineLimit(6)
                    .textSelection(.enabled)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Color.black.opacity(0.25), in: .rect(cornerRadius: 10, style: .continuous))
            }
            HStack(spacing: 8) {
                Button("Refuser") {
                    live.deny(request)
                }
                Spacer()
                if !request.isValidation, !request.suggestions.isEmpty {
                    Button("Toujours autoriser") {
                        live.allow(request, always: true)
                    }
                }
                Button(request.isValidation ? "Valider" : "Autoriser") {
                    live.allow(request)
                }
                .buttonStyle(.borderedProminent)
                .tint(accent)
            }
            .buttonBorderShape(.capsule)
            .controlSize(.large)
        }
        .padding(16)
        .background(accent.mix(with: Theme.card, by: 0.85), in: .rect(cornerRadius: 18, style: .continuous))
    }
}

/// The pictures sent with a message, as thumbnails above its bubble; a click opens one in Preview.
private struct SentImages: View {
    let images: [Data]

    var body: some View {
        HStack(spacing: 6) {
            ForEach(Array(images.enumerated()), id: \.offset) { index, data in
                if let image = NSImage(data: data) {
                    Button {
                        open(data, index: index)
                    } label: {
                        Image(nsImage: image)
                            .resizable()
                            .aspectRatio(contentMode: .fill)
                            .frame(width: images.count == 1 ? 220 : 120, height: images.count == 1 ? 150 : 90)
                            .clipShape(.rect(cornerRadius: 12, style: .continuous))
                            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.white.opacity(0.08)))
                    }
                    .buttonStyle(.plain)
                    .help("Ouvrir l'image")
                }
            }
        }
    }

    private func open(_ data: Data, index: Int) {
        let type = data.starts(with: [0x89, 0x50, 0x4E, 0x47]) ? "png" : "jpg"
        let url = FileManager.default.temporaryDirectory.appending(path: "kobo-image-\(data.hashValue)-\(index).\(type)")
        if !FileManager.default.fileExists(atPath: url.path) {
            try? data.write(to: url)
        }
        NSWorkspace.shared.open(url)
    }
}

/// Frosted glass inside the dashed frame while a picture or document is dragged above the conversation:
/// only what lies under the frame is blurred, the edges of the conversation stay sharp around it.
private struct DropGlass: View {
    let accent: Color
    private let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)

    var body: some View {
        ZStack {
            InWindowBlur()
                .clipShape(shape)
            shape.fill(accent.opacity(0.08))
            VStack(spacing: 12) {
                Image(systemName: "paperclip")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(accent.mix(with: .white, by: 0.35))
                    .frame(width: 64, height: 64)
                    .background(.white.opacity(0.08), in: .circle)
                Text("Joindre au message")
                    .font(Theme.rounded(17))
                Text("Images, captures ou documents")
                    .font(.callout)
                    .foregroundStyle(.secondary)
            }
            shape.strokeBorder(accent.opacity(0.7), style: StrokeStyle(lineWidth: 2, dash: [7, 6]))
        }
        .padding(14)
        .allowsHitTesting(false)
    }
}

/// AppKit's blur of what is under the view inside the window (SwiftUI's materials blur what is behind the window).
private struct InWindowBlur: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let view = NSVisualEffectView()
        view.blendingMode = .withinWindow
        view.material = .hudWindow
        view.state = .active
        return view
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// The model and effort of a session, picked in its header; a change applies from the next message.
private struct ModelMenu: View {
    @Environment(SessionStore.self) private var store
    let session: SessionSummary

    private static let models: [(alias: String, name: String)] = [
        ("fable", "Fable"), ("opus", "Opus"), ("sonnet", "Sonnet"), ("haiku", "Haiku"),
    ]
    private static let efforts: [(level: String, name: String)] = [
        ("low", "Bas"), ("medium", "Moyen"), ("high", "Élevé"), ("xhigh", "Très élevé"), ("max", "Max"),
    ]

    var body: some View {
        let model = store.chosenModel(for: session.id)
        let effort = store.chosenEffort(for: session.id)

        Menu {
            Picker("Modèle", selection: Binding(
                get: { model ?? "" },
                set: { store.setModel($0.isEmpty ? nil : $0, for: session.id) }
            )) {
                Text("Celui de Claude Code").tag("")
                ForEach(Self.models, id: \.alias) { Text($0.name).tag($0.alias) }
            }
            .pickerStyle(.inline)
            Picker("Effort", selection: Binding(
                get: { effort ?? "" },
                set: { store.setEffort($0.isEmpty ? nil : $0, for: session.id) }
            )) {
                Text("Celui de Claude Code").tag("")
                ForEach(Self.efforts, id: \.level) { Text($0.name).tag($0.level) }
            }
            .pickerStyle(.inline)
            Divider()
            Text("S'applique à partir du prochain message.")
        } label: {
            Label(label(model: model, effort: effort), systemImage: "cpu")
        }
        .menuStyle(.button)
        .buttonStyle(.bordered)
        .buttonBorderShape(.capsule)
        .fixedSize()
        .help("Modèle et effort de cette session")
    }

    private func label(model: String?, effort: String?) -> String {
        let modelName = model.flatMap { alias in Self.models.first { $0.alias == alias }?.name }
            ?? session.model.map(Self.displayName)
            ?? "Modèle"
        guard let effort, let effortName = Self.efforts.first(where: { $0.level == effort })?.name else {
            return modelName
        }
        return "\(modelName) · \(effortName)"
    }

    /// claude-opus-5-5 → « Opus 5.5 ».
    static func displayName(_ id: String) -> String {
        let parts = id.split(separator: "-").dropFirst()
        guard let family = parts.first else {
            return id
        }
        let version = parts.dropFirst().prefix { $0.allSatisfy(\.isNumber) && $0.count <= 2 }
        return ([family.capitalized] + (version.isEmpty ? [] : [version.joined(separator: ".")])).joined(separator: " ")
    }
}

/// Hands over the window a view is shown in, once it is in one.
private struct WindowReader: NSViewRepresentable {
    let onWindow: (NSWindow?) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = ReportingView()
        view.onWindow = onWindow
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}

    private final class ReportingView: NSView {
        var onWindow: ((NSWindow?) -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            onWindow?(window)
        }
    }
}
