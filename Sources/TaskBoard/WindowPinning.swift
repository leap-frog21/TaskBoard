import AppKit
import Foundation
import SwiftUI

struct GPUHostConfig: Codable, Equatable {
    var alias: String
    var label: String
}

struct TaskCategoryConfig: Codable, Identifiable, Equatable {
    var id: String
    var title: String
    var tags: [String] = []
    var matchSourceTypes: [String] = []
    var matchHostKeywords: [String] = []
    var matchTextKeywords: [String] = []

    static let defaults: [TaskCategoryConfig] = [
        TaskCategoryConfig(
            id: "lab",
            title: "课题组",
            tags: ["lab", "课题组"],
            matchSourceTypes: [],
            matchHostKeywords: ["lab-gpu", "4090"],
            matchTextKeywords: []
        ),
        TaskCategoryConfig(
            id: "hpc",
            title: "超算",
            tags: ["hpc", "超算", "slurm"],
            matchSourceTypes: ["slurm"],
            matchHostKeywords: ["hpc"],
            matchTextKeywords: []
        )
    ]

    init(
        id: String,
        title: String,
        tags: [String] = [],
        matchSourceTypes: [String] = [],
        matchHostKeywords: [String] = [],
        matchTextKeywords: [String] = []
    ) {
        self.id = id
        self.title = title
        self.tags = tags
        self.matchSourceTypes = matchSourceTypes
        self.matchHostKeywords = matchHostKeywords
        self.matchTextKeywords = matchTextKeywords
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.title = try container.decode(String.self, forKey: .title)
        self.tags = try container.decodeIfPresent([String].self, forKey: .tags) ?? []
        self.matchSourceTypes = try container.decodeIfPresent([String].self, forKey: .matchSourceTypes) ?? []
        self.matchHostKeywords = try container.decodeIfPresent([String].self, forKey: .matchHostKeywords) ?? []
        self.matchTextKeywords = try container.decodeIfPresent([String].self, forKey: .matchTextKeywords) ?? []
    }

    func matchesAliasTag(_ normalizedLowercasedTag: String) -> Bool {
        tags.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalizedLowercasedTag }
    }

    func matchesSourceType(_ task: WatchedTask) -> Bool {
        matchSourceTypes.contains {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == task.source.typeName
        }
    }

    func matchesHostKeyword(_ task: WatchedTask) -> Bool {
        guard let hostText = task.source.hostSearchableText?.lowercased(), !hostText.isEmpty else {
            return false
        }
        return matchHostKeywords.contains {
            let keyword = $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return !keyword.isEmpty && hostText.contains(keyword)
        }
    }

    func matchesTextKeyword(_ task: WatchedTask) -> Bool {
        let titleAndLabel = (task.name + " " + task.source.label).lowercased()
        return matchTextKeywords.contains {
            let keyword = $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return !keyword.isEmpty && titleAndLabel.contains(keyword)
        }
    }
}

struct BoardConfig: Codable {
    var pageOrder: [String] = [PanelState.gpuPageID, "lab", "hpc", PanelState.otherCategoryID]
    var taskOrder: [String: [String]] = [:]
    var categories: [TaskCategoryConfig] = TaskCategoryConfig.defaults
    var gpuHosts: [GPUHostConfig] = []

    init(
        pageOrder: [String] = [PanelState.gpuPageID, "lab", "hpc", PanelState.otherCategoryID],
        taskOrder: [String: [String]] = [:],
        categories: [TaskCategoryConfig] = TaskCategoryConfig.defaults,
        gpuHosts: [GPUHostConfig] = []
    ) {
        self.pageOrder = pageOrder
        self.taskOrder = taskOrder
        self.categories = categories
        self.gpuHosts = gpuHosts
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.pageOrder = try container.decodeIfPresent([String].self, forKey: .pageOrder)
            ?? [PanelState.gpuPageID, "lab", "hpc", PanelState.otherCategoryID]
        self.taskOrder = try container.decodeIfPresent([String: [String]].self, forKey: .taskOrder) ?? [:]
        self.categories = try container.decodeIfPresent([TaskCategoryConfig].self, forKey: .categories)
            ?? TaskCategoryConfig.defaults
        self.gpuHosts = try container.decodeIfPresent([GPUHostConfig].self, forKey: .gpuHosts) ?? []
    }
}

