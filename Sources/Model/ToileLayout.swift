import Foundation
import Observation

/// Where each project sits on the canvas and where the canvas is looked at, kept between launches.
@Observable
@MainActor
final class ToileLayout {
    /// Key of the loose ideas group, which moves like a project.
    static let looseIdeasKey = "kobo.en-vrac"

    private static let positionsKey = "toilePositions"
    private static let viewportKey = "toileViewport"
    private static let slotWidth: Double = 380
    private static let gap: Double = 60

    private(set) var positions: [String: CGPoint]
    var offset: CGSize {
        didSet { saveViewport() }
    }
    var scale: CGFloat {
        didSet { saveViewport() }
    }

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

    /// Puts the groups back in one row, in the given order.
    func arrange(_ keys: [String]) {
        for (index, key) in keys.enumerated() {
            positions[key] = CGPoint(x: Double(index) * (Self.slotWidth + Self.gap), y: 0)
        }
        save()
    }

    private func save() {
        UserDefaults.standard.set(positions.mapValues { [$0.x, $0.y] }, forKey: Self.positionsKey)
    }

    private func saveViewport() {
        UserDefaults.standard.set([offset.width, offset.height, scale], forKey: Self.viewportKey)
    }
}
