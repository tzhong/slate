import AppKit
import ApplicationServices
import ScreenCaptureKit
import XCTest

@MainActor
final class AccessibilityFlowTests: XCTestCase {
  override func setUp() async throws {
    continueAfterFailure = false
    XCTAssertTrue(FileManager.default.fileExists(atPath: E2E.appURL.path),
                  "Slate.app not found at \(E2E.appURL.path); set SLATE_APP")
    XCTAssertTrue(AXIsProcessTrusted(),
                  "The test runner itself needs Accessibility (it clicks buttons and posts keys)")
    E2E.terminateAllSlate()
  }
  override func tearDown() async throws { E2E.terminateAllSlate() }

  /// Slate has no grant: one dialog appears, Slate does not proceed, and the button opens the Accessibility pane.
  /// Needs a clean TCC state: run with SLATE_E2E_RESET_TCC=1 (runs `tccutil reset Accessibility com.slate.Slate`).
  func testUntrustedShowsSingleDialogAndOpensSettings() async throws {
    if ProcessInfo.processInfo.environment["SLATE_E2E_RESET_TCC"] == "1" {
      let p = Process(); p.executableURL = URL(fileURLWithPath: "/usr/bin/tccutil")
      p.arguments = ["reset", "Accessibility", E2E.bundleID]; try p.run(); p.waitUntilExit()
    }
    let app = try await E2E.launchSlate()
    let showed = await E2E.waitFor(10) { !E2E.dialogWindows(pid: app.processIdentifier).isEmpty }
    if !showed {
      throw XCTSkip("No dialog: Slate already has Accessibility. Re-run with SLATE_E2E_RESET_TCC=1")
    }
    // Exactly one dialog window, i.e. no second system prompt from Slate
    try await Task.sleep(nanoseconds: 1_500_000_000)
    XCTAssertEqual(E2E.dialogWindows(pid: app.processIdentifier).count, 1, "expected a single dialog")
    XCTAssertFalse(app.isTerminated)
    let pid = app.processIdentifier
    await E2E.screenshot("01-untrusted-dialog", test: self) { $0.owningApplication?.processID == pid && $0.frame.height > 120 }

    XCTAssertTrue(E2E.press(button: "Open System Settings", pid: app.processIdentifier),
                  "dialog button not found/pressable")
    let opened = await E2E.waitFor(10) {
      NSWorkspace.shared.frontmostApplication?.bundleIdentifier == "com.apple.systempreferences"
    }
    XCTAssertTrue(opened, "System Settings did not come to the front")
    await E2E.screenshot("02-settings-opened", test: self) { $0.owningApplication?.bundleIdentifier == "com.apple.systempreferences" && $0.isOnScreen }
    XCTAssertFalse(app.isTerminated, "Slate should keep running and poll for the grant")
  }

  /// Slate has a grant: no dialog, and a real hotkey resizes a real window.
  /// Uses an isolated HOME with a one-line config so the user's ~/.slate.js does not matter.
  func testTrustedHotkeyResizesWindow() async throws {
    let home = FileManager.default.temporaryDirectory.appendingPathComponent("slate-e2e-\(UUID().uuidString)")
    try FileManager.default.createDirectory(at: home, withIntermediateDirectories: true)
    try "bind h:ctrl;cmd push left bar-resize:screenSizeX/2\n"
      .write(to: home.appendingPathComponent(".slate"), atomically: true, encoding: .utf8)

    // Fixture: a real GUI app with one window, launched normally so it becomes frontmost
    let fcfg = NSWorkspace.OpenConfiguration()
    fcfg.activates = true
    let fixture = try await NSWorkspace.shared.openApplication(at: try E2E.buildFixtureApp(), configuration: fcfg)
    let fpid = fixture.processIdentifier
    let screen = NSScreen.main!.visibleFrame

    let app = try await E2E.launchSlate(home: home)
    _ = await E2E.waitFor(8) { !E2E.dialogWindows(pid: app.processIdentifier).isEmpty }
    if !E2E.dialogWindows(pid: app.processIdentifier).isEmpty {
      throw XCTSkip("Slate is not trusted for Accessibility: grant it in Settings (stale grants after a rebuild need re-granting)")
    }
    try await Task.sleep(nanoseconds: 2_000_000_000) // let config load and hotkeys register
    fixture.activate(options: [.activateAllWindows])
    let front = await E2E.waitFor(5) { NSWorkspace.shared.frontmostApplication?.processIdentifier == fpid }
    XCTAssertTrue(front, "fixture app is not frontmost")
    let fixtureWindow: (SCWindow) -> Bool = { $0.owningApplication?.processID == fpid && $0.frame.height > 100 }
    await E2E.screenshot("03-before-hotkey", test: self, of: fixtureWindow)

    let before = E2E.windowFrame(pid: fpid)
    let src = CGEventSource(stateID: .hidSystemState)
    for down in [true, false] {
      let e = CGEvent(keyboardEventSource: src, virtualKey: 4 /* h */, keyDown: down)!
      e.flags = [.maskControl, .maskCommand]
      e.post(tap: .cghidEventTap)
    }
    let resized = await E2E.waitFor(8) {
      abs((E2E.windowFrame(pid: fpid)?.width ?? 0) - screen.width / 2) < 3
    }
    await E2E.screenshot("04-after-hotkey", test: self, of: fixtureWindow)
    XCTAssertTrue(resized, "window should be half the screen wide; before=\(String(describing: before)) after=\(String(describing: E2E.windowFrame(pid: fpid)))")
  }
}