enum BoardConfigStore {
    static let directory = URL.applicationSupportDirectory
        .appendingPathComponent("TaskBoard", isDirectory: true)
    static let fileURL = directory.appendingPathComponent("config.json")
    static let debugLogURL = directory.appendingPathComponent("ssh_debug.log")
    private static let lockURL = directory.appendingPathComponent(".config.lock")

    private static func withConfigLock<T>(_ body: () throws -> T) throws -> T {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let fd = open(lockURL.path, O_CREAT | O_RDWR, 0o644)
        guard fd >= 0 else {
            throw TaskWatchError(message: "无法打开配置锁文件（errno \(errno)）。")
        }
        guard flock(fd, LOCK_EX) == 0 else {
            let code = errno
            close(fd)
            throw TaskWatchError(message: "无法获取配置锁（errno \(code)）。")
        }
        defer {
            flock(fd, LOCK_UN)
            close(fd)
        }
        return try body()
    }

    private static func readUnlocked() throws -> BoardConfig {
        guard FileManager.default.fileExists(atPath: fileURL.path) else {
            return BoardConfig()
        }
        let data: Data
        do {
            data = try Data(contentsOf: fileURL)
        } catch {
            throw TaskWatchError(message: "无法读取 config.json（已保留原文件）：\(error.localizedDescription)")
        }
        do {
            return try JSONDecoder().decode(BoardConfig.self, from: data)
        } catch {
            throw TaskWatchError(message: "config.json 格式无效（已保留原文件）：\(error.localizedDescription)")
        }
    }

    private static func writeUnlocked(_ config: BoardConfig) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(config).write(to: fileURL, options: .atomic)
    }

    static func loadStrict() throws -> BoardConfig {
        try withConfigLock {
            try readUnlocked()
        }
    }

    static func update(_ mutate: (inout BoardConfig) -> Void) throws {
        try withConfigLock {
            var config = try readUnlocked()
            mutate(&config)
            try writeUnlocked(config)
        }
    }

    static func ensureConfigFileExists() throws {
        try withConfigLock {
            guard !FileManager.default.fileExists(atPath: fileURL.path) else { return }
            try writeUnlocked(BoardConfig())
        }
    }
}

@MainActor
final class PanelState: ObservableObject {
    nonisolated static let gpuPageID = "gpu"
    nonisolated static let otherCategoryID = "other"

    @Published var categories: [TaskCategoryConfig]
    @Published var pageOrder: [String]
    @Published var taskOrder: [String: [String]]
    @Published var selectedPageID: String
    @Published var expandedGenerations: Set<UUID> = []
    @Published var showingHistory = false
    @Published var isPinned = false
    @Published private(set) var configError: String?

    init() {
        do {
            let loaded = try BoardConfigStore.loadStrict()
            let cleanedCategories = Self.sanitizeCategories(loaded.categories)
            self.categories = cleanedCategories
            self.pageOrder = Self.normalizedPageOrder(loaded.pageOrder, categories: cleanedCategories)
            self.taskOrder = loaded.taskOrder
            self.configError = nil
        } catch {
            let fallback = TaskCategoryConfig.defaults
            self.categories = fallback
            self.pageOrder = Self.normalizedPageOrder([], categories: fallback)
            self.taskOrder = [:]
            self.configError = error.localizedDescription
        }
        self.selectedPageID = Self.gpuPageID
    }

    private static func sanitizeCategories(_ raw: [TaskCategoryConfig]) -> [TaskCategoryConfig] {
        var seenLowercased: Set<String> = [
            gpuPageID.lowercased(),
            otherCategoryID.lowercased(),
            "其他"
        ]
        var result: [TaskCategoryConfig] = []
        for item in raw {
            let cleanID = item.id.trimmingCharacters(in: .whitespacesAndNewlines)
            let cleanTitle = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            let loweredID = cleanID.lowercased()
            let hasInvalidChars = item.id.contains(where: { $0 == "\n" || $0 == "\r" || $0 == "\t" })
            guard !cleanID.isEmpty, !cleanID.hasPrefix("-"), !hasInvalidChars,
                  !cleanTitle.isEmpty, seenLowercased.insert(loweredID).inserted else { continue }
            var copy = item
            copy.id = cleanID
            copy.title = cleanTitle
            result.append(copy)
        }
        return result
    }

