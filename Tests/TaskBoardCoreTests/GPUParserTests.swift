import XCTest
import TaskBoardCore

final class GPUParserTests: XCTestCase {
    private let output = """
        2, GPU-B, NVIDIA A100, [n/a], 14, 100
        0, GPU-A, NVIDIA GeForce RTX 4080, 0, 0, 100
        1, GPU-C, C, 10, 5, 100
        3, GPU-D, D, N/A, 15, 100
        4, GPU-E, E, 101, 0, 100
        5, GPU-F, F, bad, 0, 100
        TASKBOARD_PROCESSES
        GPU-A, 99
        GPU-A, 42
        TASKBOARD_OWNERS
        GPU-A,SELF
        GPU-A,user:longusername
        TASKBOARD_END
        """

    func testMetricsOwnersAndThresholds() {
        let status = GPUSSHQuery.parse(alias: "a", label: "", output: output, stderr: "", exitCode: 0,
                                       ownerAliases: ["a": ["longusername": "Tom"]])
        XCTAssertEqual(status.gpus.map(\.index), [0, 1, 2, 3])
        XCTAssertEqual(status.gpus.map(\.util), [0, 10, nil, nil])
        XCTAssertEqual(status.gpus.first?.shortName, "4080")
        XCTAssertEqual(status.gpus.first?.ownerLabels, ["Tom", "本账号"])
        XCTAssertEqual(status.gpus.map(\.isFree), [false, false, true, false])
        XCTAssertEqual(status.gpus.first?.owners, [
            GPUOwner(label: "本账号", isSelf: true), GPUOwner(label: "Tom", isSelf: false)
        ])
        let relaxed = GPUSSHQuery.parse(alias: "a", label: "", output: output, stderr: "", exitCode: 0,
                                        thresholds: GPUThresholds(maxUtil: 11, maxMemPercent: 16))
        XCTAssertEqual(relaxed.freeCount, 3)
        XCTAssertFalse(relaxed.hasUnknownGPU)
    }

    func testOwnerIdentityAndFallback() {
        let status = GPUSSHQuery.parse(alias: "a", label: "", output: output, stderr: "", exitCode: 0,
                                       ownerAliases: ["a": ["longusername": "本账号"]])
        XCTAssertEqual(status.gpus.first?.owners.map(\.id), ["self:本账号", "user:本账号"])
        let gpu = GPUInfo(index: 0, name: "A", memUsed: 0, memTotal: 100, ownerLabels: ["Z", "本账号", "A"])
        XCTAssertEqual(gpu.owners.map(\.id), ["self:本账号", "user:A", "user:Z"])
    }

    func testMemoryFormatting() {
        XCTAssertEqual(GPUInfo.memGBNumber(0), "0.0")
        XCTAssertEqual(GPUInfo.memGBNumber(1536), "1.5")
        XCTAssertEqual(GPUInfo.exactMemDescription(used: 14, total: 24576), "14 MB / 24576 MB (0.0 / 24.0 GB)")
    }

    func testPartialAndStale() {
        let now = Date()
        let previous = GPUSSHQuery.parse(alias: "a", label: "", output: String(output.dropLast()), stderr: "", exitCode: 0, now: now)
        XCTAssertTrue(previous.hasUnknownGPU)
        XCTAssertEqual(previous.freeCount, 0)
        let failure = GPUSSHQuery.parse(alias: "a", label: "", output: "", stderr: "", exitCode: -1, timedOut: true)
        XCTAssertEqual(failure.error, "连接超时（15 秒）")
        XCTAssertEqual(GPUSSHQuery.mergeFailure(previous: nil, failure: failure), failure)
        let stale = GPUSSHQuery.mergeFailure(previous: previous, failure: failure)
        XCTAssertTrue(stale.isStale)
        XCTAssertEqual(stale.gpus, previous.gpus)
        XCTAssertEqual(stale.lastSuccessAt, now)
        XCTAssertEqual(stale.error, failure.error)
    }

    func testSSHAndBatchedCommand() throws {
        XCTAssertThrowsError(try GPUSSHQuery.sshArguments(alias: "-oProxyCommand"))
        XCTAssertEqual(try GPUSSHQuery.sshArguments(alias: "host").suffix(3), ["--", "host", GPUSSHQuery.remoteCommand])
        let stub = """
            nvidia-smi() {
                case "$1" in
                    --query-gpu=*) echo '0,GPU-A,A,3,4,100' ;;
                    *) printf 'GPU-A, 12\\nGPU-A, 13\\n' ;;
                esac
            }
            ps() {
                echo "$4" >&2
                echo "12 $(id -u) self"
                echo "13 99999999 account"
            }

            """
        let result = try ProcessRunner.run(executable: "/bin/bash", arguments: ["-c", stub + GPUSSHQuery.remoteCommand])
        XCTAssertEqual(result.exitCode, 0)
        XCTAssertEqual(String(decoding: result.stderr, as: UTF8.self), "12,13\n")
        let text = String(decoding: result.stdout, as: UTF8.self)
        XCTAssertTrue(text.contains("GPU-A,SELF\nGPU-A,user:account\nTASKBOARD_END"))
    }
}
