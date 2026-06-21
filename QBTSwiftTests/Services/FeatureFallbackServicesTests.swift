import Foundation
import Testing
@testable import QBTSwift

struct FeatureFallbackServicesTests {
    @Test func networkDownloadReturnsDataWritesFilesAndRejectsOversizedResponses() async throws {
        let payload = Data("torrent-data".utf8)
        let service = NetworkDownloadService { request in
            (
                payload,
                URLResponse(
                    url: request.url ?? URL(string: "https://example.invalid")!,
                    mimeType: "application/x-bittorrent",
                    expectedContentLength: payload.count,
                    textEncodingName: nil
                )
            )
        }

        let result = try await service.download(NetworkDownloadRequest(url: URL(string: "https://example.invalid/file.torrent")!))
        #expect(result.data == payload)
        #expect(result.magnetURI == nil)

        await #expect(throws: NetworkDownloadError.byteLimitExceeded(limit: 2, actual: payload.count)) {
            _ = try await service.download(
                NetworkDownloadRequest(
                    url: URL(string: "https://example.invalid/file.torrent")!,
                    byteLimit: 2
                )
            )
        }

        let destination = FileManager.default.temporaryDirectory.appending(path: "QBTSwiftNetworkDownload.torrent")
        defer { try? FileManager.default.removeItem(at: destination) }
        let fileResult = try await service.download(
            NetworkDownloadRequest(
                url: URL(string: "https://example.invalid/file.torrent")!,
                destinationURL: destination
            )
        )

