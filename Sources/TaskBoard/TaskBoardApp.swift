import Combine
import AppKit
import SwiftUI
import TaskBoardCore

private struct GPURow: View {
    let g: GPUInfo

    var body: some View {
        VStack(spacing: 4) {
            HStack(spacing: 6) {
                Circle()
                    .fill(g.statusColor)
                    .frame(width: 7, height: 7)
                    .shadow(color: g.statusColor.opacity(0.45), radius: 2.5)
                Text("\(g.index) · \(g.shortName)")
                    .font(.system(size: 12, weight: .medium))
                Spacer()
                Text(g.statusLabel)
                    .lineLimit(1)
                    .help(g.statusLabel)
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(g.statusColor)
            }
            HStack(spacing: 8) {
                ProgressView(value: Double(g.util ?? 0) / 100)
                    .progressViewStyle(AlwaysColoredProgressViewStyle(color: g.statusColor))
                Text(g.util.map { "\($0)%" } ?? "—")
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 32, alignment: .trailing)
                Text("\(GPUInfo.mem(g.memUsed)) / \(GPUInfo.mem(g.memTotal))")
                    .font(.system(size: 10, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 110, alignment: .trailing)
            }
        }
    }
}

private struct ServerCard: View {
    let s: ServerStatus
    private var color: Color {
        if s.isStale { return .orange }
        if s.hasUnknownGPU || s.gpus.isEmpty { return .gray }
        return s.freeCount > 0 ? .green : .red
    }
    private var badge: String {
        if s.isStale { return "缓存 · \(s.freeCount)/\(s.gpus.count)" }
        if s.hasUnknownGPU { return "状态未知" }
        return "\(s.freeCount)/\(s.gpus.count) 空闲"
    }

    var body: some View {
        VStack(spacing: 7) {
            HStack {
                Text(s.label).font(.system(size: 12.5, weight: .bold)).lineLimit(1)
                Spacer()
                if !s.gpus.isEmpty {
                    Text(badge)
                        .font(.system(size: 10.5, weight: .semibold))
                        .foregroundStyle(color)
                        .padding(.horizontal, 8)
                        .padding(.vertical, 2.5)
                        .background(color.opacity(0.14), in: Capsule())
                        .overlay(Capsule().strokeBorder(color.opacity(0.28), lineWidth: 0.6))
                } else if s.error == nil { ProgressView().controlSize(.mini) }
            }
            if let error = s.error {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.caption).foregroundStyle(.orange).lineLimit(2).help(error)
            }
            ForEach(s.gpus) { GPURow(g: $0) }
        }
        .padding(11)
        .boardGlassCard(cornerRadius: 14)
    }
}

private struct PinnedPopoverRedirectView: View {
    let onRedirect: (NSWindow?) -> Void
    @State private var hostingWindowRef = WeakWindowRef()
    @State private var noticeMessage: String?

    var body: some View {
        Color.clear
            .frame(width: 1, height: 1)
            .background(WindowAccessor(
                onResolve: { window in
                    hostingWindowRef.window = window
                },
                onWindowPresent: { window in
                    onRedirect(window)
                }
            ))
            .onAppear {
                if let window = hostingWindowRef.window, window.isVisible {
                    onRedirect(window)
                }
            }
    }
}

private struct PanelView: View {
    @ObservedObject var monitor: Monitor
    @ObservedObject var taskMonitor: TaskMonitor
    @ObservedObject var panelState: PanelState
    let inPinnedWindow: Bool
    let onTogglePin: (NSRect?, NSWindow?) -> Void
    @State private var hostingWindowRef = WeakWindowRef()
    @State private var noticeMessage: String?

    private var visiblePageIDs: [String] {
        panelState.visiblePageIDs(for: taskMonitor.entries)
    }

    private var orderedPages: [BoardTabItem] {
        visiblePageIDs.map { pageID in
            if pageID == PanelState.gpuPageID {
                return BoardTabItem(id: PanelState.gpuPageID, title: "GPU", count: nil, statusColor: nil)
            }
            let catEntries = panelState.orderedEntries(for: pageID, from: taskMonitor.entries)
            return BoardTabItem(
                id: pageID,
                title: panelState.categoryTitle(for: pageID),
                count: catEntries.count,
                statusColor: aggregateStatusColor(for: catEntries)
            )
        }
    }

