// swift-tools-version:5.9
import PackageDescription

let package = Package(
  name: "SlateE2E",
  platforms: [.macOS(.v14)],
  targets: [
    .testTarget(name: "AccessibilityFlowTests", path: "Tests/AccessibilityFlowTests")
  ]
)