    private static func normalizedPageOrder(_ order: [String], categories: [TaskCategoryConfig]) -> [String] {
        let validIDs = Set([gpuPageID, otherCategoryID] + categories.map(\.id))
        var seen: Set<String> = []
        var next: [String] = []
        for id in order where validIDs.contains(id) && seen.insert(id).inserted {
            next.append(id)
        }
        if !seen.contains(gpuPageID) {
            next.insert(gpuPageID, at: 0)
            seen.insert(gpuPageID)
        }
        for category in categories where seen.insert(category.id).inserted {
            if let otherIdx = next.firstIndex(of: otherCategoryID) {
                next.insert(category.id, at: otherIdx)
            } else {
                next.append(category.id)
            }
        }
        if !seen.contains(otherCategoryID) {
            next.append(otherCategoryID)
        }
        return next
    }

    func reloadConfig(entries: [WatchedTaskState]) {
        do {
            let loaded = try BoardConfigStore.loadStrict()
            let cleaned = Self.sanitizeCategories(loaded.categories)
            if cleaned != categories {
                categories = cleaned
            }
            let nextOrder = Self.normalizedPageOrder(loaded.pageOrder, categories: cleaned)
            if nextOrder != pageOrder {
                pageOrder = nextOrder
            }
            if loaded.taskOrder != taskOrder {
                taskOrder = loaded.taskOrder
            }
            configError = nil
            syncState(entries: entries)
        } catch {
            configError = error.localizedDescription
        }
    }

    func openConfigFile() {
        do {
            try BoardConfigStore.ensureConfigFileExists()
            let opened = NSWorkspace.shared.open(BoardConfigStore.fileURL)
            if opened {
                if configError?.hasPrefix("无法打开 config.json") == true {
                    configError = nil
                }
            } else {
                configError = "无法打开 config.json（系统未找到默认编辑器）。"
            }
        } catch {
            configError = "无法打开 config.json · \(error.localizedDescription)"
        }
    }

    func categoryID(for task: WatchedTask) -> String {
        if let rawTag = task.tag?.trimmingCharacters(in: .whitespacesAndNewlines), !rawTag.isEmpty {
            let lowered = rawTag.lowercased()
            if lowered == Self.otherCategoryID || rawTag == "其他" {
                return Self.otherCategoryID
            }
            if let byID = categories.first(where: { $0.id.lowercased() == lowered }) {
                return byID.id
            }
            if let byTitle = categories.first(where: { $0.title.lowercased() == lowered }) {
                return byTitle.id
            }
            if let byAlias = categories.first(where: { $0.matchesAliasTag(lowered) }) {
                return byAlias.id
            }
            return Self.otherCategoryID
        }
        if let byType = categories.first(where: { $0.matchesSourceType(task) }) {
            return byType.id
        }
        if let byHost = categories.first(where: { $0.matchesHostKeyword(task) }) {
            return byHost.id
        }
        if let byText = categories.first(where: { $0.matchesTextKeyword(task) }) {
            return byText.id
        }
        return Self.otherCategoryID
    }

    func categoryTitle(for categoryID: String) -> String {
        if categoryID == Self.otherCategoryID { return "其他" }
        return categories.first { $0.id == categoryID }?.title ?? categoryID
    }

    var allCategoryOptions: [(id: String, title: String)] {
        categories.map { ($0.id, $0.title) } + [(Self.otherCategoryID, "其他")]
    }

    func orderedEntries(for categoryID: String, from entries: [WatchedTaskState]) -> [WatchedTaskState] {
        let matching = entries.filter { self.categoryID(for: $0.task) == categoryID }
        let order = taskOrder[categoryID] ?? []
        let map = Dictionary(uniqueKeysWithValues: matching.map { ($0.id, $0) })
        var seen: Set<String> = []
        var result: [WatchedTaskState] = []
        for id in order where seen.insert(id).inserted {
            if let entry = map[id] {
                result.append(entry)
            }
        }
        for entry in matching where seen.insert(entry.id).inserted {
            result.append(entry)
        }
        return result
    }

