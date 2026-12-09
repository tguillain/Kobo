import Foundation
import Observation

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
    /// Width of a tidied column and the space between two.
    static let tidySlot: Double = 274 + 24
    private static let slotWidth: Double = 380
    private static let gap: Double = 60

    private(set) var positions: [String: CGPoint]
    var offset: CGSize {
        didSet { scheduleViewportSave() }
    }
    var scale: CGFloat {
        didSet { scheduleViewportSave() }
    }
    @ObservationIgnored private var viewportSave: Task<Void, Never>?

    /// Set while the canvas is tidied: the groups are drawn compact, in a grid.
    private(set) var arrangement: ToileArrangement?
    /// Asked for from the toolbar; the canvas places the groups once they are drawn compact, then clears it.
    var pendingArrangement: ToileArrangement?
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

    /// Starts tidying: remembers the free canvas (unless it is already tidied) and asks for compact groups.
    func requestArrangement(_ arrangement: ToileArrangement) {
        if self.arrangement == nil {
            snapshot = (positions, offset, scale)
        }
        self.arrangement = arrangement
        pendingArrangement = arrangement
        saveArrangement()
    }

    /// Puts the groups in rows of `perRow`, in `keys` order, each row below the tallest group of the one above.
    func placeTidy(_ keys: [String], heights: [String: CGFloat], perRow: Int) {
        let rowGap: Double = 40
        var top: Double = 0
        for start in stride(from: 0, to: keys.count, by: max(perRow, 1)) {
            let row = keys[start..<min(start + perRow, keys.count)]
            for (column, key) in row.enumerated() {
                positions[key] = CGPoint(x: Double(column) * Self.tidySlot, y: top)
            }
            top += row.map { Double(heights[$0] ?? 300) }.max().map { $0 + rowGap } ?? 0
        }
        pendingArrangement = nil
        save()
    }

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
