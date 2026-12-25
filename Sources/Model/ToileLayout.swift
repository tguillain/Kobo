import CoreGraphics
import Foundation
import Observation
import Permissions

/// The ways « Ranger » can tidy the canvas.
enum ToileArrangement: String, CaseIterable {
    case project
    case state
    case date

    var title: String {
        switch self {
        case .project: "Par projet"
        case .state: "Par état"
        case .date: "Par date"
        }
    }

    /// The end of « Toile rangée … ».
    var doneMessage: String {
        switch self {
        case .project: "par projet"
        case .state: "par état"
        case .date: "par date"
        }
    }
}

/// Where each project sits on the canvas and where the canvas is looked at, kept between launches.
@Observable
@MainActor
final class ToileLayout {
    /// Key of the loose ideas group, which moves like a project.
    static let looseIdeasKey = "kobo.en-vrac"

    private static let positionsKey = "toilePositions"
    private static let viewportKey = "toileViewport"
    private static let arrangementKey = "toileArrangement"
    private static let snapshotKey = "toileBeforeArrangement"
    private static let tidySlotKey = "toileTidySlot"
    /// Width of a group on the canvas: a card and the margin around it that lights up under a dragged idea.
    static let cardWidth: Double = 312
    static let groupMargin: Double = 12
    /// From one tidied column to the next.
    static let tidySlot: Double = cardWidth + 2 * groupMargin
    private static let slotWidth: Double = 380
    private static let gap: Double = 60
    static let zoomRange: ClosedRange<CGFloat> = 0.25...2

    private(set) var positions: [String: CGPoint]
    var offset: CGSize {
        didSet { scheduleViewportSave() }
    }
    var scale: CGFloat {
        didSet { scheduleViewportSave() }
    }
    @ObservationIgnored private var viewportSave: Task<Void, Never>?

    /// Set while the canvas is tidied: the groups sit in a grid.
    private(set) var arrangement: ToileArrangement?
    /// Asked for from the toolbar; the canvas sorts and places the groups, then clears it.
    var pendingArrangement: ToileArrangement?
    /// The part of the canvas in view, in points, and what the canvas shows there, measured in canvas points.
    private(set) var viewport: CGSize = .zero
    /// The width of the canvas in use, from its left edge: a project page may cover the rest.
    @ObservationIgnored var freeWidth: CGFloat = .infinity
    @ObservationIgnored private var groupFrames: [String: CGRect] = [:]
    /// The cards of the sessions that are awake, to know which ones are out of view.
    private var cardFrames: [String: CGRect] = [:]

    /// Where everything was before tidying, to put it back.
    private var snapshot: (positions: [String: CGPoint], offset: CGSize, scale: CGFloat)?

    init() {
        let stored = UserDefaults.standard.dictionary(forKey: Self.positionsKey) as? [String: [Double]] ?? [:]
        positions = stored.compactMapValues { $0.count == 2 ? CGPoint(x: $0[0], y: $0[1]) : nil }
        let viewport = UserDefaults.standard.array(forKey: Self.viewportKey) as? [Double] ?? []
        if viewport.count == 3 {
            offset = CGSize(width: viewport[0], height: viewport[1])
            scale = viewport[2]
        } else {
            offset = CGSize(width: 40, height: 40)
            scale = 1
        }
        arrangement = UserDefaults.standard.string(forKey: Self.arrangementKey).flatMap(ToileArrangement.init(rawValue:))
        if let stored = UserDefaults.standard.dictionary(forKey: Self.snapshotKey),
           let places = stored["positions"] as? [String: [Double]],
           let view = stored["viewport"] as? [Double], view.count == 3 {
            snapshot = (
                places.compactMapValues { $0.count == 2 ? CGPoint(x: $0[0], y: $0[1]) : nil },
                CGSize(width: view[0], height: view[1]),
                view[2]
            )
        }
    }

    var canUndoArrangement: Bool {
        arrangement != nil
    }

