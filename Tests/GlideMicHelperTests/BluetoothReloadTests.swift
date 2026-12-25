import Darwin
import XCTest
@testable import GlideMicHelper

/// Fabricated process records and injected requests only. No signal or service access.
final class BluetoothReloadTests: XCTestCase {
    func testUsesFullPIDCountAndRejectsAmbiguousOrTruncatedLists() {
        let children: [pid_t] = [101, 102, 103, 104, 105, 0]
        XCTAssertEqual(BluetoothReload.uniqueService(children, count: 5) { $0 == 105 }, 105)
        XCTAssertNil(BluetoothReload.uniqueService(children, count: 5) { $0 == 101 || $0 == 105 })
        XCTAssertNil(BluetoothReload.uniqueService(children, count: 4) { $0 == 105 })
        for count in [-1, 0, 6, 7] {
            XCTAssertNil(BluetoothReload.uniqueService(children, count: count) { _ in XCTFail(); return true })
        }
    }

    private var service: kinfo_proc {
        var record = kinfo_proc()
        record.kp_proc.p_pid = 123
        record.kp_proc.p_stat = Int8(SRUN)
        record.kp_proc.p_sigignore = 1 << (SIGUSR1 - 1)
        record.kp_proc.p_un.__p_starttime = timeval(tv_sec: 100, tv_usec: 42)
        record.kp_eproc.e_ppid = 1
        record.kp_eproc.e_ucred.cr_uid = 0
        return record
    }

    func testOnlyStableServiceWithNonDefaultDispositionIsEligible() {
        var info = service
        XCTAssertThrowsError(try BluetoothReload.eligible(info, now: 99)) {
            XCTAssertEqual($0 as? BluetoothReload.Refusal, .state)
        }
        XCTAssertThrowsError(try BluetoothReload.eligible(info, now: 129)) {
            XCTAssertEqual($0 as? BluetoothReload.Refusal, .recentStart)
        }
        XCTAssertThrowsError(try BluetoothReload.eligible(info, now: 130, microseconds: 41)) {
            XCTAssertEqual($0 as? BluetoothReload.Refusal, .recentStart)
        }
        XCTAssertNoThrow(try BluetoothReload.eligible(info, now: 130, microseconds: 42))
        XCTAssertNoThrow(try BluetoothReload.eligible(info, now: 131))
        info.kp_proc.p_sigignore = 1 << (SIGUSR2 - 1)
        XCTAssertThrowsError(try BluetoothReload.eligible(info, now: 129)) {
            XCTAssertEqual($0 as? BluetoothReload.Refusal, .state)
        }
        XCTAssertThrowsError(try BluetoothReload.eligible(info, now: 131))
        info.kp_proc.p_sigcatch = 1 << (SIGUSR1 - 1)
        XCTAssertNoThrow(try BluetoothReload.eligible(info, now: 131))
        info.kp_proc.p_flag = P_WEXIT
        XCTAssertThrowsError(try BluetoothReload.eligible(info, now: 131))
        info.kp_proc.p_flag = P_TRACED
        XCTAssertThrowsError(try BluetoothReload.eligible(info, now: 131))
        info = service
        info.kp_eproc.e_ppid = 15
        XCTAssertThrowsError(try BluetoothReload.eligible(info, now: 131))
        info = service
        info.kp_eproc.e_ucred.cr_uid = 501
        XCTAssertThrowsError(try BluetoothReload.eligible(info, now: 131))
        info = service
        info.kp_proc.p_stat = Int8(SZOMB)
        XCTAssertThrowsError(try BluetoothReload.eligible(info, now: 131))
    }

    func testReplacementOrMissingProcessIsNeverSelected() throws {
        let identity = try BluetoothReload.eligible(service, now: 140)
        let changed: [BluetoothReload.Identity?] = [
            nil, .init(pid: 124, seconds: 100, microseconds: 42),
            .init(pid: 123, seconds: 100, microseconds: 43)
        ]
        for replacement in changed {
            let target = BluetoothReload(original: identity, current: { replacement }) {
                XCTFail("Attempted a reload on a replacement process")
                return false
            }
            XCTAssertFalse(target.reload())
        }
    }
}
