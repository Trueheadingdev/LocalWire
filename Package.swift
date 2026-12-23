// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "LocalWire",
    platforms: [.iOS(.v17), .macOS(.v14), .watchOS(.v10), .tvOS(.v17), .visionOS(.v1)],
    products: [
        .library(name: "LocalWire", targets: ["LocalWire"]),
        .executable(name: "localwire-cli", targets: ["localwire-cli"]),
    ],
    targets: [
        .target(name: "LocalWire"),
        .executableTarget(name: "localwire-cli", dependencies: ["LocalWire"]),
        .testTarget(name: "LocalWireTests", dependencies: ["LocalWire"],
                    resources: [.copy("Fixtures")]),
    ]
)
