import AppKit
import SwiftUI
import TaskBoardCore

extension BoardConfig {
    var gpuThresholds: GPUThresholds {
        GPUThresholds(maxUtil: gpuIdleMaxUtil, maxMemPercent: gpuIdleMaxMemPercent)
    }
}

@MainActor
final class PanelState: ObservableObject {
    nonisolated static let gpuPageID = BoardConfig.gpuPageID
    nonisolated static let otherCategoryID = BoardConfig.otherCategoryID

    @Published var categories: [TaskCategoryConfig]
    @Published var pageOrder: [String]
    @Published var taskOrder: [String: [String]]
    @Published var selectedPageID: String
    @Published var expandedGenerations: Set<UUID> = []
    @Published var showingHistory = false
    @Published var isPinned = false
    @Published private(set) var configError: String?

    @Published private(set) var config = BoardConfig()
    var onConfigChanged: ((BoardConfig) -> Void)?
    private var pendingFrame: DispatchWorkItem?
    private var latestEntries: [WatchedTaskState] = []
    private var latestHasLoadedEntries = false
    private var revision = 0
    var notificationsEnabled: Bool { config.notifications.enabled }
    var notificationConfig: NotificationConfig { config.notifications }
    var refreshInterval: TimeInterval { config.clampedRefreshInterval }
    var gpuThresholds: GPUThresholds { config.gpuThresholds }
    var ownerAliases: [String: [String: String]] { config.ownerAliases }
    var verboseDebugLog: Bool { config.verboseDebugLog }
    var pinnedWindowConfig: PinnedWindowConfig? { config.pinnedWindow }
    var appearance: BoardAppearance { config.appearance }
    var boardTitle: String { config.boardTitle }
    var titleFontName: String { config.titleFontName }

    init() {
        let result = Result { try BoardConfigStore.shared.loadStrict() }
        let initial = (try? result.get()) ?? BoardConfig()
        let cleaned = BoardRouting.sanitizeCategories(initial.categories)
        categories = cleaned
        pageOrder = BoardRouting.normalizedPageOrder(initial.pageOrder, categories: cleaned)
        taskOrder = initial.taskOrder
        selectedPageID = BoardConfig.gpuPageID
        config = initial
        if case .failure(let error) = result { configError = error.localizedDescription }
    }

    private func perform(_ work: @escaping (BoardConfigStore) throws -> Void,
                         then completion: @escaping () -> Void = {}) {
        let store = BoardConfigStore.shared
        store.ioQueue.async {
            let result = Result { try work(store) }
            DispatchQueue.main.async {
                switch result {
                case .success: completion()
                case .failure(let error): self.configError = error.localizedDescription
                }
            }
        }
    }

    func reloadConfig(
        entries: [WatchedTaskState],
        hasLoadedEntries: Bool = true,
        onComplete: ((Bool) -> Void)? = nil
    ) {
        latestEntries = entries
        latestHasLoadedEntries = hasLoadedEntries
        let snapshot = revision
        let store = BoardConfigStore.shared
        store.ioQueue.async {
            let result = Result { try store.loadStrict() }
            DispatchQueue.main.async {
                guard snapshot == self.revision else {
                    self.reloadConfig(
                        entries: self.latestEntries,
                        hasLoadedEntries: self.latestHasLoadedEntries,
                        onComplete: onComplete
                    )
                    return
                }
                do {
                    var loaded = try result.get()
                    if self.pendingFrame != nil { loaded.pinnedWindow = self.config.pinnedWindow }
                    self.config = loaded
                    self.configError = nil
                    self.categories = BoardRouting.sanitizeCategories(loaded.categories)
                    self.pageOrder = BoardRouting.normalizedPageOrder(loaded.pageOrder, categories: self.categories)
                    self.taskOrder = loaded.taskOrder
                    self.syncState(entries: self.latestEntries, hasLoadedEntries: self.latestHasLoadedEntries)
                    self.onConfigChanged?(loaded)
                    onComplete?(true)
                } catch {
                    self.configError = error.localizedDescription
                    onComplete?(false)
                }
            }
        }
    }

    func openConfigFile() {
        perform({ try $0.ensureConfigFileExists() }) {
            if !NSWorkspace.shared.open(BoardConfigStore.shared.fileURL) {
                self.configError = "无法打开 config.json"
            }
        }
    }

    private func update(_ change: @escaping (inout BoardConfig) -> Void) {
        revision += 1
        change(&config)
        perform { try $0.update(change) }
    }

    func setNotificationsEnabled(_ enabled: Bool) {
        update { $0.notifications.enabled = enabled }
        onConfigChanged?(config)
    }

    func setNotificationOptions(
        enabled: Bool? = nil,
        taskCompleted: Bool? = nil,
        taskFailed: Bool? = nil,
        gpuAvailable: Bool? = nil
    ) {
        update {
            if let enabled { $0.notifications.enabled = enabled }
            if let taskCompleted { $0.notifications.taskCompleted = taskCompleted }
            if let taskFailed { $0.notifications.taskFailed = taskFailed }
            if let gpuAvailable { $0.notifications.gpuAvailable = gpuAvailable }
        }
        onConfigChanged?(config)
    }

    func setAppearance(_ appearance: BoardAppearance) {
        guard config.appearance != appearance else { return }
        update { $0.appearance = appearance }
    }

