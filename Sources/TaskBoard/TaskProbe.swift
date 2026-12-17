import Foundation

enum TaskProbe {
    private static let maximumOutput = 256 * 1024

    static func validHost(_ host: String) -> Bool {
        host.range(of: "^[A-Za-z0-9][A-Za-z0-9_.@-]*$", options: .regularExpression) != nil
    }

    static func validJob(_ job: String) -> Bool {
        job.range(of: "^[1-9][0-9]*$", options: .regularExpression) != nil
    }

    static func sample(_ source: TaskSource) throws -> TaskStatus {
        switch source {
        case .file(let path):
            let file = URL(fileURLWithPath: path).resolvingSymlinksInPath()
            guard try file.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                throw TaskWatchError(message: "状态来源需要是普通文件。")
            }
            let handle = try FileHandle(forReadingFrom: file)
            defer { try? handle.close() }
            return try decode(handle.read(upToCount: maximumOutput + 1) ?? Data())
        case .command(let executable, let arguments, let directory):
            return try decode(run(executable, arguments, directory: directory))
        case .slurm(let host, let job, let identity):
            return try querySlurm(host: host, job: job, identity: identity)
        }
    }

    private static func decode(_ data: Data) throws -> TaskStatus {
        guard data.count <= maximumOutput else { throw TaskWatchError(message: "状态 JSON 超过 256 KiB。") }
        do {
            let status = try JSONDecoder().decode(TaskStatus.self, from: data)
            guard !status.displaySteps.contains(where: { $0.progress != nil && $0.progress?.fraction == nil }) else {
                throw TaskWatchError(message: "进度需要满足 0 ≤ done ≤ total，且 total 大于 0。")
            }
            return status
        } catch let error as TaskWatchError {
            throw error
        } catch {
            throw TaskWatchError(message: "状态 JSON 无法解析。请检查 state、steps 和 progress 字段。")
        }
    }

    private static func querySlurm(host: String, job: String, identity: String?) throws -> TaskStatus {
        guard validHost(host), validJob(job) else { throw TaskWatchError(message: "Slurm 主机或作业 ID 无效。") }
        var arguments = ["-n", "-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8",
                         "-o", "ControlMaster=no", "-o", "ControlPath=none"]
        if let identity { arguments += ["-o", "IdentitiesOnly=yes", "-i", identity] }
        let command = """
            export LC_ALL=C
            job='\(job)'
            queue=$(squeue -h -j "$job" -o '%i|%T|%M|%R' 2>/dev/null)
            if [ -n "$queue" ]; then
                printf 'queue\\n%s\\n' "$queue"
            else
                printf 'accounting\\n'
                sacct -n -P -j "$job" -o JobIDRaw,State,Elapsed,ExitCode
            fi
            """
        let output = try run("/usr/bin/ssh", arguments + [host, command], directory: "/")
        return try parseSlurm(String(decoding: output, as: UTF8.self), job: job)
    }

    static func parseSlurm(_ output: String, job: String) throws -> TaskStatus {
        let lines = output.split(whereSeparator: \.isNewline)
        guard let modeIndex = lines.firstIndex(where: { $0 == "queue" || $0 == "accounting" }) else {
            throw TaskWatchError(message: "Slurm 返回了无法识别的输出。")
        }
        let accounting = lines[modeIndex] == "accounting"
        let row = lines.dropFirst(modeIndex + 1).map { line in
            line.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        }.last { $0.count >= 4 && $0[0] == job }
        guard let row else {
            return TaskStatus(state: .unknown, phase: "Slurm 作业", detail: "等待调度记录")
        }
        let rawState = row[1].split(whereSeparator: { $0.isWhitespace || $0 == "+" }).first.map(String.init) ?? ""
        let state: TaskState
        switch rawState {
        case "PENDING", "CONFIGURING", "SUSPENDED", "STOPPED", "REQUEUED", "REQUEUE_HOLD", "RESIZING":
            state = .waiting
        case "RUNNING", "COMPLETING", "SIGNALING", "STAGE_OUT":
            state = .running
        case "COMPLETED" where accounting && !row[3].isEmpty:
            state = row[3] == "0:0" ? .completed : .failed
        case "FAILED", "CANCELLED", "TIMEOUT", "OUT_OF_MEMORY", "BOOT_FAIL", "NODE_FAIL", "DEADLINE", "REVOKED":
            state = accounting ? .failed : .unknown
        default:
            state = .unknown
        }
        let detail = [
            row[1],
            row[2].isEmpty ? "" : "运行时长 \(row[2])",
            row[3].isEmpty ? "" : (accounting ? "退出码 \(row[3])" : row[3])
        ].filter { !$0.isEmpty }.joined(separator: " · ")
        return TaskStatus(state: state, phase: "Slurm 作业", detail: detail)
    }

    private static func run(_ executable: String, _ arguments: [String], directory: String) throws -> Data {
        // Redirect to files so an inherited pipe in a child process cannot stall status collection.
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent("TaskBoard-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: scratch) }
        let outputURL = scratch.appendingPathComponent("out")
        let errorURL = scratch.appendingPathComponent("err")
        try Data().write(to: outputURL)
        try Data().write(to: errorURL)
        let stdout = try FileHandle(forUpdating: outputURL)
        defer { try? stdout.close() }
        let stderr = try FileHandle(forUpdating: errorURL)
        defer { try? stderr.close() }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        process.currentDirectoryURL = URL(fileURLWithPath: directory, isDirectory: true)
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdout
        process.standardError = stderr
        let finished = DispatchSemaphore(value: 0)
        process.terminationHandler = { _ in finished.signal() }
        try process.run()
        if finished.wait(timeout: .now() + 15) == .timedOut {
            if process.isRunning { kill(process.processIdentifier, SIGKILL) }
            throw TaskWatchError(message: "查询超时（15 秒）。")
        }
        guard process.terminationStatus == 0 else {
            try stderr.seek(toOffset: 0)
            let error = String(decoding: try stderr.read(upToCount: 512) ?? Data(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw TaskWatchError(message: error.isEmpty ? "查询退出码 \(process.terminationStatus)。" : error)
        }
        try stdout.seek(toOffset: 0)
        let data = try stdout.read(upToCount: maximumOutput + 1) ?? Data()
        guard data.count <= maximumOutput else { throw TaskWatchError(message: "查询输出超过 256 KiB。") }
        return data
    }
}
