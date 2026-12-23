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
        .package(url: "https://github.com/Wellz26/swift-nio-ssh.git", exact: "0.3.5"),
        .package(url: "https://github.com/apple/swift-nio.git", exact: "2.105.0"),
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
                .product(name: "_CryptoExtras", package: "swift-crypto"),
            ]
        ),
        .testTarget(name: "MountwellCoreTests", dependencies: ["MountwellCore"], resources: [.copy("Fixtures")]),
        .testTarget(name: "MountwellTransportsTests", dependencies: ["MountwellTransports", "MountwellCore"], resources: [.copy("Fixtures")]),
    ],
    swiftLanguageModes: [.v6]
)