    private func aggregateStatusColor(for entries: [WatchedTaskState]) -> Color? {
        guard !entries.isEmpty else { return nil }
        if entries.contains(where: { $0.sample?.status.state == .failed }) {
            return .red
        }
        if entries.contains(where: { $0.error != nil || $0.sample?.status.state == .waiting }) { return .orange }
        if entries.contains(where: { $0.sample?.status.state == .running }) { return .blue }
        if entries.allSatisfy({ $0.sample?.status.state == .completed }) {
            return .green
        }
        return .gray
    }

    private var entriesSyncSignature: [String] {
        taskMonitor.entries.map { entry in
            "\(entry.id):\(entry.task.generation.uuidString):\(entry.task.tag ?? ""):\(panelState.categoryID(for: entry.task))"
        }
    }

    var body: some View {
        let currentVisibleIDs = visiblePageIDs
        let isCategorySelected = panelState.selectedPageID != PanelState.gpuPageID
            && currentVisibleIDs.contains(panelState.selectedPageID)
        let activeCategoryID = isCategorySelected ? panelState.selectedPageID : nil
        let activeCategoryEntries = activeCategoryID.map {
            panelState.orderedEntries(for: $0, from: taskMonitor.entries)
        } ?? []

        VStack(spacing: 10) {
            if panelState.showingHistory {
                TaskHistoryView(
                    records: taskMonitor.history,
                    activeGenerations: Set(taskMonitor.entries.map(\.task.generation)),
                    categories: panelState.categories,
                    inPinnedWindow: inPinnedWindow,
                    rewatchMessage: taskMonitor.rewatchMessage,
                    onRewatch: taskMonitor.rewatch,
                    historyError: taskMonitor.historyError ?? taskMonitor.registryError,
                    onClose: { panelState.showingHistory = false }
                )
                .frame(height: inPinnedWindow ? nil : 495)
            } else {
                if orderedPages.count > 1 {
                    TaskTabs(
                        pages: orderedPages,
                        selection: $panelState.selectedPageID,
                        onMoveToFront: { panelState.movePageToFront($0) },
                        onMoveLeft: { panelState.movePageLeft($0, visibleIDs: currentVisibleIDs) },
                        onMoveRight: { panelState.movePageRight($0, visibleIDs: currentVisibleIDs) }
                    )
                }
                if let error = panelState.configError {
                    Text(error).font(.system(size: 11)).foregroundStyle(.orange).lineLimit(2).help(error)
                }
                if let error = taskMonitor.registryError {
                    Text("任务列表：\(error)").font(.system(size: 11)).foregroundStyle(.orange).lineLimit(2).help(error)
                }
                if let notice = noticeMessage {
                    Text(notice).font(.system(size: 10.5)).foregroundStyle(.secondary).lineLimit(2).help(notice)
                }
                if let categoryID = activeCategoryID {
                    TaskCategoryPage(
                        categoryID: categoryID,
                        title: panelState.categoryTitle(for: categoryID),
                        entries: activeCategoryEntries,
                        expandedGenerations: panelState.expandedGenerations,
                        categoryOptions: panelState.allCategoryOptions,
                        onToggleExpand: { panelState.toggleExpanded($0) },
                        onCollapseAll: {
                            for entry in activeCategoryEntries {
                                panelState.expandedGenerations.remove(entry.task.generation)
                            }
                        },
                        onReorder: { taskID, targetIndex, persistNow in
                            panelState.reorderTask(
                                taskID,
                                in: categoryID,
                                toIndex: targetIndex,
                                orderedIDs: activeCategoryEntries.map(\.id),
                                persistNow: persistNow
                            )
                        },
                        onRestoreOrder: { savedOrder in
                            panelState.restoreTaskOrder(savedOrder, for: categoryID)
                        },
                        onCommitOrder: {
                            panelState.commitTaskOrder(for: categoryID)
                        },
                        onMoveToTop: { taskID in
                            panelState.moveTaskToTop(taskID, in: categoryID, orderedIDs: activeCategoryEntries.map(\.id))
                        },
                        onMoveUp: { taskID in
                            panelState.moveTaskUp(taskID, in: categoryID, orderedIDs: activeCategoryEntries.map(\.id))
                        },
                        onMoveDown: { taskID in
                            panelState.moveTaskDown(taskID, in: categoryID, orderedIDs: activeCategoryEntries.map(\.id))
                        },
                        onChangeCategory: { entry, targetCategoryID in
                            taskMonitor.setTag(entry.id, generation: entry.task.generation, tag: targetCategoryID)
                        },
                        onRemove: { entry in
                            taskMonitor.remove(entry.id, generation: entry.task.generation)
                        },
                        onOpenConfig: panelState.openConfigFile,
                        inPinnedWindow: inPinnedWindow,
                        refreshingGenerations: taskMonitor.refreshingGenerations,
                        recentlyArchivedCount: taskMonitor.recentlyArchived.count,
                        recentlyArchivedTitle: taskMonitor.recentlyArchived.first?.name,
                        onArchiveCompleted: {
                            taskMonitor.archiveCompleted(ids: Set(activeCategoryEntries.filter {
                                $0.error == nil && $0.sample?.status.state == .completed
                            }.map(\.id)))
                        },
                        onUndoArchive: taskMonitor.undoArchive,
                        onRefreshTask: taskMonitor.refreshSingle
                    )
                    .id(categoryID)
                    .frame(height: inPinnedWindow ? nil : 470)
                } else {
                    gpuPage
                    if !taskMonitor.recentlyArchived.isEmpty {
                        ArchiveUndoBar(count: taskMonitor.recentlyArchived.count,
                                       title: taskMonitor.recentlyArchived.first?.name, undo: taskMonitor.undoArchive)
                    }
                }
            }
            Rectangle()
                .fill(
                    LinearGradient(
                        colors: [Color.clear, Color.primary.opacity(0.12), Color.clear],
                        startPoint: .leading,
                        endPoint: .trailing
                    )
                )
                .frame(height: 0.6)
                .padding(.top, 2)

            HStack(spacing: 6) {
                Button {
                    panelState.reloadConfig(entries: taskMonitor.entries, hasLoadedEntries: taskMonitor.hasLoadedInitialEntries)
                    monitor.refresh()
                    taskMonitor.refresh(force: true)
                } label: {
                    Label("立即刷新", systemImage: "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .background(Color.primary.opacity(0.07), in: Capsule())
                        .overlay(Capsule().strokeBorder(Color.white.opacity(0.22), lineWidth: 0.6))
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .keyboardShortcut("r", modifiers: .command)

                Spacer()

                GlassToolbarIconButton(
                    symbol: panelState.notificationsEnabled ? "bell.fill" : "bell.slash",
                    isActive: panelState.notificationsEnabled,
                    helpText: panelState.notificationsEnabled ? "关闭系统通知" : "开启任务完成/失败系统通知"
                ) {
                    if panelState.notificationsEnabled {
                        panelState.setNotificationsEnabled(false)
                        noticeMessage = nil
                    } else {
                        NotificationManager.shared.requestAuthorization { allowed in
                            if allowed {
                                panelState.setNotificationsEnabled(true)
                                noticeMessage = nil
                            } else {
                                noticeMessage = "未获得通知权限，请在系统设置 → 通知中允许「任务看板」"
                                DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
                                    noticeMessage = nil
                                }
                            }
                        }
                    }
                }

                GlassToolbarIconButton(
                    symbol: "clock.arrow.circlepath",
                    isActive: panelState.showingHistory,
                    helpText: panelState.showingHistory ? "返回看板" : "查看任务历史"
                ) {
                    if !panelState.showingHistory {
                        taskMonitor.reloadHistory()
                    }
                    panelState.showingHistory.toggle()
                }

                GlassToolbarIconButton(
                    symbol: panelState.isPinned ? "pin.fill" : "pin",
                    isActive: panelState.isPinned,
                    helpText: panelState.isPinned ? "取消固定，恢复菜单栏弹窗" : "固定窗口到桌面前端"
                ) {
                    onTogglePin(hostingWindowRef.window?.frame, inPinnedWindow ? nil : hostingWindowRef.window)
                }

                GlassToolbarIconButton(
                    symbol: "power",
                    isActive: false,
                    helpText: "退出任务看板"
                ) {
                    panelState.flushPinnedWindow()
                    BoardConfigStore.shared.ioQueue.async {
                        DispatchQueue.main.async { NSApplication.shared.terminate(nil) }
                    }
                }
            }
        }
        .padding(14)
        .frame(width: inPinnedWindow ? nil : 320)
        .frame(minWidth: inPinnedWindow ? 300 : nil, maxWidth: inPinnedWindow ? .infinity : nil,
               minHeight: inPinnedWindow ? 420 : nil, maxHeight: inPinnedWindow ? .infinity : nil)
        .background(
            BoardGlassSurface(
                cornerRadius: inPinnedWindow ? 22 : 0,
                isPopover: !inPinnedWindow
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: inPinnedWindow ? 22 : 0, style: .continuous))
        .background(WindowAccessor { window in
            hostingWindowRef.window = window
        })
        .onAppear {
            if !inPinnedWindow, hostingWindowRef.window?.isVisible != false {
                NSApp.activate(ignoringOtherApps: true)
            }
            panelState.reloadConfig(entries: taskMonitor.entries, hasLoadedEntries: taskMonitor.hasLoadedInitialEntries)
            taskMonitor.refresh(newTasksOnly: true)
        }
        .onChange(of: entriesSyncSignature) { _ in
            panelState.syncState(entries: taskMonitor.entries, hasLoadedEntries: taskMonitor.hasLoadedInitialEntries)
        }
        .onChange(of: taskMonitor.hasLoadedInitialEntries) { loaded in
            if loaded {
                panelState.syncState(entries: taskMonitor.entries, hasLoadedEntries: true)
            }
        }
    }

    private var gpuPage: some View {
        VStack(spacing: 10) {
            HStack {
                Text("GPU 状态").font(.system(size: 13, weight: .bold))
                Spacer()
                if let t = monitor.lastUpdate, !monitor.servers.isEmpty {
                    Text(BoardDateFormatters.clockTime.string(from: t))
                        .font(.system(size: 10, design: .monospaced))
                        .foregroundStyle(.secondary)
                }
                Button {
                    panelState.openConfigFile()
                } label: {
                    Image(systemName: "slider.horizontal.3")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("打开 config.json 配置分类页与 GPU 主机")
            }
            if monitor.servers.isEmpty {
                VStack(spacing: 10) {
                    Spacer()
                    Image(systemName: "server.rack")
                        .font(.system(size: 24))
                        .foregroundStyle(.secondary)
                    Text("尚未配置 GPU 主机")
                        .font(.system(size: 12, weight: .semibold))
                    Text("点击下方打开 config.json，在 gpuHosts 中添加 ~/.ssh/config 主机别名后点「立即刷新」即可生效；也可直接用命令行登记任务。")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                        .padding(.horizontal, 12)
                    Button("打开配置文件") {
                        panelState.openConfigFile()
                    }
                    .controlSize(.small)
                    Spacer()
                }
                .frame(maxWidth: .infinity)
                .frame(height: inPinnedWindow ? nil : (orderedPages.count <= 1 ? 470 : 445))
                .boardGlassCard(cornerRadius: 14)
            } else {
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(monitor.servers) { ServerCard(s: $0) }
                    }
                }
                .frame(height: inPinnedWindow ? nil : (orderedPages.count <= 1 ? 470 : 445))
            }
        }
    }
}

