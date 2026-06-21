//
//  DHTNode.swift
//  TorrentKit — DHT
//
//  The DHT participant (BEP-5): one per `Session`, shared by every torrent. It
//  owns the routing table, the UDP transport, and the in-flight transaction map,
//  and exposes the two operations the engine needs — `getPeers(for:)` (an iterative
//  lookup that streams peers) and `announce(infoHash:port:)`. It also answers basic
//  inbound queries (`ping`/`find_node`/`get_peers`/`announce_peer`) so we are a
//  polite, reachable participant.
//
//  Concurrency: an `actor` serializes the routing table and transaction map. The
//  inbound-datagram pump and per-lookup work run as child tasks driven by `start()`
//  / `getPeers`; every outbound query is matched to its response by transaction id
//  via a continuation registered in `pending`.
//

import Foundation

actor DHTNode {
    // MARK: - Identity & config

    let nodeID: DHTNodeID
    private let bootstrapNodes: [String]
    private let transport: DHTTransport

    // MARK: - State

    private var routingTable: RoutingTable
    /// Outbound queries awaiting a response, keyed by transaction id (as a String of
    /// the raw bytes for dictionary hashing).
    private var pending: [TransactionKey: PendingQuery] = [:]
    private var nextTxn: UInt16 = 0
    private var started = false
    private var stopped = false

    /// Tokens we have issued to queriers, so we can (loosely) validate a later
    /// `announce_peer`. Keyed by the querier's IP; value is the issued token.
    private var issuedTokens: [String: [UInt8]] = [:]
    /// Peers other nodes have announced to us, keyed by info-hash. We serve these
    /// back in `get_peers` responses (we are a tiny peer store).
    private var peerStore: [InfoHash: Set<PeerAddress>] = [:]

    /// The background pump task for inbound datagrams.
    private var pumpTask: Task<Void, Never>?

    /// A monotonic clock for transaction timeouts.
    private let clock = ContinuousClock()

    // MARK: - Tuning

    /// How long to wait for a query response before treating it as lost.
    private let queryTimeout: Duration = .seconds(4)

    init(
        nodeID: DHTNodeID = .random(),
        bootstrapNodes: [String],
        transport: DHTTransport
    ) {
        self.nodeID = nodeID
        self.bootstrapNodes = bootstrapNodes
        self.transport = transport
        self.routingTable = RoutingTable(selfID: nodeID)
    }

    /// The locally bound UDP port (for `announce_peer`'s `port` argument).
    var localPort: UInt16 {
        get async { await transport.localPort }
    }

    /// Current routing-table size (status/diagnostics).
    var routingTableSize: Int { routingTable.count }

    // MARK: - Lifecycle

    /// Binds the socket, starts the inbound pump, and bootstraps off the configured
    /// nodes. Idempotent.
    func start() async throws {
        guard !started else { return }
        started = true
        try await transport.start()

        let stream = transport.incoming()
        let me = self
        pumpTask = Task { await me.pump(stream) }

        await bootstrap()
    }

    /// Tears down the pump, fails any pending queries, and stops the transport.
    func stop() async {
        guard !stopped else { return }
        stopped = true
        pumpTask?.cancel()
        pumpTask = nil
        for (_, query) in pending {
            query.continuation.resume(returning: nil)
        }
        pending.removeAll()
        await transport.stop()
    }

    // MARK: - Bootstrap

    /// Resolves and pings the bootstrap hosts, then seeds the table by asking each
    /// for nodes close to *our* id (`find_node(self)`), which fills the buckets
    /// nearest us — the standard Kademlia warm-up.
    private func bootstrap() async {
        var seeds: [PeerAddress] = []
        for entry in bootstrapNodes {
            if let address = await Self.resolve(entry) {
                seeds.append(address)
            }
        }
        // Ask each seed for nodes near us; fold the replies into the table.
        await withTaskGroup(of: Void.self) { group in
            for seed in seeds {
                let me = self
                group.addTask {
                    await me.findNodeBootstrap(seed)
                }
            }
            await group.waitForAll()
        }
    }

    private func findNodeBootstrap(_ address: PeerAddress) async {
        // We don't know the seed's node id yet — it arrives in the response. Send a
        // `find_node(self)` and fold both the responder and its returned nodes in.
        guard let response = await sendQuery(.findNode(id: nodeID, target: nodeID), to: address) else { return }
        routingTable.insert(DHTContact(id: response.id, address: address))
        for node in response.nodes { routingTable.insert(node) }
    }

    /// Resolves a `host:port` string to an IPv4 `PeerAddress`, performing DNS if the
    /// host is a name. Returns `nil` on failure.
    nonisolated static func resolve(_ hostPort: String) async -> PeerAddress? {
        // Split off the port (default 6881).
        guard let lastColon = hostPort.lastIndex(of: ":") else {
            return nil
        }
        let host = String(hostPort[hostPort.startIndex..<lastColon])
        let portString = String(hostPort[hostPort.index(after: lastColon)...])
        guard let port = UInt16(portString) else { return nil }

        // If already a dotted-quad, no DNS needed.
        if KRPCCodec.parseIPv4(host) != nil {
            return PeerAddress(host: host, port: port)
        }
        // Resolve the name to an IPv4 literal so the compact codecs stay simple.
        if let resolved = await DNSResolver.resolveIPv4(host: host) {
            return PeerAddress(host: resolved, port: port)
        }
        // Fall back to the name; Network.framework can still dial it.
        return PeerAddress(host: host, port: port)
    }

    // MARK: - Public operations

    /// Streams peers for `infoHash` via an iterative `get_peers` lookup. The caller
    /// cancels the consuming task to stop the lookup (e.g. once enough peers are in
    /// hand); the lookup also self-terminates on convergence.
    nonisolated func getPeers(for infoHash: InfoHash) -> AsyncStream<PeerAddress> {
        AsyncStream<PeerAddress> { continuation in
            let task = Task { [weak self] in
                guard let self else { continuation.finish(); return }
                await self.runLookup(infoHash: infoHash, continuation: continuation)
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func runLookup(infoHash: InfoHash, continuation: AsyncStream<PeerAddress>.Continuation) async {
        let seeds = routingTable.closest(to: infoHash, count: RoutingTable.k)
        // If we have no nodes yet (bootstrap still warming up), there is nothing to
        // query; the periodic loop in `ManagedTorrent` will retry.
        guard !seeds.isEmpty else { return }

        let me = self
        let lookup = DHTLookup(infoHash: infoHash)
        await lookup.run(
            seeds: seeds,
            query: { contact in
                await me.getPeersQuery(infoHash: infoHash, contact: contact)
            },
            onPeers: { peers in
                for peer in peers { continuation.yield(peer) }
            },
            onToken: { contact, token in
                await me.rememberToken(token, for: contact, infoHash: infoHash)
            }
        )
    }

    /// One `get_peers` round-trip to a contact, mapped to the lookup's result type.
    /// Also folds the responder + its returned nodes into the routing table.
    private func getPeersQuery(infoHash: InfoHash, contact: DHTContact) async -> GetPeersResult? {
        guard let response = await sendQuery(.getPeers(id: nodeID, infoHash: infoHash), to: contact.address) else {
            routingTable.recordFailure(contact.id)
            return nil
        }
        routingTable.insert(DHTContact(id: response.id, address: contact.address))
        for node in response.nodes { routingTable.insert(node) }
        return GetPeersResult(peers: response.values, nodes: response.nodes, token: response.token)
    }

    /// Tokens are stashed per (infoHash, node) for a follow-up `announce_peer`.
    private var lookupTokens: [InfoHash: [PeerAddress: [UInt8]]] = [:]

    private func rememberToken(_ token: [UInt8], for contact: DHTContact, infoHash: InfoHash) {
        lookupTokens[infoHash, default: [:]][contact.address] = token
    }

    /// Best-effort `announce_peer` to the nodes that gave us tokens for `infoHash`,
    /// telling them we serve it on `port`. Run after a lookup so others can find us.
    func announce(infoHash: InfoHash, port: UInt16) async {
        // Refresh the closest set + tokens via a quick lookup if we have none.
        let tokens = lookupTokens[infoHash] ?? [:]
        guard !tokens.isEmpty else { return }
        await withTaskGroup(of: Void.self) { group in
            for (address, token) in tokens {
                let me = self
                group.addTask {
                    _ = await me.sendQuery(
                        .announcePeer(id: me.nodeID, infoHash: infoHash, port: port, token: token, impliedPort: false),
                        to: address
                    )
                }
            }
            await group.waitForAll()
        }
    }

    // MARK: - Query transport (request/response matching)

    /// Sends a query and awaits its matching response (by transaction id), or `nil`
    /// on timeout. The continuation is registered before the datagram goes out so a
    /// fast reply can never race ahead of registration.
    private func sendQuery(_ query: KRPCQuery, to address: PeerAddress) async -> KRPCResponse? {
        guard !stopped else { return nil }
        let txn = nextTransactionID()
        let message = KRPCMessage.query(transactionID: txn, query: query)
        let bytes = message.encoded()
        let key = TransactionKey(txn)

        let response: KRPCResponse? = await withCheckedContinuation { continuation in
            pending[key] = PendingQuery(continuation: continuation)
            let me = self
            // Arm a timeout that resolves the continuation with `nil` if no reply.
            Task {
                try? await Task.sleep(for: queryTimeout)
                await me.expire(key)
            }
            Task { await transport.send(bytes, to: address) }
        }
        return response
    }

    /// Resolves a pending query as timed-out (no-op if already answered).
    private func expire(_ key: TransactionKey) {
        guard let query = pending.removeValue(forKey: key) else { return }
        query.continuation.resume(returning: nil)
    }

    private func nextTransactionID() -> [UInt8] {
        let value = nextTxn
        nextTxn &+= 1
        return [UInt8(value >> 8), UInt8(value & 0xFF)]
    }

    // MARK: - Inbound pump

    /// Reads inbound datagrams, decoding each and dispatching it to either the
    /// response-matcher (for replies to our queries) or the query responder.
    private func pump(_ stream: AsyncStream<DHTDatagram>) async {
        for await datagram in stream {
            if Task.isCancelled { break }
            handleDatagram(datagram)
        }
    }

    private func handleDatagram(_ datagram: DHTDatagram) {
        guard let message = try? KRPCMessage.decode(datagram.bytes) else { return }
        switch message {
        case let .response(transactionID, response):
            let key = TransactionKey(transactionID)
            if let query = pending.removeValue(forKey: key) {
                routingTable.recordSuccess(response.id)
                query.continuation.resume(returning: response)
            }
        case let .error(transactionID, _, _):
            let key = TransactionKey(transactionID)
            if let query = pending.removeValue(forKey: key) {
                query.continuation.resume(returning: nil)
            }
        case let .query(transactionID, query):
            answerQuery(query, transactionID: transactionID, from: datagram.from)
        }
    }

    // MARK: - Responder side (be a polite participant)

    private func answerQuery(_ query: KRPCQuery, transactionID: [UInt8], from: PeerAddress) {
        // Learn the querier (its id is in every query).
        routingTable.insert(DHTContact(id: query.senderID, address: from))

        let response: KRPCResponse
        switch query {
        case .ping:
            response = KRPCResponse(id: nodeID)

        case let .findNode(_, target):
            let nodes = routingTable.closest(to: target, count: RoutingTable.k)
            response = KRPCResponse(id: nodeID, nodes: nodes)

        case let .getPeers(_, infoHash):
            let token = makeToken(for: from)
            issuedTokens[from.host] = token
            let stored = peerStore[infoHash].map(Array.init) ?? []
            if stored.isEmpty {
                let nodes = routingTable.closest(to: infoHash, count: RoutingTable.k)
                response = KRPCResponse(id: nodeID, nodes: nodes, token: token)
            } else {
                response = KRPCResponse(id: nodeID, values: stored, token: token)
            }

        case let .announcePeer(_, infoHash, port, token, impliedPort):
            // Validate the token loosely against what we issued to this IP.
            if issuedTokens[from.host] == token {
                let effectivePort = impliedPort ? from.port : port
                if effectivePort != 0 {
                    peerStore[infoHash, default: []].insert(PeerAddress(host: from.host, port: effectivePort))
                }
            }
            response = KRPCResponse(id: nodeID)
        }

        let reply = KRPCMessage.response(transactionID: transactionID, response: response)
        let bytes = reply.encoded()
        Task { await transport.send(bytes, to: from) }
    }

    /// A simple write token bound to the querier's IP (sufficient for v1; not a
    /// rotating SHA-1 token — see report).
    private func makeToken(for address: PeerAddress) -> [UInt8] {
        var token = Array("tk".utf8)
        token.append(contentsOf: Array(address.host.utf8.prefix(8)))
        return token
    }

    // MARK: - Test seams

    /// Pre-seeds the routing table (tests that drive lookups over the mock cloud).
    func seedRoutingTableForTesting(_ contacts: [DHTContact]) {
        for contact in contacts { routingTable.insert(contact) }
    }

    /// Stores a peer for an info-hash so this node serves it in `get_peers` (tests).
    func injectStoredPeerForTesting(infoHash: InfoHash, peer: PeerAddress) {
        peerStore[infoHash, default: []].insert(peer)
    }
}

// MARK: - Supporting types

/// A pending outbound query awaiting its response.
private struct PendingQuery {
    let continuation: CheckedContinuation<KRPCResponse?, Never>
}

/// A hashable wrapper over a raw transaction-id byte string.
private struct TransactionKey: Hashable {
    let bytes: [UInt8]
    init(_ bytes: [UInt8]) { self.bytes = bytes }
}

/// Minimal async DNS resolution to an IPv4 literal, via `NWConnection`'s resolver
/// is overkill; we use `getaddrinfo` off the main actor through a continuation.
enum DNSResolver {
    /// Resolves a hostname to its first IPv4 address (dotted quad), or `nil`.
    static func resolveIPv4(host: String) async -> String? {
        await withCheckedContinuation { (continuation: CheckedContinuation<String?, Never>) in
            DispatchQueue.global(qos: .utility).async {
                var hints = addrinfo()
                hints.ai_family = AF_INET
                hints.ai_socktype = SOCK_DGRAM
                var result: UnsafeMutablePointer<addrinfo>?
                let status = getaddrinfo(host, nil, &hints, &result)
                guard status == 0, let first = result else {
                    continuation.resume(returning: nil)
                    return
                }
                defer { freeaddrinfo(result) }
                var node: UnsafeMutablePointer<addrinfo>? = first
                while let current = node {
                    if current.pointee.ai_family == AF_INET, let sa = current.pointee.ai_addr {
                        var addr = sockaddr_in()
                        memcpy(&addr, sa, Int(MemoryLayout<sockaddr_in>.size))
                        var raw = addr.sin_addr
                        var buffer = [UInt8](repeating: 0, count: Int(INET_ADDRSTRLEN))
                        let written = buffer.withUnsafeMutableBufferPointer { ptr in
                            inet_ntop(AF_INET, &raw, ptr.baseAddress, socklen_t(INET_ADDRSTRLEN))
                        }
                        if written != nil {
                            let nullIndex = buffer.firstIndex(of: 0) ?? buffer.count
                            continuation.resume(returning: String(decoding: buffer[..<nullIndex], as: UTF8.self))
                            return
                        }
                    }
                    node = current.pointee.ai_next
                }
                continuation.resume(returning: nil)
            }
        }
    }
}
