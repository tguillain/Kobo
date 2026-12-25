import AppKit
import SwiftUI

/// Identifies a board window: one folder of one session.
struct BoardReference: Codable, Hashable {
    let sessionID: String
    let folder: String
}

/// Every screen of a folder on a zoomable canvas, with a timeline to see each step of their history.
struct BoardView: View {
    let session: SessionSummary
    let outputs: SessionOutputs
    var isEmbedded = true
    var onShowFile: ((SessionFile) -> Void)?

    @Environment(\.openWindow) private var openWindow
    @State private var folder: String?
    @State private var scale: CGFloat = 0.2
    @State private var offset: CGSize = .zero
    @State private var hasFitted = false
    @State private var dragStart: CGSize?
    @State private var boardSize: CGSize = .zero
    @State private var isSettled = true
    @State private var settleTask: Task<Void, Never>?

    /// From this zoom on, a screen the board stops on is shown as the real page rather than its picture.
    private static let liveZoom: CGFloat = 0.55
    @State private var stepIndex: Int?
    @State private var highlightsChanges = true
    @State private var viewportSize: CGSize = .zero
    @State private var layout: BoardLayout?

    private struct LayoutKey: Hashable {
        let folder: String
        let outputs: SessionOutputs
    }

    private static let zoomRange: ClosedRange<CGFloat> = 0.03...2
    private static let margin: CGFloat = 48

