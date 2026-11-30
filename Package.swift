// swift-tools-version: 6.0
// notify: macOS notifications with buttons, a text reply and a JSON answer, for scripts.
import PackageDescription

let package = Package(
    name: "notify",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "notify", targets: ["notify"]),
        .executable(name: "NotifyAgent", targets: ["NotifyAgent"]),
    ],
    targets: [
        // The shared protocol: requests, results, argument parsing, the socket wire format.
        .target(name: "NotifyCore"),
        // The resident app: posts notifications and gets the clicks (UserNotifications, SwiftUI).
        .executableTarget(name: "NotifyAgent", dependencies: ["NotifyCore"]),
        // The command: parses alerter-style flags, asks the agent, prints the answer as JSON.
        .executableTarget(name: "notify", dependencies: ["NotifyCore"]),
        // Checks for NotifyCore, run with `swift run notify-tests`. A plain program rather than
        // XCTest or Swift Testing: neither works with Command Line Tools alone (no XCTest, no
        // testing macros), and notify must build and test without Xcode.
        .executableTarget(name: "notify-tests", dependencies: ["NotifyCore"]),
    ],
    swiftLanguageModes: [.v6]
)
