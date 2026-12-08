import AppKit
import Foundation

/// One screen placed on a board.
struct BoardItem: Identifiable, Hashable {
    let file: SessionFile
    let title: String
    let frame: CGRect

    var id: String { file.path }
}

/// A moment in the history of a board: a burst of edits, and the screens it changed.
struct BoardStep: Identifiable, Hashable {
    let index: Int
    let date: Date
    let changed: Set<String>

    var id: Int { index }
}

/// All the screens of one folder laid out like a design canvas: from its canvas.json when there is one, in a grid otherwise.
struct BoardLayout: Identifiable, Hashable {
    let folder: String
    let title: String
    let items: [BoardItem]
    let steps: [BoardStep]

    var id: String { folder }

    var bounds: CGRect {
        items.map(\.frame).reduce(CGRect.null) { $0.union($1) }
    }

    private static let gap: CGFloat = 120
    private static let columns = 3
    private static let defaultSize = CGSize(width: 1440, height: 900)
    private static let stepGap: TimeInterval = 120

    /// The folders of a session that hold something to look at, most recent first.
    static func folders(in outputs: SessionOutputs) -> [String] {
        var folders: [String] = []
        for file in outputs.files where file.kind.isVisual {
            let folder = file.url.deletingLastPathComponent().path
            if !folders.contains(folder) {
                folders.append(folder)
            }
        }
        return folders
    }

    static func make(folder: String, outputs: SessionOutputs) -> BoardLayout {
        let folderURL = URL(fileURLWithPath: folder)
        let touched = Dictionary(outputs.files.map { ($0.path, $0) }, uniquingKeysWith: { first, _ in first })
        var title = folderURL.lastPathComponent
        var items: [BoardItem] = []

        let canvasURL = folderURL.appending(path: "canvas.json")
        let keptCanvas = touched[canvasURL.path]?.versions.last?.url
        if let canvas = DesignCanvas.read(from: FileManager.default.fileExists(atPath: canvasURL.path) ? canvasURL : keptCanvas) {
            title = canvas.title ?? title
            for board in canvas.boards {
                let path = folderURL.appending(path: board.file).path
                let file = touched[path] ?? untouchedFile(at: path)
                items.append(BoardItem(file: file, title: board.title ?? board.file, frame: board.frame))
            }
        }

        let placed = Set(items.map(\.file.path))
        let loose = outputs.files
            .filter { $0.kind.isVisual && $0.url.deletingLastPathComponent().path == folder && !placed.contains($0.path) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        var origin = CGPoint(x: 0, y: items.isEmpty ? 0 : (items.map(\.frame.maxY).max() ?? 0) + gap * 2)
        var rowHeight: CGFloat = 0
        for (index, file) in loose.enumerated() {
            if index > 0, index % columns == 0 {
                origin = CGPoint(x: 0, y: origin.y + rowHeight + gap)
                rowHeight = 0
            }
            let size = naturalSize(of: file)
            items.append(BoardItem(file: file, title: file.name, frame: CGRect(origin: origin, size: size)))
            origin.x += size.width + gap
            rowHeight = max(rowHeight, size.height)
        }

        return BoardLayout(folder: folder, title: title, items: items, steps: steps(for: items))
    }

    private static func untouchedFile(at path: String) -> SessionFile {
        let url = URL(fileURLWithPath: path)
        let date = try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        let current = FileVersion(number: 1, url: url, date: date, isCurrent: true)
        let exists = FileManager.default.fileExists(atPath: path)
        return SessionFile(
            path: path,
            lastTouched: date ?? .distantPast,
            versions: exists ? [current] : [],
            timeline: exists ? [current] : []
        )
    }

    private static func naturalSize(of file: SessionFile) -> CGSize {
        guard file.kind == .image, let image = NSImage(contentsOf: file.url), image.size.width > 0 else {
            return defaultSize
        }
        let width = min(defaultSize.width, max(400, image.size.width))
        return CGSize(width: width, height: width * image.size.height / image.size.width)
    }

    /// Groups every edit of the board's screens into steps: edits less than two minutes apart belong to the same step.
    private static func steps(for items: [BoardItem]) -> [BoardStep] {
        let edits = items
            .flatMap { item in item.file.editTimes.map { (date: $0, path: item.file.path) } }
            .sorted { $0.date < $1.date }
        var steps: [BoardStep] = []
        var current: (date: Date, changed: Set<String>)?
        for edit in edits {
            if let open = current, edit.date.timeIntervalSince(open.date) <= stepGap {
                current = (edit.date, open.changed.union([edit.path]))
            } else {
                if let open = current {
                    steps.append(BoardStep(index: steps.count, date: open.date, changed: open.changed))
                }
                current = (edit.date, [edit.path])
            }
        }
        if let open = current {
            steps.append(BoardStep(index: steps.count, date: open.date, changed: open.changed))
        }
        return steps
    }
}

/// The canvas.json a design canvas keeps next to its screens: where each screen sits and what it is called.
private struct DesignCanvas {
    struct Board {
        let file: String
        let title: String?
        let frame: CGRect
    }

    let title: String?
    let boards: [Board]

    /// Reads a canvas.json, from its folder or from the copy Claude Code kept once the folder is gone.
    static func read(from url: URL?) -> DesignCanvas? {
        guard let url, let data = try? Data(contentsOf: url),
              let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let boards = object["boards"] as? [String: [String: Any]] else {
            return nil
        }
        let order = object["order"] as? [String] ?? []
        let parsed = boards.compactMap { file, value -> Board? in
            func number(_ key: String) -> CGFloat? {
                (value[key] as? NSNumber).map { CGFloat(truncating: $0) }
            }
            guard let x = number("x"), let y = number("y"), let width = number("w"), let height = number("h") else {
                return nil
            }
            return Board(file: file, title: value["title"] as? String, frame: CGRect(x: x, y: y, width: width, height: height))
        }
        .sorted { first, second in
            let a = order.firstIndex(of: first.file) ?? Int.max
            let b = order.firstIndex(of: second.file) ?? Int.max
            return a != b ? a < b : (first.frame.minY, first.frame.minX) < (second.frame.minY, second.frame.minX)
        }
        return parsed.isEmpty ? nil : DesignCanvas(title: object["title"] as? String, boards: parsed)
    }
}
