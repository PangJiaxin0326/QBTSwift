# Network And Platform Inventory

Inspected upstream paths:

- `qBittorrent/src/base/net/downloadmanager.h`
- `qBittorrent/src/base/net/downloadmanager.cpp`
- `qBittorrent/src/base/net/downloadhandlerimpl.h`
- `qBittorrent/src/base/net/downloadhandlerimpl.cpp`
- `qBittorrent/src/base/net/proxyconfigurationmanager.*`
- `qBittorrent/src/base/net/proxytype.h`
- `qBittorrent/src/base/addtorrentmanager.*`
- `qBittorrent/src/gui/downloadfromurldialog.*`
- `qBittorrent/src/base/net/dnsupdater.*`
- `qBittorrent/src/base/net/reverseresolution.*`
- `qBittorrent/src/base/net/geoipmanager.*`
- `qBittorrent/src/base/net/geoipdatabase.*`
- `qBittorrent/src/base/net/portforwarder.h`
- `qBittorrent/src/base/net/smtp.*`
- `qBittorrent/src/base/utils/net.*`
- `qBittorrent/src/gui/desktopintegration.*`
- `qBittorrent/src/gui/macutilities.*`
- `qBittorrent/src/gui/macosdockbadge/*`
- `qBittorrent/src/gui/macosstatusitem/*`
- `qBittorrent/src/gui/powermanagement/*`
- `qBittorrent/src/gui/programupdater.*`

Retain:

- General-purpose download service with URL, user agent, byte limit, save-to-file destination, cancellation, redirects, magnet redirects, structured success/failure status, and persistent cookies.
- Supported URL scheme checks for HTTP/HTTPS/FTP and explicit magnet redirect handling for torrent acquisition flows.
- Per-service sequential download throttling for feeds and similar hosts.
- Proxy configuration with type `none/http/socks5/socks4`, host, port, authentication, hostname lookup, and independent use profiles for BitTorrent, RSS, and general requests.
- Network helpers for subnet parsing, IP-in-subnet checks, IP ranges, canonical IPv6 scope handling, and SSL certificate validation limits.
- Reverse DNS and GeoIP concepts for peer detail enrichment, behind optional services.
- macOS platform services: notification permission/display, Dock reopen handling, open files, torrent/magnet file associations, Dock speed badge, menu bar speed item, and sleep inhibition while downloading/seeding.
- Program update checking as a user-initiated macOS desktop integration concept, if distribution policy allows.

Drop or defer:

- Drop DBus, Windows, Linux tray, Windows startup, KDE tray workaround, and cross-platform shutdown paths.
- Defer dynamic DNS, SMTP mail notifications, embedded tracker port forwarding, and automatic program updater until product scope confirms them.
- Defer custom GeoIP database downloading if peer country display is not in the first details pane.
- Defer raw cookie editor UI; keep the storage surface available for RSS/search/download helpers.
- Defer sequential per-host RSS throttling and the remaining proxy preference matrix gaps (SOCKS4, authentication, hostname lookup toggle, and anonymous-mode policy) until a broader network/privacy settings slice defines the product surface.
- Defer low-level Objective-C++ wrappers in favor of Swift/AppKit APIs unless a platform feature needs a narrow bridge.

Recommended Swift contracts:

- `NetworkDownloadService`: actor using `URLSession` for async downloads, manual redirect handling, byte limits, destination writes, magnet redirects, proxy-ready sessions, and cancellation.
- `NetworkDownloadRequest` and `NetworkDownloadResult`: Swift value models with URL, user agent, headers, timeout, byte limit, destination path, final URL, data/file path, and magnet URI.
- `NetworkDownloading`: Sendable protocol used by app flows, RSS/search/download-from-URL, and tests.
- `SequentialHostLimiter`: actor that serializes requests per host/service with configurable delay.
- `NetworkProxyConfiguration`: Swift-native HTTP/SOCKS5 configuration with host, port, optional credentials, and URLSession proxy dictionary generation.
- `ProxyConfigurationStore`: durable proxy settings and per-feature profile toggles.
- `ProxyApplyingURLSessionFactory`: builds sessions for RSS/search/general requests without exposing proxy details to callers.
- `NetworkAddressUtility`: pure helpers for subnets, ranges, IPv6 canonicalization, and SSL file validation.
- `ReverseDNSService` and `GeoIPService`: optional async lookup protocols.
- `MacOSPlatformService`: notifications, Dock activation, file/magnet associations, external open requests, and update URLs.
- `DockBadgeService`, `MenuBarSpeedService`, and `SleepInhibitionService`: small macOS-specific protocols driven by session speed/activity snapshots.

