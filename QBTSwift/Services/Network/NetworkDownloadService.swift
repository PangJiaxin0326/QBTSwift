import CFNetwork
import Foundation

protocol NetworkDownloading: Sendable {
    func download(_ request: NetworkDownloadRequest) async throws -> NetworkDownloadResult
}

struct NetworkDownloadRequest: Equatable, Sendable {
    static let defaultMaximumRedirects = 20

    var url: URL
    var byteLimit: Int?
    var destinationURL: URL?
    var allowsMagnetRedirects: Bool
    var userAgent: String
    var headers: [String: String]
    var timeout: TimeInterval?
    var maximumRedirects: Int
    var proxyConfiguration: NetworkProxyConfiguration?

    init(
        url: URL,
        byteLimit: Int? = nil,
        destinationURL: URL? = nil,
        allowsMagnetRedirects: Bool = true,
        userAgent: String = "QBTSwift",
        headers: [String: String] = [:],
        timeout: TimeInterval? = nil,
        maximumRedirects: Int = NetworkDownloadRequest.defaultMaximumRedirects,
        proxyConfiguration: NetworkProxyConfiguration? = nil
    ) {
        self.url = url
        self.byteLimit = byteLimit
        self.destinationURL = destinationURL
        self.allowsMagnetRedirects = allowsMagnetRedirects
        self.userAgent = userAgent
        self.headers = headers
        self.timeout = timeout
        self.maximumRedirects = maximumRedirects
        self.proxyConfiguration = proxyConfiguration
    }
}

struct NetworkDownloadResult: Equatable, Sendable {
    var data: Data?
    var fileURL: URL?
    var finalURL: URL
    var magnetURI: String?
}

enum NetworkDownloadError: Error, Equatable, Sendable {
    case unsupportedScheme(String?)
    case byteLimitExceeded(limit: Int, actual: Int)
    case magnetRedirectDisallowed(String)
    case redirectLimitExceeded(limit: Int)
    case invalidRedirect(URL)
    case httpStatusCode(Int)
}

extension NetworkDownloadError: LocalizedError {
    var errorDescription: String? {
        switch self {
        case let .unsupportedScheme(scheme):
            if let scheme {
                "Unsupported URL scheme: \(scheme)."
            } else {
                "Unsupported URL scheme."
            }
        case let .byteLimitExceeded(limit, actual):
            "The download size (\(actual) bytes) exceeds the limit (\(limit) bytes)."
        case .magnetRedirectDisallowed:
            "The URL redirected to a magnet link, but magnet redirects are disabled."
        case let .redirectLimitExceeded(limit):
            "The URL exceeded the redirect limit of \(limit)."
        case .invalidRedirect:
            "The URL returned an invalid redirect."
        case let .httpStatusCode(statusCode):
            "The server returned HTTP \(statusCode)."
        }
    }
}

struct NetworkProxyConfiguration: Equatable, Sendable {
    enum Kind: String, Equatable, Sendable {
        case http
        case socks5
    }

    var kind: Kind
    var host: String
    var port: Int
    var username: String?
    var password: String?

    init(kind: Kind, host: String, port: Int, username: String? = nil, password: String? = nil) {
        self.kind = kind
        self.host = host
        self.port = port
        self.username = username
        self.password = password
    }

    static func http(host: String, port: Int, username: String? = nil, password: String? = nil) -> NetworkProxyConfiguration {
        NetworkProxyConfiguration(kind: .http, host: host, port: port, username: username, password: password)
    }

    static func socks5(host: String, port: Int, username: String? = nil, password: String? = nil) -> NetworkProxyConfiguration {
        NetworkProxyConfiguration(kind: .socks5, host: host, port: port, username: username, password: password)
    }

