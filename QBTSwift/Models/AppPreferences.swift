import Foundation

struct AppPreferences: Equatable, Sendable {
    var downloads: DownloadPreferences
    var confirmations: ConfirmationPreferences
    var transferList: TransferListPreferences
    var network: NetworkPreferences
    var speed: SpeedPreferences
    var advanced: AdvancedPreferences
    var macOSIntegration: MacOSIntegrationPreferences

    init(
        downloads: DownloadPreferences,
        confirmations: ConfirmationPreferences = .defaults,
        transferList: TransferListPreferences = .defaults,
        network: NetworkPreferences = .defaults,
        speed: SpeedPreferences = .defaults,
        advanced: AdvancedPreferences = .defaults,
        macOSIntegration: MacOSIntegrationPreferences = .defaults
    ) {
        self.downloads = downloads
        self.confirmations = confirmations
        self.transferList = transferList
        self.network = network
        self.speed = speed
        self.advanced = advanced
        self.macOSIntegration = macOSIntegration
    }

    static func defaults(downloadsDirectory: URL) -> AppPreferences {
        AppPreferences(downloads: DownloadPreferences(defaultSavePath: downloadsDirectory.path))
    }
}

struct DownloadPreferences: Equatable, Sendable {
    var defaultSavePath: String
    var startTransfersAfterAdding: Bool
    var defaultCategory: String
    var defaultTags: Set<String>
    var watchedFolders: [WatchedFolderRule]

    init(
        defaultSavePath: String,
        startTransfersAfterAdding: Bool = true,
        defaultCategory: String = "",
        defaultTags: Set<String> = [],
        watchedFolders: [WatchedFolderRule] = []
    ) {
        self.defaultSavePath = defaultSavePath
        self.startTransfersAfterAdding = startTransfersAfterAdding
        self.defaultCategory = defaultCategory
        self.defaultTags = TagListFormatter.normalizedTags(from: defaultTags)
        self.watchedFolders = watchedFolders
    }
}

struct ConfirmationPreferences: Equatable, Sendable {
    var confirmTorrentRemoval: Bool
    var deleteDownloadedFilesByDefault: Bool

    static let defaults = ConfirmationPreferences(
        confirmTorrentRemoval: true,
        deleteDownloadedFilesByDefault: false
    )
}

struct TransferListPreferences: Equatable, Sendable {
    var visibleColumns: Set<TransferListColumn>
    var showCategoriesAndTagsInSidebar: Bool

    static let defaults = TransferListPreferences(
        visibleColumns: Set(TransferListColumn.defaultColumns),
        showCategoriesAndTagsInSidebar: true
    )
}

enum TransferListColumn: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case queue
    case name
    case size
    case progress
    case status
    case downloadSpeed
    case uploadSpeed
    case ratio
    case eta
    case category
    case tags

    var id: String { rawValue }

    var title: String {
        switch self {
        case .queue:
            "#"
        case .name:
            "Name"
        case .size:
            "Size"
        case .progress:
            "Done"
        case .status:
            "Status"
        case .downloadSpeed:
            "Down Speed"
        case .uploadSpeed:
            "Up Speed"
        case .ratio:
            "Ratio"
        case .eta:
            "ETA"
        case .category:
            "Category"
        case .tags:
            "Tags"
        }
    }

    static let defaultColumns: [TransferListColumn] = [
        .queue,
        .name,
        .size,
        .progress,
        .status,
        .downloadSpeed,
        .uploadSpeed,
        .ratio,
        .eta
    ]
}

struct NetworkPreferences: Equatable, Sendable {
    var allowIncomingConnections: Bool
    var listenPort: Int
    var portMappingEnabled: Bool
    var maximumConnectionsPerTorrent: Int
    var proxyKind: TorrentProxyKind
    var proxyHost: String
    var proxyPort: Int
    var useProxyForBitTorrent: Bool
    var useProxyForRSS: Bool
    var useProxyForGeneralRequests: Bool
    var proxyPeerConnections: Bool

