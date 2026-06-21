//
//  SelfTestLoopbackTests.swift
//  TorrentKitTests
//
//  The headline gate: a deterministic localhost loopback download. One Session
//  seeds a freshly-created torrent; another downloads it over real TCP on
//  127.0.0.1 (peer injected, no DHT/tracker network) and the bytes are verified.
//  Plus a magnet→metadata variant that exercises BEP-10/BEP-9 end-to-end offline.
//

import CryptoKit
import Foundation
import Testing
@testable import TorrentKit

/// Tags localhost-networked tests so CI can select/filter them.
extension Tag {
    @Tag static var loopback: Self
}

/// The loopback tests each stand up multiple `Session`s with their own
/// `NWListener`/`NWConnection` sockets and rate-limiter/driver tasks. Running them
/// in parallel saturates the cooperative thread pool and Network.framework queues,
/// which can starve a connection's receive callback and stall a transfer. They are
/// real end-to-end integration tests (full TCP transfer + byte verification), so
/// serializing them is the correct execution model — it removes the cross-test
/// resource contention without weakening what each test proves.
@Suite("Self-test loopback", .serialized)
struct SelfTestLoopbackTests {
    static func tempRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tk-loopback-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    static func sha256(_ url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    // MARK: - runSelfTest (the in-engine entry point)

    @Test("Session.runSelfTest creates, seeds, downloads, and byte-verifies", .tags(.loopback), .timeLimit(.minutes(1)))
    func runSelfTest() async throws {
        let root = try Self.tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = try await Session(configuration: .default)
        defer { Task { await session.shutdown() } }

        let report = try await session.runSelfTest(root: root, timeout: .seconds(30))
        #expect(report.bytesVerified == 256 * 1024)
        #expect(report.sha256Hex.count == 64)
        #expect(report.magnet.hasPrefix("magnet:?"))
    }

    // MARK: - Two-session loopback (explicit seed + leech)

    @Test("two sessions transfer a torrent over 127.0.0.1 with an injected peer", .tags(.loopback), .timeLimit(.minutes(1)))
    func twoSessionLoopback() async throws {
        let root = try Self.tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let sourceDir = root.appendingPathComponent("source")
        let downloadDir = root.appendingPathComponent("download")
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: downloadDir, withIntermediateDirectories: true)

        // Deterministic multi-piece payload.
        let payload = SelfTest.deterministicPayload(byteCount: 300 * 1024)
        let sourceFile = sourceDir.appendingPathComponent("data.bin")
        try Data(payload).write(to: sourceFile)
        let sourceHash = try Self.sha256(sourceFile)

        let created = try await TorrentCreator(contentURL: sourceFile, pieceLength: 16 * 1024).create()

        // Seed session.
        var seedConfig = SessionConfiguration.default
        seedConfig.allowIncomingConnections = true
        seedConfig.listenPort = 0
        seedConfig.enableDHT = false
        let seed = try await Session(configuration: seedConfig)
        defer { Task { await seed.shutdown() } }
        let seedHandle = try await seed.addTorrent(
            metainfoBytes: created.bencoded,
            saveDirectory: sourceDir,
            displayName: created.metainfo.name,
            start: true,
            resumeData: nil
        )
        try await seed.forceRecheck(seedHandle)
        let port = try await seed.ensureListeningAndPort()
        #expect(port != 0)

        // Leech session.
        var leechConfig = SessionConfiguration.default
        leechConfig.allowIncomingConnections = false
        leechConfig.enableDHT = false
        let leech = try await Session(configuration: leechConfig)
        defer { Task { await leech.shutdown() } }
        let leechHandle = try await leech.addTorrent(
            metainfoBytes: created.bencoded,
            saveDirectory: downloadDir,
            displayName: created.metainfo.name,
            start: true,
            resumeData: nil
        )
        try await leech.injectPeer(PeerAddress(host: "127.0.0.1", port: port), for: leechHandle)

        try await SelfTest.awaitCompletion(session: leech, handle: leechHandle, timeout: .seconds(30))

        // Verify.
        let status = try await leech.status(for: leechHandle)
        #expect(status.isSeed)
        #expect(status.progress == 1.0)
        #expect(status.state == .seeding)
        #expect(status.pieceCount == created.metainfo.pieceCount)

        let downloadedFile = downloadDir.appendingPathComponent("data.bin")
        let downloadedHash = try Self.sha256(downloadedFile)
        #expect(downloadedHash == sourceHash)
        let downloaded = try Array(Data(contentsOf: downloadedFile))
        #expect(downloaded == payload)
    }

    // MARK: - Magnet → metadata loopback (BEP-10 + BEP-9)

    @Test("a magnet add fetches metadata via ut_metadata then downloads", .tags(.loopback), .timeLimit(.minutes(1)))
    func magnetMetadataLoopback() async throws {
        let root = try Self.tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let sourceDir = root.appendingPathComponent("source")
        let downloadDir = root.appendingPathComponent("download")
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: downloadDir, withIntermediateDirectories: true)

        let payload = SelfTest.deterministicPayload(byteCount: 200 * 1024)
        let sourceFile = sourceDir.appendingPathComponent("magnet.bin")
        try Data(payload).write(to: sourceFile)
        let sourceHash = try Self.sha256(sourceFile)

        let created = try await TorrentCreator(contentURL: sourceFile, pieceLength: 16 * 1024).create()

        // Seed: full metainfo (so it can serve both data and metadata).
        var seedConfig = SessionConfiguration.default
        seedConfig.allowIncomingConnections = true
        seedConfig.listenPort = 0
        seedConfig.enableDHT = false
        let seed = try await Session(configuration: seedConfig)
        defer { Task { await seed.shutdown() } }
        let seedHandle = try await seed.addTorrent(
            metainfoBytes: created.bencoded,
            saveDirectory: sourceDir,
            displayName: created.metainfo.name,
            start: true,
            resumeData: nil
        )
        try await seed.forceRecheck(seedHandle)
        let port = try await seed.ensureListeningAndPort()

        // Leech: start from the MAGNET (no metadata), only the injected peer.
        var leechConfig = SessionConfiguration.default
        leechConfig.allowIncomingConnections = false
        leechConfig.enableDHT = false
        let leech = try await Session(configuration: leechConfig)
        defer { Task { await leech.shutdown() } }
        let magnet = created.magnet
        let leechHandle = try await leech.addMagnet(
            magnet,
            saveDirectory: downloadDir,
            displayName: nil,
            start: true,
            resumeData: nil
        )
        // Before metadata, the status reports no metadata.
        let early = try await leech.status(for: leechHandle)
        #expect(!early.hasMetadata)

        try await leech.injectPeer(PeerAddress(host: "127.0.0.1", port: port), for: leechHandle)

        try await SelfTest.awaitCompletion(session: leech, handle: leechHandle, timeout: .seconds(45))

        let status = try await leech.status(for: leechHandle)
        #expect(status.hasMetadata)
        #expect(status.isSeed)
        #expect(status.progress == 1.0)

        let downloadedFile = downloadDir.appendingPathComponent("magnet.bin")
        let downloadedHash = try Self.sha256(downloadedFile)
        #expect(downloadedHash == sourceHash)
    }
}
