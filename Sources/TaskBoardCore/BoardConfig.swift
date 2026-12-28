import Foundation

public struct GPUHostConfig: Codable, Equatable, Sendable {
    public var alias: String
    public var label: String

    public init(
        alias: String,
        label: String
    ) {
        self.alias = alias
        self.label = label
    }
}

public struct TaskCategoryConfig: Codable, Identifiable, Equatable, Sendable {
    public var id: String
    public var title: String
    public var tags: [String] = []
    public var matchSourceTypes: [String] = []
    public var matchHostKeywords: [String] = []
    public var matchTextKeywords: [String] = []

    public static let defaults: [TaskCategoryConfig] = [
        TaskCategoryConfig(
            id: "lab",
            title: "课题组",
            tags: ["lab", "课题组"],
            matchSourceTypes: [],
            matchHostKeywords: [],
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

    public init(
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

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.id = try container.decode(String.self, forKey: .id)
        self.title = try container.decode(String.self, forKey: .title)
        self.tags = try container.decodeIfPresent([String].self, forKey: .tags) ?? []
        self.matchSourceTypes = try container.decodeIfPresent([String].self, forKey: .matchSourceTypes) ?? []
        self.matchHostKeywords = try container.decodeIfPresent([String].self, forKey: .matchHostKeywords) ?? []
        self.matchTextKeywords = try container.decodeIfPresent([String].self, forKey: .matchTextKeywords) ?? []
    }

    public func matchesAliasTag(_ normalizedLowercasedTag: String) -> Bool {
        tags.contains { $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == normalizedLowercasedTag }
    }

    public func matchesSourceType(_ task: WatchedTask) -> Bool {
        matchSourceTypes.contains {
            $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased() == task.source.typeName
        }
    }

    public func matchesHostKeyword(_ task: WatchedTask) -> Bool {
        guard let hostText = task.source.hostSearchableText?.lowercased(), !hostText.isEmpty else {
            return false
        }
        return matchHostKeywords.contains {
            let keyword = $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return !keyword.isEmpty && hostText.contains(keyword)
        }
    }

    public func matchesTextKeyword(_ task: WatchedTask) -> Bool {
        let titleAndLabel = (task.name + " " + task.source.label).lowercased()
        return matchTextKeywords.contains {
            let keyword = $0.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            return !keyword.isEmpty && titleAndLabel.contains(keyword)
        }
    }
}

public struct NotificationConfig: Codable, Equatable, Sendable {
    public var enabled: Bool = false
    public var taskCompleted: Bool = true
    public var taskFailed: Bool = true
    public var gpuAvailable: Bool = false

    public init(
        enabled: Bool = false,
        taskCompleted: Bool = true,
        taskFailed: Bool = true,
        gpuAvailable: Bool = false
    ) {
        self.enabled = enabled
        self.taskCompleted = taskCompleted
        self.taskFailed = taskFailed
        self.gpuAvailable = gpuAvailable
    }
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            enabled: try container.decodeIfPresent(Bool.self, forKey: .enabled) ?? false,
            taskCompleted: try container.decodeIfPresent(Bool.self, forKey: .taskCompleted) ?? true,
            taskFailed: try container.decodeIfPresent(Bool.self, forKey: .taskFailed) ?? true,
            gpuAvailable: try container.decodeIfPresent(Bool.self, forKey: .gpuAvailable) ?? false
        )
    }
}

public struct PinnedWindowConfig: Codable, Equatable, Sendable {
    public var isPinned: Bool = false
    public var originX: Double? = nil
    public var originY: Double? = nil
    public var width: Double? = nil
    public var height: Double? = nil

    public init(
        isPinned: Bool = false,
        originX: Double? = nil,
        originY: Double? = nil,
        width: Double? = nil,
        height: Double? = nil
    ) {
        self.isPinned = isPinned
        self.originX = originX
        self.originY = originY
        self.width = width
        self.height = height
    }
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            isPinned: try container.decodeIfPresent(Bool.self, forKey: .isPinned) ?? false,
            originX: try container.decodeIfPresent(Double.self, forKey: .originX),
            originY: try container.decodeIfPresent(Double.self, forKey: .originY),
            width: try container.decodeIfPresent(Double.self, forKey: .width),
            height: try container.decodeIfPresent(Double.self, forKey: .height)
        )
    }
}

