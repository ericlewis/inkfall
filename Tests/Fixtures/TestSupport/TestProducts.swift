import Foundation

public enum TestProducts {
    private final class BundleAnchor {}

    /// Directory containing built SwiftPM executables alongside the test bundle.
    public static var buildDirectory: URL {
        Bundle(for: BundleAnchor.self).bundleURL.deletingLastPathComponent()
    }

    public static func executable(_ name: String) -> URL {
        buildDirectory.appendingPathComponent(name)
    }
}
