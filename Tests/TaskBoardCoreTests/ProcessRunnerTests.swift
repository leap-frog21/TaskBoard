import XCTest
import TaskBoardCore

final class ProcessRunnerTests: XCTestCase {
    func testOutputExitAndLimits() throws {
        let result = try ProcessRunner.run(executable: "/bin/sh", arguments: ["-c", "printf abc; printf err >&2; exit 7"])
        XCTAssertEqual(result.stdout, Data("abc".utf8))
        XCTAssertEqual(result.stderr, Data("err".utf8))
        XCTAssertEqual(result.exitCode, 7)
        XCTAssertNil(result.terminationSignal)
        XCTAssertFalse(result.timedOut)
        let capped = try ProcessRunner.run(executable: "/bin/sh", arguments: ["-c", "printf \"$PWD$VALUE\""],
                                           directory: "/invalid/taskboard/path", maxOutputBytes: 2, environment: ["VALUE": "xyz"])
        XCTAssertEqual(capped.stdout, Data("/xy".utf8))
        XCTAssertThrowsError(try ProcessRunner.run(executable: "/no-such-binary", arguments: []))
    }

    func testPath() {
        let env = ProcessRunner.augmentedEnvironment(base: ["PATH": "/custom:/bin:/custom", "K": "v"])
        XCTAssertEqual(env["K"], "v")
        XCTAssertEqual(env["PATH"], "/custom:/bin:/opt/homebrew/bin:/usr/local/bin:\(NSHomeDirectory())/.local/bin:/usr/bin:/usr/sbin:/sbin")
    }

    func testTimeoutKillsGrandchildIgnoringTerm() throws {
        let command = "(trap '' TERM; exec /bin/sleep 20) & echo $$ $!; wait"
        let result = try ProcessRunner.run(executable: "/bin/sh", arguments: ["-c", command], timeoutSeconds: 0.4)
        XCTAssertTrue(result.timedOut)
        XCTAssertNotNil(result.terminationSignal)
        let pids = String(decoding: result.stdout, as: UTF8.self).split(whereSeparator: \.isWhitespace).compactMap { Int32($0) }
        XCTAssertEqual(pids.count, 2)
        for pid in pids {
            for _ in 0..<100 where kill(pid, 0) == 0 { usleep(10_000) }
            XCTAssertEqual(kill(pid, 0), -1)
            XCTAssertEqual(errno, ESRCH)
        }
    }
}
