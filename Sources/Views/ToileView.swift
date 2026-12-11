import SwiftUI

struct ToileView: View {
    @Environment(SessionStore.self) private var store
    @State private var presentation = ToilePresentation.shared
    @Environment(\.openWindow) private var openWindow
    @State private var openedProject: String?
    @State private var openedTab: ProjectSheetTab = .journal
    @State private var toast: ToileArrangement?
    @State private var toastTask: Task<Void, Never>?

    var body: some View {
        @Bindable var store = store

        ZStack {
            DotGrid()
                .ignoresSafeArea()

            if !store.hasScanned {
                ProgressView()
            } else if store.projects.isEmpty && store.ideas.pending(in: nil).isEmpty {
                EmptyToileView()
            } else {
                ToileSurface(isInputEnabled: openedProject == nil) { path in
                    openedTab = .journal
                    withAnimation(.spring(duration: 0.35, bounce: 0.15)) {
                        openedProject = path
                    }
                }
            }
        }
        .overlay {
            if let openedProject {
                ProjectSheetOverlay(repositoryPath: openedProject, initialTab: openedTab) {
                    withAnimation(.snappy) {
                        self.openedProject = nil
                    }
                }
                .id("\(openedProject)|\(openedTab.rawValue)")
            }
        }
        .onChange(of: store.requestedProject) {
            if let path = store.requestedProject {
                store.requestedProject = nil
                openedTab = store.requestedProjectTab ?? .journal
                withAnimation(.spring(duration: 0.35, bounce: 0.15)) {
                    openedProject = path
                }
            }
        }
        .overlay(alignment: .top) {
            ZStack(alignment: .top) {
                Color.clear
                    .frame(height: 46)
                    .contentShape(.rect)
                    .gesture(WindowDragGesture())
                ToileToolbar(
                    onNewSession: chooseFolderForNewSession,
                    onNewIdea: {
                        withAnimation(.snappy) {
                            _ = store.ideas.add(in: nil)
                        }
                    }
                )
                .padding(.top, 12)
            }
            .opacity(openedProject == nil ? 1 : 0)
        }
        .overlay(alignment: .bottom) {
            if openedProject == nil {
                VStack(spacing: 12) {
                    if let toast {
                        ArrangementToast(arrangement: toast, onUndo: undoArrangement)
                            .transition(.move(edge: .bottom).combined(with: .opacity))
                    }
                    if store.hasScanned, !store.projects.isEmpty {
                        AskBar { path in
                            openedTab = .journal
                            withAnimation(.spring(duration: 0.35, bounce: 0.15)) {
                                openedProject = path
                            }
                        }
                    }
                }
                .padding(.bottom, 20)
            }
        }
        .background {
            if store.layout.canUndoArrangement && store.ideas.editingID == nil && openedProject == nil {
                Button("Annuler le rangement", action: undoArrangement)
                    .keyboardShortcut("z", modifiers: .command)
                    .hidden()
            }
        }
        .onChange(of: store.layout.pendingArrangement) {
            guard let arrangement = store.layout.pendingArrangement else {
                return
            }
            withAnimation(.snappy) {
                toast = arrangement
            }
            toastTask?.cancel()
            toastTask = Task {
                try? await Task.sleep(for: .seconds(6))
                if !Task.isCancelled {
                    withAnimation(.snappy) {
                        toast = nil
                    }
                }
            }
        }
        .overlay {
            if let sessionID = presentation.panelSessionID {
                SessionPanel(sessionID: sessionID, onClose: presentation.closePanel)
            }
        }
        .background(ToileWindowObserver())
        .onChange(of: presentation.isFullScreen) { _, isFullScreen in
            // Leaving full screen with a session over the canvas: it goes on in its own window.
            if !isFullScreen, let sessionID = presentation.panelSessionID {
                presentation.panelSessionID = nil
                openWindow(value: sessionID)
            }
        }
        .ignoresSafeArea()
    }
}

/// The floating bar at the top of the canvas, as in the mockup: one filled action and its lighter neighbours.
private struct ToileToolbar: View {
    @Environment(SessionStore.self) private var store
    let onNewSession: () -> Void
    let onNewIdea: () -> Void

    var body: some View {
        let layout = store.layout
        let isTidy = layout.arrangement != nil

        HStack(spacing: 4) {
            if isTidy {
                Button {
                    withAnimation(.spring(duration: 0.5, bounce: 0.1)) {
                        layout.undoArrangement()
                    }
                } label: {
                    pill("← Toile", isFilled: false)
                }
                .help("Remettre la toile comme avant le rangement")
            } else {
                Button(action: onNewSession) {
                    pill("+ Session", isFilled: true)
                }
                .help("Lancer une session Claude dans un dossier")
            }
            Button(action: onNewIdea) {
                pill("+ Idée", isFilled: false)
            }
            .help("Noter une idée sur la toile (⌘I)")
            .keyboardShortcut("i", modifiers: .command)

            Menu {
                ForEach(ToileArrangement.allCases, id: \.self) { arrangement in
                    Toggle(arrangement.title, isOn: Binding(
                        get: { layout.arrangement == arrangement },
                        set: { _ in layout.requestArrangement(arrangement) }
                    ))
                }
                Divider()
                Button("Annuler le rangement") {
                    withAnimation(.spring(duration: 0.5, bounce: 0.1)) {
                        layout.undoArrangement()
                    }
                }
                .disabled(!layout.canUndoArrangement)
            } label: {
                pill(isTidy ? "Ranger ▾" : "Ranger", isFilled: isTidy)
            }
            .menuStyle(.button)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Ranger la toile par projet, par état ou par date")
        }
        .buttonStyle(.plain)
        .padding(5)
        .background(Theme.floating, in: .capsule)
        .shadow(color: .black.opacity(0.4), radius: 10, y: 6)
    }

