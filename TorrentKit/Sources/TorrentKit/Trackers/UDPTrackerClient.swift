//
//  UDPTrackerClient.swift
//  TorrentKit — Trackers
//
//  BEP-15 UDP tracker: connect → announce. The packet builders/parsers are pure
//  and golden-vector testable; the transport drives them over an `NWConnection`
//  UDP socket with transaction-id validation and exponential retransmit back-off.
//

import Foundation
import Network

/// Pure BEP-15 packet codecs, separated from the socket transport for testing.
enum UDPTrackerCodec {
    /// The BEP-15 magic protocol id used in the connect request.
    static let protocolMagic: UInt64 = 0x0000_0417_2710_1980
    static let actionConnect: UInt32 = 0
    static let actionAnnounce: UInt32 = 1
    static let actionError: UInt32 = 3

    /// Builds the 16-byte connect request.
    static func connectRequest(transactionID: UInt32) -> [UInt8] {
        var out = uint64(protocolMagic)
        out += uint32(actionConnect)
        out += uint32(transactionID)
        return out
    }

    /// Parses a connect response, returning the 8-byte connection id.
    ///
    /// - Throws: ``TrackerError`` on a short packet, wrong action, an error action,
    ///   or a transaction-id mismatch.
    static func parseConnectResponse(_ bytes: [UInt8], expectedTransaction: UInt32) throws(TrackerError) -> UInt64 {
        guard bytes.count >= 16 else { throw .malformedResponse("connect length") }
        let action = readUInt32(bytes, at: 0)
        let transaction = readUInt32(bytes, at: 4)
        guard transaction == expectedTransaction else { throw .transactionMismatch }
        if action == actionError {
            throw .trackerFailure(errorMessage(bytes, headerLength: 8))
        }
        guard action == actionConnect else { throw .malformedResponse("connect action \(action)") }
        return readUInt64(bytes, at: 8)
    }

    /// Builds the 98-byte announce request.
    static func announceRequest(
        connectionID: UInt64,
        transactionID: UInt32,
        request: AnnounceRequest
    ) -> [UInt8] {
        var out = uint64(connectionID)
        out += uint32(actionAnnounce)
        out += uint32(transactionID)
        out += request.infoHash.bytes
        out += request.peerID.bytes
        out += uint64(UInt64(bitPattern: request.downloaded))
        out += uint64(UInt64(bitPattern: request.left))
        out += uint64(UInt64(bitPattern: request.uploaded))
        out += uint32(request.event.udpCode)
        out += uint32(0)                                         // IP address (default)
        out += uint32(request.key)
        out += uint32(UInt32(bitPattern: Int32(request.numWant < 0 ? -1 : Int32(clamping: request.numWant))))
        out += [UInt8(request.port >> 8), UInt8(request.port & 0xFF)]
        return out
    }

    /// Parses an announce response into interval/seeders/leechers/peers.
    static func parseAnnounceResponse(_ bytes: [UInt8], expectedTransaction: UInt32) throws(TrackerError) -> AnnounceResponse {
        guard bytes.count >= 8 else { throw .malformedResponse("announce length") }
        let action = readUInt32(bytes, at: 0)
        let transaction = readUInt32(bytes, at: 4)
        guard transaction == expectedTransaction else { throw .transactionMismatch }
        if action == actionError {
            throw .trackerFailure(errorMessage(bytes, headerLength: 8))
        }
        guard action == actionAnnounce else { throw .malformedResponse("announce action \(action)") }
        guard bytes.count >= 20 else { throw .malformedResponse("announce header") }
        let interval = Int(readUInt32(bytes, at: 8))
        let leechers = Int(readUInt32(bytes, at: 12))
        let seeders = Int(readUInt32(bytes, at: 16))
        let peerBytes = Array(bytes[20...])
        let peers = TrackerCodec.parseCompactPeers4(peerBytes)
        return AnnounceResponse(
            interval: interval,
            seeders: seeders,
            leechers: leechers,
            peers: peers
        )
    }

    // MARK: - Byte helpers

    static func errorMessage(_ bytes: [UInt8], headerLength: Int) -> String {
        guard bytes.count > headerLength else { return "tracker error" }
        return String(bytes: bytes[headerLength...], encoding: .utf8) ?? "tracker error"
    }

    static func uint32(_ v: UInt32) -> [UInt8] {
        [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
    }

    static func uint64(_ v: UInt64) -> [UInt8] {
        (0..<8).map { UInt8((v >> (56 - $0 * 8)) & 0xFF) }
    }

    static func readUInt32(_ bytes: [UInt8], at offset: Int) -> UInt32 {
        UInt32(bytes[offset]) << 24 | UInt32(bytes[offset + 1]) << 16
            | UInt32(bytes[offset + 2]) << 8 | UInt32(bytes[offset + 3])
    }

    static func readUInt64(_ bytes: [UInt8], at offset: Int) -> UInt64 {
        var v: UInt64 = 0
        for i in 0..<8 { v = v << 8 | UInt64(bytes[offset + i]) }
        return v
    }
}

/// A UDP tracker client (BEP-15) over a short-lived `NWConnection`.
struct UDPTrackerClient: TrackerClient {
    let host: String
    let port: UInt16
    /// Per-attempt receive timeout. BEP-15 prescribes `15·2ⁿ`; we cap retries for
    /// bounded announce latency (trackers are advisory).
    let maxRetries: Int

    init(host: String, port: UInt16, maxRetries: Int = 2) {
        self.host = host
        self.port = port
        self.maxRetries = maxRetries
    }

    /// Parses a `udp://host:port/path` announce URL into a client.
    init?(announceURL: String, maxRetries: Int = 2) {
        guard let components = URLComponents(string: announceURL),
              components.scheme?.lowercased() == "udp",
              let host = components.host,
              let port = components.port, port > 0, port <= 65535 else {
            return nil
        }
        self.init(host: host, port: UInt16(port), maxRetries: maxRetries)
    }

    func announce(_ request: AnnounceRequest) async throws -> AnnounceResponse {
        let transport = UDPDatagramTransport(host: host, port: port)
        do {
            try await transport.start()
        } catch {
            throw TrackerError.transport("connect: \(error)")
        }
        defer { transport.cancel() }

        // Connect handshake.
        let connectTxn = UInt32.random(in: .min ... .max)
        let connectReq = UDPTrackerCodec.connectRequest(transactionID: connectTxn)
        let connectResp = try await sendWithRetry(transport: transport, packet: connectReq)
        let connectionID = try UDPTrackerCodec.parseConnectResponse(connectResp, expectedTransaction: connectTxn)

        // Announce.
        let announceTxn = UInt32.random(in: .min ... .max)
        let announceReq = UDPTrackerCodec.announceRequest(
            connectionID: connectionID,
            transactionID: announceTxn,
            request: request
        )
        let announceResp = try await sendWithRetry(transport: transport, packet: announceReq)
        return try UDPTrackerCodec.parseAnnounceResponse(announceResp, expectedTransaction: announceTxn)
    }

    private func sendWithRetry(transport: UDPDatagramTransport, packet: [UInt8]) async throws -> [UInt8] {
        var attempt = 0
        while true {
            do {
                try await transport.send(packet)
                let timeout = Duration.seconds(15 * (1 << attempt))
                return try await transport.receive(timeout: timeout)
            } catch {
                attempt += 1
                if attempt > maxRetries {
                    throw TrackerError.timedOut
                }
            }
        }
    }
}
