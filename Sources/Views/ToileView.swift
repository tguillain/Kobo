import SwiftUI

struct ToileView: View {
    @Environment(SessionStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    @State private var openedProject: String?
    @State private var openedTab: ProjectSheetTab = .journal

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
        .navigationTitle("Kōbō")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    withAnimation(.snappy) {
                        _ = store.ideas.add(in: nil)
                    }
                } label: {
                    Label("Idée", systemImage: "plus")
                        .labelStyle(.titleAndIcon)
                }
                .help("Noter une idée sur la toile (⌘I)")
                .keyboardShortcut("i", modifiers: .command)
            }
            ToolbarItem(placement: .primaryAction) {
                Button {
                    chooseFolderForNewSession()
                } label: {
                    Label("Nouvelle session", systemImage: "plus")
                }
                .help("Lancer une session Claude dans un dossier")
            }
            if !store.pinnedPreviews.isEmpty {
                ToolbarItem(placement: .primaryAction) {
                    Toggle(isOn: $store.showPinnedPreviews) {
                        Label("Maquettes visibles", systemImage: "photo.on.rectangle")
                    }
                    .toggleStyle(.button)
                    .help("Afficher les maquettes posées sur les cartes")
                }
            }
            ToolbarItem(placement: .primaryAction) {
                Toggle(isOn: $store.showClaudeDesktopSessions) {
                    Label("Sessions Claude Desktop", systemImage: "macwindow")
                }
                .toggleStyle(.button)
                .help("Afficher aussi les sessions lancées depuis Claude Desktop")
            }
        }
    }
}

extension ToileView {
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
        openWindow(value: store.newSession(in: url.path))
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

                ZStack(alignment: .topLeading) {
                    if !store.ideas.pending(in: nil).isEmpty {
                        let position = layout.position(of: ToileLayout.looseIdeasKey, among: keys)
                        LooseIdeasColumn(onMove: { moveGroup(ToileLayout.looseIdeasKey, by: $0, ended: $1) })
                            .offset(x: position.x, y: position.y)
                    }
                    ForEach(store.projects) { project in
                        let position = layout.position(of: project.path, among: keys)
                        ProjectColumn(
                            project: project,
                            onOpen: { onOpenProject(project.path) },
                            onMove: { moveGroup(project.path, by: $0, ended: $1) }
                        )
                        .offset(x: position.x, y: position.y)
                    }
                }
                .scaleEffect(layout.scale, anchor: .topLeading)
                .offset(layout.offset)

                CanvasInput(
                    onPan: { delta in
                        layout.offset.width += delta.width
                        layout.offset.height += delta.height
                    },
                    onZoom: { factor, point in
                        zoom(by: factor, around: point)
                    },
                    isEnabled: isInputEnabled
                )