    private func pill(_ title: String, isFilled: Bool) -> some View {
        Text(title)
            .font(.system(size: 12, weight: isFilled ? .semibold : .regular))
            .foregroundStyle(isFilled ? Theme.canvas : Color(hex: 0xC7C7CC))
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(isFilled ? Color(hex: 0xECECEC) : .clear, in: .capsule)
            .contentShape(.capsule)
    }
}

/// « Demande à ton IA locale… »: a question about the projects, answered on this Mac above the bar.
private struct AskBar: View {
    @Environment(SessionStore.self) private var store
    let onOpenProject: (String) -> Void

    @State private var question = ""
    @State private var asked: String?
    @State private var answer: String?
    @State private var failure: String?
    @State private var isThinking = false
    @State private var namedProjects: [String] = []
    @State private var task: Task<Void, Never>?
    @FocusState private var isFocused: Bool

    private static let lavender = Color(hex: 0xC9C8FF)

    var body: some View {
        let ai = store.ai

        VStack(spacing: 10) {
            if let asked {
                answerCard(question: asked)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            HStack(spacing: 10) {
                Image(systemName: "sparkle")
                    .font(.system(size: 14, weight: .medium))
                    .foregroundStyle(Self.lavender)
                TextField(ai.isReady ? "Demande à ton IA locale… « où j'en étais sur \(store.projects.first?.name ?? "ce projet") ? »" : (ai.statusText ?? ""), text: $question)
                    .textFieldStyle(.plain)
                    .font(.system(size: 13))
                    .focused($isFocused)
                    .disabled(!ai.isReady)
                    .onSubmit(send)
                    .onExitCommand(perform: close)
                Text("⌘K")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondaryText)
                    .padding(.horizontal, 9)
                    .padding(.vertical, 5)
                    .background(Color(hex: 0x2C2C30), in: .capsule)
            }
            .padding(.leading, 18)
            .padding([.trailing, .vertical], 8)
            .background(Theme.floating, in: .capsule)
            .shadow(color: .black.opacity(0.4), radius: 10, y: 6)
        }
        .frame(width: 520)
        .background {
            Button("Demander à l'IA locale") { isFocused = true }
                .keyboardShortcut("k", modifiers: .command)
                .hidden()
        }
    }

    private func answerCard(question: String) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top) {
                Text(question)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.secondaryText)
                    .lineLimit(2)
                Spacer(minLength: 8)
                Button(action: close) {
                    Image(systemName: "xmark")
                        .font(.system(size: 10, weight: .bold))
                        .foregroundStyle(Theme.secondaryText)
                        .frame(width: 20, height: 20)
                        .background(Color(hex: 0x2C2C30), in: .circle)
                }
                .buttonStyle(.plain)
                .help("Fermer (Échap)")
            }
            if isThinking {
                HStack(spacing: 8) {
                    TypingDots()
                        .foregroundStyle(Self.lavender)
                    Text("L'IA locale réfléchit…")
                        .font(.system(size: 13))
                        .foregroundStyle(Theme.secondaryText)
                }
            } else if let answer {
                ScrollView {
                    Text(answer)
                        .font(.system(size: 14))
                        .lineSpacing(3)
                        .textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: 220)
                .fixedSize(horizontal: false, vertical: true)
            } else if let failure {
                Text(failure)
                    .font(.system(size: 13))
                    .foregroundStyle(.orange)
            }
            if !isThinking, !namedProjects.isEmpty {
                HStack(spacing: 6) {
                    ForEach(namedProjects, id: \.self) { path in
                        Button {
                            close()
                            onOpenProject(path)
                        } label: {
                            Text("Ouvrir la fiche \(URL(fileURLWithPath: path).lastPathComponent)")
                                .font(.system(size: 12, weight: .semibold))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(Color(hex: 0x2C2C30), in: .capsule)
                        }
                        .buttonStyle(.plain)
                    }
                }
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Theme.floating, in: .rect(cornerRadius: 20, style: .continuous))
        .shadow(color: .black.opacity(0.45), radius: 16, y: 8)
    }

    private func send() {
        let text = question.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, store.ai.isReady, !isThinking else {
            return
        }
        let context = AskContext(question: text, store: store)
        question = ""
        withAnimation(.snappy) {
            asked = text
            answer = nil
            failure = nil
            namedProjects = context.namedProjects
            isThinking = true
        }
        task = Task {
            do {
                let reply = try await store.ai.ask(text, context: context)
                withAnimation(.snappy) { answer = reply }
            } catch {
                withAnimation(.snappy) { failure = error.localizedDescription }
            }
            isThinking = false
        }
    }

    /// Closes the answer and forgets the conversation; a new question starts afresh.
    private func close() {
        task?.cancel()
        store.ai.endConversation()
        withAnimation(.snappy) {
            asked = nil
            answer = nil
            failure = nil
            isThinking = false
            namedProjects = []
        }
        question = ""
        isFocused = false
    }
}

