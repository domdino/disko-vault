import Foundation
import Testing
@testable import VaultCore

private let backup = AppIdentity(key: "team:AAAA:com.example.backup", name: "Backup", path: "/Applications/Backup.app")
private let finder = AppIdentity(key: "apple:com.apple.finder", name: "Finder", path: "/System/Library/CoreServices/Finder.app")

@Suite struct RuleTests {
    /// Every permission against every kind of access.
    @Test func permissions() {
        let table: [(AppPermission, AccessSet, Bool)] = [
            (.readAndWrite, .read, true), (.readAndWrite, .write, true), (.readAndWrite, [.read, .write], true),
            (.readOnly, .read, true), (.readOnly, .write, false), (.readOnly, [.read, .write], false),
            (.writeOnly, .read, false), (.writeOnly, .write, true), (.writeOnly, [.read, .write], false),
            (.nothing, .read, false), (.nothing, .write, false), (.nothing, [.read, .write], false)
        ]
        for (permission, access, fine) in table {
            var watch = WatchedFolder(name: "D", path: "/D")
            watch.setRule(permission, for: backup)
            #expect(WatchEngine.verdict(watch, app: backup, access: access) == (fine ? .allowed : .againstRule), "\(permission) \(access.verb)")
        }
    }

    @Test func systemVisitorsAreLeftOutButNotToolsOrImpostors() {
        var watch = WatchedFolder(name: "D", path: "/D")
        #expect(WatchEngine.verdict(watch, app: finder, access: .read) == .system)
        #expect(WatchEngine.verdict(watch, app: finder, tool: "cat", access: .read) == .newApp)
        let impostor = AppIdentity(key: "code:abcd", name: "Finder", path: "/tmp/Finder.app")
        #expect(WatchEngine.verdict(watch, app: impostor, access: .read) == .newApp)
        watch.setRule(.nothing, for: finder)
        #expect(WatchEngine.verdict(watch, app: finder, access: .read) == .againstRule)
        watch.setRule(nil, for: finder)
        watch.ignoresSystem = false
        #expect(WatchEngine.verdict(watch, app: finder, access: .read) == .newApp)
    }

    @Test func oneNoticeThenQuietThenAgain() {
        var engine = WatchEngine()
        var watch = WatchedFolder(name: "D", path: "/D", pausesApps: true)
        let start = Date(timeIntervalSince1970: 1_000_000)
        func visit(_ after: Double, _ access: AccessSet = .read, _ file: String = "/D/a") -> WatchEngine.Outcome? {
            engine.handle(AccessEvent(watchID: watch.id, app: backup, access: access, files: [file], date: start + after), in: watch)
        }
        #expect(visit(0)?.notify == true)
        #expect(visit(1, .read, "/D/b")?.notify == false)
        #expect(visit(1)?.pause == true)               // still stopped, only not announced again
        #expect(visit(2, .write)?.notify == true)      // a reader that starts writing is news
        #expect(visit(601)?.notify == true)
        #expect(engine.activity.contains { $0.fileCount == 2 && $0.access == .read })

        watch.setRule(.readOnly, for: backup)
        let allowed = visit(602)
        #expect(allowed?.notify == false && allowed?.pause == false && allowed?.entry.verdict == .allowed)
        watch.enabled = false
        #expect(visit(603) == nil)
    }

    @Test func aFileOpenedAgainIsCountedOnce() {
        var engine = WatchEngine()
        let watch = WatchedFolder(name: "D", path: "/D"), files = (0..<40).map { "/D/\($0)" }, now = Date()
        for n in 0..<3 {
            _ = engine.handle(AccessEvent(watchID: watch.id, app: backup, access: .read, files: files, date: now + Double(n)), in: watch)
        }
        #expect(engine.activity.map(\.fileCount) == [40])
        #expect(engine.activity[0].files.count == 12)
    }

    @Test func activityIsCapped() {
        var engine = WatchEngine()
        let watch = WatchedFolder(name: "D", path: "/D")
        for n in 0..<(WatchEngine.keptEntries + 50) {
            _ = engine.handle(AccessEvent(watchID: watch.id, app: AppIdentity(key: "code:\(n)", name: "\(n)", path: ""),
                                          access: .read, files: ["/D/a"], date: Date()), in: watch)
        }
        #expect(engine.activity.count == WatchEngine.keptEntries)
        #expect(engine.activity.first?.app.name == "\(WatchEngine.keptEntries + 49)")
    }