// MARK: - 菜单栏应用

@main
enum TaskBoardMain {
    @MainActor
    static func main() {
        let arguments = Array(CommandLine.arguments.dropFirst())
        if let verb = arguments.first, ["watch", "tag", "list", "unwatch", "--help", "-h"].contains(verb) {
            do {
                try TaskWatchCLI.run(arguments)
            } catch {
                FileHandle.standardError.write(Data((error.localizedDescription + "\n").utf8))
                exit(1)
            }
        } else {
            if let bundleID = Bundle.main.bundleIdentifier {
                let existing = NSRunningApplication.runningApplications(withBundleIdentifier: bundleID)
                    .filter { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }
                if !existing.isEmpty {
                    DistributedNotificationCenter.default().postNotificationName(.init("dev.leap.taskboard.activate"), object: nil)
                    existing.first?.activate(options: [])
                    exit(0)
                }
            }
            TaskBoardApp.main()
        }
    }
}

@MainActor
private final class BoardCoordinator: ObservableObject {
    let panelState = PanelState()
    let monitor: Monitor
    let taskMonitor: TaskMonitor
    let pinController = PinnedWindowController()
    private var subscriptions = Set<AnyCancellable>()

    init() {
        monitor = Monitor(config: panelState.config)
        taskMonitor = TaskMonitor(config: panelState.config)
        panelState.onConfigChanged = { [weak self] config in
            self?.monitor.applyConfig(config)
            self?.taskMonitor.applyConfig(config)
        }
        panelState.$showingHistory.sink { [weak self] showing in
            self?.pinController.setAllowsKeyForTextInput(showing)
        }.store(in: &subscriptions)
        DistributedNotificationCenter.default().publisher(for: .init("dev.leap.taskboard.activate"))
            .receive(on: DispatchQueue.main).sink { [weak self] _ in self?.focusPinned(closing: nil) }
            .store(in: &subscriptions)
        DispatchQueue.main.async { [weak self] in
            guard let self, self.panelState.pinnedWindowConfig?.isPinned == true, !self.panelState.isPinned else { return }
            self.togglePin(anchorFrame: nil, popoverWindow: nil)
        }
    }