Implemented macOS slice:

- `MacOSPlatformIntegrationService` now provides the Swift-native platform boundary for Dock badge state, menu bar speed state, sleep inhibition, notifications, external URL opening, and testable runtime adapters.
- `AppRuntimeCoordinator` owns app-lifetime startup, status polling, watched-folder imports, platform re-application, and external-open handler installation. Startup waits for the quiet session-settings apply to succeed before watched-folder imports can add torrents, and `MainWindowViewModel.scanAndImportWatchedFolders()` waits until the latest active session-settings apply chain revision has completed successfully before importing. It also rechecks that revision after async scan/reservation suspension points and once more before persistence, runs automatic adds through the shared session-settings engine-operation chain, removes stale in-flight handles without deleting files, and restarts stale scans, preventing persisted, manual, or overlapping proxy/rate settings changes from racing behind automatic adds.
- `MacOSApplicationDelegate` handles Dock reopen behavior, queues cold-launch `magnet:` and `.torrent` opens until the app handler exists, flushes queued opens on handler install, and clears delegate state on termination.
- `Info.plist` declares `magnet:` URL handling and `org.bittorrent.torrent` document support without forcing default handler registration.
- Sleep inhibition defaults off for qBittorrent parity and, when enabled, is driven by torrent state rather than raw transfer rates.

Implemented advanced network/session slice:

- `NetworkPreferences` now carries incoming-connection, listen-port, UPnP/NAT-PMP, per-torrent connection cap, HTTP/SOCKS5 proxy, per-feature proxy profile, and peer-proxy toggles.
- `NetworkProxyConfiguration+Preferences` maps the general downloads, RSS, and BitTorrent proxy profiles into a Swift-native proxy configuration without exposing preferences to network callers.
- `TorrentSessionSettings` snapshots combine connection, proxy, speed, BitTorrent, and advanced libtorrent settings for the engine boundary.
- `QBTLibtorrentBridge` applies runtime-safe session settings to libtorrent settings packs: incoming interfaces, port mapping, DHT/LSD, connection limits, speed limits, HTTP/SOCKS5 proxy, peer proxying, rate-accounting flags, outgoing connection speed, request queue size, and DHT bootstrap nodes.
- PeX changes and per-torrent connection caps are applied to existing and future torrents through libtorrent torrent flags/handle settings at the narrow bridge boundary.

Recommended tests:

- Download service maps success, failure, cancellation, byte-limit overflow, save-to-file, HTTP redirect, relative redirect, redirect limit, network-to-file redirect rejection, custom headers, proxy dictionary generation, and magnet redirect outcomes.
- Add Torrent Link view-model coverage maps remote `.torrent` URLs to `addTorrentFile`, magnet redirects to `addMagnet`, freezes submitted save path/category/tags/start-paused options, passes general proxy settings, and leaves the UI/persistence state untouched when a URL download or non-cooperative engine add is canceled.
- Sequential limiter delays only matching host/port services and lets unrelated services proceed.
- Proxy configuration round-trips all fields and generates the expected URLSession proxy dictionary for HTTP, SOCKS5, SOCKS4, auth, and hostname-lookup modes.
- Advanced session settings are tested for per-profile proxy mapping, scheduler evaluation, preferences validation/persistence, startup/manual engine applier delegation, startup, manual Settings Apply, overlapping latest-apply success/failure gating before watched-folder imports, failed runtime Settings Apply followed by metadata-only preference edits, stale-scan restart when Settings Apply starts after scan entry or during an in-flight engine add, stale-handle removal, libtorrent bridge payload mapping, and native future-torrent per-torrent connection caps.
- Cookie store filters expired cookies and persists valid cookies.
- Subnet/range parsing covers IPv4, IPv6, invalid input, and IPv4-mapped IPv6 membership.
- GeoIP and reverse-DNS services can be disabled and mocked without touching UI view models.
- macOS services update Dock/menu-bar speed displays only when enabled and request/release sleep inhibition as activity changes.
