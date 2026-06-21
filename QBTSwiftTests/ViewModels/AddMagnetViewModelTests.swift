import Foundation
import SwiftData
import Testing
@testable import QBTSwift

@MainActor
struct AddMagnetViewModelTests {
    @Test func emptyMagnetShowsValidationError() async {
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            torrentEngine: RecordingTorrentEngine()
        )

        viewModel.pendingMagnetURI = " "
        await viewModel.addPendingMagnet()

        #expect(viewModel.addLinkErrorMessage == "Enter a magnet link or torrent URL.")
    }

    @Test func successfulAddAppendsTorrentSnapshot() async throws {
        let snapshot = makeSnapshot(
            id: "btih:0123456789abcdef0123456789abcdef01234567",
            name: "Legal Test",
            progress: 1,
            state: .stoppedUploading
        )
        let engine = RecordingTorrentEngine(addSnapshot: snapshot)
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            torrentEngine: engine,
            downloadsDirectoryProvider: { URL(fileURLWithPath: NSTemporaryDirectory()) }
        )

        viewModel.pendingMagnetURI = "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567&dn=Legal%20Test"
        await viewModel.addPendingMagnet()

        #expect(viewModel.torrents.map(\.name) == ["Legal Test"])
        #expect(viewModel.summary.torrentCount == 1)
        #expect(viewModel.addLinkStatusMessage == "Torrent added.")
    }

    @Test func addMagnetUsesPendingOptions() async throws {
        let savePath = "/tmp/QBTSwiftOptionedDownloads"
        let engine = RecordingTorrentEngine()
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            torrentEngine: engine,
            downloadsDirectoryProvider: { URL(fileURLWithPath: "/Unused", isDirectory: true) }
        )

        viewModel.pendingMagnetURI = "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567&dn=Legal%20Test"
        viewModel.pendingSavePath = savePath
        viewModel.pendingStartPaused = true
        viewModel.pendingCategory = "Linux"
        viewModel.pendingTagsText = "iso, fixture"

        await viewModel.addPendingMagnet()

        let requests = await engine.recordedMagnetRequests()
        let request = try #require(requests.first)
        let snapshot = try #require(viewModel.torrents.first)

        #expect(request.saveDirectory.path == savePath)
        #expect(request.startImmediately == false)
        #expect(request.category == "Linux")
        #expect(request.tags == ["fixture", "iso"])
        #expect(snapshot.savePath == savePath)
        #expect(snapshot.category == "Linux")
        #expect(snapshot.tags == ["fixture", "iso"])
    }

    @Test func addTorrentURLDownloadsFileAndUsesPendingOptions() async throws {
        let savePath = "/tmp/QBTSwiftURLDownloads"
        let engine = RecordingTorrentEngine()
        let network = RecordingNetworkDownloader(result: .torrentFile(Data("torrent-data".utf8)))
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            torrentEngine: engine,
            networkDownloader: network,
            downloadsDirectoryProvider: { URL(fileURLWithPath: "/Unused", isDirectory: true) }
        )

        viewModel.pendingMagnetURI = "https://example.invalid/legal.torrent"
        viewModel.pendingSavePath = savePath
        viewModel.pendingStartPaused = true
        viewModel.pendingCategory = "Linux"
        viewModel.pendingTagsText = "url, fixture"

        await viewModel.addPendingMagnet()

        let downloadRequest = try #require(await network.requests().first)
        let fileRequest = try #require(await engine.recordedTorrentFileRequests().first)
        let snapshot = try #require(viewModel.torrents.first)

        #expect(downloadRequest.url == URL(string: "https://example.invalid/legal.torrent")!)
        #expect(downloadRequest.byteLimit == 100 * 1024 * 1024)
        #expect(downloadRequest.destinationURL?.pathExtension == "torrent")
        #expect(fileRequest.fileURL == downloadRequest.destinationURL)
        #expect(fileRequest.saveDirectory.path == savePath)
        #expect(fileRequest.startImmediately == false)
        #expect(fileRequest.category == "Linux")
        #expect(fileRequest.tags == ["fixture", "url"])
        #expect(snapshot.savePath == savePath)
        #expect(viewModel.addLinkStatusMessage == "Torrent added.")
    }

    @Test func addTorrentURLMagnetRedirectAddsMagnetWithPendingOptions() async throws {
        let magnet = "magnet:?xt=urn:btih:feedfacefeedfacefeedfacefeedfacefeedface&dn=Redirect"
        let engine = RecordingTorrentEngine()
        let network = RecordingNetworkDownloader(result: .magnet(magnet))
        var preferences = AppPreferences.defaults(downloadsDirectory: URL(fileURLWithPath: "/Downloads", isDirectory: true))
        preferences.network.useProxy = true
        preferences.network.proxyHost = "127.0.0.1"
        preferences.network.proxyPort = 8080
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            torrentEngine: engine,
            networkDownloader: network,
            preferences: preferences
        )

        viewModel.pendingMagnetURI = "https://example.invalid/redirect"
        viewModel.pendingCategory = "Redirected"
        viewModel.pendingTagsText = "remote"

        await viewModel.addPendingMagnet()

        let downloadRequest = try #require(await network.requests().first)
        let magnetRequest = try #require(await engine.recordedMagnetRequests().first)

        #expect(downloadRequest.proxyConfiguration == .http(host: "127.0.0.1", port: 8080))
        #expect(magnetRequest.magnetURI == magnet)
        #expect(magnetRequest.category == "Redirected")
        #expect(magnetRequest.tags == ["remote"])
    }

    @Test func addTorrentURLUsesSubmittedOptionsWhenFieldsChangeDuringDownload() async throws {
        let engine = RecordingTorrentEngine()
        let viewModelBox = MainWindowViewModelBox()
        let network = MutatingNetworkDownloader(result: .torrentFile) {
            guard let viewModel = viewModelBox.viewModel else {
                return
            }

            viewModel.pendingMagnetURI = "https://example.invalid/changed.torrent"
            viewModel.pendingSavePath = "/tmp/QBTSwiftChanged"
            viewModel.pendingStartPaused = false
            viewModel.pendingCategory = "Changed"
            viewModel.pendingTagsText = "changed"
        }
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            torrentEngine: engine,
            networkDownloader: network,
            downloadsDirectoryProvider: { URL(fileURLWithPath: "/Unused", isDirectory: true) }
        )
        viewModelBox.viewModel = viewModel

        viewModel.pendingMagnetURI = "https://example.invalid/legal.torrent"
        viewModel.pendingSavePath = "/tmp/QBTSwiftSubmitted"
        viewModel.pendingStartPaused = true
        viewModel.pendingCategory = "Submitted"
        viewModel.pendingTagsText = "url, submitted"

        await viewModel.addPendingMagnet()

        let downloadRequest = try #require(await network.requests().first)
        let fileRequest = try #require(await engine.recordedTorrentFileRequests().first)
        #expect(downloadRequest.url == URL(string: "https://example.invalid/legal.torrent")!)
        #expect(fileRequest.saveDirectory.path == "/tmp/QBTSwiftSubmitted")
        #expect(fileRequest.startImmediately == false)
        #expect(fileRequest.category == "Submitted")
        #expect(fileRequest.tags == ["submitted", "url"])
    }

    @Test func addTorrentURLMagnetRedirectUsesSubmittedOptionsWhenFieldsChangeDuringDownload() async throws {
        let magnet = "magnet:?xt=urn:btih:1111111111111111111111111111111111111111&dn=Submitted"
        let engine = RecordingTorrentEngine()
        let viewModelBox = MainWindowViewModelBox()
        let network = MutatingNetworkDownloader(result: .magnet(magnet)) {
            guard let viewModel = viewModelBox.viewModel else {
                return
            }

            viewModel.pendingMagnetURI = "https://example.invalid/changed"
            viewModel.pendingSavePath = "/tmp/QBTSwiftChanged"
            viewModel.pendingStartPaused = false
            viewModel.pendingCategory = "Changed"
            viewModel.pendingTagsText = "changed"
        }
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            torrentEngine: engine,
            networkDownloader: network,
            downloadsDirectoryProvider: { URL(fileURLWithPath: "/Unused", isDirectory: true) }
        )
        viewModelBox.viewModel = viewModel

        viewModel.pendingMagnetURI = "https://example.invalid/redirect"
        viewModel.pendingSavePath = "/tmp/QBTSwiftSubmittedMagnet"
        viewModel.pendingStartPaused = true
        viewModel.pendingCategory = "Submitted"
        viewModel.pendingTagsText = "redirect, submitted"

        await viewModel.addPendingMagnet()

        let downloadRequest = try #require(await network.requests().first)
        let magnetRequest = try #require(await engine.recordedMagnetRequests().first)
        #expect(downloadRequest.url == URL(string: "https://example.invalid/redirect")!)
        #expect(magnetRequest.saveDirectory.path == "/tmp/QBTSwiftSubmittedMagnet")
        #expect(magnetRequest.startImmediately == false)
        #expect(magnetRequest.category == "Submitted")
        #expect(magnetRequest.tags == ["redirect", "submitted"])
    }

    @Test func canceledTorrentURLDownloadLeavesEngineUntouched() async throws {
        let engine = RecordingTorrentEngine()
        let network = SlowNetworkDownloader()
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            torrentEngine: engine,
            networkDownloader: network
        )

        viewModel.pendingMagnetURI = "https://example.invalid/slow.torrent"
        let task = Task {
            await viewModel.addPendingMagnet()
        }
        task.cancel()
        await task.value

        #expect(await engine.recordedMagnetRequests().isEmpty)
        #expect(await engine.recordedTorrentFileRequests().isEmpty)
        #expect(viewModel.torrents.isEmpty)
        #expect(viewModel.addLinkStatusMessage == "Download canceled.")
    }

    @Test func immediateCancelAfterSubmittedURLDoesNotAddTorrent() async throws {
        let engine = RecordingTorrentEngine()
        let network = SlowNetworkDownloader()
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            torrentEngine: engine,
            networkDownloader: network
        )

        viewModel.pendingMagnetURI = "https://example.invalid/race.torrent"
        viewModel.submitPendingAddLink()
        viewModel.cancelPendingAddLink()

        try await Task.sleep(nanoseconds: 50_000_000)

        #expect(await engine.recordedMagnetRequests().isEmpty)
        #expect(await engine.recordedTorrentFileRequests().isEmpty)
        #expect(viewModel.torrents.isEmpty)
        #expect(viewModel.isAddingMagnet == false)
        #expect(viewModel.addLinkStatusMessage == "Download canceled.")
    }

    @Test func addLinkSheetDismissalCancelsInFlightURLDownload() async throws {
        let engine = RecordingTorrentEngine()
        let network = SlowNetworkDownloader()
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            torrentEngine: engine,
            networkDownloader: network
        )

        viewModel.pendingMagnetURI = "https://example.invalid/dismissed.torrent"
        viewModel.submitPendingAddLink()
        viewModel.addLinkSheetDidDisappear()

        try await Task.sleep(nanoseconds: 50_000_000)

        #expect(await engine.recordedMagnetRequests().isEmpty)
        #expect(await engine.recordedTorrentFileRequests().isEmpty)
        #expect(viewModel.torrents.isEmpty)
        #expect(viewModel.isAddingMagnet == false)
        #expect(viewModel.addLinkStatusMessage == "Download canceled.")
    }

    @Test func successfulAddSheetDisappearanceKeepsAddedStatus() async throws {
        let engine = RecordingTorrentEngine()
        let network = RecordingNetworkDownloader(result: .torrentFile(Data("torrent-data".utf8)))
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            torrentEngine: engine,
            networkDownloader: network
        )

        viewModel.pendingMagnetURI = "https://example.invalid/legal.torrent"
        viewModel.submitPendingAddLink()
        try await waitUntil(timeoutNanoseconds: 1_000_000_000) {
            viewModel.addLinkStatusMessage == "Torrent added."
        }
        viewModel.addLinkSheetDidDisappear()

        #expect(await engine.recordedTorrentFileRequests().isEmpty == false)
        #expect(viewModel.torrents.isEmpty == false)
        #expect(viewModel.addLinkStatusMessage == "Torrent added.")
    }

    @Test func cancelDuringDirectMagnetEngineAddSkipsFinalization() async throws {
        let engine = DelayedAddTorrentEngine(mode: .magnet)
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            torrentEngine: engine
        )

        viewModel.pendingMagnetURI = "magnet:?xt=urn:btih:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa&dn=Slow"
        viewModel.submitPendingAddLink()
        await engine.waitUntilEntered()
        viewModel.cancelPendingAddLink()
        await engine.release()

        try await waitUntil(timeoutNanoseconds: 1_000_000_000) {
            viewModel.isAddingMagnet == false
        }

        #expect(viewModel.torrents.isEmpty)
        #expect(viewModel.isAddLinkSheetPresented == false)
        #expect(viewModel.addLinkStatusMessage == "Download canceled.")
    }

    @Test func cancelDuringDownloadedTorrentFileEngineAddSkipsFinalization() async throws {
        let engine = DelayedAddTorrentEngine(mode: .torrentFile)
        let network = RecordingNetworkDownloader(result: .torrentFile(Data("torrent-data".utf8)))
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            torrentEngine: engine,
            networkDownloader: network
        )

        viewModel.pendingMagnetURI = "https://example.invalid/slow-engine.torrent"
        viewModel.submitPendingAddLink()
        await engine.waitUntilEntered()
        viewModel.addLinkSheetDidDisappear()
        await engine.release()

        try await waitUntil(timeoutNanoseconds: 1_000_000_000) {
            viewModel.isAddingMagnet == false
        }

        #expect(viewModel.torrents.isEmpty)
        #expect(viewModel.isAddLinkSheetPresented == false)
        #expect(viewModel.addLinkStatusMessage == "Download canceled.")
    }

    @Test func torrentFileImportUsesPendingOptions() async throws {
        let torrentFile = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "Optioned File.torrent")
        try Data("torrent".utf8).write(to: torrentFile)
        defer { try? FileManager.default.removeItem(at: torrentFile) }

        let engine = RecordingTorrentEngine()
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            torrentEngine: engine
        )
        viewModel.pendingSavePath = "/tmp/QBTSwiftFileOptions"
        viewModel.pendingStartPaused = true
        viewModel.pendingCategory = "Docs"
        viewModel.pendingTagsText = "manual"

        await viewModel.importTorrentFile(at: torrentFile)

        let request = try #require(await engine.recordedTorrentFileRequests().first)
        #expect(request.saveDirectory.path == "/tmp/QBTSwiftFileOptions")
        #expect(request.startImmediately == false)
        #expect(request.category == "Docs")
        #expect(request.tags == ["manual"])
    }

    @Test func successfulAddRefreshesProgressRatesAndPersistsRecord() async throws {
        let infoHash = "abcdefabcdefabcdefabcdefabcdefabcdefabcd"
        let savePath = "/tmp/QBTSwiftDownloads"
        let container = try PersistenceConfiguration.makeModelContainer(configuration: .inMemory)
        let context = ModelContext(container)
        let recordStore = DownloadRecordStore(modelContext: context)
        let initialSnapshot = makeSnapshot(
            id: "btih:\(infoHash)",
            name: "Legal Test",
            progress: 0,
            state: .downloadingMetadata,
            sizeBytes: 1_000,
            savePath: savePath
        )
        let refreshedSnapshot = makeSnapshot(
            id: "btih:\(infoHash)",
            name: "Legal Test",
            progress: 0.42,
            state: .downloading,
            sizeBytes: 1_000,
            downloadRateBytesPerSecond: 2_048,
            uploadRateBytesPerSecond: 256,
            savePath: savePath
        )
        let engine = RecordingTorrentEngine(addSnapshot: initialSnapshot, refreshedSnapshots: [refreshedSnapshot])
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            torrentEngine: engine,
            downloadRecordStore: recordStore,
            downloadsDirectoryProvider: { URL(fileURLWithPath: savePath, isDirectory: true) }
        )

        viewModel.pendingMagnetURI = "magnet:?xt=urn:btih:\(infoHash)&dn=Legal%20Test"
        await viewModel.addPendingMagnet()

        #expect(viewModel.torrents.first?.progress == 0.42)
        #expect(viewModel.torrents.first?.state == .downloading)
        #expect(viewModel.torrents.first?.downloadRateBytesPerSecond == 2_048)
        #expect(viewModel.torrents.first?.uploadRateBytesPerSecond == 256)
        #expect(viewModel.summary.downloadRateBytesPerSecond == 2_048)

        let records = try context.fetch(FetchDescriptor<DownloadRecord>())
        #expect(records.count == 1)
        #expect(records[0].idRawValue == "btih:\(infoHash)")
        #expect(records[0].progress == 0.42)
        #expect(records[0].savePath == savePath)
    }

    @Test func finishedRefreshStopsTransferAndClearsRates() async throws {
        let infoHash = "bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"
        let initialSnapshot = makeSnapshot(
            id: "btih:\(infoHash)",
            name: "Complete Test",
            progress: 0.98,
            state: .downloading,
            sizeBytes: 1_000,
            downloadRateBytesPerSecond: 4_096,
            uploadRateBytesPerSecond: 512,
            savePath: "/tmp"
        )
        let refreshedSnapshot = makeSnapshot(
            id: "btih:\(infoHash)",
            name: "Complete Test",
            progress: 1,
            state: .stoppedUploading,
            sizeBytes: 1_000,
            downloadRateBytesPerSecond: 0,
            uploadRateBytesPerSecond: 0,
            eta: nil,
            savePath: "/tmp"
        )
        let engine = RecordingTorrentEngine(addSnapshot: initialSnapshot, refreshedSnapshots: [refreshedSnapshot])
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            torrentEngine: engine,
            downloadsDirectoryProvider: { URL(fileURLWithPath: "/tmp", isDirectory: true) }
        )

        viewModel.pendingMagnetURI = "magnet:?xt=urn:btih:\(infoHash)&dn=Complete%20Test"
        await viewModel.addPendingMagnet()

        let snapshot = try #require(viewModel.torrents.first)
        #expect(snapshot.progress == 1)
        #expect(snapshot.state == .stoppedUploading)
        #expect(snapshot.downloadRateBytesPerSecond == 0)
        #expect(snapshot.uploadRateBytesPerSecond == 0)
        #expect(snapshot.eta == nil)
        #expect(viewModel.summary.downloadRateBytesPerSecond == 0)
        #expect(viewModel.summary.uploadRateBytesPerSecond == 0)
    }

    @Test func startAndPauseSelectedTorrentApplyReturnedStatus() async throws {
        let infoHash = "cccccccccccccccccccccccccccccccccccccccc"
        let id = TorrentID(rawValue: "btih:\(infoHash)")
        let initialSnapshot = makeSnapshot(
            id: id.rawValue,
            name: "Paused Test",
            progress: 0.2,
            state: .stoppedDownloading
        )
        let startedSnapshot = makeSnapshot(
            id: id.rawValue,
            name: "Paused Test",
            progress: 0.2,
            state: .downloading,
            downloadRateBytesPerSecond: 2_000,
            savePath: "/tmp"
        )
        let stoppedSnapshot = makeSnapshot(
            id: id.rawValue,
            name: "Paused Test",
            progress: 0.2,
            state: .stoppedDownloading,
            savePath: "/tmp"
        )
        let engine = RecordingTorrentEngine(
            initialSnapshots: [initialSnapshot],
            refreshedSnapshots: [initialSnapshot],
            startSnapshot: startedSnapshot,
            stopSnapshot: stoppedSnapshot
        )
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: [initialSnapshot]),
            torrentEngine: engine
        )

        viewModel.selectedTorrentID = id
        try await viewModel.refreshActiveTorrentStatuses()
        #expect(viewModel.canStartSelectedTorrent)

        await viewModel.startSelectedTorrent()

        #expect(viewModel.torrents.first?.state == .downloading)
        #expect(viewModel.torrents.first?.downloadRateBytesPerSecond == 2_000)
        #expect(viewModel.canPauseSelectedTorrent)

        await viewModel.pauseSelectedTorrent()

        #expect(viewModel.torrents.first?.state == .stoppedDownloading)
        #expect(viewModel.torrents.first?.downloadRateBytesPerSecond == 0)
        #expect(viewModel.canStartSelectedTorrent)
    }

    @Test func torrentFileImportAppendsAndPersistsRecord() async throws {
        let infoHash = "dddddddddddddddddddddddddddddddddddddddd"
        let savePath = "/tmp/QBTSwiftTorrentFile"
        let torrentFile = URL(fileURLWithPath: NSTemporaryDirectory())
            .appending(path: "Legal File.torrent")
        try Data("torrent".utf8).write(to: torrentFile)
        defer { try? FileManager.default.removeItem(at: torrentFile) }

        let container = try PersistenceConfiguration.makeModelContainer(configuration: .inMemory)
        let context = ModelContext(container)
        let recordStore = DownloadRecordStore(modelContext: context)
        let fileSnapshot = makeSnapshot(
            id: "btih:\(infoHash)",
            name: "Legal File",
            progress: 0.1,
            state: .downloading,
            downloadRateBytesPerSecond: 1_024,
            savePath: savePath
        )
        let engine = RecordingTorrentEngine(fileSnapshot: fileSnapshot)
        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            torrentEngine: engine,
            downloadRecordStore: recordStore,
            downloadsDirectoryProvider: { URL(fileURLWithPath: savePath, isDirectory: true) }
        )

        await viewModel.importTorrentFile(at: torrentFile)

        let snapshot = try #require(viewModel.torrents.first)
        #expect(snapshot.id.rawValue == "btih:\(infoHash)")
        #expect(snapshot.name == "Legal File")
        #expect(viewModel.selectedTorrentID == snapshot.id)

        let records = try context.fetch(FetchDescriptor<DownloadRecord>())
        #expect(records.count == 1)
        #expect(records[0].idRawValue == "btih:\(infoHash)")
        #expect(records[0].savePath == savePath)
    }

    @Test func restoredStoppedTorrentWithoutEngineHandleCannotStart() async throws {
        let id = TorrentID(rawValue: "btih:eeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeeee")
        let container = try PersistenceConfiguration.makeModelContainer(configuration: .inMemory)
        let context = ModelContext(container)
        let recordStore = DownloadRecordStore(modelContext: context)
        let snapshot = makeSnapshot(
            id: id.rawValue,
            name: "Restored Test",
            progress: 0.4,
            state: .stoppedDownloading
        )
        try recordStore.upsert(snapshot, savePath: "/tmp")

        let viewModel = MainWindowViewModel(
            torrentListService: InMemoryTorrentListService(snapshots: []),
            torrentEngine: RecordingTorrentEngine(),
            downloadRecordStore: recordStore
        )

        viewModel.selectedTorrentID = id

        #expect(viewModel.torrents.first?.id == id)
        #expect(viewModel.canStartSelectedTorrent == false)
    }
}