    @Test func aDriveIsFoundUnderAnotherName() {
        let watch = WatchedFolder(name: "Footage", path: "/Volumes/Drive/Footage", volumeUUID: "U1", pathOnVolume: "Footage")
        #expect(watch.currentPath(volumes: ["U1": "/Volumes/Drive 1"]) == "/Volumes/Drive 1/Footage")
        #expect(watch.currentPath(volumes: ["U2": "/Volumes/Drive"]) == nil)
    }

    @Test func bookkeepingIsNotAChange() {
        #expect(ChangeStream.isBookkeeping("/Volumes/D/.Spotlight-V100/x"))
        #expect(ChangeStream.isBookkeeping("/Volumes/D/a/.DS_Store"))
        #expect(!ChangeStream.isBookkeeping("/Volumes/D/a/b.mov"))
    }
}

@Suite struct IdentityTests {
    @Test func helpersBelongToTheOutermostApp() {
        #expect(AppIdentifier.bundlePath("/Applications/B.app/Contents/Frameworks/H.app/Contents/MacOS/H") == "/Applications/B.app")
        #expect(AppIdentifier.bundlePath("/usr/bin/cat") == nil)
        #expect(AppIdentifier.bundlePath("/Applications/Xcode.app/Contents/MacOS/Xcode") == "/Applications/Xcode.app")
    }

    /// Python is an app bundle on disk, in all three places it comes from. Taken
    /// for one, a script would be "Xcode" or "Python" and share its permission.
    @Test(arguments: [
        "/Applications/Xcode.app/Contents/Developer/Library/Frameworks/Python3.framework/Versions/3.9/Resources/Python.app/Contents/MacOS/Python",
        "/Library/Developer/CommandLineTools/Library/Frameworks/Python3.framework/Versions/3.9/Resources/Python.app/Contents/MacOS/Python",
        "/opt/homebrew/Cellar/python@3.13/3.13.1/Frameworks/Python.framework/Versions/3.13/Resources/Python.app/Contents/MacOS/Python"
    ])
    func aScriptIsNotTheAppItsLanguageCameIn(_ path: String) {
        #expect(AppIdentifier.bundlePath(path) == nil)
        if !path.hasPrefix("/opt") {
            #expect(PauseKeeper.mayPause(AppIdentity(key: "apple:com.apple.python3", name: "Python", path: path), tool: nil))
        }
    }

    @Test func applesOwnToolsAreKnownBySignature() throws {
        let cat = try #require(Signature(path: "/bin/cat"))
        #expect(cat.isApple && cat.key == "apple:com.apple.cat")
    }

    /// A copy signed by nobody, even under Apple's name, is not Apple's.
    @Test func aBorrowedNameIsNotTrusted() throws {
        let scratch = try Scratch()
        let fake = scratch.url.appendingPathComponent("fake")
        try FileManager.default.copyItem(at: URL(fileURLWithPath: "/bin/cat"), to: fake)
        let sign = Process()
        sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        sign.arguments = ["-f", "-s", "-", "-i", "com.apple.finder", fake.path]
        sign.standardError = FileHandle.nullDevice
        try sign.run(); sign.waitUntilExit()
        let signature = try #require(Signature(path: fake.path))
        #expect(!signature.isApple && signature.key.hasPrefix("code:"))
    }
}

/// Collects what the watcher reports.
private final class Heard: @unchecked Sendable {
    private let lock = NSLock()
    private var events: [AccessEvent] = []
    func add(_ event: AccessEvent) { lock.withLock { events.append(event) } }
    var all: [AccessEvent] { lock.withLock { events } }
    func wait(_ seconds: Double, until done: ([AccessEvent]) -> Bool) -> Bool {
        let end = Date() + seconds
        while Date() < end { if done(all) { return true }; usleep(20_000) }
        return done(all)
    }
}

private func python(_ code: String, _ arguments: String...) throws -> Process {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    process.arguments = ["-I", "-c", code] + arguments
    try process.run()
    return process
}

/// The same, and back once it says it has begun: starting Python can take
/// seconds on a slow Mac, and that isn't what is being timed.
private func begun(_ code: String, _ arguments: String...) throws -> Process {
    let process = Process(), pipe = Pipe()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
    process.arguments = ["-I", "-c", code] + arguments
    process.standardOutput = pipe
    try process.run()
    _ = pipe.fileHandleForReading.availableData
    return process
}

