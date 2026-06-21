//
//  PeerTransport.swift
//  TorrentKit — PeerWire
//
//  An async wrapper over an `NWConnection` TCP socket for a peer: connect, send
//  bytes, receive a stream of inbound chunks via an `AsyncStream`. Bridges
//  Network.framework callbacks to structured concurrency; the socket is cancelled
//  on teardown.
//

import Foundation
import Network

/// A TCP byte transport for one peer over `NWConnection`.
final class PeerTransport: @unchecked Sendable {
    // `@unchecked Sendable`: mutable state is the `NWConnection` (thread-safe API)
    // plus continuations guarded by a lock; the owning `PeerConnection` actor
    // serializes higher-level use.
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var startContinuation: CheckedContinuation<Void, Error>?
    private var didResumeStart = false

    /// Wraps an already-created connection (inbound accept or outbound dial).
    init(connection: NWConnection, label: String) {
        self.connection = connection
        self.queue = DispatchQueue(label: "tk.peer.\(label)")
    }

    /// Creates an outbound connection to `address`.
    convenience init(outboundTo address: PeerAddress) {
        let host = NWEndpoint.Host(address.host)
        let port = NWEndpoint.Port(rawValue: address.port) ?? .any
        let params = NWParameters.tcp
        let connection = NWConnection(host: host, port: port, using: params)
        self.init(connection: connection, label: "\(address.host).\(address.port)")
    }

    /// Starts the connection and resolves once ready (or throws on failure).
    ///
    /// If the owning task is cancelled while we are suspended waiting for the
    /// connection to come up, the cancellation handler cancels the socket, which
    /// drives a `.cancelled` state and resumes the continuation exactly once —
    /// so a cancelled dial unwinds deterministically instead of leaking.
    func start() async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                lock.lock()
                startContinuation = continuation
                lock.unlock()
                connection.stateUpdateHandler = { [weak self] state in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        self.resumeStart(with: .success(()))
                    case let .failed(error):
                        self.resumeStart(with: .failure(error))
                    case let .waiting(error):
                        // For loopback dialing, a waiting state usually means the
                        // listener isn't up yet; surface it as a failure so the dialer
                        // can retry rather than hang.
                        self.resumeStart(with: .failure(error))
                    case .cancelled:
                        self.resumeStart(with: .failure(PeerWireError.connectionClosed))
                    default:
                        break
                    }
                }
                // If cancellation already fired before the handler was installed,
                // tear down now so the continuation can't be stranded.
                if Task.isCancelled { connection.cancel() }
                connection.start(queue: queue)
            }
        } onCancel: {
            connection.cancel()
        }
    }

    private func resumeStart(with result: Result<Void, Error>) {
        lock.lock()
        guard !didResumeStart, let continuation = startContinuation else {
            lock.unlock()
            return
        }
        didResumeStart = true
        startContinuation = nil
        lock.unlock()
        continuation.resume(with: result)
    }

    /// Sends bytes, awaiting transport acknowledgement.
    func send(_ bytes: [UInt8]) async throws {
        guard !bytes.isEmpty else { return }
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            connection.send(content: Data(bytes), completion: .contentProcessed { error in
                if let error {
                    continuation.resume(throwing: error)
                } else {
                    continuation.resume()
                }
            })
        }
    }

    /// Receives the next inbound chunk (1…64 KiB). Returns `nil` at clean EOF.
    func receive() async throws -> [UInt8]? {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[UInt8]?, Error>) in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
                if let error {
                    continuation.resume(throwing: error)
                } else if let data, !data.isEmpty {
                    continuation.resume(returning: Array(data))
                } else if isComplete {
                    continuation.resume(returning: nil)  // clean EOF
                } else {
                    continuation.resume(returning: [])   // empty, keep reading
                }
            }
        }
    }

    /// The remote endpoint, if resolvable.
    var remoteAddress: PeerAddress? {
        if case let .hostPort(host, port) = connection.endpoint {
            let hostString: String
            switch host {
            case let .ipv4(address): hostString = "\(address)"
            case let .ipv6(address): hostString = "\(address)"
            case let .name(name, _): hostString = name
            @unknown default: hostString = "\(host)"
            }
            return PeerAddress(host: hostString, port: port.rawValue)
        }
        return nil
    }

    /// Cancels the socket.
    func cancel() {
        connection.cancel()
    }
}