    func focusPinned(closing popoverWindow: NSWindow?) {
        guard panelState.isPinned else { return }
        popoverWindow?.orderOut(nil)
        pinController.focus()
    }

    func togglePin(anchorFrame: NSRect?, popoverWindow: NSWindow?) {
        if panelState.isPinned {
            panelState.isPinned = false
            panelState.savePinnedWindow(frame: pinController.frame, isPinned: false)
            pinController.close()
        } else {
            popoverWindow?.orderOut(nil)
            panelState.isPinned = true
            let pinnedContent = PanelView(
                monitor: monitor,
                taskMonitor: taskMonitor,
                panelState: panelState,
                inPinnedWindow: true,
                onTogglePin: { [weak self] frame, window in
                    self?.togglePin(anchorFrame: frame, popoverWindow: window)
                }
            )
            pinController.show(rootView: pinnedContent, anchorFrame: anchorFrame,
                               savedConfig: panelState.pinnedWindowConfig,
                               onFrameChange: { [weak self] frame in
                                   self?.panelState.savePinnedWindow(frame: frame, isPinned: true)
                               }, onClose: { [weak self] in
                                   self?.panelState.isPinned = false
                                   self?.panelState.savePinnedWindow(frame: nil, isPinned: false)
                               })
            pinController.setAllowsKeyForTextInput(panelState.showingHistory)
            panelState.savePinnedWindow(frame: pinController.frame, isPinned: true)
        }
    }
}

