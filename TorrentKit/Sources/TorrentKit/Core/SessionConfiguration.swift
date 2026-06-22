//
//  SessionConfiguration.swift
//  TorrentKit — Core
//
//  Full mapping of the bridge's `apply_session_settings`. Out-of-scope toggles
//  (uTP/LSD/PeX/port mapping) are accepted and ignored, never rejected, so the
//  Preferences UI keeps working.
//

/// Proxy settings, kept in the type for app compatibility. v1 fully supports
/// ``Kind/none``; SOCKS5/HTTP proxying of peer/tracker traffic is best-effort.
public struct ProxyConfiguration: Sendable, Equatable {
    public enum Kind: Sendable, Equatable { case none, http, socks5 }
    public var kind: Kind
    public var host: String
    public var port: UInt16
    public var proxyPeerConnections: Bool
    public var proxyHostnames: Bool

    public init(
        kind: Kind = .none,
        host: String = "",
        port: UInt16 = 0,
        proxyPeerConnections: Bool = false,
        proxyHostnames: Bool = false
    ) {
        self.kind = kind
        self.host = host
        self.port = port
        self.proxyPeerConnections = proxyPeerConnections
        self.proxyHostnames = proxyHostnames
    }

    public static let none = ProxyConfiguration()
}

/// The peer-connection encryption policy (MSE/PE, BEP-8).
///
/// MSE obfuscates and (under RC4) encrypts the peer wire so peers that require or
/// prefer encrypted connections — many of which RST a plaintext handshake — become
/// reachable.
public enum EncryptionPolicy: Sendable, Equatable {
    /// Plaintext only — never attempt MSE. The pre-MSE behavior.
    case disabled
    /// Prefer MSE outbound; fall back to a plaintext handshake if MSE fails.
    case enabled
    /// MSE only — drop a peer that won't complete an encrypted handshake.
    case required
}

/// The full session configuration, mirroring the app's `TorrentSessionSettings`.
public struct SessionConfiguration: Sendable, Equatable {
    // MARK: Connection

    /// Best-effort inbound listen; outbound is always on.
    public var allowIncomingConnections: Bool
    /// Listen port; 0 = ephemeral.
    public var listenPort: UInt16
    /// IGNORED (no UPnP/NAT-PMP); kept for app compatibility.
    public var enablePortMapping: Bool
    /// Global connection cap; <= 0 = unlimited.
    public var maximumConnections: Int
    /// Per-torrent connection cap; <= 0 = unlimited.
    public var maximumConnectionsPerTorrent: Int

    // MARK: Speed (global rate limits, bytes/sec; 0 = unlimited)

    public var downloadLimitBytesPerSecond: Int
    public var uploadLimitBytesPerSecond: Int
    /// IGNORED (no uTP).
    public var limitUTPRate: Bool
    /// Affects accounting only.
    public var includeProtocolOverhead: Bool
    /// Local peers are exempt from limits when `false`.
    public var limitLocalPeerRates: Bool

    // MARK: BitTorrent toggles

    /// Honored.
    public var enableDHT: Bool
    /// IGNORED (no LSD).
    public var enableLSD: Bool
    /// IGNORED (no PeX).
    public var enablePeX: Bool

    // MARK: Proxy

    public var proxy: ProxyConfiguration

    // MARK: Advanced

    /// New outbound connections per tick.
    public var connectionSpeed: Int
    /// Max outstanding block requests per peer.
    public var requestQueueSize: Int
    /// DHT bootstrap nodes as `host:port`.
    public var dhtBootstrapNodes: [String]

    /// Tracker User-Agent and extended-handshake `v`.
    public var userAgent: String

    // MARK: Encryption

    /// Peer-connection encryption policy (MSE/PE, BEP-8). Defaults to ``EncryptionPolicy/enabled``
    /// (try MSE outbound, fall back to plaintext).
    public var encryptionPolicy: EncryptionPolicy

    public init(
        allowIncomingConnections: Bool = true,
        listenPort: UInt16 = 49889,
        enablePortMapping: Bool = false,
        maximumConnections: Int = 500,
        maximumConnectionsPerTorrent: Int = 100,
        downloadLimitBytesPerSecond: Int = 0,
        uploadLimitBytesPerSecond: Int = 0,
        limitUTPRate: Bool = false,
        includeProtocolOverhead: Bool = false,
        limitLocalPeerRates: Bool = false,
        enableDHT: Bool = true,
        enableLSD: Bool = false,
        enablePeX: Bool = false,
        proxy: ProxyConfiguration = .none,
        connectionSpeed: Int = 10,
        requestQueueSize: Int = 500,
        dhtBootstrapNodes: [String] = SessionConfiguration.defaultBootstrapNodes,
        userAgent: String = "TorrentKit/0.1",
        encryptionPolicy: EncryptionPolicy = .enabled
    ) {
        self.allowIncomingConnections = allowIncomingConnections
        self.listenPort = listenPort
        self.enablePortMapping = enablePortMapping
        self.maximumConnections = maximumConnections
        self.maximumConnectionsPerTorrent = maximumConnectionsPerTorrent
        self.downloadLimitBytesPerSecond = downloadLimitBytesPerSecond
        self.uploadLimitBytesPerSecond = uploadLimitBytesPerSecond
        self.limitUTPRate = limitUTPRate
        self.includeProtocolOverhead = includeProtocolOverhead
        self.limitLocalPeerRates = limitLocalPeerRates
        self.enableDHT = enableDHT
        self.enableLSD = enableLSD
        self.enablePeX = enablePeX
        self.proxy = proxy
        self.connectionSpeed = connectionSpeed
        self.requestQueueSize = requestQueueSize
        self.dhtBootstrapNodes = dhtBootstrapNodes
        self.userAgent = userAgent
        self.encryptionPolicy = encryptionPolicy
    }

    /// The default DHT bootstrap nodes (same set the bridge used).
    public static let defaultBootstrapNodes = [
        "router.bittorrent.com:6881",
        "dht.transmissionbt.com:6881",
        "dht.libtorrent.org:25401",
    ]

    public static let `default` = SessionConfiguration()
}
