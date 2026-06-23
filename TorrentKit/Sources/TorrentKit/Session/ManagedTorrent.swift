//
//  ManagedTorrent.swift
//  TorrentKit — Session
//
//  Per-torrent supervisor actor. Wires Storage + Trackers + PeerConnections +
//  PiecePicker into one structured task tree and owns the `TorrentStatus` of
//  record. Implements `PeerConnectionDelegate` so peer connections drive download
//  (write/verify/have) and upload (serve blocks/metadata) through it.
//

import Foundation

/// The per-torrent supervisor.
actor ManagedTorrent: PeerConnectionDelegate {
    // MARK: - Identity & config

    let infoHash: InfoHash
    private(set) var metainfo: TorrentMetainfo?
    private let localPeerID: PeerID
    private let saveDirectory: URL
    private var displayName: String

    // MARK: - Storage & selection

    private var store: PieceStore?
    private var picker: PiecePicker?
    private let rateLimiter: RateLimiter

    // MARK: - Run state

    private var runState: TorrentRunState = .stopped
    private var isPaused = true
    private var isAutoManaged = false
    private var isForcedStart = false
    private var queuePosition = 0
    private var downloadLimit = 0
    private var uploadLimit = 0
    private var maxConnections: Int
    private var perTorrentConnLimit: Int
    private var addedTrackers: [String] = []
    private var shareRules = ShareRules.unlimited

    // MARK: - Peers

    private var connections: [PeerToken: PeerConnection] = [:]
    private var connectionTasks: [PeerToken: Task<Void, Never>] = [:]
    private var connectionAddresses: [PeerToken: PeerAddress] = [:]
    private var nextToken = 0
    private var dialedAddresses: Set<PeerAddress> = []
    private var dialAttempts: [PeerAddress: Int] = [:]
    /// Maximum dial attempts before giving up on a peer address.
    private let maxDialAttempts = 8
    /// Addresses to dial plaintext-only (MSE failed once under `.enabled`). Bounded
    /// to one fallback per address so we never loop MSE→plaintext→MSE.
    private var plaintextFallbackAddresses: Set<PeerAddress> = []
    private let dialer = PeerDialer()

    // MARK: - Accounting

    private var downloadedBytes: Int64 = 0
    private var uploadedBytes: Int64 = 0
    private var recentDown: Int64 = 0
    private var recentUp: Int64 = 0
    private var downloadRate: Int64 = 0
    private var uploadRate: Int64 = 0

    // MARK: - Supervision

    private var supervisor: Task<Void, Never>?
    private var trackerCoordinator: TrackerCoordinator?
    private weak var session: Session?
    private let config: SessionConfiguration

    // Metadata raw bytes (for serving via ut_metadata).
    private var rawInfoBytes: [UInt8]?

    private var finishedEmitted = false

    init(
        infoHash: InfoHash,
        metainfo: TorrentMetainfo?,
        localPeerID: PeerID,
        saveDirectory: URL,
        displayName: String,
        config: SessionConfiguration,
        rateLimiter: RateLimiter,
        session: Session
    ) {
        self.infoHash = infoHash
        self.metainfo = metainfo
        self.localPeerID = localPeerID
        self.saveDirectory = saveDirectory
        self.displayName = displayName
        self.config = config
        self.rateLimiter = rateLimiter
        self.session = session
        self.maxConnections = config.maximumConnections
        self.perTorrentConnLimit = config.maximumConnectionsPerTorrent
        self.rawInfoBytes = metainfo?.rawInfoBytes
    }

    // MARK: - Setup

    /// Prepares storage and the picker once metadata is known. Optionally validates
    /// a resume bitfield (consistent → skip recheck).
    func prepare(resume: ResumeData?) async throws {
        guard let metainfo else { return }  // magnet without metadata yet
        let store = try PieceStore(metainfo: metainfo, saveDirectory: saveDirectory)
        try await store.prepare()

        var have = Bitfield(count: metainfo.pieceCount)
        if let resume, resume.bitfield.count == metainfo.pieceCount, resume.bitfield.setBitCount > 0 {
            // Trust a consistent resume bitfield (quick path; no full recheck).
            await store.setBitfield(resume.bitfield)
            have = resume.bitfield
            runState = .checkingResumeData
        }
        self.store = store
        self.picker = PiecePicker(
            pieceCount: metainfo.pieceCount,
            pieceLength: metainfo.pieceLength,
            totalLength: metainfo.totalLength,
            have: have
        )
        if let resume {
            downloadedBytes = resume.totalDownloaded
            uploadedBytes = resume.totalUploaded
            downloadLimit = resume.downloadLimit
            uploadLimit = resume.uploadLimit
            if resume.maxConnections > 0 { maxConnections = resume.maxConnections }
            queuePosition = resume.queuePosition
            addedTrackers = resume.addedTrackers
        }
        if have.isComplete {
            runState = .seeding
        }
    }

    /// Applies add-time flags (paused/forced/auto-managed) without starting tasks.
    func configureFlags(start: Bool, forced: Bool) {
        if !start {
            isPaused = true
            isAutoManaged = false
            isForcedStart = false
            runState = .stopped
        } else if forced {
            isPaused = false
            isAutoManaged = false
            isForcedStart = true
        } else {
            isPaused = false
            isAutoManaged = true
            isForcedStart = false
        }
    }

    // MARK: - Lifecycle

    /// Starts the supervision task tree (idempotent).
    func start() async {
        guard supervisor == nil else { return }
        isPaused = false
        finishedEmitted = false
        if runState == .stopped {
            let complete: Bool
            if let store {
                complete = await store.currentBitfield().isComplete
            } else {
                complete = false
            }
            runState = complete ? .seeding : .downloading
            if metainfo == nil { runState = .downloadingMetadata }
        }
        await emit(.started)
        let me = self
        supervisor = Task { await me.runSupervision() }
    }

    /// Force-starts: clears auto-managed, sets forced.
    func forceStart() async {
        isAutoManaged = false
        isForcedStart = true
        await start()
    }

    /// Stops the torrent: cancels all tasks, tears down sockets.
    func stop() async {
        isPaused = true
        isAutoManaged = false
        isForcedStart = false
        await teardown()
        if runState != .error("") { runState = .stopped }
        downloadRate = 0
        uploadRate = 0
        await emit(.stopped)
    }

    private func teardown() async {
        supervisor?.cancel()
        supervisor = nil
        await dialer.finish()
        for task in connectionTasks.values { task.cancel() }
        for task in connectionTasks.values { await task.value }
        connectionTasks.removeAll()
        connections.removeAll()
        connectionAddresses.removeAll()
        if let coordinator = trackerCoordinator {
            // The `stopped` announce is best-effort (BEP-3). Fire it without
            // awaiting: gating teardown on it made torrent removal/stop block on
            // sequential tracker network I/O, so an unreachable tracker — e.g. a
            // UDP socket stuck in `.waiting` with no timeout — would hang the
            // whole operation indefinitely, freezing the remove-confirmation UI
            // and leaving the torrent dead and un-removable (files never deleted).
            let left = bytesLeft()
            Task.detached { await coordinator.announceStopped(left: left) }
        }
        trackerCoordinator = nil
    }

    /// Graceful shutdown: snapshot resume, tear down.
    func shutdown() async {
        await teardown()
        await store?.close()
    }

    // MARK: - Supervision tree

    private func runSupervision() async {
        await withTaskGroup(of: Void.self) { group in
            // (1) Peer dialer loop.
            let me = self
            group.addTask { await me.dialerLoop() }
            // (2) Tracker announce loop (if any trackers).
            group.addTask { await me.trackerLoop() }
            // (3) Status ticker (~1 Hz).
            group.addTask { await me.statusTicker() }
            // (4) Request driver: periodically re-pump unchoked peers so a single
            //     missed wakeup never stalls a download (also drives endgame).
            group.addTask { await me.requestDriverLoop() }
            // (5) DHT peer-discovery loop (magnets / low-peer torrents).
            group.addTask { await me.dhtLoop() }
            await group.waitForAll()
        }
    }

    /// Periodically re-pumps requests for every peer while downloading. This is a
    /// safety net against lost wakeups (e.g. an `unchoke`/metadata event whose
    /// follow-up pump raced) — it guarantees forward progress.
    private func requestDriverLoop() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(250))
            if Task.isCancelled { break }
            if finishedEmitted { continue }
            if metainfo == nil {
                // Magnet: drive the BEP-9 metadata fetch until it completes.
                for connection in connections.values {
                    await connection.driveMetadata()
                }
            } else {
                // Have metadata: drive interest + request pipelining.
                for (token, connection) in connections {
                    await connection.driveInterest()
                    await pumpRequests(for: token)
                }
            }
        }
    }

    /// Discovers peers via the shared session DHT node (BEP-5). For magnets and
    /// low-peer torrents this is often the only peer source. Each round runs one
    /// iterative `get_peers(infoHash)` lookup, streaming discovered peers straight
    /// into `offerPeers`; rounds repeat on a refresh interval. Once we have data to
    /// share, we `announce_peer` so other nodes can find us.
    ///
    /// Cancellation-safe: the per-round lookup stream is consumed in this task and
    /// its continuation cancels the lookup when this task is cancelled.
    private func dhtLoop() async {
        guard config.enableDHT else { return }
        // The interval between full refresh lookups. BEP-5 announce TTL is ~15 min;
        // we re-lookup more often early to ramp peers, then settle.
        let refreshInterval: Duration = .seconds(180)

        while !Task.isCancelled {
            // Resolve (and lazily start) the shared DHT node.
            guard let node = await session?.ensureDHT() else {
                // DHT disabled at the session level or failed to bind — retry later.
                try? await Task.sleep(for: .seconds(10))
                continue
            }

            // Only spend a lookup when we actually want peers: always while we lack
            // metadata or aren't seeding and are below the per-torrent connection cap.
            if shouldSeekPeersViaDHT() {
                await runDHTLookup(node: node)
                // After a lookup, if we have data, announce ourselves (best-effort).
                if metainfo != nil, await hasAnyPiece() {
                    let port = await session?.listenPort ?? 0
                    if port != 0 {
                        await node.announce(infoHash: infoHash, port: port)
                    }
                }
            }

            // Wait before the next refresh (interruptible by cancellation).
            try? await Task.sleep(for: refreshInterval)
        }
    }

    /// Whether the torrent currently wants more peers from the DHT.
    private func shouldSeekPeersViaDHT() -> Bool {
        if finishedEmitted { return false }                 // complete: no need to find peers
        if metainfo == nil { return true }                  // magnet: always seek
        // Have metadata: seek while we're under the connection cap (low-peer).
        let cap = perTorrentConnLimit <= 0 ? Int.max : perTorrentConnLimit
        return connections.count < cap
    }

    private func hasAnyPiece() async -> Bool {
        guard let store else { return false }
        return await store.currentBitfield().setBitCount > 0
    }

    /// Consumes one iterative `get_peers` lookup, feeding peers as they arrive. The
    /// lookup self-terminates on convergence; a hard cap bounds the round's latency.
    private func runDHTLookup(node: DHTNode) async {
        let stream = node.getPeers(for: infoHash)
        var collected = 0
        let maxPerRound = 200  // bound a single round's peer intake
        for await peer in stream {
            if Task.isCancelled { break }
            await offerPeers([peer])
            collected += 1
            if collected >= maxPerRound { break }
        }
    }

    private func dialerLoop() async {
        // Offer any trackerless metainfo peers / resume — none here; trackers feed.
        while !Task.isCancelled {
            let available = perTorrentConnLimit <= 0 ? Int.max : max(0, perTorrentConnLimit - connections.count)
            let want = min(available, max(1, config.connectionSpeed))
            if want <= 0 {
                try? await Task.sleep(for: .milliseconds(200))
                continue
            }
            let batch = await dialer.next(max: want)
            if batch.isEmpty {
                if Task.isCancelled { break }
                try? await Task.sleep(for: .milliseconds(200))
                continue
            }
            for address in batch where !dialedAddresses.contains(address) {
                dialedAddresses.insert(address)
                await dialOutbound(to: address)
            }
        }
    }

    private func trackerLoop() async {
        // NOTE: this must run for magnets too. A magnet has no `metainfo` yet, but
        // its `tr=` trackers (in `addedTrackers`) are the primary way to bootstrap
        // peers that then serve the metadata (BEP-9). Gating the whole loop behind
        // `metainfo` left magnets able to discover peers only via DHT.
        var urls: [(url: String, tier: Int)] = []
        if let metainfo {
            if metainfo.announceList.isEmpty {
                if let announce = metainfo.announce { urls.append((announce, 0)) }
            } else {
                for (tier, group) in metainfo.announceList.enumerated() {
                    for url in group { urls.append((url, tier)) }
                }
            }
        }
        for tracker in addedTrackers { urls.append((tracker, urls.count)) }
        guard !urls.isEmpty else { return }

        let coordinator = TrackerCoordinator(
            announceURLs: urls,
            infoHash: infoHash,
            peerID: localPeerID,
            port: await session?.listenPort ?? 0,
            userAgent: config.userAgent,
            peerSink: { [weak self] peers in
                await self?.offerPeers(peers)
            }
        )
        trackerCoordinator = coordinator
        let me = self
        await coordinator.run(left: { await me.bytesLeft() })
    }

    private func statusTicker() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: .seconds(1))
            if Task.isCancelled { break }
            // Compute instantaneous rates from the last second's accounting.
            downloadRate = recentDown
            uploadRate = recentUp
            recentDown = 0
            recentUp = 0
            await emit(.updated)
        }
    }

    // MARK: - Peer feeding (the injection seam)

    /// Offers peers to the dialer (used by trackers, DHT in Slice C, and the
    /// self-test's injected loopback peer).
    func offerPeers(_ peers: [PeerAddress]) async {
        await dialer.offer(peers)
    }

    /// Dials a single outbound peer and supervises its connection task.
    ///
    /// A failed dial (listener not yet ready, transient loopback refusal) is
    /// retried with backoff up to `maxDialAttempts` by re-offering the address —
    /// important when the only peer source is an injected loopback seed.
    private func dialOutbound(to address: PeerAddress) async {
        let token = PeerToken(nextToken); nextToken += 1
        let transport = PeerTransport(outboundTo: address)
        do {
            try await transport.start()
        } catch {
            transport.cancel()
            await scheduleRedial(address)
            return
        }
        dialAttempts[address] = nil  // success: reset the attempt counter
        // If a prior MSE attempt to this address failed under `.enabled`, dial it
        // plaintext-only this time (the bounded one-shot fallback).
        let policyOverride: EncryptionPolicy? = plaintextFallbackAddresses.contains(address) ? .disabled : nil
        let connection = PeerConnection(
            token: token,
            role: .outbound(address),
            context: makeContext(encryptionOverride: policyOverride),
            transport: transport,
            delegate: self
        )
        connections[token] = connection
        connectionAddresses[token] = address
        let task = Task { await connection.run() }
        connectionTasks[token] = task
    }

    /// Re-offers a failed address after a short backoff, bounded by attempt count.
    private func scheduleRedial(_ address: PeerAddress) async {
        dialedAddresses.remove(address)
        await dialer.forget(address)
        let attempts = (dialAttempts[address] ?? 0) + 1
        dialAttempts[address] = attempts
        guard attempts < maxDialAttempts, supervisor != nil else { return }
        let backoffMs = min(50 * attempts, 500)
        let me = self
        Task { [backoffMs] in
            try? await Task.sleep(for: .milliseconds(backoffMs))
            await me.offerPeers([address])
        }
    }

    /// Accepts an inbound connection routed to this torrent by the session.
    func acceptInbound(_ transport: PeerTransport, prefetched: PrefetchedHandshake) async {
        guard !isPaused else { transport.cancel(); return }
        let token = PeerToken(nextToken); nextToken += 1
        let connection = PeerConnection(
            token: token,
            role: .inbound,
            context: makeContext(),
            transport: transport,
            delegate: self,
            prefetched: prefetched
        )
        connections[token] = connection
        let task = Task { await connection.run() }
        connectionTasks[token] = task
    }

    /// Records magnet/added trackers used by the tracker loop.
    func setAddedTrackers(_ trackers: [String]) {
        for tracker in trackers where !addedTrackers.contains(tracker) {
            addedTrackers.append(tracker)
        }
    }

    private func makeContext(encryptionOverride: EncryptionPolicy? = nil) -> PeerContext {
        PeerContext(
            infoHash: infoHash,
            localPeerID: localPeerID,
            metainfo: metainfo,
            pieceStore: store,
            rateLimiter: rateLimiter,
            userAgent: config.userAgent,
            perPeerRequestCap: min(32, max(4, config.requestQueueSize / 16)),
            listenPort: 0,
            encryptionPolicy: encryptionOverride ?? config.encryptionPolicy
        )
    }

    // MARK: - PeerConnectionDelegate

    func localBitfield() -> Bitfield? {
        // Only valid once metadata + store exist.
        guard metainfo != nil else { return nil }
        return pickerHaveBitfield()
    }

    private func pickerHaveBitfield() -> Bitfield? {
        guard let metainfo else { return nil }
        // Reconstruct from the store's tracked bitfield (cheap; cached by store).
        return currentBitfieldCache ?? Bitfield(count: metainfo.pieceCount)
    }

    /// A cache of the store bitfield refreshed on piece completion (avoids awaits
    /// in the synchronous delegate accessor).
    private var currentBitfieldCache: Bitfield?

    func metadataInfo() -> (size: Int, rawBytes: [UInt8])? {
        guard let raw = rawInfoBytes else { return nil }
        return (raw.count, raw)
    }

    func peer(_ token: PeerToken, hasBitfield bitfield: Bitfield) async {
        await picker?.peerHas(bitfield, peer: token)
    }

    func peer(_ token: PeerToken, hasPiece piece: Int) async {
        await picker?.peerHas(piece: piece, peer: token)
    }

    func peerUnchokedUs(_ token: PeerToken) async {
        await pumpRequests(for: token)
    }

    func peerDelivered(_ token: PeerToken, block: BlockRequest, bytes: [UInt8]) async {
        // Byte accounting (cumulative + recent) is done in `account(down:up:)`,
        // which the connection calls alongside this; avoid double-counting here.
        guard let store, let picker, let metainfo else { return }
        // Reject unsolicited blocks: only a block we actually requested (in-flight
        // from this peer, or — in endgame — broadcast to several peers) may be
        // written or allowed to flip picker state. This stops a hostile/buggy peer
        // from overwriting good bytes or stalling a piece with garbage we never
        // asked for, and rejects an oversized block whose length would spill into an
        // adjacent piece. `claimDelivery` does the gate *and* consumes the in-flight
        // holders atomically (one actor hop, no suspension), capturing any endgame
        // cancels — so a concurrent same-block delivery can't slip a redundant write
        // through the old isExpected→write→markReceived window. `writeBlock` also
        // independently bounds the write to its own piece as defence in depth.
        guard let claim = await picker.claimDelivery(block, from: token) else { return }
        do {
            try await store.writeBlock(piece: block.piece, offset: block.offset, bytes: bytes)
        } catch {
            // Write failed: the in-flight holders were already consumed and the
            // receipt flag was never set, so the block is re-requestable next pump.
            return
        }
        let newlyReceived = await picker.markWritten(block)
        if newlyReceived {
            for (peerToken, req) in claim.cancellations {
                await connections[peerToken]?.sendCancel(req)
            }
        }
        // If the piece is now fully received, verify it.
        if await picker.isPieceFullyReceived(block.piece) {
            await verifyAndFinishPiece(block.piece, metainfo: metainfo)
        }
        // Keep the pipeline full.
        await pumpRequests(for: token)
    }

    private func verifyAndFinishPiece(_ piece: Int, metainfo: TorrentMetainfo) async {
        guard let store, let picker else { return }
        let ok = (try? await store.verifyPiece(piece)) ?? false
        if ok {
            await store.markPieceComplete(piece)
            await picker.markPieceComplete(piece)
            currentBitfieldCache = await store.currentBitfield()
            // Broadcast `have` to all peers.
            for connection in connections.values {
                await connection.sendHave(piece)
            }
            await checkCompletion()
        } else {
            await picker.markPieceFailed(piece)
        }
    }

    private func checkCompletion() async {
        guard let store, !finishedEmitted else { return }
        let complete = await store.currentBitfield().isComplete
        if complete {
            finishedEmitted = true
            runState = .seeding
            await snapshotResume(paused: false)
            await emit(.finished)
        }
    }

    func readBlockForServing(_ request: BlockRequest) async -> [UInt8]? {
        guard let store else { return nil }
        // Only serve if we have the piece.
        let bitfield = await store.currentBitfield()
        guard request.piece < bitfield.count, bitfield[request.piece] else { return nil }
        return try? await store.readBlock(piece: request.piece, offset: request.offset, length: request.length)
    }

    func metadataReceived(_ newMetainfo: TorrentMetainfo) async {
        guard metainfo == nil else { return }  // already have it
        metainfo = newMetainfo
        rawInfoBytes = newMetainfo.rawInfoBytes
        do {
            try await prepare(resume: nil)
        } catch {
            await emitError(error)
            return
        }
        runState = .downloading
        currentBitfieldCache = await store?.currentBitfield()
        // Install the new context (with store + metainfo), replay any buffered
        // bitfield/haves, re-advertise our bitfield, and start requesting.
        for (token, connection) in connections {
            await connection.updateContext(makeContext())
            await connection.onMetadataAvailable()
            await pumpRequests(for: token)
        }
        await emit(.metadataReceived)
    }

    func serveMetadataPiece(_ index: Int) -> (chunk: [UInt8], totalSize: Int)? {
        guard let raw = rawInfoBytes else { return nil }
        return MetadataExchange.serveChunk(rawInfoBytes: raw, pieceIndex: index)
    }

    func mseFallbackRequested(for address: PeerAddress, token: PeerToken) async {
        // Mark this address for a plaintext-only redial (bounded to one attempt:
        // the dialer reuses the entry, and we never re-add it once consumed). The
        // actual redial is driven by `peerDisconnected`, called immediately after,
        // which re-offers the address via `scheduleRedial`. `dialOutbound` then
        // reads `plaintextFallbackAddresses` and dials with `.disabled`.
        guard !plaintextFallbackAddresses.contains(address) else { return }
        plaintextFallbackAddresses.insert(address)
        // Reset the attempt counter so the fallback redial isn't starved by prior
        // MSE attempts counting against `maxDialAttempts`.
        dialAttempts[address] = nil
    }

    func peerDisconnected(_ token: PeerToken) async {
        // Release the peer's availability from the picker.
        if let picker, let local = await resolveBitfield(), let connection = connections[token] {
            let peerHave = await connection.advertisedPeerBitfield(pieceCount: local.count)
            await picker.removePeer(token, peerHave: peerHave)
        }
        let address = connectionAddresses[token]
        connections[token] = nil
        connectionTasks[token] = nil
        connectionAddresses[token] = nil
        // If an outbound peer dropped before we finished and we still want data,
        // re-offer its address so a transient drop doesn't permanently stall us
        // (relevant when the only peer source is an injected loopback seed).
        if let address, !finishedEmitted, !isPaused, supervisor != nil {
            await scheduleRedial(address)
        }
    }

    func account(down: Int64, up: Int64) async {
        downloadedBytes += down
        uploadedBytes += up
        recentDown += down
        recentUp += up
    }

    // MARK: - Request pumping

    /// Resolves the current have-bitfield (cache first, else the store).
    private func resolveBitfield() async -> Bitfield? {
        if let cached = currentBitfieldCache { return cached }
        return await store?.currentBitfield()
    }

    private func pumpRequests(for token: PeerToken) async {
        guard let picker, let connection = connections[token], metainfo != nil else { return }
        guard !(await connection.isChokingUs) else { return }
        guard let local = await resolveBitfield() else { return }
        // Build the peer's have view by intersecting what they advertised.
        let peerHave = await peerHaveBitfield(token: token, pieceCount: local.count)
        let depth = min(32, max(4, config.requestQueueSize / 16))
        let requests = await picker.nextRequests(for: token, peerHave: peerHave, pipelineDepth: depth)
        if !requests.isEmpty {
            await connection.sendRequests(requests)
        }
    }

    /// The bitfield a peer has, as advertised. If the peer has unchoked us but
    /// advertised no bitfield (the message raced or it sends `have`s lazily), we
    /// optimistically treat it as having every piece: a peer that unchokes is
    /// signalling it can serve us, and the picker still never requests owned
    /// blocks. A peer that genuinely lacks a requested piece simply won't reply,
    /// and the periodic driver re-pumps / endgame covers the gap. This prevents a
    /// permanent stall when the seed's bitfield message is delayed.
    private func peerHaveBitfield(token: PeerToken, pieceCount: Int) async -> Bitfield {
        guard let connection = connections[token] else { return Bitfield(count: pieceCount) }
        let advertised = await connection.advertisedPeerBitfield(pieceCount: pieceCount)
        if advertised.setBitCount == 0, !(await connection.isChokingUs) {
            var full = Bitfield(count: pieceCount)
            for i in 0..<pieceCount { full[i] = true }
            return full
        }
        return advertised
    }

    // MARK: - Status

    /// Builds a fresh status snapshot.
    func status() async -> TorrentStatus {
        let bitfield = await resolveBitfield()
        let progress = await store?.overallProgress() ?? 0
        let totalDone = Int64(progress * Double(metainfo?.totalLength ?? 0))
        let isSeed = bitfield?.isComplete ?? false
        var files: [FileEntry] = []
        if let metainfo, let store {
            let perFile = await store.fileProgress()
            for (i, file) in metainfo.files.enumerated() {
                let completed = i < perFile.count ? perFile[i] : 0
                files.append(FileEntry(
                    path: file.path.joined(separator: "/"),
                    sizeBytes: file.length,
                    completedBytes: completed,
                    progress: file.length > 0 ? Double(completed) / Double(file.length) : 1,
                    priority: .normal
                ))
            }
        }
        let numSeeds = await countSeeds()
        var peerInfos: [PeerInfo] = []
        for connection in connections.values {
            peerInfos.append(await connection.info())
        }
        let trackerInfos = await trackerCoordinator?.currentInfos() ?? []
        let resume = await currentResumeData(paused: isPaused)
        return TorrentStatus(
            name: displayName,
            infoHash: infoHash,
            progress: progress,
            downloadRate: isPaused ? 0 : downloadRate,
            uploadRate: isPaused ? 0 : uploadRate,
            totalDone: totalDone,
            totalWanted: metainfo?.totalLength ?? 0,
            numPeers: connections.count,
            numSeeds: numSeeds,
            state: runState,
            isSeed: isSeed,
            hasMetadata: metainfo != nil,
            isPaused: isPaused,
            isAutoManaged: isAutoManaged,
            isForcedStart: isForcedStart,
            queuePosition: queuePosition,
            availablePieces: bitfield?.setBitCount ?? 0,
            distributedCopies: isSeed ? 1 : progress,
            savePath: saveDirectory.path,
            pieceCount: metainfo?.pieceCount ?? 0,
            files: files,
            downloadLimit: downloadLimit,
            uploadLimit: uploadLimit,
            maxConnections: perTorrentConnLimit,
            trackers: trackerInfos,
            peers: peerInfos,
            ratio: downloadedBytes > 0 ? Double(uploadedBytes) / Double(downloadedBytes) : 0,
            uploadedBytes: uploadedBytes,
            downloadedBytes: downloadedBytes,
            resumeData: resume
        )
    }

    private func countSeeds() async -> Int {
        var count = 0
        for connection in connections.values where await connection.peerIsSeed {
            count += 1
        }
        return count
    }

    // MARK: - Mutations

    func setDisplayName(_ name: String) { displayName = name }

    func rename(to name: String) async throws {
        displayName = name
    }

    func setLocation(to directory: URL) async throws {
        try await store?.relocate(to: directory)
    }

    func forceRecheck() async throws {
        guard let store, let metainfo else { return }
        runState = .checkingFiles
        await emit(.updated)
        let fresh = try await store.recheckAll()
        await store.setBitfield(fresh)
        currentBitfieldCache = fresh
        // Reset the picker's "have" set to match the rechecked bitfield.
        picker = PiecePicker(
            pieceCount: metainfo.pieceCount,
            pieceLength: metainfo.pieceLength,
            totalLength: metainfo.totalLength,
            have: fresh
        )
        runState = fresh.isComplete ? .seeding : (isPaused ? .stopped : .downloading)
        await emit(.updated)
    }

    func forceReannounce() async {
        if let coordinator = trackerCoordinator {
            await coordinator.forceAnnounce(left: bytesLeft())
        }
    }

    func setQueuePosition(_ position: Int) { queuePosition = position }
    func queuePos() -> Int { queuePosition }

    func setLimits(download: Int?, upload: Int?) {
        downloadLimit = download ?? 0
        uploadLimit = upload ?? 0
    }

    func setShareRules(_ rules: ShareRules) { shareRules = rules }

    func remove(deletingFiles: Bool) async {
        await teardown()
        if deletingFiles {
            try? await store?.deleteFiles()
        }
        await store?.close()
    }

    // MARK: - Resume

    func snapshotResume(paused: Bool) async {
        // Resume snapshot is computed on demand in `currentResumeData`.
        _ = paused
    }

    func currentResumeData(paused: Bool) async -> Data? {
        guard let store, let metainfo else { return nil }
        let bitfield = await store.currentBitfield()
        let resume = ResumeData(
            infoHash: infoHash,
            savePath: saveDirectory.path,
            bitfield: bitfield,
            totalUploaded: uploadedBytes,
            totalDownloaded: downloadedBytes,
            isPaused: paused,
            isAutoManaged: isAutoManaged,
            isForcedStart: isForcedStart,
            queuePosition: queuePosition,
            downloadLimit: downloadLimit,
            uploadLimit: uploadLimit,
            maxConnections: perTorrentConnLimit,
            addedTrackers: addedTrackers,
            name: displayName,
            metainfoBytes: metainfo.rawInfoBytes.isEmpty ? nil : fullMetainfoBytes()
        )
        return resume.encoded()
    }

    private func fullMetainfoBytes() -> [UInt8]? {
        // We persist the raw info bytes; a full reconstruction is the seed-side
        // creation path. For resume completeness we keep the info dict bytes.
        metainfo?.rawInfoBytes
    }

    // MARK: - Helpers

    func bytesLeft() -> Int64 {
        // Metadata not known yet (magnet): report a large sentinel so trackers
        // treat us as a leecher and return seeds, instead of `0` which signals
        // "complete" and yields leechers only.
        guard let metainfo else { return Int64.max }
        let done = Int64((currentBitfieldCache?.setBitCount ?? 0)) * Int64(metainfo.pieceLength)
        return max(0, metainfo.totalLength - done)
    }

    private func emit(_ make: (TorrentStatus) -> SessionEvent) async {
        let status = await status()
        await session?.publish(make(status))
    }

    private func emit(_ kind: EmitKind) async {
        let status = await status()
        let event: SessionEvent
        switch kind {
        case .added: event = .added(status)
        case .started: event = .started(status)
        case .stopped: event = .stopped(status)
        case .updated: event = .updated(status)
        case .metadataReceived: event = .metadataReceived(status)
        case .finished: event = .finished(status)
        }
        await session?.publish(event)
    }

    private func emitError(_ error: Error) async {
        let tkError = (error as? TorrentKitError) ?? .network("\(error)")
        runState = .error("\(tkError)")
        await session?.publish(.error(infoHash, tkError))
    }

    enum EmitKind { case added, started, stopped, updated, metadataReceived, finished }

    /// Emits the initial `.added` event after construction.
    func emitAdded() async { await emit(.added) }
}
