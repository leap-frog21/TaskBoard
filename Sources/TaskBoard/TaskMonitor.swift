import AppKit
import SwiftUI
import TaskBoardCore

@MainActor
final class TaskMonitor: ObservableObject {
    @Published private(set) var entries: [WatchedTaskState] = []
    @Published private(set) var hasLoadedInitialEntries = false
    @Published private(set) var history: [TaskHistoryRecord] = []
    @Published private(set) var refreshingGenerations: Set<UUID> = []
    @Published private(set) var recentlyArchived: [WatchedTask] = []
    @Published private(set) var registryError: String?
    @Published private(set) var historyError: String?
    @Published private(set) var rewatchMessage: String?
    private let workers = OperationQueue()
    private var timer: Timer?
    private var wake: NSObjectProtocol?
    private var observer: DispatchSourceFileSystemObject?
    private var undoExpiry: DispatchWorkItem?
    private var notifications = NotificationConfig()

    init(config: BoardConfig) {
        workers.maxConcurrentOperationCount = 3
        applyConfig(config)
        wake = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in self?.refresh() }
        }
        let store = TaskWatchStore.shared
        store.ioQueue.async {
            do { _ = try store.cleanupOrphanedSamples() }
            catch { DebugLogger.shared.log(category: "cleanup", error.localizedDescription) }
        }
        refresh()
    }

    deinit {
        timer?.invalidate()
        observer?.cancel()
        if let wake { NSWorkspace.shared.notificationCenter.removeObserver(wake) }
    }

    func applyConfig(_ config: BoardConfig) {
        notifications = config.notifications
        guard timer?.timeInterval != config.clampedRefreshInterval else { return }
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: config.clampedRefreshInterval, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
    }

    private func watchDirectory(_ fd: Int32) {
        guard fd >= 0 else { return }
        guard observer == nil else { close(fd); return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd,
            eventMask: [.write, .delete, .rename], queue: .main)
        source.setEventHandler { [weak self] in
            guard let self, let current = self.observer else { return }
            if !current.data.intersection([.delete, .rename]).isEmpty {
                current.cancel()
                self.observer = nil
            }
            self.refresh(newTasksOnly: true)
        }
        source.setCancelHandler { close(fd) }
        observer = source
        source.resume()
    }

    private func mutate(_ work: @escaping (TaskWatchStore) throws -> [WatchedTask], rewatchName: String? = nil) {
        let store = TaskWatchStore.shared
        store.ioQueue.async {
            let result = Result { try work(store) }
            DispatchQueue.main.async {
                switch result {
                case .success(let removed):
                    if !removed.isEmpty {
                        self.recentlyArchived.append(contentsOf: removed)
                        self.undoExpiry?.cancel()
                        let item = DispatchWorkItem { [weak monitor = self] in monitor?.recentlyArchived = [] }
                        self.undoExpiry = item
                        DispatchQueue.main.asyncAfter(deadline: .now() + 6, execute: item)
                    }
                    if let rewatchName {
                        self.rewatchMessage = "已重新加入看板：\(rewatchName)"
                        DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
                            if self.rewatchMessage == "已重新加入看板：\(rewatchName)" { self.rewatchMessage = nil }
                        }
                    }
                    self.refresh(newTasksOnly: true)
                case .failure(let error): self.registryError = error.localizedDescription
                }
            }
        }
    }

    func remove(_ id: String, generation: UUID) {
        mutate { store in
            guard let removed = try store.remove(id, expectedGeneration: generation) else { return [] }
            return [removed.task]
        }
    }

    func archiveCompleted(ids: Set<String>) {
        mutate { try $0.removeCompleted(ids: ids).map(\.task) }
    }

    func undoArchive() {
        let tasks = recentlyArchived
        undoExpiry?.cancel()
        recentlyArchived = []
        mutate { store in
            for task in tasks {
                _ = try store.register(name: task.name, source: task.source, tag: task.tag)
            }
            return []
        }
    }

    func rewatch(record: TaskHistoryRecord) {
        mutate({ store in
            _ = try store.register(name: record.name, source: record.source, tag: record.tag)
            return []
        }, rewatchName: record.name)
    }

    func setTag(_ id: String, generation: UUID, tag: String?) {
        mutate { store in
            _ = try store.updateTag(id, expectedGeneration: generation, tag: tag)
            return []
        }
    }

    func reloadHistory() {
        // Serialize reads with registration, removal and sample history writes.
        TaskWatchStore.shared.ioQueue.async {
            let result = Result { try TaskHistoryStore.shared.loadStrict() }
            DispatchQueue.main.async { self.applyHistoryResult(result) }
        }
    }

    func refresh(newTasksOnly: Bool = false, force: Bool = false) {
        let store = TaskWatchStore.shared
        let needsWatcher = observer == nil
        let hadLoaded = hasLoadedInitialEntries
        store.ioQueue.async {
            do {
                let fd = needsWatcher ? open(store.tasksDirectory.path, O_EVTONLY) : -1
                if fd >= 0 { DispatchQueue.main.async { self.watchDirectory(fd) } }
                let list = try store.listDetailed()
                let snapshot = list.tasks.map { WatchedTaskState(task: $0, sample: store.loadSample(for: $0)) }
                let candidates = Set(snapshot.filter { Self.shouldSample($0, force: force) }.map(\.task.generation))
                DispatchQueue.main.async {
                    self.registryError = list.corruptFiles.isEmpty ? nil : "任务文件损坏：" + list.corruptFiles.joined(separator: "、")
                    let old = Dictionary(self.entries.map { ($0.task.generation, $0) }, uniquingKeysWith: { a, _ in a })
                    let entriesChanged = !self.hasLoadedInitialEntries
                        || Set(old.keys) != Set(snapshot.map(\.task.generation))
                        || snapshot.contains { old[$0.task.generation]?.task != $0.task }
                    self.entries = snapshot.map { entry in
                        var updated = entry
                        updated.error = old[entry.task.generation]?.error
                        return updated
                    }
                    self.hasLoadedInitialEntries = true
                    for task in list.tasks where candidates.contains(task.generation) && (!newTasksOnly || old[task.generation] == nil) {
                        self.refreshSingle(task)
                    }
                    if entriesChanged {
                        self.reloadHistory()
                    }
                }
                if needsWatcher || !hadLoaded {
                    _ = try? store.historyStore.syncActive(snapshot.map { ($0.task, $0.sample) })
                }
            } catch {
                DispatchQueue.main.async { self.registryError = error.localizedDescription }
            }
        }
    }

    nonisolated private static func shouldSample(_ entry: WatchedTaskState, force: Bool) -> Bool {
        guard let sample = entry.sample, sample.status.state.isTerminal else { return true }
        switch entry.task.source {
        case .file(let path):
            guard let date = TaskWatchStore.fileModificationDate(forPath: path) else { return false }
            return force || date > sample.sampledAt
        case .command, .slurm:
            return force
        }
    }

    func refreshSingle(_ task: WatchedTask) {
        guard refreshingGenerations.insert(task.generation).inserted else { return }
        workers.addOperation { [weak self] in
            let result = Result { try TaskProbe.sample(task.source) }
            DispatchQueue.main.async { [weak self] in self?.receive(result, for: task) }
        }
    }

    private func receive(_ result: Result<TaskStatus, Error>, for task: WatchedTask) {
        let id = task.generation
        guard let index = entries.firstIndex(where: { $0.task.generation == id }) else {
            refreshingGenerations.remove(id)
            return
        }
        switch result {
        case .failure(let error):
            refreshingGenerations.remove(id)
            entries[index].error = error.localizedDescription
        case .success(let status):
            let current = entries[index].task
            let sample = TaskSample(generation: id, status: status, sampledAt: Date())
            let store = TaskWatchStore.shared
            store.ioQueue.async {
                let saved = Result { try store.saveSample(sample, for: current) }
                DispatchQueue.main.async {
                    self.refreshingGenerations.remove(id)
                    guard let i = self.entries.firstIndex(where: { $0.task.generation == id }) else { return }
                    do {
                        guard try saved.get() else { return self.refresh(newTasksOnly: true) }
                        let previous = self.entries[i].sample?.status.state
                        self.entries[i].sample = sample
                        self.entries[i].error = nil
                        NotificationManager.shared.notifyTaskTransition(task: current, previousState: previous,
                            newState: status.state, config: self.notifications)
                    } catch { self.entries[i].error = error.localizedDescription }
                }
                if (try? saved.get()) == true {
                    let history = Result { try store.historyStore.recordSample(sample, for: current) }
                    DispatchQueue.main.async { self.applyHistoryResult(history) }
                }
            }
        }
    }

    private func applyHistoryResult(_ result: Result<[TaskHistoryRecord], Error>) {
        switch result {
        case .success(let records):
            history = records
            historyError = nil
        case .failure(let error):
            historyError = "历史读写失败 · \(error.localizedDescription)"
        }
    }
}
