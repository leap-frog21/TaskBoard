import AppKit
import Foundation
import SwiftUI
import UniformTypeIdentifiers

struct TaskHistoryRecord: Codable, Identifiable {
    let id: UUID
    let taskId: String
    var name: String
    var source: TaskSource
    let registeredAt: Date
    var lastUpdatedAt: Date
    var lastSampledAt: Date?
    var finishedAt: Date?
    var removedAt: Date?
    var finalState: TaskState
    var phase: String?
    var detail: String?
    var progress: TaskProgress?
    var links: [TaskLink]?
}

enum TaskHistoryStore {
    static let directory = URL.applicationSupportDirectory
        .appendingPathComponent("TaskBoard", isDirectory: true)
        .appendingPathComponent("History", isDirectory: true)
    static let fileURL = directory.appendingPathComponent("records.json")
    private static let lockURL = directory.appendingPathComponent(".lock")
    static let ioQueue = DispatchQueue(label: "dev.leap.taskboard.history", qos: .utility)

    static func prepare() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    }

    static func loadStrict() throws -> [TaskHistoryRecord] {
        try prepare()
        return try withLock {
            try readRecordsUnlocked()
        }
    }

    @discardableResult
    static func recordRegistration(_ task: WatchedTask, sample: TaskSample? = nil) throws -> [TaskHistoryRecord] {
        try mutate { records in
            if let index = records.firstIndex(where: { $0.id == task.generation }) {
                records[index].name = task.name
                records[index].source = task.source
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
    static func recordSample(_ sample: TaskSample, for task: WatchedTask) throws -> [TaskHistoryRecord] {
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
    static func recordRemoval(task: WatchedTask, sample: TaskSample?, at date: Date = Date()) throws -> [TaskHistoryRecord] {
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
    static func syncActive(_ entries: [(task: WatchedTask, sample: TaskSample?)]) throws -> [TaskHistoryRecord] {
        try mutate { records in
            for item in entries {
                if let index = records.firstIndex(where: { $0.id == item.task.generation }) {
                    records[index].name = item.task.name
                    records[index].source = item.task.source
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

    static func exportMarkdown(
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

    private static func makeRecord(for task: WatchedTask, sample: TaskSample?, removedAt: Date?) -> TaskHistoryRecord {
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
            links: nil
        )
    }

    private static func apply(_ sample: TaskSample, to record: inout TaskHistoryRecord) {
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
        if status.state.isTerminal && record.finishedAt == nil {
            record.finishedAt = sample.sampledAt
        }
    }

    private static func sorted(_ records: [TaskHistoryRecord]) -> [TaskHistoryRecord] {
        records.sorted {
            if $0.registeredAt != $1.registeredAt { return $0.registeredAt > $1.registeredAt }
            return $0.lastUpdatedAt > $1.lastUpdatedAt
        }
    }

    private static func readRecordsUnlocked() throws -> [TaskHistoryRecord] {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return []
        }
        let data = try Data(contentsOf: fileURL)
        return sorted(try decoder().decode([TaskHistoryRecord].self, from: data))
    }

    private static func withLock<T>(_ body: () throws -> T) throws -> T {
        try prepare()
        let fd = open(lockURL.path, O_CREAT | O_RDWR, 0o644)
        guard fd >= 0 else {
            throw TaskWatchError(message: "无法打开历史锁文件（errno \(errno)）。")
        }
        guard flock(fd, LOCK_EX) == 0 else {
            let code = errno
            close(fd)
            throw TaskWatchError(message: "无法获取历史文件锁（errno \(code)）。")
        }
        defer {
            flock(fd, LOCK_UN)
            close(fd)
        }
        return try body()
    }

    private static func mutate(_ update: (inout [TaskHistoryRecord]) -> Void) throws -> [TaskHistoryRecord] {
        try withLock {
            var records = try readRecordsUnlocked()
            update(&records)
            let ordered = sorted(records)
            let data = try encoder().encode(ordered)
            try data.write(to: fileURL, options: .atomic)
            return ordered
        }
    }

    private static func encoder() -> JSONEncoder {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        enc.dateEncodingStrategy = .iso8601
        return enc
    }

    private static func decoder() -> JSONDecoder {
        let dec = JSONDecoder()
        dec.dateDecodingStrategy = .iso8601
        return dec
    }
}

struct TaskHistoryView: View {
    let records: [TaskHistoryRecord]
    let activeGenerations: Set<UUID>
    let historyError: String?
    let onClose: () -> Void
    @State private var copiedLink: String?
    @State private var statusMessage: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Button(action: onClose) {
                    Label("返回", systemImage: "chevron.left")
                        .font(.system(size: 11, weight: .medium))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                Text("任务历史")
                    .font(.system(size: 13, weight: .bold))
                Spacer()
                Button(action: openHistoryDirectory) {
                    Image(systemName: "folder")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("在 Finder 中打开历史日志目录")

                Button(action: exportMarkdown) {
                    Image(systemName: "square.and.arrow.up")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .frame(width: 20, height: 20)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("导出 Markdown 历史摘要")
            }

            if let historyError {
                Label(historyError, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 10))
                    .foregroundStyle(.orange)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let statusMessage {
                Text(statusMessage)
                    .font(.system(size: 10))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }

            if records.isEmpty {
                VStack(spacing: 6) {
                    Spacer()
                    Text("暂无历史任务记录")
                        .font(.system(size: 12))
                        .foregroundStyle(.secondary)
                    Text("登记到任务看板的任务会自动保存在这里")
                        .font(.system(size: 10))
                        .foregroundStyle(.tertiary)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(records) { record in
                            historyCard(record)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func historyCard(_ record: TaskHistoryRecord) -> some View {
        let isActive = activeGenerations.contains(record.id) && record.removedAt == nil
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Circle()
                    .fill(stateColor(record.finalState))
                    .frame(width: 7, height: 7)
                Text(record.name)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                Text(record.finalState.label)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(stateColor(record.finalState))
            }

            Text(record.source.label)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .help(record.source.label)

            HStack(spacing: 8) {
                Text("登记 \(shortTime(record.registeredAt))")
                if let end = record.finishedAt ?? record.removedAt {
                    Text("\(record.finishedAt != nil ? "结束" : "移出") \(shortTime(end))")
                } else if isActive {
                    Text("监控中")
                        .foregroundStyle(.blue)
                }
            }
            .font(.system(size: 10, design: .monospaced))
            .foregroundStyle(.secondary)

            if let summary = summaryText(record) {
                Text(summary)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }

            if let links = record.links, !links.isEmpty {
                DisclosureGroup("日志与结果路径（\(links.count)）") {
                    VStack(alignment: .leading, spacing: 6) {
                        ForEach(Array(links.enumerated()), id: \.offset) { _, link in
                            Button {
                                if link.path.hasPrefix("/"), FileManager.default.fileExists(atPath: link.path) {
                                    NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: link.path)])
                                } else {
                                    NSPasteboard.general.clearContents()
                                    NSPasteboard.general.setString(link.path, forType: .string)
                                    copiedLink = link.path
                                }
                            } label: {
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(copiedLink == link.path ? "已复制 · \(link.title)" : link.title)
                                    Text(link.path)
                                        .font(.system(size: 10, design: .monospaced))
                                        .foregroundStyle(.secondary)
                                        .lineLimit(1)
                                }
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .help(link.path)
                        }
                    }
                    .padding(.top, 4)
                }
                .font(.system(size: 10))
            }
        }
        .padding(9)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.05)))
    }

    private func summaryText(_ record: TaskHistoryRecord) -> String? {
        var parts: [String] = []
        if let phase = record.phase, !phase.isEmpty {
            parts.append(phase)
        }
        if let progress = record.progress {
            let unit = progress.unit.map { " " + $0 } ?? ""
            parts.append("\(progress.done)/\(progress.total)\(unit)")
        }
        if let detail = record.detail, !detail.isEmpty {
            parts.append(detail)
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func shortTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateFormat = "MM-dd HH:mm"
        return formatter.string(from: date)
    }

    private func stateColor(_ state: TaskState) -> Color {
        switch state {
        case .waiting: .orange
        case .running: .blue
        case .completed: .green
        case .failed: .red
        case .unknown: .gray
        }
    }

    private func openHistoryDirectory() {
        do {
            try TaskHistoryStore.prepare()
            if !NSWorkspace.shared.open(TaskHistoryStore.directory) {
                statusMessage = "无法在 Finder 中打开历史目录。"
            }
        } catch {
            statusMessage = "准备历史目录失败：\(error.localizedDescription)"
        }
    }

    private func exportMarkdown() {
        let formatter = DateFormatter()
        formatter.dateFormat = "yyyy-MM-dd"
        let panel = NSSavePanel()
        panel.title = "导出任务历史"
        panel.nameFieldStringValue = "任务看板历史-\(formatter.string(from: Date())).md"
        if let mdType = UTType(filenameExtension: "md") {
            panel.allowedContentTypes = [mdType, .plainText]
        } else {
            panel.allowedContentTypes = [.plainText]
        }
        NSApp.activate(ignoringOtherApps: true)
        if panel.runModal() == .OK, let url = panel.url {
            let content = TaskHistoryStore.exportMarkdown(records: records, activeGenerations: activeGenerations)
            do {
                try content.write(to: url, atomically: true, encoding: .utf8)
                statusMessage = "已导出：\(url.lastPathComponent)"
            } catch {
                statusMessage = "导出失败：\(error.localizedDescription)"
            }
        }
    }
}