        #expect(fileResult.fileURL == destination)
        #expect(try Data(contentsOf: destination) == payload)
    }

    @Test func watchedFolderScanRecursesAndKeepsPerFolderAddOptions() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let firstWatchedFolder = directory.appending(path: "First", directoryHint: .isDirectory)
        let nestedFolder = firstWatchedFolder.appending(path: "Nested", directoryHint: .isDirectory)
        let secondWatchedFolder = directory.appending(path: "Second", directoryHint: .isDirectory)
        let firstSaveDirectory = directory.appending(path: "FirstDownloads", directoryHint: .isDirectory)
        let secondSaveDirectory = directory.appending(path: "SecondDownloads", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: nestedFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: secondWatchedFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: firstSaveDirectory, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: secondSaveDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let rootTorrentFile = firstWatchedFolder.appending(path: "root.torrent")
        let nestedTorrentFile = nestedFolder.appending(path: "nested.TORRENT")
        let hiddenTorrentFile = firstWatchedFolder.appending(path: ".hidden.torrent")
        let ignoredFile = nestedFolder.appending(path: "notes.txt")
        let secondTorrentFile = secondWatchedFolder.appending(path: "second.torrent")
        try Data("root".utf8).write(to: rootTorrentFile)
        try Data("nested".utf8).write(to: nestedTorrentFile)
        try Data("hidden".utf8).write(to: hiddenTorrentFile)
        try Data("text".utf8).write(to: ignoredFile)
        try Data("second".utf8).write(to: secondTorrentFile)

        let service = WatchedTorrentFolderService()
        let firstRule = WatchedFolderRule(
            folderURL: firstWatchedFolder,
            isRecursive: true,
            addOptions: WatchedTorrentAddOptions(
                saveDirectory: firstSaveDirectory,
                category: "RSS",
                tags: ["auto", "first"],
                startImmediately: false
            )
        )
        let secondRule = WatchedFolderRule(
            folderURL: secondWatchedFolder,
            isRecursive: true,
            addOptions: WatchedTorrentAddOptions(
                saveDirectory: secondSaveDirectory,
                category: "Manual",
                tags: ["second"],
                startImmediately: true
            )
        )

        let firstScan = try await service.scan(firstRule)
        let secondScan = try await service.scan(secondRule)
        let directOnlyScan = try await service.scan(
            WatchedFolderRule(folderURL: firstWatchedFolder, saveDirectory: firstSaveDirectory)
        )
        let disabledScan = try await service.scan(
            WatchedFolderRule(folderURL: firstWatchedFolder, saveDirectory: firstSaveDirectory, isEnabled: false, isRecursive: true)
        )
        let secondCandidate = try #require(secondScan.first)

        #expect(Set(firstScan.map { $0.fileURL.standardizedFileURL.path }) == Set([rootTorrentFile.standardizedFileURL.path, nestedTorrentFile.standardizedFileURL.path]))
        #expect(directOnlyScan.map(\.fileURL) == [rootTorrentFile])
        #expect(disabledScan.isEmpty)
        #expect(firstScan.allSatisfy { $0.request.saveDirectory == firstSaveDirectory })
        #expect(firstScan.allSatisfy { $0.request.category == "RSS" })
        #expect(firstScan.allSatisfy { $0.request.tags == ["auto", "first"] })
        #expect(firstScan.allSatisfy { $0.request.startImmediately == false })
        #expect(secondScan.map(\.fileURL) == [secondTorrentFile])
        #expect(secondCandidate.request.saveDirectory == secondSaveDirectory)
        #expect(secondCandidate.request.category == "Manual")
        #expect(secondCandidate.request.tags == ["second"])
        #expect(secondCandidate.request.startImmediately)
    }

    @Test func watchedFolderDuplicateGuardChangesStateOnlyAfterReservationOrSuccessfulImport() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let watchedFolder = directory.appending(path: "Watch", directoryHint: .isDirectory)
        let saveDirectory = directory.appending(path: "Downloads", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: watchedFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: saveDirectory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }

        let torrentFile = watchedFolder.appending(path: "one.torrent")
        try Data("torrent".utf8).write(to: torrentFile)

        let service = WatchedTorrentFolderService()
        let rule = WatchedFolderRule(
            folderURL: watchedFolder,
            saveDirectory: saveDirectory,
            category: "RSS",
            tags: ["auto"],
            startImmediately: false
        )

        let firstScan = try await service.scan(rule)
        let candidate = try #require(firstScan.first)
        let scanBeforeReservation = try await service.scan(rule)

        #expect(firstScan.map(\.fileURL) == [torrentFile])
        #expect(scanBeforeReservation.map(\.fileURL) == [torrentFile])
        #expect(await service.reserveForImport(candidate))
        #expect(await service.reserveForImport(candidate) == false)
        #expect(try await service.scan(rule).isEmpty)

        await service.markImportFailed(candidate)
        #expect(try await service.scan(rule).map(\.fileURL) == [torrentFile])

        await #expect(throws: FileWatchingTestError.addFailed) {
            try await service.importNewTorrents(from: rule) { _ in
                throw FileWatchingTestError.addFailed
            }
        }
        #expect(try await service.scan(rule).map(\.fileURL) == [torrentFile])

        let recorder = WatchedTorrentAddRecorder()
        let imported = try await service.importNewTorrents(from: rule) { request in
            await recorder.record(request)
        }
        let recordedRequests = await recorder.recordedRequests()

        #expect(imported.map(\.fileURL) == [torrentFile])
        #expect(recordedRequests.map(\.fileURL) == [torrentFile])
        #expect(recordedRequests.first?.category == "RSS")
        #expect(recordedRequests.first?.tags == ["auto"])
        #expect(recordedRequests.first?.startImmediately == false)
        #expect(try await service.scan(rule).isEmpty)
    }

    @Test func watchedFolderValidationRejectsInvalidPathsAndDuplicateRules() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let watchedFolder = directory.appending(path: "Watch", directoryHint: .isDirectory)
        let saveDirectory = directory.appending(path: "Downloads", directoryHint: .isDirectory)
        let saveFile = directory.appending(path: "not-a-directory")
        try FileManager.default.createDirectory(at: watchedFolder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: saveDirectory, withIntermediateDirectories: true)
        let nestedWatchedFolder = watchedFolder.appending(path: "NestedWatch", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: nestedWatchedFolder, withIntermediateDirectories: true)
        try Data("file".utf8).write(to: saveFile)
        defer { try? FileManager.default.removeItem(at: directory) }

        let service = WatchedTorrentFolderService()
        let validRule = WatchedFolderRule(folderURL: watchedFolder, saveDirectory: saveDirectory)
        try await service.validate(validRule)

        let missingFolder = directory.appending(path: "Missing", directoryHint: .isDirectory)
        await #expect(throws: WatchedFolderRuleValidationError.watchedFolderMissing(missingFolder)) {
            try await service.scan(WatchedFolderRule(folderURL: missingFolder, saveDirectory: saveDirectory))
        }
        await #expect(throws: WatchedFolderRuleValidationError.saveDirectoryIsNotDirectory(saveFile)) {
            try await service.validate(WatchedFolderRule(folderURL: watchedFolder, saveDirectory: saveFile))
        }
        await #expect(throws: WatchedFolderRuleValidationError.duplicateWatchedFolder(watchedFolder)) {
            try await service.validate([validRule, validRule])
        }
        await #expect(throws: WatchedFolderRuleValidationError.overlappingWatchedFolder(watchedFolder, nestedWatchedFolder)) {
            try await service.validate([
                validRule,
                WatchedFolderRule(folderURL: nestedWatchedFolder, saveDirectory: saveDirectory)
            ])
        }

        let disabledMissingRule = WatchedFolderRule(
            folderURL: missingFolder,
            saveDirectory: saveDirectory,
            isEnabled: false
        )
        try await service.validate([validRule, disabledMissingRule])
    }

    @Test func watchedFolderRuleDecodingNormalizesTags() throws {
        let ruleID = UUID()
        let payload = """
        {
          "id": "\(ruleID.uuidString)",
          "folderURL": "file:///tmp/Watch",
          "isEnabled": true,
          "isRecursive": false,
          "addOptions": {
            "saveDirectory": "file:///tmp/Downloads",
            "category": "Auto",
            "tags": [" rss ", " ", "auto"],
            "startImmediately": true
          }
        }
        """

        let rule = try JSONDecoder().decode(WatchedFolderRule.self, from: Data(payload.utf8))

        #expect(rule.tags == ["auto", "rss"])
    }

    @Test func torrentCreatorWritesBencodedSingleFileMetainfo() throws {
        let source = FileManager.default.temporaryDirectory.appending(path: "QBTSwiftCreatorSource.txt")
        let output = FileManager.default.temporaryDirectory.appending(path: "QBTSwiftCreatorSource.torrent")
        try Data("abcdef".utf8).write(to: source)
        defer {
            try? FileManager.default.removeItem(at: source)
            try? FileManager.default.removeItem(at: output)
        }

        let created = try TorrentCreatorService().create(
            TorrentCreatorRequest(
                sourceFiles: [source],
                announceURLs: [URL(string: "https://tracker.example/announce")!],
                webSeedURLs: [URL(string: "https://seed.example/file")!],
                pieceSize: 4,
                isPrivate: true,
                outputURL: output
            )
        )

        let text = String(decoding: created.bencodedData, as: UTF8.self)
        #expect(created.name == source.lastPathComponent)
        #expect(created.totalSizeBytes == 6)
        #expect(created.pieceCount == 2)
        #expect(text.contains("announce"))
        #expect(FileManager.default.fileExists(atPath: output.path))
    }

    @Test func torrentCreatorPreservesNestedMultiFilePaths() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
        let album = root.appending(path: "Album", directoryHint: .isDirectory)
        let discOne = album.appending(path: "Disc1", directoryHint: .isDirectory)
        let discTwo = album.appending(path: "Disc2", directoryHint: .isDirectory)
        let firstTrack = discOne.appending(path: "one.bin")
        let secondTrack = discTwo.appending(path: "one.bin")
        try FileManager.default.createDirectory(at: discOne, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: discTwo, withIntermediateDirectories: true)
        try Data("1111".utf8).write(to: firstTrack)
        try Data("2222".utf8).write(to: secondTrack)
        defer { try? FileManager.default.removeItem(at: root) }

        let created = try TorrentCreatorService().create(
            TorrentCreatorRequest(
                sourceFiles: [secondTrack, firstTrack],
                announceURLs: [URL(string: "https://tracker.example/announce")!],
                webSeedURLs: [],
                pieceSize: 4,
                isPrivate: false,
                outputURL: nil
            )
        )
        let text = String(decoding: created.bencodedData, as: UTF8.self)

        #expect(created.name == "Album")
        #expect(created.totalSizeBytes == 8)
        #expect(created.pieceCount == 2)
        #expect(text.contains("4:pathl5:Disc17:one.binee"))
        #expect(text.contains("4:pathl5:Disc27:one.binee"))
    }

    @Test func advancedSessionSettingsDiffReportsRuntimeChanges() {
        var updatedSessionSettings = TorrentSessionSettings.defaults
        updatedSessionSettings.connection.maximumConnections = 100
        updatedSessionSettings.bitTorrent.isDHTEnabled = false
        updatedSessionSettings.bitTorrent.isLSDEnabled = false
        let diff = TorrentSessionSettingsDiff().changes(from: .defaults, to: updatedSessionSettings)
        #expect(diff.maximumConnectionsChanged)
        #expect(diff.dhtChanged)
        #expect(diff.localDiscoveryChanged)
    }
}

private enum FileWatchingTestError: Error, Equatable {
    case addFailed
}

private actor WatchedTorrentAddRecorder {
    private var requests: [AddTorrentFileEngineRequest] = []

    func record(_ request: AddTorrentFileEngineRequest) {
        requests.append(request)
    }

    func recordedRequests() -> [AddTorrentFileEngineRequest] {
        requests
    }
}
