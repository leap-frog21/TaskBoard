import Foundation

public struct TaskHistoryRecord: Codable, Identifiable, Equatable, Sendable {
    public let id: UUID
    public let taskId: String
    public var name: String
    public var source: TaskSource
    public let registeredAt: Date
    public var lastUpdatedAt: Date
    public var lastSampledAt: Date?
    public var finishedAt: Date?
    public var removedAt: Date?
    public var finalState: TaskState
    public var phase: String?
    public var detail: String?
    public var progress: TaskProgress?
    public var links: [TaskLink]?
    public var tag: String? = nil

    public init(
        id: UUID,
        taskId: String,
        name: String,
        source: TaskSource,
        registeredAt: Date,
        lastUpdatedAt: Date,
        lastSampledAt: Date? = nil,
        finishedAt: Date? = nil,
        removedAt: Date? = nil,
        finalState: TaskState,
        phase: String? = nil,
        detail: String? = nil,
        progress: TaskProgress? = nil,
        links: [TaskLink]? = nil,
        tag: String? = nil
    ) {
        self.id = id
        self.taskId = taskId
        self.name = name
        self.source = source
        self.registeredAt = registeredAt
        self.lastUpdatedAt = lastUpdatedAt
        self.lastSampledAt = lastSampledAt
        self.finishedAt = finishedAt
        self.removedAt = removedAt
        self.finalState = finalState
        self.phase = phase
        self.detail = detail
        self.progress = progress
        self.links = links
        self.tag = tag
    }
}

public final class TaskHistoryStore: @unchecked Sendable {
    public static let shared = TaskHistoryStore(directory: AppPaths.defaultBaseDirectory
        .appendingPathComponent("History", isDirectory: true))
    public let directory: URL
    public let fileURL: URL
    public let lockURL: URL
    public let ioQueue = DispatchQueue(label: "dev.leap.taskboard.history", qos: .utility)

    public init(directory: URL) {
        self.directory = directory
        fileURL = directory.appendingPathComponent("records.json")
        lockURL = directory.appendingPathComponent(".lock")
    }

    @discardableResult
    public func updateTag(_ tag: String?, forGeneration generation: UUID) throws -> [TaskHistoryRecord] {
        try mutate { records in
            if let index = records.firstIndex(where: { $0.id == generation }) {
                records[index].tag = tag
            }
        }
    }

    public func loadStrict() throws -> [TaskHistoryRecord] {
        return try FileLock.withLock(url: lockURL, label: "历史") {
            try readRecordsUnlocked()
        }
    }

    @discardableResult
    public func recordRegistration(_ task: WatchedTask, sample: TaskSample? = nil) throws -> [TaskHistoryRecord] {
        try mutate { records in
            if let index = records.firstIndex(where: { $0.id == task.generation }) {
                records[index].name = task.name
                records[index].source = task.source
                records[index].tag = task.tag
                if let sample {
                    apply(sample, to: &records[index])
                }
            } else {
                var record = makeRecord(for: task, sample: sample, removedAt: nil)
                if let sample {
                    apply(sample, to: &record)
                }
                records.append(record)
            }
        }
    }

    @discardableResult
    public func recordSample(_ sample: TaskSample, for task: WatchedTask) throws -> [TaskHistoryRecord] {
        try mutate { records in
            if let index = records.firstIndex(where: { $0.id == task.generation }) {
                apply(sample, to: &records[index])
            } else {
                var record = makeRecord(for: task, sample: sample, removedAt: nil)
                apply(sample, to: &record)
                records.append(record)
            }
        }
    }

    @discardableResult
    public func recordRemoval(task: WatchedTask, sample: TaskSample?, at date: Date = Date()) throws -> [TaskHistoryRecord] {
        try mutate { records in
            if let index = records.firstIndex(where: { $0.id == task.generation }) {
                if let sample {
                    apply(sample, to: &records[index])
                }
                records[index].removedAt = records[index].removedAt ?? date
                records[index].lastUpdatedAt = max(records[index].lastUpdatedAt, date)
            } else {
                var record = makeRecord(for: task, sample: sample, removedAt: date)
                if let sample {
                    apply(sample, to: &record)
                }
                record.lastUpdatedAt = max(record.lastUpdatedAt, date)
                records.append(record)
            }
        }
    }

    @discardableResult
    public func syncActive(_ entries: [(task: WatchedTask, sample: TaskSample?)]) throws -> [TaskHistoryRecord] {
        try mutate { records in
            for item in entries {
                if let index = records.firstIndex(where: { $0.id == item.task.generation }) {
                    records[index].name = item.task.name
                    records[index].source = item.task.source
                    records[index].tag = item.task.tag
                    if let sample = item.sample {
                        apply(sample, to: &records[index])
                    }
                } else {
                    var record = makeRecord(for: item.task, sample: item.sample, removedAt: nil)
                    if let sample = item.sample {
                        apply(sample, to: &record)
                    }
                    records.append(record)
                }
            }
        }
    }

