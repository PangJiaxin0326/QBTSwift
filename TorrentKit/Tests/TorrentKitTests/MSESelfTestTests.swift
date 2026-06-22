//
//  MSESelfTestTests.swift
//  TorrentKitTests
//
//  The integration gate for MSE/PE: two real `Session`s transfer a torrent over
//  127.0.0.1 with encryption enabled/required, negotiating RC4 end-to-end (the
//  leech runs the MSE initiator, the seed the MSE responder). The downloaded bytes
//  are verified. A `.disabled` (plaintext) variant stays green. Run the encrypted
//  path ~5× to confirm determinism (no flake).
//

import CryptoKit
import Foundation
import Testing
@testable import TorrentKit

@Suite("MSE self-test loopback", .serialized)
struct MSESelfTestTests {
    static func tempRoot() throws -> URL {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("tk-mse-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        return root
    }

    static func sha256(_ url: URL) throws -> String {
        let data = try Data(contentsOf: url)
        return SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    /// Runs a full two-session loopback transfer with both sides on `policy`,
    /// verifying the downloaded bytes match the source.
    static func runTransfer(policy: EncryptionPolicy) async throws {
        let root = try tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        let sourceDir = root.appendingPathComponent("source")
        let downloadDir = root.appendingPathComponent("download")
        try FileManager.default.createDirectory(at: sourceDir, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: downloadDir, withIntermediateDirectories: true)

        let payload = SelfTest.deterministicPayload(byteCount: 300 * 1024)
        let sourceFile = sourceDir.appendingPathComponent("data.bin")
        try Data(payload).write(to: sourceFile)
        let sourceHash = try sha256(sourceFile)

        let created = try await TorrentCreator(contentURL: sourceFile, pieceLength: 16 * 1024).create()

        // Seed: incoming on, so it accepts the leech's (encrypted) inbound dial.
        var seedConfig = SessionConfiguration.default
        seedConfig.allowIncomingConnections = true
        seedConfig.listenPort = 0
        seedConfig.enableDHT = false
        seedConfig.encryptionPolicy = policy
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

        // Leech: dials the seed; under .enabled/.required it runs the MSE initiator.
        var leechConfig = SessionConfiguration.default
        leechConfig.allowIncomingConnections = false
        leechConfig.enableDHT = false
        leechConfig.encryptionPolicy = policy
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

        let status = try await leech.status(for: leechHandle)
        #expect(status.isSeed)
        #expect(status.progress == 1.0)

        let downloadedFile = downloadDir.appendingPathComponent("data.bin")
        #expect(try sha256(downloadedFile) == sourceHash)
        #expect(try Array(Data(contentsOf: downloadedFile)) == payload)
    }

    @Test("two sessions transfer with encryption REQUIRED (RC4 negotiated)", .timeLimit(.minutes(1)))
    func requiredEncryptedTransfer() async throws {
        try await Self.runTransfer(policy: .required)
    }

    @Test("two sessions transfer with encryption ENABLED", .timeLimit(.minutes(1)))
    func enabledEncryptedTransfer() async throws {
        try await Self.runTransfer(policy: .enabled)
    }

    @Test("two sessions transfer with encryption DISABLED (plaintext)", .timeLimit(.minutes(1)))
    func disabledPlaintextTransfer() async throws {
        try await Self.runTransfer(policy: .disabled)
    }

    @Test("Session.runSelfTest passes with encryption enabled", .timeLimit(.minutes(1)))
    func runSelfTestEncrypted() async throws {
        let root = try Self.tempRoot()
        defer { try? FileManager.default.removeItem(at: root) }
        var config = SessionConfiguration.default
        config.encryptionPolicy = .enabled
        let session = try await Session(configuration: config)
        defer { Task { await session.shutdown() } }
        let report = try await session.runSelfTest(root: root, timeout: .seconds(30))
        #expect(report.bytesVerified == 256 * 1024)
    }
}
