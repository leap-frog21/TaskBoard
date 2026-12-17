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
        case .slurm(let host, let job, _): "Slurm #\(job) · \(host)"
        }
    }

    var typeName: String {
        switch self {
        case .file: "file"
        case .command: "command"
        case .slurm: "slurm"
        }
    }

    var hostSearchableText: String? {
        switch self {
        case .file: nil
        case .command(_, let arguments, _):
            arguments.isEmpty ? nil : arguments.joined(separator: " ")
        case .slurm(let host, _, _): host
        }
    }
}

struct WatchedTask: Codable, Identifiable {
    let id: String
    let generation: UUID
    let name: String
    let source: TaskSource
    let createdAt: Date
    var tag: String? = nil
}

struct TaskSample: Codable {
    let generation: UUID
    let status: TaskStatus
    let sampledAt: Date
}

struct WatchedTaskState: Identifiable {
    var task: WatchedTask
    var sample: TaskSample?
    var error: String?
    var id: String { task.id }
}

struct TaskWatchError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

enum TaskWatchStore {
    private static let directory = URL.applicationSupportDirectory.appendingPathComponent("TaskBoard", isDirectory: true)
    static let tasks = directory.appendingPathComponent("Tasks", isDirectory: true)
    private static let samples = directory.appendingPathComponent("Samples", isDirectory: true)
    private static let lockURL = directory.appendingPathComponent(".registry.lock")

    static func prepare() throws {
        try FileManager.default.createDirectory(at: tasks, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: samples, withIntermediateDirectories: true)
    }

    private static func withRegistryLock<T>(_ body: () throws -> T) throws -> T {
        try prepare()
        let fd = open(lockURL.path, O_CREAT | O_RDWR, 0o644)
        guard fd >= 0 else {
            throw TaskWatchError(message: "无法打开任务注册锁文件（errno \(errno)）。")
        }
        guard flock(fd, LOCK_EX) == 0 else {
            let code = errno
            close(fd)
            throw TaskWatchError(message: "无法获取任务注册锁（errno \(code)）。")
        }
        defer {
            flock(fd, LOCK_UN)
            close(fd)
        }
        return try body()
    }

    private static func sampleURL(for task: WatchedTask) -> URL {
        samples.appendingPathComponent("\(task.id)-\(task.generation.uuidString).json")
    }

    private static func legacySampleURL(for id: String) -> URL {
        samples.appendingPathComponent("\(id).json")
    }

    private static func loadSampleUnlocked(for task: WatchedTask) -> TaskSample? {
        for url in [sampleURL(for: task), legacySampleURL(for: task.id)] {
            if let data = try? Data(contentsOf: url),
               let sample = try? JSONDecoder().decode(TaskSample.self, from: data),
               sample.generation == task.generation {
                return sample
            }
        }
        return nil
    }

