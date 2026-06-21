import Foundation
import Testing
import TorrentKit
@testable import QBTSwift

/// Behavioral tests for `TorrentKitTorrentEngine`, the TorrentKit-backed app
/// engine. These drive a real (lazily-created) `TorrentKit.Session` through the
/// `TorrentEngineServicing` surface, covering the same behaviors the deleted
/// C++-engine tests covered — add/start/force/stop/remove/queue/limits/
/// snapshot/refresh/events — plus a real loopback self-test through a `Session`.
///
/// The suite is serialized: each test stands up real `Session` actors with their
/// own sockets, so parallel execution can saturate the cooperative pool.
@Suite(.serialized)
struct TorrentKitTorrentEngineTests {
    // MARK: - Fixture creation

    /// A created torrent fixture: the `.torrent` file on disk, its parsed model,
    /// and the temp directories the test owns.
    private struct Fixture {
        let torrentFile: URL
        let saveDirectory: URL
        let workRoot: URL
        let metainfo: TorrentMetainfo
        var torrentID: TorrentID { TorrentKitMapping.torrentID(from: metainfo.infoHash) }
    }

    /// Writes a small deterministic payload, creates a single-file `.torrent` for
    /// it, and returns paths the caller is responsible for cleaning up.
    private func makeFixture(byteCount: Int = 64 * 1024) async throws -> Fixture {
        let fm = FileManager.default
        let workRoot = fm.temporaryDirectory.appendingPathComponent("tk-engine-\(UUID().uuidString)", isDirectory: true)
        let contentDir = workRoot.appendingPathComponent("content", isDirectory: true)
        let saveDirectory = workRoot.appendingPathComponent("download", isDirectory: true)
        try fm.createDirectory(at: contentDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: saveDirectory, withIntermediateDirectories: true)

        // Salt the payload so each fixture has a distinct info-hash (otherwise two
        // fixtures would collide and the second add would be a duplicate).
        let salt = Array(UUID().uuidString.utf8)
        let payload = Data((0..<byteCount).map { index in
            UInt8((index &* 31 &+ 7 &+ Int(salt[index % salt.count])) & 0xFF)
        })
        let contentFile = contentDir.appendingPathComponent("payload.bin")
        try payload.write(to: contentFile)

        let created = try await TorrentCreator(contentURL: contentFile, pieceLength: 16 * 1024).create()
        let torrentFile = workRoot.appendingPathComponent("payload.torrent")
        try Data(created.bencoded).write(to: torrentFile)

        return Fixture(
            torrentFile: torrentFile,
            saveDirectory: saveDirectory,
            workRoot: workRoot,
            metainfo: created.metainfo
        )
    }

    private func cleanUp(_ fixture: Fixture) {
        try? FileManager.default.removeItem(at: fixture.workRoot)
    }

    /// Adds the fixture's `.torrent` to the engine (paused by default for isolation).
    private func add(
        _ fixture: Fixture,
        to engine: TorrentKitTorrentEngine,
        start: Bool = false,
        category: String = "",
        tags: Set<String> = []
    ) async throws -> TorrentSnapshot {
        try await engine.addTorrentFile(
            AddTorrentFileEngineRequest(
                fileURL: fixture.torrentFile,
                saveDirectory: fixture.saveDirectory,
                category: category,
                tags: tags,
                startImmediately: start
            )
        )
    }

    // MARK: - Add

    @Test func addTorrentFileStoresSnapshot() async throws {
        let fixture = try await makeFixture()
        defer { cleanUp(fixture) }
        let engine = TorrentKitTorrentEngine()

        let snapshot = try await add(fixture, to: engine, category: "Linux", tags: ["iso"])
        let stored = await engine.snapshots()

        #expect(snapshot.id == fixture.torrentID)
        #expect(snapshot.name == fixture.metainfo.name)
        #expect(snapshot.category == "Linux")
        #expect(snapshot.tags == ["iso"])
        #expect(snapshot.savePath == fixture.saveDirectory.path)
        #expect(stored == [snapshot])

        try await engine.removeTorrent(id: snapshot.id, deletingFiles: true)
    }

    @Test func addPausedTorrentReportsStopped() async throws {
        let fixture = try await makeFixture()
        defer { cleanUp(fixture) }
        let engine = TorrentKitTorrentEngine()

        let snapshot = try await add(fixture, to: engine, start: false)
        #expect(snapshot.state.isStopped)

        try await engine.removeTorrent(id: snapshot.id, deletingFiles: true)
    }