    func visiblePageIDs(for entries: [WatchedTaskState]) -> [String] {
        var activeCategories: Set<String> = []
        for entry in entries {
            activeCategories.insert(categoryID(for: entry.task))
        }
        let normalized = Self.normalizedPageOrder(pageOrder, categories: categories)
        return normalized.filter { $0 == Self.gpuPageID || activeCategories.contains($0) }
    }

    func syncState(entries: [WatchedTaskState]) {
        let nextPageOrder = Self.normalizedPageOrder(pageOrder, categories: categories)
        var groupedIDs: [String: [String]] = [:]
        for entry in entries {
            let catID = categoryID(for: entry.task)
            groupedIDs[catID, default: []].append(entry.id)
        }

        var nextTaskOrder: [String: [String]] = [:]
        for (catID, ids) in groupedIDs {
            let valid = Set(ids)
            var seen: Set<String> = []
            var ordered: [String] = []
            for id in (taskOrder[catID] ?? []) where valid.contains(id) && seen.insert(id).inserted {
                ordered.append(id)
            }
            for id in ids where seen.insert(id).inserted {
                ordered.append(id)
            }
            nextTaskOrder[catID] = ordered
        }

        let pageOrderChanged = nextPageOrder != pageOrder
        let taskOrderChanged = nextTaskOrder != taskOrder
        if pageOrderChanged {
            pageOrder = nextPageOrder
        }
        if taskOrderChanged {
            taskOrder = nextTaskOrder
        }
        if pageOrderChanged || taskOrderChanged {
            persistOrders(updatePageOrder: pageOrderChanged, updateFullTaskOrder: taskOrderChanged)
        }

        let validGenerations = Set(entries.map(\.task.generation))
        let prunedExpanded = expandedGenerations.intersection(validGenerations)
        if prunedExpanded != expandedGenerations {
            expandedGenerations = prunedExpanded
        }

        let visible = visiblePageIDs(for: entries)
        if !visible.contains(selectedPageID) {
            selectedPageID = visible.first ?? Self.gpuPageID
        }
    }

    func movePageToFront(_ id: String) {
        guard let index = pageOrder.firstIndex(of: id), index > 0 else { return }
        pageOrder.remove(at: index)
        pageOrder.insert(id, at: 0)
        persistOrders(updatePageOrder: true, updateFullTaskOrder: false)
    }

    func movePageLeft(_ id: String, visibleIDs: [String]) {
        guard let visibleIdx = visibleIDs.firstIndex(of: id), visibleIdx > 0 else { return }
        let neighborID = visibleIDs[visibleIdx - 1]
        guard let currentIdx = pageOrder.firstIndex(of: id),
              let neighborIdx = pageOrder.firstIndex(of: neighborID) else { return }
        pageOrder.remove(at: currentIdx)
        let targetIdx = currentIdx > neighborIdx ? neighborIdx : max(0, neighborIdx - 1)
        pageOrder.insert(id, at: targetIdx)
        persistOrders(updatePageOrder: true, updateFullTaskOrder: false)
    }

    func movePageRight(_ id: String, visibleIDs: [String]) {
        guard let visibleIdx = visibleIDs.firstIndex(of: id), visibleIdx + 1 < visibleIDs.count else { return }
        let neighborID = visibleIDs[visibleIdx + 1]
        guard let currentIdx = pageOrder.firstIndex(of: id),
              let neighborIdx = pageOrder.firstIndex(of: neighborID) else { return }
        pageOrder.remove(at: currentIdx)
        let targetIdx = currentIdx < neighborIdx ? neighborIdx : min(pageOrder.count, neighborIdx + 1)
        pageOrder.insert(id, at: targetIdx)
        persistOrders(updatePageOrder: true, updateFullTaskOrder: false)
    }

