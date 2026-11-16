// swift-tools-version: 6.0
import Foundation
import PackageDescription

// CEF lives in vendor/cef (scripts/cef.sh). Absolute paths because SwiftPM
// resolves unsafe flags relative to an unspecified working directory.
let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let cef = "\(root)/vendor/cef"
// NDEBUG as libcef_dll_wrapper is built (Release, scripts/cef.sh): CEF's
// headers lay classes out differently with DCHECK_IS_ON() (RefCountedThreadSafeBase
// gains fields), so both sides must agree, or code inlined here reads fields
// the wrapper's objects do not have.
let cefCxx: [CXXSetting] = [.unsafeFlags(["-I\(cef)", "-fno-rtti", "-fno-exceptions", "-DNDEBUG"])]
let cefLink: [LinkerSetting] = [
  .unsafeFlags(["-L\(cef)/build/libcef_dll_wrapper", "-lcef_dll_wrapper"]),
  .linkedLibrary("c++"),
]

let package = Package(
  name: "Kan",
  platforms: [.macOS(.v13)],
  products: [
    .executable(name: "KanApp", targets: ["KanApp"]),
    .executable(name: "kan", targets: ["KanCLI"]),
  ],
  targets: [
    // Objective-C++ bridge over the CEF C++ API. Swift only sees KanCEF.h.
    .target(
      name: "CEFBridge",
      cxxSettings: cefCxx,
      linkerSettings: cefLink + [.linkedFramework("AppKit")]
    ),
    // Shared by the app and the CLI: socket location and JSON-RPC envelope.
    .target(name: "KanRPC"),
    .executableTarget(
      name: "KanApp",
      dependencies: ["CEFBridge", "KanRPC"],
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    .executableTarget(
      name: "KanCLI",
      dependencies: ["KanRPC"],
      swiftSettings: [.swiftLanguageMode(.v5)]
    ),
    // CEF sub-process executable (GPU, Renderer, Plugin, Alerts helpers).
    .executableTarget(
      name: "KanHelper",
      // KanPluginScheme.h is shared with the app's bridge.
      cxxSettings: cefCxx + [.unsafeFlags(["-I\(root)/Sources/CEFBridge"])],
      linkerSettings: cefLink
    ),
  ],
  cxxLanguageStandard: .cxx20
)
