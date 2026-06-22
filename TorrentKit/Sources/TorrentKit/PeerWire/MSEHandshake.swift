//
//  MSEHandshake.swift
//  TorrentKit — PeerWire
//
//  The MSE/PE (BEP-8) handshake driver. This runs *before* the BEP-3 BitTorrent
//  handshake, over the RAW transport, and on success installs the negotiated RC4
//  ciphers into the transport so the rest of the wire is transparently encrypted.
//
//  Both the initiator (outbound) and responder (inbound) flows are implemented.
//  The initiator flow:
//
//    1. Send  Ya || PadA
//    2. Recv  Yb (96) || PadB(discard); derive S = Yb^Xa mod P
//    3. Send  HASH('req1',S) || (HASH('req2',SKEY) xor HASH('req3',S))
//             || ENCRYPT_A( VC || crypto_provide || len(PadC) || PadC
//                           || len(IA) || IA )
//    4. Recv  and RESYNC on the keyB-encrypted VC within a bounded window, then
//             decrypt crypto_select || len(PadD) || PadD || <payload…>
//    5. crypto_select 0x02 → RC4 both ways; 0x01 → plaintext after handshake.
//
//  HOSTILE-INPUT SAFETY is the whole point of this file: every read is bounded,
//  every length is capped, the VC search window is bounded, and the whole thing
//  runs under a wall-clock timeout. Nothing here force-unwraps peer bytes, traps,
//  or allocates unboundedly. Malformed input throws `PeerWireError`.
//

import Foundation

/// Errors specific to the MSE handshake (mapped onto `PeerWireError` at the seam).
enum MSEError: Error, Equatable {
    /// The peer's `Yb` / framing arrived too short or the connection closed early.
    case truncated
    /// The keyB-encrypted VC was not found within the bounded resync window.
    case vcNotFound
    /// `crypto_select` chose neither RC4 nor plaintext (or an offer we don't allow).
    case badCryptoSelect(UInt32)
    /// A length field (PadC/PadD/IA) exceeded its sane cap.
    case lengthTooLarge(String)
    /// The whole handshake exceeded its wall-clock budget.
    case timedOut
}

/// Drives the MSE/PE initiator handshake over a `PeerTransport`.
///
/// One-shot: construct, call ``runInitiator(initialPayload:)``, and on success the
/// transport has the negotiated ciphers installed (or is left plaintext when the
/// peer selected `0x01`). The driver owns no long-lived task; cancellation of the
/// awaiting task tears down the transport and unwinds the bounded reads.
struct MSEHandshake {
    /// The result of a completed initiator handshake.
    enum Outcome: Sendable, Equatable {
        /// RC4 negotiated; transport now encrypts both directions.
        case rc4
        /// Plaintext negotiated; the stream after the handshake is plaintext.
        case plaintext
    }

    // MARK: - Caps (hostile-input bounds)

    /// Max bytes searched for the keyB-encrypted VC before giving up.
    static let vcSearchWindow = 640
    /// Cap on PadC / PadD lengths (spec allows 0…512).
    static let maxPad = 512
    /// Cap on total bytes buffered from the socket during the handshake (anti-DoS).
    static let maxHandshakeBytes = 8192

    private let transport: PeerTransport
    private let infoHash: InfoHash
    /// crypto_provide we offer: RC4|plaintext for `.enabled`, RC4-only for `.required`.
    private let cryptoProvide: UInt32
    private let requireEncryption: Bool

    /// - Parameters:
    ///   - transport: the raw transport (cipher not yet installed).
    ///   - infoHash: the torrent info-hash (the 20-byte SKEY).
    ///   - requireEncryption: `true` for `.required` (offer RC4 only, reject 0x01).
    init(transport: PeerTransport, infoHash: InfoHash, requireEncryption: Bool) {
        self.transport = transport
        self.infoHash = infoHash
        self.requireEncryption = requireEncryption
        self.cryptoProvide = requireEncryption
            ? MSECrypto.cryptoRC4
            : (MSECrypto.cryptoRC4 | MSECrypto.cryptoPlaintext)
    }

