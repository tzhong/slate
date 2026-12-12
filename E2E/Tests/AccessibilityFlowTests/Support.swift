import AppKit
import ApplicationServices
import ScreenCaptureKit
import XCTest

/// Helpers that drive the real Slate.app through LaunchServices (as Finder would),
/// so the permission that applies is Slate's own and not the test runner's.
enum E2E {
  static var appURL: URL {
    let path = ProcessInfo.processInfo.environment["SLATE_APP"]
      ?? "../tmp/Slate.dst/Applications/Slate.app"
    return URL(fileURLWithPath: path).standardizedFileURL
  }

  static let bundleID = "com.slate.Slate"

  static func launchSlate(home: URL? = nil) async throws -> NSRunningApplication {
    let config = NSWorkspace.OpenConfiguration()
    config.createsNewApplicationInstance = true
    config.activates = false
    if let home { config.environment = ["HOME": home.path] }
    return try await NSWorkspace.shared.openApplication(at: appURL, configuration: config)
  }

  /// Large on-screen windows owned by `pid` (excludes the tiny status-item window).
  static func dialogWindows(pid: pid_t) -> [[String: Any]] {
    let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
    return list.filter { info in
      guard (info[kCGWindowOwnerPID as String] as? pid_t) == pid,
            let b = info[kCGWindowBounds as String] as? [String: CGFloat] else { return false }
      return (b["Height"] ?? 0) > 120 && (b["Width"] ?? 0) > 120
    }
  }

  @MainActor
  static func waitFor(_ timeout: TimeInterval, _ cond: () -> Bool) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while Date() < deadline {
      if cond() { return true }
      try? await Task.sleep(nanoseconds: 200_000_000)
    }
    return cond()
  }

  static func findButton(titled title: String, in element: AXUIElement) -> AXUIElement? {
    var value: CFTypeRef?
    AXUIElementCopyAttributeValue(element, kAXTitleAttribute as CFString, &value)
    var role: CFTypeRef?
    AXUIElementCopyAttributeValue(element, kAXRoleAttribute as CFString, &role)
    if (role as? String) == kAXButtonRole as String, (value as? String) == title { return element }
    var children: CFTypeRef?
    AXUIElementCopyAttributeValue(element, kAXChildrenAttribute as CFString, &children)
    for child in (children as? [AXUIElement]) ?? [] {
      if let hit = findButton(titled: title, in: child) { return hit }
    }
    return nil
  }

  static func press(button title: String, pid: pid_t) -> Bool {
    let app = AXUIElementCreateApplication(pid)
    guard let b = findButton(titled: title, in: app) else { return false }
    return AXUIElementPerformAction(b, kAXPressAction as CFString) == .success
  }

  /// Captures ONE window (never the whole desktop) via ScreenCaptureKit; attaches it to the report and saves it to disk.
  static func screenshot(_ name: String, test: XCTestCase, of match: @escaping (SCWindow) -> Bool) async {
    do {
      var found: SCWindow?
      for _ in 0..<25 where found == nil {
        found = try await SCShareableContent.current.windows.first(where: match)
        if found == nil { try await Task.sleep(nanoseconds: 200_000_000) }
      }
      guard let win = found else { XCTFail("Screenshot '\(name)': target window not found"); return }
      let filter = SCContentFilter(desktopIndependentWindow: win)
      let cfg = SCStreamConfiguration()
      let info = SCShareableContent.info(for: filter)
      cfg.width = Int(info.contentRect.width * CGFloat(info.pointPixelScale))
      cfg.height = Int(info.contentRect.height * CGFloat(info.pointPixelScale))
      cfg.showsCursor = false
      let image = try await SCScreenshotManager.captureImage(contentFilter: filter, configuration: cfg)
      let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:])!
      let dir = URL(fileURLWithPath: "artifacts", isDirectory: true)
      try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
      try png.write(to: dir.appendingPathComponent("\(name).png"))
      let att = XCTAttachment(data: png, uniformTypeIdentifier: "public.png")
      att.name = name; att.lifetime = .keepAlways
      test.add(att)
    } catch {
      XCTFail("Screenshot '\(name)' failed (grant the test runner Screen Recording): \(error)")
    }
  }

  static let fixtureBundleID = "com.slate.e2e.fixture"

  /// Compiles a tiny GUI app with one titled window, so it can legitimately become frontmost.
  static func buildFixtureApp() throws -> URL {
    let root = FileManager.default.temporaryDirectory.appendingPathComponent("slate-fixture-\(UUID().uuidString)")
    let app = root.appendingPathComponent("Fixture.app")
    let macos = app.appendingPathComponent("Contents/MacOS")
    try FileManager.default.createDirectory(at: macos, withIntermediateDirectories: true)
    let src = root.appendingPathComponent("main.swift")
    try """
    import AppKit
    let app = NSApplication.shared
    app.setActivationPolicy(.regular)
    let f = NSScreen.main!.visibleFrame
    let w = NSWindow(contentRect: NSRect(x: f.minX + 100, y: f.minY + 100, width: 600, height: 400),
                     styleMask: [.titled, .resizable, .closable], backing: .buffered, defer: false)
    w.title = "Slate E2E fixture"
    w.makeKeyAndOrderFront(nil)
    app.activate(ignoringOtherApps: true)
    app.run()
    """.write(to: src, atomically: true, encoding: .utf8)
    try """
    <?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict>
    <key>CFBundleIdentifier</key><string>\(fixtureBundleID)</string>
    <key>CFBundleExecutable</key><string>Fixture</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    </dict></plist>
    """.write(to: app.appendingPathComponent("Contents/Info.plist"), atomically: true, encoding: .utf8)
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/swiftc")
    p.arguments = ["-o", macos.appendingPathComponent("Fixture").path, src.path]
    try p.run(); p.waitUntilExit()
    guard p.terminationStatus == 0 else { throw NSError(domain: "E2E", code: 2, userInfo: [NSLocalizedDescriptionKey: "fixture build failed"]) }
    return app
  }

  /// Size of the first window of `pid`, read through the Accessibility API.
  static func windowFrame(pid: pid_t) -> CGRect? {
    let app = AXUIElementCreateApplication(pid)
    var wins: CFTypeRef?
    guard AXUIElementCopyAttributeValue(app, kAXWindowsAttribute as CFString, &wins) == .success,
          let w = (wins as? [AXUIElement])?.first else { return nil }
    var pos: CFTypeRef?, size: CFTypeRef?
    AXUIElementCopyAttributeValue(w, kAXPositionAttribute as CFString, &pos)
    AXUIElementCopyAttributeValue(w, kAXSizeAttribute as CFString, &size)
    var pt = CGPoint.zero, sz = CGSize.zero
    guard let pos, let size,
          AXValueGetValue(pos as! AXValue, .cgPoint, &pt),
          AXValueGetValue(size as! AXValue, .cgSize, &sz) else { return nil }
    return CGRect(origin: pt, size: sz)
  }

  static func terminateAllSlate() {
    for id in [bundleID, fixtureBundleID] {
      for app in NSRunningApplication.runningApplications(withBundleIdentifier: id) { app.forceTerminate() }
    }
  }
}