public enum BoardAppearance: String, Codable, Equatable, Sendable, CaseIterable {
    case system
    case lightFrosted
    case darkFrosted

    public var displayName: String {
        switch self {
        case .system: return "跟随系统"
        case .lightFrosted: return "浅色暖雾"
        case .darkFrosted: return "深色烟熏"
        }
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let raw = try container.decode(String.self).trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        switch raw {
        case "light", "lightfrosted", "light_frosted", "light-frosted":
            self = .lightFrosted
        case "dark", "darkfrosted", "dark_frosted", "dark-frosted":
            self = .darkFrosted
        case "system", "auto", "":
            self = .system
        default:
            throw DecodingError.dataCorruptedError(
                in: container,
                debugDescription: "不支持的外观取值：\(raw)"
            )
        }
    }
}

public struct BoardConfig: Codable, Equatable, Sendable {
    public static let gpuPageID = "gpu"
    public static let otherCategoryID = "other"
    public static let defaultBoardTitle = "高原喵的看板 🐱"
    public static let defaultTitleFontName = "HanziPenSC-W5"

    public var clampedRefreshInterval: TimeInterval { TimeInterval(min(max(refreshIntervalSeconds, 15), 3600)) }

    public var pageOrder: [String] = [BoardConfig.gpuPageID, "lab", "hpc", BoardConfig.otherCategoryID]
    public var taskOrder: [String: [String]] = [:]
    public var categories: [TaskCategoryConfig] = TaskCategoryConfig.defaults
    public var gpuHosts: [GPUHostConfig] = []
    public var refreshIntervalSeconds: Int = 60
    public var gpuIdleMaxUtil: Int = 10 {
        didSet { gpuIdleMaxUtil = min(100, max(0, gpuIdleMaxUtil)) }
    }
    public var gpuIdleMaxMemPercent: Int = 15 {
        didSet { gpuIdleMaxMemPercent = min(100, max(0, gpuIdleMaxMemPercent)) }
    }
    public var ownerAliases: [String: [String: String]] = [:]
    public var notifications: NotificationConfig = NotificationConfig()
    public var verboseDebugLog: Bool = false
    public var pinnedWindow: PinnedWindowConfig? = nil
    public var appearance: BoardAppearance = .lightFrosted
    public var boardTitle: String = BoardConfig.defaultBoardTitle
    public var titleFontName: String = BoardConfig.defaultTitleFontName

