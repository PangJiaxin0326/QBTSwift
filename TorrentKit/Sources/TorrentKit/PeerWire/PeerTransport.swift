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

    // MARK: - Cipher seam (MSE/PE)
    //
    // After the MSE handshake negotiates RC4, the owning connection installs a
    // per-direction cipher here. Once installed, `send` encrypts and `receive`
    // decrypts transparently — the rest of the peer wire (BT handshake + message
    // loop) is unaware encryption is in play. The cipher lock is separate from the
    // start lock and is held only for the (cheap, in-memory) RC4 transform.
    //
    // `pushback` holds already-decrypted leftover payload bytes the handshake
    // over-read (e.g. the start of B's encrypted BT handshake that arrived
    // coalesced with the VC). The next `receive()` returns these first, ahead of
    // any new socket bytes, preserving stream order.
    private let cipherLock = NSLock()
    private var sendCipher: RC4?
    private var recvCipher: RC4?
    private var pushback: [UInt8] = []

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

    /// Installs the negotiated per-direction RC4 ciphers and pushes back any
    /// already-decrypted leftover payload bytes the handshake over-read.
    ///
    /// After this call, ``send(_:)`` encrypts with `send` and ``receive()``
    /// decrypts with `recv`. `leftover` (plaintext, already decrypted by the
    /// handshake) is returned first by the next ``receive()``, preserving order.
    /// Pass `nil` ciphers to select plaintext while still pushing back leftover.
    func installCipher(send: RC4?, recv: RC4?, leftover: [UInt8]) {
        cipherLock.lock()
        sendCipher = send
        recvCipher = recv
        if !leftover.isEmpty { pushback.append(contentsOf: leftover) }
        cipherLock.unlock()
    }

    /// Sends bytes over the RAW socket, bypassing any installed cipher. Used by the
    /// MSE handshake, which runs before the cipher is installed.
    func sendRaw(_ bytes: [UInt8]) async throws {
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

    /// Receives the next RAW inbound chunk, bypassing any installed cipher. Used by
    /// the MSE handshake. Returns `nil` at clean EOF.
    func receiveRaw() async throws -> [UInt8]? {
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

    /// Sends bytes, awaiting transport acknowledgement. Encrypts transparently
    /// once a cipher is installed.
    func send(_ bytes: [UInt8]) async throws {
        guard !bytes.isEmpty else { return }
        try await sendRaw(encryptForSend(bytes))
    }

    /// Receives the next inbound chunk (1…64 KiB). Returns `nil` at clean EOF.
    /// Decrypts transparently once a cipher is installed, and returns any
    /// pushed-back (already-decrypted) leftover bytes first.
    func receive() async throws -> [UInt8]? {
        // Drain pushback (already-decrypted) before touching the socket.
        if let buffered = takePushback() { return buffered }
        guard let raw = try await receiveRaw() else { return nil }
        guard !raw.isEmpty else { return [] }
        return decryptReceived(raw)
    }

    // MARK: - Synchronous cipher-state access (lock held only here)

    /// Encrypts `bytes` with the installed send cipher (or returns them unchanged).
    private func encryptForSend(_ bytes: [UInt8]) -> [UInt8] {
        cipherLock.lock()
        defer { cipherLock.unlock() }
        return sendCipher?.process(bytes) ?? bytes
    }

    /// Decrypts `bytes` with the installed recv cipher (or returns them unchanged).
    private func decryptReceived(_ bytes: [UInt8]) -> [UInt8] {
        cipherLock.lock()
        defer { cipherLock.unlock() }
        return recvCipher?.process(bytes) ?? bytes
    }

    /// Returns and clears any pushed-back (already-decrypted) leftover bytes.
    private func takePushback() -> [UInt8]? {
        cipherLock.lock()
        defer { cipherLock.unlock() }
        guard !pushback.isEmpty else { return nil }
        let out = pushback
        pushback = []
        return out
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
