import AppKit
import SwiftUI
import TaskBoardCore

@MainActor
final class Monitor: ObservableObject {
    @Published var servers: [ServerStatus] = []
    @Published var lastUpdate: Date?
    @Published private(set) var hasAttemptedInitialLoad = false
    @Published private(set) var refreshingAliases: Set<String> = []
    private let workers: OperationQueue = OperationQueue()
    private var timer: Timer?
    private var wake: NSObjectProtocol?
    private var config = BoardConfig()
    private var cycles: [String: UUID] = [:]

    var totalCount: Int { servers.reduce(0) { $0 + $1.gpus.count } }
    var totalFree: Int { servers.reduce(0) { $0 + $1.freeCount } }
    var anyError: Bool { servers.contains { $0.error != nil || $0.hasUnknownGPU } }

    init(config: BoardConfig) {
        workers.maxConcurrentOperationCount = 4
        wake = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) { [weak self] in self?.refresh() }
        }
        applyConfig(config)
    }

    deinit {
        timer?.invalidate()
        if let wake { NSWorkspace.shared.notificationCenter.removeObserver(wake) }
    }

    func applyConfig(_ config: BoardConfig) {
        let changed = self.config.ownerAliases != config.ownerAliases || self.config.gpuThresholds != config.gpuThresholds
        self.config = config
        if timer?.timeInterval != config.clampedRefreshInterval {
            timer?.invalidate()
            timer = Timer.scheduledTimer(withTimeInterval: config.clampedRefreshInterval, repeats: true) { [weak self] _ in
                Task { @MainActor in self?.refresh() }
            }
        }
        let old = Dictionary(uniqueKeysWithValues: servers.map { ($0.alias, $0) })
        servers = BoardRouting.deduplicatedHosts(config.gpuHosts).map { host in
            let prior = old[host.alias]
            return ServerStatus(alias: host.alias, label: host.label, gpus: prior?.gpus ?? [],
                                error: prior?.error, isStale: prior?.isStale ?? false, lastSuccessAt: prior?.lastSuccessAt)
        }
        let aliases = Set(servers.map(\.alias))
        cycles = cycles.filter { aliases.contains($0.key) }
        refreshingAliases.formIntersection(aliases)
        if servers.allSatisfy({ old[$0.alias] == nil }) { hasAttemptedInitialLoad = false }
        for server in servers where changed || old[server.alias] == nil { poll(server.alias) }
    }

    func refresh() {
        for server in servers { poll(server.alias) }
    }

    private func poll(_ alias: String, isRetry: Bool = false) {
        guard refreshingAliases.insert(alias).inserted else { return }
        let token = UUID()
        cycles[alias] = token
        workers.addOperation { [weak self] in
            let result = Result {
                let args = try GPUSSHQuery.sshArguments(alias: alias)
                return try ProcessRunner.run(executable: "/usr/bin/ssh", arguments: args, directory: "/",
                                             timeoutSeconds: 15, maxOutputBytes: 512 * 1024)
            }
            DispatchQueue.main.async { [weak self] in
                guard let self, self.cycles[alias] == token,
                      let index = self.servers.firstIndex(where: { $0.alias == alias }) else { return }
                self.refreshingAliases.remove(alias)
                self.hasAttemptedInitialLoad = true
                self.lastUpdate = Date()
                let prev = self.servers[index]
                let status: ServerStatus
                let message: String
                switch result {
                case .success(let output):
                    message = "exit=\(output.exitCode) timeout=\(output.timedOut)"
                    status = GPUSSHQuery.parse(alias: alias, label: prev.label,
                        output: output.exitCode == 0 ? String(decoding: output.stdout, as: UTF8.self) : "",
                        stderr: String(decoding: output.stderr, as: UTF8.self), exitCode: output.exitCode,
                        timedOut: output.timedOut, ownerAliases: self.config.ownerAliases, thresholds: self.config.gpuThresholds)
                case .failure(let error):
                    message = "SSH 启动失败"
                    status = ServerStatus(alias: alias, label: prev.label, error: error.localizedDescription)
                }
                if status.error != nil || prev.error != nil || self.config.verboseDebugLog {
                    let transition = (prev.error == nil ? "ok" : "error") + " → " + (status.error == nil ? "ok" : "error")
                    DebugLogger.shared.log(category: alias, "\(message) \(transition) \(status.error ?? "")")
                }
                if status.gpus.isEmpty {
                    self.servers[index] = GPUSSHQuery.mergeFailure(previous: prev, failure: status)
                    if !isRetry {
                        DispatchQueue.main.asyncAfter(deadline: .now() + 3) { [weak self] in
                            guard self?.cycles[alias] == token else { return }
                            self?.poll(alias, isRetry: true)
                        }
                    }
                } else {
                    self.servers[index] = status
                    NotificationManager.shared.notifyGPUAvailable(serverLabel: status.label,
                        previousFreeCount: (prev.gpus.isEmpty || prev.hasUnknownGPU) ? nil : prev.freeCount,
                        newFreeCount: status.freeCount,
                        totalCount: status.gpus.count, config: self.config.notifications)
                }
            }
        }
    }
}
