import AppKit
import XCTest
@testable import Glide

final class DictationOverlayTests: XCTestCase {
    @MainActor
    func testPanelCannotTakeFocusOrInterceptClicks() {
        _ = NSApplication.shared
        let bounds = NSRect(x: -1280, y: 50, width: 1280, height: 750)
        let panel = DictationPanel(visibleFrame: bounds)
        XCTAssertFalse(panel.isVisible)
        XCTAssertFalse(panel.canBecomeKey)
        XCTAssertFalse(panel.canBecomeMain)
        XCTAssertTrue(panel.ignoresMouseEvents)
        XCTAssertTrue(panel.styleMask.contains(.nonactivatingPanel))
        XCTAssertFalse(panel.hidesOnDeactivate)
        XCTAssertTrue(panel.collectionBehavior.contains([.fullScreenAuxiliary, .canJoinAllSpaces]))
        XCTAssertTrue(bounds.contains(panel.frame))
        XCTAssertEqual(panel.frame.midX, bounds.midX)
        XCTAssertEqual(panel.frame.minY, bounds.minY + 16)
    }

    @MainActor
    func testDraftStaysVisibleDuringFinalRecognitionAndClearsWhenDone() {
        func label(_ status: SiriMicrophone.Status, _ text: String = "") -> String {
            TranscriptBubble(status: status, text: text, levels: []).label
        }
        XCTAssertEqual(label(.starting, "Previous hold"), "Starting…")
        XCTAssertEqual(label(.live), "Listening…")
        XCTAssertEqual(label(.live, "New words"), "New words")
        XCTAssertEqual(label(.transcribing, "New words"), "New words")
        XCTAssertEqual(label(.transcribing), "Transcribing…")
        XCTAssertEqual(label(.failed("No speech detected"), "Partial"), "No speech detected")
        XCTAssertEqual(label(.idle, "Previous hold"), "")
    }

    func testTinyASRBundleLabelDescribesTheCurrentPreview() {
        let info: [String: Any] = ["CFBundleShortVersionString": "0.5.4", "GlideTinyASR": true]
        XCTAssertEqual(GlideApp.versionLabel(info: info), "Glide 0.5.4 · TinyASR preview")
    }
}
