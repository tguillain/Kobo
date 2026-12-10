import SwiftUI

/// A project's workflow editor, after the K-Workflow mockup: the blocks on the left, the graph in the
/// middle, and the local AI on the right proposing changes to accept or refuse.
struct WorkflowWindow: View {
    @Environment(SessionStore.self) private var store
    @State private var document: WorkflowDocument
    @State private var selection: UUID?
    @State private var proposal: WorkflowProposal?
    @State private var pendingTemplate: WorkflowTemplate?
    @State private var isLaunching = false

    init(reference: WorkflowReference) {
        _document = State(initialValue: WorkflowDocument(repositoryPath: reference.repositoryPath))
    }

    private var projectName: String {
        URL(fileURLWithPath: document.repositoryPath).lastPathComponent
    }

    private var run: WorkflowRun? {
        store.latestRun(in: document.repositoryPath)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider().overlay(Theme.raised)
            HStack(spacing: 0) {
                palette
                Divider().overlay(Theme.raised)
                ZStack {
                    if let workflow = proposal?.result ?? document.workflow {
                        WorkflowCanvas(
                            document: document,
                            workflow: workflow,
                            added: proposal?.added ?? [],
                            changed: proposal?.changed ?? [],
                            isPreview: proposal != nil,
                            run: run,
                            selection: $selection
                        )
                    } else {
                        WorkflowEmptyState(onPick: start)
                    }
                    if let run, proposal == nil {
                        WorkflowRunBar(run: run)
                            .frame(maxHeight: .infinity, alignment: .bottom)
                            .padding(.bottom, 20)
                    }
                    if let error = document.loadError {
                        Text(error)
                            .font(.callout)
                            .padding(12)
                            .background(Theme.raised, in: .rect(cornerRadius: 12))
                            .frame(maxHeight: .infinity, alignment: .top)
                            .padding(.top, 20)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                Divider().overlay(Theme.raised)
                WorkflowAIPanel(document: document, proposal: $proposal)
                    .frame(width: 360)
            }
        }
        .background(Theme.canvas)
        .ignoresSafeArea()
        .navigationTitle("Workflow · \(projectName)")
        .confirmationDialog(
            "Remplacer le workflow par « \(pendingTemplate?.title ?? "") » ?",
            isPresented: Binding(get: { pendingTemplate != nil }, set: { if !$0 { pendingTemplate = nil } }),
            titleVisibility: .visible
        ) {
            Button("Remplacer") {
                if let pendingTemplate {
                    start(pendingTemplate)
                }
            }
            Button("Annuler", role: .cancel) {}
        } message: {
            Text("Tu pourras revenir en arrière avec ⌘Z.")
        }
        .background {
            Button("Annuler") { undo() }
                .keyboardShortcut("z", modifiers: .command)
                .hidden()
        }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 10) {
            VStack(alignment: .leading, spacing: 1) {
                if document.workflow != nil {
                    TextField("Nom du workflow", text: Binding(
                        get: { document.workflow?.name ?? "" },
                        set: { name in document.update(undoable: false) { $0.name = name } }
                    ))
                    .textFieldStyle(.plain)
                    .font(Theme.rounded(17, weight: .heavy))
                    .frame(maxWidth: 340)
                    .background(NoInitialFocus())
                } else {
                    Text("Workflow")
                        .font(Theme.rounded(17, weight: .heavy))
                }
                Text("\(projectName) · workflow.json")
                    .font(.system(size: 11))
                    .foregroundStyle(Theme.secondaryText)
            }
            Spacer()
            if let workflow = document.workflow, workflow.blocks.contains(where: { $0.kind != .trigger }) {
                Button("Lancer", systemImage: "play.fill") {
                    isLaunching = true
                }
                .help(run?.isActive == true ? "Le workflow tourne déjà" : "Faire tourner le workflow sur une demande")
                .disabled(proposal != nil || run?.isActive == true)
                .popover(isPresented: $isLaunching, arrowEdge: .bottom) {
                    WorkflowLaunchForm(workflow: workflow) { request in
                        isLaunching = false
                        selection = nil
                        store.startRun(of: workflow, request: request, in: document.repositoryPath)
                    } onCancel: {
                        isLaunching = false
                    }
                }
            }
            if document.workflow != nil {
                Button("Ranger", systemImage: "square.grid.2x2") {
                    document.update { $0.arrange() }
                }
                .help("Remettre les blocs en rangées, dans l'ordre où ils s'enchaînent")
                .disabled(proposal != nil)
            }
            Button("Annuler", systemImage: "arrow.uturn.backward") {
                undo()
            }
            .labelStyle(.iconOnly)
            .help("Annuler (⌘Z)")
            .disabled(!document.canUndo || proposal != nil)
        }
        .buttonStyle(HeaderButtonStyle())
        .padding(.leading, 86)
        .padding(.trailing, 18)
        .frame(height: 60)
        .background(WindowDragArea())
    }

    // MARK: Palette

