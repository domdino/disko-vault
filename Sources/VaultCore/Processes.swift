import Foundation
import Security

/// A running process. The start time tells it from a later one given the same number.
public struct ProcessRef: Codable, Hashable, Sendable {
    public let pid: Int32
    public let started: UInt64
}

/// What the kernel answers about other processes, with no special permission.
public enum Processes {
    public static func all() -> [Int32] {
        let expected = proc_listallpids(nil, 0)
        guard expected > 0 else { return [] }
        var pids = [Int32](repeating: 0, count: Int(expected) + 128)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<Int32>.stride))
        return pids.prefix(max(0, Int(count))).filter { $0 > 0 }
    }

    /// Nil for another user's process, or one that has ended.
    public static func reference(_ pid: Int32) -> ProcessRef? {
        var info = proc_bsdinfo()
        let size = Int32(MemoryLayout<proc_bsdinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, size) == size else { return nil }
        return ProcessRef(pid: pid, started: info.pbi_start_tvsec * 1_000_000 + info.pbi_start_tvusec)
    }

    static func parent(_ pid: Int32) -> Int32? {
        var info = proc_bsdshortinfo()
        let size = Int32(MemoryLayout<proc_bsdshortinfo>.size)
        guard proc_pidinfo(pid, PROC_PIDT_SHORTBSDINFO, 0, &info, size) == size else { return nil }
        return Int32(bitPattern: info.pbsi_ppid)
    }

    public static func path(_ pid: Int32) -> String? {
        var buffer = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        let length = proc_pidpath(pid, &buffer, UInt32(buffer.count))
        return length > 0 ? String(decoding: buffer.prefix(Int(length)), as: UTF8.self) : nil
    }
}

/// Works out which app a process belongs to.
public final class AppIdentifier {
    public struct Found: Hashable, Sendable {
        public let app: AppIdentity
        public let tool: String?
    }

    private var known: [ProcessRef: Found] = [:]
    public init() {}

    public func identify(_ process: ProcessRef) -> Found? {
        guard process.started != 0 else { return nil }   // it had already ended
        if let found = known[process] { return found }
        guard let path = Processes.path(process.pid) else { return nil }
        let found = work(out: process.pid, path)
        if known.count > 4000 { known.removeAll() }
        known[process] = found
        return found
    }

    private func work(out pid: Int32, _ path: String) -> Found {
        if let app = Self.app(pid: pid, path) { return Found(app: app, tool: nil) }
        // A command-line tool belongs to the app that started it: allowing
        // "cat" would allow everybody who can type.
        let tool = (path as NSString).lastPathComponent
        var current = pid
        for _ in 0..<16 {
            guard let parent = Processes.parent(current), parent > 1 else { break }
            if let parentPath = Processes.path(parent), let app = Self.app(pid: parent, parentPath) {
                return Found(app: app, tool: tool)
            }
            current = parent
        }
        return Found(app: Self.standalone(pid: pid, path), tool: nil)
    }

    /// The outermost app a program sits in: a browser's helper is the browser.
    static func bundlePath(_ path: String) -> String? {
        guard let range = path.range(of: ".app/Contents/") else { return nil }
        let bundle = String(path[..<range.lowerBound]) + ".app"
        // Python is packed as an app inside a framework. It is still a tool:
        // allowing it would allow every script there is.
        return isDeveloperTool(path) || bundle.contains(".framework/") ? nil : bundle
    }

    /// Something from Apple's developer tools, on their own or inside Xcode.
    static func isDeveloperTool(_ path: String) -> Bool {
        path.hasPrefix("/Library/Developer/") || path.contains(".app/Contents/Developer/")
    }

    private static func app(pid: Int32, _ path: String) -> AppIdentity? {
        guard let bundle = bundlePath(path) else { return nil }
        let inside = Signature(pid: pid)
        let outside = Signature(path: bundle)
        // A program somebody dropped into another app's folder is not that app.
        guard let inside, let outside, inside.sameSigner(as: outside) else {
            return path.hasPrefix(bundle + "/Contents/MacOS/") ? standalone(pid: pid, path, name: appName(bundle)) : nil
        }
        return AppIdentity(key: outside.key, name: appName(bundle), path: bundle)
    }

    private static func standalone(pid: Int32, _ path: String, name: String? = nil) -> AppIdentity {
        AppIdentity(key: Signature(pid: pid)?.key ?? "path:\(path)",
                    name: name ?? (path as NSString).lastPathComponent, path: path)
    }

    private static func appName(_ bundle: String) -> String {
        let name = FileManager.default.displayName(atPath: bundle)
        return name.hasSuffix(".app") ? String(name.dropLast(4)) : name
    }
}

/// The parts of a code signature that say who made a program.
struct Signature: Equatable {
    let identifier: String
    let team: String?
    let isApple: Bool
    let hash: String

    /// Ad-hoc signatures name nobody, so those programs are known by their
    /// exact code: a changed one has to be allowed again.
    var key: String {
        if isApple { return "apple:\(identifier)" }
        if let team { return "team:\(team):\(identifier)" }
        return "code:\(hash)"
    }

    func sameSigner(as other: Signature) -> Bool {
        if isApple || other.isApple { return isApple && other.isApple }
        if team != nil || other.team != nil { return team == other.team }
        return hash == other.hash
    }

    init?(pid: Int32) {
        var code: SecCode?
        guard SecCodeCopyGuestWithAttributes(nil, [kSecGuestAttributePid: pid] as CFDictionary, [], &code) == errSecSuccess,
              let code, SecCodeCheckValidity(code, [], nil) == errSecSuccess else { return nil }
        var fixed: SecStaticCode?
        guard SecCodeCopyStaticCode(code, [], &fixed) == errSecSuccess, let fixed else { return nil }
        self.init(fixed)
    }

    init?(path: String) {
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(URL(fileURLWithPath: path) as CFURL, [], &code) == errSecSuccess,
              let code else { return nil }
        self.init(code)
    }

    private init?(_ code: SecStaticCode) {
        var raw: CFDictionary?
        guard SecCodeCopySigningInformation(code, SecCSFlags(rawValue: kSecCSSigningInformation), &raw) == errSecSuccess,
              let info = raw as? [String: Any],
              let identifier = info[kSecCodeInfoIdentifier as String] as? String,
              let unique = info[kSecCodeInfoUnique as String] as? Data else { return nil }
        self.identifier = identifier
        hash = unique.map { String(format: "%02x", $0) }.joined()
        isApple = Self.meets(code, "anchor apple")
        // The team counts only with a certificate Apple issued behind it.
        team = Self.meets(code, "anchor apple generic") ? info[kSecCodeInfoTeamIdentifier as String] as? String : nil
    }

    private static func meets(_ code: SecStaticCode, _ text: String) -> Bool {
        var requirement: SecRequirement?
        guard SecRequirementCreateWithString(text as CFString, [], &requirement) == errSecSuccess else { return false }
        // The signature and who issued it; reading every file of a large app takes seconds.
        let flags = SecCSFlags(rawValue: kSecCSDoNotValidateExecutable | kSecCSDoNotValidateResources)
        return SecStaticCodeCheckValidity(code, flags, requirement) == errSecSuccess
    }
}