    var body: some View {
        let folders = BoardLayout.folders(in: outputs)
        let current = folder.flatMap { folders.contains($0) ? $0 : nil } ?? folders.first

        if let current {
            Group {
                if let layout, layout.folder == current {
                    board(layout: layout, folders: folders)
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .task(id: LayoutKey(folder: current, outputs: outputs)) {
                layout = BoardLayout.make(folder: current, outputs: outputs)
            }
            .onChange(of: current) {
                hasFitted = false
                stepIndex = nil
            }
        } else {
            ContentUnavailableView("Pas encore de maquette", systemImage: "rectangle.on.rectangle", description: Text("Les pages HTML et images que Claude écrit se rangent ici, toutes ensemble."))
        }
    }

    private func board(layout: BoardLayout, folders: [String]) -> some View {
            VStack(spacing: 0) {
                toolbar(layout: layout, folders: folders)
                canvas(layout: layout)
                if !layout.steps.isEmpty {
                    Hairline()
                    timeline(layout: layout)
                }
            }
    }

    // MARK: Toolbar

    private func toolbar(layout: BoardLayout, folders: [String]) -> some View {
        HStack(spacing: 10) {
            if folders.count > 1 {
                Picker("Tableau", selection: Binding(get: { layout.folder }, set: { folder = $0 })) {
                    ForEach(folders, id: \.self) { path in
                        Text(URL(fileURLWithPath: path).lastPathComponent).tag(path)
                    }
                }
                .labelsHidden()
                .fixedSize()
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(layout.title)
                    .typography(isEmbedded ? 13 : 15, isEmbedded ? 18 : 20, isEmbedded ? .semibold : .bold)
                    .accessibilityAddTraits(.isHeader)
                Text((isEmbedded ? "" : "\(session.projectName), ") + (layout.items.count == 1 ? "1 écran" : "\(layout.items.count) écrans"))
                    .typography(12, isEmbedded ? 16 : 14)
                    .foregroundStyle(Theme.secondaryText)
            }
            .lineLimit(1)
            Spacer(minLength: 0)
            if isEmbedded {
                Button {
                    openWindow(value: BoardReference(sessionID: session.id, folder: layout.folder))
                } label: {
                    Label("Ouvrir en grand", systemImage: "arrow.up.left.and.arrow.down.right")
                }
                .buttonStyle(.kobo(.secondary, height: Theme.smallButtonHeight))
                .help("Ouvrir le tableau dans sa propre fenêtre")
            }
        }
        // In a window of its own, the board's title sits in the title bar.
        .padding(.leading, isEmbedded ? 20 : 104)
        .padding(.trailing, 16)
        .frame(height: 56)
        .background {
            if !isEmbedded {
                WindowDragArea()
            }
        }
    }

    // MARK: Canvas

    /// A free surface: drag or scroll with two fingers to move, pinch or ⌘-scroll to zoom towards the pointer.
    private func canvas(layout: BoardLayout) -> some View {
        let bounds = layout.bounds
        let step = selectedStep(layout)
        let moment = step.map { $0.date.addingTimeInterval(1) }

        return GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                SurfaceDots(offset: offset, scale: scale)
                    .contentShape(.rect)
                    .onTapGesture(count: 2) {
                        withAnimation(.snappy) {
                            fit(bounds)
                        }
                    }

                ForEach(layout.items) { item in
                    artboard(
                        item,
                        version: moment.map { item.file.version(at: $0) } ?? item.file.versions.last,
                        isChanged: highlightsChanges && step?.changed.contains(item.file.path) == true,
                        scale: scale,
                        isLive: isSettled && scale >= Self.liveZoom && isVisible(item, bounds: bounds)
                    )
                    .offset(
                        x: offset.width + (item.frame.minX - bounds.minX) * scale,
                        y: offset.height + (item.frame.minY - bounds.minY) * scale - Self.labelHeight(scale)
                    )
                    .onTapGesture(count: 2) {
                        withAnimation(.snappy) {
                            fit(item.frame.offsetBy(dx: -bounds.minX, dy: -bounds.minY), inBoardCoordinates: true)
                        }
                    }
                }

                CanvasInput(
                    onPan: { delta in
                        noteInteraction()
                        setOffset(CGSize(width: offset.width + delta.width, height: offset.height + delta.height))
                    },
                    onZoom: { factor, point in
                        noteInteraction()
                        zoom(by: factor, around: point)
                    }
                )
            }
            .frame(width: proxy.size.width, height: proxy.size.height, alignment: .topLeading)
            .clipped()
            .contentShape(.rect)
            .overlay(alignment: .bottomLeading) {
                ZoomControl(scale: scale, resetTitle: "Tout voir", onReset: { fit(bounds) }) { zoom(by: $0, around: viewportCenter) }
                    .padding(16)
            }
            .gesture(
                DragGesture(minimumDistance: 3)
                    .onChanged { value in
                        noteInteraction()
                        let start = dragStart ?? offset
                        dragStart = start
                        setOffset(CGSize(width: start.width + value.translation.width, height: start.height + value.translation.height))
                        NSCursor.closedHand.set()
                    }
                    .onEnded { _ in
                        dragStart = nil
                        NSCursor.arrow.set()
                    }
            )
            .onAppear {
                viewportSize = proxy.size
                fitOnce(layout)
            }
            .onChange(of: proxy.size) {
                viewportSize = proxy.size
                fitOnce(layout)
            }
            .onChange(of: layout.folder) {
                fitOnce(layout)
            }
            .onChange(of: layout.bounds.size, initial: true) {
                boardSize = layout.bounds.size
                setOffset(offset)
            }
        }
    }