    private var palette: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 8) {
                Text("BLOCS · glisse-les")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.secondaryText)
                    .padding(.bottom, 4)
                ForEach(WorkflowBlockKind.allCases) { kind in
                    Button {
                        add(kind)
                    } label: {
                        HStack(spacing: 10) {
                            WorkflowKindTile(kind: kind, size: 22)
                            Text(kind.title)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 10)
                        .padding(.vertical, 9)
                        .background(Theme.card, in: .rect(cornerRadius: 12, style: .continuous))
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .draggable(kind.rawValue)
                    .help("Glisse sur le graphe, ou clique pour l'ajouter à la fin")
                    .disabled(proposal != nil)
                }
                Text("MODÈLES")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.secondaryText)
                    .padding(.top, 14)
                    .padding(.bottom, 4)
                ForEach(WorkflowTemplate.allCases) { template in
                    Button(template.title) {
                        if document.workflow?.blocks.isEmpty == false {
                            pendingTemplate = template
                        } else {
                            start(template)
                        }
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Color(hex: 0xC7C7CC))
                    .padding(.horizontal, 4)
                    .padding(.vertical, 6)
                    .disabled(proposal != nil)
                }
            }
            .font(.system(size: 13))
            .padding(.horizontal, 14)
            .padding(.vertical, 16)
        }
        .frame(width: 200)
    }

    // MARK: Actions

    private func start(_ template: WorkflowTemplate?) {
        let workflow = template?.make() ?? {
            var empty = Workflow(name: "Mon workflow")
            empty.blocks = [WorkflowBlock(kind: .trigger, title: "Quand…", detail: "Ce qui lance le workflow", x: 40, y: 60)]
            return empty
        }()
        selection = nil
        document.replace(with: workflow)
    }

    private func add(_ kind: WorkflowBlockKind) {
        guard document.workflow != nil else {
            start(nil)
            return
        }
        let block = WorkflowBlock(kind: kind, title: kind.defaultTitle, detail: "")
        document.update { workflow in
            if let last = workflow.orderedBlocks.last {
                workflow.insert(block, after: last.id)
            } else {
                workflow.blocks.append(block)
            }
        }
        selection = block.id
    }

    private func undo() {
        guard proposal == nil else {
            return
        }
        selection = nil
        document.undo()
    }
}

// MARK: Empty state

private struct WorkflowEmptyState: View {
    let onPick: (WorkflowTemplate?) -> Void

    var body: some View {
        ZStack {
            SurfaceDots(offset: .zero, scale: 1)
            VStack(alignment: .leading, spacing: 14) {
                Text("Pas encore de workflow")
                    .font(Theme.rounded(22, weight: .heavy))
                Text("Un workflow décrit comment une idée devient du code livré : les étapes de Claude, ce que vérifie Kōbō, et quand il attend ton feu vert. Pars d'un modèle, tu l'ajusteras ensuite.")
                    .foregroundStyle(Theme.secondaryText)
                    .fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 8) {
                    ForEach(WorkflowTemplate.allCases) { template in
                        Button {
                            onPick(template)
                        } label: {
                            HStack {
                                Text(template.title)
                                    .fontWeight(.semibold)
                                Spacer()
                                Text("\(template.make().blocks.count) blocs")
                                    .foregroundStyle(Theme.secondaryText)
                                Image(systemName: "chevron.right")
                                    .foregroundStyle(Theme.secondaryText)
                            }
                            .padding(.horizontal, 14)
                            .padding(.vertical, 11)
                            .background(Theme.card, in: .rect(cornerRadius: 12, style: .continuous))
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                    }
                    Button("Partir de zéro") {
                        onPick(nil)
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(Theme.secondaryText)
                    .padding(.top, 4)
                }
            }
            .font(.system(size: 13))
            .frame(width: 420)
            .padding(24)
            .background(Theme.floating, in: .rect(cornerRadius: 20, style: .continuous))
        }
    }
}

// MARK: Canvas

private struct WorkflowCanvas: View {
    let document: WorkflowDocument
    let workflow: Workflow
    let added: Set<UUID>
    let changed: Set<UUID>
    let isPreview: Bool
    let run: WorkflowRun?
    @Binding var selection: UUID?

    @State private var offset = CGSize(width: 10, height: 0)
    @State private var scale: CGFloat = 1
    @State private var panStart: CGSize?
    @State private var dragStart: CGPoint?
    @State private var linkDraft: (from: UUID, to: CGPoint)?
    @State private var hovered: UUID?
    @State private var hasMoved = false

