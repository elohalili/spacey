// swift-tools-version:5.9
import PackageDescription

let package = Package(
    name: "Spacey",
    platforms: [.macOS(.v13)],
    targets: [
        .target(name: "CPrivate", path: "Sources/CPrivate"),
        .executableTarget(
            name: "Spacey",
            dependencies: ["CPrivate"],
            path: "Sources/Spacey",
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("ServiceManagement"),
            ]
        ),
    ]
)