    func reorderTask(_ taskID: String, in categoryID: String, toIndex targetIndex: Int, orderedIDs: [String], persistNow: Bool) {
        var list = orderedIDs
        guard let fromIndex = list.firstIndex(of: taskID) else { return }
        let clampedTarget = min(max(targetIndex, 0), list.count - 1)
        guard fromIndex != clampedTarget else { return }
        list.remove(at: fromIndex)
        list.insert(taskID, at: clampedTarget)
        taskOrder[categoryID] = list
        if persistNow {
            persistCategoryTaskOrder(categoryID)
        }
    }

    func moveTaskToTop(_ taskID: String, in categoryID: String, orderedIDs: [String]) {
        reorderTask(taskID, in: categoryID, toIndex: 0, orderedIDs: orderedIDs, persistNow: true)
    }

    func moveTaskUp(_ taskID: String, in categoryID: String, orderedIDs: [String]) {
        guard let idx = orderedIDs.firstIndex(of: taskID), idx > 0 else { return }
        reorderTask(taskID, in: categoryID, toIndex: idx - 1, orderedIDs: orderedIDs, persistNow: true)
    }

    func moveTaskDown(_ taskID: String, in categoryID: String, orderedIDs: [String]) {
        guard let idx = orderedIDs.firstIndex(of: taskID), idx + 1 < orderedIDs.count else { return }
        reorderTask(taskID, in: categoryID, toIndex: idx + 1, orderedIDs: orderedIDs, persistNow: true)
    }

    func restoreTaskOrder(_ orderedIDs: [String], for categoryID: String) {
        taskOrder[categoryID] = orderedIDs
    }

    func commitTaskOrder(for categoryID: String) {
        persistCategoryTaskOrder(categoryID)
    }

    func toggleExpanded(_ generation: UUID) {
        if expandedGenerations.contains(generation) {
            expandedGenerations.remove(generation)
        } else {
            expandedGenerations.insert(generation)
        }
    }

    private func persistOrders(updatePageOrder: Bool, updateFullTaskOrder: Bool) {
        let pageSnapshot = pageOrder
        let taskSnapshot = taskOrder
        do {
            try BoardConfigStore.update { config in
                if updatePageOrder {
                    config.pageOrder = pageSnapshot
                }
                if updateFullTaskOrder {
                    config.taskOrder = taskSnapshot
                }
            }
            configError = nil
        } catch {
            configError = error.localizedDescription
        }
    }

    private func persistCategoryTaskOrder(_ categoryID: String) {
        guard let list = taskOrder[categoryID] else { return }
        do {
            try BoardConfigStore.update { config in
                config.taskOrder[categoryID] = list
            }
            configError = nil
        } catch {
            configError = error.localizedDescription
        }
    }
}

final class WeakWindowRef {
    weak var window: NSWindow?
}

private final class FloatingBoardPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}

@MainActor
final class PinnedWindowController: NSObject, NSWindowDelegate {
    private var panel: FloatingBoardPanel?
    private var onCloseHandler: (() -> Void)?

    func show<Content: View>(rootView: Content, anchorFrame: NSRect?, onClose: @escaping () -> Void) {
        self.onCloseHandler = onClose
        if let existing = panel {
            existing.contentView = NSHostingView(rootView: rootView)
            existing.orderFrontRegardless()
            return
        }

        let hostingView = NSHostingView(rootView: rootView)
        let fitting = hostingView.fittingSize
        let size = NSSize(width: max(300, fitting.width), height: max(520, fitting.height))

        let panel = FloatingBoardPanel(
            contentRect: NSRect(origin: .zero, size: size),
            styleMask: [.titled, .fullSizeContentView, .nonactivatingPanel],
            backing: .buffered,
            defer: false
        )
        panel.titleVisibility = .hidden
        panel.titlebarAppearsTransparent = true
        panel.isMovableByWindowBackground = true
        panel.isFloatingPanel = true
        panel.becomesKeyOnlyIfNeeded = true
        panel.level = .floating
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isReleasedWhenClosed = false
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.standardWindowButton(.miniaturizeButton)?.isHidden = true
        panel.standardWindowButton(.zoomButton)?.isHidden = true
        panel.backgroundColor = .windowBackgroundColor
        panel.delegate = self
        panel.contentView = hostingView

        if let anchorFrame {
            let origin = NSPoint(
                x: anchorFrame.maxX - size.width,
                y: anchorFrame.maxY - size.height
            )
            panel.setFrame(clampedFrame(NSRect(origin: origin, size: size)), display: false)
        } else if let screen = NSScreen.main?.visibleFrame {
            let origin = NSPoint(x: screen.maxX - size.width - 16, y: screen.maxY - size.height - 16)
            panel.setFrame(NSRect(origin: origin, size: size), display: false)
        }

        self.panel = panel
        panel.orderFrontRegardless()
    }

