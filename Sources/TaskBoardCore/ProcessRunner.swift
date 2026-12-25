import Foundation
import Darwin

public struct ProcessResult: Sendable {
    public let stdout: Data
    public let stderr: Data
    public let exitCode: Int32
    public let terminationSignal: Int32?
    public let timedOut: Bool
}

public enum ProcessRunner {
    public static func augmentedEnvironment(base: [String: String] = ProcessInfo.processInfo.environment) -> [String: String] {
        var result = base
        let paths = (base["PATH"]?.components(separatedBy: ":") ?? []).filter { !$0.isEmpty }
        let required = ["/opt/homebrew/bin", "/usr/local/bin", "\(NSHomeDirectory())/.local/bin",
                        "/usr/bin", "/bin", "/usr/sbin", "/sbin"]
        var seen = Set<String>()
        result["PATH"] = (paths + required).filter { seen.insert($0).inserted }.joined(separator: ":")
        return result
    }

    public static func run(
        executable: String, arguments: [String], directory: String = "/",
        timeoutSeconds: TimeInterval = 15, maxOutputBytes: Int = 256 * 1024,
        environment: [String: String]? = nil
    ) throws -> ProcessResult {
        let fm = FileManager.default
        let scratch = fm.temporaryDirectory.appendingPathComponent("TaskBoard-\(UUID())", isDirectory: true)
        try fm.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: scratch) }
        let out = scratch.appendingPathComponent("out")
        let err = scratch.appendingPathComponent("err")
        var isDirectory: ObjCBool = false
        let cwd = !directory.isEmpty && fm.fileExists(atPath: directory, isDirectory: &isDirectory)
            && isDirectory.boolValue ? directory : "/"

        func check(_ code: Int32) throws {
            if code != 0 { throw TaskWatchError(message: "\(executable): \(String(cString: strerror(code)))") }
        }
        var attr: posix_spawnattr_t?
        var actions: posix_spawn_file_actions_t?
        try check(posix_spawnattr_init(&attr))
        defer { posix_spawnattr_destroy(&attr) }
        try check(posix_spawn_file_actions_init(&actions))
        defer { posix_spawn_file_actions_destroy(&actions) }
        try check(posix_spawnattr_setflags(&attr, Int16(POSIX_SPAWN_SETPGROUP)))
        try check(posix_spawnattr_setpgroup(&attr, 0))
        try check(posix_spawn_file_actions_addopen(&actions, STDIN_FILENO, "/dev/null", O_RDONLY, 0))
        let flags = O_WRONLY | O_CREAT | O_TRUNC
        try check(posix_spawn_file_actions_addopen(&actions, STDOUT_FILENO, out.path, flags, 0o600))
        try check(posix_spawn_file_actions_addopen(&actions, STDERR_FILENO, err.path, flags, 0o600))
        #if compiler(>=6.2)
        if #available(macOS 26, *) {
            try check(posix_spawn_file_actions_addchdir(&actions, cwd))
        } else {
            try check(posix_spawn_file_actions_addchdir_np(&actions, cwd))
        }
        #else
        try check(posix_spawn_file_actions_addchdir_np(&actions, cwd))
        #endif

        let env = (environment ?? augmentedEnvironment()).map { "\($0.key)=\($0.value)" }
        let args = [executable] + arguments
        guard !(args + env).contains(where: { $0.utf8.contains(0) }) else {
            throw TaskWatchError(message: "命令参数不能包含空字符。")
        }
        var argv = args.map { strdup($0) } + [nil]
        var envp = env.map { strdup($0) } + [nil]
        defer {
            for pointer in argv + envp { free(pointer) }
        }
        var pid: pid_t = 0
        try check(posix_spawn(&pid, executable, &actions, &attr, &argv, &envp))
        let (status, timedOut) = Child(pid: pid).wait(timeout: timeoutSeconds)
        let signal = status & 0x7f
        func read(_ url: URL, limit: Int) throws -> Data {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            return try handle.read(upToCount: limit) ?? Data()
        }
        return try ProcessResult(
            stdout: read(out, limit: min(max(0, maxOutputBytes), Int.max - 1) + 1),
            stderr: read(err, limit: 4096),
            exitCode: signal == 0 ? (status >> 8) & 0xff : -1,
            terminationSignal: signal != 0 && signal != 0x7f ? signal : nil,
            timedOut: timedOut
        )
    }

    private final class Child: @unchecked Sendable {
        let pid: pid_t
        private let lock = NSLock()
        private let finished = DispatchSemaphore(value: 0)
        private var status: Int32 = 0
        private var reaped = false
        private var terminating = false

        init(pid: pid_t) { self.pid = pid }

        private func reap(blocking: Bool = false) {
            lock.lock()
            defer { lock.unlock() }
            guard !reaped, !terminating else { return }
            var result: pid_t
            repeat {
                result = waitpid(pid, &status, blocking ? 0 : WNOHANG)
            } while result == -1 && errno == EINTR
            if result == pid || (result == -1 && errno == ECHILD) {
                reaped = true
                finished.signal()
            }
        }

        func wait(timeout: TimeInterval) -> (Int32, Bool) {
            let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: .global(qos: .utility))
            source.setEventHandler { [self] in reap() }
            source.resume()
            defer { source.cancel() }
            reap()
            if finished.wait(timeout: .now() + max(0, timeout)) == .timedOut {
                lock.lock()
                if reaped { lock.unlock(); return (status, false) }
                // Keep the leader unreaped through the grace period to reserve its
                // process group ID even if only a grandchild ignores SIGTERM.
                terminating = true
                kill(-pid, SIGTERM)
                lock.unlock()
                Thread.sleep(forTimeInterval: 0.25)
                lock.lock()
                if !reaped { kill(-pid, SIGKILL) }
                terminating = false
                lock.unlock()
                reap()
                if finished.wait(timeout: .now() + 2) == .timedOut { reap(blocking: true) }
                return (status, true)
            }
            return (status, false)
        }
    }
}