/// Said once the canvas is tidied, with the way back.
private struct ArrangementToast: View {
    let arrangement: ToileArrangement
    let onUndo: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            (Text("Toile rangée \(arrangement.doneMessage).").bold() + Text(" Rien n'a été supprimé."))
                .font(.system(size: 13))
                .foregroundStyle(Theme.canvas)
            Button(action: onUndo) {
                Text("Annuler ⌘Z")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Color(hex: 0xECECEC))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Theme.canvas, in: .capsule)
            }
            .buttonStyle(.plain)
        }
        .padding(.leading, 18)
        .padding([.trailing, .vertical], 10)
        .background(Color(hex: 0xECECEC), in: .capsule)
        .shadow(color: .black.opacity(0.5), radius: 15, y: 10)
        .accessibilityElement(children: .combine)
    }
}

extension ToileView {
    private func undoArrangement() {
        toastTask?.cancel()
        withAnimation(.spring(duration: 0.5, bounce: 0.1)) {
            toast = nil
            store.layout.undoArrangement()
        }
    }

    private func chooseFolderForNewSession() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Lancer ici"
        panel.message = "Choisis le dossier du projet"
        panel.directoryURL = FileManager.default.homeDirectoryForCurrentUser.appending(path: "Projects")
        guard panel.runModal() == .OK, let url = panel.url else {
            return
        }
        openWindow.session(store.newSession(in: url.path))
    }
}

private struct EmptyToileView: View {
    @Environment(SessionStore.self) private var store

    var body: some View {
        VStack(spacing: 18) {
            CompanionView(state: .sleeping, color: Color(hex: 0x6E6CF6), size: 96)
            Text("Aucune session lancée en ligne de commande")
                .font(Theme.rounded(22))
            Text("Kōbō montre les sessions Claude Code lancées hors de Claude Desktop.")
                .foregroundStyle(Theme.secondaryText)
            if store.hiddenDesktopSessionCount > 0 {
                Button("Afficher les \(store.hiddenDesktopSessionCount) sessions de Claude Desktop") {
                    store.showClaudeDesktopSessions = true
                }
                .buttonStyle(.borderedProminent)
                .buttonBorderShape(.capsule)
                .padding(.top, 6)
            }
        }
        .multilineTextAlignment(.center)
        .padding(40)
    }
}

/// The canvas as a free surface: projects sit where they were put, with their sessions hanging from them,
/// and the view moves with two fingers or a drag on the background, and zooms with a pinch or ⌘-scroll.
private struct ToileSurface: View {
    @Environment(SessionStore.self) private var store
    let isInputEnabled: Bool
    let onOpenProject: (String) -> Void

    @State private var panStart: CGSize?
    @State private var moveStart: (key: String, position: CGPoint)?
    @State private var viewportSize: CGSize = .zero
    @State private var groupSizes: [String: CGSize] = [:]

    private static let zoomRange: ClosedRange<CGFloat> = 0.25...2

    private var groupKeys: [String] {
        var keys = store.projects.map(\.path)
        if !store.ideas.pending(in: nil).isEmpty {
            keys.append(ToileLayout.looseIdeasKey)
        }
        return keys
    }

    var body: some View {
        let layout = store.layout
        let keys = groupKeys

        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                SurfaceDots(offset: layout.offset, scale: layout.scale)
                    .contentShape(.rect)
                    .gesture(panGesture)

                GroupsLayer(keys: keys, onOpenProject: onOpenProject, onMove: moveGroup)
                    .equatable()
                .onPreferenceChange(GroupSizes.self) { groupSizes = $0 }
                .scaleEffect(layout.scale, anchor: .topLeading)
                .offset(layout.offset)

                CanvasInput(
                    onPan: { delta in
                        setOffset(CGSize(width: layout.offset.width + delta.width, height: layout.offset.height + delta.height))
                    },
                    onZoom: { factor, point in
                        zoom(by: factor, around: point)
                    },
                    isEnabled: isInputEnabled
                )

                zoomControl
                    .padding(.leading, 18)
                    .padding(.bottom, 20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .clipped()
            .onAppear { viewportSize = proxy.size }
            .onChange(of: proxy.size) {
                viewportSize = proxy.size
                setOffset(layout.offset)
            }
            .onChange(of: groupSizes) { setOffset(layout.offset) }
        }
        .onAppear { layout.placeNewGroups(keys) }
        .onChange(of: layout.pendingArrangement) {
            guard let arrangement = layout.pendingArrangement else {
                return
            }
            Task {
                // Let the groups be drawn compact first, so their heights are the tidy ones.
                try? await Task.sleep(for: .milliseconds(120))
                placeTidy(arrangement)
            }
        }
        .onChange(of: keys) { layout.placeNewGroups(keys) }
    }

