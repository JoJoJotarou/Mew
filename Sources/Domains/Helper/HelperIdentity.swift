/// Canonical bundle, Mach service, and LaunchDaemon identifiers shared between the app and the root helper.
public enum HelperIdentity {
    public static let appBundleIdentifier = "io.github.jojojotarou.mew"
    public static let machServiceName = "io.github.jojojotarou.mew.network-helper"
    public static let launchDaemonPlistName = "io.github.jojojotarou.mew.network-helper.plist"
    public static let helperRelativePath = "Contents/Helpers/network-helper"
    public static let protocolVersion = 1
}
