import CryptoKit
import Foundation

public struct TaskListResult: Sendable {
    public let tasks: [WatchedTask]
    public let corruptFiles: [String]
}

public final class TaskWatchStore: @unchecked Sendable {
    public static let shared = TaskWatchStore(directory: AppPaths.defaultBaseDirectory, historyStore: .shared)
    public let directory: URL
    public let tasksDirectory: URL
    public let samplesDirectory: URL
    public let lockURL: URL
    public let historyStore: TaskHistoryStore
    public let ioQueue = DispatchQueue(label: "dev.leap.taskboard.registry", qos: .utility)

    public init(directory: URL, historyStore: TaskHistoryStore) {
        self.directory = directory
        self.historyStore = historyStore
        tasksDirectory = directory.appendingPathComponent("Tasks", isDirectory: true)
        samplesDirectory = directory.appendingPathComponent("Samples", isDirectory: true)
        lockURL = directory.appendingPathComponent(".registry.lock")
    }

    private func withRegistryLock<T>(_ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: tasksDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: samplesDirectory, withIntermediateDirectories: true)
        return try FileLock.withLock(url: lockURL, label: "任务注册", body)
    }

    private func sampleURL(for task: WatchedTask) -> URL {
        samplesDirectory.appendingPathComponent("\(task.id)-\(task.generation.uuidString).json")
    }

    private func legacySampleURL(for id: String) -> URL {
        samplesDirectory.appendingPathComponent("\(id).json")
    }

    private func loadSampleUnlocked(for task: WatchedTask) -> TaskSample? {
        for url in [sampleURL(for: task), legacySampleURL(for: task.id)] {
            if let data = try? Data(contentsOf: url),
               let sample = try? JSONDecoder().decode(TaskSample.self, from: data),
               sample.generation == task.generation {
                return sample
            }
        }
        return nil
    }

    public static func validateTag(_ raw: String) throws -> String {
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

    public static func normalizeTag(_ raw: String?) -> String? {
        guard let raw,
              !raw.contains(where: { $0 == "\n" || $0 == "\r" || $0 == "\t" }) else {
            return nil
        }
        let trimmed = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, !trimmed.hasPrefix("-") else { return nil }
        return trimmed
    }

    @discardableResult
    public func register(name: String, source: TaskSource, tag: String? = nil) throws -> WatchedTask {
        let id = try SHA256.hash(data: source.canonicalIdentityData()).prefix(12)
            .map { String(format: "%02x", Int($0)) }.joined()
        let outcome: (task: WatchedTask, replaced: [(WatchedTask, TaskSample?)]) = try withRegistryLock {
            let matching = try listUnlocked().tasks.filter { $0.id == id || source.sameCommandIdentity(as: $0.source) }
            let replaced = matching.map { ($0, loadSampleUnlocked(for: $0)) }
            let task = WatchedTask(id: id, generation: UUID(), name: name, source: source,
                                   createdAt: Date(), tag: Self.normalizeTag(tag))
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.sortedKeys]
            try encoder.encode(task).write(to: tasksDirectory.appendingPathComponent("\(id).json"), options: .atomic)
            for (old, _) in replaced {
                if old.id != id {
                    try? FileManager.default.removeItem(at: tasksDirectory.appendingPathComponent("\(old.id).json"))
                }
                clearSamples(for: old)
            }
            return (task, replaced)
        }
        for (old, sample) in outcome.replaced {
            archive(old, sample: sample)
        }
        do {
            try historyStore.recordRegistration(outcome.task)
        } catch {
            FileHandle.standardError.write(Data("警告：任务已登记，但历史记录写入失败：\(error.localizedDescription)\n".utf8))
        }
        return outcome.task
    }

    private func clearSamples(for task: WatchedTask) {
        try? FileManager.default.removeItem(at: sampleURL(for: task))
        try? FileManager.default.removeItem(at: legacySampleURL(for: task.id))
    }

    private func archive(_ task: WatchedTask, sample: TaskSample?) {
        do {
            try historyStore.recordRemoval(task: task, sample: sample)
        } catch {
            FileHandle.standardError.write(Data("警告：任务已移出，但历史记录更新失败：\(error.localizedDescription)\n".utf8))
        }
    }

    @discardableResult
    public func updateTag(_ id: String, expectedGeneration: UUID? = nil, tag: String?) throws -> WatchedTask? {
        guard id.range(of: "^[0-9a-f]{24}$", options: .regularExpression) != nil else {
            throw TaskWatchError(message: "任务 ID 格式无效。")
        }
        let normalizedTag = Self.normalizeTag(tag)
        let updated: WatchedTask? = try withRegistryLock {
            let taskURL = tasksDirectory.appendingPathComponent("\(id).json")
            guard let data = try? Data(contentsOf: taskURL),
                  var task = try? JSONDecoder().decode(WatchedTask.self, from: data), task.id == id else {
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
        if let updated {
            do {
                try historyStore.updateTag(updated.tag, forGeneration: updated.generation)
            } catch {
                FileHandle.standardError.write(Data("警告：分类已更新，但历史记录同步失败：\(error.localizedDescription)\n".utf8))
            }
        }
        return updated
    }

    private func listUnlocked() throws -> TaskListResult {
        var tasks: [WatchedTask] = []
        var corrupt: [String] = []
        for url in try FileManager.default.contentsOfDirectory(at: tasksDirectory, includingPropertiesForKeys: nil)
            where url.pathExtension == "json" {
            guard let data = try? Data(contentsOf: url),
                  let task = try? JSONDecoder().decode(WatchedTask.self, from: data),
                  task.id == url.deletingPathExtension().lastPathComponent else {
                corrupt.append(url.lastPathComponent)
                continue
            }
            tasks.append(task)
        }
        tasks.sort { ($0.createdAt, $0.id) < ($1.createdAt, $1.id) }
        return TaskListResult(tasks: tasks, corruptFiles: corrupt.sorted())
    }

    public func listDetailed() throws -> TaskListResult {
        try withRegistryLock { try listUnlocked() }
    }

    public func list() throws -> [WatchedTask] { try listDetailed().tasks }

    public func loadSample(for task: WatchedTask) -> TaskSample? {
        (try? withRegistryLock { loadSampleUnlocked(for: task) }) ?? nil
    }

    @discardableResult
    public func saveSample(_ sample: TaskSample, for task: WatchedTask) throws -> Bool {
        try withRegistryLock {
            let taskURL = tasksDirectory.appendingPathComponent("\(task.id).json")
            guard let data = try? Data(contentsOf: taskURL),
                  let current = try? JSONDecoder().decode(WatchedTask.self, from: data),
                  current.generation == task.generation, sample.generation == task.generation else {
                return false
            }
            try JSONEncoder().encode(sample)
                .write(to: sampleURL(for: task), options: .atomic)
            return true
        }
    }

    @discardableResult
    public func remove(_ id: String, expectedGeneration: UUID? = nil) throws -> (task: WatchedTask, sample: TaskSample?)? {
        guard id.range(of: "^[0-9a-f]{24}$", options: .regularExpression) != nil else {
            throw TaskWatchError(message: "任务 ID 格式无效。")
        }
        let removed: (WatchedTask, TaskSample?)? = try withRegistryLock {
            let taskURL = tasksDirectory.appendingPathComponent("\(id).json")
            guard FileManager.default.fileExists(atPath: taskURL.path) else {
                if expectedGeneration != nil { return nil }
                throw TaskWatchError(message: "未找到任务 \(id)。")
            }
            let existingTask: WatchedTask?
            let existingSample: TaskSample?
            if let data = try? Data(contentsOf: taskURL),
               let task = try? JSONDecoder().decode(WatchedTask.self, from: data), task.id == id {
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
                clearSamples(for: existingTask)
                return (existingTask, existingSample)
            } else {
                try? FileManager.default.removeItem(at: legacySampleURL(for: id))
            }
            return nil
        }
        if let (task, sample) = removed {
            archive(task, sample: sample)
        }
        return removed
    }

    @discardableResult
    public func removeCompleted(ids: Set<String>? = nil) throws -> [(task: WatchedTask, sample: TaskSample?)] {
        let removed: [(WatchedTask, TaskSample?)] = try withRegistryLock {
            var collected: [(WatchedTask, TaskSample?)] = []
            for task in try listUnlocked().tasks where ids?.contains(task.id) ?? true {
                guard let sample = loadSampleUnlocked(for: task), sample.status.state == .completed else { continue }
                try FileManager.default.removeItem(at: tasksDirectory.appendingPathComponent("\(task.id).json"))
                clearSamples(for: task)
                collected.append((task, sample))
            }
            return collected
        }
        for (task, sample) in removed {
            archive(task, sample: sample)
        }
        return removed
    }

    @discardableResult
    public func cleanupOrphanedSamples() throws -> Int {
        try withRegistryLock {
            let registry = try listUnlocked()
            let keep = Set(registry.tasks.flatMap { [sampleURL(for: $0).lastPathComponent, "\($0.id).json"] })
            var removed = 0
            for file in try FileManager.default.contentsOfDirectory(at: samplesDirectory, includingPropertiesForKeys: nil) {
                let name = file.lastPathComponent
                guard name.range(of: #"^[a-f0-9]{24}(-[A-Fa-f0-9-]{36})?\.json$"#, options: .regularExpression) != nil,
                      !keep.contains(name), !registry.corruptFiles.contains(String(name.prefix(24)) + ".json") else { continue }
                try FileManager.default.removeItem(at: file)
                removed += 1
            }
            return removed
        }
    }

    public static func fileModificationDate(forPath path: String) -> Date? {
        let target = URL(fileURLWithPath: path).resolvingSymlinksInPath()
        return (try? FileManager.default.attributesOfItem(atPath: target.path))?[.modificationDate] as? Date
    }
}
