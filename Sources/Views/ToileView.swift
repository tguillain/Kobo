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
        .ignoresSafeArea()
    }
}

/// The floating bar at the top of the canvas, as in the mockup: one filled action and its lighter neighbours.
private struct ToileToolbar: View {
    let onNewSession: () -> Void
    let onNewIdea: () -> Void

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onNewSession) {
                Text("+ Session")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Theme.canvas)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Color(hex: 0xECECEC), in: .capsule)
            }
            .help("Lancer une session Claude dans un dossier")
            Button(action: onNewIdea) {
                Text("+ Idée")
                    .font(.system(size: 12))
                    .foregroundStyle(Color(hex: 0xC7C7CC))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .contentShape(.capsule)
            }
            .help("Noter une idée sur la toile (⌘I)")
            .keyboardShortcut("i", modifiers: .command)
        }
        .buttonStyle(.plain)
        .padding(5)
        .background(Theme.floating, in: .capsule)
        .shadow(color: .black.opacity(0.4), radius: 10, y: 6)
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

                ZStack(alignment: .topLeading) {
                    if !store.ideas.pending(in: nil).isEmpty {
                        let position = layout.position(of: ToileLayout.looseIdeasKey, among: keys)
                        LooseIdeasColumn(onMove: { moveGroup(ToileLayout.looseIdeasKey, by: $0, ended: $1) })
                            .measuredSize(ToileLayout.looseIdeasKey)
                            .offset(x: position.x, y: position.y)
                    }
                    ForEach(store.projects) { project in
                        let position = layout.position(of: project.path, among: keys)
                        ProjectColumn(
                            project: project,
                            onOpen: { onOpenProject(project.path) },
                            onMove: { moveGroup(project.path, by: $0, ended: $1) }
                        )
                        .measuredSize(project.path)
                        .offset(x: position.x, y: position.y)
                    }
                }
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

        VStack(alignment: .leading, spacing: 40) {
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
        .frame(width: 320, alignment: .leading)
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
                ProjectTile(name: project.name, size: 44)
                Text(project.name)
                    .font(Theme.rounded(18, weight: .heavy))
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

    @State private var isHovered = false

    var body: some View {
        let state = store.state(of: session)
        let style = ProjectStyle(projectName: session.projectName)
        let isAwake = state != .sleeping

        Button {
            openWindow(value: session.id)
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
                        details(state: state, color: style.color)
                    }
                    Spacer(minLength: 0)
                }
                if let mockup = pinnedMockup {
                    MockupThumbnail(file: mockup)
                }
            }
            .padding(isAwake ? 16 : 14)
            .frame(width: isAwake ? 320 : 280, alignment: .leading)
            .background(background(for: state, color: style.color), in: .rect(cornerRadius: 20, style: .continuous))
            .overlay {
                if state == .waiting {
                    RoundedRectangle(cornerRadius: 20, style: .continuous)
                        .strokeBorder(style.color, lineWidth: 2)
                }
            }
            .shadow(color: state == .waiting ? style.color.opacity(0.25) : .clear, radius: 20, y: 14)
            .contentShape(.rect(cornerRadius: 20))
            .offset(y: isHovered ? -3 : 0)
        }
        .buttonStyle(.plain)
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
        case .waiting:
            if let question {
                Text(question)
                    .font(.system(size: 12, weight: .bold))
                    .foregroundStyle(Color(hex: 0x18181A))
                    .lineLimit(3)
                    .multilineTextAlignment(.leading)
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
            Text("Fait sa sieste · \(Self.when(session.lastActivity))")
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
