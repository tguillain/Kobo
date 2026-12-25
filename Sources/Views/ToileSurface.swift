import SwiftUI

/// The canvas as a free surface: projects sit where they were put, with their sessions under them,
/// and the view moves with two fingers or a drag on the background, and zooms with a pinch or ⌘-scroll.
struct ToileSurface: View {
    @Environment(SessionStore.self) private var store
    /// The part of the window, from its left edge, where the canvas is in use: a project page may cover the rest.
    let freeWidth: CGFloat
    let onOpenProject: (String) -> Void
    let onBackgroundClick: () -> Void

    @State private var panStart: CGSize?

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
                    .onTapGesture(perform: onBackgroundClick)
                    .gesture(panGesture)

                GroupsLayer(keys: keys, onOpenProject: onOpenProject)
                    .equatable()
                    .scaleEffect(layout.scale, anchor: .topLeading)
                    .offset(layout.offset)

                CanvasInput(onPan: layout.pan, onZoom: { layout.zoom(by: $0, around: $1) })
                    .frame(width: min(freeWidth, proxy.size.width))
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .clipped()
            // Over the window, not in the stack: a project taller than the window makes the stack as tall as itself.
            .overlay(alignment: .bottomLeading) {
                ZoomControl(scale: layout.scale, onZoom: { layout.zoom(by: $0) })
                    .padding(20)
            }
            .onChange(of: freeWidth, initial: true) { layout.freeWidth = freeWidth }
            .onAppear { layout.setViewport(proxy.size) }
            .onChange(of: proxy.size) { layout.setViewport(proxy.size) }
        }
        .onAppear {
            layout.placeNewGroups(keys)
            if layout.needsNewTidying {
                tidyOnceMeasured()
            }
        }
        .onChange(of: keys) { layout.placeNewGroups(keys) }
        .onChange(of: layout.pendingArrangement) {
            if layout.pendingArrangement != nil {
                placeTidy()
            }
        }
    }

    private var panGesture: some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                let start = panStart ?? store.layout.offset
                panStart = start
                store.layout.look(at: CGSize(width: start.width + value.translation.width, height: start.height + value.translation.height))
                NSCursor.closedHand.set()
            }
            .onEnded { _ in
                panStart = nil
                NSCursor.arrow.set()
            }
    }

    private func placeTidy() {
        guard let arrangement = store.layout.arrangement else {
            return
        }
        withAnimation(.spring(duration: 0.5, bounce: 0.1)) {
            store.layout.placeTidy(order(by: arrangement))
        }
    }

    /// At launch the groups have no size yet; they get one with the first drawing.
    private func tidyOnceMeasured() {
        Task {
            try? await Task.sleep(for: .milliseconds(200))
            placeTidy()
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
}

/// The projects and loose ideas at their places. It reads neither the zoom nor the scroll position, and compares
/// equal while the groups are the same, so moving or zooming the canvas doesn't redraw every card at each step.
private struct GroupsLayer: @MainActor View, @MainActor Equatable {
    @Environment(SessionStore.self) private var store
    let keys: [String]
    let onOpenProject: (String) -> Void

    nonisolated static let space = "toile"

    static func == (lhs: GroupsLayer, rhs: GroupsLayer) -> Bool {
        lhs.keys == rhs.keys
    }

    var body: some View {
        let layout = store.layout
        ZStack(alignment: .topLeading) {
            if !store.ideas.pending(in: nil).isEmpty {
                LooseIdeasColumn()
                    .placed(ToileLayout.looseIdeasKey, at: layout.position(of: ToileLayout.looseIdeasKey, among: keys), in: layout)
            }
            ForEach(store.projects) { project in
                ProjectColumn(project: project, onOpen: { onOpenProject(project.path) })
                    .placed(project.path, at: layout.position(of: project.path, among: keys), in: layout)
            }
        }
        .coordinateSpace(.named(Self.space))
    }
}

extension View {
    /// Puts a group at its place on the canvas and tells the layout the room it takes.
    fileprivate func placed(_ key: String, at position: CGPoint, in layout: ToileLayout) -> some View {
        self
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(GroupsLayer.space)) } action: { layout.measure(group: key, $0) }
            .onDisappear { layout.measure(group: key, nil) }
            .offset(x: position.x, y: position.y)
    }

    /// Tells where a part of a card is on the canvas, which neither the zoom nor the scroll position changes.
    func onCanvasFrame(_ action: @escaping (CGRect) -> Void) -> some View {
        onGeometryChange(for: CGRect.self) { $0.frame(in: .named(GroupsLayer.space)) } action: { action($0) }
    }

    /// Tells the layout where a session's card is, so it can be found again when it is out of view.
    func measuredCard(_ sessionID: String, in layout: ToileLayout) -> some View {
        self
            .onGeometryChange(for: CGRect.self) { $0.frame(in: .named(GroupsLayer.space)) } action: { layout.measure(card: sessionID, $0) }
            .onDisappear { layout.measure(card: sessionID, nil) }
    }
}

extension View {
    /// Keeps what is being written in view: a new note may be placed out of it, and grows with its text.
    func keptInView(_ isActive: Bool, in layout: ToileLayout) -> some View {
        self
            .onGeometryChange(for: CGRect?.self) { isActive ? $0.frame(in: .named(GroupsLayer.space)) : nil } action: { frame in
                if let frame {
                    withAnimation(.snappy) { layout.reveal(frame) }
                }
            }
    }
}

/// Dragging a group by its title moves it. The translation is in screen points, so it is divided by the zoom.
struct GroupMover: ViewModifier {
    @Environment(SessionStore.self) private var store
    let key: String
    @State private var start: CGPoint?

    func body(content: Content) -> some View {
        content.gesture(
            DragGesture(minimumDistance: 3, coordinateSpace: .global)
                .onChanged(move)
                .onEnded { value in
                    move(value)
                    start = nil
                }
        )
    }

    private func move(_ value: DragGesture.Value) {
        let layout = store.layout
        guard let origin = start ?? layout.positions[key] else {
            return
        }
        start = origin
        layout.move(key, to: CGPoint(x: origin.x + value.translation.width / layout.scale, y: origin.y + value.translation.height / layout.scale))
    }
}

/// Minus, the zoom and plus, on every surface that zooms. A click on the zoom goes back to 100 %, or shows everything
/// where the surface knows how to.
struct ZoomControl: View {
    let scale: CGFloat
    var resetTitle = "Revenir à 100 %"
    var onReset: (() -> Void)? = nil
    let onZoom: (CGFloat) -> Void

    var body: some View {
        let percent = "\(Int((scale * 100).rounded())) %"

        HStack(spacing: 0) {
            IconButton(title: "Dézoomer", symbol: "minus") {
                withAnimation(.snappy) { onZoom(1 / 1.25) }
            }
            Button {
                withAnimation(.snappy) {
                    if let onReset {
                        onReset()
                    } else {
                        onZoom(1 / scale)
                    }
                }
            } label: {
                Text(percent)
                    .font(.system(size: 13, weight: .medium))
                    .monospacedDigit()
                    .frame(width: 48, height: Theme.buttonHeight)
                    .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel(resetTitle)
            .accessibilityValue(percent)
            .help(resetTitle)
            IconButton(title: "Zoomer", symbol: "plus") {
                withAnimation(.snappy) { onZoom(1.25) }
            }
        }
        .padding(.horizontal, 4)
        .frame(height: 44)
        .glassBar(in: .capsule)
    }
}
