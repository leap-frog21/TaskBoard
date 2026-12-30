import Combine
import AppKit
import SwiftUI
import TaskBoardCore

private struct GPUPill: View {
    let label: String
    var isSelf = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        let light = scheme == .light
        let fill = isSelf ? BoardPalette.busy.opacity(light ? 0.13 : 0.20) : Color.primary.opacity(light ? 0.065 : 0.11)
        let border = isSelf ? BoardPalette.busy.opacity(0.35) : Color.primary.opacity(light ? 0.12 : 0.16)
        Text(label)
            .font(.system(size: 10, weight: isSelf ? .semibold : .medium))
            .foregroundStyle(isSelf ? BoardPalette.busy : Color.primary.opacity(0.85))
            .lineLimit(1)
            .padding(.horizontal, 5)
            .frame(height: 16)
            .background(fill, in: Capsule())
            .overlay(Capsule().strokeBorder(border, lineWidth: 0.5))
            .fixedSize(horizontal: true, vertical: false)
    }
}

private struct GPUOwnerChipsView: View {
    let owners: [GPUOwner]

    private func chips(_ limit: Int) -> some View {
        HStack(spacing: 4) {
            ForEach(owners.prefix(limit)) { owner in
                GPUPill(label: owner.label, isSelf: owner.isSelf)
            }
            if owners.count > limit {
                GPUPill(label: "+\(owners.count - limit)")
            }
        }
        .fixedSize(horizontal: true, vertical: false)
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            if owners.count <= 3 { chips(owners.count) }
            if owners.count > 2 { chips(2) }
            if owners.count > 1 { chips(1) }
            GPUPill(label: "\(owners.count)人")
        }
    }
}

private struct GPURow: View {
    let g: GPUInfo
    let indexColumnWidth: CGFloat
    let memNumberWidth: CGFloat

    private var summary: String {
        let status = g.isUnknown ? "未知" : (g.isFree ? "空闲" : "已占")
        return (["GPU \(g.index) \(g.name)", status] + g.owners.map(\.label)).joined(separator: "，")
    }

    @ViewBuilder private var symbol: some View {
        if g.isUnknown {
            Image(systemName: "questionmark.circle")
                .font(.system(size: 9.5, weight: .semibold))
                .foregroundStyle(BoardPalette.neutral)
        } else if g.isFree {
            Circle().strokeBorder(BoardPalette.available, lineWidth: 1.5).frame(width: 8, height: 8)
        } else {
            Circle().fill(BoardPalette.busy).frame(width: 7.5, height: 7.5)
        }
    }

