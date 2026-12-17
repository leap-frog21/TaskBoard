import SwiftUI

// MARK: - 数据模型

struct GPUInfo: Identifiable {
    let index: Int
    let name: String
    let util: Int
    let memUsed: Int
    let memTotal: Int
    var id: Int { index }
    let hasComputeProcess: Bool?
    let ownerLabels: [String]
    var isFree: Bool { hasComputeProcess == false && util < 10 && memUsed * 100 < memTotal * 15 }
    var isUnknown: Bool { hasComputeProcess == nil }
    var statusLabel: String {
        if isUnknown { return "未知" }
        if isFree { return "空闲" }
        return ownerLabels.isEmpty ? "忙" : "忙 · " + ownerLabels.joined(separator: "、")
    }
    var statusColor: Color { isUnknown ? .gray : (isFree ? .green : .red) }
    var shortName: String {
        name.replacingOccurrences(of: "NVIDIA GeForce RTX ", with: "")
            .replacingOccurrences(of: "NVIDIA GeForce GTX ", with: "")
            .replacingOccurrences(of: "NVIDIA GeForce ", with: "")
            .replacingOccurrences(of: "NVIDIA ", with: "")
    }
    static func mem(_ mb: Int) -> String {
        mb >= 1024 ? String(format: "%.1f GB", Double(mb) / 1024) : "\(mb) MB"
    }
}

struct ServerStatus: Identifiable {
    let alias: String
    let label: String
    var gpus: [GPUInfo] = []
    var error: String?
    var id: String { alias }
    var freeCount: Int { gpus.filter(\.isFree).count }
}

// MARK: - 监控核心

final class Monitor: ObservableObject {
    @Published var servers: [ServerStatus]
    @Published var lastUpdate: Date?

    private var hosts: [GPUHostConfig] = []
    private let query = """
        export LC_ALL=C
        nvidia-smi --query-gpu=index,uuid,name,utilization.gpu,memory.used,memory.total --format=csv,noheader,nounits || exit
        printf '%s\\n' TASKBOARD_PROCESSES
        apps=$(nvidia-smi --query-compute-apps=gpu_uuid,pid --format=csv,noheader,nounits) || exit
        printf '%s\\n' "$apps"
        printf '%s\\n' TASKBOARD_OWNERS
        uid=$(id -u) || exit
        printf '%s\\n' "$apps" | while IFS=, read -r uuid pid; do
            set -- $pid
            case "${1:-}" in ''|*[!0-9]*) continue ;; esac
            pid=$1
            owner=$(ps -o euid= -p "$pid") || continue
            set -- $owner
            case "${1:-}" in ''|*[!0-9]*) continue ;; esac
            if [ "$1" = "$uid" ]; then
                printf '%s,%s\\n' "$uuid" SELF
            else
                account=$(ps -o euser:128= -p "$pid") || continue
                set -- $account
                case "${1:-}" in ''|*[!a-zA-Z0-9_.-]*) continue ;; esac
                printf '%s,user:%s\\n' "$uuid" "$1"
            fi
        done
        printf '%s\\n' TASKBOARD_END
        """
    // 按服务器别名配置 Unix 账号对应的姓名缩写。
    private static let ownerAliases: [String: [String: String]] = [:]
    private var refreshing: Set<String> = []
    private var timer: Timer?

