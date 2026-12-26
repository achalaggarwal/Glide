import Darwin
import Foundation
import XCTest
@testable import GlideMicHelper

final class PacketLoggerTerminalTests: XCTestCase {
    func testChildHasTerminalOnInputAndOutputOnly() throws {
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/sh")
        task.arguments = ["-c", "test -t 0 && test -t 1 && ! test -t 2"]
        task.standardError = Pipe()
        let master = try PacketLoggerTerminal.start(task)
        defer { close(master) }
        task.waitUntilExit()
        XCTAssertEqual(task.terminationStatus, 0)
    }

    func testReleaseWaitsForActualChildExitBeforeReload() throws {
        // Stand in for PacketLogger with an idle reader on the same kind of PTY.
        let lifetime = DiagnosticsLifetime(grace: .seconds(2))
        let window = MeterWindow(lifetime: lifetime, reloadBluetooth: true)
        let descriptor = lifetime.pipe.fileHandleForReading.fileDescriptor
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/cat")
        task.standardError = FileHandle.nullDevice
        let notified = expectation(description: "Reader termination callback")
        task.terminationHandler = { _ in
            XCTAssertTrue(lifetime.closedCleanly)
            notified.fulfill()
        }
        let master = try PacketLoggerTerminal.start(task, stopBeforeCleanup: window.readerLifetime)
        defer { close(master) }
        lifetime.cancel()
        XCTAssertTrue(MeterWindow.mayActivate(descriptor: descriptor, deadline: .now() + 1))
        task.terminate()
        XCTAssertEqual(MeterWindow.waitForEnd(descriptor: descriptor, deadline: .now() + 3), .ready)
        XCTAssertFalse(task.isRunning)
        XCTAssertTrue(lifetime.closedCleanly)
        wait(for: [notified], timeout: 1)
    }

    func testOnlyReloadWindowsDeferCleanupUntilTheReaderExits() {
        let lifetime = DiagnosticsLifetime()
        XCTAssertNil(MeterWindow(lifetime: lifetime, reloadBluetooth: false).readerLifetime)
        XCTAssertTrue(MeterWindow(lifetime: lifetime, reloadBluetooth: true).readerLifetime === lifetime)
    }

    func testUnreadTerminalClosesBeforeWaitingForDiagnosticCleanup() throws {
        let lifetime = DiagnosticsLifetime()
        let task = Process()
        task.executableURL = URL(fileURLWithPath: "/bin/echo")
        task.arguments = ["unread output"]
        task.standardError = FileHandle.nullDevice
        let master = try PacketLoggerTerminal.start(task, stopBeforeCleanup: lifetime)
        // macOS can hold the child in exit while output remains unread on the PTY.
        var input = pollfd(fd: master, events: Int16(POLLIN), revents: 0)
        XCTAssertEqual(poll(&input, 1, 2000), 1)
        XCTAssertNotEqual(input.revents & Int16(POLLIN), 0)

        let queue = DispatchQueue(label: "Glide.Tests.Capture")
        let readers = PacketLoggerReaders(queue: queue)
        let finished = expectation(description: "Reader exited before the cleanup watchdog")
        queue.async {
            var closed = false
            readers.add(master, onClose: {
                XCTAssertEqual(close(master), 0)
                closed = true
            }, onRead: {})
            lifetime.cancel()
            readers.close {
                XCTAssertTrue(closed)
                let descriptor = lifetime.pipe.fileHandleForReading.fileDescriptor
                XCTAssertEqual(MeterWindow.waitForEnd(descriptor: descriptor, deadline: .now() + 1), .ready)
                XCTAssertTrue(lifetime.closedCleanly)
                XCTAssertFalse(task.isRunning)
                finished.fulfill()
            }
        }
        wait(for: [finished], timeout: 2)
    }

    func testCancelledSetupCannotLaunchAndFailedLaunchReleasesDiagnostics() {
        for cancelled in [true, false] {
            let lifetime = DiagnosticsLifetime()
            if cancelled { lifetime.cancel() }
            let task = Process()
            task.executableURL = URL(fileURLWithPath: cancelled ? "/usr/bin/true" : "/missing/glide-reader")
            XCTAssertThrowsError(try PacketLoggerTerminal.start(task, stopBeforeCleanup: lifetime))
            XCTAssertTrue(lifetime.closedCleanly)
        }
    }

    func testStartupNeverForwardsConverterText() {
        var startup = PacketLoggerStartup()
        func send(_ line: String) { startup.consume(Array(line.utf8)[...]) }
        send("arbitrary warning\r\n")
        XCTAssertEqual(startup.message, "No PacketLogger output")
        send("Not auth")
        send("orized for a private device name\n")
        XCTAssertEqual(startup.message, "PacketLogger access denied")
        send("Bluetooth Profile Required\nDisconnected from a private device name")
        XCTAssertEqual(startup.message, "PacketLogger requires a profile")
        startup = PacketLoggerStartup()
        send(String(repeating: "x", count: 16_384) + "permission denied\n")
        XCTAssertEqual(startup.message, "No PacketLogger output")
        send("Disconnected from a private device name\n")
        XCTAssertEqual(startup.message, "PacketLogger disconnected")
    }
}
