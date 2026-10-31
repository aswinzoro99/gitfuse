/// A git release number (`2.54.0`). Only the numeric part takes part in comparisons.
public struct GitVersion: Comparable, Hashable, Sendable, CustomStringConvertible {
    public var major: Int
    public var minor: Int
    public var patch: Int

    public init(_ major: Int, _ minor: Int, _ patch: Int = 0) {
        self.major = major
        self.minor = minor
        self.patch = patch
    }

    /// The oldest git GitFuse runs with.
    ///
    /// 2.38 brings `merge-tree --write-tree` (conflict pre-checks without touching the working tree) and is older
    /// than Apple Git 2.39.5 from Xcode 16's command line tools, the oldest git a macOS 15 Mac realistically has.
    /// Features from newer releases must check `GitInstallation.version` before use.
    public static let minimumSupported = GitVersion(2, 38, 0)

    /// Parses the output of `git --version`, e.g. `git version 2.54.0 (Apple Git-157)` or `git version 2.45.1.windows.1`.
    ///
    /// `git --version` has no machine-readable form, so this is the one place GitFuse reads git's human-readable text.
    public init?(versionOutput: String) {
        guard let match = versionOutput.firstMatch(of: /git version (\d+)\.(\d+)(?:\.(\d+))?/),
              let major = Int(match.1), let minor = Int(match.2)
        else { return nil }
        self.init(major, minor, match.3.flatMap { Int($0) } ?? 0)
    }

    public var description: String { "\(major).\(minor).\(patch)" }

    public static func < (lhs: GitVersion, rhs: GitVersion) -> Bool {
        (lhs.major, lhs.minor, lhs.patch) < (rhs.major, rhs.minor, rhs.patch)
    }
}
