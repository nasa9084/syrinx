// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Syrinx",
    platforms: [.iOS(.v17), .macOS(.v14)],
    products: [
        .library(name: "Syrinx", targets: ["Syrinx"]),
        .executable(name: "syrinx-dictc", targets: ["syrinx-dictc"]),
        .executable(name: "syrinx-convert", targets: ["syrinx-convert"]),
    ],
    targets: [
        .target(name: "Syrinx"),
        .target(name: "SyrinxDictionaryCompiler", dependencies: ["Syrinx"]),
        .executableTarget(name: "syrinx-dictc", dependencies: ["SyrinxDictionaryCompiler"]),
        .executableTarget(name: "syrinx-train", dependencies: ["Syrinx", "SyrinxDictionaryCompiler"]),
        .executableTarget(name: "syrinx-convert", dependencies: ["Syrinx"]),
        .testTarget(name: "SyrinxTests", dependencies: ["Syrinx", "SyrinxDictionaryCompiler"]),
    ]
)