    var urlSessionProxyDictionary: [AnyHashable: Any] {
        var dictionary: [AnyHashable: Any]
        switch kind {
        case .http:
            dictionary = [
                kCFNetworkProxiesHTTPEnable as String: true,
                kCFNetworkProxiesHTTPProxy as String: host,
                kCFNetworkProxiesHTTPPort as String: port
            ]
            #if os(macOS)
            // The HTTPS proxy dictionary keys are macOS-only; on iOS only the
            // HTTP proxy keys are available through CFNetwork.
            dictionary[kCFNetworkProxiesHTTPSEnable as String] = true
            dictionary[kCFNetworkProxiesHTTPSProxy as String] = host
            dictionary[kCFNetworkProxiesHTTPSPort as String] = port
            #endif
        case .socks5:
            #if os(macOS)
            dictionary = [
                kCFNetworkProxiesSOCKSEnable as String: true,
                kCFNetworkProxiesSOCKSProxy as String: host,
                kCFNetworkProxiesSOCKSPort as String: port
            ]
            #else
            // SOCKS proxying via CFNetwork is unavailable on iOS.
            dictionary = [:]
            #endif
        }

        if let username, username.isEmpty == false {
            dictionary[kCFProxyUsernameKey as String] = username
        }
        if let password, password.isEmpty == false {
            dictionary[kCFProxyPasswordKey as String] = password
        }

        return dictionary
    }

    static func makeURLSessionConfiguration(
        proxyConfiguration: NetworkProxyConfiguration?,
        timeout: TimeInterval?,
        additionalHeaders: [String: String] = [:]
    ) -> URLSessionConfiguration {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieAcceptPolicy = .always
        configuration.httpShouldSetCookies = true
        configuration.httpCookieStorage = .shared
        configuration.requestCachePolicy = .reloadIgnoringLocalCacheData
        configuration.connectionProxyDictionary = proxyConfiguration?.urlSessionProxyDictionary
        configuration.httpAdditionalHeaders = additionalHeaders
        if let timeout {
            configuration.timeoutIntervalForRequest = timeout
            configuration.timeoutIntervalForResource = timeout
        }

        return configuration
    }
}

protocol NetworkURLSessionProviding: Sendable {
    func makeSession(proxyConfiguration: NetworkProxyConfiguration?, timeout: TimeInterval?) -> URLSession
}

struct ProxyApplyingURLSessionFactory: NetworkURLSessionProviding {
    init() {}

    func makeSession(proxyConfiguration: NetworkProxyConfiguration?, timeout: TimeInterval?) -> URLSession {
        let configuration = NetworkProxyConfiguration.makeURLSessionConfiguration(
            proxyConfiguration: proxyConfiguration,
            timeout: timeout
        )
        return URLSession(configuration: configuration)
    }
}

protocol NetworkHTTPTransport: Sendable {
    func load(_ request: URLRequest, byteLimit: Int?) async throws -> NetworkHTTPTransportResult
}

protocol ProxyAwareNetworkHTTPTransport: NetworkHTTPTransport {
    func load(
        _ request: URLRequest,
        byteLimit: Int?,
        proxyConfiguration: NetworkProxyConfiguration?,
        timeout: TimeInterval?
    ) async throws -> NetworkHTTPTransportResult
}

struct NetworkHTTPResponse: Equatable, Sendable {
    var chunks: [Data]
    var url: URL
    var statusCode: Int?

    init(chunks: [Data], url: URL, statusCode: Int? = nil) {
        self.chunks = chunks
        self.url = url
        self.statusCode = statusCode
    }

    var data: Data {
        chunks.reduce(into: Data()) { result, chunk in
            result.append(chunk)
        }
    }
}

struct NetworkHTTPRedirect: Equatable, Sendable {
    var location: String
    var responseURL: URL
}

enum NetworkHTTPTransportResult: Equatable, Sendable {
    case response(NetworkHTTPResponse)
    case redirect(NetworkHTTPRedirect)
}

