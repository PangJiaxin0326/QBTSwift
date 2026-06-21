//
//  PeerAddress.swift
//  TorrentKit — Core
//

/// A peer's network endpoint: a host (IPv4/IPv6 literal or name) plus a port.
public struct PeerAddress: Hashable, Sendable, CustomStringConvertible {
    /// The host, which may be an IPv4 literal, an IPv6 literal, or a hostname.
    public let host: String
    /// The TCP/UDP port.
    public let port: UInt16

    public init(host: String, port: UInt16) {
        self.host = host
        self.port = port
    }

    /// `host:port`, with IPv6 literals wrapped in brackets, matching the bridge's
    /// endpoint formatting used by the adapter.
    public var displayString: String {
        if host.contains(":") {
            return "[\(host)]:\(port)"
        }
        return "\(host):\(port)"
    }

    public var description: String { displayString }
}