    /// Starts tidying: remembers the free canvas (unless it is already tidied) and asks for a grid.
    func requestArrangement(_ arrangement: ToileArrangement) {
        if self.arrangement == nil {
            snapshot = (positions, offset, scale)
        }
        self.arrangement = arrangement
        pendingArrangement = arrangement
        saveArrangement()
    }

    /// Tidied by a version of Kōbō whose columns had another width: the groups have to be placed again.
    var needsNewTidying: Bool {
        arrangement != nil && UserDefaults.standard.double(forKey: Self.tidySlotKey) != Self.tidySlot
    }

    /// Lines the groups up in rows that fit the window, in `keys` order, each row below the tallest group of the one above,
    /// and shows them from the top.
    func placeTidy(_ keys: [String]) {
        let perRow = max(1, Int((viewport.width - 2 * Self.tidyMargin.width) / Self.tidySlot))
        let rowGap: Double = 24
        var top: Double = 0
        for start in stride(from: 0, to: keys.count, by: max(perRow, 1)) {
            let row = keys[start..<min(start + perRow, keys.count)]
            for (column, key) in row.enumerated() {
                positions[key] = CGPoint(x: Double(column) * Self.tidySlot, y: top)
            }
            top += row.map { Double(groupFrames[$0]?.height ?? 300) }.max().map { $0 + rowGap } ?? 0
        }
        pendingArrangement = nil
        UserDefaults.standard.set(Self.tidySlot, forKey: Self.tidySlotKey)
        save()
        scale = 1
        offset = Self.tidyMargin
    }

    /// Room left on the left and above the first tidied group, under the toolbar.
    private static let tidyMargin = CGSize(width: 48, height: 72)

    /// Back to the free canvas as it was before tidying. Nothing was removed, so nothing is lost.
    func undoArrangement() {
        if let snapshot {
            positions.merge(snapshot.positions) { _, old in old }
            offset = snapshot.offset
            scale = snapshot.scale
        }
        snapshot = nil
        arrangement = nil
        pendingArrangement = nil
        save()
        saveArrangement()
    }

    /// The place of a group, or where it will go if it has none yet.
    func position(of key: String, among keys: [String]) -> CGPoint {
        positions[key] ?? nextFreeSlot(among: keys)
    }

    /// Gives every group seen for the first time the next free slot to the right, so it keeps its place from then on.
    func placeNewGroups(_ keys: [String]) {
        var changed = false
        for key in keys where positions[key] == nil {
            positions[key] = nextFreeSlot(among: keys)
            changed = true
        }
        if changed {
            save()
        }
    }

    private func nextFreeSlot(among keys: [String]) -> CGPoint {
        let rightmost = positions.filter { keys.contains($0.key) }.map(\.value.x).max()
        return CGPoint(x: rightmost.map { $0 + Self.slotWidth + Self.gap } ?? 0, y: 0)
    }

    func move(_ key: String, to position: CGPoint) {
        positions[key] = position
        save()
    }

    // MARK: Looking around

    func setViewport(_ size: CGSize) {
        viewport = size
        look(at: offset)
    }

    func measure(group key: String, _ frame: CGRect?) {
        groupFrames[key] = frame
    }

    func measure(card sessionID: String, _ frame: CGRect?) {
        cardFrames[sessionID] = frame
    }

    /// Moves the view, but never so far that the projects leave the screen.
    func look(at offset: CGSize) {
        let content = groupFrames.values.reduce(CGRect.null) { $0.union($1) }
        let clamped = SurfaceLimits.clamp(offset, content: content, scale: scale, viewport: viewport)
        if clamped != self.offset {
            self.offset = clamped
        }
    }

    func pan(by delta: CGSize) {
        look(at: CGSize(width: offset.width + delta.width, height: offset.height + delta.height))
    }

    /// Zooms while keeping what is under `point` in place; the middle of the view when it is nil.
    func zoom(by factor: CGFloat, around point: CGPoint? = nil) {
        let point = point ?? CGPoint(x: viewport.width / 2, y: viewport.height / 2)
        let newScale = min(max(scale * factor, Self.zoomRange.lowerBound), Self.zoomRange.upperBound)
        let ratio = newScale / scale
        let shifted = CGSize(
            width: point.x - (point.x - offset.width) * ratio,
            height: point.y - (point.y - offset.height) * ratio
        )
        scale = newScale
        look(at: shifted)
    }

