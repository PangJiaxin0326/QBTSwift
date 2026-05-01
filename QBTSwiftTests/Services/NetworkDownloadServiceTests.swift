import CFNetwork
import Foundation
import Testing
@testable import QBTSwift

struct NetworkDownloadServiceTests {
    @Test func dataSuccessReturnsResponseBytes() async throws {
        let payload = Data("torrent-data".utf8)
        let transport = ScriptedNetworkHTTPTransport(steps: [
            .response(chunks: [payload])
        ])
        let service = NetworkDownloadService(transport: transport)

        let result = try await service.download(NetworkDownloadRequest(url: URL(string: "https://example.invalid/file.torrent")!))

        #expect(result.data == payload)
        #expect(result.fileURL == nil)
        #expect(result.finalURL == URL(string: "https://example.invalid/file.torrent")!)
        #expect(result.magnetURI == nil)
    }

    @Test func destinationFileWriteStoresBytesAndReturnsFileURL() async throws {
        let payload = Data("torrent-data".utf8)
        let destination = FileManager.default.temporaryDirectory
            .appending(path: "QBTSwift-\(UUID().uuidString).torrent")
        defer { try? FileManager.default.removeItem(at: destination) }

        let transport = ScriptedNetworkHTTPTransport(steps: [
            .response(chunks: [payload])
        ])
        let service = NetworkDownloadService(transport: transport)

        let result = try await service.download(
            NetworkDownloadRequest(
                url: URL(string: "https://example.invalid/file.torrent")!,
                destinationURL: destination
            )
        )

        #expect(result.data == nil)
        #expect(result.fileURL == destination)
        #expect(try Data(contentsOf: destination) == payload)
    }

    @Test func directMagnetReturnsPassthroughWithoutTransport() async throws {
        let magnet = URL(string: "magnet:?xt=urn:btih:0123456789abcdef0123456789abcdef01234567")!
        let transport = ScriptedNetworkHTTPTransport(steps: [])
        let service = NetworkDownloadService(transport: transport)

        let result = try await service.download(NetworkDownloadRequest(url: magnet))

        #expect(result.data == nil)
        #expect(result.finalURL == magnet)
        #expect(result.magnetURI == magnet.absoluteString)
        #expect(await transport.requestedURLs().isEmpty)
    }

    @Test func httpRedirectFollowsLocation() async throws {
        let firstURL = URL(string: "https://example.invalid/start")!
        let finalURL = URL(string: "https://cdn.example.invalid/file.torrent")!
        let payload = Data("redirected".utf8)
        let transport = ScriptedNetworkHTTPTransport(steps: [
            .redirect(location: finalURL.absoluteString),
            .response(chunks: [payload], url: finalURL)
        ])
        let service = NetworkDownloadService(transport: transport)

        let result = try await service.download(NetworkDownloadRequest(url: firstURL))

        #expect(result.data == payload)
        #expect(result.finalURL == finalURL)
        #expect(await transport.requestedURLs() == [firstURL, finalURL])
    }

    @Test func relativeRedirectResolvesAgainstResponseURL() async throws {
        let firstURL = URL(string: "https://example.invalid/download/start")!
        let finalURL = URL(string: "https://example.invalid/files/file.torrent")!
        let transport = ScriptedNetworkHTTPTransport(steps: [
            .redirect(location: "../files/file.torrent"),
            .response(chunks: [Data("relative".utf8)], url: finalURL)
        ])
        let service = NetworkDownloadService(transport: transport)

        let result = try await service.download(NetworkDownloadRequest(url: firstURL))

        #expect(result.finalURL == finalURL)
        #expect(await transport.requestedURLs() == [firstURL, finalURL])
    }

    @Test func networkRedirectToFileURLIsRejected() async throws {
        let startURL = URL(string: "https://example.invalid/download")!
        let localFileURL = FileManager.default.temporaryDirectory
            .appending(path: "QBTSwift-\(UUID().uuidString).torrent")
        try Data("local-torrent".utf8).write(to: localFileURL)
        defer { try? FileManager.default.removeItem(at: localFileURL) }

        let transport = ScriptedNetworkHTTPTransport(steps: [
            .redirect(location: localFileURL.absoluteString)
        ])
        let service = NetworkDownloadService(transport: transport)

        await #expect(throws: NetworkDownloadError.unsupportedScheme("file")) {
            _ = try await service.download(NetworkDownloadRequest(url: startURL))
        }