    private func artboard(_ item: BoardItem, version: FileVersion?, isChanged: Bool, scale: CGFloat, isLive: Bool) -> some View {
        let size = CGSize(width: item.frame.width * scale, height: item.frame.height * scale)
        let label = Self.labelHeight(scale)
        return VStack(alignment: .leading, spacing: label * 0.3) {
            HStack(spacing: 6) {
                Text(item.title)
                    .lineLimit(1)
                if let version, item.file.versions.count > 1 {
                    Text("v\(version.number)")
                        .foregroundStyle(isChanged ? Theme.text : Theme.secondaryText)
                }
                if isChanged {
                    Text(version?.number == 1 ? "nouveau" : "modifié")
                        .font(.system(size: label * 0.5, weight: .semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Theme.text, in: .capsule)
                        .foregroundStyle(Theme.canvas)
                }
            }
            .font(.system(size: label * 0.66, weight: .medium))
            .foregroundStyle(Theme.secondaryText)
            .frame(width: size.width, height: label * 0.7, alignment: .leading)
            .clipped()

            Group {
                if let version {
                    ZStack {
                        ScreenPicture(file: item.file, version: version, size: item.frame.size)
                        if isLive, item.file.kind == .web {
                            WebPreview(fileURL: item.file.url, version: version, zoom: scale)
                        }
                    }
                    .allowsHitTesting(false)
                } else {
                    Text("Pas encore créé")
                        .font(.caption2)
                        .foregroundStyle(Theme.secondaryText.opacity(0.6))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                        .overlay {
                            RoundedRectangle(cornerRadius: 6, style: .continuous)
                                .strokeBorder(Color.white.opacity(0.12), style: StrokeStyle(lineWidth: 1, dash: [5, 4]))
                        }
                }
            }
            .frame(width: size.width, height: size.height)
            .background(version != nil && item.file.kind == .web ? Color.white : Color.clear)
            .clipShape(.rect(cornerRadius: 6, style: .continuous))
            .overlay {
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(isChanged ? Theme.text : Color.white.opacity(version == nil ? 0 : 0.08), lineWidth: isChanged ? 2 : 1)
            }
            .contentShape(.rect)
            .contextMenu {
                if let onShowFile {
                    Button("Voir seul, avec ses versions") {
                        onShowFile(item.file)
                    }
                }
                Button("Ouvrir dans le navigateur") {
                    NSWorkspace.shared.open(item.file.url)
                }
                Button("Afficher dans le Finder") {
                    NSWorkspace.shared.activateFileViewerSelecting([item.file.url])
                }
            }
        }
    }

    // MARK: Timeline

    private func timeline(layout: BoardLayout) -> some View {
        let last = layout.steps.count - 1
        let index = min(stepIndex ?? last, last)
        let step = layout.steps[index]

        return HStack(spacing: 12) {
            HStack(spacing: 4) {
                IconButton(title: "Étape précédente", symbol: "chevron.left", size: 28, iconSize: 12) {
                    stepIndex = max(0, index - 1)
                }
                .disabled(index == 0)
                IconButton(title: "Étape suivante", symbol: "chevron.right", size: 28, iconSize: 12) {
                    stepIndex = index + 1 >= last ? nil : index + 1
                }
                .disabled(index == last)
            }

            VStack(alignment: .leading, spacing: 4) {
                Text(stepLabel(step, isLast: index == last))
                    .typography(12, 16, .medium)
                    .foregroundStyle(index == last ? Theme.secondaryText : Theme.text)
                if last > 0 {
                    Slider(
                        value: Binding(
                            get: { Double(index) },
                            set: { stepIndex = Int($0.rounded()) == last ? nil : Int($0.rounded()) }
                        ),
                        in: 0...Double(last),
                        step: 1
                    )
                    .controlSize(.small)
                    .tint(Theme.secondaryText)
                    .accessibilityLabel("Étape du tableau")
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)

            Toggle("Surligner", isOn: $highlightsChanges)
                .toggleStyle(.switch)
                .controlSize(.mini)
                .tint(Theme.secondaryText)
                .typography(12, 16)
                .help("Entourer les écrans modifiés à cette étape")
            if index != last {
                Button("Maintenant") {
                    stepIndex = nil
                }
                .buttonStyle(.kobo(.secondary, height: Theme.smallButtonHeight))
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 10)
    }

    private func stepLabel(_ step: BoardStep, isLast: Bool) -> String {
        let time = step.date.formatted(.dateTime.day().month(.abbreviated).hour().minute().locale(Locale(identifier: "fr_FR")))
        let count = step.changed.count
        let changes = count == 1 ? "1 écran modifié" : "\(count) écrans modifiés"
        return isLast ? "Maintenant, dernière étape \(time), \(changes)" : "Étape \(step.index + 1), \(time), \(changes)"
    }

    // MARK: Zoom

    private func selectedStep(_ layout: BoardLayout) -> BoardStep? {
        guard let stepIndex, layout.steps.indices.contains(stepIndex) else {
            return layout.steps.last
        }
        return layout.steps[stepIndex]
    }

    /// Room above a screen for its title: it shrinks with the zoom so titles never reach the screen above.
    private static func labelHeight(_ scale: CGFloat) -> CGFloat {
        min(20, max(11, 100 * scale))
    }

    /// Zooming or moving shows pictures only; the real pages come back a moment after the board stops.
    private func noteInteraction() {
        if isSettled {
            isSettled = false
        }
        settleTask?.cancel()
        settleTask = Task {
            try? await Task.sleep(for: .milliseconds(350))
            if !Task.isCancelled {
                isSettled = true
            }
        }
    }

    private func isVisible(_ item: BoardItem, bounds: CGRect) -> Bool {
        let rect = CGRect(
            x: offset.width + (item.frame.minX - bounds.minX) * scale,
            y: offset.height + (item.frame.minY - bounds.minY) * scale,
            width: item.frame.width * scale,
            height: item.frame.height * scale
        )
        return rect.intersects(CGRect(origin: .zero, size: viewportSize))
    }

    private var viewportCenter: CGPoint {
        CGPoint(x: viewportSize.width / 2, y: viewportSize.height / 2)
    }

    private func fitOnce(_ layout: BoardLayout) {
        guard !hasFitted, viewportSize.width > 0 else {
            return
        }
        hasFitted = true
        fit(layout.bounds)
    }

    /// Zooms and moves so `rect` fills the view. Board rects are in the canvas.json space unless already shifted to the board's origin.
    private func fit(_ rect: CGRect, inBoardCoordinates: Bool = false) {
        guard rect.width > 0, rect.height > 0, viewportSize.width > 0 else {
            return
        }
        let local = inBoardCoordinates ? rect : CGRect(origin: .zero, size: rect.size)
        let available = CGSize(width: viewportSize.width - Self.margin * 2, height: viewportSize.height - Self.margin * 2 - 24)
        let fitted = min(available.width / local.width, available.height / local.height)
        scale = min(max(fitted, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
        offset = CGSize(
            width: (viewportSize.width - local.width * scale) / 2 - local.minX * scale,
            height: (viewportSize.height - local.height * scale) / 2 - local.minY * scale + 12
        )
    }

    /// Zooms by `factor` keeping the board point under `point` where it is.
    private func zoom(by factor: CGFloat, around point: CGPoint) {
        let newScale = min(max(scale * factor, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
        let ratio = newScale / scale
        let shifted = CGSize(
            width: point.x - (point.x - offset.width) * ratio,
            height: point.y - (point.y - offset.height) * ratio
        )
        scale = newScale
        setOffset(shifted)
    }

    /// Moves the board, but never so far that its screens leave the view.
    private func setOffset(_ value: CGSize) {
        let label = Self.labelHeight(scale) / max(scale, 0.01)
        let content = CGRect(x: 0, y: -label, width: boardSize.width, height: boardSize.height + label)
        offset = SurfaceLimits.clamp(value, content: content, scale: scale, viewport: viewportSize)
    }
}

/// A board in its own window, for looking at all the screens at full size.
struct BoardWindow: View {
    @Environment(SessionStore.self) private var store
    let reference: BoardReference

    @State private var outputs: SessionOutputsModel?

    var body: some View {
        if let session = store.displayedSession(id: reference.sessionID) {
            Group {
                if let outputs, outputs.isLoaded {
                    BoardView(session: session, outputs: outputs.outputs, isEmbedded: false)
                } else {
                    ProgressView()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .foregroundStyle(Theme.text)
            .background(Theme.canvas)
            .background(WindowChrome())
            .ignoresSafeArea()
            .navigationTitle("Tableau, \(URL(fileURLWithPath: reference.folder).lastPathComponent)")
            .task(id: session.id) {
                let model = SessionOutputsModel(session: session)
                outputs = model
                await model.follow { _, _ in }
            }
        } else if store.hasScanned {
            ContentUnavailableView("Session introuvable", systemImage: "questionmark.bubble")
        } else {
            ProgressView()
        }
    }
}

/// The still picture of a screen, drawn while it is rendered for the first time by a quiet placeholder.
private struct ScreenPicture: View {
    let file: SessionFile
    let version: FileVersion
    let size: CGSize

    var body: some View {
        if let image = ScreenSnapshots.shared.image(for: file, version: version, size: size) {
            Image(nsImage: image)
                .resizable()
                .interpolation(.high)
        } else {
            Rectangle()
                .fill(Theme.quietCard)
                .overlay {
                    ProgressView()
                        .controlSize(.small)
                }
        }
    }
}
