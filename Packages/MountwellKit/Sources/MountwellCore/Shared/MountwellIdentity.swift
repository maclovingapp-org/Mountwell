import Foundation

/// The one place that holds Mountwell's name, slug and identifiers.
///
/// The name has had a web search for clashes but no trademark search, so everything that spells it
/// out reads it from here (the Xcode project and Info.plist files carry the same values; see
/// `project.yml`).
public enum MountwellIdentity {
    public static let name = "Mountwell"
    public static let slug = "mountwell"
    public static let teamID = "YOURTEAMID"
    public static let bundleID = "com.macloving.mountwell"
    public static let extensionBundleID = "com.macloving.mountwell.fileprovider"
    public static let appGroup = "group.com.macloving.mountwell"
    /// Keychain access group shared by the app and the File Provider extension.
    public static let keychainGroup = "\(teamID).com.macloving.mountwell.shared"
    public static let keychainService = "com.macloving.mountwell.connection"
    /// Darwin notification posted whenever a connection's status board changes.
    public static let statusNotification = "com.macloving.mountwell.status-changed"
    /// Darwin notification posted when the app changes the connection list or settings.
    public static let configNotification = "com.macloving.mountwell.config-changed"
    /// Darwin notification the app posts to ask every extension instance to retry now.
    public static let retryNotification = "com.macloving.mountwell.retry"
}