        #expect(await transport.requestedURLs() == [startURL])
    }

    @Test func ftpRedirectToFileURLIsRejected() async throws {
        let startURL = URL(string: "ftp://example.invalid/download")!
        let localFileURL = FileManager.default.temporaryDirectory
            .appending(path: "QBTSwift-\(UUID().uuidString).torrent")
        try Data("local-torrent".utf8).write(to: localFileURL)
        defer { try? FileManager.default.removeItem(at: localFileURL) }

        let transport = ScriptedNetworkHTTPTransport(steps: [
            .redirect(location: localFileURL.absoluteString)
        ])
        let service = NetworkDownloadService(transport: transport)

        await #expect(throws: NetworkDownloadError.unsupportedScheme("file")) {
            _ = try await service.download(NetworkDownloadRequest(url: startURL))
        }

        #expect(await transport.requestedURLs() == [startURL])
    }

    @Test func networkResponseWithFileFinalURLIsRejected() async throws {
        let startURL = URL(string: "https://example.invalid/download")!
        let localFileURL = FileManager.default.temporaryDirectory
            .appending(path: "QBTSwift-\(UUID().uuidString).torrent")
        try Data("local-torrent".utf8).write(to: localFileURL)
        defer { try? FileManager.default.removeItem(at: localFileURL) }

        let transport = ScriptedNetworkHTTPTransport(steps: [
            .response(chunks: [Data("unexpected".utf8)], url: localFileURL)
        ])
        let service = NetworkDownloadService(transport: transport)

        await #expect(throws: NetworkDownloadError.unsupportedScheme("file")) {
            _ = try await service.download(NetworkDownloadRequest(url: startURL))
        }

        #expect(await transport.requestedURLs() == [startURL])
    }

    @Test func magnetRedirectCanBeAllowedOrDisallowed() async throws {
        let startURL = URL(string: "https://example.invalid/magnet")!
        let magnet = "magnet:?xt=urn:btih:feedfacefeedfacefeedfacefeedfacefeedface"
        let allowedService = NetworkDownloadService(
            transport: ScriptedNetworkHTTPTransport(steps: [
                .redirect(location: magnet)
            ])
        )

        let result = try await allowedService.download(NetworkDownloadRequest(url: startURL))
        #expect(result.magnetURI == magnet)
        #expect(result.finalURL.absoluteString == magnet)

        let disallowedService = NetworkDownloadService(
            transport: ScriptedNetworkHTTPTransport(steps: [
                .redirect(location: magnet)
            ])
        )

        await #expect(throws: NetworkDownloadError.magnetRedirectDisallowed(magnet)) {
            _ = try await disallowedService.download(
                NetworkDownloadRequest(
                    url: startURL,
                    allowsMagnetRedirects: false
                )
            )
        }
    }

    @Test func redirectLimitFailureStopsFollowingLocations() async throws {
        let startURL = URL(string: "https://example.invalid/one")!
        let secondURL = URL(string: "https://example.invalid/two")!
        let thirdURL = URL(string: "https://example.invalid/three")!
        let transport = ScriptedNetworkHTTPTransport(steps: [
            .redirect(location: secondURL.absoluteString),
            .redirect(location: thirdURL.absoluteString)
        ])
        let service = NetworkDownloadService(transport: transport)

        await #expect(throws: NetworkDownloadError.redirectLimitExceeded(limit: 1)) {
            _ = try await service.download(
                NetworkDownloadRequest(
                    url: startURL,
                    maximumRedirects: 1
                )
            )
        }

        #expect(await transport.requestedURLs() == [startURL, secondURL])
    }

    @Test func unsupportedSchemeThrowsBeforeTransport() async {
        let transport = ScriptedNetworkHTTPTransport(steps: [])
        let service = NetworkDownloadService(transport: transport)

        await #expect(throws: NetworkDownloadError.unsupportedScheme("gopher")) {
            _ = try await service.download(NetworkDownloadRequest(url: URL(string: "gopher://example.invalid/file")!))
        }

        #expect(await transport.requestedURLs().isEmpty)
    }

    @Test func byteLimitExceededIsThrownBeforeTransportAcceptsOversizedChunk() async throws {
        let transport = LimitAwareNetworkHTTPTransport(chunks: [
            Data("ab".utf8),
            Data("cde".utf8)
        ])
        let service = NetworkDownloadService(transport: transport)

        await #expect(throws: NetworkDownloadError.byteLimitExceeded(limit: 4, actual: 5)) {
            _ = try await service.download(
                NetworkDownloadRequest(
                    url: URL(string: "https://example.invalid/file.torrent")!,
                    byteLimit: 4
                )
            )
        }

        #expect(await transport.observedByteLimit() == 4)
        #expect(await transport.acceptedByteCount() == 2)
    }

    @Test func fileURLDownloadEnforcesByteLimitWhileReading() async throws {
        let fileURL = FileManager.default.temporaryDirectory
            .appending(path: "QBTSwift-\(UUID().uuidString).torrent")
        try Data("torrent-data".utf8).write(to: fileURL)
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let service = NetworkDownloadService()

        await #expect(throws: NetworkDownloadError.byteLimitExceeded(limit: 4, actual: 12)) {
            _ = try await service.download(
                NetworkDownloadRequest(
                    url: fileURL,
                    byteLimit: 4
                )
            )
        }
    }

    @Test func directFileURLDownloadReturnsData() async throws {
        let fileURL = FileManager.default.temporaryDirectory
            .appending(path: "QBTSwift-\(UUID().uuidString).torrent")
        let payload = Data("torrent-data".utf8)
        try payload.write(to: fileURL)
        defer { try? FileManager.default.removeItem(at: fileURL) }

        let service = NetworkDownloadService()

        let result = try await service.download(NetworkDownloadRequest(url: fileURL, byteLimit: 32))

        #expect(result.data == payload)
        #expect(result.finalURL == fileURL)
        #expect(result.fileURL == nil)
    }

    @Test func cancellationPropagates() async {
        let service = NetworkDownloadService(transport: SlowNetworkHTTPTransport())
        let task = Task {
            try await service.download(NetworkDownloadRequest(url: URL(string: "https://example.invalid/slow")!))
        }

        task.cancel()

        await #expect(throws: CancellationError.self) {
            _ = try await task.value
        }
    }

    @Test func userAgentAndCustomHeadersArePropagated() async throws {
        let transport = ScriptedNetworkHTTPTransport(steps: [
            .response(chunks: [Data("headers".utf8)])
        ])
        let service = NetworkDownloadService(transport: transport)

        _ = try await service.download(
            NetworkDownloadRequest(
                url: URL(string: "https://example.invalid/file.torrent")!,
                userAgent: "QBTSwiftTests/1",
                headers: [
                    "Accept": "application/x-bittorrent",
                    "X-Test": "network"
                ]
            )
        )

        let request = try #require(await transport.requests().first)
        #expect(request.value(forHTTPHeaderField: "User-Agent") == "QBTSwiftTests/1")
        #expect(request.value(forHTTPHeaderField: "Accept") == "application/x-bittorrent")
        #expect(request.value(forHTTPHeaderField: "X-Test") == "network")
        #expect(request.value(forHTTPHeaderField: "Referer") == "https://example.invalid/file.torrent")
    }

    @Test func proxyConfigurationBuildsDictionaryAndURLSessionConfiguration() throws {
        let httpProxy = NetworkProxyConfiguration.http(
            host: "127.0.0.1",
            port: 8080,
            username: "user",
            password: "secret"
        )
        let httpDictionary = httpProxy.urlSessionProxyDictionary

        #expect(httpDictionary[kCFNetworkProxiesHTTPEnable as String] as? Bool == true)
        #expect(httpDictionary[kCFNetworkProxiesHTTPProxy as String] as? String == "127.0.0.1")
        #expect(httpDictionary[kCFNetworkProxiesHTTPPort as String] as? Int == 8080)
        #expect(httpDictionary[kCFNetworkProxiesHTTPSEnable as String] as? Bool == true)
        #expect(httpDictionary[kCFProxyUsernameKey as String] as? String == "user")
        #expect(httpDictionary[kCFProxyPasswordKey as String] as? String == "secret")

        let socksProxy = NetworkProxyConfiguration.socks5(host: "localhost", port: 9050)
        let configuration = NetworkProxyConfiguration.makeURLSessionConfiguration(
            proxyConfiguration: socksProxy,
            timeout: 12,
            additionalHeaders: ["X-Test": "proxy"]
        )
        let socksDictionary = try #require(configuration.connectionProxyDictionary)

        #expect(socksDictionary[kCFNetworkProxiesSOCKSEnable as String] as? Bool == true)
        #expect(socksDictionary[kCFNetworkProxiesSOCKSProxy as String] as? String == "localhost")
        #expect(socksDictionary[kCFNetworkProxiesSOCKSPort as String] as? Int == 9050)
        #expect(configuration.timeoutIntervalForRequest == 12)
        #expect(configuration.timeoutIntervalForResource == 12)
        #expect(configuration.httpAdditionalHeaders?["X-Test"] as? String == "proxy")
        #expect(configuration.httpCookieStorage === HTTPCookieStorage.shared)
    }

    @Test func networkPreferencesMapProxyByUsageProfile() throws {
        var preferences = NetworkPreferences.defaults
        preferences.proxyKind = .socks5
        preferences.proxyHost = " proxy.local "
        preferences.proxyPort = 9_050
        preferences.useProxyForGeneralRequests = true
        preferences.useProxyForRSS = false
        preferences.useProxyForBitTorrent = true

        let generalProxy = try #require(preferences.proxyConfiguration(for: .generalRequests))
        #expect(generalProxy == .socks5(host: "proxy.local", port: 9_050))
        #expect(preferences.proxyConfiguration(for: .rss) == nil)
        #expect(preferences.proxyConfiguration(for: .bitTorrent) == .socks5(host: "proxy.local", port: 9_050))

        preferences.proxyKind = .none
        #expect(preferences.proxyConfiguration(for: .generalRequests) == nil)
    }
}