actor NetworkDownloadService: NetworkDownloading {
    typealias Loader = @Sendable (URLRequest) async throws -> (Data, URLResponse)

    private let transport: any NetworkHTTPTransport

    init(transport: any NetworkHTTPTransport = URLSessionNetworkHTTPTransport()) {
        self.transport = transport
    }

    init(load: @escaping Loader) {
        self.transport = ClosureNetworkHTTPTransport(load: load)
    }

    func download(_ request: NetworkDownloadRequest) async throws -> NetworkDownloadResult {
        if request.url.scheme?.lowercased() == "magnet" {
            return NetworkDownloadResult(data: nil, fileURL: nil, finalURL: request.url, magnetURI: request.url.absoluteString)
        }

        var currentURL = request.url
        var redirectCount = 0

        while true {
            try Task.checkCancellation()

            guard Self.supportedSchemes.contains(currentURL.scheme?.lowercased() ?? "") else {
                throw NetworkDownloadError.unsupportedScheme(currentURL.scheme)
            }

            let urlRequest = urlRequest(for: currentURL, request: request)
            let response: NetworkHTTPTransportResult
            if let proxyAwareTransport = transport as? any ProxyAwareNetworkHTTPTransport {
                response = try await proxyAwareTransport.load(
                    urlRequest,
                    byteLimit: request.byteLimit,
                    proxyConfiguration: request.proxyConfiguration,
                    timeout: request.timeout
                )
            } else {
                response = try await transport.load(urlRequest, byteLimit: request.byteLimit)
            }

            switch response {
            case let .redirect(redirect):
                let resolvedURL = try Self.resolvedRedirectURL(redirect.location, relativeTo: redirect.responseURL)
                if resolvedURL.scheme?.lowercased() == "magnet" {
                    guard request.allowsMagnetRedirects else {
                        throw NetworkDownloadError.magnetRedirectDisallowed(resolvedURL.absoluteString)
                    }

                    return NetworkDownloadResult(data: nil, fileURL: nil, finalURL: resolvedURL, magnetURI: resolvedURL.absoluteString)
                }

                guard Self.redirectSchemes.contains(resolvedURL.scheme?.lowercased() ?? "") else {
                    throw NetworkDownloadError.unsupportedScheme(resolvedURL.scheme)
                }

                guard redirectCount < request.maximumRedirects else {
                    throw NetworkDownloadError.redirectLimitExceeded(limit: request.maximumRedirects)
                }

                redirectCount += 1
                currentURL = resolvedURL

            case let .response(httpResponse):
                let data = httpResponse.data
                let finalURL = httpResponse.url
                if finalURL.scheme?.lowercased() == "magnet" {
                    guard request.allowsMagnetRedirects else {
                        throw NetworkDownloadError.magnetRedirectDisallowed(finalURL.absoluteString)
                    }

                    return NetworkDownloadResult(data: nil, fileURL: nil, finalURL: finalURL, magnetURI: finalURL.absoluteString)
                }

                if finalURL.isFileURL, currentURL.isFileURL == false {
                    throw NetworkDownloadError.unsupportedScheme(finalURL.scheme)
                }

                if let statusCode = httpResponse.statusCode, (400...599).contains(statusCode) {
                    throw NetworkDownloadError.httpStatusCode(statusCode)
                }

                if let byteLimit = request.byteLimit, data.count > byteLimit {
                    throw NetworkDownloadError.byteLimitExceeded(limit: byteLimit, actual: data.count)
                }

                if let destinationURL = request.destinationURL {
                    try data.write(to: destinationURL, options: .atomic)
                    return NetworkDownloadResult(data: nil, fileURL: destinationURL, finalURL: finalURL, magnetURI: nil)
                }

                return NetworkDownloadResult(data: data, fileURL: nil, finalURL: finalURL, magnetURI: nil)
            }
        }
    }

    private func urlRequest(for url: URL, request: NetworkDownloadRequest) -> URLRequest {
        var urlRequest = URLRequest(url: url)
        for (field, value) in headers(for: url, request: request) {
            urlRequest.setValue(value, forHTTPHeaderField: field)
        }
        if let timeout = request.timeout {
            urlRequest.timeoutInterval = timeout
        }

        return urlRequest
    }

    private func headers(for url: URL, request: NetworkDownloadRequest) -> [String: String] {
        var headers = request.headers
        if headers.keys.contains(where: { $0.caseInsensitiveCompare("User-Agent") == .orderedSame }) == false {
            headers["User-Agent"] = request.userAgent
        }
        if headers.keys.contains(where: { $0.caseInsensitiveCompare("Referer") == .orderedSame }) == false {
            headers["Referer"] = url.absoluteString
        }
        return headers
    }

    private static let supportedSchemes: Set<String> = ["http", "https", "ftp", "file"]
    private static let redirectSchemes: Set<String> = ["http", "https", "ftp"]

    private static func resolvedRedirectURL(_ location: String, relativeTo baseURL: URL) throws -> URL {
        if let absoluteURL = URL(string: location), absoluteURL.scheme != nil {
            return absoluteURL
        }

        guard let resolvedURL = URL(string: location, relativeTo: baseURL)?.absoluteURL else {
            throw NetworkDownloadError.invalidRedirect(URL(string: location) ?? baseURL)
        }

        return resolvedURL
    }
}