    init(
        allowIncomingConnections: Bool = true,
        useProxy: Bool = false,
        proxyHost: String = "",
        proxyPort: Int = 8080,
        listenPort: Int = 49_889,
        portMappingEnabled: Bool = true,
        maximumConnectionsPerTorrent: Int = 100,
        proxyKind: TorrentProxyKind? = nil,
        useProxyForBitTorrent: Bool? = nil,
        useProxyForRSS: Bool? = nil,
        useProxyForGeneralRequests: Bool? = nil,
        proxyPeerConnections: Bool? = nil
    ) {
        let resolvedKind = proxyKind ?? (useProxy ? .http : .none)
        self.allowIncomingConnections = allowIncomingConnections
        self.listenPort = listenPort
        self.portMappingEnabled = portMappingEnabled
        self.maximumConnectionsPerTorrent = maximumConnectionsPerTorrent
        self.proxyKind = resolvedKind
        self.proxyHost = proxyHost
        self.proxyPort = proxyPort
        self.useProxyForBitTorrent = useProxyForBitTorrent ?? useProxy
        self.useProxyForRSS = useProxyForRSS ?? useProxy
        self.useProxyForGeneralRequests = useProxyForGeneralRequests ?? useProxy
        self.proxyPeerConnections = proxyPeerConnections ?? useProxy
    }

    var useProxy: Bool {
        get {
            proxyKind != .none
        }
        set {
            if newValue {
                proxyKind = .http
                useProxyForGeneralRequests = true
                useProxyForRSS = true
                useProxyForBitTorrent = true
                proxyPeerConnections = true
            } else {
                proxyKind = .none
                useProxyForGeneralRequests = false
                useProxyForRSS = false
                useProxyForBitTorrent = false
                proxyPeerConnections = false
            }
        }
    }

    static let defaults = NetworkPreferences()
}

enum TorrentProxyKind: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case none
    case http
    case socks5

    var id: String { rawValue }

    var title: String {
        switch self {
        case .none:
            "None"
        case .http:
            "HTTP"
        case .socks5:
            "SOCKS5"
        }
    }
}

enum NetworkProxyUse: Equatable, Sendable {
    case generalRequests
    case rss
    case bitTorrent
}

struct AdvancedPreferences: Equatable, Sendable {
    var maximumConnections: Int
    var enableDHT: Bool
    var enablePeX: Bool
    var enableLSD: Bool
    var connectionSpeed: Int
    var requestQueueSize: Int
    var dhtBootstrapNodes: String

    init(
        maximumConnections: Int = 500,
        enableDHT: Bool = true,
        enablePeX: Bool = true,
        enableLSD: Bool = true,
        connectionSpeed: Int = 30,
        requestQueueSize: Int = 500,
        dhtBootstrapNodes: String = AdvancedPreferences.defaultDHTBootstrapNodes
    ) {
        self.maximumConnections = maximumConnections
        self.enableDHT = enableDHT
        self.enablePeX = enablePeX
        self.enableLSD = enableLSD
        self.connectionSpeed = connectionSpeed
        self.requestQueueSize = requestQueueSize
        self.dhtBootstrapNodes = dhtBootstrapNodes
    }

    static let defaultDHTBootstrapNodes = "dht.libtorrent.org:25401,dht.transmissionbt.com:6881,router.bittorrent.com:6881"

    static let defaults = AdvancedPreferences(
        maximumConnections: 500,
        enableDHT: true,
        enablePeX: true,
        enableLSD: true,
        connectionSpeed: 30,
        requestQueueSize: 500,
        dhtBootstrapNodes: defaultDHTBootstrapNodes
    )
}