@MainActor
private struct MenuBarLabelView: View {
    @ObservedObject var monitor: Monitor
    @ObservedObject var taskMonitor: TaskMonitor

    private var bar: (icon: String, title: String, color: Color) {
        let failed = taskMonitor.entries.filter { $0.sample?.status.state == .failed }.count
        if monitor.servers.isEmpty {
            return ("checklist", taskMonitor.entries.isEmpty ? "看板" : "\(taskMonitor.entries.count) 任务",
                    failed > 0 ? .red : .accentColor)
        }
        if !monitor.hasAttemptedInitialLoad && monitor.totalCount == 0 && !monitor.anyError {
            return ("circle.fill", "...", .gray)
        }
        if monitor.anyError && monitor.totalFree == 0 {
            return ("exclamationmark.triangle.fill", "异常", .orange)
        }
        let suffix = failed > 0 ? " · \(failed)!" : ""
        return ("circle.fill", "\(monitor.totalFree)/\(monitor.totalCount)" + suffix,
                monitor.totalFree > 0 ? .green : .red)
    }

    var body: some View {
        HStack(spacing: 3) {
            Image(systemName: bar.icon)
                .font(.system(size: 9))
                .foregroundStyle(bar.color)
            Text(bar.title)
                .font(.system(size: 12, weight: .medium))
        }
        .accessibilityLabel("任务看板 · \(bar.title)")
    }
}

@MainActor
private struct MenuBarContentView: View {
    let coordinator: BoardCoordinator
    @ObservedObject var panelState: PanelState

    var body: some View {
        if panelState.isPinned {
            PinnedPopoverRedirectView { window in
                coordinator.focusPinned(closing: window)
            }
        } else {
            PanelView(
                monitor: coordinator.monitor,
                taskMonitor: coordinator.taskMonitor,
                panelState: panelState,
                inPinnedWindow: false,
                onTogglePin: { frame, window in
                    coordinator.togglePin(anchorFrame: frame, popoverWindow: window)
                }
            )
        }
    }
}

@MainActor
struct TaskBoardApp: App {
    @StateObject private var coordinator = BoardCoordinator()

    var body: some Scene {
        MenuBarExtra {
            MenuBarContentView(coordinator: coordinator, panelState: coordinator.panelState)
        } label: {
            MenuBarLabelView(monitor: coordinator.monitor, taskMonitor: coordinator.taskMonitor)
        }
        .menuBarExtraStyle(.window)
    }
}
