//
//  Session.swift
//  TorrentKit — Session
//
//  The single public entry point. Owns the managed torrents, the configuration,
//  the best-effort listen socket, global rate limiters, and the multicast event
//  stream. Each torrent is supervised by a `ManagedTorrent` actor.
//

import Foundation
import Network

/// Reorder directives for the download queue.
public enum QueueMove: Sendable {
    case top, up, down, bottom
}

/// Seeding/ratio rules applied at the session level.
public struct ShareRules: Sendable, Equatable {
    /// Stop downloading/seeding past this ratio (`nil` = unlimited).
    public var ratioLimit: Double?
    /// Stop seeding past this duration (`nil` = unlimited).
    public var seedingTimeLimit: Duration?
    /// What to do when a limit is reached.
    public var stopAction: StopAction

    public enum StopAction: Sendable, Equatable { case none, pause, remove }

    public init(ratioLimit: Double? = nil, seedingTimeLimit: Duration? = nil, stopAction: StopAction = .pause) {
        self.ratioLimit = ratioLimit
        self.seedingTimeLimit = seedingTimeLimit
        self.stopAction = stopAction
    }

    /// No limits.
    public static let unlimited = ShareRules(ratioLimit: nil, seedingTimeLimit: nil, stopAction: .none)
}

/// The byte-verified result of a loopback self-test.
public struct SelfTestReport: Sendable {
    public var infoHash: InfoHash
    public var magnet: String
    public var bytesVerified: Int64
    public var sha256Hex: String
    public var duration: Duration

    public init(infoHash: InfoHash, magnet: String, bytesVerified: Int64, sha256Hex: String, duration: Duration) {
        self.infoHash = infoHash
        self.magnet = magnet
        self.bytesVerified = bytesVerified
        self.sha256Hex = sha256Hex
        self.duration = duration
    }
}