    func setBoardTitle(_ title: String) {
        guard config.boardTitle != title else { return }
        update { $0.boardTitle = title }
    }

    func setTitleFontName(_ fontName: String) {
        guard config.titleFontName != fontName else { return }
        update { $0.titleFontName = fontName }
    }

    func setRefreshIntervalSeconds(_ seconds: Int) {
        let clamped = min(max(seconds, 15), 3600)
        guard config.refreshIntervalSeconds != clamped else { return }
        update { $0.refreshIntervalSeconds = clamped }
        onConfigChanged?(config)
    }

    func setGPUIdleMaxUtil(_ value: Int) {
        let clamped = min(max(value, 0), 100)
        guard config.gpuIdleMaxUtil != clamped else { return }
        update { $0.gpuIdleMaxUtil = clamped }
        onConfigChanged?(config)
    }

    func setGPUIdleMaxMemPercent(_ value: Int) {
        let clamped = min(max(value, 0), 100)
        guard config.gpuIdleMaxMemPercent != clamped else { return }
        update { $0.gpuIdleMaxMemPercent = clamped }
        onConfigChanged?(config)
    }

    func revealConfigDirectory() {
        perform({ try $0.ensureConfigFileExists() }) {
            NSWorkspace.shared.activateFileViewerSelecting([BoardConfigStore.shared.fileURL])
        }
    }

    func openConfigInTextEditor() {
        perform({ try $0.ensureConfigFileExists() }) {
            let url = BoardConfigStore.shared.fileURL
            let textEdit = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
            if FileManager.default.fileExists(atPath: textEdit.path) {
                NSWorkspace.shared.open([url], withApplicationAt: textEdit, configuration: NSWorkspace.OpenConfiguration()) { _, error in
                    if error != nil {
                        DispatchQueue.main.async { _ = NSWorkspace.shared.open(url) }
                    }
                }
            } else if !NSWorkspace.shared.open(url) {
                self.configError = "无法打开 config.json"
            }
        }
    }

    func toggleLightDark(systemColorScheme: ColorScheme) {
        let currentlyLight: Bool
        switch config.appearance {
        case .lightFrosted: currentlyLight = true
        case .darkFrosted: currentlyLight = false
        case .system: currentlyLight = (systemColorScheme == .light)
        }
        setAppearance(currentlyLight ? .darkFrosted : .lightFrosted)
    }

    func savePinnedWindow(frame: NSRect?, isPinned: Bool) {
        let changed = pinnedWindowConfig?.isPinned != isPinned
        var value = pinnedWindowConfig ?? PinnedWindowConfig()
        value.isPinned = isPinned
        if let frame {
            value.originX = frame.minX
            value.originY = frame.minY
            value.width = frame.width
            value.height = frame.height
        }
        config.pinnedWindow = value
        pendingFrame?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.flushPinnedWindow() }
        pendingFrame = item
        if changed { flushPinnedWindow() }
        else { DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: item) }
    }

    func saveWindowSize(_ size: NSSize) {
        var value = pinnedWindowConfig ?? PinnedWindowConfig()
        value.width = size.width
        value.height = size.height
        config.pinnedWindow = value
        pendingFrame?.cancel()
        let item = DispatchWorkItem { [weak self] in self?.flushPinnedWindow() }
        pendingFrame = item
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.35, execute: item)
    }

    func flushPinnedWindow() {
        guard pendingFrame != nil, let value = pinnedWindowConfig else { return }
        pendingFrame = nil
        savePinnedWindowConfig(value)
    }

    private func savePinnedWindowConfig(_ value: PinnedWindowConfig) {
        update { $0.pinnedWindow = value }
    }

    func categoryID(for task: WatchedTask) -> String {
        BoardRouting.categoryID(for: task, categories: categories)
    }

    func categoryTitle(for categoryID: String) -> String {
        BoardRouting.categoryTitle(for: categoryID, categories: categories)
    }

    var allCategoryOptions: [(id: String, title: String)] {
        categories.map { ($0.id, $0.title) } + [(Self.otherCategoryID, "其他")]
    }

    func orderedEntries(for categoryID: String, from entries: [WatchedTaskState]) -> [WatchedTaskState] {
        BoardRouting.orderedEntries(for: categoryID, from: entries, categories: categories, taskOrder: taskOrder)
    }

    func visiblePageIDs(for entries: [WatchedTaskState]) -> [String] {
        BoardRouting.visiblePageIDs(for: entries, categories: categories, pageOrder: pageOrder)
    }

    func syncState(entries: [WatchedTaskState], hasLoadedEntries: Bool = true) {
        latestEntries = entries
        let nextPageOrder = BoardRouting.normalizedPageOrder(pageOrder, categories: categories)
        let nextTaskOrder = hasLoadedEntries
            ? BoardRouting.syncedTaskOrder(entries: entries, categories: categories, currentTaskOrder: taskOrder)
            : taskOrder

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
        update {
            if updatePageOrder { $0.pageOrder = pageSnapshot }
            if updateFullTaskOrder { $0.taskOrder = taskSnapshot }
        }
    }

    private func persistCategoryTaskOrder(_ categoryID: String) {
        guard let list = taskOrder[categoryID] else { return }
        update { $0.taskOrder[categoryID] = list }
    }
}