    var body: some View {
        let memory = GPUInfo.exactMemDescription(used: g.memUsed, total: g.memTotal)
        let utilization = g.util.map { "\($0)%" } ?? "—"
        VStack(spacing: 3) {
            HStack(spacing: 0) {
                symbol.frame(width: 10, height: 10)
                Text("\(g.index)")
                    .font(.system(size: 10.5, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: indexColumnWidth, alignment: .trailing)
                    .padding(.horizontal, 6)
                Text(g.shortName)
                    .font(.system(size: 12, weight: .medium))
                    .lineLimit(1)
                    .truncationMode(.tail)
                    .layoutPriority(1)
                    .help(g.name)
                    .padding(.trailing, 6)
                Spacer(minLength: 0)
                if g.isUnknown {
                    GPUPill(label: "未知")
                } else if !g.isFree {
                    if g.owners.isEmpty {
                        GPUPill(label: "已占").help("检测到计算进程，未识别账号")
                    } else {
                        GPUOwnerChipsView(owners: g.owners).help(summary)
                    }
                }
            }
            .frame(minHeight: 18)

            HStack(spacing: 6) {
                ProgressView(value: Double(g.util ?? 0) / 100)
                    .progressViewStyle(AlwaysColoredProgressViewStyle(color: g.statusColor, isUnavailable: g.util == nil))
                Text(utilization)
                    .font(.system(size: 10, weight: .medium, design: .monospaced))
                    .foregroundStyle(.secondary)
                    .frame(width: 30, alignment: .trailing)
                HStack(spacing: 0) {
                    Text(GPUInfo.memGBNumber(g.memUsed)).frame(width: memNumberWidth, alignment: .trailing)
                    Text("/").foregroundStyle(.tertiary).frame(width: 9, alignment: .center)
                    Text(GPUInfo.memGBNumber(g.memTotal)).frame(width: memNumberWidth, alignment: .trailing)
                    Text("GB").font(.system(size: 9.5, design: .monospaced))
                        .foregroundStyle(.tertiary).frame(width: 16, alignment: .trailing)
                }
                .font(.system(size: 10, design: .monospaced))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .help(memory)
            }
        }
        .help(summary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(summary)，利用率 \(g.util == nil ? "未知" : utilization)，显存 \(memory)")
    }
}

private struct ServerCard: View {
    let s: ServerStatus
    private var color: Color {
        if s.isStale { return BoardPalette.warning }
        if s.hasUnknownGPU || s.gpus.isEmpty { return BoardPalette.neutral }
        return s.freeCount > 0 ? BoardPalette.available : BoardPalette.busy
    }
    private var badge: String {
        if s.isStale { return "缓存 · \(s.freeCount)/\(s.gpus.count)" }
        if s.hasUnknownGPU { return "状态未知" }
        return "\(s.freeCount)/\(s.gpus.count) 空闲"
    }

    private var indexColumnWidth: CGFloat {
        (s.gpus.map(\.index).max() ?? 0) >= 10 ? 15 : 9
    }
    private var memNumberWidth: CGFloat {
        let maxDigits = s.gpus.reduce(4) { acc, gpu in
            max(acc, GPUInfo.memGBNumber(gpu.memTotal).count, GPUInfo.memGBNumber(gpu.memUsed).count)
        }
        return maxDigits >= 5 ? CGFloat(maxDigits) * 6.6 + 1 : 26
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                Text(s.label).font(.system(size: 12.5, weight: .bold)).lineLimit(1)
                Spacer()
                if !s.gpus.isEmpty {
                    Text(badge).monospacedDigit()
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
                    .font(.caption).foregroundStyle(BoardPalette.warning).lineLimit(2).help(error)
            }
            VStack(spacing: 10) {
                ForEach(s.gpus) { GPURow(g: $0, indexColumnWidth: indexColumnWidth, memNumberWidth: memNumberWidth) }
            }
        }
        .padding(11)
        .boardGlassCard(cornerRadius: 14)
    }
}

private struct PanelView: View {
    @ObservedObject var monitor: Monitor
    @ObservedObject var taskMonitor: TaskMonitor
    @ObservedObject var panelState: PanelState
    let inPinnedWindow: Bool
    let onTogglePin: (NSRect?, NSWindow?) -> Void
    let onOpenSettings: () -> Void
    @Environment(\.colorScheme) private var systemColorScheme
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
            return BoardPalette.failed
        }
        if entries.contains(where: { $0.error != nil || $0.sample?.status.state == .waiting }) { return BoardPalette.warning }
        if entries.contains(where: { $0.sample?.status.state == .running }) { return BoardPalette.running }
        if entries.allSatisfy({ $0.sample?.status.state == .completed }) {
            return BoardPalette.available
        }
        return BoardPalette.neutral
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
                    inPinnedWindow: true,
                    allowsWindowDrag: inPinnedWindow,
                    rewatchMessage: taskMonitor.rewatchMessage,
                    onRewatch: taskMonitor.rewatch,
                    historyError: taskMonitor.historyError ?? taskMonitor.registryError,
                    onClose: { panelState.showingHistory = false }
                )
                .frame(maxHeight: .infinity)
            } else {
                BoardSignatureHeader(
                    title: panelState.boardTitle,
                    fontName: panelState.titleFontName,
                    appearance: panelState.appearance,
                    allowsWindowDrag: inPinnedWindow,
                    onOpenConfig: onOpenSettings,
                    onToggleTheme: { panelState.toggleLightDark(systemColorScheme: systemColorScheme) },
                    onSelectAppearance: { panelState.setAppearance($0) }
                )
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
                    Text(error).font(.system(size: 11)).foregroundStyle(BoardPalette.warning).lineLimit(2).help(error)
                }
                if let error = taskMonitor.registryError {
                    Text("任务列表：\(error)").font(.system(size: 11)).foregroundStyle(BoardPalette.warning).lineLimit(2).help(error)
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
                        inPinnedWindow: true,
                        allowsWindowDrag: inPinnedWindow,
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
                    .frame(maxHeight: .infinity)
                } else {
                    gpuPage
                    if !taskMonitor.recentlyArchived.isEmpty {
                        ArchiveUndoBar(count: taskMonitor.recentlyArchived.count,
                                       title: taskMonitor.recentlyArchived.first?.name, undo: taskMonitor.undoArchive)
                    }
                }
            }
            HStack(spacing: 6) {
                Button {
                    panelState.reloadConfig(
                        entries: taskMonitor.entries,
                        hasLoadedEntries: taskMonitor.hasLoadedInitialEntries
                    ) { _ in
                        monitor.refresh()
                        taskMonitor.refresh(force: true)
                    }
                } label: {
                    Label("立即刷新", systemImage: "arrow.clockwise")
                        .font(.system(size: 11, weight: .medium))
                        .lineLimit(1)
                        .fixedSize()
                        .foregroundStyle(.primary.opacity(0.84))
                        .padding(.horizontal, 9)
                        .padding(.vertical, 4.5)
                        .contentShape(Capsule())
                }
                .buttonStyle(.plain)
                .keyboardShortcut("r", modifiers: .command)

                Color.clear
                    .frame(minWidth: 4, maxWidth: .infinity, maxHeight: 24)
                    .layoutPriority(-1)
                    .contentShape(Rectangle())
                    .overlay {
                        if inPinnedWindow {
                            WindowDragHandle(tooltip: "按住拖动窗口位置")
                        }
                    }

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
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .fill(panelState.appearance.isLight(in: systemColorScheme)
                          ? Color.black.opacity(0.045)
                          : Color.white.opacity(0.075))
            )
            .overlay(
                RoundedRectangle(cornerRadius: 18, style: .continuous)
                    .strokeBorder(
                        Color.white.opacity(panelState.appearance.isLight(in: systemColorScheme) ? 0.42 : 0.11),
                        lineWidth: 0.5
                    )
            )
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(
            BoardGlassSurface(
                appearance: panelState.appearance,
                cornerRadius: 34
            )
        )
        .clipShape(RoundedRectangle(cornerRadius: 34, style: .continuous))
        .environment(\.colorScheme, panelState.appearance.preferredColorScheme ?? systemColorScheme)
        .preferredColorScheme(panelState.appearance.preferredColorScheme)
        .background(WindowAccessor { window in
            hostingWindowRef.window = window
            if let window, window.appearance?.name != panelState.appearance.nsAppearance?.name {
                window.appearance = panelState.appearance.nsAppearance
            }
        })
        .onChange(of: panelState.appearance) { next in
            hostingWindowRef.window?.appearance = next.nsAppearance
        }
        .onAppear {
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
            }
            .padding(.horizontal, 4)
            .contentShape(Rectangle())
            .overlay {
                if inPinnedWindow {
                    WindowDragHandle(tooltip: "按住拖动窗口位置")
                }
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
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .boardGlassCard(cornerRadius: 16)
            } else {
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(monitor.servers) { ServerCard(s: $0) }
                    }
                }
                .frame(maxHeight: .infinity)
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
            let app = NSApplication.shared
            let delegate = TaskBoardAppDelegate()
            app.delegate = delegate
            app.setActivationPolicy(.accessory)
            app.run()
        }
    }
}

