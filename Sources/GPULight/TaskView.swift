import AppKit
import SwiftUI

struct BoardTabItem: Identifiable, Equatable {
    let id: String
    let title: String
}

struct TaskTabs: View {
    let pages: [BoardTabItem]
    @Binding var selection: String
    let onMoveToFront: (String) -> Void
    let onMoveLeft: (String) -> Void
    let onMoveRight: (String) -> Void
    let onMove: (String, String) -> Void

    @State private var dropTargetID: String?

    var body: some View {
        let visiblePages = Array(pages.prefix(3))
        let overflowPages = Array(pages.dropFirst(3))

        HStack(spacing: 3) {
            ForEach(Array(visiblePages.enumerated()), id: \.element.id) { index, page in
                tab(page, index: index, totalCount: pages.count)
            }
            if !overflowPages.isEmpty {
                let currentOverflow = overflowPages.first { $0.id == selection }
                Menu {
                    ForEach(overflowPages) { page in
                        Button {
                            selection = page.id
                        } label: {
                            if page.id == selection {
                                Label(page.title, systemImage: "checkmark")
                            } else {
                                Text(page.title)
                            }
                        }
                    }
                    if let currentOverflow {
                        Divider()
                        Button("将「\(currentOverflow.title)」移到首位") {
                            onMoveToFront(currentOverflow.id)
                        }
                    }
                } label: {
                    Label(currentOverflow?.title ?? "更多", systemImage: "ellipsis")
                        .lineLimit(1)
                        .font(.system(size: 11, weight: currentOverflow == nil ? .medium : .semibold))
                        .padding(.vertical, 4)
                        .padding(.horizontal, 4)
                        .frame(maxWidth: .infinity)
                        .background(
                            RoundedRectangle(cornerRadius: 5)
                                .fill(Color.primary.opacity(currentOverflow == nil ? 0.001 : 0.12))
                        )
                        .contentShape(Rectangle())
                }
                .menuStyle(.borderlessButton)
                .fixedSize(horizontal: false, vertical: true)
                .help(currentOverflow?.title ?? "更多页面")
            }
        }
        .padding(3)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color.primary.opacity(0.06)))
    }

    private func tab(_ page: BoardTabItem, index: Int, totalCount: Int) -> some View {
        let isSelected = selection == page.id
        let isDropTarget = dropTargetID == page.id
        return Button {
            selection = page.id
        } label: {
            Text(page.title)
                .font(.system(size: 11, weight: isSelected ? .semibold : .medium))
                .lineLimit(1)
                .padding(.vertical, 4)
                .padding(.horizontal, 4)
                .frame(maxWidth: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 5)
                        .fill(Color.primary.opacity(isSelected ? 0.14 : 0.001))
                )
                .overlay(
                    RoundedRectangle(cornerRadius: 5)
                        .strokeBorder(Color.accentColor.opacity(isDropTarget ? 0.8 : 0), lineWidth: 1)
                )
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help("\(page.title)（可拖拽或右键调整顺序）")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .draggable(page.id)
        .dropDestination(for: String.self) { items, _ in
            guard let sourceID = items.first, sourceID != page.id else { return false }
            onMove(sourceID, page.id)
            return true
        } isTargeted: { targeted in
            dropTargetID = targeted ? page.id : (dropTargetID == page.id ? nil : dropTargetID)
        }
        .contextMenu {
            if index > 0 {
                Button("移到首位") { onMoveToFront(page.id) }
                Button("向左移动") { onMoveLeft(page.id) }
            }
            if index + 1 < totalCount {
                Button("向右移动") { onMoveRight(page.id) }
            }
        }
    }
}

struct TaskPage: View {
    let entry: WatchedTaskState
    @State private var copiedLink: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            HStack {
                Text(entry.task.name).font(.system(size: 13, weight: .bold))
                Spacer()
                if let sample = entry.sample {
                    Text(sample.sampledAt.formatted(date: .omitted, time: .shortened))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                        .help("最近成功采样 · \(sample.sampledAt.formatted())")
                }
            }
            Text(entry.task.source.label)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .help(entry.task.source.label)

            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    if let error = entry.error {
                        Label(entry.sample == nil ? error : "更新失败 · \(error)", systemImage: "exclamationmark.circle")
                            .font(.system(size: 11))
                            .foregroundStyle(.orange)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if let status = entry.sample?.status {
                        steps(status.displaySteps)
                        if let links = status.links, !links.isEmpty { resultLinks(links) }
                    } else if entry.error == nil {
                        Text("等待首次采样")
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func steps(_ rows: [TaskStep]) -> some View {
        VStack(spacing: 8) {
            ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
                if index > 0 { Divider() }
                TaskProgressRow(row: row)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.05)))
    }

    private func resultLinks(_ links: [TaskLink]) -> some View {
        DisclosureGroup("日志与结果路径") {
            VStack(alignment: .leading, spacing: 7) {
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
            .padding(.top, 6)
        }
        .font(.system(size: 11))
    }
}

private struct TaskProgressRow: View {
    let row: TaskStep

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                Circle().fill(color).frame(width: 7, height: 7)
                Text(row.name).font(.system(size: 12, weight: .medium))
                Spacer()
                Text(row.label ?? row.state.label)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(color)
                    .multilineTextAlignment(.trailing)
            }
            if let progress = row.progress, let fraction = progress.fraction {
                HStack(spacing: 8) {
                    ProgressView(value: fraction)
                        .tint(color)
                        .scaleEffect(x: 1, y: 0.55, anchor: .center)
                        .frame(height: 4)
                        .accessibilityLabel(row.name)
                    Text("\(progress.done) / \(progress.total)\(progress.unit.map { " " + $0 } ?? "")")
                        .lineLimit(1)
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
            }
            if let detail = row.detail {
                Text(detail)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private var color: Color {
        switch row.state {
        case .waiting: .orange
        case .running: .blue
        case .completed: .green
        case .failed: .red
        case .unknown: .gray
        }
    }
}
