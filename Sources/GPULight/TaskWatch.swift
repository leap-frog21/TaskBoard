import CryptoKit
import Foundation
import SwiftUI

enum TaskState: String, Codable {
    case waiting, running, completed, failed, unknown

    var label: String {
        switch self {
        case .waiting: "等待"
        case .running: "进行中"
        case .completed: "完成"
        case .failed: "失败"
        case .unknown: "未知"
        }
    }

    var isTerminal: Bool { self == .completed || self == .failed }
}

struct TaskProgress: Codable {
    let done: Int64
    let total: Int64
    let unit: String?

    var fraction: Double? {
        guard total > 0, done >= 0, done <= total else { return nil }
        return Double(done) / Double(total)
    }
}

struct TaskStep: Codable {
    let name: String
    let state: TaskState
    var label: String? = nil
    var detail: String? = nil
    var progress: TaskProgress? = nil
}

struct TaskLink: Codable {
    let title: String
    let path: String
}

struct TaskStatus: Codable {
    let state: TaskState
    var phase: String? = nil
    var detail: String? = nil
    var progress: TaskProgress? = nil
    var steps: [TaskStep]? = nil
    var links: [TaskLink]? = nil

    var displaySteps: [TaskStep] {
        if let steps, !steps.isEmpty { return steps }
        return [TaskStep(name: phase ?? "任务进度", state: state, detail: detail, progress: progress)]
    }
}

enum TaskSource: Codable {
    case file(path: String)
    case command(executable: String, arguments: [String], directory: String)
    case slurm(host: String, job: String, identity: String?)

    var label: String {
        switch self {
        case .file(let path): "本机 · \(URL(fileURLWithPath: path).lastPathComponent)"
        case .command(let executable, _, _): "查询命令 · \(URL(fileURLWithPath: executable).lastPathComponent)"
        case .slurm(let host, let job, _): "\(host) · Slurm #\(job)"
        }
    }
}

struct WatchedTask: Codable, Identifiable {
    let id: String
    let generation: UUID
    let name: String
    let source: TaskSource
    let createdAt: Date
}

struct TaskSample: Codable {
    let generation: UUID
    let status: TaskStatus
    let sampledAt: Date
}

struct WatchedTaskState: Identifiable {
    let task: WatchedTask
    var sample: TaskSample?
    var error: String?
    var id: String { task.id }
}

struct TaskWatchError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

enum TaskWatchStore {
    private static let directory = URL.applicationSupportDirectory.appendingPathComponent("GPULight", isDirectory: true)
    static let tasks = directory.appendingPathComponent("Tasks", isDirectory: true)
    private static let samples = directory.appendingPathComponent("Samples", isDirectory: true)

    static func prepare() throws {
        try FileManager.default.createDirectory(at: tasks, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: samples, withIntermediateDirectories: true)
    }

    static func register(name: String, source: TaskSource) throws -> WatchedTask {
        try prepare()
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let id = try SHA256.hash(data: encoder.encode(source)).prefix(12)
            .map { String(format: "%02x", Int($0)) }.joined()
        let task = WatchedTask(id: id, generation: UUID(), name: name, source: source, createdAt: Date())
        try encoder.encode(task).write(to: tasks.appendingPathComponent("\(id).json"), options: .atomic)
        TaskHistoryStore.recordRegistration(task)
        return task
    }

    static func list() throws -> [WatchedTask] {
        try prepare()
        return try FileManager.default.contentsOfDirectory(at: tasks, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "json" }
            .compactMap { url -> WatchedTask? in
                guard let data = try? Data(contentsOf: url),
                      let task = try? JSONDecoder().decode(WatchedTask.self, from: data),
                      task.id == url.deletingPathExtension().lastPathComponent else { return nil }
                return task
            }
            .sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
    }

    static func loadSample(for task: WatchedTask) -> TaskSample? {
        guard let data = try? Data(contentsOf: samples.appendingPathComponent("\(task.id).json")),
              let sample = try? JSONDecoder().decode(TaskSample.self, from: data),
              sample.generation == task.generation else { return nil }
        return sample
    }

    static func saveSample(_ sample: TaskSample, for task: WatchedTask) throws {
        try JSONEncoder().encode(sample)
            .write(to: samples.appendingPathComponent("\(task.id).json"), options: .atomic)
    }

    static func remove(_ id: String) throws {
        guard id.range(of: "^[0-9a-f]{24}$", options: .regularExpression) != nil else {
            throw TaskWatchError(message: "任务 ID 格式无效。")
        }
        let taskURL = tasks.appendingPathComponent("\(id).json")
        if let data = try? Data(contentsOf: taskURL),
           let task = try? JSONDecoder().decode(WatchedTask.self, from: data) {
            TaskHistoryStore.recordRemoval(task: task, sample: loadSample(for: task))
        }
        try FileManager.default.removeItem(at: taskURL)
        try? FileManager.default.removeItem(at: samples.appendingPathComponent("\(id).json"))
    }
}

@MainActor
final class TaskMonitor: ObservableObject {
    @Published private(set) var entries: [WatchedTaskState] = []
    @Published private(set) var history: [TaskHistoryRecord] = []
    @Published private(set) var registryError: String?
    private var running: Set<UUID> = []
    private var timer: Timer?
    private var observer: DispatchSourceFileSystemObject?
    private let workers = OperationQueue()