    private var panGesture: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                let start = panStart ?? store.layout.offset
                panStart = start
                setOffset(CGSize(width: start.width + value.translation.width, height: start.height + value.translation.height))
                NSCursor.closedHand.set()
            }
            .onEnded { _ in
                panStart = nil
                NSCursor.arrow.set()
            }
    }

    /// Lines the groups up in rows that fit the window, in the order asked for, and shows them from the top.
    private func placeTidy(_ arrangement: ToileArrangement) {
        let layout = store.layout
        let perRow = max(1, Int((viewportSize.width - 112 + 24) / ToileLayout.tidySlot))
        withAnimation(.spring(duration: 0.5, bounce: 0.1)) {
            layout.placeTidy(order(by: arrangement), heights: groupSizes.mapValues(\.height), perRow: perRow)
            layout.scale = 1
            layout.offset = CGSize(width: 56, height: 96)
        }
    }

    private func order(by arrangement: ToileArrangement) -> [String] {
        let projects = store.projects
        func activity(_ project: ProjectGroup) -> Date {
            let ideas = store.ideas.pending(in: project.path).map(\.createdAt).max() ?? .distantPast
            return max(project.lastActivity, ideas)
        }
        func urgency(_ project: ProjectGroup) -> Int {
            let states = project.sessions.map { store.state(of: $0) }
            return states.contains(.waiting) ? 0 : states.contains(.working) ? 1 : 2
        }
        let sorted: [ProjectGroup] = switch arrangement {
        case .project:
            projects.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        case .state:
            projects.sorted { (urgency($0), activity($1)) < (urgency($1), activity($0)) }
        case .date:
            projects.sorted { activity($0) > activity($1) }
        }
        var keys = sorted.map(\.path)
        if !store.ideas.pending(in: nil).isEmpty {
            keys.append(ToileLayout.looseIdeasKey)
        }
        return keys
    }

    /// Moves a whole group by a drag on its header; the translation is in screen points, so it is divided by the zoom.
    private func moveGroup(_ key: String, _ translation: CGSize, _ ended: Bool) {
        let layout = store.layout
        let start = moveStart?.key == key ? moveStart!.position : layout.position(of: key, among: groupKeys)
        if moveStart?.key != key {
            moveStart = (key, start)
        }
        layout.move(key, to: CGPoint(x: start.x + translation.width / layout.scale, y: start.y + translation.height / layout.scale))
        if ended {
            moveStart = nil
        }
    }

    private func zoom(by factor: CGFloat, around point: CGPoint) {
        let layout = store.layout
        let newScale = min(max(layout.scale * factor, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
        let ratio = newScale / layout.scale
        let shifted = CGSize(
            width: point.x - (point.x - layout.offset.width) * ratio,
            height: point.y - (point.y - layout.offset.height) * ratio
        )
        layout.scale = newScale
        setOffset(shifted)
    }

    /// Where everything on the canvas is, in canvas points: each group at its place with its measured size.
    private var contentBounds: CGRect {
        groupSizes.reduce(CGRect.null) { bounds, entry in
            let position = store.layout.position(of: entry.key, among: groupKeys)
            return bounds.union(CGRect(origin: position, size: entry.value))
        }
    }

    /// Moves the view, but never so far that the projects leave the screen.
    private func setOffset(_ offset: CGSize) {
        store.layout.offset = SurfaceLimits.clamp(offset, content: contentBounds, scale: store.layout.scale, viewport: viewportSize)
    }

    private var zoomControl: some View {
        let center = CGPoint(x: viewportSize.width / 2, y: viewportSize.height / 2)
        return HStack(spacing: 4) {
            Button {
                withAnimation(.snappy) { zoom(by: 1 / 1.25, around: center) }
            } label: {
                Image(systemName: "minus")
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 32, height: 32)
                    .contentShape(.rect)
            }
            .help("Dézoomer")
            Button {
                withAnimation(.snappy) {
                    zoom(by: 1 / store.layout.scale, around: center)
                }
            } label: {
                Text("\(Int((store.layout.scale * 100).rounded())) %")
                    .font(.system(size: 12))
                    .monospacedDigit()
                    .foregroundStyle(Color(hex: 0xC7C7CC))
                    .padding(.horizontal, 6)
            }
            .help("Revenir à 100 %")
            Button {
                withAnimation(.snappy) { zoom(by: 1.25, around: center) }
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 13, weight: .medium))
                    .frame(width: 32, height: 32)
                    .contentShape(.rect)
            }
            .help("Zoomer")
        }
        .buttonStyle(.plain)
        .padding(4)
        .background(Theme.floating, in: .rect(cornerRadius: 12, style: .continuous))
    }
}

/// The projects and loose ideas at their places. It reads neither the zoom nor the scroll position, and compares
/// equal while the groups are the same, so moving or zooming the canvas doesn't redraw every card at each step.
private struct GroupsLayer: @MainActor View, @MainActor Equatable {
    @Environment(SessionStore.self) private var store
    let keys: [String]
    let onOpenProject: (String) -> Void
    let onMove: (String, CGSize, Bool) -> Void

    static func == (lhs: GroupsLayer, rhs: GroupsLayer) -> Bool {
        lhs.keys == rhs.keys
    }

