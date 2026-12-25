import Foundation

public enum TaskState: String, Codable, Equatable, Sendable {
    case waiting, running, completed, failed, unknown

    public var label: String {
        switch self {
        case .waiting: "等待"
        case .running: "进行中"
        case .completed: "完成"
        case .failed: "失败"
        case .unknown: "未知"
        }
    }

    public var isTerminal: Bool { self == .completed || self == .failed }
}

public struct TaskProgress: Codable, Equatable, Sendable {
    public let done: Int64
    public let total: Int64
    public let unit: String?

    public var fraction: Double? {
        guard total > 0, done >= 0, done <= total else { return nil }
        return Double(done) / Double(total)
    }

    public init(
        done: Int64,
        total: Int64,
        unit: String? = nil
    ) {
        self.done = done
        self.total = total
        self.unit = unit
    }
}

public struct TaskStep: Codable, Equatable, Sendable {
    public let name: String
    public let state: TaskState
    public var label: String? = nil
    public var detail: String? = nil
    public var progress: TaskProgress? = nil

    public init(
        name: String,
        state: TaskState,
        label: String? = nil,
        detail: String? = nil,
        progress: TaskProgress? = nil
    ) {
        self.name = name
        self.state = state
        self.label = label
        self.detail = detail
        self.progress = progress
    }
}

public struct TaskLink: Codable, Equatable, Sendable {
    public let title: String
    public let path: String

    public init(
        title: String,
        path: String
    ) {
        self.title = title
        self.path = path
    }
}

public struct TaskStatus: Codable, Equatable, Sendable {
    public let state: TaskState
    public var phase: String? = nil
    public var detail: String? = nil
    public var progress: TaskProgress? = nil
    public var steps: [TaskStep]? = nil
    public var links: [TaskLink]? = nil

    public var displaySteps: [TaskStep] {
        if let steps, !steps.isEmpty { return steps }
        return [TaskStep(name: phase ?? "任务进度", state: state, detail: detail, progress: progress)]
    }

    public init(
        state: TaskState,
        phase: String? = nil,
        detail: String? = nil,
        progress: TaskProgress? = nil,
        steps: [TaskStep]? = nil,
        links: [TaskLink]? = nil
    ) {
        self.state = state
        self.phase = phase
        self.detail = detail
        self.progress = progress
        self.steps = steps
        self.links = links
    }
}

public enum TaskSource: Codable, Equatable, Sendable {
    case file(path: String)
    case command(executable: String, arguments: [String], directory: String)
    case slurm(host: String, job: String, identity: String?)

    public var label: String {
        switch self {
        case .file(let path): "本机 · \(URL(fileURLWithPath: path).lastPathComponent)"
        case .command(let executable, _, _): "查询命令 · \(URL(fileURLWithPath: executable).lastPathComponent)"
        case .slurm(let host, let job, _): "Slurm #\(job) · \(host)"
        }
    }

    public func canonicalIdentityData() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        if case let .command(executable, arguments, _) = self {
            return try encoder.encode(TaskSource.command(executable: executable, arguments: arguments, directory: ""))
        }
        return try encoder.encode(self)
    }

    public func sameCommandIdentity(as other: TaskSource) -> Bool {
        guard case let .command(lhs, args, _) = self,
              case let .command(rhs, otherArgs, _) = other else { return false }
        return lhs == rhs && args == otherArgs
    }

    public var typeName: String {
        switch self {
        case .file: "file"
        case .command: "command"
        case .slurm: "slurm"
        }
    }

    public var hostSearchableText: String? {
        switch self {
        case .file: nil
        case .command(_, let arguments, _):
            arguments.isEmpty ? nil : arguments.joined(separator: " ")
        case .slurm(let host, _, _): host
        }
    }
}

public struct WatchedTask: Codable, Identifiable, Equatable, Sendable {
    public let id: String
    public let generation: UUID
    public let name: String
    public let source: TaskSource
    public let createdAt: Date
    public var tag: String? = nil

    public init(
        id: String,
        generation: UUID,
        name: String,
        source: TaskSource,
        createdAt: Date,
        tag: String? = nil
    ) {
        self.id = id
        self.generation = generation
        self.name = name
        self.source = source
        self.createdAt = createdAt
        self.tag = tag
    }
}

public struct TaskSample: Codable, Equatable, Sendable {
    public let generation: UUID
    public let status: TaskStatus
    public let sampledAt: Date

    public init(
        generation: UUID,
        status: TaskStatus,
        sampledAt: Date
    ) {
        self.generation = generation
        self.status = status
        self.sampledAt = sampledAt
    }
}

public struct WatchedTaskState: Identifiable, Equatable, Sendable {
    public var task: WatchedTask
    public var sample: TaskSample?
    public var error: String?
    public var id: String { task.id }

    public init(
        task: WatchedTask,
        sample: TaskSample? = nil,
        error: String? = nil
    ) {
        self.task = task
        self.sample = sample
        self.error = error
    }
}

public struct TaskWatchError: LocalizedError, Equatable, Sendable {
    public let message: String
    public var errorDescription: String? { message }

    public init(
        message: String
    ) {
        self.message = message
    }
}
