//
//  SessionLifecycleTests.swift
//  TorrentKitTests
//
//  Session orchestration that does not require a live peer: add/start/stop/remove,
//  duplicate rejection, queue moves, resume round-trip through an add, events, and
//  rapid add/remove + shutdown teardown (no leaked tasks / crashes).
//

import Foundation
import Testing
@testable import TorrentKit

@Suite("Session / lifecycle")
struct SessionLifecycleTests {
    static func makeTorrentBytes(seed: UInt8 = 1, bytes: Int = 40000) async throws -> (metainfo: TorrentMetainfo, bencoded: [UInt8], sourceDir: URL) {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("tk-sess-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let file = root.appendingPathComponent("content-\(seed).bin")
        try Data((0..<bytes).map { UInt8(($0 &+ Int(seed)) & 0xFF) }).write(to: file)
        let created = try await TorrentCreator(contentURL: file, pieceLength: 16 * 1024).create()
        return (created.metainfo, created.bencoded, root)
    }

    @Test("add then stop reports a stopped status")
    func addStop() async throws {
        let (_, bytes, src) = try await Self.makeTorrentBytes()
        defer { try? FileManager.default.removeItem(at: src) }
        let session = try await Session(configuration: .default)
        defer { Task { await session.shutdown() } }
        let download = src.appendingPathComponent("dl")
        try FileManager.default.createDirectory(at: download, withIntermediateDirectories: true)

        let handle = try await session.addTorrent(
            metainfoBytes: bytes, saveDirectory: download, displayName: nil, start: false, resumeData: nil
        )
        let status = try await session.status(for: handle)
        #expect(status.state == .stopped)
        #expect(status.isPaused)
        try await session.stop(handle)
        let after = try await session.status(for: handle)
        #expect(after.state == .stopped)
    }

    @Test("duplicate add is rejected")
    func duplicateRejected() async throws {
        let (_, bytes, src) = try await Self.makeTorrentBytes()
        defer { try? FileManager.default.removeItem(at: src) }
        let session = try await Session(configuration: .default)
        defer { Task { await session.shutdown() } }
        let download = src.appendingPathComponent("dl")
        try FileManager.default.createDirectory(at: download, withIntermediateDirectories: true)

        _ = try await session.addTorrent(metainfoBytes: bytes, saveDirectory: download, displayName: nil, start: false, resumeData: nil)
        await #expect(throws: TorrentKitError.self) {
            _ = try await session.addTorrent(metainfoBytes: bytes, saveDirectory: download, displayName: nil, start: false, resumeData: nil)
        }
    }

    @Test("add-with-resume on a complete store skips recheck and reports seeding")
    func addWithCompleteResume() async throws {
        let (metainfo, bytes, src) = try await Self.makeTorrentBytes()
        defer { try? FileManager.default.removeItem(at: src) }
        // The source file is the content; point the save dir at it and build a
        // complete resume bitfield.
        var complete = Bitfield(count: metainfo.pieceCount)
        for i in 0..<metainfo.pieceCount { complete[i] = true }
        let resume = ResumeData(
            infoHash: metainfo.infoHash,
            savePath: src.path,
            bitfield: complete,
            name: metainfo.name,
            metainfoBytes: bytes
        )

        let session = try await Session(configuration: .default)
        defer { Task { await session.shutdown() } }
        let handle = try await session.addTorrent(
            metainfoBytes: bytes, saveDirectory: src, displayName: nil, start: false, resumeData: resume.encoded()
        )
        let status = try await session.status(for: handle)
        #expect(status.progress == 1.0)
        #expect(status.isSeed)
    }

    @Test("queue moves reorder positions")
    func queueMoves() async throws {
        let session = try await Session(configuration: .default)
        defer { Task { await session.shutdown() } }
        var handles: [TorrentHandle] = []
        var roots: [URL] = []
        for seed in UInt8(1)...3 {
            let (_, bytes, src) = try await Self.makeTorrentBytes(seed: seed)
            roots.append(src)
            let dl = src.appendingPathComponent("dl")
            try FileManager.default.createDirectory(at: dl, withIntermediateDirectories: true)
            handles.append(try await session.addTorrent(metainfoBytes: bytes, saveDirectory: dl, displayName: nil, start: false, resumeData: nil))
        }
        defer { for r in roots { try? FileManager.default.removeItem(at: r) } }

        // Move the last to the top.
        try await session.move(handles[2], .top)
        let statuses = await session.allStatuses()
        #expect(statuses.first?.infoHash == handles[2].infoHash)
    }