/// The TorrentKit engine session.
public actor Session {
    private var configuration: SessionConfiguration
    private let localPeerID: PeerID

    private var torrents: [InfoHash: ManagedTorrent] = [:]
    /// Insertion / queue order.
    private var order: [InfoHash] = []

    // Global rate limiters.
    private let downloadLimiter: RateLimiter
    private let uploadLimiter: RateLimiter

    // Best-effort listener.
    private var listener: ListenSocket?
    private var listenStarted = false
    private(set) var listenPort: UInt16 = 0

    // One shared DHT node per session (BEP-5), started lazily on first need when
    // `enableDHT` is on. `nil` until started; torrents query it for magnet/low-peer
    // peer discovery.
    private var dhtNode: DHTNode?
    private var dhtStarting = false

    // Multicast event continuations.
    private var eventContinuations: [UUID: AsyncStream<SessionEvent>.Continuation] = [:]

    /// Creates a session. Networking (the listen socket) starts lazily on first add.
    public init(configuration: SessionConfiguration) async throws {
        self.configuration = configuration
        self.localPeerID = PeerID.makeLocal()
        self.downloadLimiter = RateLimiter(bytesPerSecond: configuration.downloadLimitBytesPerSecond)
        self.uploadLimiter = RateLimiter(bytesPerSecond: configuration.uploadLimitBytesPerSecond)
    }

    // MARK: - Configuration

    public func apply(_ configuration: SessionConfiguration) async throws {
        let oldPort = self.configuration.listenPort
        self.configuration = configuration
        await downloadLimiter.setRate(bytesPerSecond: configuration.downloadLimitBytesPerSecond)
        await uploadLimiter.setRate(bytesPerSecond: configuration.uploadLimitBytesPerSecond)
        // Restart the listener only if the port changed and listening is on.
        if listenStarted, oldPort != configuration.listenPort {
            listener?.cancel()
            listener = nil
            listenStarted = false
            try? await ensureListening()
        }
    }

    // MARK: - Events (multicast)

    public func events() -> AsyncStream<SessionEvent> {
        let id = UUID()
        let (stream, continuation) = AsyncStream<SessionEvent>.makeStream(
            bufferingPolicy: .bufferingNewest(100)
        )
        eventContinuations[id] = continuation
        continuation.onTermination = { [weak self] _ in
            Task { await self?.removeContinuation(id) }
        }
        return stream
    }

    private func removeContinuation(_ id: UUID) {
        eventContinuations[id] = nil
    }

    /// Publishes an event to every subscriber (called by `ManagedTorrent`).
    func publish(_ event: SessionEvent) {
        for continuation in eventContinuations.values {
            continuation.yield(event)
        }
    }

    // MARK: - Adds

    public func addMagnet(
        _ magnet: MagnetLink,
        saveDirectory: URL,
        displayName: String?,
        start: Bool,
        resumeData: Data?
    ) async throws -> TorrentHandle {
        let resume = decodeResume(resumeData)
        // If resume carries metainfo bytes, prefer the full torrent path.
        if let metainfoBytes = resume?.metainfoBytes {
            return try await addTorrent(
                metainfoBytes: metainfoBytes,
                saveDirectory: saveDirectory,
                displayName: displayName ?? magnet.displayName,
                start: start,
                resumeData: resumeData
            )
        }
        try ensureNotDuplicate(magnet.infoHash)
        let torrent = makeTorrent(
            infoHash: magnet.infoHash,
            metainfo: nil,
            saveDirectory: saveDirectory,
            displayName: displayName ?? magnet.displayName ?? magnet.infoHash.hex
        )
        await torrent.setAddedTrackers(magnet.trackers)
        await register(torrent, infoHash: magnet.infoHash, start: start, forced: false, resume: resume)
        // Magnet peers embedded in the URI can be injected directly.
        if !magnet.peers.isEmpty {
            await torrent.offerPeers(magnet.peers)
        }
        return TorrentHandle(infoHash: magnet.infoHash)
    }

    public func addTorrentFile(
        at fileURL: URL,
        saveDirectory: URL,
        displayName: String?,
        start: Bool,
        resumeData: Data?
    ) async throws -> TorrentHandle {
        let bytes: [UInt8]
        do {
            bytes = try Array(Data(contentsOf: fileURL))
        } catch {
            throw TorrentKitError.io("read torrent file: \(error.localizedDescription)")
        }
        return try await addTorrent(
            metainfoBytes: bytes,
            saveDirectory: saveDirectory,
            displayName: displayName,
            start: start,
            resumeData: resumeData
        )
    }

    public func addTorrent(
        metainfoBytes: [UInt8],
        saveDirectory: URL,
        displayName: String?,
        start: Bool,
        resumeData: Data?
    ) async throws -> TorrentHandle {
        let metainfo = try TorrentMetainfo(decoding: metainfoBytes)
        try ensureNotDuplicate(metainfo.infoHash)
        let resume = decodeResume(resumeData)
        let torrent = makeTorrent(
            infoHash: metainfo.infoHash,
            metainfo: metainfo,
            saveDirectory: saveDirectory,
            displayName: displayName ?? metainfo.name
        )
        await register(torrent, infoHash: metainfo.infoHash, start: start, forced: false, resume: resume)
        return TorrentHandle(infoHash: metainfo.infoHash)
    }

    private func makeTorrent(
        infoHash: InfoHash,
        metainfo: TorrentMetainfo?,
        saveDirectory: URL,
        displayName: String
    ) -> ManagedTorrent {
        ManagedTorrent(
            infoHash: infoHash,
            metainfo: metainfo,
            localPeerID: localPeerID,
            saveDirectory: saveDirectory,
            displayName: displayName,
            config: configuration,
            rateLimiter: downloadLimiter,
            session: self
        )
    }

    private func register(
        _ torrent: ManagedTorrent,
        infoHash: InfoHash,
        start: Bool,
        forced: Bool,
        resume: ResumeData?
    ) async {
        torrents[infoHash] = torrent
        order.append(infoHash)
        await torrent.setQueuePosition(order.count - 1)
        try? await torrent.prepare(resume: resume)
        await torrent.configureFlags(start: start, forced: forced)
        await torrent.emitAdded()
        if configuration.allowIncomingConnections {
            try? await ensureListening()
        }
        // Warm up the shared DHT so magnet/low-peer torrents can discover peers.
        if configuration.enableDHT {
            _ = await ensureDHT()
        }
        if start {
            await torrent.start()
        }
    }

    // MARK: - Lifecycle

    public func start(_ handle: TorrentHandle) async throws {
        let torrent = try torrent(for: handle)
        if configuration.allowIncomingConnections { try? await ensureListening() }
        await torrent.start()
    }

    public func forceStart(_ handle: TorrentHandle) async throws {
        let torrent = try torrent(for: handle)
        if configuration.allowIncomingConnections { try? await ensureListening() }
        await torrent.forceStart()
    }

    public func stop(_ handle: TorrentHandle) async throws {
        try await torrent(for: handle).stop()
    }

    public func remove(_ handle: TorrentHandle, deletingFiles: Bool) async throws {
        let torrent = try torrent(for: handle)
        await torrent.remove(deletingFiles: deletingFiles)
        torrents[handle.infoHash] = nil
        order.removeAll { $0 == handle.infoHash }
        await renumberQueue()
        publish(.removed(handle.infoHash, deletingFiles: deletingFiles))
    }

    // MARK: - Mutations

    public func rename(_ handle: TorrentHandle, to name: String) async throws {
        try await torrent(for: handle).rename(to: name)
    }

    public func setLocation(_ handle: TorrentHandle, to directory: URL) async throws {
        try await torrent(for: handle).setLocation(to: directory)
    }

    public func forceRecheck(_ handle: TorrentHandle) async throws {
        try await torrent(for: handle).forceRecheck()
    }

    public func forceReannounce(_ handle: TorrentHandle) async throws {
        await torrent(forOptional: handle)?.forceReannounce()
    }

    public func move(_ handle: TorrentHandle, _ move: QueueMove) async throws {
        guard let index = order.firstIndex(of: handle.infoHash) else {
            throw TorrentKitError.notFound(handle.infoHash)
        }
        order.remove(at: index)
        switch move {
        case .top: order.insert(handle.infoHash, at: 0)
        case .bottom: order.append(handle.infoHash)
        case .up: order.insert(handle.infoHash, at: max(0, index - 1))
        case .down: order.insert(handle.infoHash, at: min(order.count, index + 1))
        }
        await renumberQueue()
    }

    public func setLimits(
        _ handle: TorrentHandle,
        downloadBytesPerSecond: Int?,
        uploadBytesPerSecond: Int?
    ) async throws {
        try await torrent(for: handle).setLimits(download: downloadBytesPerSecond, upload: uploadBytesPerSecond)
    }

    public func setShareRules(_ handle: TorrentHandle, _ rules: ShareRules) async throws {
        try await torrent(for: handle).setShareRules(rules)
    }

    // MARK: - Status

    public func status(for handle: TorrentHandle) async throws -> TorrentStatus {
        try await torrent(for: handle).status()
    }

    public func allStatuses() async -> [TorrentStatus] {
        var statuses: [TorrentStatus] = []
        for infoHash in order {
            if let torrent = torrents[infoHash] {
                statuses.append(await torrent.status())
            }
        }
        return statuses
    }

    public func refreshStatuses() async throws -> [TorrentStatus] {
        await allStatuses()
    }

    // MARK: - Resume

    public func resumeData(for handle: TorrentHandle) async throws -> Data {
        let torrent = try torrent(for: handle)
        guard let data = await torrent.currentResumeData(paused: true) else {
            throw TorrentKitError.invalidMetainfo("no metadata yet")
        }
        return data
    }

    // MARK: - Self-test

    public func runSelfTest(root: URL, timeout: Duration) async throws -> SelfTestReport {
        try await SelfTest.run(root: root, timeout: timeout, configuration: configuration)
    }

    // MARK: - Shutdown

    public func shutdown() async {
        for torrent in torrents.values {
            await torrent.shutdown()
        }
        torrents.removeAll()
        order.removeAll()
        if let dhtNode {
            await dhtNode.stop()
        }
        dhtNode = nil
        listener?.cancel()
        listener = nil
        listenStarted = false
        for continuation in eventContinuations.values {
            continuation.finish()
        }
        eventContinuations.removeAll()
    }

    // MARK: - Listening

    /// Starts the best-effort listener if not already running. Failures are
    /// swallowed: inbound is best-effort, downloads work via outbound dialing.
    func ensureListening() async throws {
        guard !listenStarted else { return }
        listenStarted = true
        let weakSelf = WeakSessionBox(self)
        let socket = try ListenSocket(port: configuration.listenPort) { connection in
            Task { await weakSelf.session?.handleInbound(connection) }
        }
        do {
            try await socket.start()
            listener = socket
            listenPort = socket.boundPort
        } catch {
            listenStarted = false  // allow a later retry
            throw error
        }
    }

    /// The actual bound listen port (after `ensureListening`).
    func currentListenPort() -> UInt16 { listenPort }

    // MARK: - DHT

    /// Starts the shared DHT node if `enableDHT` is on and it isn't already up.
    /// Idempotent and best-effort: a bind failure leaves DHT off (downloads still
    /// work via trackers / injected peers). Returns the node, or `nil` if disabled
    /// or unavailable.
    func ensureDHT() async -> DHTNode? {
        guard configuration.enableDHT else { return nil }
        if let dhtNode { return dhtNode }
        guard !dhtStarting else { return dhtNode }
        dhtStarting = true
        defer { dhtStarting = false }
        // Bind the DHT to the same port family as the listener when possible; an
        // ephemeral port is fine (we are outbound-mostly).
        let transport = UDPDHTTransport(port: 0)
        let node = DHTNode(bootstrapNodes: configuration.dhtBootstrapNodes, transport: transport)
        do {
            try await node.start()
            dhtNode = node
            return node
        } catch {
            // DHT is best-effort; swallow and continue without it.
            await node.stop()
            return nil
        }
    }

    /// The shared DHT node, if it is running (no start side effect).
    func currentDHT() -> DHTNode? { dhtNode }

    /// Ensures the listener is up and returns its bound port (used by the
    /// self-test to learn the seed's loopback port).
    func ensureListeningAndPort() async throws -> UInt16 {
        try await ensureListening()
        return listenPort
    }

    /// Injects a peer address directly into a torrent's dialer (the seam DHT and
    /// the self-test use to feed peers without a tracker).
    func injectPeer(_ address: PeerAddress, for handle: TorrentHandle) async throws {
        let torrent = try torrent(for: handle)
        await torrent.offerPeers([address])
    }

    private func handleInbound(_ connection: NWConnection) async {
        // Peek the first inbound bytes to distinguish a plaintext BT handshake from
        // an MSE/PE (BEP-8) obfuscated handshake, then route accordingly.
        let transport = PeerTransport(connection: connection, label: "inbound")
        do {
            try await transport.start()
            guard let first = try await transport.receiveRaw(), !first.isEmpty else {
                transport.cancel()
                return
            }
            if isPlaintextHandshake(first) || configuration.encryptionPolicy == .disabled {
                try await routePlaintextInbound(transport, firstBytes: first)
            } else {
                try await routeMSEInbound(transport, firstBytes: first)
            }
        } catch {
            transport.cancel()
        }
    }

    /// Whether `bytes` begin a plaintext BEP-3 handshake (`\x13BitTorrent…`).
    private func isPlaintextHandshake(_ bytes: [UInt8]) -> Bool {
        guard let first = bytes.first, Int(first) == Handshake.protocolBytes.count else { return false }
        let probe = min(bytes.count - 1, Handshake.protocolBytes.count)
        guard probe > 0 else { return false }
        return Array(bytes[1...probe]) == Array(Handshake.protocolBytes[0..<probe])
    }

    /// Routes a plaintext inbound connection: finish reading the BT handshake (we
    /// already consumed `firstBytes`) and hand it to the serving torrent.
    private func routePlaintextInbound(_ transport: PeerTransport, firstBytes: [UInt8]) async throws {
        var buffer = firstBytes
        while buffer.count < Handshake.byteCount {
            guard let chunk = try await transport.receiveRaw() else { throw PeerWireError.connectionClosed }
            buffer.append(contentsOf: chunk)
        }
        let handshake = try Handshake.decode(Array(buffer[0..<Handshake.byteCount]))
        let trailing = buffer.count > Handshake.byteCount ? Array(buffer[Handshake.byteCount...]) : []
        guard let torrent = torrents[handshake.infoHash] else {
            transport.cancel()
            return
        }
        await torrent.acceptInbound(transport, prefetched: PrefetchedHandshake(handshake: handshake, trailing: trailing))
    }

    /// Routes an MSE/PE inbound connection: run the responder handshake against our
    /// served info-hashes, install the negotiated cipher, then deliver the
    /// decrypted IA (the BT handshake) to the matched torrent.
    private func routeMSEInbound(_ transport: PeerTransport, firstBytes: [UInt8]) async throws {
        let candidates = order  // served info-hashes
        guard !candidates.isEmpty else { transport.cancel(); return }
        let mse = MSEHandshake(
            transport: transport,
            infoHash: candidates[0],  // unused on the responder path; candidates drive matching
            requireEncryption: configuration.encryptionPolicy == .required
        )
        let result: MSEHandshake.ResponderResult
        do {
            result = try await mse.runResponder(
                firstBytes: firstBytes,
                candidateInfoHashes: candidates,
                timeout: .seconds(15)
            )
        } catch {
            transport.cancel()
            return
        }
        guard let torrent = torrents[result.infoHash] else { transport.cancel(); return }
        // The decrypted IA is the peer's BT handshake; parse it and route as if it
        // had arrived in the clear (the transport now decrypts transparently).
        guard result.ia.count == Handshake.byteCount,
              let handshake = try? Handshake.decode(result.ia) else {
            transport.cancel()
            return
        }
        await torrent.acceptInbound(transport, prefetched: PrefetchedHandshake(handshake: handshake, trailing: []))
    }

    // MARK: - Helpers

    private func torrent(for handle: TorrentHandle) throws -> ManagedTorrent {
        guard let torrent = torrents[handle.infoHash] else {
            throw TorrentKitError.notFound(handle.infoHash)
        }
        return torrent
    }

    private func torrent(forOptional handle: TorrentHandle) -> ManagedTorrent? {
        torrents[handle.infoHash]
    }

    private func ensureNotDuplicate(_ infoHash: InfoHash) throws {
        if torrents[infoHash] != nil {
            throw TorrentKitError.duplicate(infoHash)
        }
    }

    private func decodeResume(_ data: Data?) -> ResumeData? {
        guard let data else { return nil }
        return try? ResumeData(decoding: data)
    }

    private func renumberQueue() async {
        for (position, infoHash) in order.enumerated() {
            if let torrent = torrents[infoHash] {
                await torrent.setQueuePosition(position)
            }
        }
    }

    /// Looks up the torrent serving `infoHash` (used by inbound routing).
    func torrentServing(_ infoHash: InfoHash) -> ManagedTorrent? {
        torrents[infoHash]
    }
}

/// A weak holder so the listener's escaping accept closure doesn't retain the
/// session.
private final class WeakSessionBox: @unchecked Sendable {
    weak var session: Session?
    init(_ session: Session) { self.session = session }
}