    init() {
        let rawHosts = (try? BoardConfigStore.loadStrict().gpuHosts) ?? []
        hosts = Self.deduplicatedHosts(rawHosts)
        servers = hosts.map { ServerStatus(alias: $0.alias, label: $0.label) }
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in
            DispatchQueue.main.async { self.refresh() }
        }
    }

    private static func deduplicatedHosts(_ raw: [GPUHostConfig]) -> [GPUHostConfig] {
        var seen: Set<String> = []
        var result: [GPUHostConfig] = []
        for host in raw {
            let alias = host.alias.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !alias.isEmpty, seen.insert(alias).inserted else { continue }
            result.append(GPUHostConfig(alias: alias, label: host.label))
        }
        return result
    }

    var totalFree: Int { servers.reduce(0) { $0 + $1.freeCount } }
    var totalCount: Int { servers.reduce(0) { $0 + $1.gpus.count } }
    var anyError: Bool { servers.contains { $0.error != nil || $0.gpus.contains(where: \.isUnknown) } }

    func syncHostsFromConfig() {
        guard let loaded = try? BoardConfigStore.loadStrict() else { return }
        let configured = Self.deduplicatedHosts(loaded.gpuHosts)
        guard configured != hosts else { return }
        hosts = configured
        let existing = Dictionary(servers.map { ($0.alias, $0) }, uniquingKeysWith: { first, _ in first })
        servers = configured.map { host in
            if let prev = existing[host.alias], prev.label == host.label {
                return prev
            }
            return ServerStatus(alias: host.alias, label: host.label)
        }
    }

    func refresh() {
        syncHostsFromConfig()
        guard !servers.isEmpty else { return }
        for idx in servers.indices {
            let alias = servers[idx].alias
            guard refreshing.insert(alias).inserted else { continue }
            let label = servers[idx].label
            DispatchQueue.global(qos: .utility).async {
                let (out, err, code) = Self.runSSH(alias, self.query)
                let status = Self.parse(alias: alias, label: label, output: out, stderr: err, code: code)
                DispatchQueue.main.async {
                    self.refreshing.remove(alias)
                    if let i = self.servers.firstIndex(where: { $0.alias == alias }) {
                        self.servers[i] = status
                        self.lastUpdate = Date()
                    }
                }
            }
        }
    }

    // MARK: SSH 与解析

    private final class PipeOutput: @unchecked Sendable {
        // The reader publishes once, before leaving the dispatch group.
        var data = Data()
    }

    private static func runSSH(_ alias: String, _ command: String) -> (String, String, Int32) {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/ssh")
        p.arguments = ["-n", "-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8",
                       "-o", "ControlMaster=no", "-o", "ControlPath=none", alias, command]
        p.currentDirectoryURL = URL(fileURLWithPath: "/")
        let out = Pipe(), err = Pipe(), stdin = Pipe()
        p.standardOutput = out
        p.standardError = err
        p.standardInput = stdin
        do {
            try p.run()
        } catch {
            log(alias, "spawn失败: \(error.localizedDescription)")
            return ("", "spawn失败", -1)
        }
        let timeout = DispatchWorkItem {
            if p.isRunning { kill(p.processIdentifier, SIGKILL) }
        }
        DispatchQueue.global().asyncAfter(deadline: .now() + 15, execute: timeout)
        let stderr = DispatchGroup()
        let stderrBuffer = PipeOutput()
        stderr.enter()
        DispatchQueue.global(qos: .utility).async {
            stderrBuffer.data = err.fileHandleForReading.readDataToEndOfFile()
            stderr.leave()
        }
        let data = out.fileHandleForReading.readDataToEndOfFile()
        p.waitUntilExit()
        timeout.cancel()
        stderr.wait()
        let e = String(data: stderrBuffer.data, encoding: .utf8) ?? ""
        let outStr = String(data: data, encoding: .utf8) ?? ""
        log(alias, "exit=\(p.terminationStatus) stdout=\(data.count)B stderr=\(e.prefix(200))")
        return (outStr, e, p.terminationStatus)
    }

    private static func log(_ host: String, _ msg: String) {
        let line = "\(Date()) [\(host)] \(msg)\n"
        let url = BoardConfigStore.debugLogURL
        try? FileManager.default.createDirectory(at: BoardConfigStore.directory, withIntermediateDirectories: true)
        if let handle = try? FileHandle(forWritingTo: url) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? line.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private static func parse(alias: String, label: String, output: String, stderr: String, code: Int32) -> ServerStatus {
        var status = ServerStatus(alias: alias, label: label)
        let lines = output.split(whereSeparator: \.isNewline).map(String.init)
        let metrics = lines.prefix { $0 != "TASKBOARD_PROCESSES" }
        func fields(_ line: String) -> [String] {
            line.components(separatedBy: ",").map { $0.trimmingCharacters(in: .whitespaces) }
        }
        let gpuIDs = Set(metrics.compactMap { line -> String? in
            let parts = fields(line)
            return parts.count == 6 ? parts[1] : nil
        })
        var occupied: Set<String>?
        var ownerLabels: [String: Set<String>] = [:]
        if code == 0, lines.last == "TASKBOARD_END",
           let start = lines.firstIndex(of: "TASKBOARD_PROCESSES"),
           let owners = lines.firstIndex(of: "TASKBOARD_OWNERS"), start < owners {
            let rows = lines[(start + 1)..<owners].map(fields)
            if rows.allSatisfy({ $0.count == 2 && gpuIDs.contains($0[0]) && (Int($0[1]) ?? 0) > 0 }) {
                occupied = Set(rows.map { $0[0] })
                for line in lines[(owners + 1)..<(lines.count - 1)] {
                    let parts = fields(line)
                    guard parts.count == 2, occupied?.contains(parts[0]) == true else { continue }
                    let owner = parts[1]
                    if owner == "SELF" {
                        ownerLabels[parts[0], default: []].insert("本账号")
                    } else if owner.hasPrefix("user:") {
                        let account = String(owner.dropFirst(5))
                        let label = ownerAliases[alias]?[account] ?? String(account.prefix(8))
                        ownerLabels[parts[0], default: []].insert(label)
                    }
                }
            }
        }
        var gpus: [GPUInfo] = []
        for line in metrics {
            let parts = fields(line)
            guard parts.count == 6, let idx = Int(parts[0]), parts[1].hasPrefix("GPU-"),
                  let util = Int(parts[3]), (0...100).contains(util),
                  let used = Int(parts[4]), let total = Int(parts[5]),
                  total > 0, (0...total).contains(used) else { continue }
            gpus.append(GPUInfo(index: idx, name: parts[2], util: util, memUsed: used, memTotal: total,
                                hasComputeProcess: occupied?.contains(parts[1]),
                                ownerLabels: (ownerLabels[parts[1]] ?? []).sorted()))
        }
        if gpus.isEmpty {
            status.error = stderr.split(separator: "\n").first.map(String.init) ?? (code == 0 ? "无输出" : "exit \(code)")
        } else {
            status.gpus = gpus.sorted { $0.index < $1.index }
        }
        return status
    }
}

