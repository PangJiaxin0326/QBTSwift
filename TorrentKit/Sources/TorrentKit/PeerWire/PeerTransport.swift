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
    ///
    /// Cancellation-safe: if the awaiting task is cancelled while the send is
    /// in flight, the socket is cancelled and the continuation is resumed (exactly
    /// once) with `CancellationError`. Without this, a cancelled send — e.g. when
    /// the MSE handshake's wall-clock timeout fires and `cancelAll()`s the drive
    /// task — would strand the `NWConnection.send` completion and the awaiting task
    /// would hang forever, because Network.framework never invokes the completion
    /// for bytes it can't flush to a stalled peer.
    func sendRaw(_ bytes: [UInt8]) async throws {
        guard !bytes.isEmpty else { return }
        let box = ContinuationBox<Void>()
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                box.install(continuation)
                connection.send(content: Data(bytes), completion: .contentProcessed { error in
                    if let error {
                        box.resume(throwing: error)
                    } else {
                        box.resume(returning: ())
                    }
                })
            }
        } onCancel: {
            box.cancel()
            connection.cancel()
        }
    }

    /// Receives the next RAW inbound chunk, bypassing any installed cipher. Used by
    /// the MSE handshake. Returns `nil` at clean EOF.
    ///
    /// Cancellation-safe: a cancellation while suspended cancels the socket and
    /// resumes the continuation (exactly once) with `CancellationError`. This is the
    /// load-bearing tear-down path for the MSE handshake — its bounded reads block
    /// here waiting for a peer that is itself mid-handshake, so when the handshake's
    /// timeout (or a torrent teardown) cancels the drive task, this receive MUST
    /// unwind. A bare `withCheckedThrowingContinuation` (no cancellation handler)
    /// would leave the `NWConnection.receive` callback pending for bytes that never
    /// arrive, stranding the continuation and deadlocking the whole connection at
    /// 0% CPU with its socket held open.
    func receiveRaw() async throws -> [UInt8]? {
        let box = ContinuationBox<[UInt8]?>()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[UInt8]?, Error>) in
                box.install(continuation)
                connection.receive(minimumIncompleteLength: 1, maximumLength: 65536) { data, _, isComplete, error in
                    if let error {
                        box.resume(throwing: error)
                    } else if let data, !data.isEmpty {
                        box.resume(returning: Array(data))
                    } else if isComplete {
                        box.resume(returning: nil)   // clean EOF
                    } else {
                        box.resume(returning: [])     // empty, keep reading
                    }
                }
            }
        } onCancel: {
            box.cancel()
            connection.cancel()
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

/// A one-shot, thread-safe continuation wrapper that enforces *exactly-once*
/// resume across the race between an `NWConnection` completion callback and a task
/// cancellation handler.
///
/// The hazard it closes: an `NWConnection.send`/`receive` callback and the
/// surrounding task's `onCancel` handler run on independent threads and either may
/// fire first (or both, nearly simultaneously). Resuming a `CheckedContinuation`
/// twice traps; resuming it zero times hangs the task forever. This box serializes
/// the two paths under a lock so the first resume wins and any later one is a
/// no-op, and it handles the case where cancellation arrives *before* the
/// continuation is even installed (it then resumes immediately on install).
private final class ContinuationBox<T: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<T, Error>?
    private var finished = false
    private var cancelledBeforeInstall = false

    /// Stores the continuation. If cancellation already fired, resumes immediately
    /// with `CancellationError` so the await cannot be stranded.
    ///
    /// The resume is performed inside the critical section. `CheckedContinuation`
    /// resume is non-blocking (it just schedules the awaiting task), so holding the
    /// lock across it is cheap and serializes it against the cancel/callback paths.
    func install(_ continuation: CheckedContinuation<T, Error>) {
        lock.lock()
        defer { lock.unlock() }
        if cancelledBeforeInstall {
            finished = true
            continuation.resume(throwing: CancellationError())
            return
        }
        self.continuation = continuation
    }

    /// Resumes successfully with `value` (first resume wins). `T: Sendable` keeps
    /// the value safely transferable across the callback thread → awaiting task.
    func resume(returning value: T) {
        lock.lock()
        defer { lock.unlock() }
        guard !finished, let continuation else { return }
        finished = true
        self.continuation = nil
        continuation.resume(returning: value)
    }

    /// Resumes by throwing `error` (first resume wins).
    func resume(throwing error: Error) {
        lock.lock()
        defer { lock.unlock() }
        guard !finished, let continuation else { return }
        finished = true
        self.continuation = nil
        continuation.resume(throwing: error)
    }

    /// Resumes with `CancellationError` (first resume wins). If the continuation
    /// has not been installed yet, defers the cancellation to `install`.
    func cancel() {
        lock.lock()
        defer { lock.unlock() }
        if finished { return }
        guard let continuation else {
            cancelledBeforeInstall = true
            return
        }
        finished = true
        self.continuation = nil
        continuation.resume(throwing: CancellationError())
    }
}