    private var contentSize: CGSize {
        let maxX = workflow.blocks.map { $0.frame.maxX }.max() ?? 0
        let maxY = workflow.blocks.map { $0.frame.maxY }.max() ?? 0
        return CGSize(width: max(1600, maxX + 600), height: max(1200, maxY + 500))
    }

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .topLeading) {
                SurfaceDots(offset: offset, scale: scale)
                    .gesture(panGesture(viewport: geometry.size))
                    .onTapGesture { selection = nil }
                graph
                    .scaleEffect(scale, anchor: .topLeading)
                    .offset(offset)
                CanvasInput(
                    onPan: { delta in
                        hasMoved = true
                        offset = clamped(CGSize(width: offset.width + delta.width, height: offset.height + delta.height), viewport: geometry.size)
                    },
                    onZoom: { factor, point in zoom(by: factor, around: point, viewport: geometry.size) }
                )
                zoomControls(viewport: geometry.size)
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                    .padding(20)
            }
            .clipped()
            .onChange(of: geometry.size, initial: true) { _, size in
                // The first sizes come before the window has its own; fit again until the user moves the view.
                if !hasMoved {
                    fit(viewport: size)
                }
            }
            .dropDestination(for: String.self) { items, location in
                guard !isPreview, let kind = items.compactMap(WorkflowBlockKind.init(rawValue:)).first else {
                    return false
                }
                var block = WorkflowBlock(kind: kind, title: kind.defaultTitle, detail: "")
                block.x = (location.x - offset.width) / scale - WorkflowBlock.size.width / 2
                block.y = (location.y - offset.height) / scale - WorkflowBlock.size.height / 2
                document.update { $0.blocks.append(block) }
                selection = block.id
                return true
            }
            .onDeleteCommand {
                guard !isPreview, let id = selection else {
                    return
                }
                selection = nil
                document.update { $0.remove(id) }
            }
        }
    }

    private var graph: some View {
        ZStack(alignment: .topLeading) {
            WorkflowLinks(workflow: workflow, highlighted: added, draft: linkDraft.map { draft in
                (workflow.block(draft.from).map { CGPoint(x: $0.frame.maxX, y: $0.frame.midY) } ?? .zero, draft.to)
            })
            ForEach(workflow.blocks) { block in
                blockView(block)
                    .offset(x: block.x, y: block.y)
            }
        }
        .frame(width: contentSize.width, height: contentSize.height, alignment: .topLeading)
        .coordinateSpace(.named("workflow"))
    }

    private func blockView(_ block: WorkflowBlock) -> some View {
        let isSelected = selection == block.id && !isPreview
        return WorkflowBlockCard(
            block: block,
            state: added.contains(block.id) ? .added : changed.contains(block.id) ? .changed : .normal,
            isSelected: isSelected,
            runState: isPreview ? nil : run?.state(of: block.id)
        )
        .overlay(alignment: .trailing) {
            if !isPreview, hovered == block.id || isSelected || linkDraft?.from == block.id {
                Circle()
                    .fill(Color(hex: 0xECECEC))
                    .frame(width: 12, height: 12)
                    .overlay(Circle().strokeBorder(Theme.canvas, lineWidth: 2))
                    .offset(x: 6)
                    .gesture(linkGesture(from: block.id))
                    .help("Tire pour relier à un autre bloc")
            }
        }
        .onHover { inside in
            if inside {
                hovered = block.id
            } else if hovered == block.id {
                hovered = nil
            }
        }
        .onTapGesture {
            if !isPreview {
                selection = block.id
            }
        }
        .gesture(moveGesture(block))
        .popover(isPresented: Binding(
            get: { isSelected },
            set: { if !$0, selection == block.id { selection = nil } }
        ), arrowEdge: .bottom) {
            WorkflowBlockInspector(document: document, blockID: block.id, output: run?.outputs[block.id]) {
                selection = nil
            }
        }
    }

    // MARK: Gestures

    private func moveGesture(_ block: WorkflowBlock) -> some Gesture {
        DragGesture(minimumDistance: 3, coordinateSpace: .named("workflow"))
            .onChanged { value in
                guard !isPreview else {
                    return
                }
                if dragStart == nil {
                    dragStart = block.origin
                    document.recordUndo()
                }
                guard let start = dragStart else {
                    return
                }
                let point = CGPoint(
                    x: ((start.x + value.translation.width) / 10).rounded() * 10,
                    y: ((start.y + value.translation.height) / 10).rounded() * 10
                )
                document.update(undoable: false) { workflow in
                    if let index = workflow.blocks.firstIndex(where: { $0.id == block.id }) {
                        workflow.blocks[index].origin = point
                    }
                }
            }
            .onEnded { _ in
                dragStart = nil
            }
    }

    private func linkGesture(from id: UUID) -> some Gesture {
        DragGesture(minimumDistance: 2, coordinateSpace: .named("workflow"))
            .onChanged { value in
                linkDraft = (id, value.location)
            }
            .onEnded { value in
                linkDraft = nil
                guard let target = workflow.blocks.first(where: { $0.frame.insetBy(dx: -8, dy: -8).contains(value.location) && $0.id != id }) else {
                    return
                }
                document.update { workflow in
                    if !workflow.links.contains(where: { $0.from == id && $0.to == target.id }) {
                        workflow.links.append(WorkflowLink(from: id, to: target.id))
                    }
                }
            }
    }

    private func panGesture(viewport: CGSize) -> some Gesture {
        DragGesture(minimumDistance: 2)
            .onChanged { value in
                if panStart == nil {
                    hasMoved = true
                    panStart = offset
                }
                guard let start = panStart else {
                    return
                }
                offset = clamped(CGSize(width: start.width + value.translation.width, height: start.height + value.translation.height), viewport: viewport)
            }
            .onEnded { _ in
                panStart = nil
            }
    }

    // MARK: Zoom

    private func zoomControls(viewport: CGSize) -> some View {
        HStack(spacing: 4) {
            Button {
                zoom(by: 1 / 1.2, around: CGPoint(x: viewport.width / 2, y: viewport.height / 2), viewport: viewport)
            } label: {
                Image(systemName: "minus").frame(width: 32, height: 32)
            }
            .help("Dézoomer")
            Text("\(Int((scale * 100).rounded())) %")
                .font(.system(size: 12))
                .foregroundStyle(Color(hex: 0xC7C7CC))
                .frame(minWidth: 44)
            Button {
                zoom(by: 1.2, around: CGPoint(x: viewport.width / 2, y: viewport.height / 2), viewport: viewport)
            } label: {
                Image(systemName: "plus").frame(width: 32, height: 32)
            }
            .help("Zoomer")
        }
        .buttonStyle(.plain)
        .padding(4)
        .background(Theme.floating, in: .rect(cornerRadius: 12, style: .continuous))
    }

    private func zoom(by factor: CGFloat, around point: CGPoint, viewport: CGSize) {
        hasMoved = true
        let newScale = min(2, max(0.35, scale * factor))
        let ratio = newScale / scale
        let newOffset = CGSize(
            width: point.x - (point.x - offset.width) * ratio,
            height: point.y - (point.y - offset.height) * ratio
        )
        scale = newScale
        offset = clamped(newOffset, viewport: viewport)
    }

    /// Shows the whole graph, at most at full size.
    private func fit(viewport: CGSize) {
        let bounds = workflow.blocks.map(\.frame).reduce(CGRect.null) { $0.union($1) }
        guard !bounds.isNull, viewport.width > 0 else {
            return
        }
        let room = CGSize(width: viewport.width - 80, height: viewport.height - 140)
        scale = min(1, max(0.35, min(room.width / bounds.width, room.height / (bounds.height + 80))))
        offset = CGSize(
            width: (viewport.width - bounds.width * scale) / 2 - bounds.minX * scale,
            height: 50 - bounds.minY * scale
        )
    }

    private func clamped(_ offset: CGSize, viewport: CGSize) -> CGSize {
        let bounds = workflow.blocks.map(\.frame).reduce(CGRect.null) { $0.union($1) }
        return SurfaceLimits.clamp(offset, content: bounds, scale: scale, viewport: viewport)
    }
}

