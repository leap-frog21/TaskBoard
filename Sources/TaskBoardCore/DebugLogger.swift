import Foundation

public final class DebugLogger: @unchecked Sendable {
    public static let shared = DebugLogger(url: AppPaths.defaultBaseDirectory.appendingPathComponent("ssh_debug.log"))
    private let queue = DispatchQueue(label: "dev.leap.taskboard.logger", qos: .utility)
    private let url: URL
    private let maxBytes: Int
    private lazy var formatter: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"
        return formatter
    }()

    public init(url: URL, maxBytes: Int = 512 * 1024) {
        self.url = url
        self.maxBytes = max(0, maxBytes)
    }

    public func log(category: String, _ message: String) {
        queue.async { [self] in
            let line = "\(formatter.string(from: Date())) [\(category)] \(message)\n"
            try? append(Data(line.utf8))
        }
    }

    public func flush() { queue.sync {} }

    private func append(_ data: Data) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(url.path, O_CREAT | O_WRONLY | O_APPEND, 0o644)
        guard fd >= 0 else { return }
        defer { close(fd) }
        data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let count = write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if count < 0 && errno == EINTR { continue }
                guard count > 0 else { break }
                offset += count
            }
        }
        let size = lseek(fd, 0, SEEK_END)
        guard maxBytes > 0, size > Int64(maxBytes) else { return }
        let keepBytes = Int64(max(1, maxBytes / 2))
        let handle = try FileHandle(forReadingFrom: url)
        defer { try? handle.close() }
        let startOffset = size > keepBytes ? UInt64(size - keepBytes) : 0
        try handle.seek(toOffset: startOffset)
        let tail = try handle.readToEnd() ?? Data()
        let trimmed: Data
        if let newline = tail.firstIndex(of: 10), tail.index(after: newline) < tail.endIndex {
            trimmed = Data(tail[tail.index(after: newline)...])
        } else {
            trimmed = tail
        }
        try trimmed.write(to: url, options: .atomic)
    }
}