    static func validateTag(_ raw: String) throws -> String {
        if raw.contains(where: { $0 == "\n" || $0 == "\r" || $0 == "\t" }) {
            throw TaskWatchError(message: "标签不能包含换行或制表符。")
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else {
            throw TaskWatchError(message: "标签不能为空；如需清除请使用 --clear。")
        }
        guard !trimmed.hasPrefix("-") else {
            throw TaskWatchError(message: "无效标签「\(trimmed)」：不能以 - 开头；如需清除请使用 --clear。")
        }
        return trimmed
    }

    static func normalizeTag(_ raw: String?) -> String? {
        guard let raw,
              !raw.contains(where: { $0 == "\n" || $0 == "\r" || $0 == "\t" }) else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("-") else { return nil }
        return trimmed
    }

    static func register(name: String, source: TaskSource, tag: String? = nil) throws -> WatchedTask {
        let normalizedTag = normalizeTag(tag)
        let result: (task: WatchedTask, replaced: (WatchedTask, TaskSample?)?) = try withRegistryLock {
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            let id = try SHA256.hash(data: encoder.encode(source)).prefix(12)
                .map { String(format: "%02x", Int($0)) }.joined()
            let taskURL = tasks.appendingPathComponent("\(id).json")
            var replaced: (WatchedTask, TaskSample?)?
            if let oldData = try? Data(contentsOf: taskURL),
               let oldTask = try? JSONDecoder().decode(WatchedTask.self, from: oldData) {
                let oldSample = loadSampleUnlocked(for: oldTask)
                replaced = (oldTask, oldSample)
                try? FileManager.default.removeItem(at: sampleURL(for: oldTask))
                try? FileManager.default.removeItem(at: legacySampleURL(for: oldTask.id))
            }
            let task = WatchedTask(id: id, generation: UUID(), name: name, source: source, createdAt: Date(), tag: normalizedTag)
            try encoder.encode(task).write(to: taskURL, options: .atomic)
            return (task, replaced)
        }

        if let (oldTask, oldSample) = result.replaced {
            _ = try? TaskHistoryStore.recordRemoval(task: oldTask, sample: oldSample)
        }
        do {
            _ = try TaskHistoryStore.recordRegistration(result.task)
        } catch {
            FileHandle.standardError.write(Data("警告：任务已登记，但历史记录写入失败：\(error.localizedDescription)\n".utf8))
        }
        return result.task
    }

    @discardableResult
    static func updateTag(_ id: String, expectedGeneration: UUID? = nil, tag: String?) throws -> WatchedTask? {
        guard id.range(of: "^[0-9a-f]{24}$", options: .regularExpression) != nil else {
            throw TaskWatchError(message: "任务 ID 格式无效。")
        }
        let normalizedTag = normalizeTag(tag)
        return try withRegistryLock {
            let taskURL = tasks.appendingPathComponent("\(id).json")
            guard let data = try? Data(contentsOf: taskURL),
                  var task = try? JSONDecoder().decode(WatchedTask.self, from: data) else {
                if expectedGeneration != nil { return nil }
                throw TaskWatchError(message: "未找到任务 \(id)。")
            }
            if let expectedGeneration, task.generation != expectedGeneration {
                return nil
            }
            task.tag = normalizedTag
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(task).write(to: taskURL, options: .atomic)
            return task
        }
    }

    static func list() throws -> [WatchedTask] {
        try withRegistryLock {
            try FileManager.default.contentsOfDirectory(at: tasks, includingPropertiesForKeys: nil)
                .filter { $0.pathExtension == "json" }
                .compactMap { url -> WatchedTask? in
                    guard let data = try? Data(contentsOf: url),
                          let task = try? JSONDecoder().decode(WatchedTask.self, from: data),
                          task.id == url.deletingPathExtension().lastPathComponent else { return nil }
                    return task
                }
                .sorted { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
        }
    }

    static func loadSample(for task: WatchedTask) -> TaskSample? {
        (try? withRegistryLock { loadSampleUnlocked(for: task) }) ?? nil
    }

    @discardableResult
    static func saveSample(_ sample: TaskSample, for task: WatchedTask) throws -> Bool {
        try withRegistryLock {
            let taskURL = tasks.appendingPathComponent("\(task.id).json")
            guard let data = try? Data(contentsOf: taskURL),
                  let current = try? JSONDecoder().decode(WatchedTask.self, from: data),
                  current.generation == task.generation else {
                return false
            }
            try JSONEncoder().encode(sample)
                .write(to: sampleURL(for: task), options: .atomic)
            return true
        }
    }

    @discardableResult
    static func remove(_ id: String, expectedGeneration: UUID? = nil) throws -> (task: WatchedTask, sample: TaskSample?)? {
        guard id.range(of: "^[0-9a-f]{24}$", options: .regularExpression) != nil else {
            throw TaskWatchError(message: "任务 ID 格式无效。")
        }
        let removed: (WatchedTask, TaskSample?)? = try withRegistryLock {
            let taskURL = tasks.appendingPathComponent("\(id).json")
            guard FileManager.default.fileExists(atPath: taskURL.path) else {
                if expectedGeneration != nil { return nil }
                throw TaskWatchError(message: "未找到任务 \(id)。")
            }
            let existingTask: WatchedTask?
            let existingSample: TaskSample?
            if let data = try? Data(contentsOf: taskURL),
               let task = try? JSONDecoder().decode(WatchedTask.self, from: data) {
                if let expectedGeneration {
                    guard task.id == id, task.generation == expectedGeneration else {
                        return nil
                    }
                }
                existingTask = task
                existingSample = loadSampleUnlocked(for: task)
            } else {
                if expectedGeneration != nil {
                    throw TaskWatchError(message: "任务文件损坏或无法读取，已保留原文件，请先检查 Tasks/\(id).json。")
                }
                existingTask = nil
                existingSample = nil
            }
            try FileManager.default.removeItem(at: taskURL)
            if let existingTask {
                try? FileManager.default.removeItem(at: sampleURL(for: existingTask))
            }
            try? FileManager.default.removeItem(at: legacySampleURL(for: id))
            return existingTask.map { ($0, existingSample) }
        }
        if let (task, sample) = removed {
            do {
                _ = try TaskHistoryStore.recordRemoval(task: task, sample: sample)
            } catch {
                FileHandle.standardError.write(Data("警告：任务已移出，但历史记录更新失败：\(error.localizedDescription)\n".utf8))
            }
        }
        return removed
    }
}

@MainActor
final class TaskMonitor: ObservableObject {
    @Published private(set) var entries: [WatchedTaskState] = []
    @Published private(set) var history: [TaskHistoryRecord] = []
    @Published private(set) var registryError: String?
    @Published private(set) var historyError: String?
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
        TaskHistoryStore.ioQueue.async { [weak self] in
            let result = Result { try TaskHistoryStore.loadStrict() }
            Task { @MainActor [weak self] in
                self?.applyHistoryResult(result)
            }
        }
    }

    func remove(_ id: String, generation: UUID) {
        do {
            let removed = try TaskWatchStore.remove(id, expectedGeneration: generation)
            if removed != nil {
                entries.removeAll { $0.task.generation == generation }
                registryError = nil
                reloadHistory()
            } else {
                refresh(newTasksOnly: true)
            }
        } catch {
            registryError = "移出失败 · \(error.localizedDescription)"
        }
    }

    func setTag(_ id: String, generation: UUID, tag: String?) {
        do {
            if let updated = try TaskWatchStore.updateTag(id, expectedGeneration: generation, tag: tag) {
                if let index = entries.firstIndex(where: { $0.task.generation == generation }) {
                    entries[index].task = updated
                }
                registryError = nil
            } else {
                refresh(newTasksOnly: true)
            }
        } catch {
            registryError = "分类更新失败 · \(error.localizedDescription)"
        }
    }

    func refresh(newTasksOnly: Bool = false, force: Bool = false) {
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
            if var prev = existing[task.generation] {
                prev.task = task
                return prev
            }
            return WatchedTaskState(task: task, sample: TaskWatchStore.loadSample(for: task))
        }
        let activeSnapshot = entries.map { (task: $0.task, sample: $0.sample) }
        TaskHistoryStore.ioQueue.async { [weak self] in
            let result = Result { try TaskHistoryStore.syncActive(activeSnapshot) }
            Task { @MainActor [weak self] in
                self?.applyHistoryResult(result)
            }
        }
        for entry in entries {
            let task = entry.task
            let isNew = existing[task.generation] == nil
            guard shouldSample(entry, newTasksOnly: newTasksOnly, isNew: isNew, force: force),
                  running.insert(task.generation).inserted else { continue }

            workers.addOperation { [weak self] in
                let result = Result { try TaskProbe.sample(task.source) }
                Task { @MainActor in self?.receive(result, for: task) }
            }
        }
    }