@MainActor
private final class BoardCoordinator: NSObject, ObservableObject {
    private enum StatusItemColorRole: Equatable {
        case available, busy, failed, warning, neutral

        var nsColor: NSColor {
            switch self {
            case .available: BoardPalette.availableNS
            case .busy: BoardPalette.busyNS
            case .failed: BoardPalette.failedNS
            case .warning: BoardPalette.warningNS
            case .neutral: BoardPalette.neutralNS
            }
        }
    }

    private struct StatusItemDisplayState: Equatable {
        let symbolName: String
        let title: String
        let colorRole: StatusItemColorRole
    }

    let panelState = PanelState()
    let monitor: Monitor
    let taskMonitor: TaskMonitor
    let pinController = PinnedWindowController()
    let dropdownController = DropdownPanelController()
    private var statusItem: NSStatusItem?
    private var settingsWindow: NSWindow?
    private var subscriptions = Set<AnyCancellable>()
    private var lastStatusItemState: StatusItemDisplayState?
    private var isStatusItemUpdateScheduled = false

    override init() {
        monitor = Monitor(config: panelState.config)
        taskMonitor = TaskMonitor(config: panelState.config)
        super.init()

        setupStatusItem()

        panelState.onConfigChanged = { [weak self] config in
            self?.monitor.applyConfig(config)
            self?.taskMonitor.applyConfig(config)
        }
        panelState.$showingHistory.sink { [weak self] showing in
            self?.pinController.setAllowsKeyForTextInput(showing)
        }.store(in: &subscriptions)
        panelState.$config.map(\.appearance).removeDuplicates().sink { [weak self] appearance in
            self?.pinController.applyAppearance(appearance)
            self?.dropdownController.applyAppearance(appearance)
        }.store(in: &subscriptions)

        monitor.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleStatusItemUpdate() }
            .store(in: &subscriptions)
        taskMonitor.objectWillChange
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.scheduleStatusItemUpdate() }
            .store(in: &subscriptions)

        DistributedNotificationCenter.default().publisher(for: .init("dev.leap.taskboard.activate"))
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.handleExternalActivate() }
            .store(in: &subscriptions)

        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.updateStatusItemDisplay()
            if self.panelState.pinnedWindowConfig?.isPinned == true, !self.panelState.isPinned {
                self.togglePin(anchorFrame: nil, popoverWindow: nil)
            }
        }
    }

    private func setupStatusItem() {
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        if let button = item.button {
            button.target = self
            button.action = #selector(handleStatusItemClick)
            button.sendAction(on: [.leftMouseUp, .rightMouseUp])
            button.imagePosition = .imageLeading
            button.font = NSFont.systemFont(ofSize: 12, weight: .medium)
        }
        statusItem = item
        updateStatusItemDisplay()
    }

    private func scheduleStatusItemUpdate() {
        guard !isStatusItemUpdateScheduled else { return }
        isStatusItemUpdateScheduled = true
        DispatchQueue.main.async { [weak self] in
            guard let self else { return }
            self.isStatusItemUpdateScheduled = false
            self.updateStatusItemDisplay()
        }
    }

    private func updateStatusItemDisplay() {
        guard let button = statusItem?.button else { return }
        let failed = taskMonitor.entries.filter { $0.sample?.status.state == .failed }.count
        let symbolName: String
        let title: String
        let colorRole: StatusItemColorRole

        if monitor.servers.isEmpty {
            symbolName = "checklist"
            title = taskMonitor.entries.isEmpty ? "看板" : "\(taskMonitor.entries.count) 任务"
            colorRole = failed > 0 ? .failed : .neutral
        } else if !monitor.hasAttemptedInitialLoad && monitor.totalCount == 0 && !monitor.anyError {
            symbolName = "circle.fill"
            title = "..."
            colorRole = .neutral
        } else if monitor.anyError && monitor.totalFree == 0 {
            symbolName = "exclamationmark.triangle.fill"
            title = "异常"
            colorRole = .warning
        } else {
            let suffix = failed > 0 ? " · \(failed)!" : ""
            symbolName = "circle.fill"
            title = "\(monitor.totalFree)/\(monitor.totalCount)" + suffix
            colorRole = monitor.totalFree > 0 ? .available : .busy
        }

        let nextState = StatusItemDisplayState(symbolName: symbolName, title: title, colorRole: colorRole)
        guard nextState != lastStatusItemState else { return }

        if button.image == nil
            || lastStatusItemState?.symbolName != nextState.symbolName
            || lastStatusItemState?.colorRole != nextState.colorRole {
            let pointSize: CGFloat = symbolName == "circle.fill" ? 8.5 : 11
            let cfg = NSImage.SymbolConfiguration(pointSize: pointSize, weight: .medium)
                .applying(NSImage.SymbolConfiguration(paletteColors: [colorRole.nsColor]))
            if let img = NSImage(systemSymbolName: symbolName, accessibilityDescription: "任务看板")?.withSymbolConfiguration(cfg) {
                img.isTemplate = false
                button.image = img
            }
        }
        if lastStatusItemState?.title != nextState.title {
            button.title = " " + title
            button.toolTip = "任务看板 · \(title)"
        }
        lastStatusItemState = nextState
    }

    @objc private func handleStatusItemClick() {
        if panelState.isPinned {
            pinController.focus()
            return
        }
        if dropdownController.isVisible {
            dropdownController.hide()
        } else {
            showDropdown()
        }
    }

    func handleExternalActivate() {
        if panelState.isPinned {
            pinController.focus()
        } else if !dropdownController.isVisible {
            showDropdown()
        }
    }

    private func statusBarAnchorRect() -> NSRect? {
        guard let button = statusItem?.button, let win = button.window else { return nil }
        return win.convertToScreen(button.convert(button.bounds, to: nil))
    }

    private func preferredPanelSize() -> NSSize? {
        guard let cfg = panelState.pinnedWindowConfig,
              let w = cfg.width, let h = cfg.height,
              w.isFinite, h.isFinite, w > 0, h > 0 else { return nil }
        return NSSize(width: w, height: h)
    }

    private func openSettingsWindow() {
        dropdownController.hide()
        if let existing = settingsWindow {
            NSApp.activate(ignoringOtherApps: true)
            existing.makeKeyAndOrderFront(nil)
            return
        }
        let view = BoardSettingsView(panelState: panelState) { [weak self] in
            guard let self else { return }
            self.panelState.reloadConfig(
                entries: self.taskMonitor.entries,
                hasLoadedEntries: self.taskMonitor.hasLoadedInitialEntries
            ) { _ in
                self.monitor.refresh()
                self.taskMonitor.refresh(force: true)
            }
        }
        let hosting = NSHostingController(rootView: view)
        let win = NSWindow(contentViewController: hosting)
        win.title = "任务看板 · 偏好设置"
        win.styleMask = [.titled, .closable]
        win.isReleasedWhenClosed = false
        win.setContentSize(NSSize(width: 450, height: 530))
        win.center()
        settingsWindow = win
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
    }

    private func showDropdown() {
        let dropdownContent = PanelView(
            monitor: monitor,
            taskMonitor: taskMonitor,
            panelState: panelState,
            inPinnedWindow: false,
            onTogglePin: { [weak self] frame, _ in
                self?.togglePin(anchorFrame: frame, popoverWindow: nil)
            },
            onOpenSettings: { [weak self] in
                self?.openSettingsWindow()
            }
        )
        dropdownController.show(
            rootView: dropdownContent,
            appearance: panelState.appearance,
            preferredSize: preferredPanelSize(),
            anchorRect: statusBarAnchorRect(),
            anchorWindow: statusItem?.button?.window,
            onSizeChange: { [weak self] newSize in
                self?.panelState.saveWindowSize(newSize)
            }
        )
    }

    func togglePin(anchorFrame: NSRect?, popoverWindow: NSWindow?) {
        if panelState.isPinned {
            let lastFrame = pinController.frame
            panelState.isPinned = false
            panelState.savePinnedWindow(frame: lastFrame, isPinned: false)
            pinController.close()
        } else {
            let sourceFrame = anchorFrame ?? dropdownController.frame
            dropdownController.hide()
            popoverWindow?.orderOut(nil)
            panelState.isPinned = true
            let pinnedContent = PanelView(
                monitor: monitor,
                taskMonitor: taskMonitor,
                panelState: panelState,
                inPinnedWindow: true,
                onTogglePin: { [weak self] frame, window in
                    self?.togglePin(anchorFrame: frame, popoverWindow: window)
                },
                onOpenSettings: { [weak self] in
                    self?.openSettingsWindow()
                }
            )
            pinController.show(rootView: pinnedContent, appearance: panelState.appearance, anchorFrame: sourceFrame,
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
final class TaskBoardAppDelegate: NSObject, NSApplicationDelegate {
    private var coordinator: BoardCoordinator?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        coordinator = BoardCoordinator()
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        coordinator?.handleExternalActivate()
        return false
    }
}
