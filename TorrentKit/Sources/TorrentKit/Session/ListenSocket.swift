//
//  ListenSocket.swift
//  TorrentKit — Session
//
//  A best-effort inbound TCP listener (`NWListener`). Accepted connections are
//  handed to the session, which routes each to the right torrent after reading
//  the handshake's info-hash. For the loopback self-test this binds 127.0.0.1 and
//  feeds the seeding torrent its inbound peer.
//

import Foundation
import Network

/// A best-effort inbound peer listener.
final class ListenSocket: @unchecked Sendable {
    // `@unchecked Sendable`: the `NWListener` API is thread-safe; the accept sink
    // is set once before `start()` and read on the listener queue.
    private let listener: NWListener
    private let queue = DispatchQueue(label: "tk.listen")
    private let onAccept: @Sendable (NWConnection) -> Void

    /// The port the listener actually bound, available after `start()`.
    private(set) var boundPort: UInt16 = 0

    /// Creates a listener on `port` (0 = ephemeral), accepting on `127.0.0.1` and
    /// any interface. Throws if the listener cannot be created.
    init(port: UInt16, onAccept: @escaping @Sendable (NWConnection) -> Void) throws {
        self.onAccept = onAccept
        let parameters = NWParameters.tcp
        parameters.allowLocalEndpointReuse = true
        let nwPort: NWEndpoint.Port = port == 0 ? .any : (NWEndpoint.Port(rawValue: port) ?? .any)
        do {
            self.listener = try NWListener(using: parameters, on: nwPort)
        } catch {
            throw TorrentKitError.network("listener: \(error)")
        }
    }

    /// Starts listening and resolves once the port is bound (or fails).
    ///
    /// A cancellation while suspended cancels the listener, driving a `.cancelled`
    /// state that resumes the continuation exactly once — no leak on cancel.
    func start() async throws {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
                let box = ContinuationBox(continuation)
                listener.stateUpdateHandler = { [weak self] state in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        self.boundPort = self.listener.port?.rawValue ?? 0
                        box.resume(with: .success(()))
                    case let .failed(error):
                        box.resume(with: .failure(TorrentKitError.network("listen failed: \(error)")))
                    case .cancelled:
                        box.resume(with: .failure(TorrentKitError.cancelled))
                    default:
                        break
                    }
                }
                listener.newConnectionHandler = { [onAccept] connection in
                    onAccept(connection)
                }
                if Task.isCancelled { listener.cancel() }
                listener.start(queue: queue)
            }
        } onCancel: {
            listener.cancel()
        }
    }

    /// Stops the listener.
    func cancel() {
        listener.cancel()
    }
}

/// A one-shot continuation wrapper so a single resume is enforced across callbacks.
private final class ContinuationBox: @unchecked Sendable {
    private let lock = NSLock()
    private var continuation: CheckedContinuation<Void, Error>?

    init(_ continuation: CheckedContinuation<Void, Error>) {
        self.continuation = continuation
    }

    func resume(with result: Result<Void, Error>) {
        lock.lock()
        let c = continuation
        continuation = nil
        lock.unlock()
        c?.resume(with: result)
    }
}