                zoomControl
                    .padding(20)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .clipped()
            .onAppear { viewportSize = proxy.size }
            .onChange(of: proxy.size) { viewportSize = proxy.size }
        }
        .onAppear { layout.placeNewGroups(keys) }
        .onChange(of: keys) { layout.placeNewGroups(keys) }
    }

    private var panGesture: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                let start = panStart ?? store.layout.offset
                panStart = start
                store.layout.offset = CGSize(width: start.width + value.translation.width, height: start.height + value.translation.height)
                NSCursor.closedHand.set()
            }
            .onEnded { _ in
                panStart = nil
                NSCursor.arrow.set()
            }
    }

    /// Moves a whole group by a drag on its header; the translation is in screen points, so it is divided by the zoom.
    private func moveGroup(_ key: String, by translation: CGSize, ended: Bool) {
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
        layout.offset = CGSize(
            width: point.x - (point.x - layout.offset.width) * ratio,
            height: point.y - (point.y - layout.offset.height) * ratio
        )
        layout.scale = newScale
    }

    private var zoomControl: some View {
        let center = CGPoint(x: viewportSize.width / 2, y: viewportSize.height / 2)
        return HStack(spacing: 4) {
            Button {
                withAnimation(.snappy) { zoom(by: 1 / 1.25, around: center) }
            } label: {
                Image(systemName: "minus")
                    .frame(width: 26, height: 26)
            }
            .help("Dézoomer")
            Button {
                withAnimation(.snappy) {
                    zoom(by: 1 / store.layout.scale, around: center)
                }
            } label: {
                Text("\(Int((store.layout.scale * 100).rounded())) %")
                    .monospacedDigit()
                    .frame(minWidth: 48)
            }
            .help("Revenir à 100 %")
            Button {
                withAnimation(.snappy) { zoom(by: 1.25, around: center) }
            } label: {
                Image(systemName: "plus")
                    .frame(width: 26, height: 26)
            }
            .help("Zoomer")
        }
        .buttonStyle(.plain)
        .font(.system(size: 13, weight: .semibold))
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(Theme.card, in: .rect(cornerRadius: 14, style: .continuous))
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(Color.white.opacity(0.06))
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
    private static let collapsedSleepingCount = 3
    private static let indent: CGFloat = 0
    private var space: String { "group-\(project.path)" }

    var body: some View {
        let style = ProjectStyle(projectName: project.name)
        let active = project.sessions.filter { store.state(of: $0) != .sleeping }
        let sleeping = project.sessions.filter { store.state(of: $0) == .sleeping }
        let visibleSleeping = showsAllSleeping ? sleeping : Array(sleeping.prefix(Self.collapsedSleepingCount))
        let ideas = store.ideas.pending(in: project.path)

        VStack(alignment: .leading, spacing: 18) {
            header(style: style)
                .padding(.bottom, 26)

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
        .frame(width: 300, alignment: .leading)
        .coordinateSpace(.named(space))
        .backgroundPreferenceValue(HangingFrames.self) { frames in
            links(to: frames, color: style.color)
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
                openWindow(value: store.newSession(in: project.path))
            }
        }
    }

    private func header(style: ProjectStyle) -> some View {
        HStack(spacing: 12) {
            HStack(spacing: 12) {
                ProjectTile(name: project.name, size: 48)
                Text(project.name)
                    .font(Theme.rounded(20, weight: .heavy))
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
                openWindow(value: store.newSession(in: project.path))
            } label: {
                Image(systemName: "plus")
                    .font(.system(size: 12, weight: .bold))
                    .frame(width: 26, height: 26)
                    .background(Theme.raised, in: .circle)
            }
            .buttonStyle(.plain)
            .help("Nouvelle session dans \(project.name)")
        }
    }

    /// Dotted lines from the icon: straight down to the first card, curving along the left to the others.
    private func links(to frames: [String: CGRect], color: Color) -> some View {
        let margin: CGFloat = 60
        let origin = CGPoint(x: 24 + margin, y: 52 + margin)
        let sorted = frames.values.map { $0.offsetBy(dx: margin, dy: margin) }.sorted { $0.minY < $1.minY }
        return Canvas { context, _ in
            for (index, frame) in sorted.enumerated() {
                var path = Path()
                path.move(to: origin)
                if index == 0 {
                    path.addLine(to: CGPoint(x: origin.x, y: frame.minY))
                } else {
                    let end = CGPoint(x: frame.minX + 2, y: frame.minY + 22)
                    let bulge = min(56, 30 + CGFloat(index) * 6)
                    path.addCurve(
                        to: end,
                        control1: CGPoint(x: origin.x - bulge, y: origin.y + (end.y - origin.y) * 0.3),
                        control2: CGPoint(x: end.x - bulge, y: end.y - (end.y - origin.y) * 0.25)
                    )
                }
                context.stroke(path, with: .color(color.opacity(index == 0 ? 0.9 : 0.55)), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [4, 6]))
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

    @State private var isHovered = false

    var body: some View {
        let state = store.state(of: session)
        let style = ProjectStyle(projectName: session.projectName)

        Button {
            openWindow(value: session.id)
        } label: {
            VStack(alignment: .leading, spacing: 12) {
            HStack(alignment: .top, spacing: 12) {
                CompanionView(state: state, color: style.color, size: 44)
                    .padding(.top, 2)
                VStack(alignment: .leading, spacing: 5) {
                    if store.ideas.idea(forSession: session.id) != nil {
                        Text("ÉTAIT UNE IDÉE")
                            .font(.system(size: 10, weight: .heavy))
                            .foregroundStyle(Color(hex: 0xE8C84A))
                    }
                    Text(session.title)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                    Text(subtitle(for: state))
                        .font(.caption)
                        .foregroundStyle(state == .sleeping ? Theme.secondaryText : style.color.mix(with: .white, by: 0.45))
                        .lineLimit(2)
                        .multilineTextAlignment(.leading)
                }
                Spacer(minLength: 0)
            }
            if let mockup = pinnedMockup {
                MockupThumbnail(file: mockup)
            }
            }
            .padding(14)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(background(for: state, color: style.color), in: .rect(cornerRadius: 18, style: .continuous))
            .overlay {
                if state == .waiting {
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .strokeBorder(style.color, lineWidth: 2)
                }
            }
            .contentShape(.rect(cornerRadius: 18))
            .offset(y: isHovered ? -2 : 0)
        }
        .buttonStyle(.plain)
        .onHover { hovering in
            withAnimation(.snappy(duration: 0.18)) {
                isHovered = hovering
            }
        }
        .accessibilityLabel("\(session.title), \(subtitle(for: state))")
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
        case .waiting: color.mix(with: Theme.card, by: 0.82)
        case .working: color.mix(with: Theme.card, by: 0.9)
        case .sleeping: Theme.card
        }
    }

    private func subtitle(for state: SessionState) -> String {
        let when = session.lastActivity.formatted(.relative(presentation: .named).locale(Locale(identifier: "fr_FR")))
        switch state {
        case .waiting:
            return session.lastAssistantText ?? "T'attend · \(when)"
        case .working:
            if let tool = session.lastTool {
                return [tool.name, tool.detail].compactMap { $0 }.joined(separator: " · ")
            }
            return "Travaille…"
        case .sleeping:
            return "Terminée · \(when)"
        }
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
