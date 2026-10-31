import Foundation

public enum FilePaths {
    /// The real path with symlinks resolved, as git reports it (`/private/var/…` for `/var/…`).
    ///
    /// `URL.resolvingSymlinksInPath()` strips `/private` from such paths, so it can't be compared with git's output.
    /// Returns the standardized input when the path doesn't exist.
    public static func canonical(_ url: URL) -> URL {
        guard let resolved = realpath(url.path, nil) else { return url.standardizedFileURL }
        defer { free(resolved) }
        return URL(filePath: String(cString: resolved), directoryHint: url.hasDirectoryPath ? .isDirectory : .inferFromPath)
    }

    /// `~/Work/android-app` for paths inside the home folder.
    public static func abbreviatingHome(_ path: String) -> String {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }

    /// `child` relative to `root` (`libs/core`), or nil when `child` isn't inside `root`. Empty for `root` itself.
    public static func relativePath(of child: String, in root: String) -> String? {
        let root = root.hasSuffix("/") ? String(root.dropLast()) : root
        if child == root { return "" }
        guard child.hasPrefix(root + "/") else { return nil }
        return String(child.dropFirst(root.count + 1))
    }
}
