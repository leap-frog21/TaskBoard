import CryptoKit
import XCTest
import TaskBoardCore

class StoreTestCase: XCTestCase {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("agent-tasks/\(UUID())")
    lazy var history = TaskHistoryStore(directory: root.appendingPathComponent("History"))
    lazy var store = TaskWatchStore(directory: root, historyStore: history)

    override func setUpWithError() throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try FileManager.default.removeItem(at: root)
    }
}

final class TaskStoreAndHistoryTests: StoreTestCase {
    func testRegistryAndTag() throws {
        let task = try store.register(name: "a", source: .file(path: "/a"))
        XCTAssertEqual(try store.list(), [task])
        XCTAssertNil(try store.updateTag(task.id, expectedGeneration: UUID(), tag: "ignored"))
        try store.updateTag(task.id, expectedGeneration: task.generation, tag: " lab ")
        XCTAssertEqual(try store.list().first?.tag, "lab")
        let records = try history.loadStrict()
        XCTAssertEqual(records.first?.tag, "lab")
        XCTAssertTrue(TaskHistoryStore.exportMarkdown(records: records, activeGenerations: []).contains("- **分类**：lab"))
        XCTAssertNil(try store.remove(task.id, expectedGeneration: UUID()))
        XCTAssertEqual(try store.remove(task.id)?.task.name, "a")
        XCTAssertTrue(try store.list().isEmpty)
        XCTAssertNotNil(try history.loadStrict().first?.removedAt)
        XCTAssertThrowsError(try TaskWatchStore.validateTag("--no"))
        XCTAssertThrowsError(try TaskWatchStore.validateTag("a\tb"))
    }

    func testLegacyCommandMigrationAndDeduplication() throws {
        let original = TaskSource.command(executable: "/bin/echo", arguments: ["a"], directory: "/old")
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let legacyID = try SHA256.hash(data: encoder.encode(original)).prefix(12).map { String(format: "%02x", $0) }.joined()
        let generation = UUID()
        _ = try store.list()
        let json = """
            {"id":"\(legacyID)","generation":"\(generation)","createdAt":123,"name":"old",
             "source":{"command":{"executable":"/bin/echo","arguments":["a"],"directory":"/old"}}}
            """
        try Data(json.utf8).write(to: store.tasksDirectory.appendingPathComponent("\(legacyID).json"))
        let sample = """
            {"generation":"\(generation)","sampledAt":124,"status":{"state":"running","progress":{"done":1,"total":2}}}
            """
        try Data(sample.utf8).write(to: store.samplesDirectory.appendingPathComponent("\(legacyID).json"))
        let old = try XCTUnwrap(store.list().first)
        XCTAssertEqual(store.loadSample(for: old)?.status.progress?.fraction, 0.5)
        let first = try store.register(name: "new", source: original)
        XCTAssertNotEqual(first.id, legacyID)
        let second = try store.register(name: "newer", source: .command(executable: "/bin/echo", arguments: ["a"], directory: "/"))
        XCTAssertEqual(first.id, second.id)
        XCTAssertNotEqual(first.generation, second.generation)
        XCTAssertEqual(try store.list(), [second])
        XCTAssertNil(store.loadSample(for: old))
        let record = try XCTUnwrap(history.loadStrict().first { $0.id == generation })
        XCTAssertNotNil(record.removedAt)
        XCTAssertEqual(record.finalState, .running)
    }

