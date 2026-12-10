import Foundation

/// Turns one session file into the conversation shown in its window, following the file as it grows.
actor TranscriptReader {
    private var reader: LineReader
    private var items: [ChatItem] = []
    private var nextID = 0

    init(url: URL) {
        reader = LineReader(url: url)
    }

    /// Returns the full conversation when it changed since the last call, nil otherwise.
    func update() -> [ChatItem]? {
        let size = reader.currentFileSize
        guard let lines = reader.readNewLines(fileSize: size) else {
            items = []
            nextID = 0
            return update()
        }
        guard !lines.isEmpty else {
            return nil
        }
        let countBefore = items.count
        for line in lines {
            guard let entry = TranscriptEntry.parse(line: line) else {
                continue
            }
            append(entry)
        }
        return items.count == countBefore ? nil : items
    }

    private func append(_ entry: TranscriptEntry) {
        switch entry {
        case .title:
            return
        case .user(let line):
            guard !line.isToolResult, let text = line.text else {
                return
            }
            add(.user(text: text, images: line.images.compactMap { Data(base64Encoded: $0) }), date: line.timestamp)
        case .assistant(let line):
            for text in line.texts {
                add(.assistant(text: text))
            }
            if let step = line.nextStep {
                add(.nextStep(step))
            }
            guard !line.tools.isEmpty else {
                return
            }
            if case .tools(let previous) = items.last?.kind {
                items[items.count - 1] = ChatItem(id: items[items.count - 1].id, kind: .tools(previous + line.tools), date: line.timestamp)
            } else {
                add(.tools(line.tools), date: line.timestamp)
            }
        }
    }

    private func add(_ kind: ChatItemKind, date: Date? = nil) {
        items.append(ChatItem(id: nextID, kind: kind, date: date))
        nextID += 1
    }
}
