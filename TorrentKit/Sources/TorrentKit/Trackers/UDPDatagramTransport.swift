//
//  UDPDatagramTransport.swift
//  TorrentKit — Trackers
//
//  A minimal async wrapper over an `NWConnection` UDP socket: start, send one
//  datagram, receive one datagram with a timeout. Bridges Network.framework's
//  callback API to async/await via continuations. Used by the UDP tracker (and
//  reusable by DHT in Slice C).
//

import Foundation
import Network

/// A short-lived UDP "connection" (Network.framework connected-UDP) to one host.
final class UDPDatagramTransport: @unchecked Sendable {
    // `@unchecked Sendable`: the only mutable state is the `NWConnection`, whose
    // methods are themselves thread-safe, and the start continuation guarded by a
    // lock. Callers serialize send/receive.
    private let connection: NWConnection
    private let queue: DispatchQueue
    private let lock = NSLock()
    private var startContinuation: CheckedContinuation<Void, Error>?
    private var didResumeStart = false

    init(host: String, port: UInt16) {
        let endpointHost = NWEndpoint.Host(host)
        let endpointPort = NWEndpoint.Port(rawValue: port) ?? .any
        self.connection = NWConnection(host: endpointHost, port: endpointPort, using: .udp)
        self.queue = DispatchQueue(label: "tk.udp.\(host).\(port)")
    }

    /// Starts the connection and resolves once it is ready (or fails).
    ///
    /// A cancellation while suspended cancels the socket, driving a `.cancelled`
    /// state that resumes the continuation exactly once — no leak on cancel.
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
                        // No satisfiable path (network down / host unreachable):
                        // fail fast instead of hanging. Tracker announces are
                        // advisory and short-lived, so a `.waiting` socket resolves
                        // as a failure here, matching `PeerTransport.start()`.
                        self.resumeStart(with: .failure(error))
                    case .cancelled:
                        self.resumeStart(with: .failure(TrackerError.transport("cancelled")))
                    default:
                        break
                    }
                }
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

    /// Sends a single datagram.
    func send(_ bytes: [UInt8]) async throws {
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

    /// Receives a single datagram, failing after `timeout`.
    func receive(timeout: Duration) async throws -> [UInt8] {
        try await withThrowingTaskGroup(of: [UInt8].self) { group in
            group.addTask { [connection] in
                // The `receiveMessage` callback fires exactly once; guard the resume
                // so it stays single-resume, and cancel the socket on task
                // cancellation (timeout) so a never-arriving datagram resolves the
                // continuation deterministically instead of stranding it.
                let resumed = ResumeGuard()
                return try await withTaskCancellationHandler {
                    try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<[UInt8], Error>) in
                        connection.receiveMessage { data, _, _, error in
                            guard resumed.claim() else { return }
                            if let error {
                                continuation.resume(throwing: error)
                            } else if let data, !data.isEmpty {
                                continuation.resume(returning: Array(data))
                            } else {
                                continuation.resume(throwing: TrackerError.malformedResponse("empty datagram"))
                            }
                        }
                    }
                } onCancel: {
                    connection.cancel()
                }
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw TrackerError.timedOut
            }
            guard let result = try await group.next() else {
                throw TrackerError.timedOut
            }
            group.cancelAll()
            return result
        }
    }

    /// Cancels the underlying socket.
    func cancel() {
        connection.cancel()
    }
}

/// A thread-safe one-shot latch: `claim()` returns `true` exactly once, so a
/// continuation guarded by it is resumed at most once across racing callbacks.
private final class ResumeGuard: @unchecked Sendable {
    private let lock = NSLock()
    private var done = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if done { return false }
        done = true
        return true
    }
}