struct SpeedPreferences: Equatable, Sendable {
    var downloadLimitKiBPerSecond: Int
    var uploadLimitKiBPerSecond: Int
    var alternativeDownloadLimitKiBPerSecond: Int
    var alternativeUploadLimitKiBPerSecond: Int
    var isAlternativeLimitEnabled: Bool
    var scheduler: SpeedSchedulerPreferences
    var limitUTPRate: Bool
    var includeProtocolOverhead: Bool
    var limitLocalPeerRates: Bool

    init(
        downloadLimitKiBPerSecond: Int = 0,
        uploadLimitKiBPerSecond: Int = 0,
        alternativeDownloadLimitKiBPerSecond: Int = 10,
        alternativeUploadLimitKiBPerSecond: Int = 10,
        isAlternativeLimitEnabled: Bool = false,
        scheduler: SpeedSchedulerPreferences = .defaults,
        limitUTPRate: Bool = true,
        includeProtocolOverhead: Bool = false,
        limitLocalPeerRates: Bool = true
    ) {
        self.downloadLimitKiBPerSecond = downloadLimitKiBPerSecond
        self.uploadLimitKiBPerSecond = uploadLimitKiBPerSecond
        self.alternativeDownloadLimitKiBPerSecond = alternativeDownloadLimitKiBPerSecond
        self.alternativeUploadLimitKiBPerSecond = alternativeUploadLimitKiBPerSecond
        self.isAlternativeLimitEnabled = isAlternativeLimitEnabled
        self.scheduler = scheduler
        self.limitUTPRate = limitUTPRate
        self.includeProtocolOverhead = includeProtocolOverhead
        self.limitLocalPeerRates = limitLocalPeerRates
    }

    static let defaults = SpeedPreferences()
}

struct SpeedSchedulerPreferences: Equatable, Sendable {
    var isEnabled: Bool
    var startMinuteOfDay: Int
    var endMinuteOfDay: Int
    var days: SpeedScheduleDays

    static let defaults = SpeedSchedulerPreferences(
        isEnabled: false,
        startMinuteOfDay: 8 * 60,
        endMinuteOfDay: 20 * 60,
        days: .everyDay
    )
}

enum SpeedScheduleDays: String, CaseIterable, Identifiable, Equatable, Hashable, Sendable {
    case everyDay
    case weekdays
    case weekends
    case monday
    case tuesday
    case wednesday
    case thursday
    case friday
    case saturday
    case sunday

    var id: String { rawValue }

    var title: String {
        switch self {
        case .everyDay:
            "Every day"
        case .weekdays:
            "Weekdays"
        case .weekends:
            "Weekends"
        case .monday:
            "Monday"
        case .tuesday:
            "Tuesday"
        case .wednesday:
            "Wednesday"
        case .thursday:
            "Thursday"
        case .friday:
            "Friday"
        case .saturday:
            "Saturday"
        case .sunday:
            "Sunday"
        }
    }

    func contains(weekday: Int) -> Bool {
        switch self {
        case .everyDay:
            true
        case .weekdays:
            (2...6).contains(weekday)
        case .weekends:
            weekday == 1 || weekday == 7
        case .monday:
            weekday == 2
        case .tuesday:
            weekday == 3
        case .wednesday:
            weekday == 4
        case .thursday:
            weekday == 5
        case .friday:
            weekday == 6
        case .saturday:
            weekday == 7
        case .sunday:
            weekday == 1
        }
    }
}

struct TorrentSessionSettings: Equatable, Sendable {
    var connection: TorrentConnectionSettings
    var proxy: TorrentProxySettings
    var speed: TorrentSessionSpeedSettings
    var bitTorrent: BitTorrentSessionSettings
    var advanced: AdvancedLibtorrentSettings

    init(
        connection: TorrentConnectionSettings = .defaults,
        proxy: TorrentProxySettings = .disabled,
        speed: TorrentSessionSpeedSettings = .defaults,
        bitTorrent: BitTorrentSessionSettings = .defaults,
        advanced: AdvancedLibtorrentSettings = .defaults
    ) {
        self.connection = connection
        self.proxy = proxy
        self.speed = speed
        self.bitTorrent = bitTorrent
        self.advanced = advanced
    }

