//
//  PeerConnection.swift
//  TorrentKit — PeerWire
//
//  One actor per peer over a TCP `NWConnection`. Performs the BEP-3 handshake,
//  runs the length-prefixed message stream, drives request pipelining (leech) and
//  block serving (seed), and—when metadata is absent—negotiates BEP-10/BEP-9 to
//  fetch the `info` dict. Both outbound (we dial) and inbound (accept) funnel here.
//

import Foundation

/// The torrent-side delegate a peer connection calls back into. Implemented by
/// `ManagedTorrent`; it owns the picker, store, and status.
protocol PeerConnectionDelegate: Actor {
    /// The current local bitfield to advertise (empty if no metadata yet).
    func localBitfield() -> Bitfield?
    /// Whether we currently have metadata (drives extended-handshake size).
    func metadataInfo() -> (size: Int, rawBytes: [UInt8])?
    /// The peer announced its full bitfield.
    func peer(_ token: PeerToken, hasBitfield: Bitfield) async
    /// The peer announced a new piece via `have`.
    func peer(_ token: PeerToken, hasPiece: Int) async
    /// The peer unchoked us; ask for the next batch of requests.
    func peerUnchokedUs(_ token: PeerToken) async
    /// A block arrived from the peer; write/verify and possibly request more.
    func peerDelivered(_ token: PeerToken, block: BlockRequest, bytes: [UInt8]) async
    /// Serve a block to a peer that requested it (seed path).
    func readBlockForServing(_ request: BlockRequest) async -> [UInt8]?
    /// Metadata fully assembled and verified from this peer.
    func metadataReceived(_ metainfo: TorrentMetainfo) async
    /// Serve a metadata piece (seed side of ut_metadata).
    func serveMetadataPiece(_ index: Int) -> (chunk: [UInt8], totalSize: Int)?
    /// The peer disconnected; release its picker availability.
    func peerDisconnected(_ token: PeerToken) async
    /// An outbound MSE handshake failed under `.enabled`; redial this address once
    /// in plaintext (the peer is likely plaintext-only). Bounded to one attempt.
    func mseFallbackRequested(for address: PeerAddress, token: PeerToken) async
    /// Account transferred bytes for status (download adds to `down`).
    func account(down: Int64, up: Int64) async
}