// MARK: - 面板视图

private struct GPURow: View {
    let g: GPUInfo

    var body: some View {
        VStack(spacing: 3) {
            HStack(spacing: 6) {
                Circle()
                    .fill(g.statusColor)
                    .frame(width: 7, height: 7)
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
                ProgressView(value: Double(g.util) / 100)
                    .progressViewStyle(AlwaysColoredProgressViewStyle(color: g.statusColor))
                Text("\(g.util)%")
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

    var body: some View {
        VStack(spacing: 6) {
            HStack {
                Text(s.label).font(.system(size: 12, weight: .bold))
                Spacer()
                if s.error == nil {
                    Text(s.gpus.contains(where: \.isUnknown) ? "状态未知" : "\(s.freeCount)/\(s.gpus.count) 空闲")
                        .font(.system(size: 10, weight: .semibold))
                        .padding(.horizontal, 7)
                        .padding(.vertical, 2)
                        .background(Capsule().fill((s.freeCount > 0 ? Color(red: 0.05, green: 0.55, blue: 0.25) : Color(red: 0.80, green: 0.05, blue: 0.10)).opacity(0.15)))
                        .foregroundStyle(s.freeCount > 0 ? Color(red: 0.05, green: 0.55, blue: 0.25) : Color(red: 0.80, green: 0.05, blue: 0.10))
                } else {
                    Text("⚠️ \(s.error ?? "")").font(.system(size: 10)).foregroundStyle(.secondary)
                }
            }
            if s.error == nil {
                ForEach(s.gpus) { GPURow(g: $0) }
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.05)))
    }
}

private struct PinnedPopoverRedirectView: View {
    let onRedirect: (NSWindow?) -> Void
    @State private var hostingWindowRef = WeakWindowRef()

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
        if entries.contains(where: { $0.error != nil || $0.sample?.status.state == .failed }) {
            return .red
        }
        if entries.contains(where: { $0.sample?.status.state == .running }) {
            return .blue
        }
        if entries.contains(where: { $0.sample?.status.state == .waiting }) {
            return .orange
        }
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
                    historyError: taskMonitor.historyError,
                    onClose: { panelState.showingHistory = false }
                )
                .frame(height: 495)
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
                    Text(error).font(.system(size: 11)).foregroundStyle(.orange)
                }
                if let error = taskMonitor.registryError {
                    Text("任务列表：\(error)").font(.system(size: 11)).foregroundStyle(.orange)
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
                            panelState.syncState(entries: taskMonitor.entries)
                        },
                        onRemove: { entry in
                            taskMonitor.remove(entry.id, generation: entry.task.generation)
                        },
                        onOpenConfig: {
                            panelState.openConfigFile()
                        }
                    )
                    .id(categoryID)
                    .frame(height: 470)
                } else {
                    gpuPage
                }
            }
            HStack(spacing: 10) {
                Button {
                    panelState.reloadConfig(entries: taskMonitor.entries)
                    monitor.refresh()
                    taskMonitor.refresh(force: true)
                } label: {
                    Label("立即刷新", systemImage: "arrow.clockwise")
                        .font(.system(size: 11))
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .keyboardShortcut("r", modifiers: .command)
                Spacer()
                Button {
                    if !panelState.showingHistory {
                        taskMonitor.reloadHistory()
                    }
                    panelState.showingHistory.toggle()
                } label: {
                    Image(systemName: "clock.arrow.circlepath")
                        .font(.system(size: 11))
                        .foregroundStyle(panelState.showingHistory ? Color.accentColor : Color.secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(panelState.showingHistory ? "返回看板" : "查看任务历史")

                Button {
                    onTogglePin(hostingWindowRef.window?.frame, inPinnedWindow ? nil : hostingWindowRef.window)
                } label: {
                    Image(systemName: panelState.isPinned ? "pin.fill" : "pin")
                        .font(.system(size: 11))
                        .foregroundStyle(panelState.isPinned ? Color.accentColor : Color.secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help(panelState.isPinned ? "取消固定，恢复菜单栏弹窗" : "固定窗口到桌面前端")

                Button {
                    NSApplication.shared.terminate(nil)
                } label: {
                    Image(systemName: "power")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                        .frame(width: 18, height: 18)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .help("退出任务看板")
            }
        }
        .padding(12)
        .frame(width: 300)
        .background(WindowAccessor { window in
            hostingWindowRef.window = window
        })
        .onAppear {
            if !inPinnedWindow, hostingWindowRef.window?.isVisible != false {
                NSApp.activate(ignoringOtherApps: true)
            }
            panelState.reloadConfig(entries: taskMonitor.entries)
            taskMonitor.refresh(newTasksOnly: true)
            panelState.syncState(entries: taskMonitor.entries)
        }
        .onChange(of: entriesSyncSignature) { _ in
            panelState.syncState(entries: taskMonitor.entries)
        }
    }

    private var gpuPage: some View {
        VStack(spacing: 10) {
            HStack {
                Text("GPU 状态").font(.system(size: 13, weight: .bold))
                Spacer()
                if let t = monitor.lastUpdate, !monitor.servers.isEmpty {
                    Text(t.formatted(date: .omitted, time: .shortened))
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
                .frame(height: orderedPages.count <= 1 ? 470 : 445)
                .background(RoundedRectangle(cornerRadius: 9).fill(Color.primary.opacity(0.04)))
            } else {
                ScrollView {
                    VStack(spacing: 10) {
                        ForEach(monitor.servers) { ServerCard(s: $0) }
                    }
                }
                .frame(height: orderedPages.count <= 1 ? 470 : 445)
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
            TaskBoardApp.main()
        }
    }
}

struct TaskBoardApp: App {
    @StateObject private var monitor = Monitor()
    @StateObject private var taskMonitor = TaskMonitor()
    @StateObject private var panelState = PanelState()
    private let pinController = PinnedWindowController()

    private var barTitle: String {
        if monitor.servers.isEmpty {
            return taskMonitor.entries.isEmpty ? "看板" : "\(taskMonitor.entries.count) 任务"
        }
        if monitor.anyError && monitor.totalFree == 0 { return "⚠️" }
        let free = monitor.totalFree
        return "\(free)/\(monitor.totalCount)"
    }

    private var barDotColor: Color {
        if monitor.servers.isEmpty {
            return taskMonitor.entries.isEmpty ? .secondary : .accentColor
        }
        return monitor.totalFree > 0 ? .green : (monitor.anyError ? .orange : .red)
    }

    private var barIconName: String {
        if monitor.servers.isEmpty {
            return "checklist"
        }
        return monitor.anyError ? "exclamationmark.circle.fill" : "circle.fill"
    }

    private func focusPinned(closing popoverWindow: NSWindow?) {
        guard panelState.isPinned else { return }
        popoverWindow?.orderOut(nil)
        pinController.focus()
    }

    private func togglePin(anchorFrame: NSRect?, popoverWindow: NSWindow?) {
        if panelState.isPinned {
            panelState.isPinned = false
            pinController.close()
        } else {
            popoverWindow?.orderOut(nil)
            panelState.isPinned = true
            let pinnedContent = PanelView(
                monitor: monitor,
                taskMonitor: taskMonitor,
                panelState: panelState,
                inPinnedWindow: true,
                onTogglePin: { frame, window in
                    togglePin(anchorFrame: frame, popoverWindow: window)
                }
            )
            pinController.show(rootView: pinnedContent, anchorFrame: anchorFrame) {
                panelState.isPinned = false
            }
        }
    }

    var body: some Scene {
        MenuBarExtra {
            if panelState.isPinned {
                PinnedPopoverRedirectView { window in
                    focusPinned(closing: window)
                }
            } else {
                PanelView(
                    monitor: monitor,
                    taskMonitor: taskMonitor,
                    panelState: panelState,
                    inPinnedWindow: false,
                    onTogglePin: { frame, window in
                        togglePin(anchorFrame: frame, popoverWindow: window)
                    }
                )
            }
        } label: {
            HStack(spacing: 3) {
                Image(systemName: barIconName)
                    .font(.system(size: 9))
                    .foregroundStyle(barDotColor)
                Text(barTitle)
                    .font(.system(size: 12, weight: .medium))
            }
            .accessibilityLabel("任务看板 · \(barTitle)")
        }
        .menuBarExtraStyle(.window)
    }
}