/// Other processes really opening files, seen by the real watcher.
@Suite(.serialized) struct WatcherTests {
    private func watching(_ folder: URL) -> (AccessWatcher, Heard, UUID) {
        let heard = Heard(), id = UUID()
        let watcher = AccessWatcher { heard.add($0) }
        watcher.watch([(WatchedFolder(id: id, name: "w", path: folder.path), FolderRules.canonical(folder.path))])
        usleep(600_000)
        return (watcher, heard, id)
    }

    @Test func tellsReadingFromWriting() throws {
        let scratch = try Scratch()
        let folder = try scratch.folder("w", files: ["in.txt": "x"]), beside = try scratch.folder("w2", files: ["in.txt": "x"])
        let (watcher, heard, id) = watching(folder)
        defer { watcher.watch([]) }
        let reader = try begun("import sys,time; f=open(sys.argv[1]); g=open(sys.argv[2]); print('go',flush=True); time.sleep(2)",
                                folder.path + "/in.txt", beside.path + "/in.txt")
        #expect(heard.wait(3) { $0.contains { $0.access == .read && $0.pids == [reader.processIdentifier] } })
        reader.waitUntilExit()
        let writer = try begun("import sys,time; f=open(sys.argv[1],'w'); print('go',flush=True); time.sleep(2)", folder.path + "/out.txt")
        #expect(heard.wait(3) { $0.contains { $0.access == .write && $0.pids == [writer.processIdentifier] } })
        writer.waitUntilExit()
        #expect(heard.all.allSatisfy { $0.watchID == id && !$0.files.contains { $0.contains("/w2/") } })
        // The writer was seen, so its change is not reported a second time as nobody's.
        #expect(!heard.all.contains { $0.app.isUnseen && $0.files.contains { $0.hasSuffix("/out.txt") } })
    }

    /// macOS often tells of a change before the next look. The app that made it
    /// is still writing then, so it is named, and nobody else is blamed.
    @Test func aWriterIsNotAlsoReportedAsNobody() throws {
        let scratch = try Scratch()
        let worlds = try (0..<10).map { watching(try scratch.folder("n\($0)", files: [:])) }
        defer { worlds.forEach { $0.0.watch([]) } }
        let writers = try (0..<10).map { n in
            usleep(50_000)   // so they fall all over the half second between looks
            return try python("import sys,time; f=open(sys.argv[1],'w'); time.sleep(2)", scratch.url.appendingPathComponent("n\(n)/out.txt").path)
        }
        writers.forEach { $0.waitUntilExit() }
        for (_, heard, _) in worlds {
            #expect(heard.all.contains { !$0.app.isUnseen && $0.access == .write })
            #expect(!heard.all.contains { $0.app.isUnseen })
        }
    }