/// One peer connection.
actor PeerConnection {
    enum Role: Sendable {
        case outbound(PeerAddress)
        case inbound
    }

    let token: PeerToken
    private let role: Role
    private var context: PeerContext
    private let transport: PeerTransport
    private weak var delegate: (any PeerConnectionDelegate)?
    /// For inbound peers whose handshake the router already read.
    private let prefetched: PrefetchedHandshake?

    // Wire state.
    private var decoder = PeerMessageDecoder()
    private var remotePeerID: PeerID?
    private var remoteSupportsExtensions = false

    // Choke / interest state (BEP-3 defaults).
    private var amChoking = true
    private var amInterested = false
    private var peerChokingUs = true
    private var peerInterested = false

    // Availability the peer advertised (sized once metadata is known).
    private var peerBitfield: Bitfield?
    private var pendingHaves: [Int] = []   // haves received before bitfield sizing
    /// Upper bound on buffered pre-bitfield `have` indices (anti-DoS cap).
    private static let maxPendingHaves = 1 << 20
    private var pendingBitfieldBytes: [UInt8]?  // raw bitfield received pre-metadata
    private var sentBitfield = false

    // Extension protocol.
    private var localExtendedIDs: [String: UInt8] = [utMetadataExtensionName: 1]
    private var peerUTMetadataID: UInt8?
    private var metadataExchange: MetadataExchange?
    private var requestedMetadata = false

    // Pending block requests we owe replies for (used to filter cancels).
    private var pipelineDepth: Int

    /// Whether the handshake (MSE, if any, then BT) has completed. Externally-driven
    /// sends (interest/requests/haves/metadata) are gated on this so the periodic
    /// driver can never inject a BT message into the raw MSE handshake stream — that
    /// would corrupt the obfuscated handshake the peer is mid-parsing.
    private var handshakeComplete = false

    init(
        token: PeerToken,
        role: Role,
        context: PeerContext,
        transport: PeerTransport,
        delegate: any PeerConnectionDelegate,
        prefetched: PrefetchedHandshake? = nil
    ) {
        self.token = token
        self.role = role
        self.context = context
        self.transport = transport
        self.delegate = delegate
        self.prefetched = prefetched
        self.pipelineDepth = context.perPeerRequestCap
    }

    /// The peer's network address, if known.
    var address: PeerAddress? {
        if case let .outbound(addr) = role { return addr }
        return transport.remoteAddress
    }

    /// Whether the peer is choking us (status helper).
    var isChokingUs: Bool { peerChokingUs }
    /// Whether the peer is a seed (full bitfield).
    var peerIsSeed: Bool { peerBitfield?.isComplete ?? false }
    /// The remote client name derived from its peer id.
    var clientName: String { remotePeerID.map(Self.clientName(from:)) ?? "unknown" }

    /// The peer's advertised bitfield, sized to `pieceCount` (empty if unknown).
    func advertisedPeerBitfield(pieceCount: Int) -> Bitfield {
        if let peerBitfield, peerBitfield.count == pieceCount {
            return peerBitfield
        }
        return Bitfield(count: pieceCount)
    }

    /// A status snapshot of this peer for the torrent's `TorrentStatus.peers`.
    func info() -> PeerInfo {
        var flags: PeerFlags = []
        if peerInterested { flags.insert(.interested) }
        if amChoking { flags.insert(.choked) }
        if amInterested { flags.insert(.interesting) }
        if peerChokingUs { flags.insert(.choking) }
        if case .inbound = role { flags.insert(.incoming) }
        let seed = peerIsSeed
        if seed { flags.insert(.seed) }
        let progress: Double
        if let peerBitfield, peerBitfield.count > 0 {
            progress = Double(peerBitfield.setBitCount) / Double(peerBitfield.count)
        } else {
            progress = 0
        }
        return PeerInfo(
            address: address ?? PeerAddress(host: "0.0.0.0", port: 0),
            clientName: clientName,
            progress: progress,
            downloadRate: 0,
            uploadRate: 0,
            flags: flags,
            isSeed: seed
        )
    }

    // MARK: - Lifecycle

    /// Runs the connection until close/cancel. Performs handshake, then loops on
    /// inbound messages, dispatching each.
    func run() async {
        defer {
            transport.cancel()
        }
        do {
            try await performHandshake()
        } catch let PeerWireError.mseFallbackNeeded(address) {
            // MSE failed under `.enabled`: ask the torrent to redial in plaintext
            // (bounded to one attempt). Then disconnect this (encrypted) attempt.
            await delegate?.mseFallbackRequested(for: address, token: token)
            await delegate?.peerDisconnected(token)
            return
        } catch {
            await delegate?.peerDisconnected(token)
            return
        }
        // The wire is now framed BT (post-MSE, post-BT-handshake): it is safe for the
        // periodic driver to inject interest/requests/haves.
        handshakeComplete = true
        // Post-handshake setup: extension handshake, then our bitfield.
        await sendExtensionHandshakeIfSupported()
        await sendBitfieldIfReady()
        await maybeStartMetadataFetch()

        // Inbound message loop.
        do {
            // Drain any messages that arrived coalesced with the handshake (e.g.
            // the peer's extension handshake / bitfield) before blocking on the
            // socket — otherwise we could deadlock waiting for bytes already here.
            try await drainBufferedMessages()
            while !Task.isCancelled {
                guard let chunk = try await transport.receive() else {
                    break  // EOF
                }
                if chunk.isEmpty { continue }
                let messages = try decoder.push(chunk)
                for message in messages {
                    try await handle(message)
                }
            }
        } catch {
            // Fall through to cleanup.
        }
        await delegate?.peerDisconnected(token)
    }

    /// Processes any messages the decoder already buffered (from handshake-
    /// coalesced bytes) without reading more from the socket.
    private func drainBufferedMessages() async throws {
        let buffered = try decoder.drainBuffered()
        for message in buffered {
            try await handle(message)
        }
    }

    // MARK: - Handshake

    private func performHandshake() async throws {
        let outgoing = Handshake(infoHash: context.infoHash, peerID: context.localPeerID)
        switch role {
        case let .outbound(address):
            // MSE/PE (BEP-8): for outbound peers, run the obfuscated handshake first
            // (when the policy allows it). On success the transport is now encrypted
            // and the BT handshake was sent as the MSE IA, so we only read theirs.
            let didMSE = try await tryMSEHandshake(outgoing: outgoing, address: address)
            if !didMSE {
                // Plaintext path (policy `.disabled`, or MSE skipped): send first.
                try await transport.send(outgoing.encode())
            }
            let theirs = try await readHandshake()
            try validate(theirs)
        case .inbound:
            // The router already read & validated their handshake; reuse it and
            // feed any trailing message-stream bytes to the decoder.
            if let prefetched {
                try validate(prefetched.handshake)
                if !prefetched.trailing.isEmpty {
                    // Buffer (do NOT frame): the router may have read bytes the peer
                    // coalesced after its handshake. Framing-and-discarding here would
                    // drop them; `drainBufferedMessages()` frames them after setup.
                    decoder.buffer(prefetched.trailing)
                }
            } else {
                let theirs = try await readHandshake()
                try validate(theirs)
            }
            try await transport.send(outgoing.encode())
        }
    }

    /// Attempts the MSE/PE initiator handshake for an outbound peer.
    ///
    /// Returns `true` if MSE ran and the BT handshake was already sent as the IA
    /// (so the caller must not re-send it); `false` if MSE was skipped (policy
    /// `.disabled`) and the caller should proceed plaintext.
    ///
    /// Under `.enabled`, an MSE failure throws ``PeerWireError/mseFallbackNeeded``
    /// so the torrent can redial this address once in plaintext (the peer is likely
    /// plaintext-only). Under `.required`, an MSE failure throws normally (the peer
    /// is dropped, no fallback).
    private func tryMSEHandshake(outgoing: Handshake, address: PeerAddress) async throws -> Bool {
        let policy = context.encryptionPolicy
        guard policy != .disabled else { return false }

        let mse = MSEHandshake(
            transport: transport,
            infoHash: context.infoHash,
            requireEncryption: policy == .required
        )
        do {
            _ = try await mse.runInitiator(initialPayload: outgoing.encode(), timeout: .seconds(15))
            return true
        } catch {
            if policy == .enabled {
                // The peer likely speaks only plaintext (or RST'd / timed out the
                // obfuscated handshake). Signal a bounded one-shot plaintext redial.
                throw PeerWireError.mseFallbackNeeded(address)
            }
            // `.required`: no fallback — surface the failure and drop the peer.
            throw error is MSEError ? PeerWireError.transport("MSE: \(error)") : error
        }
    }

    private func readHandshake() async throws -> Handshake {
        var buffer: [UInt8] = []
        while buffer.count < Handshake.byteCount {
            guard let chunk = try await transport.receive() else {
                throw PeerWireError.connectionClosed
            }
            buffer.append(contentsOf: chunk)
        }
        let handshakeBytes = Array(buffer[0..<Handshake.byteCount])
        // Any extra bytes belong to the message stream; stash them in the decoder
        // *without* framing. Real peers routinely coalesce their extension handshake
        // (and bitfield/haves) into the same TCP segment as the BT handshake; these
        // bytes are framed later by `drainBufferedMessages()` once setup completes.
        // (Framing here and discarding the result would silently drop them — that
        // was the BEP-9 interop bug: the peer's ut_metadata handshake was lost, so
        // metadata was never fetched.)
        if buffer.count > Handshake.byteCount {
            let extra = Array(buffer[Handshake.byteCount...])
            decoder.buffer(extra)
        }
        return try Handshake.decode(handshakeBytes)
    }

    private func validate(_ handshake: Handshake) throws {
        guard handshake.infoHash == context.infoHash else {
            throw PeerWireError.infoHashMismatch
        }
        remotePeerID = handshake.peerID
        remoteSupportsExtensions = handshake.supportsExtensions
    }

    // MARK: - Post-handshake setup

    private func sendExtensionHandshakeIfSupported() async {
        guard remoteSupportsExtensions else { return }
        let metadata = await delegate?.metadataInfo()
        let handshake = ExtensionHandshake(
            messageIDs: localExtendedIDs,
            metadataSize: metadata?.size,
            clientVersion: context.userAgent,
            listenPort: context.listenPort == 0 ? nil : context.listenPort,
            requestQueueSize: pipelineDepth
        )
        let payload = handshake.encodePayload()
        try? await transport.send(PeerMessage.extended(id: extensionHandshakeID, payload: payload).encode())
    }

    private func sendBitfieldIfReady() async {
        guard !sentBitfield, let bitfield = await delegate?.localBitfield() else { return }
        sentBitfield = true
        if bitfield.setBitCount > 0 {
            try? await transport.send(PeerMessage.bitfield(bitfield.bytes).encode())
        }
        // Size the peer bitfield now that we know the piece count.
        if peerBitfield == nil {
            peerBitfield = Bitfield(count: bitfield.count)
            for piece in pendingHaves where piece < bitfield.count {
                peerBitfield?[piece] = true
                await delegate?.peer(token, hasPiece: piece)
            }
            pendingHaves.removeAll()
        }
    }

    private func maybeStartMetadataFetch() async {
        // Only fetch metadata if we don't have it and the peer advertised ut_metadata.
        guard await delegate?.metadataInfo() == nil else { return }
        // The metadata size and peer's ut_metadata id arrive in *their* extension
        // handshake, handled in `handleExtended`. Nothing to do up-front.
    }

    // MARK: - Message dispatch

    private func handle(_ message: PeerMessage) async throws {
        switch message {
        case .keepAlive:
            break

        case .choke:
            peerChokingUs = true

        case .unchoke:
            peerChokingUs = false
            await delegate?.peerUnchokedUs(token)

        case .interested:
            peerInterested = true
            // Simple choking policy: unchoke any interested peer.
            if amChoking {
                amChoking = false
                try? await transport.send(PeerMessage.unchoke.encode())
            }

        case .notInterested:
            peerInterested = false

        case let .have(index):
            if peerBitfield != nil {
                if index >= 0, index < peerBitfield!.count {
                    peerBitfield?[index] = true
                    await delegate?.peer(token, hasPiece: index)
                }
            } else if pendingHaves.count < Self.maxPendingHaves {
                // Buffer pre-bitfield `have`s, but cap the buffer: a peer that
                // streams `have`s before (or instead of) its bitfield must not be
                // able to grow this array without bound. Index validity is
                // re-checked when the buffer is drained.
                pendingHaves.append(index)
            }
            await expressInterestIfNeeded()

        case let .bitfield(bytes):
            await handleBitfield(bytes)

        case let .request(req):
            await handleRequest(req)

        case let .piece(index, begin, block):
            await handlePiece(index: index, begin: begin, block: block)

        case .cancel:
            break  // We reply immediately, so cancels are no-ops for us.

        case .port:
            break  // DHT port: parsed and ignored in Slice B.

        case let .extended(id, payload):
            await handleExtended(id: id, payload: payload)
        }
    }

    private func handleBitfield(_ bytes: [UInt8]) async {
        guard let local = await delegate?.localBitfield() else {
            // No metadata yet: we can't size the bitfield. Buffer the raw bytes and
            // replay them once metadata arrives (the magnet path).
            pendingBitfieldBytes = bytes
            return
        }
        let bitfield = (try? Bitfield(bytes: bytes, count: local.count))
            ?? looselyDecodeBitfield(bytes, count: local.count)
        peerBitfield = bitfield
        await delegate?.peer(token, hasBitfield: bitfield)
        await expressInterestIfNeeded()
    }

    /// Decodes a bitfield permissively (some peers set spare bits); only the bits
    /// for valid piece indices are honored.
    private func looselyDecodeBitfield(_ bytes: [UInt8], count: Int) -> Bitfield {
        var field = Bitfield(count: count)
        for piece in 0..<count {
            let byteIndex = piece >> 3
            guard byteIndex < bytes.count else { break }
            let mask: UInt8 = 1 << UInt8(7 - (piece & 7))
            if bytes[byteIndex] & mask != 0 { field[piece] = true }
        }
        return field
    }

    private func expressInterestIfNeeded() async {
        guard !amInterested, let local = await delegate?.localBitfield() else { return }
        // Our download is incomplete iff we lack at least one piece.
        var weLackSomething = false
        for piece in 0..<local.count where !local[piece] { weLackSomething = true; break }
        guard weLackSomething else { return }

        // Express interest if the peer has a piece we lack, OR—optimistically—if
        // the peer has not yet advertised a bitfield (it may have raced, or the
        // peer sends `have`s lazily). Optimistic interest is safe: a seed will
        // unchoke us and we only request blocks the picker confirms it has.
        let interested: Bool
        if let peerBitfield {
            interested = (0..<min(peerBitfield.count, local.count)).contains { peerBitfield[$0] && !local[$0] }
        } else {
            interested = true
        }
        if interested {
            amInterested = true
            try? await transport.send(PeerMessage.interested.encode())
        }
    }

    private func handleRequest(_ req: BlockRequest) async {
        // Seed path: only serve if unchoked and the request is sane (<= 16 KiB).
        guard !amChoking, req.length > 0, req.length <= BlockRequest.standardBlockLength else { return }
        guard let bytes = await delegate?.readBlockForServing(req), bytes.count == req.length else { return }
        // Rate-limit uploads (local-peer exemption handled by the limiter caller).
        await context.rateLimiter.consume(bytes.count, exempt: isLocalPeer)
        let message = PeerMessage.piece(index: req.piece, begin: req.offset, block: bytes)
        try? await transport.send(message.encode())
        await delegate?.account(down: 0, up: Int64(bytes.count))
    }

    private func handlePiece(index: Int, begin: Int, block: [UInt8]) async {
        await context.rateLimiter.consume(block.count, exempt: isLocalPeer)
        await delegate?.account(down: Int64(block.count), up: 0)
        let req = BlockRequest(piece: index, offset: begin, length: block.count)
        await delegate?.peerDelivered(token, block: req, bytes: block)
    }

    // MARK: - Outbound requests (driven by the delegate)

    /// Sends a batch of block requests (the delegate computed them via the picker).
    func sendRequests(_ requests: [BlockRequest]) async {
        guard handshakeComplete else { return }
        for req in requests {
            try? await transport.send(PeerMessage.request(req).encode())
        }
    }

    /// Sends a cancel for an endgame-superseded block.
    func sendCancel(_ request: BlockRequest) async {
        guard handshakeComplete else { return }
        try? await transport.send(PeerMessage.cancel(request).encode())
    }

    /// Announces a newly completed piece to the peer.
    func sendHave(_ piece: Int) async {
        guard handshakeComplete else { return }
        try? await transport.send(PeerMessage.have(piece).encode())
    }

    /// Re-evaluates interest against the current local bitfield. Called by the
    /// torrent's periodic driver so a missed interest/unchoke exchange recovers.
    func driveInterest() async {
        guard handshakeComplete else { return }
        await expressInterestIfNeeded()
    }

    /// Drives the BEP-9 metadata fetch while metadata is still missing. Called by
    /// the torrent's periodic driver so a stalled negotiation/fetch recovers:
    /// re-sends our extension handshake (in case it raced) and re-requests any
    /// still-missing metadata pieces (idempotent on the seed side).
    func driveMetadata() async {
        guard handshakeComplete, remoteSupportsExtensions else { return }
        if metadataExchange != nil, peerUTMetadataID != nil {
            requestedMetadata = false
            await requestMissingMetadata()
        } else {
            // Negotiation hasn't completed; re-send our extension handshake so the
            // peer (re)learns our ut_metadata id and we get its metadata_size.
            await sendExtensionHandshakeIfSupported()
        }
    }

    /// Advertises our (now-known) bitfield, e.g. after metadata arrives mid-session.
    func sendBitfieldNow() async {
        guard handshakeComplete else { return }
        sentBitfield = false
        await sendBitfieldIfReady()
    }

    /// Called once metadata becomes available: replays any bitfield/haves that
    /// arrived before we could size them, then re-advertises our own bitfield and
    /// expresses interest. The new context must already be installed.
    func onMetadataAvailable() async {
        // Size the peer bitfield and replay buffered availability.
        if let bytes = pendingBitfieldBytes {
            pendingBitfieldBytes = nil
            await handleBitfield(bytes)
        } else if peerBitfield == nil, let local = await delegate?.localBitfield() {
            peerBitfield = Bitfield(count: local.count)
            for piece in pendingHaves where piece < local.count {
                peerBitfield?[piece] = true
                await delegate?.peer(token, hasPiece: piece)
            }
            pendingHaves.removeAll()
            await expressInterestIfNeeded()
        }
        await sendBitfieldNow()
    }

    // MARK: - Extension protocol (BEP-10 / BEP-9)

    private func handleExtended(id: UInt8, payload: [UInt8]) async {
        if id == extensionHandshakeID {
            await handleExtendedHandshake(payload)
        } else if id == localExtendedIDs[utMetadataExtensionName] {
            await handleUTMetadata(payload)
        }
    }

    private func handleExtendedHandshake(_ payload: [UInt8]) async {
        guard let handshake = try? ExtensionHandshake.decodePayload(payload) else { return }
        peerUTMetadataID = handshake.utMetadataID
        let weHaveMetadata = await delegate?.metadataInfo() != nil
        // If WE have metadata and the peer (re)sent its handshake, reply with ours
        // so it (re)learns our `metadata_size`. The leech's periodic driver re-sends
        // its handshake until it gets ours, so this guarantees convergence even if
        // the initial exchange raced or was missed.
        if weHaveMetadata {
            await sendExtensionHandshakeIfSupported()
        }
        // If we lack metadata and the peer advertised a sane size, start fetching.
        // `metadataSize` is already clamped at the handshake-decode boundary; the
        // explicit validity check here is defense-in-depth so a hostile value can
        // never reach `MetadataExchange`.
        if !weHaveMetadata,
           let size = handshake.metadataSize, MetadataExchange.isValidMetadataSize(size),
           peerUTMetadataID != nil {
            metadataExchange = MetadataExchange(infoHash: context.infoHash, metadataSize: size)
            await requestMissingMetadata()
        }
    }

    private func requestMissingMetadata() async {
        guard let exchange = metadataExchange, let peerID = peerUTMetadataID, !requestedMetadata else { return }
        requestedMetadata = true
        // Address requests with the *peer's* advertised ut_metadata id, not our local
        // one — real peers pick their own id (commonly 2 or 3, not 1).
        for piece in exchange.missingPieces {
            let payload = UTMetadataMessage.request(piece: piece).encodePayload()
            try? await transport.send(PeerMessage.extended(id: peerID, payload: payload).encode())
        }
    }

    private func handleUTMetadata(_ payload: [UInt8]) async {
        guard let message = try? UTMetadataMessage.decodePayload(payload) else { return }
        switch message {
        case let .request(piece):
            // Seed side: answer with data if we have metadata.
            guard let peerID = peerUTMetadataID else { return }
            if let served = await delegate?.serveMetadataPiece(piece) {
                let reply = UTMetadataMessage.data(piece: piece, totalSize: served.totalSize, chunk: served.chunk)
                try? await transport.send(PeerMessage.extended(id: peerID, payload: reply.encodePayload()).encode())
            } else {
                let reject = UTMetadataMessage.reject(piece: piece)
                try? await transport.send(PeerMessage.extended(id: peerID, payload: reject.encodePayload()).encode())
            }

        case let .data(piece, _, chunk):
            guard let exchange = metadataExchange else { return }
            exchange.receive(piece: piece, chunk: chunk)
            if exchange.isComplete {
                if let metainfo = try? exchange.assemble() {
                    await delegate?.metadataReceived(metainfo)
                }
            }

        case .reject:
            break  // Try another peer (handled at the torrent level).
        }
    }

    // MARK: - Helpers

    /// Whether the peer is on the loopback / local network (rate-exempt candidate).
    private var isLocalPeer: Bool {
        guard let host = address?.host else { return false }
        return host == "127.0.0.1" || host == "::1" || host.hasPrefix("127.")
            || host.hasPrefix("10.") || host.hasPrefix("192.168.")
    }

    /// Derives a human-readable client name from an Azureus-style peer id prefix.
    static func clientName(from peerID: PeerID) -> String {
        let bytes = peerID.bytes
        if bytes.count >= 8, bytes[0] == UInt8(ascii: "-") {
            let code = String(bytes: bytes[1..<3], encoding: .utf8) ?? "??"
            return "\(code)"
        }
        return "peer"
    }

    /// Updates the context after metadata arrives (gives us the store + metainfo).
    func updateContext(_ newContext: PeerContext) {
        context = newContext
    }
}