    var body: some View {
        let layout = store.layout
        ZStack(alignment: .topLeading) {
            if !store.ideas.pending(in: nil).isEmpty {
                let position = layout.position(of: ToileLayout.looseIdeasKey, among: keys)
                LooseIdeasColumn(onMove: { onMove(ToileLayout.looseIdeasKey, $0, $1) })
                    .measuredSize(ToileLayout.looseIdeasKey)
                    .offset(x: position.x, y: position.y)
            }
            ForEach(store.projects) { project in
                let position = layout.position(of: project.path, among: keys)
                ProjectColumn(
                    project: project,
                    onOpen: { onOpenProject(project.path) },
                    onMove: { onMove(project.path, $0, $1) }
                )
                .measuredSize(project.path)
                .offset(x: position.x, y: position.y)
            }
        }
    }
}

/// Sizes of the groups on the canvas, to know where the content ends.
private struct GroupSizes: PreferenceKey {
    static let defaultValue: [String: CGSize] = [:]

    static func reduce(value: inout [String: CGSize], nextValue: () -> [String: CGSize]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

extension View {
    fileprivate func measuredSize(_ key: String) -> some View {
        background {
            GeometryReader { proxy in
                Color.clear.preference(key: GroupSizes.self, value: [key: proxy.size])
            }
        }
    }
}

/// Frames of the cards hanging under a project, to draw the dotted links from its icon.
private struct HangingFrames: PreferenceKey {
    static let defaultValue: [String: CGRect] = [:]

    static func reduce(value: inout [String: CGRect], nextValue: () -> [String: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

extension View {
    /// Reports this card's frame so its project can link it to its icon.
    fileprivate func hanging(_ id: String, in space: String) -> some View {
        background {
            GeometryReader { proxy in
                Color.clear.preference(key: HangingFrames.self, value: [id: proxy.frame(in: .named(space))])
            }
        }
    }
}

/// A project on the canvas: its icon and name, dragged to move it and clicked to open its page,
/// with its sessions and ideas hanging below on dotted lines.
private struct ProjectColumn: View {
    @Environment(SessionStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    let project: ProjectGroup
    let onOpen: () -> Void
    let onMove: (CGSize, Bool) -> Void

    @State private var showsAllSleeping = false
    @State private var isDropTarget = false
    @State private var isHeaderHovered = false
    private static let collapsedSleepingCount = 3
    private static let indent: CGFloat = 0
    private var space: String { "group-\(project.path)" }

    var body: some View {
        let style = ProjectStyle(projectName: project.name)
        let active = project.sessions.filter { store.state(of: $0) != .sleeping }
        let sleeping = project.sessions.filter { store.state(of: $0) == .sleeping }
        let visibleSleeping = showsAllSleeping ? sleeping : Array(sleeping.prefix(Self.collapsedSleepingCount))
        let ideas = store.ideas.pending(in: project.path)

        Group {
            if store.layout.arrangement != nil {
                tidy(style: style, sleeping: sleeping, ideas: ideas)
            } else {
                free(style: style, active: active, sleeping: sleeping, visibleSleeping: visibleSleeping, ideas: ideas)
            }
        }
        .padding(12)
        .background(isDropTarget ? style.color.opacity(0.12) : .clear, in: .rect(cornerRadius: 20, style: .continuous))
        .dropDestination(for: String.self) { items, _ in
            for item in items {
                if let id = UUID(uuidString: item) {
                    store.ideas.move(id, to: project.path)
                }
            }
            return true
        } isTargeted: { isDropTarget = $0 }
        .contextMenu {
            Button("Nouvelle idée dans \(project.name)") {
                _ = store.ideas.add(in: project.path)
            }
            Button("Nouvelle session dans \(project.name)") {
                openWindow.session(store.newSession(in: project.path))
            }
            if !sleeping.isEmpty {
                Divider()
                Button(sleeping.count == 1 ? "Archiver la session qui dort" : "Archiver les \(sleeping.count) sessions qui dorment") {
                    withAnimation(.snappy) {
                        store.archive(sleeping)
                    }
                }
            }
        }
    }

    /// The tidied column of « Ranger »: compact cards sorted under small headings, the sleeping ones in a pile.
    private func tidy(style: ProjectStyle, sleeping: [SessionSummary], ideas: [Idea]) -> some View {
        let tint = style.color.mix(with: .white, by: 0.55)
        let waiting = project.sessions.filter { store.state(of: $0) == .waiting }
        let working = project.sessions.filter { store.state(of: $0) == .working }

        return VStack(alignment: .leading, spacing: 12) {
            header(style: style, tileSize: 36, fontSize: 17)
            if !waiting.isEmpty {
                sectionTitle("T'ATTEND", color: tint)
                ForEach(waiting) { SessionCard(session: $0, isCompact: true) }
            }
            if !working.isEmpty {
                sectionTitle("TRAVAILLE", color: tint)
                ForEach(working) { SessionCard(session: $0, isCompact: true) }
            }
            if !ideas.isEmpty {
                sectionTitle("IDÉES", color: Theme.secondaryText)
                ForEach(ideas) { IdeaNote(idea: $0, isCompact: true) }
            }
            if !sleeping.isEmpty {
                sectionTitle(sleeping.count == 1 ? "QUI DORT" : "QUI DORMENT", color: Theme.secondaryText)
                if sleeping.count == 1 {
                    SessionCard(session: sleeping[0], isCompact: true)
                } else {
                    SleepingPile(sessions: sleeping)
                }
            }
        }
        .frame(width: 250, alignment: .leading)
    }

    private func sectionTitle(_ title: String, color: Color) -> some View {
        Text(title)
            .font(.system(size: 11, weight: .semibold))
            .foregroundStyle(color)
            .padding(.top, 4)
    }

    private func free(style: ProjectStyle, active: [SessionSummary], sleeping: [SessionSummary], visibleSleeping: [SessionSummary], ideas: [Idea]) -> some View {
        VStack(alignment: .leading, spacing: 40) {
            header(style: style, tileSize: 44, fontSize: 18)
                .padding(.bottom, project.sessions.isEmpty && ideas.isEmpty ? 0 : 26)
            if project.sessions.isEmpty && ideas.isEmpty {
                let count = store.archivedSessions(in: project.path).count
                if count > 0 {
                    Button(count == 1 ? "1 session archivée" : "\(count) sessions archivées", action: onOpen)
                        .buttonStyle(.plain)
                        .font(.callout)
                        .foregroundStyle(Theme.secondaryText)
                        .padding(.leading, 56)
                        .padding(.top, -30)
                        .help("Ouvrir la fiche pour les retrouver")
                }
            }

            ForEach(active) { session in
                SessionCard(session: session)
                    .hanging(session.id, in: space)
            }
            ForEach(ideas) { idea in
                IdeaNote(idea: idea)
                    .hanging(idea.id.uuidString, in: space)
            }
            ForEach(visibleSleeping) { session in
                SessionCard(session: session)
                    .hanging(session.id, in: space)
            }
            if sleeping.count > Self.collapsedSleepingCount {
                Button(showsAllSleeping ? "Replier" : "+ \(sleeping.count - Self.collapsedSleepingCount) autres qui dorment") {
                    withAnimation(.snappy) {
                        showsAllSleeping.toggle()
                    }
                }
                .buttonStyle(.plain)
                .font(.callout)
                .foregroundStyle(Theme.secondaryText)
                .padding(.leading, 14)
            }
        }
        .frame(width: 320, alignment: .leading)
        .coordinateSpace(.named(space))
        .backgroundPreferenceValue(HangingFrames.self) { frames in
            links(to: frames, color: style.color)
        }
    }

    private func header(style: ProjectStyle, tileSize: CGFloat, fontSize: CGFloat) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            headerRow(style: style, tileSize: tileSize, fontSize: fontSize)
            if let run = store.latestRun(in: project.path), run.isActive || run.status != .finished && run.status != .stopped {
                WorkflowRunChip(run: run)
            }
        }
    }

    private func headerRow(style: ProjectStyle, tileSize: CGFloat, fontSize: CGFloat) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 12) {
                ProjectTile(name: project.name, size: tileSize)
                Text(project.name)
                    .font(Theme.rounded(fontSize, weight: .heavy))
                    .lineLimit(1)
            }
            .contentShape(.rect)
            .onTapGesture(perform: onOpen)
            .gesture(
                DragGesture(minimumDistance: 3, coordinateSpace: .global)
                    .onChanged { onMove($0.translation, false) }
                    .onEnded { onMove($0.translation, true) }
            )
            .help("Clic : ouvrir la fiche · glisser : déplacer le projet")
            Spacer(minLength: 0)
            Button {
                openWindow.session(store.newSession(in: project.path))
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .bold))
                    .frame(width: 26, height: 26)
                    .background(Theme.raised, in: .circle)
            }
            .buttonStyle(.plain)
            .help("Nouvelle session dans \(project.name)")
            .opacity(isHeaderHovered ? 1 : 0)
        }
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.15)) {
                isHeaderHovered = hovering
            }
        }
    }

    /// Dotted lines from the icon: straight down to the first card, curving along the left to the others.
    private func links(to frames: [String: CGRect], color: Color) -> some View {
        let margin: CGFloat = 60
        let origin = CGPoint(x: 22 + margin, y: 50 + margin)
        let sorted = frames.values.map { $0.offsetBy(dx: margin, dy: margin) }.sorted { $0.minY < $1.minY }
        return Canvas { context, _ in
            for (index, frame) in sorted.enumerated() {
                var path = Path()
                path.move(to: origin)
                if index == 0 {
                    path.addLine(to: CGPoint(x: origin.x, y: frame.minY - 4))
                } else {
                    let end = CGPoint(x: frame.minX + 20, y: frame.minY + 16)
                    let bulge = min(56, 30 + CGFloat(index) * 6)
                    path.addCurve(
                        to: end,
                        control1: CGPoint(x: origin.x - bulge, y: origin.y + (end.y - origin.y) * 0.3),
                        control2: CGPoint(x: end.x - bulge, y: end.y - (end.y - origin.y) * 0.25)
                    )
                }
                context.stroke(path, with: .color(index == 0 ? color : color.mix(with: Theme.canvas, by: 0.45)), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [4, 6]))
            }
        }
        .padding(-margin)
        .allowsHitTesting(false)
    }
}

