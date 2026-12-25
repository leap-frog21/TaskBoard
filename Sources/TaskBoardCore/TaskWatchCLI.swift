import Foundation

public enum TaskWatchCLI {
    public static let usage = """
        任务看板
        watch file PATH [--name NAME] [--tag TAG]
        watch slurm JOB --host HOST [--identity KEY_PATH] [--name NAME] [--tag TAG]
        watch command --name NAME [--tag TAG] -- /path/to/check-status [ARG ...]
        tag ID (TAG | --clear)
        list [--json]
        unwatch ID | --completed

        分类标签默认内置 lab（课题组）、hpc（超算）与 other（其他）；
        可在 ~/Library/Application Support/TaskBoard/config.json 的 categories 中自定义扩展页面。

        状态文件或只读命令的 stdout 示例
        {"state":"running","phase":"上传分卷","progress":{"done":2,"total":6,"unit":"卷"}}
        state 支持 waiting、running、completed、failed、unknown。
        steps 可提供多行，每行包含 name、state 和可选 label、detail、progress。
        links 可提供多个 { "title": "...", "path": "..." }，路径使用本地绝对路径或 host:/path。
        """

    public static func run(
        _ arguments: [String], store: TaskWatchStore = .shared, stdout: (String) -> Void = { print($0) }
    ) throws {
        switch arguments.first {
        case "watch":
            try register(Array(arguments.dropFirst()), store: store, stdout: stdout)
        case "tag" where arguments.count == 3:
            let id = arguments[1]
            let raw = arguments[2]
            let newTag: String? = (raw == "--clear") ? nil : try TaskWatchStore.validateTag(raw)
            if let updated = try store.updateTag(id, tag: newTag) {
                let tagText = updated.tag.map { " [\($0)]" } ?? "（自动识别）"
                stdout("已更新分类 \(updated.name) · \(updated.id)\(tagText)")
            }
        case "list" where arguments == ["list", "--json"]:
            struct CLIListItem: Encodable {
                let id: String
                let name: String
                let tag: String?
                let source: TaskSource
                let createdAt: Date
                let sample: TaskSample?

                enum CodingKeys: String, CodingKey {
                    case id, name, tag, source, createdAt, sample
                }

                func encode(to encoder: Encoder) throws {
                    var container = encoder.container(keyedBy: CodingKeys.self)
                    try container.encode(id, forKey: .id)
                    try container.encode(name, forKey: .name)
                    try container.encode(tag, forKey: .tag)
                    try container.encode(source, forKey: .source)
                    try container.encode(createdAt, forKey: .createdAt)
                    try container.encode(sample, forKey: .sample)
                }
            }
            let items = try store.list().map { task in
                CLIListItem(
                    id: task.id,
                    name: task.name,
                    tag: task.tag,
                    source: task.source,
                    createdAt: task.createdAt,
                    sample: store.loadSample(for: task)
                )
            }
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
            encoder.dateEncodingStrategy = .iso8601
            stdout(String(decoding: try encoder.encode(items), as: UTF8.self))
        case "list" where arguments.count == 1:
            for task in try store.list() {
                if let tag = task.tag, !tag.isEmpty {
                    stdout("\(task.id)\t\(task.name)\t\(task.source.label)\t[\(tag)]")
                } else {
                    stdout("\(task.id)\t\(task.name)\t\(task.source.label)")
                }
            }
        case "unwatch" where arguments.count == 2:
            if arguments[1] == "--completed" {
                let removed = try store.removeCompleted()
                stdout("已移出 \(removed.count) 个已完成任务")
            } else if let removed = try store.remove(arguments[1]) {
                stdout("已移出 \(removed.task.name) · \(removed.task.id)")
            }
        case "--help", "-h":
            stdout(usage)
        default:
            throw TaskWatchError(message: usage)
        }
    }

    private static func register(_ arguments: [String], store: TaskWatchStore, stdout: (String) -> Void) throws {
        guard let type = arguments.first else { throw TaskWatchError(message: usage) }
        var options = Array(arguments.dropFirst())
        var command: [String] = []
        if let separator = options.firstIndex(of: "--") {
            guard type == "command" else { throw TaskWatchError(message: usage) }
            command = Array(options.dropFirst(separator + 1))
            options = Array(options.prefix(separator))
        }
        let value = type == "command" || options.isEmpty ? nil : options.removeFirst()
        var flags: [String: String] = [:]
        let supported: Set<String> = type == "slurm" ? ["--name", "--host", "--identity", "--tag"] : ["--name", "--tag"]
        while !options.isEmpty {
            let flag = options.removeFirst()
            guard supported.contains(flag), flags[flag] == nil, !options.isEmpty,
                  !options[0].isEmpty, !options[0].hasPrefix("--") else { throw TaskWatchError(message: usage) }
            flags[flag] = options.removeFirst()
        }

        let source: TaskSource
        let defaultName: String
        switch type {
        case "file":
            guard let value, !value.isEmpty else { throw TaskWatchError(message: usage) }
            let path = absolutePath(value)
            source = .file(path: path)
            defaultName = URL(fileURLWithPath: path).deletingPathExtension().lastPathComponent
        case "slurm":
            guard let value, TaskProbe.validJob(value), let host = flags["--host"], TaskProbe.validHost(host) else {
                throw TaskWatchError(message: usage)
            }
            source = .slurm(host: host, job: value, identity: flags["--identity"].map(absolutePath))
            defaultName = "Slurm #\(value)"
        case "command":
            guard let executable = command.first, !executable.isEmpty else { throw TaskWatchError(message: usage) }
            let path = absolutePath(executable)
            guard FileManager.default.isExecutableFile(atPath: path) else {
                throw TaskWatchError(message: "查询命令不可执行：\(path)")
            }
            source = .command(executable: path, arguments: Array(command.dropFirst()), directory: FileManager.default.currentDirectoryPath)
            defaultName = URL(fileURLWithPath: path).lastPathComponent
        default:
            throw TaskWatchError(message: usage)
        }
        let name = (flags["--name"] ?? defaultName).trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { throw TaskWatchError(message: "任务名不能为空。") }
        let validatedTag = try flags["--tag"].map { try TaskWatchStore.validateTag($0) }
        let registered = try store.register(name: name, source: source, tag: validatedTag)
        let tagSuffix = registered.tag.map { " [\($0)]" } ?? ""
        stdout("已登记 \(registered.name) · \(registered.id)\(tagSuffix)")
    }

    private static func absolutePath(_ value: String) -> String {
        URL(fileURLWithPath: (value as NSString).expandingTildeInPath).standardizedFileURL.path
    }
}