private actor ScriptedNetworkHTTPTransport: NetworkHTTPTransport {
    enum Step: Sendable {
        case response(chunks: [Data], url: URL? = nil)
        case redirect(location: String, responseURL: URL? = nil)
    }

    private var steps: [Step]
    private var recordedRequests: [URLRequest] = []

    init(steps: [Step]) {
        self.steps = steps
    }

    func load(_ request: URLRequest, byteLimit: Int?) async throws -> NetworkHTTPTransportResult {
        recordedRequests.append(request)
        let step = steps.removeFirst()

        switch step {
        case let .response(chunks, url):
            return .response(NetworkHTTPResponse(chunks: chunks, url: url ?? request.url!))
        case let .redirect(location, responseURL):
            return .redirect(NetworkHTTPRedirect(location: location, responseURL: responseURL ?? request.url!))
        }
    }

    func requests() -> [URLRequest] {
        recordedRequests
    }

    func requestedURLs() -> [URL] {
        recordedRequests.compactMap(\.url)
    }
}

private actor LimitAwareNetworkHTTPTransport: NetworkHTTPTransport {
    private let chunks: [Data]
    private var byteLimit: Int?
    private var acceptedBytes = 0

    init(chunks: [Data]) {
        self.chunks = chunks
    }

    func load(_ request: URLRequest, byteLimit: Int?) async throws -> NetworkHTTPTransportResult {
        self.byteLimit = byteLimit
        var accepted: [Data] = []

        for chunk in chunks {
            let nextCount = acceptedBytes + chunk.count
            if let byteLimit, nextCount > byteLimit {
                throw NetworkDownloadError.byteLimitExceeded(limit: byteLimit, actual: nextCount)
            }

            acceptedBytes = nextCount
            accepted.append(chunk)
        }

        return .response(NetworkHTTPResponse(chunks: accepted, url: request.url!))
    }

    func observedByteLimit() -> Int? {
        byteLimit
    }

    func acceptedByteCount() -> Int {
        acceptedBytes
    }
}

private struct SlowNetworkHTTPTransport: NetworkHTTPTransport {
    func load(_ request: URLRequest, byteLimit: Int?) async throws -> NetworkHTTPTransportResult {
        try await Task.sleep(nanoseconds: 60_000_000_000)
        return .response(NetworkHTTPResponse(chunks: [Data()], url: request.url!))
    }
}
