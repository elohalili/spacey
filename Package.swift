// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "SpaceKeeper",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "CPrivate", path: "Sources/CPrivate"),
        .executableTarget(
            name: "SpaceKeeper",
            dependencies: ["CPrivate"],
            path: "Sources/SpaceKeeper",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
    ]
)
