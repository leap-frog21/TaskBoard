import Foundation

public enum AppPaths {
    public static var defaultBaseDirectory: URL {
        URL.applicationSupportDirectory.appendingPathComponent("TaskBoard", isDirectory: true)
    }
}

public enum FileLock {
    public static func withLock<T>(url: URL, label: String, _ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let fd = open(url.path, O_CREAT | O_RDWR, 0o644)
        guard fd >= 0 else { throw TaskWatchError(message: "无法打开\(label)锁文件（errno \(errno)）。") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX) == 0 else { throw TaskWatchError(message: "无法获取\(label)锁（errno \(errno)）。") }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }
}
