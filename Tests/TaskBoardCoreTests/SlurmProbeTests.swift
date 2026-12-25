import XCTest
import TaskBoardCore

final class SlurmProbeTests: XCTestCase {
    func testValidation() {
        XCTAssertTrue(TaskProbe.validHost("user@node-2.a_b"))
        XCTAssertTrue(TaskProbe.validJob("12345_0"))
        for host in ["-o", "a b", "a\n", ""] { XCTAssertFalse(TaskProbe.validHost(host)) }
        for job in ["0", "01", "1_", "1.0", "2;ls", "1\n"] { XCTAssertFalse(TaskProbe.validJob(job)) }
    }

    func testQueue() throws {
        for (raw, state) in ["RUNNING": TaskState.running, "CONFIGURING": .waiting,
                             "PENDING": .waiting, "COMPLETING": .running, "FAILED": .unknown] {
            XCTAssertEqual(try TaskProbe.parseSlurm("queue\n13|\(raw)|1|node", job: "13").state, state)
        }
    }

    func testAccounting() throws {
        for prefix in ["12345_0", "12345_0|5678", "5678|12345_0"] {
            for code in ["0:0", "1:0", "0:9"] {
                let text = "accounting\n\(prefix)|COMPLETED|10|\(code)\n12345_0.batch|5678.batch|FAILED|1|1:0"
                XCTAssertEqual(try TaskProbe.parseSlurm(text, job: "12345_0").state, code == "0:0" ? .completed : .failed)
            }
        }
        let missing = try TaskProbe.parseSlurm("accounting\n1.0|FAILED|1|1:0\n1.extern|FAILED|1|1:0", job: "1")
        XCTAssertEqual(missing.detail, "等待调度记录")
        XCTAssertEqual(missing.state, .unknown)
    }
}