private func makeSnapshot(
    id: String,
    name: String,
    progress: Double = 0,
    state: TorrentState = .downloading,
    sizeBytes: Int64 = 1_000,
    downloadRateBytesPerSecond: Int64 = 0,
    uploadRateBytesPerSecond: Int64 = 0,
    ratio: Double = 0,
    eta: TimeInterval? = 60,
    savePath: String? = nil
) -> TorrentSnapshot {
    TorrentSnapshot(
        id: TorrentID(rawValue: id),
        name: name,
        progress: progress,
        state: state,
        sizeBytes: sizeBytes,
        downloadRateBytesPerSecond: downloadRateBytesPerSecond,
        uploadRateBytesPerSecond: uploadRateBytesPerSecond,
        ratio: ratio,
        eta: eta,
        savePath: savePath,
        category: "",
        tags: [],
        trackers: []
    )
}

private actor RecordingNetworkDownloader: NetworkDownloading {
    enum Result: Sendable {
        case torrentFile(Data)
        case magnet(String)
    }

    private let result: Result
    private var recordedRequests: [NetworkDownloadRequest] = []

    init(result: Result) {
        self.result = result
    }

    func download(_ request: NetworkDownloadRequest) async throws -> NetworkDownloadResult {
        recordedRequests.append(request)

        switch result {
        case let .torrentFile(data):
            let destinationURL = request.destinationURL ?? FileManager.default.temporaryDirectory
                .appending(path: "QBTSwift-\(UUID().uuidString).torrent")
            try data.write(to: destinationURL, options: .atomic)
            return NetworkDownloadResult(data: nil, fileURL: destinationURL, finalURL: request.url, magnetURI: nil)
        case let .magnet(magnetURI):
            let finalURL = URL(string: magnetURI)!
            return NetworkDownloadResult(data: nil, fileURL: nil, finalURL: finalURL, magnetURI: magnetURI)
        }
    }

    func requests() -> [NetworkDownloadRequest] {
        recordedRequests
    }
}

