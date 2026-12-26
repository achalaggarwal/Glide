import AppKit
import ServiceManagement
import XCTest
@testable import Glide

final class LaunchAtLoginTests: XCTestCase {
    private final class Service: LoginItemService {
        var status = SMAppService.Status.notRegistered
        var afterRegistration = SMAppService.Status.enabled
        var failure: Error?
        var requests: [Bool] = []

        func register() throws {
            requests.append(true)
            if let failure { throw failure }
            status = afterRegistration
        }

        func unregister() throws {
            requests.append(false)
            if let failure { throw failure }
            status = .notRegistered
        }
    }

    func testStartsOffAndRefreshNeverChangesRegistration() {
        let service = Service()
        var item = LaunchAtLogin(service: service)
        item.refresh()
        XCTAssertFalse(item.isEnabled)
        for status in [SMAppService.Status.enabled, .requiresApproval, .notFound, .notRegistered] {
            service.status = status
            item.refresh()
            XCTAssertEqual(item.isEnabled, status == .enabled)
        }
        XCTAssertTrue(service.requests.isEmpty)
    }

    func testOnlyExplicitChangesRegisterAndUnregister() throws {
        let service = Service()
        var item = LaunchAtLogin(service: service)
        try item.setEnabled(true)
        XCTAssertTrue(item.isEnabled)
        try item.setEnabled(true)
        var reopened = LaunchAtLogin(service: service)
        reopened.refresh()
        XCTAssertTrue(reopened.isEnabled)
        try reopened.setEnabled(false)
        XCTAssertFalse(reopened.isEnabled)
        try reopened.setEnabled(false)
        XCTAssertEqual(service.requests, [true, false])
    }

    func testApprovalIsRequiredWithoutRegisteringTwice() {
        let service = Service()
        service.afterRegistration = .requiresApproval
        var item = LaunchAtLogin(service: service)
        for _ in 0..<2 {
            XCTAssertThrowsError(try item.setEnabled(true)) {
                XCTAssertEqual($0 as? LaunchAtLogin.ChangeError, .requiresApproval)
            }
            XCTAssertFalse(item.isEnabled)
        }
        XCTAssertEqual(service.requests, [true])
        service.status = .enabled
        item.refresh()
        XCTAssertTrue(item.isEnabled)
    }

    func testFailedChangesLeaveTheCheckboxAtTheActualSystemState() {
        let service = Service()
        service.failure = CocoaError(.fileWriteNoPermission)
        var item = LaunchAtLogin(service: service)
        XCTAssertThrowsError(try item.setEnabled(true))
        XCTAssertFalse(item.isEnabled)
        service.status = .enabled
        XCTAssertThrowsError(try item.setEnabled(false))
        XCTAssertTrue(item.isEnabled)
        service.failure = nil
        service.status = .notRegistered
        service.afterRegistration = .notRegistered
        XCTAssertThrowsError(try item.setEnabled(true)) {
            XCTAssertEqual($0 as? LaunchAtLogin.ChangeError, .unchanged)
        }
        XCTAssertFalse(item.isEnabled)
    }

    func testOnlyOrdinaryLoginLaunchesStayInTheMenuBar() {
        let event = NSAppleEventDescriptor(eventClass: kCoreEventClass, eventID: kAEOpenApplication,
                                           targetDescriptor: nil, returnID: AEReturnID(kAutoGenerateReturnID),
                                           transactionID: AETransactionID(kAnyTransactionID))
        XCTAssertTrue(GlideApp.shouldShowSettings(launch: .controls, event: nil))
        XCTAssertTrue(GlideApp.shouldShowSettings(launch: .controls, event: event))
        event.setParam(NSAppleEventDescriptor(enumCode: keyAELaunchedAsLogInItem), forKeyword: keyAEPropData)
        XCTAssertFalse(GlideApp.shouldShowSettings(launch: .controls, event: event))
        for launch in [MicrophoneLaunch.offer, .resume, .removal] {
            XCTAssertTrue(GlideApp.shouldShowSettings(launch: launch, event: event))
        }
    }
}
