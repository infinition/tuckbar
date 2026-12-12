// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "TuckBar",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .library(name: "TuckBarCore", targets: ["TuckBarCore"]),
        .executable(name: "TuckBar", targets: ["TuckBar"])
    ],
    targets: [
        .target(
            name: "TuckBarCore",
            path: "Sources/TuckBarCore",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("SwiftUI"),
                .linkedFramework("ServiceManagement")
            ]
        ),
        .executableTarget(
            name: "TuckBar",
            dependencies: ["TuckBarCore"],
            path: "Sources/TuckBarApp"
        ),
        .testTarget(
            name: "TuckBarTests",
            dependencies: ["TuckBarCore"],
            path: "Tests/TuckBarTests"
        )
    ]
)