    /// Runs the full initiator handshake. `initialPayload` is the IA — the 68-byte
    /// BT handshake — sent encrypted as the initial payload (so the caller must NOT
    /// re-send it afterward).
    ///
    /// On success the transport has the negotiated ciphers installed and any
    /// already-decrypted leftover payload pushed back. Throws on any malformed /
    /// truncated / timed-out input.
    func runInitiator(initialPayload: [UInt8], timeout: Duration) async throws -> Outcome {
        try await withThrowingTaskGroup(of: Outcome.self) { group in
            group.addTask { try await self.driveInitiator(initialPayload: initialPayload) }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw MSEError.timedOut
            }
            // First to finish wins; cancel the loser (the sleep, or the drive).
            defer { group.cancelAll() }
            guard let outcome = try await group.next() else { throw MSEError.timedOut }
            return outcome
        }
    }

    // MARK: - Initiator flow

    private func driveInitiator(initialPayload: [UInt8]) async throws -> Outcome {
        let skey = infoHash.bytes

        // (1) Send Ya || PadA.
        let keyPair = MSECrypto.generateKeyPair()
        let padA = Self.randomPad()
        try await transport.sendRaw(keyPair.publicKey + padA)

        // A bounded buffered reader over the raw socket for the rest of the flow.
        var reader = BoundedReader(transport: transport, cap: Self.maxHandshakeBytes)

        // (2) Receive Yb (first 96 bytes). PadB follows but we never need to skip a
        //     fixed amount: the keyB VC search below tolerates leftover PadB bytes.
        let yb = try await reader.read(exactly: MSECrypto.keyByteCount)
        let s = MSECrypto.sharedSecret(peerPublicKey: yb, privateExponent: keyPair.privateExponent)

        // Derive the directional RC4 ciphers (with the mandated 1024-byte discard).
        let keyABytes = MSECrypto.keyA(secret: s, skey: skey)
        let keyBBytes = MSECrypto.keyB(secret: s, skey: skey)
        let sendCipher = RC4(key: keyABytes, drop: MSECrypto.rc4Discard)  // initiator encrypts with keyA
        let recvCipher = RC4(key: keyBBytes, drop: MSECrypto.rc4Discard)  // initiator decrypts with keyB

        // (3) Build and send the req-hashes + the keyA-encrypted payload:
        //     HASH('req1',S) || (HASH('req2',SKEY) xor HASH('req3',S))
        //     || ENCRYPT_A( VC || crypto_provide || len(PadC)=0 || len(IA) || IA )
        var clear: [UInt8] = []
        clear.append(contentsOf: MSECrypto.verificationConstant)             // VC
        clear.append(contentsOf: Self.beUInt32(cryptoProvide))               // crypto_provide
        clear.append(contentsOf: Self.beUInt16(0))                           // len(PadC) = 0
        // PadC empty.
        clear.append(contentsOf: Self.beUInt16(UInt16(initialPayload.count)))// len(IA)
        clear.append(contentsOf: initialPayload)                             // IA
        let encrypted = sendCipher.process(clear)

        var out: [UInt8] = []
        out.append(contentsOf: MSECrypto.req1(secret: s))                    // 20
        out.append(contentsOf: MSECrypto.req2XorReq3(skey: skey, secret: s)) // 20
        out.append(contentsOf: encrypted)
        try await transport.sendRaw(out)

        // (4) Receive B's reply and RESYNC on the keyB-encrypted VC.
        //     B sends: ENCRYPT_B( VC || crypto_select || len(PadD) || PadD ) || stream.
        //     The expected encrypted VC = first 8 bytes of the keyB keystream (the
        //     1024-byte discard already happened in `recvCipher`'s init). We must
        //     NOT consume keystream from `recvCipher` to compute it, so use a fresh
        //     keyB cipher for the marker.
        let markerCipher = RC4(key: keyBBytes, drop: MSECrypto.rc4Discard)
        let expectedVC = markerCipher.process(MSECrypto.verificationConstant)  // 8 bytes

        // Search the inbound byte stream for `expectedVC` within a bounded window.
        // Bytes before the match are B's leftover PadB / garbage and are discarded.
        let matchEnd = try await reader.searchForMarker(expectedVC, window: Self.vcSearchWindow)

        // The responder encrypted VC(8) with the first 8 keyB keystream bytes, so
        // advance our `recvCipher` past them — the bytes after VC (crypto_select…)
        // were encrypted with keystream bytes 8.. onward. Without this skip the
        // recv cipher would be 8 bytes out of phase and decrypt garbage.
        recvCipher.discard(MSECrypto.verificationConstant.count)

        // The recv (keyB) cipher is now positioned to decrypt starting right AFTER
        // the 8 VC bytes. Decrypt: crypto_select(4) || len(PadD)(2) || PadD || stream.
        // First make sure we have at least select+len buffered.
        let selectAndLen = try await reader.read(exactly: 6, from: matchEnd)
        let decSelectLen = recvCipher.process(selectAndLen)
        let cryptoSelect = Self.readBEUInt32(decSelectLen, at: 0)
        let padDLen = Int(Self.readBEUInt16(decSelectLen, at: 4))
        guard padDLen <= Self.maxPad else { throw MSEError.lengthTooLarge("PadD \(padDLen)") }

        // Decrypt and discard PadD.
        if padDLen > 0 {
            let padD = try await reader.read(exactly: padDLen, from: reader.consumedCursor)
            _ = recvCipher.process(padD)
        }

        // Any remaining buffered bytes are the start of B's post-handshake stream.
        // Push them back so the next `receive()` returns them first (preserving
        // order ahead of fresh socket bytes). Whether they need decryption depends
        // on the selected mode, so consume them once and branch on the bytes.
        let leftover = reader.remaining()

        // (5) Honor crypto_select.
        switch cryptoSelect {
        case MSECrypto.cryptoRC4:
            // RC4 both ways: the leftover is keyB-encrypted; decrypt it now and the
            // installed recv cipher continues from this position for future bytes.
            let leftoverDecrypted = recvCipher.process(leftover)
            transport.installCipher(send: sendCipher, recv: recvCipher, leftover: leftoverDecrypted)
            return .rc4
        case MSECrypto.cryptoPlaintext:
            if requireEncryption { throw MSEError.badCryptoSelect(cryptoSelect) }
            // Plaintext after the handshake: the stream past PadD is sent in the
            // clear, so push the leftover back UNMODIFIED and install no ciphers.
            transport.installCipher(send: nil, recv: nil, leftover: leftover)
            return .plaintext
        default:
            throw MSEError.badCryptoSelect(cryptoSelect)
        }
    }

    // MARK: - Responder (inbound) flow

    /// The result of a completed responder handshake.
    struct ResponderResult: Sendable {
        /// The info-hash the initiator selected (one of `candidateInfoHashes`).
        let infoHash: InfoHash
        /// The decrypted IA — the initiator's 68-byte BT handshake.
        let ia: [UInt8]
        /// Whether RC4 (vs plaintext) was negotiated.
        let rc4: Bool
    }

    /// Runs the responder side of the MSE handshake over `transport`.
    ///
    /// `firstBytes` are bytes already read off the socket by the caller (the
    /// inbound router peeks to distinguish plaintext from MSE) and are treated as
    /// the start of `Ya`. `candidateInfoHashes` are the SKEYs we serve; the
    /// initiator's obfuscated selector picks one. On success the transport has the
    /// negotiated ciphers installed and the leftover decrypted bytes pushed back.
    ///
    /// Hostile-input safe: bounded reads, bounded req1 search window, capped pad/IA
    /// lengths, total wall-clock timeout. Throws on any malformed input.
    func runResponder(
        firstBytes: [UInt8],
        candidateInfoHashes: [InfoHash],
        timeout: Duration
    ) async throws -> ResponderResult {
        try await withThrowingTaskGroup(of: ResponderResult.self) { group in
            group.addTask {
                try await self.driveResponder(firstBytes: firstBytes, candidates: candidateInfoHashes)
            }
            group.addTask {
                try await Task.sleep(for: timeout)
                throw MSEError.timedOut
            }
            defer { group.cancelAll() }
            guard let result = try await group.next() else { throw MSEError.timedOut }
            return result
        }
    }

    private func driveResponder(firstBytes: [UInt8], candidates: [InfoHash]) async throws -> ResponderResult {
        guard !candidates.isEmpty else { throw MSEError.vcNotFound }
        var reader = BoundedReader(transport: transport, cap: Self.maxHandshakeBytes, seed: firstBytes)

        // (1) Read Ya (first 96 bytes; PadA follows and is tolerated by the search).
        let ya = try await reader.read(exactly: MSECrypto.keyByteCount)

        // (2) Generate our keypair, derive S, send Yb || PadB.
        let keyPair = MSECrypto.generateKeyPair()
        let s = MSECrypto.sharedSecret(peerPublicKey: ya, privateExponent: keyPair.privateExponent)
        try await transport.sendRaw(keyPair.publicKey + Self.randomPad())

        // (3) Search for req1 = HASH('req1', S) within a bounded window (skips PadA).
        let req1 = MSECrypto.req1(secret: s)
        let req1End = try await reader.searchForMarker(req1, window: 1024)

        // (4) Read the 20-byte obfuscated selector and match it to a served SKEY.
        let selector = try await reader.read(exactly: 20, from: req1End)
        var matched: InfoHash?
        for candidate in candidates
        where MSECrypto.req2XorReq3(skey: candidate.bytes, secret: s) == selector {
            matched = candidate
            break
        }
        guard let infoHash = matched else { throw MSEError.vcNotFound }

        // Decrypt the keyA blob: VC(8) || crypto_provide(4) || len(PadC)(2) || PadC
        //   || len(IA)(2) || IA.
        let keyABytes = MSECrypto.keyA(secret: s, skey: infoHash.bytes)
        let keyBBytes = MSECrypto.keyB(secret: s, skey: infoHash.bytes)
        let recvCipher = RC4(key: keyABytes, drop: MSECrypto.rc4Discard)  // responder decrypts with keyA
        let sendCipher = RC4(key: keyBBytes, drop: MSECrypto.rc4Discard)  // responder encrypts with keyB

        let head = recvCipher.process(try await reader.read(exactly: 14, from: reader.consumedCursor))
        guard Array(head[0..<8]) == MSECrypto.verificationConstant else { throw MSEError.vcNotFound }
        let cryptoProvideRecv = Self.readBEUInt32(head, at: 8)
        let padCLen = Int(Self.readBEUInt16(head, at: 12))
        guard padCLen <= Self.maxPad else { throw MSEError.lengthTooLarge("PadC \(padCLen)") }
        if padCLen > 0 { _ = recvCipher.process(try await reader.read(exactly: padCLen, from: reader.consumedCursor)) }
        let lenIABytes = recvCipher.process(try await reader.read(exactly: 2, from: reader.consumedCursor))
        let iaLen = Int(Self.readBEUInt16(lenIABytes, at: 0))
        guard iaLen <= Handshake.byteCount else { throw MSEError.lengthTooLarge("IA \(iaLen)") }
        let ia = recvCipher.process(try await reader.read(exactly: iaLen, from: reader.consumedCursor))

        // (5) Choose crypto_select: prefer RC4 if offered, else plaintext if offered
        //     (and not required). `requireEncryption` rejects a plaintext-only offer.
        let select: UInt32
        let useRC4: Bool
        if cryptoProvideRecv & MSECrypto.cryptoRC4 != 0 {
            select = MSECrypto.cryptoRC4
            useRC4 = true
        } else if !requireEncryption, cryptoProvideRecv & MSECrypto.cryptoPlaintext != 0 {
            select = MSECrypto.cryptoPlaintext
            useRC4 = false
        } else {
            throw MSEError.badCryptoSelect(cryptoProvideRecv)
        }

        // Reply: ENCRYPT_B(VC || crypto_select || len(PadD)=0).
        var reply: [UInt8] = []
        reply.append(contentsOf: MSECrypto.verificationConstant)
        reply.append(contentsOf: Self.beUInt32(select))
        reply.append(contentsOf: Self.beUInt16(0))
        try await transport.sendRaw(sendCipher.process(reply))

        // Push back any already-received post-handshake bytes (the initiator may
        // have coalesced its first message). For RC4, decrypt them with keyA.
        let leftover = reader.remaining()
        if useRC4 {
            let leftoverDecrypted = recvCipher.process(leftover)
            transport.installCipher(send: sendCipher, recv: recvCipher, leftover: leftoverDecrypted)
        } else {
            transport.installCipher(send: nil, recv: nil, leftover: leftover)
        }
        return ResponderResult(infoHash: infoHash, ia: ia, rc4: useRC4)
    }

    // MARK: - Encoding helpers

    private static func beUInt16(_ v: UInt16) -> [UInt8] { [UInt8(v >> 8), UInt8(v & 0xFF)] }
    private static func beUInt32(_ v: UInt32) -> [UInt8] {
        [UInt8((v >> 24) & 0xFF), UInt8((v >> 16) & 0xFF), UInt8((v >> 8) & 0xFF), UInt8(v & 0xFF)]
    }
    private static func readBEUInt16(_ b: [UInt8], at i: Int) -> UInt16 {
        guard i + 1 < b.count else { return 0 }
        return (UInt16(b[i]) << 8) | UInt16(b[i + 1])
    }
    private static func readBEUInt32(_ b: [UInt8], at i: Int) -> UInt32 {
        guard i + 3 < b.count else { return 0 }
        return (UInt32(b[i]) << 24) | (UInt32(b[i + 1]) << 16) | (UInt32(b[i + 2]) << 8) | UInt32(b[i + 3])
    }

    /// A random PadA/PadC pad of 0…512 bytes.
    static func randomPad() -> [UInt8] {
        let n = Int.random(in: 0...512)
        var pad = [UInt8](repeating: 0, count: n)
        for i in 0..<n { pad[i] = UInt8.random(in: 0...255) }
        return pad
    }
}

