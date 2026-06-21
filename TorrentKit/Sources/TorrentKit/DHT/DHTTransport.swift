//
//  DHTTransport.swift
//  TorrentKit — DHT
//
//  The UDP datagram seam the DHT speaks over. `DHTNode` only ever sends bytes to a
//  `PeerAddress` and consumes an async stream of `(sender, bytes)` datagrams, so it
//  is fully testable against the in-memory `MockDHTTransport`: a synthetic DHT
//  cloud where every "node" is just a registered transport. The real
//  `UDPDHTTransport` binds one `NWConnection`-per-remote plus an `NWListener` for
//  inbound queries.
//
//  Mutable state is guarded by `Synchronization.Mutex` (async-safe, no actor hop),
//  since `NWConnection`/`NWListener` callbacks fire on a `DispatchQueue` outside any
//  actor and must publish into the inbound stream race-free.
//

import Foundation
import Network
import Synchronization

/// One received datagram: the sender's endpoint plus the raw bytes.
struct DHTDatagram: Sendable {
    let from: PeerAddress
    let bytes: [UInt8]
}

/// The minimal UDP datagram interface the DHT needs. Implementations bridge real
/// sockets or an in-memory cloud; `DHTNode` is agnostic.
protocol DHTTransport: Sendable {
    /// Binds the socket. The bound local port is reported via ``localPort``.
    func start() async throws
    /// The locally bound UDP port (0 until started, or for transports without one).
    var localPort: UInt16 { get async }
    /// Sends one datagram to `address` (best-effort; errors are swallowed at the
    /// DHT layer since UDP is lossy by nature).
    func send(_ bytes: [UInt8], to address: PeerAddress) async
    /// A stream of every inbound datagram. One stream per transport lifetime.
    func incoming() -> AsyncStream<DHTDatagram>
    /// Tears down all sockets.
    func stop() async
}

// MARK: - In-memory mock

/// A deterministic in-memory transport for tests: routes datagrams to registered
/// peer transports with no real I/O. A "cloud" of mock DHT nodes is wired up by
/// giving each its own transport over a shared `MockDHTCloud`.
final class MockDHTTransport: DHTTransport, Sendable {
    /// The address this transport is reachable at within the mock cloud.
    let address: PeerAddress

    private let cloud: MockDHTCloud
    private let continuation = Mutex<AsyncStream<DHTDatagram>.Continuation?>(nil)

    init(address: PeerAddress, cloud: MockDHTCloud) {
        self.address = address
        self.cloud = cloud
    }

    func start() async throws {
        await cloud.register(self)
    }

    var localPort: UInt16 { get async { address.port } }

    func send(_ bytes: [UInt8], to address: PeerAddress) async {
        await cloud.deliver(bytes, from: self.address, to: address)
    }

    func incoming() -> AsyncStream<DHTDatagram> {
        let (stream, cont) = AsyncStream<DHTDatagram>.makeStream(bufferingPolicy: .unbounded)
        continuation.withLock { $0 = cont }
        return stream
    }

    /// Called by the cloud to hand this transport an inbound datagram.
    func receive(_ datagram: DHTDatagram) {
        let cont = continuation.withLock { $0 }
        cont?.yield(datagram)
    }

    func stop() async {
        let cont = continuation.withLock { value -> AsyncStream<DHTDatagram>.Continuation? in
            defer { value = nil }
            return value
        }
        cont?.finish()
        await cloud.unregister(self.address)
    }
}

/// The in-memory router connecting `MockDHTTransport`s. Delivery is scheduled on
/// the actor, making lookups deterministic and free of real timing.
actor MockDHTCloud {
    private var transports: [PeerAddress: MockDHTTransport] = [:]
    /// Optional per-delivery hook (e.g. to drop some datagrams) for tests.
    private let onDeliver: (@Sendable (PeerAddress, PeerAddress) -> Bool)?

    /// - Parameter onDeliver: returns `true` to deliver a datagram from→to, `false`
    ///   to drop it. `nil` delivers everything.
    init(onDeliver: (@Sendable (PeerAddress, PeerAddress) -> Bool)? = nil) {
        self.onDeliver = onDeliver
    }

    func register(_ transport: MockDHTTransport) {
        transports[transport.address] = transport
    }

    func unregister(_ address: PeerAddress) {
        transports[address] = nil
    }

    func deliver(_ bytes: [UInt8], from: PeerAddress, to: PeerAddress) {
        if let onDeliver, !onDeliver(from, to) { return }
        guard let target = transports[to] else { return }
        target.receive(DHTDatagram(from: from, bytes: bytes))
    }
}