private struct SessionCard: View {
    @Environment(SessionStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    let session: SessionSummary
    /// The small card of the tidied canvas.
    var isCompact = false

    @State private var isHovered = false

    var body: some View {
        let state = store.state(of: session)
        let style = ProjectStyle(projectName: session.projectName)
        let isAwake = state != .sleeping && !isCompact
        let radius: CGFloat = isCompact ? 18 : 20

        Button {
            openWindow.session(session.id)
        } label: {
            VStack(alignment: .leading, spacing: 12) {
                HStack(alignment: isAwake ? .top : .center, spacing: isAwake ? 14 : 12) {
                    CompanionView(state: state, color: style.color, size: isAwake ? 60 : 44)
                    VStack(alignment: .leading, spacing: isAwake ? 6 : 2) {
                        if store.ideas.idea(forSession: session.id) != nil {
                            Text("ÉTAIT UNE IDÉE")
                                .font(.system(size: 10, weight: .heavy))
                                .foregroundStyle(Color(hex: 0xE8C84A))
                        }
                        Text(session.title)
                            .font(.system(size: isAwake ? 14 : 13, weight: .semibold))
                            .lineLimit(2)
                            .multilineTextAlignment(.leading)
                            .fixedSize(horizontal: false, vertical: true)
                        details(state: state, color: style.color)
                    }
                    Spacer(minLength: 0)
                }
                if let mockup = pinnedMockup {
                    MockupThumbnail(file: mockup)
                }
            }
            .padding(isAwake ? 16 : isCompact ? 12 : 14)
            .frame(width: isCompact ? nil : isAwake ? 320 : 280, alignment: .leading)
            .frame(maxWidth: isCompact ? .infinity : nil, alignment: .leading)
            .background(background(for: state, color: style.color), in: .rect(cornerRadius: radius, style: .continuous))
            .overlay {
                if state == .waiting {
                    RoundedRectangle(cornerRadius: radius, style: .continuous)
                        .strokeBorder(style.color, lineWidth: 2)
                }
            }
            .shadow(color: state == .waiting && !isCompact ? style.color.opacity(0.25) : .clear, radius: 20, y: 14)
            .contentShape(.rect(cornerRadius: radius))
            .offset(y: isHovered ? -3 : 0)
        }
        .buttonStyle(.plain)
        .sessionMenu(session)
        .onHover { hovering in
            withAnimation(.easeOut(duration: 0.2)) {
                isHovered = hovering
            }
        }
        .accessibilityLabel("\(session.title), \(summary(for: state))")
    }

    @ViewBuilder
    private func details(state: SessionState, color: Color) -> some View {
        let tint = color.mix(with: .white, by: 0.55)
        switch state {
        case .waiting where isCompact:
            Text(inlineMarkdown(question ?? "T'attend"))
                .font(.system(size: 12))
                .foregroundStyle(tint)
                .lineLimit(2)
                .multilineTextAlignment(.leading)
        case .waiting:
            if let question {
                Text(inlineMarkdown(question))
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Color(hex: 0x18181A))
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .background(.white, in: UnevenRoundedRectangle(topLeadingRadius: 12, bottomLeadingRadius: 3, bottomTrailingRadius: 12, topTrailingRadius: 12, style: .continuous))
            }
            Text([session.lastTool?.name, Self.when(session.lastActivity)].compactMap { $0 }.joined(separator: " · "))
                .font(.system(size: 12))
                .foregroundStyle(tint)
                .lineLimit(1)
        case .working:
            HStack(spacing: 6) {
                TypingDots()
                Text(focus)
                    .lineLimit(1)
            }
            .font(.system(size: 12))
            .foregroundStyle(tint)
        case .sleeping:
            Text(isCompact ? Self.when(session.lastActivity) : "Fait sa sieste · \(Self.when(session.lastActivity))")
                .font(.system(size: 12))
                .foregroundStyle(Color(hex: 0x8E8E93))
        }
    }

