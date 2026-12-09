import Foundation

/// Reads a growing file line by line, returning only the lines appended since the last call.
struct LineReader: Sendable {
    let url: URL
    private(set) var offset: UInt64 = 0
    private var pending = Data()

    init(url: URL) {
        self.url = url
    }

    /// The file's size as it is on disk now. Read from the file system each time: a URL keeps its resource values
    /// in a cache that is only emptied by the main run loop, so off the main thread it would never see the file grow.
    var currentFileSize: UInt64 {
        (try? FileManager.default.attributesOfItem(atPath: url.path)[.size] as? NSNumber)?.uint64Value ?? 0
    }

    /// Returns the complete new lines, or nil when the file was truncated and must be read again from the start.
    mutating func readNewLines(fileSize: UInt64) -> [Data]? {
        if fileSize < offset {
            offset = 0
            pending = Data()
            return nil
        }
        guard fileSize > offset else {
            return []
        }
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return []
        }
        defer { try? handle.close() }

        do {
            try handle.seek(toOffset: offset)
            guard let chunk = try handle.readToEnd(), !chunk.isEmpty else {
                return []
            }
            offset += UInt64(chunk.count)
            pending.append(chunk)
        } catch {
            return []
        }

        var lines: [Data] = []
        var start = pending.startIndex
        while let newline = pending[start...].firstIndex(of: 0x0A) {
            if newline > start {
                lines.append(pending[start..<newline])
            }
            start = pending.index(after: newline)
        }
        pending = Data(pending[start...])
        return lines
    }
}
