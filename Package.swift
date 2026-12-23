// swift-tools-version: 5.9
import PackageDescription

// EVSColorCore is pure Swift and also builds on Linux (handy for running the colour
// tests anywhere). Everything that touches Metal, AVFoundation or SwiftUI is macOS-only.
var products: [Product] = [
    .library(name: "EVSColorCore", targets: ["EVSColorCore"]),
]

var targets: [Target] = [
    .target(name: "EVSColorCore"),
    .testTarget(name: "EVSColorCoreTests", dependencies: ["EVSColorCore"]),
    // Development tool: runs the CPU reference grade over an image file.
    .executableTarget(name: "evs-ref", dependencies: ["EVSColorCore"]),
]

#if os(macOS)
products += [
    .library(name: "EVSColorRender", targets: ["EVSColorRender"]),
    .executable(name: "EVSColor", targets: ["EVSColor"]),
]
targets += [
    .target(name: "EVSColorRender", dependencies: ["EVSColorCore"]),
    .executableTarget(name: "EVSColor", dependencies: ["EVSColorCore", "EVSColorRender"]),
    .testTarget(name: "EVSColorRenderTests", dependencies: ["EVSColorCore", "EVSColorRender"]),
    // Development tool: writes a synthetic F-Log clip and a photo for trying the app.
    .executableTarget(name: "evs-sample", dependencies: ["EVSColorCore", "EVSColorRender"]),
    // Development tool: sends real mouse moves, clicks and drags, for exercising the
    // interface from a script.
    .executableTarget(name: "evs-pointer"),
]
#endif

let package = Package(
    name: "EVSColor",
    platforms: [.macOS(.v14)],
    products: products,
    targets: targets
)