    init() {
        workers.maxConcurrentOperationCount = 3
        refresh()
        let fd = open(TaskWatchStore.tasks.path, O_EVTONLY)
        if fd >= 0 {
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
            source.setEventHandler { [weak self] in
                Task { @MainActor in self?.refresh(newTasksOnly: true) }
            }
            source.setCancelHandler { close(fd) }
            observer = source
            source.resume()
        }
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    deinit {
        timer?.invalidate()
        observer?.cancel()
    }

    func reloadHistory() {
        history = TaskHistoryStore.load()
    }

    func remove(_ id: String) {
        do {
            try TaskWatchStore.remove(id)
            entries.removeAll { $0.id == id }
            reloadHistory()
            registryError = nil
        } catch {
            registryError = "移出失败 · \(error.localizedDescription)"
        }
    }

    func refresh(newTasksOnly: Bool = false) {
        let tasks: [WatchedTask]
        do {
            tasks = try TaskWatchStore.list()
            registryError = nil
        } catch {
            registryError = error.localizedDescription
            return
        }
        let existing = Dictionary(uniqueKeysWithValues: entries.map { ($0.task.generation, $0) })
        entries = tasks.map { task in
            existing[task.generation] ?? WatchedTaskState(task: task, sample: TaskWatchStore.loadSample(for: task))
        }
        TaskHistoryStore.syncActive(entries)
        reloadHistory()
        for entry in entries {
            let task = entry.task
            guard entry.sample?.status.state.isTerminal != true,
                  !newTasksOnly || existing[task.generation] == nil,
                  running.insert(task.generation).inserted else { continue }

            workers.addOperation { [weak self] in
                let result = Result { try TaskProbe.sample(task.source) }
                Task { @MainActor in self?.receive(result, for: task) }
            }
        }
    }

    private func receive(_ result: Result<TaskStatus, Error>, for task: WatchedTask) {
        running.remove(task.generation)
        guard let index = entries.firstIndex(where: { $0.task.generation == task.generation }) else { return }
        switch result {
        case .success(let status):
            let sample = TaskSample(generation: task.generation, status: status, sampledAt: Date())
            entries[index].sample = sample
            do {
                try TaskWatchStore.saveSample(sample, for: task)
                entries[index].error = nil
            } catch {
                entries[index].error = "状态已更新，缓存保存失败。"
            }
            TaskHistoryStore.recordSample(sample, for: task)
            reloadHistory()
        case .failure(let error):
            entries[index].error = error.localizedDescription
        }
    }
}

enum TaskWatchCLI {
    static let usage = """
        任务看板
        watch file PATH [--name NAME]
        watch slurm JOB --host HOST [--identity KEY_PATH] [--name NAME]
        watch command --name NAME -- /path/to/check-status [ARG ...]
        list
        unwatch ID

        状态文件或只读命令的 stdout 示例
        {"state":"running","phase":"上传分卷","progress":{"done":2,"total":6,"unit":"卷"}}
        state 支持 waiting、running、completed、failed、unknown。
        steps 可提供多行，每行包含 name、state 和可选 label、detail、progress。
        links 可提供多个 { "title": "...", "path": "..." }，路径使用本地绝对路径或 host:/path。
        """

    static func run(_ arguments: [String]) throws {
        switch arguments.first {
        case "watch":
            try register(Array(arguments.dropFirst()))
        case "list" where arguments.count == 1:
            for task in try TaskWatchStore.list() { print("\(task.id)\t\(task.name)\t\(task.source.label)") }
        case "unwatch" where arguments.count == 2:
            try TaskWatchStore.remove(arguments[1])
        case "--help", "-h":
            print(usage)
        default:
            throw TaskWatchError(message: usage)
        }
    }

    private static func register(_ arguments: [String]) throws {
        guard let type = arguments.first else { throw TaskWatchError(message: usage) }
        var options = Array(arguments.dropFirst())
        var command: [String] = []
        if let separator = options.firstIndex(of: "--") {
            guard type == "command" else { throw TaskWatchError(message: usage) }
            command = Array(options.dropFirst(separator + 1))
            options = Array(options.prefix(separator))
        }
        let value = type == "command" || options.isEmpty ? nil : options.removeFirst()
        var flags: [String: String] = [:]
        let supported: Set<String> = type == "slurm" ? ["--name", "--host", "--identity"] : ["--name"]
        while !options.isEmpty {
            let flag = options.removeFirst()
            guard supported.contains(flag), flags[flag] == nil, !options.isEmpty,
                  !options[0].isEmpty, !options[0].hasPrefix("--") else { throw TaskWatchError(message: usage) }
            flags[flag] = options.removeFirst()
        }

        let source: TaskSource
        let defaultName: String
        switch type {
        case "file":
            guard let value, !value.isEmpty else { throw TaskWatchError(message: usage) }
            let path = absolutePath(value)
            source = .file(path: path)
            defaultName = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        case "slurm":
            guard let value, TaskProbe.validJob(value), let host = flags["--host"], TaskProbe.validHost(host) else {
                throw TaskWatchError(message: usage)
            }
            source = .slurm(host: host, job: value, identity: flags["--identity"].map(absolutePath))
            defaultName = "Slurm #\(value)"
        case "command":
            guard let executable = command.first, !executable.isEmpty else { throw TaskWatchError(message: usage) }
            let path = absolutePath(executable)
            guard FileManager.default.isExecutableFile(atPath: path) else {
                throw TaskWatchError(message: "查询命令不可执行：\(path)")
            }
            source = .command(executable: path, arguments: Array(command.dropFirst()), directory: FileManager.default.currentDirectoryPath)
            defaultName = URL(fileURLWithPath: path).lastPathComponent
        default:
            throw TaskWatchError(message: usage)
        }
        let name = (flags["--name"] ?? defaultName).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw TaskWatchError(message: "任务名不能为空。") }
        let registered = try TaskWatchStore.register(name: name, source: source)
        print("已登记 \(registered.name) · \(registered.id)")
    }

    private static func absolutePath(_ value: String) -> String {
        URL(fileURLWithPath: (value as NSString).expandingTildeInPath).standardizedFileURL.path
    }
}