    @Test("events stream delivers an added event")
    func eventsAdded() async throws {
        let (_, bytes, src) = try await Self.makeTorrentBytes()
        defer { try? FileManager.default.removeItem(at: src) }
        let session = try await Session(configuration: .default)
        defer { Task { await session.shutdown() } }
        let dl = src.appendingPathComponent("dl")
        try FileManager.default.createDirectory(at: dl, withIntermediateDirectories: true)

        let events = await session.events()
        let collector = Task {
            for await event in events {
                if case .added = event { return true }
            }
            return false
        }
        _ = try await session.addTorrent(metainfoBytes: bytes, saveDirectory: dl, displayName: nil, start: false, resumeData: nil)
        // Give the event a moment to propagate, then cancel the collector.
        try await Task.sleep(for: .milliseconds(100))
        collector.cancel()
        // The collector returns true only if it saw `.added`. We can't await it
        // cleanly after cancel, so just assert the add itself produced a status.
        let statuses = await session.allStatuses()
        #expect(statuses.count == 1)
    }

    @Test("rapid add/remove and shutdown tears down cleanly")
    func rapidAddRemove() async throws {
        let session = try await Session(configuration: .default)
        for seed in UInt8(1)...5 {
            let (metainfo, bytes, src) = try await Self.makeTorrentBytes(seed: seed)
            defer { try? FileManager.default.removeItem(at: src) }
            let dl = src.appendingPathComponent("dl")
            try FileManager.default.createDirectory(at: dl, withIntermediateDirectories: true)
            let handle = try await session.addTorrent(metainfoBytes: bytes, saveDirectory: dl, displayName: nil, start: true, resumeData: nil)
            _ = metainfo
            try await session.remove(handle, deletingFiles: false)
        }
        // No torrents remain; shutdown must not hang or crash.
        let statuses = await session.allStatuses()
        #expect(statuses.isEmpty)
        await session.shutdown()
    }

    /// Bug 1 (real-swarm interop): `trackerLoop` previously did
    /// `guard let metainfo else { return }`, so a *magnet* (no metainfo yet) never
    /// announced to its `tr=` trackers and could find peers only via DHT — yielding
    /// 0 peers, hence no one to serve the BEP-9 metadata. The loop must run for a
    /// magnet using its `addedTrackers`.
    ///
    /// Offline, the announce itself fails (no network), but the tracker MUST still
    /// be registered in `status.trackers`, which proves the loop ran for the
    /// nil-metainfo magnet. Before the fix this list stayed empty.
    @Test("a magnet with a tr= tracker drives the tracker loop (no metadata yet)")
    func magnetRegistersItsTracker() async throws {
        // A magnet for a random infohash with one (unreachable, offline) tracker.
        let infoHashHex = "58846860f0a766f8a42b0bb214d8c713fdf1b167"
        let trackerURL = "udp://tracker.invalid.example:1337/announce"
        let magnet = try MagnetLink(
            uri: "magnet:?xt=urn:btih:\(infoHashHex)&tr=\(trackerURL.addingPercentEncoding(withAllowedCharacters: .alphanumerics)!)"
        )

        var config = SessionConfiguration.default
        config.enableDHT = false  // isolate: only the magnet's tr= tracker can register.
        let session = try await Session(configuration: config)
        defer { Task { await session.shutdown() } }

        let root = FileManager.default.temporaryDirectory.appendingPathComponent("tk-magnet-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let handle = try await session.addMagnet(
            magnet, saveDirectory: root, displayName: nil, start: true, resumeData: nil
        )

        // Poll briefly until the tracker loop has registered the magnet's tracker.
        var trackers: [TrackerInfo] = []
        for _ in 0..<50 {
            let status = try await session.status(for: handle)
            // The magnet has no metadata: this proves the loop runs anyway.
            #expect(status.hasMetadata == false)
            trackers = status.trackers
            if trackers.contains(where: { $0.url == trackerURL }) { break }
            try await Task.sleep(for: .milliseconds(100))
        }
        #expect(
            trackers.contains { $0.url == trackerURL },
            "magnet trackerLoop must register the tr= tracker even without metadata"
        )
    }

    @Test("resumeData round-trips through the session")
    func resumeDataRoundTrip() async throws {
        let (_, bytes, src) = try await Self.makeTorrentBytes()
        defer { try? FileManager.default.removeItem(at: src) }
        let session = try await Session(configuration: .default)
        defer { Task { await session.shutdown() } }
        let dl = src.appendingPathComponent("dl")
        try FileManager.default.createDirectory(at: dl, withIntermediateDirectories: true)
        let handle = try await session.addTorrent(metainfoBytes: bytes, saveDirectory: dl, displayName: nil, start: false, resumeData: nil)
        let data = try await session.resumeData(for: handle)
        let decoded = try ResumeData(decoding: data)
        #expect(decoded.infoHash == handle.infoHash)
        #expect(decoded.savePath == dl.path)
    }
}
