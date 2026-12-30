// swift-tools-version: 5.9
import PackageDescription

// EVSColorCore is pure Swift and builds everywhere: it is what the Mac app and the
// Windows app share. Everything that touches Metal, AVFoundation or SwiftUI is macOS-only.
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

#if os(Windows) || os(Linux)
// The Windows app. CEVSWin is the part that talks to Windows (Direct3D, and the Windows
// Imaging Component for photo files), in C++ behind a plain C interface. On Linux it is
// a stand-in that does nothing, which is enough to build the Swift code above it there
// and to run those of its tests that need no graphics.
products += [
    .library(name: "EVSColorD3D", targets: ["EVSColorD3D"]),
    .executable(name: "EVSColorWin", targets: ["EVSColorWin"]),
]
targets += [
    .target(name: "CEVSWin", linkerSettings: [
        .linkedLibrary("d3d11", .when(platforms: [.windows])),
        .linkedLibrary("dxgi", .when(platforms: [.windows])),
        .linkedLibrary("d3dcompiler", .when(platforms: [.windows])),
        .linkedLibrary("windowscodecs", .when(platforms: [.windows])),
        .linkedLibrary("ole32", .when(platforms: [.windows])),
        .linkedLibrary("oleaut32", .when(platforms: [.windows])),
        .linkedLibrary("user32", .when(platforms: [.windows])),
        .linkedLibrary("d2d1", .when(platforms: [.windows])),
        .linkedLibrary("dwrite", .when(platforms: [.windows])),
        .linkedLibrary("dwmapi", .when(platforms: [.windows])),
        .linkedLibrary("shell32", .when(platforms: [.windows])),
        .linkedLibrary("uuid", .when(platforms: [.windows])),
    ]),
    .target(name: "EVSColorD3D", dependencies: ["EVSColorCore", "CEVSWin"]),
    .testTarget(name: "EVSColorD3DTests", dependencies: ["EVSColorCore", "EVSColorD3D"]),
    // The Windows app. It is a program with a window and no console.
    .executableTarget(
        name: "EVSColorWin",
        dependencies: ["EVSColorCore", "EVSColorD3D", "CEVSWin"],
        linkerSettings: [
            .unsafeFlags(["-Xlinker", "/SUBSYSTEM:WINDOWS", "-Xlinker", "/ENTRY:mainCRTStartup"], .when(platforms: [.windows])),
        ]),
]
#endif

let package = Package(
    name: "EVSColor",
    platforms: [.macOS(.v14)],
    products: products,
    targets: targets,
    cxxLanguageStandard: .cxx17
)
