//
//  MSEHandshakeTests.swift
//  TorrentKitTests
//
//  The headline MSE/PE handshake tests: an in-engine `MSEHandshake` initiator runs
//  the full obfuscated handshake over a real 127.0.0.1 TCP pair against a test
//  responder that mirrors the protocol. Both end with matching RC4 streams; bytes
//  sent after the handshake decrypt correctly; both the RC4 (0x02) and plaintext
//  (0x01) selects are exercised. Plus hostile-input rejection.
//

import Foundation
import Network
import Testing
@testable import TorrentKit

@Suite("MSE handshake loopback", .serialized)
struct MSEHandshakeTests {
    // MARK: - Loopback transport pair

    /// Stands up a connected `PeerTransport` pair over 127.0.0.1: returns the
    /// initiator-side transport and the responder-side transport.
    static func makePair() async throws -> (initiator: PeerTransport, responder: PeerTransport) {
        let accepted = AcceptBox()
        let listener = try ListenSocket(port: 0) { connection in
            accepted.set(connection)
        }
        try await listener.start()
        let port = listener.boundPort

        let initiator = PeerTransport(outboundTo: PeerAddress(host: "127.0.0.1", port: port))
        try await initiator.start()
        // Wait for the accept callback.
        let responderConnection = try await accepted.take()
        let responder = PeerTransport(connection: responderConnection, label: "test-resp")
        try await responder.start()
        listener.cancel()
        return (initiator, responder)
    }

    /// A tiny box that bridges the listener's accept callback into async/await.
    final class AcceptBox: @unchecked Sendable {
        private let lock = NSLock()
        private var connection: NWConnection?
        private var waiter: CheckedContinuation<NWConnection, Never>?

        func set(_ c: NWConnection) {
            lock.lock()
            if let waiter {
                self.waiter = nil
                lock.unlock()
                waiter.resume(returning: c)
            } else {
                connection = c
                lock.unlock()
            }
        }

        func take() async throws -> NWConnection {
            await withCheckedContinuation { (cont: CheckedContinuation<NWConnection, Never>) in
                lock.lock()
                if let connection {
                    self.connection = nil
                    lock.unlock()
                    cont.resume(returning: connection)
                } else {
                    waiter = cont
                    lock.unlock()
                }
            }
        }
    }

    // MARK: - Test responder (mirrors the MSE protocol, simplified)

    /// Runs the responder side of the MSE handshake over `transport`, selecting
    /// `select` (0x01 plaintext or 0x02 RC4). Returns the decrypted IA the
    /// initiator sent and the responder's recv/send ciphers (for post-handshake
    /// verification). Throws on malformed input.
    static func runResponder(
        transport: PeerTransport,
        infoHash: InfoHash,
        select: UInt32
    ) async throws -> (ia: [UInt8], recv: RC4?, send: RC4?) {
        var reader = RawReader(transport: transport)

        // (1) Read Ya (96) — PadA may follow; we tolerate it via the req1 search.
        let ya = try await reader.read(exactly: 96)
        let keyPair = MSECrypto.generateKeyPair()
        let s = MSECrypto.sharedSecret(peerPublicKey: ya, privateExponent: keyPair.privateExponent)

        // (2) Send Yb || PadB.
        try await transport.sendRaw(keyPair.publicKey + MSEHandshake.randomPad())

        // (3) Find req1 = HASH('req1', S) in the stream (tolerating PadA), then read
        //     the 20-byte req2^req3, then the keyA-encrypted blob.
        let req1 = MSECrypto.req1(secret: s)
        let req1End = try await reader.search(req1, window: 1024)
        let req2xor3 = try await reader.read(exactly: 20, from: req1End)
        let expectedSelector = MSECrypto.req2XorReq3(skey: infoHash.bytes, secret: s)
        guard req2xor3 == expectedSelector else { throw MSEError.vcNotFound }

        // Decrypt VC || crypto_provide || len(PadC) || PadC || len(IA) || IA with keyA.
        let keyABytes = MSECrypto.keyA(secret: s, skey: infoHash.bytes)
        let keyBBytes = MSECrypto.keyB(secret: s, skey: infoHash.bytes)
        let recvCipher = RC4(key: keyABytes, drop: MSECrypto.rc4Discard)  // responder decrypts with keyA
        let sendCipher = RC4(key: keyBBytes, drop: MSECrypto.rc4Discard)  // responder encrypts with keyB

        // VC(8) + provide(4) + lenPadC(2) = 14
        let head = recvCipher.process(try await reader.read(exactly: 14, from: reader.cursor))
        #expect(Array(head[0..<8]) == MSECrypto.verificationConstant)
        let padCLen = Int(head[12]) << 8 | Int(head[13])
        if padCLen > 0 { _ = recvCipher.process(try await reader.read(exactly: padCLen, from: reader.cursor)) }
        let lenIA = recvCipher.process(try await reader.read(exactly: 2, from: reader.cursor))
        let iaLen = Int(lenIA[0]) << 8 | Int(lenIA[1])
        let ia = recvCipher.process(try await reader.read(exactly: iaLen, from: reader.cursor))

        // (4) Send ENCRYPT_B(VC || crypto_select || len(PadD)=0).
        var reply: [UInt8] = []
        reply.append(contentsOf: MSECrypto.verificationConstant)
        reply.append(contentsOf: [UInt8((select >> 24) & 0xFF), UInt8((select >> 16) & 0xFF),
                                  UInt8((select >> 8) & 0xFF), UInt8(select & 0xFF)])
        reply.append(contentsOf: [0, 0])  // len(PadD) = 0
        try await transport.sendRaw(sendCipher.process(reply))

        if select == MSECrypto.cryptoRC4 {
            return (ia, recvCipher, sendCipher)
        } else {
            return (ia, nil, nil)
        }
    }

