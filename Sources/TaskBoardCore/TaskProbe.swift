import Foundation

public enum TaskProbe {
    private static let maximumOutput = 256 * 1024

    public static func validHost(_ host: String) -> Bool {
        host.range(of: "^[A-Za-z0-9][A-Za-z0-9_.@-]*\\z", options: .regularExpression) != nil
    }

    public static func validJob(_ job: String) -> Bool {
        job.range(of: "^[1-9][0-9]*(_[0-9]+)?\\z", options: .regularExpression) != nil
    }

    public static func sample(_ source: TaskSource, logger: DebugLogger = .shared) throws -> TaskStatus {
        do {
            return try probe(source)
        } catch {
            logger.log(category: "probe", error.localizedDescription)
            throw error
        }
    }

    private static func probe(_ source: TaskSource) throws -> TaskStatus {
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
                         "-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=2",
                         "-o", "ControlMaster=no", "-o", "ControlPath=none"]
        if let identity { arguments += ["-o", "IdentitiesOnly=yes", "-i", identity] }
        let command = """
            export LC_ALL=C
            job='\(job)'
            queue=$(squeue -h -j "$job" -o '%i|%T|%M|%R' 2>&1) || {
                case "$queue" in
                    *"Invalid job id specified"*) queue='' ;;
                    *) printf '%s\\n' "$queue" >&2; exit 1 ;;
                esac
            }
            if [ -n "$queue" ]; then
                printf 'queue\\n%s\\n' "$queue"
            else
                printf 'accounting\\n'
                sacct -n -P -j "$job" -o JobID,JobIDRaw,State,Elapsed,ExitCode
            fi
            """
        let output = try run("/usr/bin/ssh", arguments + ["--", host, command], directory: "/")
        return try parseSlurm(String(decoding: output, as: UTF8.self), job: job)
    }

    public static func parseSlurm(_ output: String, job: String) throws -> TaskStatus {
        let lines = output.split(whereSeparator: \.isNewline)
        guard let modeIndex = lines.firstIndex(where: { $0 == "queue" || $0 == "accounting" }) else {
            throw TaskWatchError(message: "Slurm 返回了无法识别的输出。")
        }
        let accounting = lines[modeIndex] == "accounting"
        let row = lines.dropFirst(modeIndex + 1).map { line in
            line.split(separator: "|", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        }.compactMap { fields -> [String]? in
            guard fields.count >= 4, !fields[0].contains(".") else { return nil }
            if accounting, fields.count >= 5, !fields[4].isEmpty || validJob(fields[1]) {
                guard !fields[1].contains("."), fields[0] == job || fields[1] == job else { return nil }
                return Array(fields[1...4])
            }
            return fields[0] == job ? fields : nil
        }.last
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
        let result = try ProcessRunner.run(executable: executable, arguments: arguments, directory: directory)
        guard !result.timedOut else { throw TaskWatchError(message: "查询超时（15 秒）。") }
        guard result.exitCode == 0 else {
            let error = String(decoding: result.stderr, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
            throw TaskWatchError(message: error.isEmpty ? "查询退出码 \(result.exitCode)。" : error)
        }
        guard result.stdout.count <= maximumOutput else { throw TaskWatchError(message: "查询输出超过 256 KiB。") }
        return result.stdout
    }
}
