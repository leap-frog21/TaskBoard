import XCTest
import TaskBoardCore

final class ConfigAndCategoryTests: StoreTestCase {
    func testLegacyConfigAndDefaults() throws {
        let config = BoardConfigStore(directory: root)
        let json = """
            {"pageOrder":["lab","gpu"],"taskOrder":{"lab":["abc"]},
            "categories":[{"id":"lab","title":"课题组","matchHostKeywords":["custom"]}],
            "gpuHosts":[{"alias":"node","label":"Node"}]}
            """
        try Data(json.utf8).write(to: config.fileURL)
        try config.ensureConfigFileExists()
        let old = try config.loadStrict()
        XCTAssertEqual(old.pageOrder, ["lab", "gpu"])
        XCTAssertEqual(old.taskOrder["lab"], ["abc"])
        XCTAssertEqual(old.categories.first?.matchHostKeywords, ["custom"])
        XCTAssertEqual(old.gpuHosts, [GPUHostConfig(alias: "node", label: "Node")])
        XCTAssertEqual(old.notifications, NotificationConfig())
        XCTAssertEqual(old.clampedRefreshInterval, 60)
        XCTAssertNil(old.pinnedWindow)
        XCTAssertEqual(old.appearance, .lightFrosted)
        XCTAssertEqual(old.boardTitle, BoardConfig.defaultBoardTitle)
        XCTAssertEqual(old.titleFontName, BoardConfig.defaultTitleFontName)
        XCTAssertEqual(BoardConfig().categories.first?.matchHostKeywords, [])
        try config.update {
            $0.refreshIntervalSeconds = 1
            $0.gpuIdleMaxUtil = 120
            $0.pinnedWindow = PinnedWindowConfig(isPinned: true, width: 310)
            $0.appearance = .darkFrosted
            $0.boardTitle = "自定义签名"
            $0.titleFontName = "STXingkaiSC-Bold"
        }
        let updated = try config.loadStrict()
        XCTAssertEqual(updated.clampedRefreshInterval, 15)
        XCTAssertEqual(updated.gpuIdleMaxUtil, 100)
        XCTAssertEqual(updated.pinnedWindow?.width, 310)
        XCTAssertEqual(updated.appearance, .darkFrosted)
        XCTAssertEqual(updated.boardTitle, "自定义签名")
        XCTAssertEqual(updated.titleFontName, "STXingkaiSC-Bold")
        let partial = #"{"refreshIntervalSeconds":4000,"gpuIdleMaxMemPercent":-2,"notifications":{"enabled":true},"pinnedWindow":{},"appearance":"dark"}"#
        let decoded = try JSONDecoder().decode(BoardConfig.self, from: Data(partial.utf8))
        XCTAssertEqual(decoded.clampedRefreshInterval, 3600)
        XCTAssertEqual(decoded.gpuIdleMaxMemPercent, 0)
        XCTAssertEqual(decoded.notifications, NotificationConfig(enabled: true))
        XCTAssertEqual(decoded.pinnedWindow, PinnedWindowConfig())
        XCTAssertEqual(decoded.appearance, .darkFrosted)
        XCTAssertThrowsError(try JSONDecoder().decode(BoardConfig.self, from: Data(#"{"appearance":123}"#.utf8)))
        XCTAssertThrowsError(try JSONDecoder().decode(BoardConfig.self, from: Data(#"{"appearance":{}}"#.utf8)))
        XCTAssertThrowsError(try JSONDecoder().decode(BoardConfig.self, from: Data(#"{"appearance":"invalid"}"#.utf8)))
        try Data("bad".utf8).write(to: config.fileURL)
        XCTAssertThrowsError(try config.update { $0.verboseDebugLog = true })
        XCTAssertEqual(try Data(contentsOf: config.fileURL), Data("bad".utf8))
    }

    func testRoutingPriority() {
        let categories = [
            TaskCategoryConfig(id: "a", title: "Alpha", tags: ["b", "beta", "alias"], matchTextKeywords: ["train"]),
            TaskCategoryConfig(id: "b", title: "Beta", matchHostKeywords: ["node"]),
            TaskCategoryConfig(id: "c", title: "b", matchSourceTypes: ["slurm"])
        ]
        var task = WatchedTask(id: "id", generation: UUID(), name: "train",
                               source: .slurm(host: "node", job: "1", identity: nil), createdAt: Date())
        let cases: [(String, String)] = [
            (" B ", "b"), ("beta", "b"), ("ALIAS", "a"),
            ("unknown", "other"), ("其他", "other"), ("", "c")
        ]
        for (tag, expected) in cases {
            task.tag = tag
            XCTAssertEqual(BoardRouting.categoryID(for: task, categories: categories), expected)
        }
        task.tag = nil
        XCTAssertEqual(BoardRouting.categoryID(for: task, categories: Array(categories.prefix(2))), "b")
        XCTAssertEqual(BoardRouting.categoryID(for: task, categories: [categories[0]]), "a")
    }

    func testOrdersAndHosts() {
        let categories = BoardRouting.sanitizeCategories(TaskCategoryConfig.defaults + [
            TaskCategoryConfig(id: " GPU ", title: "reserved"), TaskCategoryConfig(id: "LAB", title: "duplicate")
        ])
        XCTAssertEqual(categories, TaskCategoryConfig.defaults)
        let entries = ["1", "2"].map {
            WatchedTaskState(task: WatchedTask(id: $0, generation: UUID(), name: $0, source: .file(path: "/"), createdAt: Date(), tag: "lab"))
        }
        let order = BoardRouting.syncedTaskOrder(entries: entries, categories: categories, currentTaskOrder: ["lab": ["2", "x", "2"]])
        XCTAssertEqual(order, ["lab": ["2", "1"]])
        XCTAssertEqual(BoardRouting.orderedEntries(for: "lab", from: entries, categories: categories, taskOrder: order).map(\.id), ["2", "1"])
        XCTAssertEqual(BoardRouting.visiblePageIDs(for: entries, categories: categories, pageOrder: []), ["gpu", "lab"])
        XCTAssertEqual(BoardRouting.deduplicatedHosts([.init(alias: " a ", label: "A"), .init(alias: "a", label: "B")]),
                       [.init(alias: "a", label: "A")])
    }

    private func cli(_ args: String...) throws -> String {
        var lines: [String] = []
        try TaskWatchCLI.run(args, store: store) { lines.append($0) }
        return lines.joined(separator: "\n")
    }

    func testCLI() throws {
        XCTAssertTrue(try cli("-h").contains("watch file"))
        XCTAssertTrue(try cli("watch", "file", "/tmp/status.json", "--name", "demo", "--tag", "lab").contains("demo"))
        let task = try XCTUnwrap(store.list().first)
        XCTAssertTrue(try cli("list").contains("[lab]"))
        _ = try cli("tag", task.id, "hpc")
        XCTAssertEqual(try history.loadStrict().first?.tag, "hpc")
        _ = try cli("tag", task.id, "--clear")
        let json = try cli("list", "--json")
        let rows = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(json.utf8)) as? [[String: Any]])
        let row = try XCTUnwrap(rows.first)
        XCTAssertEqual(Set(row.keys), ["id", "name", "source", "createdAt", "sample", "tag"])
        XCTAssertTrue(row["tag"] is NSNull)
        XCTAssertTrue(row["sample"] is NSNull)
        XCTAssertEqual(try cli("unwatch", task.id), "已移出 demo · \(task.id)")
        XCTAssertTrue(try store.list().isEmpty)
        XCTAssertThrowsError(try cli("watch", "slurm", "0", "--host", "node"))
    }

    func testCLICompleted() throws {
        _ = try cli("watch", "slurm", "12345_0", "--host", "node")
        _ = try cli("watch", "command", "--name", "probe", "--", "/bin/echo", "ok")
        let tasks = try store.list()
        XCTAssertEqual(tasks.count, 2)
        for task in tasks {
            let state: TaskState = task.name == "probe" ? .failed : .completed
            try store.saveSample(TaskSample(generation: task.generation, status: TaskStatus(state: state), sampledAt: Date()), for: task)
        }
        XCTAssertTrue(try cli("list", "--json").contains("completed"))
        XCTAssertTrue(try cli("unwatch", "--completed").contains("1"))
        XCTAssertEqual(try store.list().map(\.name), ["probe"])
        XCTAssertEqual(try history.loadStrict().filter { $0.removedAt != nil }.map(\.finalState), [.completed])
    }
}
