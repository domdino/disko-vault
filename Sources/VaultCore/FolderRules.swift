import Foundation

/// Which folders may be sealed, and what a vault may be called.
public enum FolderRules {
    /// A vault's name becomes a file name, so it can hold no path.
    public static func cleanName(_ raw: String) -> String? {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.utf8.count <= 200, !name.hasPrefix("."),
              !name.contains("/"), !name.contains(":"),
              !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) })
        else { return nil }
        return name
    }

    /// Why this folder must not be sealed, or nil. Sealing removes the original,
    /// so the wrong choice here would take a home folder or a system apart.
    public static func refusal(toSeal url: URL, home: URL = FileManager.default.homeDirectoryForCurrentUser) -> String? {
        let path = canonical(url.path)
        let homePath = canonical(home.path)
        if path == homePath || isInside(homePath, root: path) {
            return "That holds your whole home folder. Choose a folder inside it."
        }
        if ["Library", "Applications", "Desktop", "Documents", "Downloads", "Movies", "Music", "Pictures", "Public"]
            .contains(where: { path == homePath + "/" + $0 }) {
            return "macOS needs that folder to stay where it is. Choose a folder inside it."
        }
        if isInside(path, root: homePath + "/Library") {
            return "Apps keep their own files there. Sealing it would break them."
        }
        for root in ["/System", "/usr", "/bin", "/sbin", "/private", "/Library", "/Applications", "/opt", "/cores"]
        where path == root || isInside(path, root: root) {
            // Temporary folders live under /private and are ordinary folders.
            if isInside(path, root: "/private/var/folders") || isInside(path, root: "/private/tmp") { continue }
            return "That belongs to macOS or to your apps and can't be sealed."
        }
        let parts = path.split(separator: "/")
        if parts.count <= 1 || (parts.count == 2 && parts[0] == "Volumes") {
            return "That is a whole drive. Choose a folder on it."
        }
        return nil
    }

    /// The path the kernel reports: links followed, no trailing slash.
    public static func canonical(_ path: String) -> String {
        guard let real = realpath(path, nil) else {
            return path.count > 1 && path.hasSuffix("/") ? String(path.dropLast()) : path
        }
        defer { free(real) }
        return String(cString: real)
    }

    /// True for something under `root`, never for `root` itself or a sibling
    /// whose name only starts the same way.
    public static func isInside(_ path: String, root: String) -> Bool {
        root == "/" ? path != "/" : path.hasPrefix(root + "/")
    }
}