    func testHistoryDirtyCheckAndRestart() throws {
        let task = try store.register(name: "job", source: .file(path: "/job"))
        let sample = TaskSample(generation: task.generation, status: TaskStatus(state: .completed), sampledAt: Date())
        try history.syncActive([(task, sample)])
        XCTAssertNotNil(try history.loadStrict().first?.finishedAt)
        let fm = FileManager.default
        try fm.setAttributes([.modificationDate: Date(timeIntervalSince1970: 100)], ofItemAtPath: history.fileURL.path)
        let before = try fm.attributesOfItem(atPath: history.fileURL.path)
        try history.syncActive([(task, sample)])
        let after = try fm.attributesOfItem(atPath: history.fileURL.path)
        XCTAssertEqual(before[.modificationDate] as? Date, after[.modificationDate] as? Date)
        XCTAssertEqual(before[.systemFileNumber] as? NSNumber, after[.systemFileNumber] as? NSNumber)
        let restart = TaskSample(generation: task.generation, status: TaskStatus(state: .running),
                                 sampledAt: sample.sampledAt.addingTimeInterval(5))
        try history.recordSample(restart, for: task)
        let record = try XCTUnwrap(history.loadStrict().first)
        XCTAssertNil(record.finishedAt)
        XCTAssertEqual(record.finalState, .running)
    }

    func testLegacyHistoryWithoutTag() throws {
        _ = try history.loadStrict()
        let json = """
            [{"id":"\(UUID())","taskId":"abc","name":"job","source":{"slurm":{"host":"node","job":"42"}},
            "registeredAt":"2025-01-02T00:00:00Z","lastUpdatedAt":"2025-01-02T00:00:00Z","finalState":"waiting"}]
            """
        try Data(json.utf8).write(to: history.fileURL)
        let record = try XCTUnwrap(history.loadStrict().first)
        XCTAssertNil(record.tag)
        try history.updateTag("x", forGeneration: record.id)
        XCTAssertEqual(try history.loadStrict().first?.tag, "x")
    }

    func testSymlinkAndProbe() throws {
        let file = root.appendingPathComponent("status")
        let link = root.appendingPathComponent("link")
        try Data(#"{"state":"running"}"#.utf8).write(to: file)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        let before = TaskWatchStore.fileModificationDate(forPath: link.path)
        let date = Date(timeIntervalSince1970: 123456)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        XCTAssertNotEqual(before, date)
        XCTAssertEqual(TaskWatchStore.fileModificationDate(forPath: link.path), date)
        let logger = DebugLogger(url: root.appendingPathComponent("log"))
        XCTAssertEqual(try TaskProbe.sample(.file(path: link.path), logger: logger).state, .running)
        XCTAssertThrowsError(try TaskProbe.sample(.command(executable: "/usr/bin/false", arguments: [], directory: "/"), logger: logger))
        logger.flush()
        XCTAssertTrue(try String(contentsOf: root.appendingPathComponent("log"), encoding: .utf8).contains("[probe]"))
    }

    func testCorruptAndOrphanedFiles() throws {
        let task = try store.register(name: "keep", source: .file(path: "/keep"))
        let sample = TaskSample(generation: task.generation, status: TaskStatus(state: .running), sampledAt: Date())
        try store.saveSample(sample, for: task)
        try Data().write(to: store.tasksDirectory.appendingPathComponent("bad.json"))
        try Data().write(to: store.samplesDirectory.appendingPathComponent("\(task.id)-\(UUID()).json"))
        XCTAssertEqual(try store.listDetailed().corruptFiles, ["bad.json"])
        XCTAssertEqual(try store.cleanupOrphanedSamples(), 1)
        XCTAssertEqual(store.loadSample(for: task), sample)
    }

    func testLoggerRotation() throws {
        let file = root.appendingPathComponent("debug.log")
        let logger = DebugLogger(url: file, maxBytes: 256)
        for i in 0..<100 { logger.log(category: "test", "状态 \(i)") }
        logger.flush()
        let data = try Data(contentsOf: file)
        XCTAssertLessThanOrEqual(data.count, 256)
        let text = try XCTUnwrap(String(data: data, encoding: .utf8))
        XCTAssertTrue(text.hasSuffix("[test] 状态 99\n"))
        XCTAssertTrue(text.split(separator: "\n").allSatisfy { $0.dropFirst(20).hasPrefix("[test]") })
    }
}