    public init(
        pageOrder: [String] = [BoardConfig.gpuPageID, "lab", "hpc", BoardConfig.otherCategoryID],
        taskOrder: [String: [String]] = [:],
        categories: [TaskCategoryConfig] = TaskCategoryConfig.defaults,
        gpuHosts: [GPUHostConfig] = [],
        refreshIntervalSeconds: Int = 60,
        gpuIdleMaxUtil: Int = 10,
        gpuIdleMaxMemPercent: Int = 15,
        ownerAliases: [String: [String: String]] = [:],
        notifications: NotificationConfig = NotificationConfig(),
        verboseDebugLog: Bool = false,
        pinnedWindow: PinnedWindowConfig? = nil,
        appearance: BoardAppearance = .lightFrosted,
        boardTitle: String = BoardConfig.defaultBoardTitle,
        titleFontName: String = BoardConfig.defaultTitleFontName
    ) {
        self.pageOrder = pageOrder
        self.taskOrder = taskOrder
        self.categories = categories
        self.gpuHosts = gpuHosts
        self.refreshIntervalSeconds = refreshIntervalSeconds
        self.gpuIdleMaxUtil = min(100, max(0, gpuIdleMaxUtil))
        self.gpuIdleMaxMemPercent = min(100, max(0, gpuIdleMaxMemPercent))
        self.ownerAliases = ownerAliases
        self.notifications = notifications
        self.verboseDebugLog = verboseDebugLog
        self.pinnedWindow = pinnedWindow
        self.appearance = appearance
        self.boardTitle = boardTitle
        self.titleFontName = titleFontName
    }
    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            pageOrder: try container.decodeIfPresent([String].self, forKey: .pageOrder) ?? [BoardConfig.gpuPageID, "lab", "hpc", BoardConfig.otherCategoryID],
            taskOrder: try container.decodeIfPresent([String: [String]].self, forKey: .taskOrder) ?? [:],
            categories: try container.decodeIfPresent([TaskCategoryConfig].self, forKey: .categories) ?? TaskCategoryConfig.defaults,
            gpuHosts: try container.decodeIfPresent([GPUHostConfig].self, forKey: .gpuHosts) ?? [],
            refreshIntervalSeconds: try container.decodeIfPresent(Int.self, forKey: .refreshIntervalSeconds) ?? 60,
            gpuIdleMaxUtil: try container.decodeIfPresent(Int.self, forKey: .gpuIdleMaxUtil) ?? 10,
            gpuIdleMaxMemPercent: try container.decodeIfPresent(Int.self, forKey: .gpuIdleMaxMemPercent) ?? 15,
            ownerAliases: try container.decodeIfPresent([String: [String: String]].self, forKey: .ownerAliases) ?? [:],
            notifications: try container.decodeIfPresent(NotificationConfig.self, forKey: .notifications) ?? NotificationConfig(),
            verboseDebugLog: try container.decodeIfPresent(Bool.self, forKey: .verboseDebugLog) ?? false,
            pinnedWindow: try container.decodeIfPresent(PinnedWindowConfig.self, forKey: .pinnedWindow),
            appearance: try container.decodeIfPresent(BoardAppearance.self, forKey: .appearance) ?? .lightFrosted,
            boardTitle: try container.decodeIfPresent(String.self, forKey: .boardTitle) ?? BoardConfig.defaultBoardTitle,
            titleFontName: try container.decodeIfPresent(String.self, forKey: .titleFontName) ?? BoardConfig.defaultTitleFontName
        )
    }
}

public final class BoardConfigStore: @unchecked Sendable {
    public static let shared = BoardConfigStore(directory: AppPaths.defaultBaseDirectory)
    public let directory: URL
    public let fileURL: URL
    public let debugLogURL: URL
    public let lockURL: URL
    public let ioQueue = DispatchQueue(label: "dev.leap.taskboard.config", qos: .utility)

    public init(directory: URL) {
        self.directory = directory
        fileURL = directory.appendingPathComponent("config.json")
        debugLogURL = directory.appendingPathComponent("ssh_debug.log")
        lockURL = directory.appendingPathComponent(".config.lock")
    }