    /// A minimal raw buffered reader for the test responder.
    struct RawReader {
        let transport: PeerTransport
        var buffer: [UInt8] = []
        var cursor = 0

        init(transport: PeerTransport) { self.transport = transport }

        mutating func fill() async throws {
            guard let chunk = try await transport.receiveRaw() else { throw MSEError.truncated }
            buffer.append(contentsOf: chunk)
        }

        mutating func read(exactly count: Int) async throws -> [UInt8] {
            try await read(exactly: count, from: cursor)
        }

        mutating func read(exactly count: Int, from start: Int) async throws -> [UInt8] {
            while buffer.count < start + count { try await fill() }
            cursor = start + count
            return Array(buffer[start..<(start + count)])
        }

        mutating func search(_ marker: [UInt8], window: Int) async throws -> Int {
            while true {
                if let idx = firstIndex(of: marker) {
                    cursor = idx + marker.count
                    return cursor
                }
                if buffer.count - cursor >= window { throw MSEError.vcNotFound }
                try await fill()
            }
        }

        func firstIndex(of needle: [UInt8]) -> Int? {
            guard needle.count <= buffer.count else { return nil }
            var i = cursor
            let last = buffer.count - needle.count
            while i <= last {
                if Array(buffer[i..<(i + needle.count)]) == needle { return i }
                i += 1
            }
            return nil
        }
    }

    // MARK: - Tests

    @Test("full MSE handshake negotiates RC4; both sides' streams match", .timeLimit(.minutes(1)))
    func rc4Handshake() async throws {
        let (initiator, responder) = try await Self.makePair()
        defer { initiator.cancel(); responder.cancel() }
        let infoHash = InfoHash(bytes: [UInt8](repeating: 0x5A, count: 20))!
        let ia: [UInt8] = Array("BT-HANDSHAKE-IA-PAYLOAD".utf8)

        async let responderResult = Self.runResponder(transport: responder, infoHash: infoHash, select: MSECrypto.cryptoRC4)

        let mse = MSEHandshake(transport: initiator, infoHash: infoHash, requireEncryption: false)
        let outcome = try await mse.runInitiator(initialPayload: ia, timeout: .seconds(10))
        #expect(outcome == .rc4)

        let (receivedIA, respRecv, respSend) = try await responderResult
        #expect(receivedIA == ia)
        #expect(respRecv != nil)

        // Post-handshake: responder sends an encrypted message; initiator decrypts.
        let message: [UInt8] = Array("post-handshake-encrypted-bytes".utf8)
        try await responder.send(respSend == nil ? message : respSend!.process(message))
        // The initiator's installed recv cipher (keyB) decrypts the responder's keyB stream.
        guard let decrypted = try await initiator.receive() else {
            Issue.record("no bytes received after handshake")
            return
        }
        #expect(decrypted == message)

        // And initiator → responder.
        let reply: [UInt8] = Array("reply-from-initiator".utf8)
        try await initiator.send(reply)
        let raw = try await Self.receiveAll(responder, count: reply.count)
        let decReply = respRecv!.process(raw)
        #expect(decReply == reply)
    }

    @Test("MSE handshake honors a plaintext (0x01) select", .timeLimit(.minutes(1)))
    func plaintextSelect() async throws {
        let (initiator, responder) = try await Self.makePair()
        defer { initiator.cancel(); responder.cancel() }
        let infoHash = InfoHash(bytes: [UInt8](repeating: 0x37, count: 20))!
        let ia: [UInt8] = Array("plaintext-ia".utf8)

        async let responderResult = Self.runResponder(transport: responder, infoHash: infoHash, select: MSECrypto.cryptoPlaintext)

        let mse = MSEHandshake(transport: initiator, infoHash: infoHash, requireEncryption: false)
        let outcome = try await mse.runInitiator(initialPayload: ia, timeout: .seconds(10))
        #expect(outcome == .plaintext)

        let (receivedIA, _, _) = try await responderResult
        #expect(receivedIA == ia)

        // After 0x01, the stream is plaintext: a raw send arrives unchanged.
        let message: [UInt8] = Array("clear-bytes".utf8)
        try await responder.send(message)  // no cipher installed → raw
        guard let received = try await initiator.receive() else {
            Issue.record("no bytes received")
            return
        }
        #expect(received == message)
    }