    init(preferences: AppPreferences) {
        connection = TorrentConnectionSettings(
            listenPort: preferences.network.listenPort,
            portMappingEnabled: preferences.network.portMappingEnabled,
            maximumConnections: preferences.advanced.maximumConnections,
            maximumConnectionsPerTorrent: preferences.network.maximumConnectionsPerTorrent,
            allowIncomingConnections: preferences.network.allowIncomingConnections
        )
        proxy = TorrentProxySettings(preferences: preferences.network)
        speed = TorrentSessionSpeedSettings(preferences: preferences.speed)
        bitTorrent = BitTorrentSessionSettings(
            isDHTEnabled: preferences.advanced.enableDHT,
            isPeXEnabled: preferences.advanced.enablePeX,
            isLSDEnabled: preferences.advanced.enableLSD
        )
        advanced = AdvancedLibtorrentSettings(
            connectionSpeed: preferences.advanced.connectionSpeed,
            requestQueueSize: preferences.advanced.requestQueueSize,
            dhtBootstrapNodes: preferences.advanced.dhtBootstrapNodes
        )
    }

    static let defaults = TorrentSessionSettings()
}

struct TorrentConnectionSettings: Equatable, Sendable {
    var listenPort: Int
    var portMappingEnabled: Bool
    var maximumConnections: Int
    var maximumConnectionsPerTorrent: Int
    var allowIncomingConnections: Bool

    static let defaults = TorrentConnectionSettings(
        listenPort: NetworkPreferences.defaults.listenPort,
        portMappingEnabled: NetworkPreferences.defaults.portMappingEnabled,
        maximumConnections: AdvancedPreferences.defaults.maximumConnections,
        maximumConnectionsPerTorrent: NetworkPreferences.defaults.maximumConnectionsPerTorrent,
        allowIncomingConnections: NetworkPreferences.defaults.allowIncomingConnections
    )
}

struct TorrentProxySettings: Equatable, Sendable {
    var kind: TorrentProxyKind
    var host: String
    var port: Int
    var useForBitTorrent: Bool
    var useForRSS: Bool
    var useForGeneralRequests: Bool
    var proxyPeerConnections: Bool

    init(
        kind: TorrentProxyKind,
        host: String,
        port: Int,
        useForBitTorrent: Bool,
        useForRSS: Bool,
        useForGeneralRequests: Bool,
        proxyPeerConnections: Bool
    ) {
        self.kind = kind
        self.host = host
        self.port = port
        self.useForBitTorrent = useForBitTorrent
        self.useForRSS = useForRSS
        self.useForGeneralRequests = useForGeneralRequests
        self.proxyPeerConnections = proxyPeerConnections
    }

    init(preferences: NetworkPreferences) {
        kind = preferences.proxyKind
        host = preferences.proxyHost
        port = preferences.proxyPort
        useForBitTorrent = preferences.useProxyForBitTorrent
        useForRSS = preferences.useProxyForRSS
        useForGeneralRequests = preferences.useProxyForGeneralRequests
        proxyPeerConnections = preferences.proxyPeerConnections
    }

    static let disabled = TorrentProxySettings(
        kind: .none,
        host: "",
        port: 0,
        useForBitTorrent: false,
        useForRSS: false,
        useForGeneralRequests: false,
        proxyPeerConnections: false
    )
}

struct TorrentSessionSpeedSettings: Equatable, Sendable {
    var downloadLimitBytesPerSecond: Int
    var uploadLimitBytesPerSecond: Int
    var alternativeDownloadLimitBytesPerSecond: Int
    var alternativeUploadLimitBytesPerSecond: Int
    var isAlternativeLimitEnabled: Bool
    var scheduler: SpeedSchedulerPreferences
    var limitUTPRate: Bool
    var includeProtocolOverhead: Bool
    var limitLocalPeerRates: Bool