// MARK: Links

private struct WorkflowLinks: View {
    let workflow: Workflow
    let highlighted: Set<UUID>
    let draft: (from: CGPoint, to: CGPoint)?

    var body: some View {
        Canvas { context, _ in
            for link in workflow.links {
                guard let from = workflow.block(link.from), let to = workflow.block(link.to) else {
                    continue
                }
                let isNew = highlighted.contains(link.from) || highlighted.contains(link.to)
                let isOff = from.isDisabled || to.isDisabled
                if link.onFailure {
                    let start = CGPoint(x: from.frame.midX, y: from.frame.maxY)
                    let end = CGPoint(x: to.frame.midX, y: to.frame.maxY)
                    let depth = max(60, abs(end.x - start.x) * 0.35)
                    var path = Path()
                    path.move(to: start)
                    path.addCurve(to: end, control1: CGPoint(x: start.x, y: start.y + depth), control2: CGPoint(x: end.x, y: end.y + depth))
                    context.stroke(path, with: .color(Color(hex: 0xFF8A80)), style: StrokeStyle(lineWidth: 2, dash: [4, 6]))
                    arrowHead(context: context, at: end, pointing: CGPoint(x: 0, y: -1), color: Color(hex: 0xFF8A80))
                    let label = Text("échec → recommencer · \(link.retries) essais max")
                        .font(.system(size: 11))
                        .foregroundStyle(Color(hex: 0xFF8A80))
                    let middle = CGPoint(x: (start.x + end.x) / 2, y: max(start.y, end.y) + depth * 0.75 + 8)
                    let resolved = context.resolve(label)
                    let size = resolved.measure(in: CGSize(width: 400, height: 40))
                    context.fill(Path(roundedRect: CGRect(x: middle.x - size.width / 2 - 6, y: middle.y - size.height / 2 - 2, width: size.width + 12, height: size.height + 4), cornerRadius: 6), with: .color(Theme.canvas))
                    context.draw(resolved, at: middle)
                    continue
                }
                let (start, end, direction) = anchors(from: from.frame, to: to.frame)
                let path = curve(from: start, to: end, direction: direction)
                let color = isNew ? Color(hex: 0x7FD18B) : Color(hex: 0x4A4A50)
                context.stroke(path, with: .color(color.opacity(isOff ? 0.5 : 1)), style: StrokeStyle(lineWidth: 2, dash: isNew || isOff ? [5, 5] : []))
                arrowHead(context: context, at: end, pointing: direction, color: color)
            }
            if let draft {
                var path = Path()
                path.move(to: draft.from)
                path.addLine(to: draft.to)
                context.stroke(path, with: .color(.white.opacity(0.6)), style: StrokeStyle(lineWidth: 2, dash: [5, 5]))
            }
        }
        .allowsHitTesting(false)
    }

