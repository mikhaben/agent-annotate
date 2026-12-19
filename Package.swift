// swift-tools-version: 6.2
import Foundation
import PackageDescription

let engine = "../Viky/viky-engine"
let engineManifest = "\(Context.packageDirectory)/\(engine)/Package.swift"
let rustLibrary = "\(Context.packageDirectory)/target/release"

guard FileManager.default.fileExists(atPath: engineManifest) else {
    fatalError("Missing Viky Engine. Expected a checkout at \(Context.packageDirectory)/\(engine).")
}

let strict: [SwiftSetting] = [.treatAllWarnings(as: .error)]

let package = Package(
    name: "agent-annotate",
    platforms: [.macOS(.v15)],
    products: [
        .executable(name: "agent-annotate", targets: ["agent-annotate"]),
        .executable(name: "AgentAnnotateFixture", targets: ["AgentAnnotateFixture"]),
    ],
    dependencies: [
        .package(name: "viky-engine", path: engine),
        .package(name: "VikyRust", path: "\(engine)/Bindings/Swift"),
    ],
    targets: [
        .systemLibrary(name: "AnnotateCore"),
        .target(
            name: "AgentAnnotateKit",
            dependencies: [
                "AnnotateCore",
                .product(name: "VikyEngineCore", package: "viky-engine"),
                .product(name: "VikyEngineAppleAudio", package: "viky-engine"),
                .product(name: "VikyEngineAppleCloudSTT", package: "viky-engine"),
                .product(name: "VikyEngineAppleSupport", package: "viky-engine"),
                .product(name: "VikyRustCore", package: "VikyRust"),
                .product(name: "VikyRustRecognition", package: "VikyRust"),
            ],
            swiftSettings: strict,
            linkerSettings: [.unsafeFlags(["-L", rustLibrary])]
        ),
        .executableTarget(name: "agent-annotate", dependencies: ["AgentAnnotateKit"], swiftSettings: strict),
        .executableTarget(
            name: "AgentAnnotateFixture",
            dependencies: [
                "AgentAnnotateKit",
                .product(name: "VikyEngineCore", package: "viky-engine"),
                .product(name: "VikyEngineAppleAudio", package: "viky-engine"),
                .product(name: "VikyEngineAppleCloudSTT", package: "viky-engine"),
                .product(name: "VikyRustCore", package: "VikyRust"),
                .product(name: "VikyRustRecognition", package: "VikyRust"),
            ],
            path: "Tests/AgentAnnotateFixture",
            swiftSettings: strict
        ),
    ],
    swiftLanguageModes: [.v6]
)