    @Test("required policy rejects a plaintext select", .timeLimit(.minutes(1)))
    func requiredRejectsPlaintext() async throws {
        let (initiator, responder) = try await Self.makePair()
        defer { initiator.cancel(); responder.cancel() }
        let infoHash = InfoHash(bytes: [UInt8](repeating: 0x11, count: 20))!

        async let responderResult: () = {
            _ = try? await Self.runResponder(transport: responder, infoHash: infoHash, select: MSECrypto.cryptoPlaintext)
        }()

        let mse = MSEHandshake(transport: initiator, infoHash: infoHash, requireEncryption: true)
        await #expect(throws: (any Error).self) {
            _ = try await mse.runInitiator(initialPayload: Array("ia".utf8), timeout: .seconds(10))
        }
        _ = await responderResult
    }

    // MARK: - Hostile input

    @Test("VC never appears → handshake fails cleanly within the window", .timeLimit(.minutes(1)))
    func vcNeverAppears() async throws {
        let (initiator, responder) = try await Self.makePair()
        defer { initiator.cancel(); responder.cancel() }
        let infoHash = InfoHash(bytes: [UInt8](repeating: 0x22, count: 20))!

        // Adversary: read Ya, send a valid Yb, then flood random bytes that never
        // contain the expected encrypted VC.
        let adversary = Task {
            var reader = RawReader(transport: responder)
            _ = try? await reader.read(exactly: 96)
            let kp = MSECrypto.generateKeyPair()
            try? await responder.sendRaw(kp.publicKey)
            // Flood 2 KB of zeros (the VC is 8 keystream bytes; vanishingly unlikely
            // to appear, and bounded by the search window regardless).
            for _ in 0..<4 { try? await responder.sendRaw([UInt8](repeating: 0, count: 512)) }
        }
        defer { adversary.cancel() }

        let mse = MSEHandshake(transport: initiator, infoHash: infoHash, requireEncryption: false)
        await #expect(throws: (any Error).self) {
            _ = try await mse.runInitiator(initialPayload: Array("ia".utf8), timeout: .seconds(8))
        }
    }

    @Test("truncated Yb → handshake fails, no trap/hang", .timeLimit(.minutes(1)))
    func truncatedYb() async throws {
        let (initiator, responder) = try await Self.makePair()
        defer { initiator.cancel(); responder.cancel() }
        let infoHash = InfoHash(bytes: [UInt8](repeating: 0x33, count: 20))!

        let adversary = Task {
            var reader = RawReader(transport: responder)
            _ = try? await reader.read(exactly: 96)
            try? await responder.sendRaw([0x01, 0x02, 0x03])  // far short of 96 bytes
            // then close
            responder.cancel()
        }
        defer { adversary.cancel() }

        let mse = MSEHandshake(transport: initiator, infoHash: infoHash, requireEncryption: false)
        await #expect(throws: (any Error).self) {
            _ = try await mse.runInitiator(initialPayload: Array("ia".utf8), timeout: .seconds(8))
        }
    }

    @Test("oversized PadD length is rejected", .timeLimit(.minutes(1)))
    func oversizedPadD() async throws {
        let (initiator, responder) = try await Self.makePair()
        defer { initiator.cancel(); responder.cancel() }
        let infoHash = InfoHash(bytes: [UInt8](repeating: 0x44, count: 20))!

        // Custom responder: complete through VC, but advertise an enormous PadD.
        let adversary = Task {
            var reader = RawReader(transport: responder)
            let ya = (try? await reader.read(exactly: 96)) ?? []
            let kp = MSECrypto.generateKeyPair()
            let s = MSECrypto.sharedSecret(peerPublicKey: ya, privateExponent: kp.privateExponent)
            try? await responder.sendRaw(kp.publicKey)
            let keyBBytes = MSECrypto.keyB(secret: s, skey: infoHash.bytes)
            let sendCipher = RC4(key: keyBBytes, drop: MSECrypto.rc4Discard)
            // Consume the initiator's req1/selector/blob loosely: just wait a bit so
            // its send lands, then reply VC + select(RC4) + len(PadD)=0xFFFF.
            _ = try? await reader.read(exactly: 96)  // best-effort drain
            var reply = MSECrypto.verificationConstant
            reply.append(contentsOf: [0, 0, 0, 0x02])      // RC4
            reply.append(contentsOf: [0xFF, 0xFF])         // len(PadD) = 65535 (> cap)
            try? await responder.sendRaw(sendCipher.process(reply))
        }
        defer { adversary.cancel() }

        let mse = MSEHandshake(transport: initiator, infoHash: infoHash, requireEncryption: false)
        await #expect(throws: (any Error).self) {
            _ = try await mse.runInitiator(initialPayload: Array("ia".utf8), timeout: .seconds(8))
        }
    }

    // MARK: - Helpers

    /// Reads at least `count` raw bytes from `transport`.
    static func receiveAll(_ transport: PeerTransport, count: Int) async throws -> [UInt8] {
        var out: [UInt8] = []
        while out.count < count {
            guard let chunk = try await transport.receiveRaw() else { break }
            out.append(contentsOf: chunk)
        }
        return out
    }
}