    /// Idle processes aren't asked twice. What they hold must not be lost by it,
    /// nor kept once they are gone, and another folder is a new question.
    @Test func anIdleProcessIsStillKnownToHoldItsFile() throws {
        let scratch = try Scratch()
        let one = FolderRules.canonical(try scratch.folder("one", files: ["a": "x"]).path)
        let two = FolderRules.canonical(try scratch.folder("two", files: ["b": "x"]).path)
        let holder = try begun("import sys,time; f=open(sys.argv[1]); g=open(sys.argv[2]); print('go',flush=True); time.sleep(60)", one + "/a", two + "/b")
        defer { if holder.isRunning { holder.terminate() } }
        func held(_ found: Set<OpenFile>) -> Set<String> { Set(found.filter { $0.process.pid == holder.processIdentifier }.map(\.path)) }
        var scanner = OpenFileScanner()
        for _ in 0..<70 { #expect(held(scanner.scan(roots: [one])) == [one + "/a"]) }
        #expect(held(scanner.scan(roots: [two])) == [two + "/b"])
        #expect(held(scanner.scan(roots: [one, two])).count == 2)
        // Waking up for one more file is enough to be asked again.
        let late = try begun("import sys,time; print('go',flush=True); time.sleep(1); f=open(sys.argv[1]); time.sleep(60)", one + "/a")
        defer { late.terminate() }
        #expect(!scanner.scan(roots: [one]).contains { $0.process.pid == late.processIdentifier })
        usleep(300_000); _ = scanner.scan(roots: [one]); sleep(2)
        #expect(scanner.scan(roots: [one]).contains { $0.process.pid == late.processIdentifier })
        holder.terminate(); holder.waitUntilExit()
        #expect(held(scanner.scan(roots: [one, two])).isEmpty)
    }

    @Test func aProcessThatEndsDuringTheLookIsNotAStranger() {
        let known = OpenFile(process: ProcessRef(pid: 7, started: 5), path: "/w/a", access: .write)
        let ended = OpenFile(process: ProcessRef(pid: 7, started: 0), path: "/w/a", access: .write)
        let other = OpenFile(process: ProcessRef(pid: 8, started: 0), path: "/w/a", access: .write)
        #expect(AccessWatcher.new([ended, other], since: [known]) == [other])
    }

    /// An allowed app may open files all day at the slow pace. The quick one is
    /// for an app that has no rule, or breaks the one it has.
    @Test func onlyAnAppThatIsNotAllowedQuickensThePace() throws {
        let scratch = try Scratch()
        let folder = try scratch.folder("p", files: ["a.txt": "x"])
        let path = FolderRules.canonical(folder.path)
        let reader = try python("import sys,time\nwhile True:\n  f=open(sys.argv[1]); time.sleep(.6); f.close(); time.sleep(.6)", path + "/a.txt")
        defer { reader.terminate() }
        usleep(400_000)
        let process = try #require(Processes.reference(reader.processIdentifier))
        let app = try #require(AppIdentifier().identify(process)?.app)
        var watch = WatchedFolder(name: "p", path: path)
        watch.setRule(.readOnly, for: app)

        let heard = Heard()
        let watcher = AccessWatcher { heard.add($0) }
        defer { watcher.watch([]) }
        watcher.watch([(watch, path)])
        #expect(heard.wait(6) { $0.count >= 2 })
        #expect(!watcher.isBusy)

        watch.setRule(.writeOnly, for: app)
        watcher.watch([(watch, path)])
        let before = heard.all.count
        #expect(heard.wait(6) { $0.count > before + 1 })
        #expect(watcher.isBusy)
    }

    /// A program going through a folder of small files, as a harvester does.
    @Test func catchesAHarvesterGoingThroughAFolder() throws {
        let scratch = try Scratch()
        let folder = try scratch.folder("h")
        for n in 0..<3000 { try Data(count: 20_000).write(to: folder.appendingPathComponent("\(n).jpg")) }
        let (watcher, heard, _) = watching(folder)
        defer { watcher.watch([]) }
        let harvester = try begun("""
            import os,sys,hashlib,time
            print('go',flush=True)
            end=time.time()+3
            while time.time()<end:
                for n in os.listdir(sys.argv[1]):
                    with open(os.path.join(sys.argv[1],n),'rb') as f: hashlib.sha256(f.read()).digest()
                    if time.time()>end: break
            """, folder.path)
        let started = Date()
        let caught = heard.wait(4) { $0.contains { $0.pids.contains(harvester.processIdentifier) } }
        print("harvester caught:", caught, "after", Date().timeIntervalSince(started), "s")
        harvester.waitUntilExit()
        #expect(caught)
    }

    @Test func aChangeTooQuickToAttributeIsStillReported() throws {
        let scratch = try Scratch()
        let folder = try scratch.folder("q", files: ["gone.txt": "x"])
        let (watcher, heard, _) = watching(folder)
        defer { watcher.watch([]) }
        try python("import os,sys; os.unlink(sys.argv[1])", folder.path + "/gone.txt").waitUntilExit()
        #expect(heard.wait(6) { $0.contains { $0.app.isUnseen && $0.access == .write } })
    }

    @Test func pausesAndResumesARealProcess() throws {
        let scratch = try Scratch()
        let process = try python("import time; time.sleep(30)")
        defer { process.terminate() }
        usleep(200_000)
        func stopped() -> Bool {
            var info = proc_bsdshortinfo()
            _ = proc_pidinfo(process.processIdentifier, PROC_PIDT_SHORTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdshortinfo>.size))
            return info.pbsi_status == UInt32(SSTOP)
        }
        let keeper = PauseKeeper(directory: scratch.url)
        #expect(keeper.pause(process.processIdentifier) && stopped())
        // Disko Vault crashed here: the next launch lets the app go.
        PauseKeeper(directory: scratch.url).recover()
        #expect(!stopped())
        #expect(keeper.pause(process.processIdentifier) && stopped())
        keeper.resumeAll()
        #expect(!stopped())
        #expect(!keeper.pause(getpid()) && !keeper.pause(1))
    }

    @Test func systemAppsAreNeverPaused() {
        #expect(!PauseKeeper.mayPause(finder, tool: nil))
        #expect(PauseKeeper.mayPause(backup, tool: nil))
        #expect(PauseKeeper.mayPause(AppIdentity(key: "apple:com.apple.cat", name: "cat", path: "/bin/cat"), tool: nil))
        #expect(!PauseKeeper.mayPause(.unseen, tool: nil))
    }
}