    private func shouldSample(_ entry: WatchedTaskState, newTasksOnly: Bool, isNew: Bool, force: Bool) -> Bool {
        if newTasksOnly && !isNew { return false }
        guard let sample = entry.sample else { return true }
        if !sample.status.state.isTerminal { return true }
        switch entry.task.source {
        case .file(let path):
            guard let attrs = try? FileManager.default.attributesOfItem(atPath: path),
                  let mtime = attrs[.modificationDate] as? Date else {
                return false
            }
            return force || mtime > sample.sampledAt
        case .command, .slurm:
            return force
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
                let saved = try TaskWatchStore.saveSample(sample, for: task)
                if !saved {
                    refresh(newTasksOnly: true)
                    return
                }
                entries[index].error = nil
            } catch {
                entries[index].error = "状态已更新，缓存保存失败。"
            }
            TaskHistoryStore.ioQueue.async { [weak self] in
                let historyResult = Result { try TaskHistoryStore.recordSample(sample, for: task) }
                Task { @MainActor [weak self] in
                    self?.applyHistoryResult(historyResult)
                }
            }
        case .failure(let error):
            entries[index].error = error.localizedDescription
        }
    }

    private func applyHistoryResult(_ result: Result<[TaskHistoryRecord], Error>) {
        switch result {
        case .success(let records):
            history = records
            historyError = nil
        case .failure(let error):
            historyError = "历史读写失败 · \(error.localizedDescription)"
        }
    }
}

enum TaskWatchCLI {
    static let usage = """
        任务看板
        watch file PATH [--name NAME] [--tag TAG]
        watch slurm JOB --host HOST [--identity KEY_PATH] [--name NAME] [--tag TAG]
        watch command --name NAME [--tag TAG] -- /path/to/check-status [ARG ...]
        tag ID (TAG | --clear)
        list
        unwatch ID

        分类标签默认内置 lab（课题组）、hpc（超算）与 other（其他）；
        可在 ~/Library/Application Support/TaskBoard/config.json 的 categories 中自定义扩展页面。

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
        case "tag" where arguments.count == 3:
            let id = arguments[1]
            let raw = arguments[2]
            let newTag: String? = (raw == "--clear") ? nil : try TaskWatchStore.validateTag(raw)
            if let updated = try TaskWatchStore.updateTag(id, tag: newTag) {
                let tagText = updated.tag.map { " [\($0)]" } ?? "（自动识别）"
                print("已更新分类 \(updated.name) · \(updated.id)\(tagText)")
            }
        case "list" where arguments.count == 1:
            for task in try TaskWatchStore.list() {
                if let tag = task.tag, !tag.isEmpty {
                    print("\(task.id)\t\(task.name)\t\(task.source.label)\t[\(tag)]")
                } else {
                    print("\(task.id)\t\(task.name)\t\(task.source.label)")
                }
            }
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
        let supported: Set<String> = type == "slurm" ? ["--name", "--host", "--identity", "--tag"] : ["--name", "--tag"]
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
        let validatedTag = try flags["--tag"].map { try TaskWatchStore.validateTag($0) }
        let registered = try TaskWatchStore.register(name: name, source: source, tag: validatedTag)
        let tagSuffix = registered.tag.map { " [\($0)]" } ?? ""
        print("已登记 \(registered.name) · \(registered.id)\(tagSuffix)")
    }

    private static func absolutePath(_ value: String) -> String {
        URL(fileURLWithPath: (value as NSString).expandingTildeInPath).standardizedFileURL.path
    }
}
