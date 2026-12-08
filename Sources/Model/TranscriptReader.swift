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
        let size = (try? reader.url.resourceValues(forKeys: [.fileSizeKey]).fileSize).map(UInt64.init) ?? 0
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
            add(.user(text: text, imageCount: line.imageCount))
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
                items[items.count - 1] = ChatItem(id: items[items.count - 1].id, kind: .tools(previous + line.tools))
            } else {
                add(.tools(line.tools))
            }
        }
    }

    private func add(_ kind: ChatItemKind) {
        items.append(ChatItem(id: nextID, kind: kind))
        nextID += 1
    }
}