    private func readUnlocked() throws -> BoardConfig {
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

    private func writeUnlocked(_ config: BoardConfig) throws {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try encoder.encode(config).write(to: fileURL, options: .atomic)
    }

    public func loadStrict() throws -> BoardConfig {
        try FileLock.withLock(url: lockURL, label: "配置") {
            try readUnlocked()
        }
    }

    public func update(_ mutate: (inout BoardConfig) -> Void) throws {
        try FileLock.withLock(url: lockURL, label: "配置") {
            var config = try readUnlocked()
            mutate(&config)
            try writeUnlocked(config)
        }
    }

    public func ensureConfigFileExists() throws {
        try FileLock.withLock(url: lockURL, label: "配置") {
            guard !FileManager.default.fileExists(atPath: fileURL.path) else { return }
            try writeUnlocked(BoardConfig())
        }
    }
}

public enum BoardRouting {
    public static func sanitizeCategories(_ raw: [TaskCategoryConfig]) -> [TaskCategoryConfig] {
        var seenLowercased: Set<String> = [
            BoardConfig.gpuPageID.lowercased(),
            BoardConfig.otherCategoryID.lowercased(),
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

    public static func normalizedPageOrder(_ order: [String], categories: [TaskCategoryConfig]) -> [String] {
        let validIDs = Set([BoardConfig.gpuPageID, BoardConfig.otherCategoryID] + categories.map(\.id))
        var seen: Set<String> = []
        var next: [String] = []
        for id in order where validIDs.contains(id) && seen.insert(id).inserted {
            next.append(id)
        }
        if !seen.contains(BoardConfig.gpuPageID) {
            next.insert(BoardConfig.gpuPageID, at: 0)
            seen.insert(BoardConfig.gpuPageID)
        }
        for category in categories where seen.insert(category.id).inserted {
            if let otherIdx = next.firstIndex(of: BoardConfig.otherCategoryID) {
                next.insert(category.id, at: otherIdx)
            } else {
                next.append(category.id)
            }
        }
        if !seen.contains(BoardConfig.otherCategoryID) {
            next.append(BoardConfig.otherCategoryID)
        }
        return next
    }

    public static func categoryID(for task: WatchedTask, categories: [TaskCategoryConfig]) -> String {
        if let rawTag = task.tag?.trimmingCharacters(in: .whitespacesAndNewlines), !rawTag.isEmpty {
            let lowered = rawTag.lowercased()
            if lowered == BoardConfig.otherCategoryID || rawTag == "其他" {
                return BoardConfig.otherCategoryID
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
            return BoardConfig.otherCategoryID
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
        return BoardConfig.otherCategoryID
    }

    public static func categoryTitle(for categoryID: String, categories: [TaskCategoryConfig]) -> String {
        if categoryID == BoardConfig.otherCategoryID { return "其他" }
        return categories.first { $0.id == categoryID }?.title ?? categoryID
    }

    public static func orderedEntries(for categoryID: String, from entries: [WatchedTaskState], categories: [TaskCategoryConfig], taskOrder: [String: [String]]) -> [WatchedTaskState] {
        let matching = entries.filter { self.categoryID(for: $0.task, categories: categories) == categoryID }
        let order = taskOrder[categoryID] ?? []
        let map = Dictionary(matching.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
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

    public static func visiblePageIDs(for entries: [WatchedTaskState], categories: [TaskCategoryConfig], pageOrder: [String]) -> [String] {
        var activeCategories: Set<String> = []
        for entry in entries {
            activeCategories.insert(categoryID(for: entry.task, categories: categories))
        }
        let normalized = Self.normalizedPageOrder(pageOrder, categories: categories)
        return normalized.filter { $0 == BoardConfig.gpuPageID || activeCategories.contains($0) }
    }

    public static func syncedTaskOrder(entries: [WatchedTaskState], categories: [TaskCategoryConfig], currentTaskOrder: [String: [String]]) -> [String: [String]] {
        var groupedIDs: [String: [String]] = [:]
        for entry in entries {
            let catID = categoryID(for: entry.task, categories: categories)
            groupedIDs[catID, default: []].append(entry.id)
        }

        var nextTaskOrder: [String: [String]] = [:]
        for (catID, ids) in groupedIDs {
            let valid = Set(ids)
            var seen: Set<String> = []
            var ordered: [String] = []
            for id in (currentTaskOrder[catID] ?? []) where valid.contains(id) && seen.insert(id).inserted {
                ordered.append(id)
            }
            for id in ids where seen.insert(id).inserted {
                ordered.append(id)
            }
            nextTaskOrder[catID] = ordered
        }
        return nextTaskOrder
    }

    public static func deduplicatedHosts(_ raw: [GPUHostConfig]) -> [GPUHostConfig] {
        var seen: Set<String> = []
        var result: [GPUHostConfig] = []
        for host in raw {
            let alias = host.alias.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !alias.isEmpty, seen.insert(alias).inserted else { continue }
            result.append(GPUHostConfig(alias: alias, label: host.label))
        }
        return result
    }
}