    init(
        downloadLimitBytesPerSecond: Int,
        uploadLimitBytesPerSecond: Int,
        alternativeDownloadLimitBytesPerSecond: Int,
        alternativeUploadLimitBytesPerSecond: Int,
        isAlternativeLimitEnabled: Bool,
        scheduler: SpeedSchedulerPreferences,
        limitUTPRate: Bool,
        includeProtocolOverhead: Bool,
        limitLocalPeerRates: Bool
    ) {
        self.downloadLimitBytesPerSecond = downloadLimitBytesPerSecond
        self.uploadLimitBytesPerSecond = uploadLimitBytesPerSecond
        self.alternativeDownloadLimitBytesPerSecond = alternativeDownloadLimitBytesPerSecond
        self.alternativeUploadLimitBytesPerSecond = alternativeUploadLimitBytesPerSecond
        self.isAlternativeLimitEnabled = isAlternativeLimitEnabled
        self.scheduler = scheduler
        self.limitUTPRate = limitUTPRate
        self.includeProtocolOverhead = includeProtocolOverhead
        self.limitLocalPeerRates = limitLocalPeerRates
    }

    init(preferences: SpeedPreferences) {
        downloadLimitBytesPerSecond = Self.bytesPerSecond(fromKiBPerSecond: preferences.downloadLimitKiBPerSecond)
        uploadLimitBytesPerSecond = Self.bytesPerSecond(fromKiBPerSecond: preferences.uploadLimitKiBPerSecond)
        alternativeDownloadLimitBytesPerSecond = Self.bytesPerSecond(fromKiBPerSecond: preferences.alternativeDownloadLimitKiBPerSecond)
        alternativeUploadLimitBytesPerSecond = Self.bytesPerSecond(fromKiBPerSecond: preferences.alternativeUploadLimitKiBPerSecond)
        isAlternativeLimitEnabled = preferences.isAlternativeLimitEnabled
        scheduler = preferences.scheduler
        limitUTPRate = preferences.limitUTPRate
        includeProtocolOverhead = preferences.includeProtocolOverhead
        limitLocalPeerRates = preferences.limitLocalPeerRates
    }

    static let defaults = TorrentSessionSpeedSettings(preferences: .defaults)

    private static func bytesPerSecond(fromKiBPerSecond value: Int) -> Int {
        guard value > 0 else {
            return 0
        }

        let maximumBridgeValue = Int(Int32.max)
        guard value <= maximumBridgeValue / 1_024 else {
            return maximumBridgeValue
        }

        return value * 1_024
    }
}

struct BitTorrentSessionSettings: Equatable, Sendable {
    var isDHTEnabled: Bool
    var isPeXEnabled: Bool
    var isLSDEnabled: Bool

    static let defaults = BitTorrentSessionSettings(
        isDHTEnabled: AdvancedPreferences.defaults.enableDHT,
        isPeXEnabled: AdvancedPreferences.defaults.enablePeX,
        isLSDEnabled: AdvancedPreferences.defaults.enableLSD
    )
}

struct AdvancedLibtorrentSettings: Equatable, Sendable {
    var connectionSpeed: Int
    var requestQueueSize: Int
    var dhtBootstrapNodes: String

    static let defaults = AdvancedLibtorrentSettings(
        connectionSpeed: AdvancedPreferences.defaults.connectionSpeed,
        requestQueueSize: AdvancedPreferences.defaults.requestQueueSize,
        dhtBootstrapNodes: AdvancedPreferences.defaults.dhtBootstrapNodes
    )
}

struct MacOSIntegrationPreferences: Equatable, Sendable {
    var notificationsEnabled: Bool
    var dockBadgeEnabled: Bool
    var menuBarSpeedItemEnabled: Bool
    var inhibitSleepWhileActive: Bool

    static let defaults = MacOSIntegrationPreferences(
        notificationsEnabled: true,
        dockBadgeEnabled: true,
        menuBarSpeedItemEnabled: false,
        inhibitSleepWhileActive: false
    )
}