/// A bounded, buffered reader over a `PeerTransport`'s raw stream.
///
/// All reads accumulate into a single buffer capped at `cap` bytes; any read that
/// would exceed the cap throws `MSEError.truncated` rather than allocating without
/// bound. The reader tracks a `consumedCursor` (how far the caller has logically
/// consumed) so reads compose cleanly across the VC search.
private struct BoundedReader {
    private let transport: PeerTransport
    private let cap: Int
    private var buffer: [UInt8] = []
    /// How many bytes of `buffer` the caller has logically consumed.
    private(set) var consumedCursor = 0

    init(transport: PeerTransport, cap: Int, seed: [UInt8] = []) {
        self.transport = transport
        self.cap = cap
        self.buffer = seed
    }

    /// Pulls more bytes from the socket into `buffer`, enforcing the cap. Throws on
    /// EOF or cap overflow.
    private mutating func fill() async throws {
        guard let chunk = try await transport.receiveRaw() else { throw MSEError.truncated }
        if chunk.isEmpty { return }  // keep reading (transient empty)
        guard buffer.count + chunk.count <= cap else { throw MSEError.truncated }
        buffer.append(contentsOf: chunk)
    }

    /// Reads exactly `count` bytes starting at the current `consumedCursor`,
    /// advancing the cursor past them. Throws if the stream ends first.
    mutating func read(exactly count: Int) async throws -> [UInt8] {
        try await read(exactly: count, from: consumedCursor)
    }