    /// What the session asks: a pending permission first, otherwise Claude's last words.
    private var question: String? {
        if let request = store.live[session.id]?.permissions.first {
            return "Je peux utiliser \(request.toolName) ?"
        }
        return session.lastAssistantText
    }

    /// What a working session is busy with, said the way the mockup does.
    private var focus: String {
        guard let tool = session.lastTool else {
            return "Travaille…"
        }
        if let path = tool.filePath {
            return "Concentré sur \(URL(fileURLWithPath: path).lastPathComponent)"
        }
        return [tool.name, tool.detail].compactMap { $0 }.joined(separator: " · ")
    }

    private func summary(for state: SessionState) -> String {
        switch state {
        case .waiting: "t'attend"
        case .working: focus
        case .sleeping: "fait sa sieste"
        }
    }

    /// "il y a 2 min", "hier", "lundi", "3 déc." — short, like a conversation.
    private static func when(_ date: Date) -> String {
        let french = Locale(identifier: "fr_FR")
        let calendar = Calendar.current
        if calendar.isDateInToday(date) {
            return date.formatted(.relative(presentation: .named, unitsStyle: .abbreviated).locale(french))
        }
        if calendar.isDateInYesterday(date) {
            return "hier"
        }
        if let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: .now)).day, days < 7 {
            return date.formatted(.dateTime.weekday(.wide).locale(french))
        }
        return date.formatted(.dateTime.day().month(.abbreviated).locale(french))
    }

    /// The mockup the user put on the canvas from the session's preview, if it still exists.
    private var pinnedMockup: SessionFile? {
        guard store.showPinnedPreviews, let path = store.pinnedPreview(for: session.id) else {
            return nil
        }
        let url = URL(fileURLWithPath: path)
        guard let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate else {
            return nil
        }
        return SessionFile(path: path, lastTouched: date, versions: [FileVersion(number: 1, url: url, date: date, isCurrent: true)])
    }

    private func background(for state: SessionState, color: Color) -> Color {
        switch state {
        case .waiting: color.mix(with: Theme.card, by: 0.86)
        case .working: color.mix(with: Theme.card, by: 0.9)
        case .sleeping: Theme.card
        }
    }
}