private actor MutatingNetworkDownloader: NetworkDownloading {
    enum Result: Sendable {
        case torrentFile
        case magnet(String)
    }

    private let result: Result
    private let mutation: @MainActor @Sendable () -> Void
    private var recordedRequests: [NetworkDownloadRequest] = []

    init(result: Result, mutation: @escaping @MainActor @Sendable () -> Void) {
        self.result = result
        self.mutation = mutation
    }

    func download(_ request: NetworkDownloadRequest) async throws -> NetworkDownloadResult {
        recordedRequests.append(request)
        await mutation()

        switch result {
        case .torrentFile:
            let destinationURL = request.destinationURL ?? FileManager.default.temporaryDirectory
                .appending(path: "QBTSwift-\(UUID().uuidString).torrent")
            try Data("torrent-data".utf8).write(to: destinationURL, options: .atomic)
            return NetworkDownloadResult(data: nil, fileURL: destinationURL, finalURL: request.url, magnetURI: nil)
        case let .magnet(magnetURI):
            return NetworkDownloadResult(data: nil, fileURL: nil, finalURL: URL(string: magnetURI)!, magnetURI: magnetURI)
        }
    }

    func requests() -> [NetworkDownloadRequest] {
        recordedRequests
    }
}

@MainActor
private final class MainWindowViewModelBox {
    var viewModel: MainWindowViewModel?
}