    /// Where an arrow leaves and enters two blocks: their facing sides, sideways or up and down.
    private func anchors(from: CGRect, to: CGRect) -> (CGPoint, CGPoint, CGPoint) {
        let dx = to.midX - from.midX
        let dy = to.midY - from.midY
        if abs(dy) > abs(dx) * 0.6 && abs(dy) > from.height {
            return dy > 0
                ? (CGPoint(x: from.midX, y: from.maxY), CGPoint(x: to.midX, y: to.minY), CGPoint(x: 0, y: 1))
                : (CGPoint(x: from.midX, y: from.minY), CGPoint(x: to.midX, y: to.maxY), CGPoint(x: 0, y: -1))
        }
        return dx >= 0
            ? (CGPoint(x: from.maxX, y: from.midY), CGPoint(x: to.minX, y: to.midY), CGPoint(x: 1, y: 0))
            : (CGPoint(x: from.minX, y: from.midY), CGPoint(x: to.maxX, y: to.midY), CGPoint(x: -1, y: 0))
    }

    private func curve(from start: CGPoint, to end: CGPoint, direction: CGPoint) -> Path {
        let reach = max(30, (abs(end.x - start.x) * abs(direction.x) + abs(end.y - start.y) * abs(direction.y)) * 0.5)
        var path = Path()
        path.move(to: start)
        path.addCurve(
            to: end,
            control1: CGPoint(x: start.x + direction.x * reach, y: start.y + direction.y * reach),
            control2: CGPoint(x: end.x - direction.x * reach, y: end.y - direction.y * reach)
        )
        return path
    }

    private func arrowHead(context: GraphicsContext, at point: CGPoint, pointing direction: CGPoint, color: Color) {
        let size: CGFloat = 7
        let back = CGPoint(x: point.x - direction.x * size, y: point.y - direction.y * size)
        let side = CGPoint(x: -direction.y * size * 0.6, y: direction.x * size * 0.6)
        var path = Path()
        path.move(to: point)
        path.addLine(to: CGPoint(x: back.x + side.x, y: back.y + side.y))
        path.addLine(to: CGPoint(x: back.x - side.x, y: back.y - side.y))
        path.closeSubpath()
        context.fill(path, with: .color(color))
    }
}

// MARK: Block

struct WorkflowKindTile: View {
    let kind: WorkflowBlockKind
    var size: CGFloat = 24

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.3, style: .continuous)
            .fill(Color(hex: kind.color))
            .frame(width: size, height: size)
            .overlay {
                Image(systemName: kind.symbol)
                    .font(.system(size: size * 0.46, weight: .bold))
                    .foregroundStyle(.black.opacity(0.55))
            }
    }
}

private struct WorkflowBlockCard: View {
    enum State {
        case normal
        case added
        case changed
    }

    let block: WorkflowBlock
    let state: State
    let isSelected: Bool
    var runState: WorkflowRun.StepState?
    @SwiftUI.State private var glow = false

    var body: some View {
        HStack(spacing: 9) {
            if block.isDisabled {
                RoundedRectangle(cornerRadius: 7, style: .continuous)
                    .fill(Color(hex: 0x3A3A3F))
                    .frame(width: 24, height: 24)
            } else {
                WorkflowKindTile(kind: block.kind)
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(block.title)
                    .font(.system(size: 13, weight: .semibold))
                    .lineLimit(1)
                Text(subtitle)
                    .font(.system(size: 11))
                    .foregroundStyle(subtitleColor)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 12)
        .frame(width: WorkflowBlock.size.width, height: WorkflowBlock.size.height)
        .foregroundStyle(block.isDisabled ? Theme.secondaryText : Color(hex: 0xECECEC))
        .background {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(background)
        }
        .overlay {
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .strokeBorder(border, style: StrokeStyle(lineWidth: block.isDisabled ? 1 : 2, dash: block.isDisabled ? [5, 4] : []))
        }
        .shadow(color: state == .added ? Color(hex: 0x7FD18B).opacity(glow ? 0.45 : 0) : .clear, radius: 11)
        .shadow(color: (WorkflowRunBadge.border(for: runState) ?? .clear).opacity(0.4), radius: 10)
        .overlay(alignment: .topTrailing) {
            if let runState {
                WorkflowRunBadge(state: runState)
            }
        }
        .opacity(runState == .skipped ? 0.5 : 1)
        .contentShape(.rect(cornerRadius: 14))
        .onAppear {
            if state == .added {
                withAnimation(.easeInOut(duration: 0.9).repeatForever()) { glow = true }
            }
        }
    }

    private var subtitle: String {
        switch state {
        case .added: return "+ proposé par l'IA"
        case .changed: return "~ modifié par l'IA"
        case .normal:
            if block.isDisabled {
                return "désactivé"
            }
            if block.kind == .trigger, block.startMode != .manual {
                return block.startCardSummary
            }
            return block.detail.isEmpty ? block.kind.title : block.detail
        }
    }

    private var subtitleColor: Color {
        switch state {
        case .added: Color(hex: 0x7FD18B)
        case .changed: Color(hex: 0xC9C8FF)
        case .normal: Theme.secondaryText
        }
    }

    private var background: Color {
        if block.isDisabled {
            return .clear
        }
        return state == .added ? Color(hex: 0x1A2A1E) : Theme.card
    }

    private var border: Color {
        if isSelected {
            return .white.opacity(0.55)
        }
        if let running = WorkflowRunBadge.border(for: runState) {
            return running
        }
        switch state {
        case .added: return Color(hex: 0x7FD18B)
        case .changed: return Color(hex: 0xC9C8FF)
        case .normal: return block.isDisabled ? Color(hex: 0x4A4A50) : .clear
        }
    }
}

// MARK: Inspector

private struct WorkflowBlockInspector: View {
    let document: WorkflowDocument
    let blockID: UUID
    var output: String?
    let onClose: () -> Void

