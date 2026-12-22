// swift-tools-version: 5.9
import Foundation
import PackageDescription

// Command Line Tools keep Swift Testing outside the default search paths, so a machine without Xcode
// needs to be told where it is.
let testingRoot = "/Library/Developer/CommandLineTools/Library/Developer"
let testingFrameworks = testingRoot + "/Frameworks"
let testingMacros = "/Library/Developer/CommandLineTools/usr/lib/swift/host/plugins/testing"
let hasCLTTesting = FileManager.default.fileExists(atPath: testingFrameworks + "/Testing.framework")

let package = Package(
    name: "AgentUsageMenuBar",
    platforms: [.macOS(.v13)], // AppKit NSStatusItem + SwiftUI popover; SMAppService era
    targets: [
        .executableTarget(
            name: "AgentUsageMenuBar",
            path: "Sources/AgentUsageMenuBar"
        ),
        .testTarget(
            name: "AgentUsageMenuBarTests",
            dependencies: ["AgentUsageMenuBar"],
            path: "Tests/AgentUsageMenuBarTests",
            swiftSettings: hasCLTTesting
                ? [.unsafeFlags(["-F", testingFrameworks, "-plugin-path", testingMacros])] : [],
            linkerSettings: hasCLTTesting
                ? [.unsafeFlags([
                    "-F", testingFrameworks,
                    "-Xlinker", "-rpath", "-Xlinker", testingFrameworks,
                    "-Xlinker", "-rpath", "-Xlinker", testingRoot + "/usr/lib",
                ])]
                : []
        ),
    ]
)
