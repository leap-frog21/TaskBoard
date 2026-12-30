import AppKit
import SwiftUI
import TaskBoardCore

import UniformTypeIdentifiers

struct TaskHistoryView: View {
    let records: [TaskHistoryRecord]
    let activeGenerations: Set<UUID>
    let categories: [TaskCategoryConfig]
    let inPinnedWindow: Bool
    var allowsWindowDrag: Bool = false
    let rewatchMessage: String?
    let onRewatch: (TaskHistoryRecord) -> Void
    let historyError: String?
    let onClose: () -> Void
    @State private var searchText = ""
    @State private var filter: Filter = .all
    private enum Filter: String, CaseIterable {
        case all = "全部", active = "进行中", completed = "完成", failed = "失败"
    }

    private func category(_ record: TaskHistoryRecord) -> String? {
        guard let rawTag = record.tag?.trimmingCharacters(in: .whitespacesAndNewlines), !rawTag.isEmpty else {
            return nil
        }
        let lowered = rawTag.lowercased()
        if lowered == BoardConfig.otherCategoryID || rawTag == "其他" { return "其他" }
        if let byID = categories.first(where: { $0.id.lowercased() == lowered }) { return byID.title }
        if let byTitle = categories.first(where: { $0.title.lowercased() == lowered }) { return byTitle.title }
        if let byAlias = categories.first(where: { $0.matchesAliasTag(lowered) }) { return byAlias.title }
        return rawTag
    }

    private var filtered: [TaskHistoryRecord] {
        records.filter { record in
            switch filter {
            case .all: break
            case .active: guard activeGenerations.contains(record.id), !record.finalState.isTerminal else { return false }
            case .completed: guard record.finalState == .completed else { return false }
            case .failed: guard record.finalState == .failed else { return false }
            }
            return searchText.isEmpty || [record.name, record.source.label, record.tag ?? "", category(record) ?? ""]
                .contains { $0.localizedCaseInsensitiveContains(searchText) }
        }
    }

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
                HStack(spacing: 6) {
                    Text("任务历史")
                        .font(.system(size: 13, weight: .bold))
                    Spacer(minLength: 4)
                }
                .frame(maxWidth: .infinity, minHeight: 22)
                .contentShape(Rectangle())
                .overlay {
                    if allowsWindowDrag {
                        WindowDragHandle(tooltip: "按住拖动窗口位置")
                    }
                }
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

            HStack {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                TextField("搜索任务名、来源或分类…", text: $searchText).textFieldStyle(.plain)
                if !searchText.isEmpty {
                    Button { searchText = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain).help("清除搜索")
                }
            }
            .font(.caption)
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .boardGlassCard(cornerRadius: 10)
            HStack(spacing: 4) {
                ForEach(Filter.allCases, id: \.self) { item in
                    Button { filter = item } label: {
                        Text(item.rawValue).font(.caption).padding(.horizontal, 8).padding(.vertical, 3)
                            .background((item == filter ? Color.accentColor : .secondary).opacity(item == filter ? 0.22 : 0.08), in: Capsule())
                    }.buttonStyle(.plain)
                }
            }
            if let historyError {
                Label(historyError, systemImage: "exclamationmark.triangle")
                    .font(.system(size: 10))
                    .foregroundStyle(BoardPalette.warning)
                    .lineLimit(2).help(historyError)
            }

            if let statusMessage = rewatchMessage ?? statusMessage {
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
                        ForEach(filtered) { record in
                            historyCard(record)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(maxHeight: inPinnedWindow ? .infinity : nil)
                .overlay { if filtered.isEmpty { Text("没有匹配的任务").foregroundStyle(.secondary) } }
            }
        }
    }

    private func historyCard(_ record: TaskHistoryRecord) -> some View {
        let isActive = activeGenerations.contains(record.id) && record.removedAt == nil
        return VStack(alignment: .leading, spacing: 5) {
            HStack(spacing: 6) {
                Circle()
                    .fill(record.finalState.tintColor)
                    .frame(width: 7, height: 7)
                Text(record.name)
                    .font(.system(size: 12, weight: .semibold))
                    .lineLimit(1)
                Spacer()
                Text(record.finalState.label)
                    .font(.system(size: 10, weight: .semibold))
                    .foregroundStyle(record.finalState.tintColor)
            }

            Text(record.source.label)
                .font(.system(size: 10))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .help(record.source.label)

            HStack(spacing: 8) {
                Text("登记 \(BoardDateFormatters.shortTime.string(from: record.registeredAt))")
                if let end = record.finishedAt ?? record.removedAt {
                    Text("\(record.finishedAt != nil ? "结束" : "移出") \(BoardDateFormatters.shortTime.string(from: end))")
                } else if isActive {
                    Text("监控中")
                        .foregroundStyle(BoardPalette.running)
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
                TaskLinksDisclosureView(links: links)
            }
            let categoryTitle = category(record)
            if categoryTitle != nil || !isActive {
                HStack {
                    if let title = categoryTitle {
                        Text(title).lineLimit(1).padding(.horizontal, 6).padding(.vertical, 1.5)
                            .background(.quaternary, in: Capsule())
                    }
                    Spacer()
                    if !isActive {
                        Button { onRewatch(record) } label: {
                            Label("重新监控", systemImage: "arrow.counterclockwise")
                        }.controlSize(.mini)
                    }
                }.font(.caption)
            }
        }
        .padding(10)
        .boardGlassCard(cornerRadius: 13)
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

    private func openHistoryDirectory() {
        do {
            try FileManager.default.createDirectory(at: TaskHistoryStore.shared.directory, withIntermediateDirectories: true)
            if !NSWorkspace.shared.open(TaskHistoryStore.shared.directory) {
                statusMessage = "无法在 Finder 中打开历史目录。"
            }
        } catch {
            statusMessage = "准备历史目录失败：\(error.localizedDescription)"
        }
    }

    private func exportMarkdown() {
        let panel = NSSavePanel()
        panel.title = "导出任务历史"
        panel.nameFieldStringValue = "任务看板历史-\(BoardDateFormatters.exportDay.string(from: Date())).md"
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