private actor SlowNetworkDownloader: NetworkDownloading {
    func download(_ request: NetworkDownloadRequest) async throws -> NetworkDownloadResult {
        try await Task.sleep(nanoseconds: 60_000_000_000)
        return NetworkDownloadResult(data: Data(), fileURL: nil, finalURL: request.url, magnetURI: nil)
    }
}

private actor DelayedAddTorrentEngine: TorrentEngineServicing {
    enum Mode: Sendable {
        case magnet
        case torrentFile
    }

    private let mode: Mode
    private var enteredContinuation: CheckedContinuation<Void, Never>?
    private var releaseContinuation: CheckedContinuation<Void, Never>?
    private var hasEntered = false
    private var isReleased = false

    init(mode: Mode) {
        self.mode = mode
    }

    func addMagnet(_ request: AddMagnetRequest) async throws -> TorrentSnapshot {
        guard case .magnet = mode else {
            throw TorrentEngineError.unimplemented
        }

        await suspendUntilReleased()
        return TorrentSnapshot(
            id: TorrentID(rawValue: "btih:aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa"),
            name: "Slow Magnet",
            progress: 0,
            state: .downloadingMetadata,
            sizeBytes: 0,
            downloadRateBytesPerSecond: 0,
            uploadRateBytesPerSecond: 0,
            ratio: 0,
            eta: nil,
            savePath: request.saveDirectory.path,
            category: request.category,
            tags: request.tags,
            trackers: []
        )
    }

    func addTorrentFile(_ request: AddTorrentFileEngineRequest) async throws -> TorrentSnapshot {
        guard case .torrentFile = mode else {
            throw TorrentEngineError.unimplemented
        }

        await suspendUntilReleased()
        return TorrentSnapshot(
            id: TorrentID(rawValue: "btih:bbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbbb"),
            name: "Slow File",
            progress: 0,
            state: .downloadingMetadata,
            sizeBytes: 0,
            downloadRateBytesPerSecond: 0,
            uploadRateBytesPerSecond: 0,
            ratio: 0,
            eta: nil,
            savePath: request.saveDirectory.path,
            category: request.category,
            tags: request.tags,
            trackers: []
        )
    }

    func waitUntilEntered() async {
        if hasEntered {
            return
        }

        await withCheckedContinuation { continuation in
            enteredContinuation = continuation
        }
    }

    func release() {
        isReleased = true
        releaseContinuation?.resume()
        releaseContinuation = nil
    }

    private func suspendUntilReleased() async {
        hasEntered = true
        enteredContinuation?.resume()
        enteredContinuation = nil

        if isReleased {
            return
        }

        await withCheckedContinuation { continuation in
            releaseContinuation = continuation
        }
    }

    func startTorrent(id: TorrentID) async throws {}
    func stopTorrent(id: TorrentID) async throws {}
    func forceStartTorrent(id: TorrentID) async throws -> TorrentSnapshot { throw TorrentEngineError.unimplemented }
    func removeTorrent(id: TorrentID, deletingFiles: Bool) async throws {}
    func renameTorrent(id: TorrentID, to name: String) async throws -> TorrentSnapshot { throw TorrentEngineError.unimplemented }
    func setTorrentLocation(id: TorrentID, to directory: URL) async throws -> TorrentSnapshot { throw TorrentEngineError.unimplemented }
    func forceRecheckTorrent(id: TorrentID) async throws -> TorrentSnapshot { throw TorrentEngineError.unimplemented }
    func forceReannounceTorrent(id: TorrentID) async throws -> TorrentSnapshot { throw TorrentEngineError.unimplemented }
    func moveTorrentInQueue(id: TorrentID, move: TorrentQueueMove) async throws -> TorrentSnapshot { throw TorrentEngineError.unimplemented }
    func setTorrentLimits(id: TorrentID, limits: TorrentLimitsSnapshot) async throws -> TorrentSnapshot { throw TorrentEngineError.unimplemented }
    func setTorrentShareRules(id: TorrentID, shareRules: TorrentShareRuleSnapshot) async throws -> TorrentSnapshot { throw TorrentEngineError.unimplemented }
    func snapshot(for id: TorrentID) async throws -> TorrentSnapshot { throw TorrentEngineError.rejected(.missingTorrent(id)) }
    func snapshots() async -> [TorrentSnapshot] { [] }
    func refreshSnapshots() async throws -> [TorrentSnapshot] { [] }
    func events() async -> AsyncStream<TorrentEngineEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: TorrentEngineEvent.self)
        continuation.finish()
        return stream
    }
}