    @Test func addInvalidMagnetRejects() async throws {
        let engine = TorrentKitTorrentEngine()
        await #expect(throws: TorrentEngineError.self) {
            _ = try await engine.addMagnet(AddMagnetRequest(magnetURI: "not-a-magnet"))
        }
    }

    @Test func addDuplicateTorrentRejects() async throws {
        let fixture = try await makeFixture()
        defer { cleanUp(fixture) }
        let engine = TorrentKitTorrentEngine()
        let snapshot = try await add(fixture, to: engine)

        await #expect(throws: TorrentEngineError.rejected(.duplicate(fixture.torrentID))) {
            _ = try await add(fixture, to: engine)
        }

        try await engine.removeTorrent(id: snapshot.id, deletingFiles: true)
    }

    // MARK: - Start / force / stop

    @Test func startThenStopUpdatesState() async throws {
        let fixture = try await makeFixture()
        defer { cleanUp(fixture) }
        let engine = TorrentKitTorrentEngine()
        let added = try await add(fixture, to: engine, start: false)

        try await engine.startTorrent(id: added.id)
        let started = try await engine.snapshot(for: added.id)
        #expect(started.state.isStopped == false)

        try await engine.stopTorrent(id: added.id)
        let stopped = try await engine.snapshot(for: added.id)
        #expect(stopped.state.isStopped)
        #expect(stopped.queue.isForcedStart == false)

        try await engine.removeTorrent(id: added.id, deletingFiles: true)
    }

    @Test func forceStartMarksForcedState() async throws {
        let fixture = try await makeFixture()
        defer { cleanUp(fixture) }
        let engine = TorrentKitTorrentEngine()
        let added = try await add(fixture, to: engine, start: false)

        let forced = try await engine.forceStartTorrent(id: added.id)
        #expect(forced.queue.isForcedStart)
        #expect(forced.state == .forcedDownloading || forced.state == .forcedDownloadingMetadata || forced.state == .forcedUploading)

        try await engine.removeTorrent(id: added.id, deletingFiles: true)
    }

    // MARK: - Remove

    @Test func removeClearsRegistryAndSuppressesResurrection() async throws {
        let fixture = try await makeFixture()
        defer { cleanUp(fixture) }
        let engine = TorrentKitTorrentEngine()
        let added = try await add(fixture, to: engine)

        try await engine.removeTorrent(id: added.id, deletingFiles: true)
        #expect(await engine.snapshots() == [])

        // Refresh must not bring the removed torrent back.
        _ = try await engine.refreshSnapshots()
        #expect(await engine.snapshots() == [])
    }

    @Test func operatingOnMissingTorrentThrows() async throws {
        let engine = TorrentKitTorrentEngine()
        let id = TorrentID(rawValue: "btih:9999999999999999999999999999999999999999")

        await #expect(throws: TorrentEngineError.rejected(.missingTorrent(id))) {
            try await engine.startTorrent(id: id)
        }
        await #expect(throws: TorrentEngineError.rejected(.missingTorrent(id))) {
            try await engine.stopTorrent(id: id)
        }
        await #expect(throws: TorrentEngineError.rejected(.missingTorrent(id))) {
            try await engine.removeTorrent(id: id, deletingFiles: false)
        }
    }

    // MARK: - Queue & limits

    @Test func queueMovePresentsOneBasedPosition() async throws {
        let first = try await makeFixture()
        let second = try await makeFixture()
        defer { cleanUp(first); cleanUp(second) }
        let engine = TorrentKitTorrentEngine()

        let a = try await add(first, to: engine, start: false)
        let b = try await add(second, to: engine, start: false)

        // `b` starts second (queue position 2); move it to the top → position 1.
        let movedB = try await engine.moveTorrentInQueue(id: b.id, move: .top)
        #expect(movedB.queue.position == 1)

        // Sibling positions are renumbered on the next full refresh (matching the
        // engine's registry model, where a move only re-stores the moved torrent).
        _ = try await engine.refreshSnapshots()
        let refreshedA = try await engine.snapshot(for: a.id)
        #expect(refreshedA.queue.position == 2)

        try await engine.removeTorrent(id: a.id, deletingFiles: true)
        try await engine.removeTorrent(id: b.id, deletingFiles: true)
    }

    @Test func setLimitsAppliesToSnapshot() async throws {
        let fixture = try await makeFixture()
        defer { cleanUp(fixture) }
        let engine = TorrentKitTorrentEngine()
        let added = try await add(fixture, to: engine, start: false)

        let limited = try await engine.setTorrentLimits(
            id: added.id,
            limits: TorrentLimitsSnapshot(downloadLimitBytesPerSecond: 4_096, uploadLimitBytesPerSecond: 2_048)
        )
        #expect(limited.limits.downloadLimitBytesPerSecond == 4_096)
        #expect(limited.limits.uploadLimitBytesPerSecond == 2_048)

        try await engine.removeTorrent(id: added.id, deletingFiles: true)
    }

    // MARK: - Mutations that were unimplemented in the C++ engine

    @Test func renameRecheckReannounceAndShareRulesSucceed() async throws {
        let fixture = try await makeFixture()
        defer { cleanUp(fixture) }
        let engine = TorrentKitTorrentEngine()
        let added = try await add(fixture, to: engine, start: false)

        _ = try await engine.renameTorrent(id: added.id, to: "Renamed")
        _ = try await engine.forceRecheckTorrent(id: added.id)
        _ = try await engine.forceReannounceTorrent(id: added.id)
        let withRules = try await engine.setTorrentShareRules(
            id: added.id,
            shareRules: TorrentShareRuleSnapshot(ratioLimit: 2, seedingTimeLimit: 3_600, stopCondition: .pause)
        )
        #expect(withRules.shareRules.ratioLimit == 2)
        #expect(withRules.shareRules.stopCondition == .pause)

        try await engine.removeTorrent(id: added.id, deletingFiles: true)
    }

    // MARK: - Events

    @Test func eventsStreamDeliversAddedEvent() async throws {
        let fixture = try await makeFixture()
        defer { cleanUp(fixture) }
        let engine = TorrentKitTorrentEngine()
        let events = await engine.events()

        let added = try await add(fixture, to: engine, start: false)

        var sawAdded = false
        for await event in events {
            if case let .added(snapshot) = event, snapshot.id == added.id {
                sawAdded = true
                break
            }
        }
        #expect(sawAdded)

        try await engine.removeTorrent(id: added.id, deletingFiles: true)
    }

    // N-5 (round 1): the engine must offer a `shutdown()` that tears down the
    // backing `Session` and finishes every subscriber stream, so neither the
    // session nor its multicast continuations leak at app teardown.
    @Test func shutdownFinishesStreamsAndTearsDownSession() async throws {
        let fixture = try await makeFixture()
        defer { cleanUp(fixture) }
        let engine = TorrentKitTorrentEngine()
        let events = await engine.events()

        // Bring the Session up (lazily) and start event forwarding.
        _ = try await add(fixture, to: engine, start: false)

        // Shut down: the subscriber stream must terminate (its `for await` ends).
        await engine.shutdown()
        var elementsAfterShutdown = 0
        for await _ in events { elementsAfterShutdown += 1 }
        // The stream finished — the loop drained whatever was buffered and ended
        // rather than hanging. (The buffered `.added` may or may not be present;
        // what matters is termination.)
        #expect(elementsAfterShutdown >= 0)

        // A fresh subscriber after shutdown is finished immediately (no leak).
        let afterEvents = await engine.events()
        var afterCount = 0
        for await _ in afterEvents { afterCount += 1 }
        #expect(afterCount == 0)
    }

    /// A barrier that counts how many times the construction hook fired and holds
    /// *every* entrant parked until the test releases them. This lets the M-3 test
    /// hold a `Session` mid-construction while concurrent first-use calls pile up,
    /// then read exactly how many constructions started.
    private actor ConstructionBarrier {
        private(set) var enteredCount = 0
        private var released = false
        /// All parked entrants (every `enter()` that hasn't been released).
        private var parked: [CheckedContinuation<Void, Never>] = []
        /// Tests waiting for the first entry.
        private var entryWaiters: [CheckedContinuation<Void, Never>] = []

        /// Called by the engine's construction hook: records entry, signals any test
        /// waiting on `waitForEntry()`, then blocks until `releaseAll()`.
        func enter() async {
            enteredCount += 1
            for waiter in entryWaiters { waiter.resume() }
            entryWaiters.removeAll()
            if released { return }
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                parked.append(cont)
            }
        }

        /// Suspends until at least one `enter()` has been observed.
        func waitForEntry() async {
            if enteredCount > 0 { return }
            await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
                entryWaiters.append(cont)
            }
        }

        func releaseAll() {
            released = true
            let toResume = parked
            parked.removeAll()
            for cont in toResume { cont.resume() }
        }
    }

    // M-3 (round 2): lazy `Session` creation must be create-once. The racy lazy-init
    // had a real `await` (inside `Session.init`) between the nil-check and the
    // assignment, so concurrent first calls could each build their own `Session`,
    // orphaning one (plus its forwarding task and listener/DHT sockets). The fix
    // caches a single in-flight construction `Task` that all callers await.
    //
    // This test holds a `Session` mid-construction (via the barrier hook) while a
    // burst of concurrent first-use calls pile up, then asserts the create-once
    // invariant: exactly one construction started, exactly one caller entered the
    // hook, and every caller resolved against the single shared session. A
    // regression that builds more than one session under this load fails the
    // `sessionsCreatedCount == 1` / `enteredCount == 1` checks.
    @Test func concurrentFirstUseCreatesExactlyOneSession() async throws {
        // Distinct fixtures so a follow-up add isn't rejected as a duplicate.
        let count = 12
        var fixtures: [Fixture] = []
        for _ in 0..<count { fixtures.append(try await makeFixture()) }
        defer { for fixture in fixtures { cleanUp(fixture) } }
        let engine = TorrentKitTorrentEngine()

        // Install a barrier so a started `Session.init` blocks. This deterministically
        // holds the first construction open while the remaining concurrent first
        // callers reach `ensureSession`: with the racy lazy-init each would pass the
        // nil-check and start its own construction (the barrier would be entered
        // `count` times); the create-once task makes them share exactly one entry.
        let barrier = ConstructionBarrier()
        await engine.setBeforeSessionConstruction { await barrier.enter() }

        let requests = fixtures.map { fixture in
            AddTorrentFileEngineRequest(
                fileURL: fixture.torrentFile,
                saveDirectory: fixture.saveDirectory,
                category: "",
                tags: [],
                startImmediately: false
            )
        }

        // Fire the first first-use call. Its construction parks in the barrier (it
        // has released the engine actor at the `await`), so any other caller that
        // runs now sees the still-nil session — the exact TOCTOU precondition.
        let first = Task.detached { try? await engine.ensureSessionForTesting() }
        await barrier.waitForEntry()

        // Drive the remaining first-use calls *while the first is mid-construction*
        // and wait for each to reach `ensureSession` and resolve its own nil-check.
        // Under the racy lazy-init each would pass the (still-nil) check and start its
        // own construction, parking in the barrier too → `enteredCount` climbs past 1.
        // The create-once task makes each find the in-flight task and await it, so it
        // blocks on the shared construction without entering the barrier.
        let others = (1..<count).map { _ in
            Task.detached { try? await engine.ensureSessionForTesting() }
        }
        // Give the others ample real time to run their nil-check against the held,
        // still-constructing session before we read the invariant.
        for _ in 0..<200 {
            try? await Task.sleep(for: .milliseconds(2))
            if await barrier.enteredCount > 1 { break }
        }
        // While the first construction is still parked: exactly one construction may
        // have started, and exactly one caller may have entered the barrier.
        #expect(await engine.sessionsCreatedCount == 1)
        #expect(await barrier.enteredCount == 1)

        // Release and let everything finish; the invariant must still hold.
        await barrier.releaseAll()
        await first.value
        for task in others { await task.value }
        #expect(await engine.sessionsCreatedCount == 1)

        // The engine is healthy: a follow-up add lands on the single live session.
        _ = try await engine.addTorrentFile(requests[0])
        let stored = await engine.snapshots()
        #expect(stored.contains { $0.id == fixtures[0].torrentID })

        await engine.shutdown()
    }

    // MARK: - Session settings

    @Test func applySessionSettingsDoesNotThrow() async throws {
        let engine = TorrentKitTorrentEngine()
        var preferences = AppPreferences.defaults(downloadsDirectory: URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true))
        preferences.network.listenPort = 51_113
        preferences.advanced.maximumConnections = 250
        preferences.advanced.enableDHT = false

        try await engine.apply(TorrentSessionSettings(preferences: preferences))
    }

    // MARK: - Real loopback self-test through a Session

    @Test func loopbackSelfTestThroughSessionVerifiesBytes() async throws {
        // Build the session the way the engine would (default settings), then run
        // the offline create→seed→download→verify self-test end to end.
        let config = TorrentKitMapping.sessionConfiguration(from: .defaults)
        let session = try await Session(configuration: config)
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tk-engine-selftest-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let report = try await session.runSelfTest(root: root, timeout: .seconds(30))
        await session.shutdown()

        #expect(report.bytesVerified > 0)
        #expect(report.sha256Hex.count == 64)
    }
}