/// The sleeping sessions of a tidied project, stacked like a deck until opened.
private struct SleepingPile: View {
    @Environment(SessionStore.self) private var store
    let sessions: [SessionSummary]
    @State private var isOpen = false

    var body: some View {
        if isOpen {
            VStack(alignment: .leading, spacing: 10) {
                ForEach(sessions) { SessionCard(session: $0, isCompact: true) }
                Button("Replier") {
                    withAnimation(.snappy) { isOpen = false }
                }
                .buttonStyle(.plain)
                .font(.caption)
                .foregroundStyle(Theme.secondaryText)
                .padding(.leading, 12)
            }
        } else {
            Button {
                withAnimation(.snappy) { isOpen = true }
            } label: {
                HStack(spacing: 10) {
                    Text("\(sessions.count) sessions")
                        .font(.system(size: 13, weight: .semibold))
                    Text("\(sessions[0].title)…")
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.secondaryText)
                        .lineLimit(1)
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.down")
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.secondaryText)
                }
                .padding(12)
                .background(Color(hex: 0x242427), in: .rect(cornerRadius: 16, style: .continuous))
                .background {
                    ZStack {
                        if sessions.count > 2 {
                            RoundedRectangle(cornerRadius: 16, style: .continuous)
                                .fill(Color(hex: 0x1A1A1D))
                                .offset(x: 10, y: 12)
                        }
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(Color(hex: 0x1F1F22))
                            .offset(x: 5, y: 6)
                    }
                }
                .padding(.bottom, 12)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .help("Montrer les sessions qui dorment")
            .contextMenu {
                Button("Archiver ces \(sessions.count) sessions") {
                    withAnimation(.snappy) {
                        store.archive(sessions)
                    }
                }
            }
        }
    }
}

/// Three dots hopping one after the other while a session works.
private struct TypingDots: View {
    var body: some View {
        TimelineView(.animation) { context in
            let time = context.date.timeIntervalSinceReferenceDate
            HStack(spacing: 2) {
                ForEach(0..<3) { index in
                    let phase = (time / 1.2 - Double(index) * 0.125).truncatingRemainder(dividingBy: 1)
                    let lift = phase < 0.3 ? sin(phase / 0.3 * .pi) : 0
                    Circle()
                        .frame(width: 4, height: 4)
                        .offset(y: -3 * lift)
                        .opacity(0.5 + 0.5 * lift)
                }
            }
        }
        .accessibilityHidden(true)
    }
}

private struct MockupThumbnail: View {
    let file: SessionFile
    private static let width: CGFloat = 252
    private static let height: CGFloat = 158

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let version = file.versions.last {
                PreviewContent(file: file, version: version, zoom: Self.width / 1280)
                    .frame(width: Self.width, height: Self.height)
                    .background(file.kind == .web ? Color.white : Theme.raised)
                    .clipShape(.rect(cornerRadius: 10, style: .continuous))
                    .allowsHitTesting(false)
            }
            Label(file.name, systemImage: "pin.fill")
                .font(.caption)
                .foregroundStyle(Theme.secondaryText)
                .lineLimit(1)
        }
    }
}

/// The project page sliding over the canvas, linked to the project's icon on the left.
private struct ProjectSheetOverlay: View {
    let repositoryPath: String
    let initialTab: ProjectSheetTab
    let onClose: () -> Void

    @State private var isShown = false

    var body: some View {
        let name = URL(fileURLWithPath: repositoryPath).lastPathComponent
        let style = ProjectStyle(projectName: name)

        ZStack(alignment: .topLeading) {
            Theme.canvas.opacity(isShown ? 0.94 : 0)
                .ignoresSafeArea()
                .onTapGesture(perform: onClose)

            HStack(alignment: .top, spacing: 0) {
                VStack(spacing: 10) {
                    ProjectTile(name: name, size: 96)
                        .shadow(color: style.color.opacity(0.5), radius: 18)
                    Text(name)
                        .font(Theme.rounded(17, weight: .heavy))
                }
                .frame(width: 170)
                .padding(.top, 40)
                .onTapGesture(perform: onClose)

                Path { path in
                    path.move(to: CGPoint(x: 0, y: 88))
                    path.addLine(to: CGPoint(x: 70, y: 88))
                }
                .stroke(style.color, style: StrokeStyle(lineWidth: 2.5, dash: [6, 6]))
                .frame(width: 70, height: 100)

                ProjectSheet(repositoryPath: repositoryPath, initialTab: initialTab, onClose: onClose)
                    .offset(x: isShown ? 0 : 60)
                    .opacity(isShown ? 1 : 0)
            }
            .padding(.leading, 24)
            .padding([.top, .trailing, .bottom], 28)
        }
        .onAppear {
            withAnimation(.spring(duration: 0.35, bounce: 0.12)) {
                isShown = true
            }
        }
    }
}