    public static func exportMarkdown(
        records: [TaskHistoryRecord],
        activeGenerations: Set<UUID>,
        exportedAt: Date = Date()
    ) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "zh_CN")
        formatter.dateFormat = "yyyy-MM-dd HH:mm:ss"

        var lines: [String] = [
            "# 任务看板历史记录",
            "",
            "导出时间：\(formatter.string(from: exportedAt))",
            "记录总数：\(records.count)",
            ""
        ]

        if records.isEmpty {
            lines.append("暂无历史任务记录。")
            return lines.joined(separator: "\n") + "\n"
        }

        for record in sorted(records) {
            lines.append("## \(record.name)（\(record.finalState.label)）")
            lines.append("")
            lines.append("- **来源**：\(record.source.label)")
            if let tag = record.tag, !tag.isEmpty {
                lines.append("- **分类**：\(tag)")
            }
            lines.append("- **登记时间**：\(formatter.string(from: record.registeredAt))")
            if let finishedAt = record.finishedAt {
                lines.append("- **结束时间**：\(formatter.string(from: finishedAt))")
            }
            if let removedAt = record.removedAt {
                lines.append("- **移出时间**：\(formatter.string(from: removedAt))")
            } else if activeGenerations.contains(record.id) {
                lines.append("- **看板状态**：仍在看板中")
            } else {
                lines.append("- **看板状态**：已不在看板中")
            }
            if let phase = record.phase, !phase.isEmpty {
                lines.append("- **阶段**：\(phase)")
            }
            if let progress = record.progress {
                let unit = progress.unit.map { " " + $0 } ?? ""
                lines.append("- **进度**：\(progress.done) / \(progress.total)\(unit)")
            }
            if let detail = record.detail, !detail.isEmpty {
                lines.append("- **说明**：\(detail)")
            }
            if let links = record.links, !links.isEmpty {
                lines.append("- **日志与结果路径**：")
                for link in links {
                    lines.append("  - \(link.title)：`\(link.path)`")
                }
            }
            lines.append("")
        }
        return lines.joined(separator: "\n")
    }

    private func makeRecord(for task: WatchedTask, sample: TaskSample?, removedAt: Date?) -> TaskHistoryRecord {
        TaskHistoryRecord(
            id: task.generation,
            taskId: task.id,
            name: task.name,
            source: task.source,
            registeredAt: task.createdAt,
            lastUpdatedAt: sample?.sampledAt ?? task.createdAt,
            lastSampledAt: nil,
            finishedAt: nil,
            removedAt: removedAt,
            finalState: .unknown,
            phase: nil,
            detail: nil,
            progress: nil,
            links: nil,
            tag: task.tag
        )
    }

    private func apply(_ sample: TaskSample, to record: inout TaskHistoryRecord) {
        guard sample.generation == record.id else { return }
        if let previous = record.lastSampledAt, sample.sampledAt < previous {
            return
        }
        let status = sample.status
        record.lastSampledAt = sample.sampledAt
        record.finalState = status.state
        record.phase = status.phase ?? status.steps?.last(where: { $0.state == .running || $0.state == .failed })?.name
            ?? status.steps?.last?.name
        record.detail = status.detail ?? status.steps?.last(where: { $0.detail != nil })?.detail
        record.progress = status.progress ?? status.steps?.last(where: { $0.progress != nil })?.progress
        if let links = status.links, !links.isEmpty {
            record.links = links
        }
        record.lastUpdatedAt = max(record.lastUpdatedAt, sample.sampledAt)
        record.finishedAt = status.state.isTerminal ? (record.finishedAt ?? sample.sampledAt) : nil
    }

    private static func sorted(_ records: [TaskHistoryRecord]) -> [TaskHistoryRecord] {
        records.sorted {
            if $0.registeredAt != $1.registeredAt { return $0.registeredAt > $1.registeredAt }
            return $0.lastUpdatedAt > $1.lastUpdatedAt
        }
    }

    private func readRecordsUnlocked() throws -> [TaskHistoryRecord] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return []
        }
        let data = try Data(contentsOf: fileURL)
        return Self.sorted(try decoder().decode([TaskHistoryRecord].self, from: data))
    }

    private func mutate(_ update: (inout [TaskHistoryRecord]) -> Void) throws -> [TaskHistoryRecord] {
        try FileLock.withLock(url: lockURL, label: "历史") {
            let existingRecords = try readRecordsUnlocked()
            var records = existingRecords
            update(&records)
            // ISO 8601 history stores whole seconds. Compare at persisted precision.
            for index in records.indices {
                records[index].lastUpdatedAt = Self.seconds(records[index].lastUpdatedAt)
                records[index].lastSampledAt = records[index].lastSampledAt.map(Self.seconds)
                records[index].finishedAt = records[index].finishedAt.map(Self.seconds)
                records[index].removedAt = records[index].removedAt.map(Self.seconds)
            }
            let ordered = Self.sorted(records)
            guard ordered != existingRecords else { return ordered }
            let data = try encoder().encode(ordered)
            try data.write(to: fileURL, options: .atomic)
            return ordered
        }
    }

    private static func seconds(_ date: Date) -> Date {
        Date(timeIntervalSince1970: floor(date.timeIntervalSince1970))
    }

    private func encoder() -> JSONEncoder {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        return enc
    }

    private func decoder() -> JSONDecoder {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return dec
    }
}