    func close() {
        let current = panel
        panel = nil
        onCloseHandler = nil
        current?.delegate = nil
        current?.orderOut(nil)
        current?.contentView = nil
        current?.close()
    }

    func focus() {
        panel?.orderFrontRegardless()
    }

    func windowWillClose(_ notification: Notification) {
        let current = panel
        panel = nil
        let handler = onCloseHandler
        onCloseHandler = nil
        current?.delegate = nil
        current?.contentView = nil
        handler?()
    }

    private func clampedFrame(_ frame: NSRect) -> NSRect {
        let screenFrame = (NSScreen.screens.first { $0.frame.intersects(frame) } ?? NSScreen.main)?.visibleFrame
        guard let visible = screenFrame else { return frame }
        var result = frame
        if result.maxX > visible.maxX { result.origin.x = visible.maxX - result.width }
        if result.minX < visible.minX { result.origin.x = visible.minX }
        if result.maxY > visible.maxY { result.origin.y = visible.maxY - result.height }
        if result.minY < visible.minY { result.origin.y = visible.minY }
        return result
    }
}

private final class WindowObserverView: NSView {
    var onWindowChange: ((NSWindow?) -> Void)?
    var onWindowPresent: ((NSWindow) -> Void)?
    private weak var observedWindow: NSWindow?

    deinit {
        stopObserving()
    }

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        updateObservedWindow(window)
        onWindowChange?(window)
        if let window, window.isVisible, window.isKeyWindow {
            schedulePresent(for: window)
        }
    }

    private func updateObservedWindow(_ nextWindow: NSWindow?) {
        guard observedWindow !== nextWindow else { return }
        stopObserving()
        observedWindow = nextWindow
        guard let nextWindow else { return }
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleWindowDidBecomeKey(_:)),
            name: NSWindow.didBecomeKeyNotification,
            object: nextWindow
        )
    }

    private func stopObserving() {
        guard let observedWindow else { return }
        NotificationCenter.default.removeObserver(
            self,
            name: NSWindow.didBecomeKeyNotification,
            object: observedWindow
        )
        self.observedWindow = nil
    }

    @objc private func handleWindowDidBecomeKey(_ notification: Notification) {
        guard let window = notification.object as? NSWindow, window.isVisible else { return }
        schedulePresent(for: window)
    }

    private func schedulePresent(for window: NSWindow) {
        DispatchQueue.main.async { [weak self, weak window] in
            guard let self, let window, window.isVisible else { return }
            self.onWindowPresent?(window)
        }
    }
}

struct AlwaysColoredProgressViewStyle: ProgressViewStyle {
    let color: Color

    func makeBody(configuration: Configuration) -> some View {
        let fraction = min(max(configuration.fractionCompleted ?? 0, 0), 1)
        GeometryReader { proxy in
            let height = proxy.size.height
            let width = proxy.size.width
            let fillWidth = min(width, max(height * 1.4, width * fraction))
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.primary.opacity(0.12))
                Capsule()
                    .fill(color)
                    .frame(width: fillWidth)
            }
        }
        .frame(height: 3.5)
        .layoutPriority(-1)
    }
}

struct WindowAccessor: NSViewRepresentable {
    let onResolve: (NSWindow?) -> Void
    var onWindowPresent: ((NSWindow) -> Void)? = nil

    func makeNSView(context: Context) -> NSView {
        let view = WindowObserverView()
        view.onWindowChange = onResolve
        view.onWindowPresent = onWindowPresent
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        guard let observer = nsView as? WindowObserverView else { return }
        observer.onWindowChange = onResolve
        observer.onWindowPresent = onWindowPresent
        onResolve(observer.window)
    }
}