    private var index: Int? {
        document.workflow?.blocks.firstIndex { $0.id == blockID }
    }

    var body: some View {
        if let workflow = document.workflow, let index {
            let block = workflow.blocks[index]
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 10) {
                    WorkflowKindTile(kind: block.kind, size: 26)
                    TextField("Titre", text: binding(\.title))
                        .textFieldStyle(.plain)
                        .font(.system(size: 15, weight: .semibold))
                    Picker("Type", selection: binding(\.kind)) {
                        ForEach(WorkflowBlockKind.allCases) { kind in
                            Text(kind.title).tag(kind)
                        }
                    }
                    .labelsHidden()
                    .fixedSize()
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(block.kind.detailLabel)
                        .font(.system(size: 11, weight: .semibold))
                        .foregroundStyle(Theme.secondaryText)
                    TextField(placeholder(block.kind), text: binding(\.detail), axis: .vertical)
                        .textFieldStyle(.plain)
                        .lineLimit(2...5)
                        .padding(8)
                        .background(Theme.raised, in: .rect(cornerRadius: 8))
                }
                if block.kind == .trigger {
                    startSettings(block)
                }
                Toggle("Désactivé", isOn: binding(\.isDisabled))
                    .toggleStyle(.switch)
                    .controlSize(.small)
                if let output, !output.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("DERNIER RÉSULTAT")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.secondaryText)
                        ScrollView {
                            Text(output)
                                .font(.system(size: 12))
                                .textSelection(.enabled)
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .frame(maxHeight: 140)
                        .fixedSize(horizontal: false, vertical: true)
                        .padding(8)
                        .background(Color.black.opacity(0.25), in: .rect(cornerRadius: 8))
                    }
                }
                let outgoing = workflow.links.filter { $0.from == blockID }
                if !outgoing.isEmpty {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("ENSUITE")
                            .font(.system(size: 11, weight: .semibold))
                            .foregroundStyle(Theme.secondaryText)
                        ForEach(outgoing) { link in
                            linkRow(link, target: workflow.block(link.to)?.title ?? "?", canFail: block.kind == .check)
                        }
                    }
                }
                Divider()
                Button("Supprimer le bloc", systemImage: "trash", role: .destructive) {
                    onClose()
                    document.update { $0.remove(blockID) }
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color(hex: 0xFF8A80))
            }
            .font(.system(size: 13))
            .padding(16)
            .frame(width: 320)
            .onAppear { document.recordUndo() }
        }
    }

    /// How the workflow starts: by hand, or by itself while Kōbō runs.
    private func startSettings(_ block: WorkflowBlock) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("DÉMARRAGE")
                .font(.system(size: 11, weight: .semibold))
                .foregroundStyle(Theme.secondaryText)
            Picker("Démarrage", selection: Binding(
                get: { block.startMode },
                set: { mode in
                    document.update { workflow in
                        if let index = workflow.blocks.firstIndex(where: { $0.id == blockID }) {
                            workflow.blocks[index].start = mode == .manual ? nil : mode
                        }
                    }
                }
            )) {
                ForEach(WorkflowStart.allCases) { mode in
                    Text(mode.title).tag(mode)
                }
            }
            .labelsHidden()
            .fixedSize()
            switch block.startMode {
            case .daily:
                HStack(spacing: 12) {
                    DatePicker("Heure", selection: Binding(
                        get: {
                            let minutes = block.startMinutes ?? 9 * 60
                            return Calendar.current.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: Date()) ?? Date()
                        },
                        set: { date in
                            let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                            document.update(undoable: false) { workflow in
                                if let index = workflow.blocks.firstIndex(where: { $0.id == blockID }) {
                                    workflow.blocks[index].startMinutes = (parts.hour ?? 9) * 60 + (parts.minute ?? 0)
                                }
                            }
                        }
                    ), displayedComponents: .hourAndMinute)
                    .labelsHidden()
                    Toggle("En semaine seulement", isOn: Binding(
                        get: { block.weekdaysOnly == true },
                        set: { value in
                            document.update { workflow in
                                if let index = workflow.blocks.firstIndex(where: { $0.id == blockID }) {
                                    workflow.blocks[index].weekdaysOnly = value
                                }
                            }
                        }
                    ))
                    .toggleStyle(.checkbox)
                }
            case .commit:
                note("Part quand un nouveau commit arrive sur la branche du projet, sauf les fusions faites par un workflow.")
            case .sessionEnd:
                note("Part quand une session du projet finit de répondre, sauf la session du workflow lui-même.")
            case .manual:
                EmptyView()
            }
            if block.startMode != .manual {
                note("Seulement quand Kōbō est ouvert. Jamais deux exécutions en même temps.")
            }
        }
    }

    private func note(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 11))
            .foregroundStyle(Theme.secondaryText)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func linkRow(_ link: WorkflowLink, target: String, canFail: Bool) -> some View {
        HStack(spacing: 8) {
            Image(systemName: link.onFailure ? "arrow.uturn.backward" : "arrow.right")
                .foregroundStyle(link.onFailure ? Color(hex: 0xFF8A80) : Theme.secondaryText)
                .frame(width: 16)
            Text(target)
                .lineLimit(1)
            Spacer()
            if canFail || link.onFailure {
                Toggle("si échec", isOn: linkBinding(link, \.onFailure))
                    .toggleStyle(.checkbox)
                    .controlSize(.small)
                if link.onFailure {
                    Stepper("\(link.retries)×", value: linkBinding(link, \.retries), in: 1...9)
                        .controlSize(.small)
                        .help("Nombre d'essais avant d'abandonner")
                }
            }
            Button {
                document.update { $0.links.removeAll { $0.id == link.id } }
            } label: {
                Image(systemName: "xmark")
            }
            .buttonStyle(.plain)
            .foregroundStyle(Theme.secondaryText)
            .help("Retirer ce lien")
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

    /// Reads the block afresh each time, falling back to its last known state: right after a delete,
    /// SwiftUI still reads the fields once while the popover closes.
    private func binding<Value>(_ keyPath: WritableKeyPath<WorkflowBlock, Value>) -> Binding<Value> {
        let lastKnown = document.workflow?.blocks.first { $0.id == blockID }
        return Binding(
            get: {
                if let block = document.workflow?.blocks.first(where: { $0.id == blockID }) {
                    return block[keyPath: keyPath]
                }
                return lastKnown![keyPath: keyPath]
            },
            set: { value in
                document.update(undoable: false) { workflow in
                    if let index = workflow.blocks.firstIndex(where: { $0.id == blockID }) {
                        workflow.blocks[index][keyPath: keyPath] = value
                    }
                }
            }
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

// MARK: AI panel

private struct WorkflowAIPanel: View {
    @Environment(SessionStore.self) private var store
    let document: WorkflowDocument
    @Binding var proposal: WorkflowProposal?

    private struct Message: Identifiable {
        enum Kind {
            case request
            case answer
            case proposal
        }

        let id = UUID()
        let kind: Kind
        let text: String
    }

    @State private var messages: [Message] = []
    @State private var request = ""
    @State private var isThinking = false
    @FocusState private var isFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "sparkles")
                    .foregroundStyle(Color(hex: 0xC9C8FF))
                Text("Modifier avec l'IA locale")
                    .fontWeight(.semibold)
                Spacer()
            }
            .padding(.horizontal, 18)
            .frame(height: 52)
            Divider().overlay(Theme.raised)
            ScrollViewReader { reader in
                ScrollView {
                    VStack(alignment: .leading, spacing: 14) {
                        if messages.isEmpty {
                            Text(store.ai.status == .ready
                                 ? "Décris ce que tu veux changer, par exemple « Ajoute une relecture par Claude avant que je valide la fusion ». Je te montre le changement sur le graphe avant que tu l'acceptes."
                                 : store.ai.statusText ?? "L'IA locale n'est pas disponible.")
                                .foregroundStyle(Theme.secondaryText)
                        }
                        ForEach(messages) { message in
                            bubble(message)
                        }
                        if let proposal {
                            proposalCard(proposal)
                                .id("proposal")
                        }
                        if isThinking {
                            HStack(spacing: 8) {
                                ProgressView().controlSize(.small)
                                Text("Je regarde le workflow…")
                                    .foregroundStyle(Theme.secondaryText)
                            }
                            .id("thinking")
                        }
                    }
                    .font(.system(size: 14))
                    .lineSpacing(2)
                    .padding(18)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: messages.count) {
                    withAnimation { reader.scrollTo(proposal != nil ? "proposal" : messages.last?.id as AnyHashable?, anchor: .bottom) }
                }
            }
            inputBar
        }
        .background(Color(hex: 0x18181A))
    }

    @ViewBuilder
    private func bubble(_ message: Message) -> some View {
        switch message.kind {
        case .request:
            Text(message.text)
                .padding(.horizontal, 14)
                .padding(.vertical, 10)
                .background(Color(hex: 0x34335E), in: UnevenRoundedRectangle(topLeadingRadius: 18, bottomLeadingRadius: 18, bottomTrailingRadius: 5, topTrailingRadius: 18))
                .frame(maxWidth: 280, alignment: .trailing)
                .frame(maxWidth: .infinity, alignment: .trailing)
        case .answer, .proposal:
            Text(message.text)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func proposalCard(_ proposal: WorkflowProposal) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(proposal.summary, id: \.self) { line in
                    Text(line)
                        .foregroundStyle(color(of: line))
                }
                ForEach(proposal.details, id: \.self) { line in
                    Text(line)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.secondaryText)
                }
            }
            .font(.system(size: 13))
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(hex: 0x1A2A1E), in: .rect(cornerRadius: 14, style: .continuous))
            HStack(spacing: 8) {
                Spacer()
                Button("Refuser") {
                    self.proposal = nil
                    messages.append(Message(kind: .answer, text: "D'accord, je ne change rien."))
                }
                .buttonStyle(PillButtonStyle(background: Color(hex: 0x2C2C30), foreground: Color(hex: 0xECECEC)))
                Button("Accepter") {
                    document.replace(with: proposal.result)
                    self.proposal = nil
                    messages.append(Message(kind: .answer, text: "C'est fait. ⌘Z pour revenir en arrière."))
                }
                .buttonStyle(PillButtonStyle(background: Color(hex: 0x7FD18B), foreground: Color(hex: 0x0F2A15), isBold: true))
                .keyboardShortcut(.defaultAction)
            }
        }
    }

    private func color(of line: String) -> Color {
        switch line.first {
        case "+": Color(hex: 0x7FD18B)
        case "−": Color(hex: 0xFF8A80)
        default: Color(hex: 0xC7C7CC)
        }
    }

    private var inputBar: some View {
        HStack(spacing: 10) {
            TextField("« Ajoute une relecture avant la fusion »", text: $request, axis: .vertical)
                .textFieldStyle(.plain)
                .lineLimit(1...4)
                .focused($isFocused)
                .onSubmit(send)
            Button(action: send) {
                Image(systemName: "arrow.up")
                    .font(.system(size: 13, weight: .bold))
                    .foregroundStyle(Color(hex: 0x1D1C30))
                    .frame(width: 30, height: 30)
                    .background(Color(hex: 0xC9C8FF).opacity(canSend ? 1 : 0.4), in: .circle)
            }
            .buttonStyle(.plain)
            .disabled(!canSend)
            .help("Envoyer")
        }
        .font(.system(size: 13))
        .padding(.leading, 16)
        .padding([.trailing, .vertical], 11)
        .background(Theme.raised, in: .rect(cornerRadius: 20, style: .continuous))
        .padding(.horizontal, 16)
        .padding(.top, 14)
        .padding(.bottom, 18)
    }

    private var canSend: Bool {
        !request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && !isThinking
            && store.ai.status == .ready && document.workflow != nil
    }

    private func send() {
        guard canSend, let workflow = document.workflow else {
            return
        }
        let text = request.trimmingCharacters(in: .whitespacesAndNewlines)
        request = ""
        proposal = nil
        messages.append(Message(kind: .request, text: text))
        isThinking = true
        Task {
            do {
                let ai = store.ai
                let result = try await ai.proposeChange(to: workflow, request: text)
                if result.isEmpty {
                    messages.append(Message(kind: .answer, text: "Je n'ai pas trouvé quoi changer. Essaie en nommant le bloc, par exemple « Supprime Planifier »."))
                } else {
                    proposal = result
                    messages.append(Message(kind: .proposal, text: result.explanation.isEmpty ? "Voici ce que je propose." : result.explanation))
                }
            } catch {
                messages.append(Message(kind: .answer, text: error.localizedDescription))
            }
            isThinking = false
        }
    }
}

// MARK: Styles

private struct PillButtonStyle: ButtonStyle {
    let background: Color
    let foreground: Color
    var isBold = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: isBold ? .bold : .regular))
            .foregroundStyle(foreground)
            .padding(.horizontal, 15)
            .padding(.vertical, 8)
            .background(background.opacity(configuration.isPressed ? 0.8 : 1), in: .capsule)
    }
}

private struct HeaderButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12, weight: .medium))
            .foregroundStyle(Color(hex: 0xC7C7CC))
            .padding(.horizontal, 12)
            .padding(.vertical, 7)
            .background(Theme.floating.opacity(configuration.isPressed ? 0.7 : 1), in: .capsule)
    }
}

/// Lets the header move the window, its title bar being hidden.
private struct WindowDragArea: View {
    var body: some View {
        Color.clear
            .contentShape(.rect)
            .gesture(WindowDragGesture())
    }
}


/// The window would otherwise open with the workflow's name selected, ready to be typed over.
private struct NoInitialFocus: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        Task { @MainActor in
            for _ in 0..<10 {
                try? await Task.sleep(for: .milliseconds(100))
                if let window = view.window, window.firstResponder is NSTextView {
                    window.makeFirstResponder(nil)
                    return
                }
            }
        }
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
