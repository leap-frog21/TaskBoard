import Foundation

public struct GPUThresholds: Equatable, Sendable {
    public let maxUtil: Int
    public let maxMemPercent: Int

    public init(maxUtil: Int = 10, maxMemPercent: Int = 15) {
        self.maxUtil = min(100, max(0, maxUtil))
        self.maxMemPercent = min(100, max(0, maxMemPercent))
    }
}

public struct GPUOwner: Identifiable, Equatable, Sendable {
    public let label: String
    public let isSelf: Bool
    public var id: String { "\(isSelf ? "self:" : "user:")\(label)" }

    public init(label: String, isSelf: Bool) {
        self.label = label
        self.isSelf = isSelf
    }
}

public struct GPUInfo: Identifiable, Equatable, Sendable {
    public let index: Int
    public let name: String
    public let util: Int?
    public let memUsed: Int
    public let memTotal: Int
    public var id: Int { index }
    public let hasComputeProcess: Bool?
    public let owners: [GPUOwner]
    public let ownerLabels: [String]
    public let thresholds: GPUThresholds
    public var isFree: Bool { hasComputeProcess == false && (util ?? 0) < thresholds.maxUtil && memUsed * 100 < memTotal * thresholds.maxMemPercent }
    public var isUnknown: Bool { hasComputeProcess == nil }
    public var statusLabel: String {
        if isUnknown { return "未知" }
        if isFree { return "空闲" }
        return ownerLabels.isEmpty ? "忙" : "忙 · " + ownerLabels.joined(separator: "、")
    }
    public var shortName: String {
        name.replacingOccurrences(of: "NVIDIA GeForce RTX ", with: "")
            .replacingOccurrences(of: "NVIDIA GeForce GTX ", with: "")
            .replacingOccurrences(of: "NVIDIA GeForce ", with: "")
            .replacingOccurrences(of: "NVIDIA ", with: "")
    }
    public static func memGBNumber(_ mb: Int) -> String {
        String(format: "%.1f", locale: Locale(identifier: "en_US_POSIX"), Double(mb) / 1024.0)
    }

    public static func exactMemDescription(used: Int, total: Int) -> String {
        "\(used) MB / \(total) MB (\(memGBNumber(used)) / \(memGBNumber(total)) GB)"
    }

    public static func mem(_ mb: Int) -> String {
        mb >= 1024 ? String(format: "%.1f GB", Double(mb) / 1024) : "\(mb) MB"
    }

    public init(
        index: Int,
        name: String,
        util: Int? = nil,
        memUsed: Int,
        memTotal: Int,
        hasComputeProcess: Bool? = nil,
        ownerLabels: [String],
        owners: [GPUOwner]? = nil,
        thresholds: GPUThresholds = GPUThresholds()
    ) {
        self.index = index
        self.name = name
        self.util = util
        self.memUsed = memUsed
        self.memTotal = memTotal
        self.hasComputeProcess = hasComputeProcess
        self.ownerLabels = ownerLabels
        self.owners = (owners ?? ownerLabels.map { GPUOwner(label: $0, isSelf: $0 == "本账号") })
            .sorted { $0.isSelf == $1.isSelf ? $0.label < $1.label : $0.isSelf }
        self.thresholds = thresholds
    }
}

public struct ServerStatus: Identifiable, Equatable, Sendable {
    public let alias: String
    public let label: String
    public var gpus: [GPUInfo] = []
    public var error: String?
    public var isStale: Bool = false
    public var lastSuccessAt: Date?
    public var hasUnknownGPU: Bool { gpus.contains(where: \.isUnknown) }
    public var id: String { alias }
    public var freeCount: Int { gpus.filter(\.isFree).count }

    public init(
        alias: String,
        label: String,
        gpus: [GPUInfo] = [],
        error: String? = nil,
        isStale: Bool = false,
        lastSuccessAt: Date? = nil
    ) {
        self.alias = alias
        self.label = label
        self.gpus = gpus
        self.error = error
        self.isStale = isStale
        self.lastSuccessAt = lastSuccessAt
    }
}