@MainActor
private func waitUntil(timeoutNanoseconds: UInt64, condition: @escaping @MainActor () -> Bool) async throws {
    let deadline = ContinuousClock.now + .nanoseconds(Int(timeoutNanoseconds))
    while ContinuousClock.now < deadline {
        if condition() {
            return
        }
        try await Task.sleep(nanoseconds: 10_000_000)
    }

    Issue.record("Timed out waiting for condition")
}

private actor RecordingTorrentEngine: TorrentEngineServicing {
    private var snapshotsByID: [TorrentID: TorrentSnapshot]
    private let addSnapshot: TorrentSnapshot?
    private let fileSnapshot: TorrentSnapshot?
    private let refreshedSnapshots: [TorrentSnapshot]
    private let startSnapshot: TorrentSnapshot?
    private let stopSnapshot: TorrentSnapshot?
    private var magnetRequests: [AddMagnetRequest] = []
    private var torrentFileRequests: [AddTorrentFileEngineRequest] = []

    init(
        initialSnapshots: [TorrentSnapshot] = [],
        addSnapshot: TorrentSnapshot? = nil,
        fileSnapshot: TorrentSnapshot? = nil,
        refreshedSnapshots: [TorrentSnapshot] = [],
        startSnapshot: TorrentSnapshot? = nil,
        stopSnapshot: TorrentSnapshot? = nil
    ) {
        snapshotsByID = Dictionary(uniqueKeysWithValues: initialSnapshots.map { ($0.id, $0) })
        self.addSnapshot = addSnapshot
        self.fileSnapshot = fileSnapshot
        self.refreshedSnapshots = refreshedSnapshots
        self.startSnapshot = startSnapshot
        self.stopSnapshot = stopSnapshot
    }

    func addMagnet(_ request: AddMagnetRequest) async throws -> TorrentSnapshot {
        magnetRequests.append(request)
        let snapshot = addSnapshot ?? TorrentSnapshot(
            id: TorrentID(rawValue: "btih:0123456789abcdef0123456789abcdef01234567"),
            name: request.displayName ?? "Magnet Download",
            progress: 0,
            state: .downloadingMetadata,
            sizeBytes: 0,
            downloadRateBytesPerSecond: 0,
            uploadRateBytesPerSecond: 0,
            ratio: 0,
            eta: nil,
            savePath: request.saveDirectory.path,
            category: request.category,
            tags: request.tags,
            trackers: []
        )
        snapshotsByID[snapshot.id] = snapshot
        return snapshot
    }

    func addTorrentFile(_ request: AddTorrentFileEngineRequest) async throws -> TorrentSnapshot {
        torrentFileRequests.append(request)
        let snapshot = fileSnapshot ?? TorrentSnapshot(
            id: TorrentID(rawValue: "file:\(request.fileURL.standardizedFileURL.path)"),
            name: request.displayName ?? request.fileURL.deletingPathExtension().lastPathComponent,
            progress: 0,
            state: .downloadingMetadata,
            sizeBytes: 0,
            downloadRateBytesPerSecond: 0,
            uploadRateBytesPerSecond: 0,
            ratio: 0,
            eta: nil,
            savePath: request.saveDirectory.path,
            category: request.category,
            tags: request.tags,
            trackers: []
        )
        snapshotsByID[snapshot.id] = snapshot
        return snapshot
    }

    func startTorrent(id: TorrentID) async throws {
        if let startSnapshot {
            snapshotsByID[id] = startSnapshot
        }
    }

    func stopTorrent(id: TorrentID) async throws {
        if let stopSnapshot {
            snapshotsByID[id] = stopSnapshot
        }
    }

    func forceStartTorrent(id: TorrentID) async throws -> TorrentSnapshot {
        throw TorrentEngineError.unimplemented
    }

    func removeTorrent(id: TorrentID, deletingFiles: Bool) async throws {
        snapshotsByID[id] = nil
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
        guard let snapshot = snapshotsByID[id] else {
            throw TorrentEngineError.rejected(.missingTorrent(id))
        }

        return snapshot
    }

    func snapshots() async -> [TorrentSnapshot] {
        Array(snapshotsByID.values)
    }

    func refreshSnapshots() async throws -> [TorrentSnapshot] {
        for snapshot in refreshedSnapshots {
            snapshotsByID[snapshot.id] = snapshot
        }

        return refreshedSnapshots
    }

    func events() async -> AsyncStream<TorrentEngineEvent> {
        let (stream, continuation) = AsyncStream.makeStream(of: TorrentEngineEvent.self)
        continuation.finish()
        return stream
    }

    func recordedMagnetRequests() -> [AddMagnetRequest] {
        magnetRequests
    }

    func recordedTorrentFileRequests() -> [AddTorrentFileEngineRequest] {
        torrentFileRequests
    }
}
