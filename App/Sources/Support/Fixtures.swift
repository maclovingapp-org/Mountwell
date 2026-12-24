import Foundation
import MountwellCore

/// Debug-only sample data for screenshots and UI tests. Launch with `-MountwellFixtures YES`.
/// It never reads or writes a person's real connections, Keychain items or Finder locations.
enum Fixtures {
    static var isEnabled: Bool {
        #if DEBUG
        // Unit tests run inside the app: never load real connections, windows or Finder locations there.
        if ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil { return true }
        return UserDefaults.standard.bool(forKey: "MountwellFixtures") || ProcessInfo.processInfo.arguments.contains("-MountwellSnapshots")
        #else
        return false
        #endif
    }

    static let archiveID = UUID(uuidString: "6F1C2A10-1D3B-4C55-8E21-0A9B7C6D5E41")!
    static let nasID = UUID(uuidString: "2B7D9E33-4A1C-4F02-9D6E-7C8B5A4F3E12")!
    static let buildID = UUID(uuidString: "9A4E1F27-6B3C-4D88-A1F0-3E2D7C9B8A55")!
    static let pausedID = UUID(uuidString: "C3D2E1F0-5A6B-4C7D-8E9F-102132435465")!

    #if DEBUG
    static let connections: [ConnectionConfig] = [
        ConnectionConfig(id: archiveID, name: "Studio Archive", kind: .s3, address: "https://s3.eu-central-1.example-storage.com",
                         username: "AKIAEXAMPLEKEY", bucket: "studio-archive", region: "eu-central-1", pathStyle: false),
        ConnectionConfig(id: nasID, name: "Home NAS", kind: .webdav, address: "https://nas.home.arpa/dav/family", username: "sam"),
        ConnectionConfig(id: buildID, name: "Build Server", kind: .sftp, address: "build.example.com", port: 22, username: "deploy",
                         remoteFolder: "/srv/releases", sftpAuth: .privateKey, trustedHostKey: "ssh-ed25519 AAAA"),
        ConnectionConfig(id: pausedID, name: "Photo Backup", kind: .s3, address: "https://eu.example-storage.com",
                         username: "B2EXAMPLE", bucket: "photos-2026", region: "eu-central-003"),
    ]

    static let statuses: [UUID: ConnectionStatus] = {
        let now = Date()
        return [
            archiveID: ConnectionStatus(
                state: .working,
                activities: [
                    .init(id: "a1", kind: .upload, name: "Final cut v3.mov", bytesDone: 1_310_000_000, bytesTotal: 2_100_000_000),
                    .init(id: "a2", kind: .download, name: "Client brief.pdf", bytesDone: 220_000, bytesTotal: 860_000),
                ],
                lastSyncedAt: now.addingTimeInterval(-40), cachedBytes: 3_400_000_000, knownBytes: 128_400_000_000, pendingUploads: 1),
            nasID: ConnectionStatus(
                state: .clear, lastSyncedAt: now.addingTimeInterval(-120), cachedBytes: 820_000_000, knownBytes: 412_000_000_000,
                space: SpaceInfo(usedBytes: 1_860_000_000_000, availableBytes: 2_140_000_000_000)),
            buildID: ConnectionStatus(
                state: .blocked,
                problem: ConnectionStatus.problem(for: .unauthorized),
                lastSyncedAt: now.addingTimeInterval(-3 * 3600), cachedBytes: 64_000_000, knownBytes: 9_800_000_000),
            pausedID: ConnectionStatus(state: .paused, lastSyncedAt: now.addingTimeInterval(-26 * 3600), cachedBytes: 1_200_000_000,
                                       knownBytes: 61_000_000_000),
        ]
    }()
    #else
    static let connections: [ConnectionConfig] = []
    static let statuses: [UUID: ConnectionStatus] = [:]
    #endif
}