public enum GPUSSHQuery {
    public static let remoteCommand = """
        export LC_ALL=C
        nvidia-smi --query-gpu=index,uuid,name,utilization.gpu,memory.used,memory.total --format=csv,noheader,nounits || exit
        printf '%s\\n' TASKBOARD_PROCESSES
        apps=$(nvidia-smi --query-compute-apps=gpu_uuid,pid --format=csv,noheader,nounits) || exit
        printf '%s\\n' "$apps"
        printf '%s\\n' TASKBOARD_OWNERS
        uid=$(id -u) || exit
        pids=$(printf '%s\\n' "$apps" | awk -F, '{gsub(/[^0-9]/,"",$2); if($2!="") print $2}' | sort -u | paste -sd, -)
        if [ -n "$pids" ]; then
            owners=$(ps -o pid=,euid=,euser:128= -p "$pids")
            printf '%s\\n' "$owners" "$apps" | awk -v uid="$uid" '
                !/,/ && NF >= 3 {
                    if ($2 == uid) names[$1]="SELF"
                    else if ($3 ~ /^[a-zA-Z0-9_.-]+$/) names[$1]="user:" $3
                    next
                }
                /,/ {
                    split($0, row, ",")
                    gsub(/[[:space:]]/, "", row[1])
                    gsub(/[[:space:]]/, "", row[2])
                    if (row[2] in names) print row[1] "," names[row[2]]
                }'
        fi
        printf '%s\\n' TASKBOARD_END
        """

    public static func sshArguments(alias: String) throws -> [String] {
        guard TaskProbe.validHost(alias) else { throw TaskWatchError(message: "SSH 主机无效。") }
        return ["-n", "-T", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8",
                "-o", "ServerAliveInterval=5", "-o", "ServerAliveCountMax=2",
                "-o", "ControlMaster=no", "-o", "ControlPath=none", "--", alias, remoteCommand]
    }

    public static func parse(
        alias: String, label: String, output: String, stderr: String, exitCode: Int32,
        timedOut: Bool = false, ownerAliases: [String: [String: String]] = [:],
        thresholds: GPUThresholds = GPUThresholds(), now: Date = Date()
    ) -> ServerStatus {
        var status = ServerStatus(alias: alias, label: label)
        if timedOut {
            status.error = "连接超时（15 秒）"
            return status
        }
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
        var ownersByGPU: [String: [String: GPUOwner]] = [:]
        if exitCode == 0, lines.last == "TASKBOARD_END",
           let start = lines.firstIndex(of: "TASKBOARD_PROCESSES"),
           let owners = lines.firstIndex(of: "TASKBOARD_OWNERS"), start < owners {
            let rows = lines[(start + 1)..<owners].map(fields)
            if rows.allSatisfy({ $0.count == 2 && gpuIDs.contains($0[0]) && (Int($0[1]) ?? 0) > 0 }) {
                occupied = Set(rows.map { $0[0] })
                for line in lines[(owners + 1)..<(lines.count - 1)] {
                    let parts = fields(line)
                    guard parts.count == 2, occupied?.contains(parts[0]) == true else { continue }
                    let owner = parts[1]
                    let identity: GPUOwner
                    if owner == "SELF" {
                        identity = GPUOwner(label: "本账号", isSelf: true)
                    } else if owner.hasPrefix("user:") {
                        let account = String(owner.dropFirst(5))
                        let label = ownerAliases[alias]?[account] ?? String(account.prefix(8))
                        identity = GPUOwner(label: label, isSelf: false)
                    } else { continue }
                    ownersByGPU[parts[0], default: [:]][identity.id] = identity
                }
            }
        }
        var gpus: [GPUInfo] = []
        for line in metrics {
            let parts = fields(line)
            guard parts.count == 6, let idx = Int(parts[0]), parts[1].hasPrefix("GPU-"),
                  let used = Int(parts[4]), let total = Int(parts[5]),
                  total > 0, total <= Int.max / 100, (0...total).contains(used) else { continue }
            let util = Int(parts[3])
            guard (0...100).contains(util ?? -1) || ["N/A", "[N/A]"].contains(parts[3].uppercased()) else { continue }
            let owners = Array(ownersByGPU[parts[1], default: [:]].values)
            gpus.append(GPUInfo(index: idx, name: parts[2], util: util, memUsed: used, memTotal: total,
                                hasComputeProcess: occupied?.contains(parts[1]),
                                ownerLabels: Set(owners.map(\.label)).sorted(), owners: owners, thresholds: thresholds))
        }
        if gpus.isEmpty {
            status.error = stderr.split(separator: "\n").first.map(String.init) ?? (exitCode == 0 ? "无输出" : "exit \(exitCode)")
        } else {
            status.lastSuccessAt = now
            status.gpus = gpus.sorted { $0.index < $1.index }
        }
        return status
    }

    public static func mergeFailure(previous: ServerStatus?, failure: ServerStatus) -> ServerStatus {
        guard var previous, !previous.gpus.isEmpty else { return failure }
        previous.error = failure.error
        previous.isStale = true
        return previous
    }
}