    private func onScreen(_ frame: CGRect) -> CGRect {
        CGRect(
            x: frame.minX * scale + offset.width,
            y: frame.minY * scale + offset.height,
            width: frame.width * scale,
            height: frame.height * scale
        )
    }

    /// Sessions that are awake but whose card is out of view.
    var sessionsOutOfView: [String] {
        guard viewport.width > 0 else {
            return []
        }
        let view = CGRect(origin: .zero, size: viewport)
        return cardFrames.filter { !onScreen($0.value).insetBy(dx: 12, dy: 12).intersects(view) }.map(\.key).sorted()
    }

    /// Whether a part of the canvas is in view, clear of the bars, and drawn large enough to be read.
    func isReadable(_ frame: CGRect) -> Bool {
        let area = CGRect(x: 0, y: 44, width: min(freeWidth, viewport.width), height: viewport.height - 44 - 64)
        return RequestVisibility.isReadable(onScreen(frame), within: area, scale: scale)
    }

    /// Brings a session's card to the middle of the view.
    func center(on sessionID: String) {
        guard let frame = cardFrames[sessionID] else {
            return
        }
        offset = CGSize(width: viewport.width / 2 - frame.midX * scale, height: viewport.height / 2 - frame.midY * scale)
    }

    /// Moves the view just enough to show a frame of the canvas entirely, clear of the bars.
    func reveal(_ frame: CGRect) {
        let shown = onScreen(frame)
        let area = CGRect(x: 20, y: 64, width: min(freeWidth, viewport.width) - 40, height: viewport.height - 64 - 84)
        guard area.width > 0, area.height > 0 else {
            return
        }
        // The top left corner wins when the frame is larger than the view.
        let shift = CGSize(
            width: max(min(0, area.maxX - shown.maxX), area.minX - shown.minX),
            height: max(min(0, area.maxY - shown.maxY), area.minY - shown.minY)
        )
        if shift != .zero {
            pan(by: shift)
        }
    }

    /// Where to look so a project shows in the `width` left free beside its page, or nil if it already does.
    func offset(showing key: String, within width: CGFloat) -> CGSize? {
        guard let frame = groupFrames[key] else {
            return nil
        }
        let shown = onScreen(frame.insetBy(dx: Self.groupMargin, dy: Self.groupMargin))
        let isShown = shown.minX >= 20 && shown.maxX <= width - 20 && shown.minY >= 48 && shown.minY <= viewport.height / 2
        guard !isShown else {
            return nil
        }
        return CGSize(
            width: offset.width + max(20, (width - shown.width) / 2) - shown.minX,
            height: offset.height + 120 - shown.minY
        )
    }

    private func saveArrangement() {
        let defaults = UserDefaults.standard
        defaults.set(arrangement?.rawValue, forKey: Self.arrangementKey)
        if let snapshot {
            defaults.set([
                "positions": snapshot.positions.mapValues { [$0.x, $0.y] },
                "viewport": [snapshot.offset.width, snapshot.offset.height, snapshot.scale],
            ] as [String: Any], forKey: Self.snapshotKey)
        } else {
            defaults.removeObject(forKey: Self.snapshotKey)
        }
    }

    private func save() {
        UserDefaults.standard.set(positions.mapValues { [$0.x, $0.y] }, forKey: Self.positionsKey)
    }

    /// Moving and zooming change the view many times a second: it is written once the canvas stops.
    private func scheduleViewportSave() {
        viewportSave?.cancel()
        viewportSave = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(400))
            if !Task.isCancelled {
                self?.saveViewport()
            }
        }
    }

    private func saveViewport() {
        UserDefaults.standard.set([offset.width, offset.height, scale], forKey: Self.viewportKey)
    }
}
