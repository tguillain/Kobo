import GitWorktrees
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

    /// How many messages the user sent, to know when one just sent shows up in the file.
    var userCount: Int {
        items.reduce(0) { count, item in
            if case .user = item.kind { count + 1 } else { count }
        }
    }

    /// The box Claude left at the end of its last turn, as long as nobody has answered since.
    var pendingNextStep: (id: Int, step: NextStep)? {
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
    /// Shown over the full-screen canvas instead of in a window: no window buttons to leave room for.
    var isPanel = false

    var body: some View {
        Group {
            if let session = store.displayedSession(id: sessionID) {
                SessionContent(session: session, isPanel: isPanel)
                    .navigationTitle(session.title)
            } else if store.hasScanned {
                ContentUnavailableView("Session introuvable", systemImage: "questionmark.bubble", description: Text("Son fichier a peut-être été supprimé."))
            } else {
                ProgressView()
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(Theme.text)
        .background(Theme.window)
        .ignoresSafeArea()
        .background {
            if !isPanel {
                WindowChrome()
            }
        }
    }
}

/// A message just sent, shown at once until it appears in the session file.
struct PendingMessage {
    let text: String
    let images: [Data]
    let afterUserCount: Int
}

private struct SessionContent: View {
    @Environment(SessionStore.self) private var store
    let session: SessionSummary
    let isPanel: Bool

    @State private var transcript: TranscriptModel?
    @State private var outputs: SessionOutputsModel?
    @State private var worktree: WorktreeModel?
    @State private var attachments: [Attachment] = []
    @State private var isDropTarget = false
    /// Whether the preview is beside the conversation, in a window wide enough for both; nil until the files are read.
    @State private var showsPreview: Bool?
    /// Whether it covers the conversation, in a narrower window. Closed each time the window becomes one.
    @State private var coversConversation = false
    @State private var size: CGSize = .zero
    @State private var previewTab: PreviewTab = .preview
    @State private var previewPath: String?
    @State private var previewVersion: Int?
    /// Width given to the preview by dragging its edge; nil until then.
    @State private var previewWidth: CGFloat?
    @State private var widthBeforeDrag: CGFloat?
    @State private var dismissedNextStep: Int?
    @State private var pendingMessage: PendingMessage?

    private var live: LiveSession? {
        store.live[session.id]
    }

    private var worktreeName: String? {
        session.worktreeName ?? live?.worktreeName
    }

    var body: some View {
        VStack(spacing: 0) {
            SessionHeader(session: session, place: session.place(worktree: live?.worktreeName), worktree: worktree, isPanel: isPanel, isCompact: size.width < 700, showsPreview: Binding(
                get: { isNarrow ? coversConversation : showsPreview ?? false },
                set: { setPreview($0) }
            ))
            // The scroll view below reaches under the title bar: without this it takes the clicks meant for the header.
            .zIndex(1)
            GeometryReader { proxy in
                HStack(spacing: 0) {
                    conversation
                    if !isNarrow, showsPreview == true, let outputs {
                        let width = panelWidth(in: proxy.size.width)
                        splitter(width: width, total: proxy.size.width)
                        preview(outputs)
                            .frame(width: width)
                            .padding([.trailing, .bottom], Self.panelMargin)
                            .transition(.move(edge: .trailing).combined(with: .opacity))
                    }
                }
            }
        }
        .onGeometryChange(for: CGSize.self) { $0.size } action: { size = $0 }
        .onChange(of: isNarrow) { coversConversation = false }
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
        .task(id: worktreeName) {
            guard let worktreeName else {
                worktree = nil
                return
            }
            let model = WorktreeModel(repositoryPath: session.repositoryPath, name: worktreeName, sessionID: session.id, store: store)
            worktree = model
            await model.follow()
        }
        .onChange(of: outputs?.isLoaded) {
            if showsPreview == nil, outputs?.isLoaded == true {
                let visuals = outputs?.outputs.visualFiles.count ?? 0
                showsPreview = visuals > 0
                // Several screens are seen together first, a single one as it is.
                previewTab = visuals > 1 ? .board : .preview
            }
        }
        .onChange(of: transcript?.userCount) { _, count in
            if let pending = pendingMessage, let count, count > pending.afterUserCount {
                pendingMessage = nil
            }
        }
        .onChange(of: live?.lastError) { _, error in
            if error != nil {
                pendingMessage = nil
            }
        }
    }

    // MARK: Conversation

    private var conversation: some View {
        VStack(spacing: 0) {
            if let worktree {
                WorktreeNotice(model: worktree)
            }
            Group {
                if let transcript, transcript.isLoaded {
                    ConversationView(
                        session: session,
                        items: transcript.items,
                        pendingMessage: pendingMessage,
                        onShowFile: showFile
                    )
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            // Over the messages only: what Claude asks and the field to answer stay under it.
            .overlay {
                if isNarrow, coversConversation, let outputs {
                    preview(outputs)
                        .padding(.horizontal, Self.panelMargin)
                        .background(Theme.window)
                        .transition(.opacity)
                }
            }
            SessionComposer(
                session: session,
                // In a low window, the preview takes its room.
                nextStep: isNarrow && coversConversation && size.height < 640 ? nil : nextStep?.step,
                attachments: $attachments,
                onReply: reply,
                onDismissNextStep: {
                    withAnimation(.snappy) { dismissedNextStep = nextStep?.id }
                }
            )
            .frame(maxWidth: 720)
            .padding(.horizontal, 40)
            // As far from the bottom as from the sides once the preview takes half of the window.
            .padding(.bottom, !isNarrow && showsPreview == true ? 39 : 20)
        }
        .frame(minWidth: 380, maxWidth: .infinity)
        .overlay {
            if isDropTarget {
                DropGlass()
                    .transition(.opacity)
            }
        }
        .animation(.easeOut(duration: 0.18), value: isDropTarget)
        .dropDestination(for: URL.self) { urls, _ in
            let added = urls.compactMap(Attachment.file)
            withAnimation(.snappy) { attachments += added }
            return !added.isEmpty
        } isTargeted: { isDropTarget = $0 }
    }

    private var nextStep: (id: Int, step: NextStep)? {
        guard live?.isBusy != true, pendingMessage == nil, let pending = transcript?.pendingNextStep, pending.id != dismissedNextStep else {
            return nil
        }
        return pending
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
        pendingMessage = PendingMessage(text: message, images: images.map(\.data), afterUserCount: transcript?.userCount ?? 0)
        store.reply(message, images: images, to: session)
    }

    // MARK: Preview

    private func preview(_ outputs: SessionOutputsModel) -> some View {
        PreviewPanel(
            session: session,
            outputs: outputs.outputs,
            tab: $previewTab,
            selectedPath: $previewPath,
            selectedVersion: $previewVersion
        )
        .clipShape(.rect(cornerRadius: 18, style: .continuous))
    }

    /// Too narrow for the conversation and the preview side by side.
    private var isNarrow: Bool {
        size.width > 0 && size.width < 2 * Self.narrowest + Self.splitterWidth + Self.panelMargin
    }

    private func setPreview(_ isShown: Bool) {
        if isNarrow {
            coversConversation = isShown
        } else {
            showsPreview = isShown
        }
    }

    private static let panelMargin: CGFloat = 8
    private static let splitterWidth: CGFloat = 16
    private static let narrowest: CGFloat = 380

    private func panelWidth(in total: CGFloat) -> CGFloat {
        clampedPanelWidth(previewWidth ?? (total * 656 / 1440).rounded(), in: total)
    }

    private func clampedPanelWidth(_ width: CGFloat, in total: CGFloat) -> CGFloat {
        max(Self.narrowest, min(width, total - Self.narrowest - Self.splitterWidth - Self.panelMargin))
    }

    /// The gap between the conversation and the preview, dragged to share the window differently.
    private func splitter(width: CGFloat, total: CGFloat) -> some View {
        Color.clear
            .frame(width: Self.splitterWidth)
            .contentShape(.rect)
            .pointerStyle(.columnResize)
            .gesture(
                DragGesture(minimumDistance: 1, coordinateSpace: .global)
                    .onChanged { value in
                        let start = widthBeforeDrag ?? width
                        widthBeforeDrag = start
                        previewWidth = clampedPanelWidth(start - value.translation.width, in: total)
                    }
                    .onEnded { _ in widthBeforeDrag = nil }
            )
            .accessibilityHidden(true)
    }

    /// Claude just wrote or changed something to look at: show it, like "J'ai une maquette à te montrer".
    private func revealNewVisualFile(previous: SessionOutputs, updated: SessionOutputs) {
        let before = Dictionary(previous.files.map { ($0.path, $0.versions.last?.date) }, uniquingKeysWith: { first, _ in first })
        guard let changed = updated.visualFiles.first(where: { before[$0.path] == nil || before[$0.path] != $0.versions.last?.date }) else {
            return
        }
        // In a narrow window, not over the conversation being read: it is there when the preview is opened.
        showFile(changed.path, opensPreview: !isNarrow)
    }

    private func showFile(_ path: String) {
        showFile(path, opensPreview: true)
    }

    private func showFile(_ path: String, opensPreview: Bool) {
        withAnimation(.snappy) {
            previewPath = path
            previewVersion = nil
            previewTab = .preview
            if opensPreview {
                setPreview(true)
            }
        }
    }
}

/// The top of a session, in the window's title bar: the project, the only title, and the few controls of the session.
private struct SessionHeader: View {
    @Environment(SessionStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    let session: SessionSummary
    let place: String
    let worktree: WorktreeModel?
    let isPanel: Bool
    /// Leaves the title some room in a narrow window: the merge button is only its icon.
    let isCompact: Bool
    @Binding var showsPreview: Bool

    var body: some View {
        HStack(spacing: 8) {
            Button {
                store.requestedProjectTab = .journal
                store.requestedProject = session.repositoryPath
                if isPanel {
                    ToilePresentation.shared.closePanel()
                } else {
                    openWindow(id: "toile")
                }
            } label: {
                ProjectTile(path: session.repositoryPath, size: 32)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Ouvrir la fiche \(session.projectName)")
            .help("Ouvrir la fiche \(session.projectName)")

            VStack(alignment: .leading, spacing: 2) {
                Text(session.title)
                    .typography(15, 20, .bold)
                    .accessibilityAddTraits(.isHeader)
                if let worktree, worktree.status != nil {
                    Menu {
                        WorktreeActions(model: worktree)
                    } label: {
                        Text(place)
                    }
                    .menuStyle(.button)
                    .buttonStyle(PlaceButtonStyle())
                    .menuIndicator(.hidden)
                    .help("Actions sur la copie de travail")
                } else {
                    Text(place)
                        .typography(12, 14)
                        .foregroundStyle(Theme.secondaryText)
                }
            }
            .lineLimit(1)
            .padding(.leading, 4)
            .sessionMenu(session)

            Spacer(minLength: 12)

            GlassEffectContainer(spacing: 0) {
                HStack(spacing: 8) {
                    if let worktree, let state = worktree.state, state != .missing {
                        MergeButton(model: worktree, state: state, title: session.title, isCompact: isCompact)
                    }
                    ModelMenu(session: session)
                    IconButton(
                        title: showsPreview ? "Masquer l'aperçu" : "Afficher l'aperçu",
                        symbol: "sidebar.right",
                        backdrop: .glass,
                        isOn: showsPreview,
                        help: showsPreview ? "Masquer l'aperçu" : "Montrer les fichiers et maquettes de la session"
                    ) {
                        withAnimation(.snappy) {
                            showsPreview.toggle()
                        }
                    }
                }
            }
            .layoutPriority(1)
        }
        .padding(.leading, isPanel ? 56 : 104)
        .padding(.trailing, 12)
        .frame(height: 56)
        .background(WindowDragArea())
    }

    private struct PlaceButtonStyle: ButtonStyle {
        @State private var isHovered = false

        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .typography(12, 14)
                .foregroundStyle(isHovered ? Theme.text : Theme.secondaryText)
                .contentShape(.rect)
                .onHover { isHovered = $0 }
        }
    }
}

/// « Fusionner dans main… », or removing the worktree once nothing is left to merge. Off while the copy is on no branch,
/// in the middle of a rebase for instance: its tooltip says so.
private struct MergeButton: View {
    let model: WorktreeModel
    let state: WorktreeState
    let title: String
    let isCompact: Bool

    var body: some View {
        let hasWork = state.status?.hasWork ?? true
        let name = !hasWork ? "Supprimer la copie…" : state.status.map { "Fusionner dans \($0.baseBranch)…" } ?? "Fusionner…"

        Button {
            model.ask(hasWork ? .merge : .remove)
        } label: {
            HStack(spacing: 6) {
                if model.isWorking {
                    ProgressView()
                        .controlSize(.small)
                        .frame(width: 18)
                } else {
                    Image(systemName: hasWork ? "arrow.triangle.branch" : "trash")
                        .font(.system(size: 14))
                        .frame(width: 18)
                }
                if !isCompact {
                    Text(name)
                }
            }
            .padding(.leading, isCompact ? 9 : 12)
            .padding(.trailing, isCompact ? 9 : 16)
        }
        .buttonStyle(GlassCapsuleStyle())
        .disabled(model.isBusy || state.status == nil)
        .accessibilityLabel(name)
        .accessibilityHint(state.summary)
        .help(model.isBusy ? "Attends que Claude ait fini" : isCompact ? "\(name) \(state.summary)" : state.summary)
        .worktreeConfirmation(model, title: title)
    }
}

/// A 36-point glass capsule in a title bar.
struct GlassCapsuleStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .lineLimit(1)
            .fixedSize()
            .foregroundStyle(Theme.text)
            .frame(height: Theme.buttonHeight)
            .opacity(isEnabled ? 1 : 0.45)
            .contentShape(.capsule)
            .glassBar(in: .capsule, isInteractive: isEnabled)
    }
}

/// What came out of the last merge or removal, and Claude's help when it stopped on conflicts.
private struct WorktreeNotice: View {
    let model: WorktreeModel

    var body: some View {
        if let notice = model.notice {
            HStack(spacing: 12) {
                Text(notice)
                    .typography(13, 18)
                    .textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
                if !model.conflicts.isEmpty, model.sessionID != nil {
                    Button("Demander à Claude de résoudre", action: model.askToResolve)
                        .buttonStyle(.kobo(.primary, height: Theme.smallButtonHeight))
                        .disabled(model.isBusy)
                }
                IconButton(title: "Masquer", symbol: "xmark", size: 28, iconSize: 12, action: model.dismissNotice)
            }
            .padding(.leading, 16)
            .padding(.trailing, 8)
            .padding(.vertical, 8)
            .background(Theme.raised, in: .rect(cornerRadius: 14, style: .continuous))
            .frame(maxWidth: 720)
            .padding(.horizontal, 40)
            .padding(.vertical, 8)
        }
    }
}

/// Frosted glass inside the dashed frame while a picture or document is dragged above the conversation:
/// only what lies under the frame is blurred, the edges of the conversation stay sharp around it.
private struct DropGlass: View {
    private let shape = RoundedRectangle(cornerRadius: 20, style: .continuous)

    var body: some View {
        ZStack {
            InWindowBlur()
                .clipShape(shape)
            shape.fill(Theme.separator)
            VStack(spacing: 12) {
                Image(systemName: "paperclip")
                    .font(.system(size: 26))
                    .frame(width: 64, height: 64)
                    .background(.white.opacity(0.08), in: .circle)
                Text("Joindre au message")
                    .typography(17, 22, .semibold)
                Text("Images, captures ou documents")
                    .typography(13, 18)
                    .foregroundStyle(Theme.secondaryText)
            }
            shape.strokeBorder(Theme.secondaryText, style: StrokeStyle(lineWidth: 2, dash: [7, 6]))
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
        let label = label(model: model, effort: effort)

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
            HStack(spacing: 6) {
                Text(label)
                Image(systemName: "chevron.down")
                    .font(.system(size: 10, weight: .semibold))
            }
            .padding(.leading, 16)
            .padding(.trailing, 13)
        }
        .menuStyle(.button)
        .buttonStyle(GlassCapsuleStyle())
        .menuIndicator(.hidden)
        .fixedSize()
        .accessibilityLabel("Modèle et effort : \(label)")
        .help("Modèle et effort de cette session")
    }

    private func label(model: String?, effort: String?) -> String {
        let modelName = model.flatMap { alias in Self.models.first { $0.alias == alias }?.name }
            ?? session.model.map(Self.displayName)
            ?? "Modèle"
        guard let effort, let effortName = Self.efforts.first(where: { $0.level == effort })?.name else {
            return modelName
        }
        return "\(modelName), \(effortName.lowercased())"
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
