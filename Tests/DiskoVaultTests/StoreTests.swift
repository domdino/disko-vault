import AppKit
import Foundation
import Testing
@testable import DiskoVault
@testable import VaultCore

/// The whole path, with a real program and no windows: it opens a file, the
/// store hears of it, and the user's answer reaches the program.
@MainActor @Suite(.serialized) struct StoreTests {
    final class World {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("vault-store-\(UUID().uuidString)")
        let watch: WatchedFolder
        let store: VaultStore
        var asked: [(event: AccessEvent, answer: (AccessChoice) -> Void)] = []
        var told: [String] = []

        @MainActor init(pausing: Bool) throws {
            let folder = root.appendingPathComponent("watched")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try Data("x".utf8).write(to: folder.appendingPathComponent("a.txt"))
            var watch = WatchedFolder.forItem(at: folder)
            watch.pausesApps = pausing
            self.watch = watch
            let files = ConfigStore(directory: root.appendingPathComponent("settings"))
            var config = VaultConfig()
            config.watches = [watch]
            try files.save(config)
            store = VaultStore(files: files)
            store.askAccess = { [unowned self] event, _, answer in asked.append((event, answer)) }
            store.tellAccess = { [unowned self] title, body, _, _ in told.append("\(title): \(body)") }
            store.start()
        }

        /// Reads one file after another until it is told to stop.
        func reader() throws -> Process {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            process.arguments = ["-I", "-c", "import sys,time\nwhile True:\n  f=open(sys.argv[1]); time.sleep(.3); f.close()", watch.path + "/a.txt"]
            try process.run()
            return process
        }

        deinit { try? FileManager.default.removeItem(at: root) }
    }

    private func until(_ seconds: Double = 5, _ done: () -> Bool) async -> Bool {
        let end = Date() + seconds
        while Date() < end { if done() { return true }; try? await Task.sleep(for: .milliseconds(25)) }
        return done()
    }

    private func isStopped(_ process: Process) -> Bool {
        var info = proc_bsdshortinfo()
        _ = proc_pidinfo(process.processIdentifier, PROC_PIDT_SHORTBSDINFO, 0, &info, Int32(MemoryLayout<proc_bsdshortinfo>.size))
        return info.pbsi_status == UInt32(SSTOP)
    }

    @Test func pausesAsksAndLetsGo() async throws {
        let world = try World(pausing: true)
        defer { world.store.stop() }
        #expect(await until { !world.store.watchPaths.isEmpty })
        let reader = try world.reader()
        defer { reader.terminate() }
        #expect(await until { !world.asked.isEmpty })
        #expect(isStopped(reader))
        try #require(!world.asked.isEmpty)
        world.asked[0].answer(.awhile)
        #expect(!isStopped(reader))
        // Ten minutes means ten minutes: its next files don't stop it again.
        try await Task.sleep(for: .seconds(1.5))
        #expect(!isStopped(reader) && world.asked.count == 1)
        #expect(world.store.activity.contains { $0.paused && $0.access == .read })
    }

    @Test func quittingEndsItAndKeepsItOut() async throws {
        let world = try World(pausing: true)
        defer { world.store.stop() }
        #expect(await until { !world.store.watchPaths.isEmpty })
        let reader = try world.reader()
        defer { if reader.isRunning { reader.terminate() } }
        #expect(await until { !world.asked.isEmpty })
        try #require(!world.asked.isEmpty)
        // Who it is comes from whatever ran these tests, so only the tool is ours to end.
        let app = world.asked[0].event.app
        world.asked[0].answer(.quit)
        #expect(await until { !reader.isRunning })
        #expect(world.store.watch(world.watch.id)?.rule(for: app)?.permission == .nothing)
    }

    @Test func aWriteOnlyAppThatReadsIsReported() async throws {
        let world = try World(pausing: false)
        defer { world.store.stop() }
        #expect(await until { !world.store.watchPaths.isEmpty })
        let reader = try world.reader()
        defer { reader.terminate() }
        #expect(await until { world.told.count == 1 })
        #expect(world.told.first?.hasPrefix("New app in “watched”") == true)
        let app = try #require(world.store.activity.first { $0.verdict == .newApp }?.app)
        world.store.setRule(.writeOnly, app: app, watchID: world.watch.id)
        #expect(await until { world.told.count == 2 })
        #expect(world.told.last?.contains("You set it to: write only.") == true)
        world.store.setRule(.readOnly, app: app, watchID: world.watch.id)
        try await Task.sleep(for: .seconds(1.5))
        #expect(world.told.count == 2 && !isStopped(reader))
    }

    @Test func nothingStaysFrozenWhenItQuits() async throws {
        let world = try World(pausing: true)
        #expect(await until { !world.store.watchPaths.isEmpty })
        let reader = try world.reader()
        defer { reader.terminate() }
        #expect(await until { isStopped(reader) })
        world.store.stop()
        #expect(!isStopped(reader))
    }
}
