import SwiftUI

/// The graph of a workflow on a surface to pan and zoom. During a run, the project's companion goes from block to
/// block: half hidden behind the one at work, standing on the one that waits for the user.
struct WorkflowCanvas: View {
    let document: WorkflowDocument
    let workflow: Workflow
    let added: Set<UUID>
    let changed: Set<UUID>
    let isPreview: Bool
    let run: WorkflowRun?
    let color: Color
    /// What the panels and the header cover.
    let insets: EdgeInsets
    @Binding var selection: UUID?

    @State private var offset = CGSize.zero
    @State private var scale: CGFloat = 1
    @State private var panStart: CGSize?
    @State private var dragStart: CGPoint?
    @State private var linkDraft: (from: UUID, to: CGPoint)?
    @State private var hovered: UUID?
    @State private var hasMoved = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var bounds: CGRect {
        workflow.blocks.map(\.frame).reduce(CGRect.null) { $0.union($1) }
    }

    var body: some View {
        GeometryReader { geometry in
            let viewport = geometry.size
            ZStack(alignment: .topLeading) {
                SurfaceDots(offset: offset, scale: scale)
                    .gesture(panGesture(viewport: viewport))
                    .onTapGesture { selection = nil }
                graph
                    .scaleEffect(scale, anchor: .topLeading)
                    .offset(offset)
                CanvasInput(
                    onPan: { delta in
                        hasMoved = true
                        offset = clamped(CGSize(width: offset.width + delta.width, height: offset.height + delta.height), viewport: viewport)
                    },
                    onZoom: { factor, point in
                        zoom(by: factor, around: CGPoint(x: point.x + insets.leading, y: point.y), viewport: viewport)
                    }
                )
                .padding(.leading, insets.leading)
                .padding(.trailing, insets.trailing)
            }
            .clipped()
            .overlay(alignment: .bottomLeading) {
                let center = CGPoint(x: free(in: viewport).midX, y: free(in: viewport).midY)
                ZoomControl(scale: scale) { zoom(by: $0, around: center, viewport: viewport) }
                    .padding(.leading, insets.leading + 12)
                    .padding(.bottom, 20)
            }
            .onChange(of: viewport, initial: true) { _, size in
                // The first sizes come before the window has its own; fit again until the user moves the view.
                if !hasMoved {
                    fit(viewport: size)
                }
            }
            .onChange(of: workflow.blocks.map(\.id)) {
                if !hasMoved {
                    fit(viewport: viewport)
                }
            }
            .dropDestination(for: String.self) { items, location in
                guard !isPreview, let kind = items.compactMap(WorkflowBlockKind.init(rawValue:)).first else {
                    return false
                }
                var block = WorkflowBlock(kind: kind, title: kind.defaultTitle, detail: "")
                block.x = (location.x - offset.width) / scale - WorkflowBlock.size.width / 2
                block.y = (location.y - offset.height) / scale - WorkflowBlock.size.height / 2
                hasMoved = true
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

    // MARK: Graph

    private var graph: some View {
        ZStack(alignment: .topLeading) {
            WorkflowLinks(workflow: workflow, highlighted: added, run: isPreview ? nil : run, draft: linkDraft.flatMap { draft in
                workflow.block(draft.from).map { (CGPoint(x: $0.frame.maxX, y: $0.frame.midY), draft.to) }
            })
            companion
            ForEach(workflow.blocks) { block in
                blockView(block)
                    .offset(x: block.x, y: block.y)
            }
        }
        .frame(width: 1, height: 1, alignment: .topLeading)
        .coordinateSpace(.named("workflow"))
    }

    @ViewBuilder
    private var companion: some View {
        if !isPreview, let run, run.isActive, let block = run.currentBlockID.flatMap(workflow.block) {
            let state: SessionState = run.pendingValidation == nil ? .working : .waiting
            CompanionView(state: state, color: color)
                .offset(x: block.x + 16, y: block.y - CompanionView.visibleHeight(56, state))
                // Without motion it fades from one block to the next instead of sliding.
                .id(reduceMotion ? "\(block.id) \(state)" : "companion")
                .transition(.opacity)
                .animation(reduceMotion ? .easeInOut(duration: 0.2) : Theme.motion, value: "\(block.id) \(state)")
        }
    }

    private func blockView(_ block: WorkflowBlock) -> some View {
        let isSelected = selection == block.id && !isPreview
        return WorkflowBlockCard(
            block: block,
            mark: added.contains(block.id) ? .added : changed.contains(block.id) ? .changed : nil,
            isSelected: isSelected,
            runState: isPreview ? nil : run?.state(of: block.id)
        )
        .overlay(alignment: .trailing) {
            if !isPreview, hovered == block.id || isSelected || linkDraft?.from == block.id {
                Circle()
                    .fill(Theme.text)
                    .frame(width: 12, height: 12)
                    .overlay(Circle().strokeBorder(Theme.canvas, lineWidth: 2))
                    .padding(6)
                    .contentShape(.rect)
                    .offset(x: 12)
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
        .accessibilityAction {
            if !isPreview {
                selection = block.id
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
                    hasMoved = true
                    document.recordUndo()
                }
                guard let start = dragStart else {
                    return
                }
                let point = CGPoint(
                    x: ((start.x + value.translation.width) / 8).rounded() * 8,
                    y: ((start.y + value.translation.height) / 8).rounded() * 8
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

    /// The part of the canvas the panels leave visible.
    private func free(in viewport: CGSize) -> CGRect {
        CGRect(
            x: insets.leading, y: insets.top,
            width: max(0, viewport.width - insets.leading - insets.trailing),
            height: max(0, viewport.height - insets.top - insets.bottom)
        )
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

    /// Shows the whole graph in the middle of what the panels leave, at most at full size.
    private func fit(viewport: CGSize) {
        var content = bounds
        let free = free(in: viewport)
        guard !content.isNull, free.width > 0, free.height > 0 else {
            return
        }
        if workflow.links.contains(where: \.onFailure) {
            content.size.height += WorkflowLinks.failureHeight
        }
        scale = min(1, max(0.35, min((free.width - 32) / content.width, (free.height - 32) / content.height)))
        offset = CGSize(
            width: (free.midX - content.midX * scale).rounded(),
            height: (free.midY - content.midY * scale).rounded()
        )
    }

    private func clamped(_ offset: CGSize, viewport: CGSize) -> CGSize {
        SurfaceLimits.clamp(offset, content: bounds, scale: scale, viewport: viewport)
    }
}

// MARK: Links

/// The arrows between the blocks, in right angles: straight to the next one, under the row to the first of the next
/// row, and dashed below for where a check goes back when it fails.
private struct WorkflowLinks: View {
    let workflow: Workflow
    let highlighted: Set<UUID>
    let run: WorkflowRun?
    let draft: (from: CGPoint, to: CGPoint)?

    /// What a failure arrow and its label take under a row.
    static let failureHeight: CGFloat = 76
    private static let failureDepth: CGFloat = 48
    /// The arrow's tip stops short of the block.
    private static let gap: CGFloat = 1

    var body: some View {
        // Drawn from a corner moved up and left, so links reach blocks placed anywhere.
        let frame = workflow.blocks.map(\.frame).reduce(CGRect.null) { $0.union($1) }.insetBy(dx: -400, dy: -400)

        Canvas { context, _ in
            context.translateBy(x: -frame.minX, y: -frame.minY)
            for link in workflow.links {
                guard let from = workflow.block(link.from), let to = workflow.block(link.to) else {
                    continue
                }
                if link.onFailure {
                    drawFailure(link, from: from.frame, to: to.frame, in: context)
                    continue
                }
                let isNew = highlighted.contains(link.from) || highlighted.contains(link.to)
                let isOff = from.isDisabled || to.isDisabled
                let isDone = run?.state(of: link.from) == .done && run?.state(of: link.to) != nil
                stroke(route(from: from.frame, to: to.frame), color: isDone || isNew ? Theme.secondaryText : Theme.faintLine, dash: isNew || isOff ? [5, 6] : [], in: context)
            }
            if let draft {
                var path = Path()
                path.move(to: draft.from)
                path.addLine(to: draft.to)
                context.stroke(path, with: .color(Theme.secondaryText), style: StrokeStyle(lineWidth: 2, lineCap: .round, dash: [5, 6]))
            }
        }
        .frame(width: max(1, frame.isNull ? 1 : frame.width), height: max(1, frame.isNull ? 1 : frame.height))
        .offset(x: frame.isNull ? 0 : frame.minX, y: frame.isNull ? 0 : frame.minY)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }

    /// The points an arrow goes through, leaving and entering the blocks by the sides that face each other.
    private func route(from: CGRect, to: CGRect) -> [CGPoint] {
        if to.minX >= from.maxX || to.maxX <= from.minX, abs(to.midY - from.midY) < from.height * 1.5 {
            let isForward = to.minX >= from.maxX
            let start = CGPoint(x: isForward ? from.maxX : from.minX, y: from.midY)
            let end = CGPoint(x: isForward ? to.minX - Self.gap : to.maxX + Self.gap, y: to.midY)
            let middle = (start.x + end.x) / 2
            return [start, CGPoint(x: middle, y: start.y), CGPoint(x: middle, y: end.y), end]
        }
        let isDown = to.midY >= from.midY
        let start = CGPoint(x: from.midX, y: isDown ? from.maxY : from.minY)
        let end = CGPoint(x: to.midX, y: isDown ? to.minY - Self.gap : to.maxY + Self.gap)
        let middle = ((start.y + end.y + (isDown ? Self.gap : -Self.gap)) / 2).rounded()
        return [start, CGPoint(x: start.x, y: middle), CGPoint(x: end.x, y: middle), end]
    }

    private func drawFailure(_ link: WorkflowLink, from: CGRect, to: CGRect, in context: GraphicsContext) {
        // Under both blocks, or in the gap under the one it goes back to when that is higher.
        let isAbove = to.maxY + Self.failureDepth < from.minY
        let y = isAbove ? to.maxY + Self.failureDepth : max(from.maxY, to.maxY) + Self.failureDepth
        let start = CGPoint(x: from.midX, y: isAbove ? from.minY : from.maxY)
        let end = CGPoint(x: to.midX, y: to.maxY + Self.gap)
        stroke([start, CGPoint(x: start.x, y: y), CGPoint(x: end.x, y: y), end], color: Theme.faintLine, dash: [5, 6], in: context)
        let label = Text("En cas d'échec, \(link.retries) essai\(link.retries > 1 ? "s" : "")")
            .font(.system(size: 12))
            .foregroundStyle(Theme.secondaryText)
        context.draw(label, at: CGPoint(x: (start.x + end.x) / 2, y: y + 20))
    }

    private func stroke(_ points: [CGPoint], color: Color, dash: [CGFloat], in context: GraphicsContext) {
        // Points of a straight line, once: a dash restarts at each of them.
        let corners = points.enumerated().filter { index, point in index == 0 || point != points[index - 1] }.map(\.element)
        guard let tip = corners.last, corners.count > 1 else {
            return
        }
        let before = corners[corners.count - 2]
        let length = max(hypot(tip.x - before.x, tip.y - before.y), 1)
        let direction = CGPoint(x: (tip.x - before.x) / length, y: (tip.y - before.y) / length)
        var line = Path()
        line.addLines(corners.dropLast() + [CGPoint(x: tip.x - direction.x * 6, y: tip.y - direction.y * 6)])
        context.stroke(line, with: .color(color), style: StrokeStyle(lineWidth: 2, lineCap: dash.isEmpty ? .butt : .round, lineJoin: .round, dash: dash))

        let back = CGPoint(x: tip.x - direction.x * 8, y: tip.y - direction.y * 8)
        let side = CGPoint(x: -direction.y * 4, y: direction.x * 4)
        var head = Path()
        head.addLines([tip, CGPoint(x: back.x + side.x, y: back.y + side.y), CGPoint(x: back.x - side.x, y: back.y - side.y)])
        head.closeSubpath()
        context.fill(head, with: .color(color))
    }
}

// MARK: Block

/// What a kind of block is, drawn in outline like the other icons. A step of Claude is a companion.
struct WorkflowKindIcon: View {
    let kind: WorkflowBlockKind
    var size: CGFloat = 20

    var body: some View {
        Group {
            if let symbol = kind.symbol {
                Icon(symbol, size: size * 0.75)
            } else {
                CompanionBody(lying: 0)
                    .stroke(style: StrokeStyle(lineWidth: size * 0.073, lineJoin: .round))
                    .frame(width: size * 0.67, height: size * 0.6)
                    .overlay {
                        HStack(spacing: size * 0.13) {
                            Capsule().frame(width: size * 0.075, height: size * 0.14)
                            Capsule().frame(width: size * 0.075, height: size * 0.14)
                        }
                    }
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

struct WorkflowBlockCard: View {
    /// What the local AI proposes to do with the block.
    enum Mark {
        case added
        case changed
    }

    let block: WorkflowBlock
    let mark: Mark?
    let isSelected: Bool
    let runState: WorkflowRun.StepState?

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)

        HStack(spacing: 10) {
            WorkflowKindIcon(kind: block.kind)
                .foregroundStyle(runState == .needsYou ? Theme.text : Theme.secondaryText)
            VStack(alignment: .leading, spacing: 0) {
                Text(block.title)
                    .typography(13, 17, .semibold)
                    .foregroundStyle(block.isDisabled ? Theme.secondaryText : Theme.text)
                Text(subtitle)
                    .typography(11, 17)
                    .foregroundStyle(Theme.secondaryText)
            }
            .lineLimit(1)
            .frame(maxWidth: .infinity, alignment: .leading)
            if let symbol = endSymbol {
                Image(systemName: symbol)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(Theme.secondaryText)
                    .frame(width: 16)
                    // Close to the words, so « Valider le plan » still fits.
                    .padding(.leading, -8)
            }
        }
        .padding(.horizontal, 12)
        .frame(width: WorkflowBlock.size.width, height: WorkflowBlock.size.height)
        .background {
            if block.isDisabled {
                shape.fill(Theme.canvas)
            } else {
                shape.fill(runState == .needsYou || mark != nil ? Theme.raised : Theme.block)
            }
        }
        .overlay {
            if isSelected {
                shape.strokeBorder(Theme.secondaryText, lineWidth: 1.5)
            } else if block.isDisabled || mark == .added {
                shape.strokeBorder(Theme.faintLine, style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
            }
        }
        .contentShape(shape)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(block.title), \(block.kind.title)")
        .accessibilityValue(accessibilityState)
        .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private var endSymbol: String? {
        switch runState {
        case .done: "checkmark"
        case .failed: "exclamationmark.triangle"
        case .running, .needsYou, .skipped, nil: nil
        }
    }

    private var subtitle: String {
        switch mark {
        case .added: return "Proposé par l'IA"
        case .changed: return "Modifié par l'IA"
        case nil: break
        }
        if block.isDisabled {
            return "Désactivé"
        }
        switch runState {
        case .needsYou: return "À toi"
        case .skipped: return "Étape passée"
        default: break
        }
        if block.kind == .trigger, block.startMode != .manual {
            return block.startCardSummary
        }
        // What the local AI is asked is a sentence of its own, read in the inspector.
        return block.detail.isEmpty || block.kind == .localAI ? block.kind.title : block.detail
    }

    private var accessibilityState: String {
        let state = switch runState {
        case .running: "en cours"
        case .done: "fait"
        case .failed: "échec"
        case .needsYou, .skipped, nil: ""
        }
        return state.isEmpty ? subtitle : "\(subtitle), \(state)"
    }
}
