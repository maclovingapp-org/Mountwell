// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "MountwellKit",
    platforms: [.macOS("26.0")],
    products: [
        .library(name: "MountwellCore", targets: ["MountwellCore"]),
        .library(name: "MountwellTransports", targets: ["MountwellTransports"]),
    ],
    dependencies: [
        // SFTP over SSH, pure Swift on SwiftNIO SSH (MIT). Pinned; see LICENSES.md.
        .package(url: "https://github.com/orlandos-nl/Citadel", exact: "0.12.1"),
        // Already Citadel's dependencies; named here because the SFTP transport uses their types directly.
        // swift-nio-ssh: 0.3.8 is the first release of this fork with the fix for GHSA-998x-vgvp-xwpc. Never go lower.
        // swift-crypto: Citadel 0.12.1 needs 3.x. The advisories fixed in 4.5.1 and 5.1.2 don't reach this app; see
        // docs/DECISIONS.md.
        .package(url: "https://github.com/Wellz26/swift-nio-ssh.git", exact: "0.3.8"),
        .package(url: "https://github.com/apple/swift-nio.git", exact: "2.106.1"),
        .package(url: "https://github.com/apple/swift-crypto.git", exact: "3.15.1"),
    ],
    targets: [
        .target(
            name: "MountwellCore",
            linkerSettings: [.linkedLibrary("sqlite3")]
        ),
        .target(
            name: "MountwellTransports",
            dependencies: [
                "MountwellCore",
                .product(name: "Citadel", package: "Citadel"),
                .product(name: "NIOSSH", package: "swift-nio-ssh"),
                .product(name: "NIOCore", package: "swift-nio"),
                .product(name: "Crypto", package: "swift-crypto"),
            ]
        ),
        .testTarget(name: "MountwellCoreTests", dependencies: ["MountwellCore"], resources: [.copy("Fixtures")]),
        .testTarget(name: "MountwellTransportsTests", dependencies: [
            "MountwellTransports", "MountwellCore",
            .product(name: "Citadel", package: "Citadel"),
            .product(name: "NIOSSH", package: "swift-nio-ssh"),
            .product(name: "NIO", package: "swift-nio"),
            .product(name: "Crypto", package: "swift-crypto"),
        ], resources: [.copy("Fixtures")]),
    ],
    swiftLanguageModes: [.v6]
)
