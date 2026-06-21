import Foundation

protocol TorrentEngineServicing: Sendable {
    func addMagnet(_ request: AddMagnetRequest) async throws -> TorrentSnapshot
    func addTorrentFile(_ request: AddTorrentFileEngineRequest) async throws -> TorrentSnapshot
    func startTorrent(id: TorrentID) async throws
    func forceStartTorrent(id: TorrentID) async throws -> TorrentSnapshot
    func stopTorrent(id: TorrentID) async throws
    func removeTorrent(id: TorrentID, deletingFiles: Bool) async throws
    func renameTorrent(id: TorrentID, to name: String) async throws -> TorrentSnapshot
    func setTorrentLocation(id: TorrentID, to directory: URL) async throws -> TorrentSnapshot
    func forceRecheckTorrent(id: TorrentID) async throws -> TorrentSnapshot
    func forceReannounceTorrent(id: TorrentID) async throws -> TorrentSnapshot
    func moveTorrentInQueue(id: TorrentID, move: TorrentQueueMove) async throws -> TorrentSnapshot
    func setTorrentLimits(id: TorrentID, limits: TorrentLimitsSnapshot) async throws -> TorrentSnapshot
    func setTorrentShareRules(id: TorrentID, shareRules: TorrentShareRuleSnapshot) async throws -> TorrentSnapshot
    func snapshot(for id: TorrentID) async throws -> TorrentSnapshot
    func snapshots() async -> [TorrentSnapshot]
    func refreshSnapshots() async throws -> [TorrentSnapshot]
    func events() async -> AsyncStream<TorrentEngineEvent>
    /// Tears down the engine and any backing session at app teardown. Defaults to
    /// a no-op for engines with no resources to release.
    func shutdown() async
}

extension TorrentEngineServicing {
    func shutdown() async {}
}

struct AddMagnetRequest: Hashable, Sendable {
    var magnetURI: String
    var saveDirectory: URL
    var displayName: String?
    var category: String
    var tags: Set<String>
    var startImmediately: Bool
    var resumeData: Data?

    init(
        magnetURI: String,
        saveDirectory: URL = URL(fileURLWithPath: NSTemporaryDirectory()),
        displayName: String? = nil,
        category: String = "",
        tags: Set<String> = [],
        startImmediately: Bool = true,
        resumeData: Data? = nil
    ) {
        self.magnetURI = magnetURI
        self.saveDirectory = saveDirectory
        self.displayName = displayName
        self.category = category
        self.tags = TagListFormatter.normalizedTags(from: tags)
        self.startImmediately = startImmediately
        self.resumeData = resumeData
    }
}

struct AddTorrentFileEngineRequest: Hashable, Sendable {
    var fileURL: URL
    var saveDirectory: URL
    var displayName: String?
    var category: String
    var tags: Set<String>
    var startImmediately: Bool
    var resumeData: Data?

    init(
        fileURL: URL,
        saveDirectory: URL,
        displayName: String? = nil,
        category: String = "",
        tags: Set<String> = [],
        startImmediately: Bool = true,
        resumeData: Data? = nil
    ) {
        self.fileURL = fileURL
        self.saveDirectory = saveDirectory
        self.displayName = displayName
        self.category = category
        self.tags = TagListFormatter.normalizedTags(from: tags)
        self.startImmediately = startImmediately
        self.resumeData = resumeData
    }
}

enum TorrentEngineEvent: Equatable, Sendable {
    case added(TorrentSnapshot)
    case started(TorrentSnapshot)
    case stopped(TorrentSnapshot)
    case updated(TorrentSnapshot)
    case removed(TorrentID, deletingFiles: Bool)
    case rejected(TorrentEngineRejection)
}

enum TorrentEngineRejection: Equatable, Sendable {
    case duplicate(TorrentID)
    case invalidMagnet(String)
    case missingTorrent(TorrentID)
}

enum TorrentEngineError: Error, Equatable, Sendable {
    case rejected(TorrentEngineRejection)
    case unimplemented
}

struct UnimplementedTorrentEngine: TorrentEngineServicing {
    init() {}

    func addMagnet(_ request: AddMagnetRequest) async throws -> TorrentSnapshot {
        throw TorrentEngineError.unimplemented
    }

    func addTorrentFile(_ request: AddTorrentFileEngineRequest) async throws -> TorrentSnapshot {
        throw TorrentEngineError.unimplemented
    }

    func startTorrent(id: TorrentID) async throws {
        throw TorrentEngineError.unimplemented
    }

    func forceStartTorrent(id: TorrentID) async throws -> TorrentSnapshot {
        throw TorrentEngineError.unimplemented
    }

    func stopTorrent(id: TorrentID) async throws {
        throw TorrentEngineError.unimplemented
    }

    func removeTorrent(id: TorrentID, deletingFiles: Bool) async throws {
        throw TorrentEngineError.unimplemented
    }

    func renameTorrent(id: TorrentID, to name: String) async throws -> TorrentSnapshot {
        throw TorrentEngineError.unimplemented
    }

    func setTorrentLocation(id: TorrentID, to directory: URL) async throws -> TorrentSnapshot {
        throw TorrentEngineError.unimplemented
    }

    func forceRecheckTorrent(id: TorrentID) async throws -> TorrentSnapshot {
        throw TorrentEngineError.unimplemented
    }

    func forceReannounceTorrent(id: TorrentID) async throws -> TorrentSnapshot {
        throw TorrentEngineError.unimplemented
    }

    func moveTorrentInQueue(id: TorrentID, move: TorrentQueueMove) async throws -> TorrentSnapshot {
        throw TorrentEngineError.unimplemented
    }

    func setTorrentLimits(id: TorrentID, limits: TorrentLimitsSnapshot) async throws -> TorrentSnapshot {
        throw TorrentEngineError.unimplemented
    }

    func setTorrentShareRules(id: TorrentID, shareRules: TorrentShareRuleSnapshot) async throws -> TorrentSnapshot {
        throw TorrentEngineError.unimplemented
    }

    func snapshot(for id: TorrentID) async throws -> TorrentSnapshot {
        throw TorrentEngineError.rejected(.missingTorrent(id))
    }

    func snapshots() async -> [TorrentSnapshot] {
        []
    }

    func refreshSnapshots() async throws -> [TorrentSnapshot] {
        []
    }

    func events() async -> AsyncStream<TorrentEngineEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: TorrentEngineEvent.self)
        continuation.finish()
        return stream
    }
}
