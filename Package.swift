// swift-tools-version: 5.9
import PackageDescription

// The Swift package has no application, privileged helper, or AX dependency.
// Runtime/build.py builds the optional matched arm64e pair for UniXNU.
let package = Package(
    name: "UniXNU-TabletKeyboard",
    platforms: [.macOS(.v13)],
    products: [
        .library(name: "UniXNUKeyboardStatus", targets: ["UniXNUKeyboardStatus"]),
        .executable(name: "unixnu-keyboard-status", targets: ["KeyboardStatusCLI"]),
    ],
    targets: [
        .target(name: "UniXNUKeyboardStatus", path: "Runtime/Status"),
        .executableTarget(name: "KeyboardStatusCLI", dependencies: ["UniXNUKeyboardStatus"],
                          path: "Examples/KeyboardStatus"),
        .testTarget(name: "KeyboardStatusTests", dependencies: ["UniXNUKeyboardStatus"],
                    path: "Tests/KeyboardStatusTests"),
    ]
)