// MARK: - Real UDP transport (Network.framework)

/// A real UDP DHT socket: one `NWListener` bound to our port for inbound queries
/// (Network.framework spawns one connection per remote flow), plus a small pool of
/// outbound `NWConnection`s keyed by remote endpoint for queries we initiate.
final class UDPDHTTransport: DHTTransport, Sendable {
    /// All mutable state, guarded as one unit so callbacks publish race-free.
    private struct State {
        var listener: NWListener?
        var boundPort: UInt16 = 0
        var continuation: AsyncStream<DHTDatagram>.Continuation?
        var outbound: [String: NWConnection] = [:]
        var inboundFlows: [ObjectIdentifier: NWConnection] = [:]
        /// Inbound flows keyed by remote `host:port`, so a reply to a query reuses
        /// the exact flow it arrived on (the only socket with the correct 5-tuple
        /// back to the querier — a fresh outbound socket would be filtered out).
        var inboundByRemote: [String: NWConnection] = [:]
        var stopped = false
    }

    private let requestedPort: UInt16
    private let queue = DispatchQueue(label: "tk.dht.udp")
    private let state = Mutex(State())

    init(port: UInt16) {
        self.requestedPort = port
    }

    func start() async throws {
        let parameters = NWParameters.udp
        parameters.allowLocalEndpointReuse = true
        let nwPort: NWEndpoint.Port = requestedPort == 0 ? .any : (NWEndpoint.Port(rawValue: requestedPort) ?? .any)
        let listener: NWListener
        do {
            listener = try NWListener(using: parameters, on: nwPort)
        } catch {
            throw TorrentKitError.network("dht listener: \(error)")
        }
        state.withLock { $0.listener = listener }

        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            let box = DHTContinuationBox(cont)
            listener.stateUpdateHandler = { [weak self] update in
                guard let self else { return }
                switch update {
                case .ready:
                    self.state.withLock { $0.boundPort = listener.port?.rawValue ?? 0 }
                    box.resume(with: .success(()))
                case let .failed(error):
                    box.resume(with: .failure(TorrentKitError.network("dht listen failed: \(error)")))
                default:
                    break
                }
            }
            listener.newConnectionHandler = { [weak self] connection in
                self?.acceptInboundFlow(connection)
            }
            listener.start(queue: queue)
        }
    }

    var localPort: UInt16 {
        get async { state.withLock { $0.boundPort } }
    }

    func incoming() -> AsyncStream<DHTDatagram> {
        let (stream, cont) = AsyncStream<DHTDatagram>.makeStream(bufferingPolicy: .bufferingNewest(512))
        state.withLock { $0.continuation = cont }
        return stream
    }

    func send(_ bytes: [UInt8], to address: PeerAddress) async {
        let connection = connectionFor(address)
        connection.send(content: Data(bytes), completion: .idempotent)
    }

    func stop() async {
        let (out, flows, listener, cont): ([NWConnection], [NWConnection], NWListener?, AsyncStream<DHTDatagram>.Continuation?) =
            state.withLock { s in
                s.stopped = true
                let result = (Array(s.outbound.values), Array(s.inboundFlows.values), s.listener, s.continuation)
                s.outbound.removeAll()
                s.inboundFlows.removeAll()
                s.inboundByRemote.removeAll()
                s.listener = nil
                s.continuation = nil
                return result
            }
        for connection in out { connection.cancel() }
        for connection in flows { connection.cancel() }
        listener?.cancel()
        cont?.finish()
    }

    // MARK: - Internals

    /// Returns the connection to use for `address`: an existing inbound flow from
    /// that remote (so replies travel back on the correct 5-tuple), else an existing
    /// or freshly-created outbound connection.
    private func connectionFor(_ address: PeerAddress) -> NWConnection {
        let key = "\(address.host):\(address.port)"
        let existing = state.withLock { $0.inboundByRemote[key] ?? $0.outbound[key] }
        if let existing { return existing }

        let host = NWEndpoint.Host(address.host)
        let port = NWEndpoint.Port(rawValue: address.port) ?? .any
        let connection = NWConnection(host: host, port: port, using: .udp)
        let shouldStart = state.withLock { s -> Bool in
            if s.stopped { return false }
            // Re-check under lock in case a concurrent caller created one first.
            if let existing = s.outbound[key] {
                _ = existing
                return false
            }
            s.outbound[key] = connection
            return true
        }
        if shouldStart {
            startOutbound(connection)
            return connection
        }
        // A racing caller won; return theirs (or this one if stopped).
        return state.withLock { $0.outbound[key] } ?? connection
    }

    /// Starts an outbound connection and arms its receive loop (peers reply on the
    /// same flow with responses to our queries).
    private func startOutbound(_ connection: NWConnection) {
        connection.stateUpdateHandler = { [weak self, weak connection] update in
            guard let self, let connection else { return }
            if case .failed = update { self.dropOutbound(connection) }
            if case .cancelled = update { self.dropOutbound(connection) }
        }
        connection.start(queue: queue)
        receiveLoop(on: connection)
    }

    private func dropOutbound(_ connection: NWConnection) {
        state.withLock { s in
            if let key = s.outbound.first(where: { $0.value === connection })?.key {
                s.outbound[key] = nil
            }
        }
    }

    /// Handles an inbound flow the listener created for a remote that queried us.
    /// The flow is indexed by its remote endpoint so a reply reuses it (Network.f
    /// connected-UDP delivers our reply on the correct 5-tuple back to the querier).
    private func acceptInboundFlow(_ connection: NWConnection) {
        let remoteKey = Self.remoteKey(connection.endpoint)
        let proceed = state.withLock { s -> Bool in
            if s.stopped { return false }
            s.inboundFlows[ObjectIdentifier(connection)] = connection
            if let remoteKey { s.inboundByRemote[remoteKey] = connection }
            return true
        }
        guard proceed else { connection.cancel(); return }
        connection.stateUpdateHandler = { [weak self, weak connection] update in
            guard let self, let connection else { return }
            switch update {
            case .failed, .cancelled:
                self.state.withLock { s in
                    s.inboundFlows[ObjectIdentifier(connection)] = nil
                    if let remoteKey, s.inboundByRemote[remoteKey] === connection {
                        s.inboundByRemote[remoteKey] = nil
                    }
                }
            default:
                break
            }
        }
        connection.start(queue: queue)
        receiveLoop(on: connection)
    }

    /// `host:port` for an `NWEndpoint`, matching the keys used in the connection maps.
    private static func remoteKey(_ endpoint: NWEndpoint) -> String? {
        let address = endpointAddress(endpoint)
        guard address.port != 0 else { return nil }
        return "\(address.host):\(address.port)"
    }

    /// Pumps datagrams off a connection into the inbound stream until it closes.
    private func receiveLoop(on connection: NWConnection) {
        connection.receiveMessage { [weak self, weak connection] data, _, _, error in
            guard let self, let connection else { return }
            if let data, !data.isEmpty {
                let from = Self.endpointAddress(connection.endpoint)
                let (cont, stopped) = self.state.withLock { ($0.continuation, $0.stopped) }
                if !stopped { cont?.yield(DHTDatagram(from: from, bytes: Array(data))) }
            }
            if error == nil {
                let stopped = self.state.withLock { $0.stopped }
                if !stopped { self.receiveLoop(on: connection) }
            }
        }
    }

    /// Best-effort extraction of `host:port` from an `NWEndpoint` (for the sender).
    private static func endpointAddress(_ endpoint: NWEndpoint) -> PeerAddress {
        switch endpoint {
        case let .hostPort(host, port):
            let hostString: String
            switch host {
            case let .ipv4(addr): hostString = ipv4String(addr)
            case let .ipv6(addr): hostString = "\(addr)"
            case let .name(name, _): hostString = name
            @unknown default: hostString = "\(host)"
            }
            return PeerAddress(host: hostString, port: port.rawValue)
        default:
            return PeerAddress(host: "0.0.0.0", port: 0)
        }
    }

    private static func ipv4String(_ addr: IPv4Address) -> String {
        let bytes = addr.rawValue
        guard bytes.count == 4 else { return "\(addr)" }
        return "\(bytes[0]).\(bytes[1]).\(bytes[2]).\(bytes[3])"
    }
}

/// A one-shot continuation wrapper enforcing a single resume across NW callbacks.
private final class DHTContinuationBox: @unchecked Sendable {
    private let continuation = Mutex<CheckedContinuation<Void, Error>?>(nil)

    init(_ continuation: CheckedContinuation<Void, Error>) {
        self.continuation.withLock { $0 = continuation }
    }

    func resume(with result: Result<Void, Error>) {
        let c = continuation.withLock { value -> CheckedContinuation<Void, Error>? in
            defer { value = nil }
            return value
        }
        c?.resume(with: result)
    }
}
