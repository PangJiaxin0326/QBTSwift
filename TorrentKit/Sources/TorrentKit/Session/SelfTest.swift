//
//  SelfTest.swift
//  TorrentKit — Session
//
//  The deterministic loopback self-test: create a torrent from a temp file, seed
//  it on one `Session`, download it on a second `Session` over 127.0.0.1 with the
//  seed's address injected as a peer, then verify the downloaded bytes' SHA-256
//  equals the source. No DHT or tracker network is involved.
//

import CryptoKit
import Foundation

/// The loopback create→seed→download→verify self-test.
enum SelfTest {
    /// Runs the self-test rooted at `root`, returning a byte-verified report.
    ///
    /// - Throws: ``TorrentKitError/timedOut`` if the download doesn't complete in
    ///   `timeout`, or a verification/io error.
    static func run(root: URL, timeout: Duration, configuration: SessionConfiguration) async throws -> SelfTestReport {
        let clock = ContinuousClock()
        let started = clock.now
        let fm = FileManager.default

        // Unique working tree under `root`.
        let workRoot = root.appendingPathComponent("tk-selftest-\(UUID().uuidString)")
        let sourceDir = workRoot.appendingPathComponent("source")
        let downloadDir = workRoot.appendingPathComponent("download")
        try fm.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try fm.createDirectory(at: downloadDir, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: workRoot) }

        // 1. Write a fixed-bytes payload (deterministic, multi-piece).
        let payloadName = "selftest.dat"
        let payload = deterministicPayload(byteCount: 256 * 1024)
        let sourceFile = sourceDir.appendingPathComponent(payloadName)
        try Data(payload).write(to: sourceFile)
        let sourceDigest = sha256Hex(payload)

        // 2. Create the torrent (16 KiB pieces).
        let creator = TorrentCreator(contentURL: sourceFile, pieceLength: 16 * 1024)
        let created = try await creator.create()

        // 3. Seed session: bind a loopback listener and seed the source.
        var seedConfig = configuration
        seedConfig.allowIncomingConnections = true
        seedConfig.listenPort = 0  // ephemeral
        seedConfig.enableDHT = false
        let seedSession = try await Session(configuration: seedConfig)
        _ = try await seedSession.addTorrent(
            metainfoBytes: created.bencoded,
            saveDirectory: sourceDir,
            displayName: created.metainfo.name,
            start: true,
            resumeData: nil
        )
        // Force a recheck so the seed marks itself complete from the on-disk file.
        let seedHandle = TorrentHandle(infoHash: created.metainfo.infoHash)
        try await seedSession.forceRecheck(seedHandle)
        let seedPort = try await seedSession.ensureListeningAndPort()

        defer { Task { await seedSession.shutdown() } }

        // 4. Leech session: add by magnet (metadata present via metainfo add to keep
        //    this path deterministic) and inject the seed's loopback peer.
        var leechConfig = configuration
        leechConfig.allowIncomingConnections = false
        leechConfig.enableDHT = false
        let leechSession = try await Session(configuration: leechConfig)
        let leechHandle = try await leechSession.addTorrent(
            metainfoBytes: created.bencoded,
            saveDirectory: downloadDir,
            displayName: created.metainfo.name,
            start: true,
            resumeData: nil
        )
        defer { Task { await leechSession.shutdown() } }

        // Inject the seed's 127.0.0.1:<port> peer directly.
        let seedPeer = PeerAddress(host: "127.0.0.1", port: seedPort)
        try await leechSession.injectPeer(seedPeer, for: leechHandle)

        // 5. Await completion within the timeout.
        try await awaitCompletion(session: leechSession, handle: leechHandle, timeout: timeout)

        // 6. Verify bytes: SHA-256 of the downloaded file equals the source.
        let downloadedFile = downloadDir.appendingPathComponent(payloadName)
        let downloaded = try Array(Data(contentsOf: downloadedFile))
        let downloadedDigest = sha256Hex(downloaded)
        guard downloadedDigest == sourceDigest, downloaded == payload else {
            throw TorrentKitError.verificationFailed
        }

        let duration = started.duration(to: clock.now)
        return SelfTestReport(
            infoHash: created.metainfo.infoHash,
            magnet: created.magnet.rawURI,
            bytesVerified: Int64(downloaded.count),
            sha256Hex: downloadedDigest,
            duration: duration
        )
    }

    /// Polls the leech status until it reports seeding/complete or times out.
    static func awaitCompletion(session: Session, handle: TorrentHandle, timeout: Duration) async throws {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while clock.now < deadline {
            let status = try await session.status(for: handle)
            if status.isSeed && status.progress >= 1.0 {
                return
            }
            try await Task.sleep(for: .milliseconds(50))
        }
        throw TorrentKitError.timedOut
    }

    // MARK: - Payload

    /// A deterministic payload (documented LCG) so the test is reproducible.
    static func deterministicPayload(byteCount: Int) -> [UInt8] {
        var out = [UInt8](repeating: 0, count: byteCount)
        var x: UInt32 = 0x1234_5678
        for i in 0..<byteCount {
            x = 1_103_515_245 &* x &+ 12345
            out[i] = UInt8((x >> 16) & 0xFF)
        }
        return out
    }

    static func sha256Hex(_ bytes: [UInt8]) -> String {
        let digest = SHA256.hash(data: Data(bytes))
        return digest.map { String(format: "%02x", $0) }.joined()
    }
}
