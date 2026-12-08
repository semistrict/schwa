// swift-tools-version: 6.0
import Foundation
import PackageDescription

let packageRoot = URL(fileURLWithPath: #filePath).deletingLastPathComponent().path
let ortInclude = "\(packageRoot)/Vendor/onnxruntime/include"
let ortLib = "\(packageRoot)/Vendor/onnxruntime/lib"

let ortLinkerSettings: [LinkerSetting] = [
    .unsafeFlags([
        "-L\(ortLib)",
        "-lonnxruntime",
        "-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks",
        "-Xlinker", "-rpath", "-Xlinker", ortLib,
    ])
]

let package = Package(
    name: "Schwa",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "SchwaCore", targets: ["SchwaCore"]),
        .executable(name: "schwa-cli", targets: ["SchwaCLI"]),
        .executable(name: "Schwa", targets: ["SchwaApp"]),
    ],
    targets: [
        .target(
            name: "COnnxRuntime",
            path: "Sources/COnnxRuntime",
            publicHeadersPath: "include",
            cSettings: [
                .unsafeFlags(["-I\(ortInclude)"])
            ]
        ),
        .target(
            name: "SchwaCore",
            dependencies: ["COnnxRuntime"],
            path: "Sources/SchwaCore",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ],
            linkerSettings: ortLinkerSettings
        ),
        .executableTarget(
            name: "SchwaCLI",
            dependencies: ["SchwaCore"],
            path: "Sources/SchwaCLI",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
        .executableTarget(
            name: "SchwaApp",
            dependencies: ["SchwaCore"],
            path: "Sources/SchwaApp",
            swiftSettings: [
                .swiftLanguageMode(.v5)
            ]
        ),
    ]
)
