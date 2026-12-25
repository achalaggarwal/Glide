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
