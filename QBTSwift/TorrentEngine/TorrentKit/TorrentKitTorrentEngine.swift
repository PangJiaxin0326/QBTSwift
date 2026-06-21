import Foundation
import TorrentKit

/// The app's torrent engine, backed by the pure-Swift `TorrentKit.Session`.
///
/// This is the Slice-D replacement for the previous C++-bridged engine. It
/// preserves the registry behaviors that engine had — torrent order, removed-id
/// suppression, event-stream continuations, and forced/queued/paused state
/// distinctions — while delegating all heavy lifting (add/start/stop/remove/queue/
/// limits/recheck/status) to a lazily-created `Session`.
///
/// `Session.init(configuration:)` is `async`, but `AppEnvironment.live` constructs
/// the engine synchronously. The adapter therefore takes a synchronous `init` that
/// only stores a `SessionConfiguration`, and creates the `Session` on first use via
/// ``ensureSession()`` (cached thereafter).
actor TorrentKitTorrentEngine: TorrentEngineServicing, TorrentSessionSettingsApplying {
    /// Metadata the app supplies on add that TorrentKit does not itself model
    /// (category/tags) plus the save path, preserved across status refreshes.
    private struct TorrentMetadata {
        var category: String
        var tags: Set<String>
        var savePath: String?
    }

    private var configuration: SessionConfiguration
    private var session: Session?
    /// The single in-flight `Session` construction. Created by the first caller of
    /// ``ensureSession()``; all concurrent callers await this same task so exactly
    /// one `Session` is ever built (no TOCTOU double-init across the `await`). A
    /// failed init clears this so a later call can retry; shutdown clears it too.
    private var sessionTask: Task<Session, Error>?
    /// Generation tag for the current `sessionTask`, used to clear it on failure
    /// without poisoning a concurrent retry (`Task` is a value type, so it can't be
    /// compared by identity).
    private var sessionTaskGeneration = 0
    private var eventForwardingTask: Task<Void, Never>?
    /// Number of `Session` constructions started via ``ensureSession()``. Used only
    /// by tests to assert the create-once invariant: a burst of concurrent first
    /// calls must build exactly one `Session`. Incremented on the actor, so it is a
    /// faithful count of how many times the construction task was created.
    private(set) var sessionsCreatedCount = 0
    /// Test-only seam: awaited inside the construction task immediately before the
    /// real `Session.init`. A test installs a hook that blocks until every
    /// concurrent first caller has reached `ensureSession`, deterministically
    /// exercising the create-once window without relying on scheduler timing.
    var beforeSessionConstruction: (@Sendable () async -> Void)?

    // Registry, mirroring the previous engine.
    private var torrentOrder: [TorrentID] = []
    private var torrentsByID: [TorrentID: TorrentSnapshot] = [:]
    private var metadataByID: [TorrentID: TorrentMetadata] = [:]
    private var removedTorrentIDs = Set<TorrentID>()
    private var continuations: [UUID: AsyncStream<TorrentEngineEvent>.Continuation] = [:]
    private var streamsAreFinished = false

    /// Synchronous init — stores the configuration only. Networking and the
    /// `Session` come up lazily on first use.
    init(configuration: SessionConfiguration = .default) {
        self.configuration = configuration
    }

    // MARK: - Session lifecycle

    /// Test-only: installs the construction hook (see `beforeSessionConstruction`).
    func setBeforeSessionConstruction(_ hook: @escaping @Sendable () async -> Void) {
        beforeSessionConstruction = hook
    }

    /// Test-only: drives lazy session creation directly (the create-once path),
    /// without a surrounding op. Used by the M-3 regression to exercise concurrent
    /// first-use deterministically.
    func ensureSessionForTesting() async throws {
        _ = try await ensureSession()
    }

    /// Returns the live `Session`, creating it (and starting event forwarding) on
    /// first use.
    private func ensureSession() async throws -> Session {
        if let session {
            return session
        }
        // Create-once: cache a single in-flight construction task. Concurrent first
        // callers all await the same task, so the `await` inside `Session.init` can't
        // produce two sessions (and two forwarding tasks / two listener+DHT sockets).
        let task: Task<Session, Error>
        let generation: Int
        if let existing = sessionTask {
            task = existing
            generation = sessionTaskGeneration
        } else {
            let configuration = self.configuration
            let hook = beforeSessionConstruction
            task = Task {
                await hook?()
                return try await Session(configuration: configuration)
            }
            sessionTask = task
            sessionTaskGeneration += 1
            generation = sessionTaskGeneration
            sessionsCreatedCount += 1
        }
        do {
            let session = try await task.value
            // First caller to observe success wires up forwarding exactly once.
            if self.session == nil {
                self.session = session
                startForwardingEvents(from: session)
            }
            return session
        } catch {
            // A failed init must not permanently poison the engine: clear the cached
            // task so a subsequent call retries. Only clear if it's still our task
            // (a concurrent retry may have already bumped the generation).
            if sessionTaskGeneration == generation {
                sessionTask = nil
            }
            throw error
        }
    }

    /// Tears down the engine: stops event forwarding, finishes every subscriber
    /// stream, and shuts down the underlying `Session` (torrents, DHT, listener,
    /// and its multicast continuations). Idempotent and safe to call once at app
    /// teardown; the engine must not be reused afterward.
    func shutdown() async {
        streamsAreFinished = true
        eventForwardingTask?.cancel()
        eventForwardingTask = nil
        for continuation in continuations.values {
            continuation.finish()
        }
        continuations.removeAll()
        // Tear down the session whether it's already cached or still being built:
        // await the in-flight construction (if any) so we don't orphan a session
        // that finished initializing concurrently with shutdown, then clear it.
        let pending = sessionTask
        sessionTask = nil
        if session == nil, let pending {
            session = try? await pending.value
        }
        if let session {
            await session.shutdown()
        }
        session = nil
    }

    /// Forwards `Session.events()` into the app's engine event stream, applying the
    /// metadata side-table and removed-id suppression, and keeping the registry in
    /// sync with periodic engine updates.
    private func startForwardingEvents(from session: Session) {
        eventForwardingTask = Task { [weak self] in
            let events = await session.events()
            for await event in events {
                await self?.handleSessionEvent(event)
            }
        }
    }

    /// Handles an event from the `Session` event stream.
    ///
    /// Lifecycle events (`.added`/`.started`/`.stopped`/`.removed`) are owned by
    /// the corresponding op methods, which publish them with the synchronously
    /// returned snapshot; the stream only carries periodic/`.updated` refreshes and
    /// errors, so we don't double-publish. This keeps the registry's rates/progress
    /// fresh without the app polling.
    private func handleSessionEvent(_ event: SessionEvent) {
        let mapped = TorrentKitMapping.engineEvent(from: event) { status in
            self.snapshot(from: status)
        }
        guard let mapped else { return }

        switch mapped {
        case let .updated(snapshot):
            guard removedTorrentIDs.contains(snapshot.id) == false,
                  torrentsByID[snapshot.id] != nil else { return }
            upsert(snapshot)
            publish(mapped)
        case .rejected:
            publish(mapped)
        case .added, .started, .stopped, .removed:
            // Owned by the op methods; ignore the stream duplicate.
            break
        }
    }

    // MARK: - Adds

    func addMagnet(_ request: AddMagnetRequest) async throws -> TorrentSnapshot {
        let session = try await ensureSession()
        let magnet: MagnetLink
        do {
            magnet = try MagnetLink(uri: request.magnetURI)
        } catch {
            throw TorrentEngineError.rejected(.invalidMagnet("The magnet link is not valid."))
        }

        let id = TorrentKitMapping.torrentID(from: magnet.infoHash)
        rememberMetadata(
            for: id,
            category: request.category,
            tags: request.tags,
            savePath: request.saveDirectory.path
        )

        let handle: TorrentHandle
        do {
            handle = try await session.addMagnet(
                magnet,
                saveDirectory: request.saveDirectory,
                displayName: request.displayName,
                start: request.startImmediately,
                resumeData: request.resumeData
            )
        } catch {
            throw mapEngineError(error, id: id)
        }

        return try await storeAddedSnapshot(handle: handle, id: id)
    }

    func addTorrentFile(_ request: AddTorrentFileEngineRequest) async throws -> TorrentSnapshot {
        let session = try await ensureSession()
        let handle: TorrentHandle
        do {
            handle = try await session.addTorrentFile(
                at: request.fileURL,
                saveDirectory: request.saveDirectory,
                displayName: request.displayName,
                start: request.startImmediately,
                resumeData: request.resumeData
            )
        } catch let error as TorrentKitError {
            throw mapEngineError(error, id: nil)
        }

        let id = TorrentKitMapping.torrentID(from: handle.infoHash)
        rememberMetadata(
            for: id,
            category: request.category,
            tags: request.tags,
            savePath: request.saveDirectory.path
        )
        return try await storeAddedSnapshot(handle: handle, id: id)
    }

    /// Reads the post-add status, upserts it, and publishes the `.added` event.
    private func storeAddedSnapshot(handle: TorrentHandle, id: TorrentID) async throws -> TorrentSnapshot {
        removedTorrentIDs.remove(id)
        let snapshot = try await currentSnapshot(for: handle)
        upsert(snapshot)
        publish(.added(snapshot))
        return snapshot
    }

    // MARK: - Lifecycle

    func startTorrent(id: TorrentID) async throws {
        _ = try requireSnapshot(for: id)
        let (session, handle) = try await requireHandle(for: id)
        do {
            try await session.start(handle)
        } catch {
            throw mapEngineError(error, id: id)
        }
        let snapshot = try await currentSnapshot(for: handle)
        upsert(snapshot)
        publish(.started(snapshot))
    }

    func forceStartTorrent(id: TorrentID) async throws -> TorrentSnapshot {
        _ = try requireSnapshot(for: id)
        let (session, handle) = try await requireHandle(for: id)
        do {
            try await session.forceStart(handle)
        } catch {
            throw mapEngineError(error, id: id)
        }
        var snapshot = try await currentSnapshot(for: handle)
        // Guarantee the forced flags even before the next status tick reflects them.
        snapshot.state = Self.forcedStartState(for: snapshot)
        snapshot.queue = TorrentQueueSnapshot(position: nil, isForcedStart: true)
        upsert(snapshot)
        publish(.started(snapshot))
        return snapshot
    }

    func stopTorrent(id: TorrentID) async throws {
        _ = try requireSnapshot(for: id)
        let (session, handle) = try await requireHandle(for: id)
        do {
            try await session.stop(handle)
        } catch {
            throw mapEngineError(error, id: id)
        }
        let snapshot = try await currentSnapshot(for: handle)
        upsert(snapshot, preservingForcedQueue: false)
        publish(.stopped(snapshot))
    }

    func removeTorrent(id: TorrentID, deletingFiles: Bool) async throws {
        _ = try requireSnapshot(for: id)
        let (session, handle) = try await requireHandle(for: id)
        do {
            try await session.remove(handle, deletingFiles: deletingFiles)
        } catch {
            throw mapEngineError(error, id: id)
        }
        torrentsByID.removeValue(forKey: id)
        torrentOrder.removeAll { $0 == id }
        metadataByID.removeValue(forKey: id)
        removedTorrentIDs.insert(id)
        publish(.removed(id, deletingFiles: deletingFiles))
    }

    // MARK: - Mutations

    func renameTorrent(id: TorrentID, to name: String) async throws -> TorrentSnapshot {
        _ = try requireSnapshot(for: id)
        let (session, handle) = try await requireHandle(for: id)
        do {
            try await session.rename(handle, to: name)
        } catch {
            throw mapEngineError(error, id: id)
        }
        return try await refreshedSnapshot(for: handle, publishedAs: TorrentEngineEvent.updated)
    }

    func setTorrentLocation(id: TorrentID, to directory: URL) async throws -> TorrentSnapshot {
        _ = try requireSnapshot(for: id)
        let (session, handle) = try await requireHandle(for: id)
        do {
            try await session.setLocation(handle, to: directory)
        } catch {
            throw mapEngineError(error, id: id)
        }
        rememberMetadata(for: id, savePath: directory.path)
        return try await refreshedSnapshot(for: handle, publishedAs: TorrentEngineEvent.updated)
    }

    func forceRecheckTorrent(id: TorrentID) async throws -> TorrentSnapshot {
        _ = try requireSnapshot(for: id)
        let (session, handle) = try await requireHandle(for: id)
        do {
            try await session.forceRecheck(handle)
        } catch {
            throw mapEngineError(error, id: id)
        }
        return try await refreshedSnapshot(for: handle, publishedAs: TorrentEngineEvent.updated)
    }

    func forceReannounceTorrent(id: TorrentID) async throws -> TorrentSnapshot {
        _ = try requireSnapshot(for: id)
        let (session, handle) = try await requireHandle(for: id)
        do {
            try await session.forceReannounce(handle)
        } catch {
            throw mapEngineError(error, id: id)
        }
        return try await refreshedSnapshot(for: handle, publishedAs: TorrentEngineEvent.updated)
    }

    func moveTorrentInQueue(id: TorrentID, move: TorrentQueueMove) async throws -> TorrentSnapshot {
        _ = try requireSnapshot(for: id)
        let (session, handle) = try await requireHandle(for: id)
        do {
            try await session.move(handle, TorrentKitMapping.queueMove(from: move))
        } catch {
            throw mapEngineError(error, id: id)
        }
        return try await refreshedSnapshot(for: handle, publishedAs: TorrentEngineEvent.updated)
    }

    func setTorrentLimits(id: TorrentID, limits: TorrentLimitsSnapshot) async throws -> TorrentSnapshot {
        _ = try requireSnapshot(for: id)
        let (session, handle) = try await requireHandle(for: id)
        do {
            try await session.setLimits(
                handle,
                downloadBytesPerSecond: limits.downloadLimitBytesPerSecond.map { Int($0) },
                uploadBytesPerSecond: limits.uploadLimitBytesPerSecond.map { Int($0) }
            )
        } catch {
            throw mapEngineError(error, id: id)
        }
        return try await refreshedSnapshot(for: handle, publishedAs: TorrentEngineEvent.updated)
    }

    func setTorrentShareRules(id: TorrentID, shareRules: TorrentShareRuleSnapshot) async throws -> TorrentSnapshot {
        _ = try requireSnapshot(for: id)
        let (session, handle) = try await requireHandle(for: id)
        do {
            try await session.setShareRules(handle, TorrentKitMapping.shareRules(from: shareRules))
        } catch {
            throw mapEngineError(error, id: id)
        }
        var snapshot = try await refreshedSnapshot(for: handle, publishedAs: TorrentEngineEvent.updated)
        snapshot.shareRules = shareRules
        upsert(snapshot)
        return snapshot
    }

    // MARK: - Status

    func snapshot(for id: TorrentID) async throws -> TorrentSnapshot {
        try requireSnapshot(for: id)
    }

    func snapshots() async -> [TorrentSnapshot] {
        orderedSnapshots()
    }

    func refreshSnapshots() async throws -> [TorrentSnapshot] {
        guard let session else { return orderedSnapshots() }
        let statuses = await session.allStatuses()
        for status in statuses {
            let id = TorrentKitMapping.torrentID(from: status.infoHash)
            guard removedTorrentIDs.contains(id) == false else { continue }
            upsert(snapshot(from: status))
        }
        return orderedSnapshots()
    }

    func events() async -> AsyncStream<TorrentEngineEvent> {
        let (stream, continuation) = AsyncStream.makeStream(
            of: TorrentEngineEvent.self,
            bufferingPolicy: .bufferingNewest(100)
        )

        guard streamsAreFinished == false else {
            continuation.finish()
            return stream
        }

        let subscriptionID = UUID()
        continuations[subscriptionID] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeContinuation(subscriptionID) }
        }
        return stream
    }

    // MARK: - Session settings

    func apply(_ settings: TorrentSessionSettings) async throws {
        let configuration = TorrentKitMapping.sessionConfiguration(
            from: settings,
            userAgent: self.configuration.userAgent
        )
        self.configuration = configuration
        guard let session else { return }
        try await session.apply(configuration)
    }

    // MARK: - Snapshot mapping (metadata-aware)

    /// Maps a status to a snapshot, applying any remembered category/tags/save-path.
    private func snapshot(from status: TorrentStatus) -> TorrentSnapshot {
        let id = TorrentKitMapping.torrentID(from: status.infoHash)
        let metadata = metadataByID[id]
        return TorrentKitMapping.snapshot(
            from: status,
            category: metadata?.category ?? "",
            tags: metadata?.tags ?? [],
            savePathOverride: metadata?.savePath
        )
    }

    private func currentSnapshot(for handle: TorrentHandle) async throws -> TorrentSnapshot {
        guard let session else {
            throw TorrentEngineError.rejected(.missingTorrent(TorrentKitMapping.torrentID(from: handle.infoHash)))
        }
        let status = try await session.status(for: handle)
        return snapshot(from: status)
    }

    private func refreshedSnapshot(
        for handle: TorrentHandle,
        publishedAs event: (TorrentSnapshot) -> TorrentEngineEvent
    ) async throws -> TorrentSnapshot {
        let snapshot = try await currentSnapshot(for: handle)
        upsert(snapshot)
        publish(event(snapshot))
        return snapshot
    }

    // MARK: - Registry helpers

    private func upsert(_ snapshot: TorrentSnapshot, preservingForcedQueue: Bool = true) {
        if torrentsByID[snapshot.id] == nil {
            torrentOrder.append(snapshot.id)
            torrentsByID[snapshot.id] = snapshot
            return
        }
        if let existing = torrentsByID[snapshot.id] {
            torrentsByID[snapshot.id] = Self.merged(
                primary: snapshot,
                secondary: existing,
                preservingForcedQueue: preservingForcedQueue
            )
        }
    }

    private func requireSnapshot(for id: TorrentID) throws -> TorrentSnapshot {
        guard let snapshot = torrentsByID[id] else {
            publish(.rejected(.missingTorrent(id)))
            throw TorrentEngineError.rejected(.missingTorrent(id))
        }
        return snapshot
    }

    private func requireHandle(for id: TorrentID) async throws -> (Session, TorrentHandle) {
        guard let infoHash = TorrentKitMapping.infoHash(from: id) else {
            throw TorrentEngineError.rejected(.missingTorrent(id))
        }
        let session = try await ensureSession()
        return (session, TorrentHandle(infoHash: infoHash))
    }

    private func orderedSnapshots() -> [TorrentSnapshot] {
        torrentOrder.compactMap { torrentsByID[$0] }
    }

    private func rememberMetadata(
        for id: TorrentID,
        category: String? = nil,
        tags: Set<String>? = nil,
        savePath: String? = nil
    ) {
        var metadata = metadataByID[id] ?? TorrentMetadata(category: "", tags: [], savePath: nil)
        if let category { metadata.category = category }
        if let tags { metadata.tags = tags }
        if let savePath { metadata.savePath = savePath }
        metadataByID[id] = metadata
    }

    private func publish(_ event: TorrentEngineEvent) {
        guard streamsAreFinished == false else { return }
        for continuation in continuations.values {
            continuation.yield(event)
        }
    }

    private func removeContinuation(_ id: UUID) {
        continuations[id] = nil
    }

    private func mapEngineError(_ error: any Error, id: TorrentID?) -> any Error {
        guard let kitError = error as? TorrentKitError else {
            return error
        }
        switch kitError {
        case let .duplicate(hash):
            return TorrentEngineError.rejected(.duplicate(TorrentKitMapping.torrentID(from: hash)))
        case let .notFound(hash):
            return TorrentEngineError.rejected(.missingTorrent(TorrentKitMapping.torrentID(from: hash)))
        case let .invalidMagnet(message):
            return TorrentEngineError.rejected(.invalidMagnet(message))
        default:
            if let id {
                return TorrentEngineError.rejected(.missingTorrent(id))
            }
            return error
        }
    }

    private static func forcedStartState(for snapshot: TorrentSnapshot) -> TorrentState {
        if snapshot.isDone {
            return .forcedUploading
        }
        if snapshot.sizeBytes == 0
            || snapshot.state == .downloadingMetadata
            || snapshot.state == .forcedDownloadingMetadata {
            return .forcedDownloadingMetadata
        }
        return .forcedDownloading
    }

    /// Merges a fresh snapshot with the stored one, preserving best-effort detail
    /// fields the engine may not re-emit on every status (mirroring the previous
    /// engine's merge).
    private static func merged(
        primary: TorrentSnapshot,
        secondary: TorrentSnapshot,
        preservingForcedQueue: Bool
    ) -> TorrentSnapshot {
        var merged = primary
        merged.savePath = merged.savePath ?? secondary.savePath
        if merged.category.isEmpty { merged.category = secondary.category }
        if merged.tags.isEmpty { merged.tags = secondary.tags }
        if merged.trackers.isEmpty { merged.trackers = secondary.trackers }
        if merged.files.isEmpty { merged.files = secondary.files }
        if merged.peers.isEmpty { merged.peers = secondary.peers }
        if merged.webSeeds.isEmpty { merged.webSeeds = secondary.webSeeds }
        merged.pieceAvailability = merged.pieceAvailability ?? secondary.pieceAvailability
        if merged.limits == .unlimited { merged.limits = secondary.limits }
        if merged.shareRules == .defaults { merged.shareRules = secondary.shareRules }
        if preservingForcedQueue, merged.queue == .none, merged.state.isStopped == false {
            merged.queue = secondary.queue
        }
        merged.resumeData = merged.resumeData ?? secondary.resumeData
        return merged
    }
}