struct ClosureNetworkHTTPTransport: NetworkHTTPTransport {
    private let load: NetworkDownloadService.Loader

    init(load: @escaping NetworkDownloadService.Loader) {
        self.load = load
    }

    func load(_ request: URLRequest, byteLimit: Int?) async throws -> NetworkHTTPTransportResult {
        let (data, response) = try await load(request)
        let statusCode = (response as? HTTPURLResponse)?.statusCode
        if let byteLimit, data.count > byteLimit {
            throw NetworkDownloadError.byteLimitExceeded(limit: byteLimit, actual: data.count)
        }

        return .response(NetworkHTTPResponse(chunks: [data], url: response.url ?? request.url!, statusCode: statusCode))
    }
}

struct URLSessionNetworkHTTPTransport: ProxyAwareNetworkHTTPTransport {
    private let sessionFactory: any NetworkURLSessionProviding

    init(sessionFactory: any NetworkURLSessionProviding = ProxyApplyingURLSessionFactory()) {
        self.sessionFactory = sessionFactory
    }

    func load(_ request: URLRequest, byteLimit: Int?) async throws -> NetworkHTTPTransportResult {
        try await load(request, byteLimit: byteLimit, proxyConfiguration: nil, timeout: nil)
    }

    func load(
        _ request: URLRequest,
        byteLimit: Int?,
        proxyConfiguration: NetworkProxyConfiguration?,
        timeout: TimeInterval?
    ) async throws -> NetworkHTTPTransportResult {
        guard let url = request.url else {
            throw NetworkDownloadError.unsupportedScheme(nil)
        }

        if url.isFileURL {
            let data = try Self.readFileData(at: url, byteLimit: byteLimit)
            return .response(NetworkHTTPResponse(chunks: [data], url: url, statusCode: nil))
        }

        let delegate = ManualRedirectURLSessionDelegate()
        let session = sessionFactory.makeSession(proxyConfiguration: proxyConfiguration, timeout: timeout)
        defer {
            session.finishTasksAndInvalidate()
        }

        let (bytes, response) = try await session.bytes(for: request, delegate: delegate)

        if let redirect = Self.redirect(from: response) {
            return .redirect(redirect)
        }

        var data = Data()
        for try await byte in bytes {
            data.append(byte)
            if let byteLimit, data.count > byteLimit {
                throw NetworkDownloadError.byteLimitExceeded(limit: byteLimit, actual: data.count)
            }
        }

        let statusCode = (response as? HTTPURLResponse)?.statusCode
        return .response(NetworkHTTPResponse(chunks: [data], url: response.url ?? url, statusCode: statusCode))
    }

    private static func readFileData(at url: URL, byteLimit: Int?) throws -> Data {
        let fileHandle = try FileHandle(forReadingFrom: url)
        defer {
            try? fileHandle.close()
        }

        var data = Data()
        while true {
            try Task.checkCancellation()
            let chunk = try fileHandle.read(upToCount: 64 * 1024) ?? Data()
            guard chunk.isEmpty == false else {
                return data
            }

            let nextCount = data.count + chunk.count
            if let byteLimit, nextCount > byteLimit {
                throw NetworkDownloadError.byteLimitExceeded(limit: byteLimit, actual: nextCount)
            }

            data.append(chunk)
        }
    }

    private static func redirect(from response: URLResponse) -> NetworkHTTPRedirect? {
        guard
            let httpResponse = response as? HTTPURLResponse,
            (300...399).contains(httpResponse.statusCode),
            let location = httpResponse.value(forHTTPHeaderField: "Location"),
            location.isEmpty == false,
            let responseURL = response.url
        else {
            return nil
        }

        return NetworkHTTPRedirect(location: location, responseURL: responseURL)
    }
}

private final class ManualRedirectURLSessionDelegate: NSObject, URLSessionTaskDelegate {
    func urlSession(
        _ session: URLSession,
        task: URLSessionTask,
        willPerformHTTPRedirection response: HTTPURLResponse,
        newRequest request: URLRequest,
        completionHandler: @escaping (URLRequest?) -> Void
    ) {
        completionHandler(nil)
    }
}