    /// Reads exactly `count` bytes starting at absolute offset `start`, advancing
    /// `consumedCursor` to `start + count`. Used after the VC search positions us.
    mutating func read(exactly count: Int, from start: Int) async throws -> [UInt8] {
        guard count >= 0 else { throw MSEError.truncated }
        while buffer.count < start + count {
            try await fill()
        }
        let slice = Array(buffer[start..<(start + count)])
        consumedCursor = start + count
        return slice
    }

    /// Searches the inbound stream for `marker`, reading more as needed, bounded by
    /// `window` total bytes scanned. On success returns the absolute offset just
    /// PAST the marker (where decryption resumes) and sets `consumedCursor` there.
    /// Throws `vcNotFound` if not located within the window.
    mutating func searchForMarker(_ marker: [UInt8], window: Int) async throws -> Int {
        guard !marker.isEmpty else { return consumedCursor }
        var scanStart = consumedCursor
        while true {
            // Try to find the marker in what we currently have.
            if let idx = Self.firstIndex(of: marker, in: buffer, from: scanStart) {
                let end = idx + marker.count
                consumedCursor = end
                return end
            }
            // Bound the scan: how far have we looked relative to the window origin?
            if buffer.count - consumedCursor >= window {
                throw MSEError.vcNotFound
            }
            // Don't re-scan bytes that can't start a fresh match.
            scanStart = max(consumedCursor, buffer.count - (marker.count - 1))
            try await fill()
        }
    }

    /// The buffered bytes not yet consumed (the start of the encrypted stream).
    mutating func remaining() -> [UInt8] {
        guard consumedCursor < buffer.count else { return [] }
        let out = Array(buffer[consumedCursor...])
        consumedCursor = buffer.count
        return out
    }

    /// Naive substring search (operands are tiny: an 8-byte marker over ≤640 bytes).
    private static func firstIndex(of needle: [UInt8], in haystack: [UInt8], from: Int) -> Int? {
        guard needle.count <= haystack.count else { return nil }
        let last = haystack.count - needle.count
        guard from <= last else { return nil }
        var i = from
        while i <= last {
            var matched = true
            var k = 0
            while k < needle.count {
                if haystack[i + k] != needle[k] { matched = false; break }
                k += 1
            }
            if matched { return i }
            i += 1
        }
        return nil
    }
}
