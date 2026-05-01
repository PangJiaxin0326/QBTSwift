import Foundation

protocol TorrentSessionSettingsApplying: Sendable {
    func apply(_ settings: TorrentSessionSettings) async throws
}

extension TorrentSessionSettingsApplying {
    func apply(_ preferences: AppPreferences) async throws {
        try await apply(TorrentSessionSettings(preferences: preferences))
    }
}

struct TorrentSessionSettingsChange: Equatable, Sendable {
    var connectionChanged: Bool
    var proxyChanged: Bool
    var speedChanged: Bool
    var bitTorrentRuntimeChanged: Bool
    var advancedChanged: Bool
    var maximumConnectionsChanged: Bool
    var dhtChanged: Bool
    var localDiscoveryChanged: Bool

    var hasRuntimeChanges: Bool {
        connectionChanged || proxyChanged || speedChanged || bitTorrentRuntimeChanged || advancedChanged
    }

    var peerExchangeChanged: Bool
}

struct TorrentSessionSettingsDiff {
    func changes(from oldValue: TorrentSessionSettings, to newValue: TorrentSessionSettings) -> TorrentSessionSettingsChange {
        TorrentSessionSettingsChange(
            connectionChanged: oldValue.connection != newValue.connection,
            proxyChanged: oldValue.proxy != newValue.proxy,
            speedChanged: oldValue.speed != newValue.speed,
            bitTorrentRuntimeChanged: oldValue.bitTorrent.isDHTEnabled != newValue.bitTorrent.isDHTEnabled
                || oldValue.bitTorrent.isLSDEnabled != newValue.bitTorrent.isLSDEnabled
                || oldValue.bitTorrent.isPeXEnabled != newValue.bitTorrent.isPeXEnabled,
            advancedChanged: oldValue.advanced != newValue.advanced,
            maximumConnectionsChanged: oldValue.connection.maximumConnections != newValue.connection.maximumConnections,
            dhtChanged: oldValue.bitTorrent.isDHTEnabled != newValue.bitTorrent.isDHTEnabled,
            localDiscoveryChanged: oldValue.bitTorrent.isLSDEnabled != newValue.bitTorrent.isLSDEnabled,
            peerExchangeChanged: oldValue.bitTorrent.isPeXEnabled != newValue.bitTorrent.isPeXEnabled
        )
    }

    func changes(from oldValue: AppPreferences, to newValue: AppPreferences) -> TorrentSessionSettingsChange {
        changes(
            from: TorrentSessionSettings(preferences: oldValue),
            to: TorrentSessionSettings(preferences: newValue)
        )
    }
}

struct NoopTorrentSessionSettingsApplier: TorrentSessionSettingsApplying {
    func apply(_ settings: TorrentSessionSettings) async throws {}
}
