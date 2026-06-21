> **TorrentKit migration note:** the libtorrent Objective-C++ bridge was replaced by the in-tree pure-Swift `TorrentKit` package. Mentions below of `LibtorrentTorrentEngine`, `LibtorrentDownloader`, `LibtorrentNativeBridge`, or `LibtorrentTorrentEngineTests` are historical (those files were deleted); the live engine is `TorrentKitTorrentEngine` over `TorrentKit/`. See `TorrentEngineBoundary.md` and `TorrentKit/DESIGN.md`.

# Network And Platform Inventory

Describes the network and macOS platform code that exists in the app today. The app's sole purpose is downloading torrents and magnets; only the network/platform surface needed for that flow is implemented.

## Network slice

- `NetworkDownloadService`: actor over `URLSession` for async downloads, with manual redirect handling, byte limits, destination-file writes, magnet redirects, proxy-ready sessions, and cancellation. Used by the add-from-URL/magnet flow.
- `NetworkDownloadRequest` / `NetworkDownloadResult`: value models carrying URL, user agent, headers, timeout, byte limit, destination path, final URL, data/file path, and magnet URI.
- `NetworkDownloading`: `Sendable` protocol consumed by app flows and tests.
- `NetworkProxyConfiguration`: Swift-native HTTP/SOCKS5 configuration with host, port, optional credentials, and URLSession proxy-dictionary generation.
- `ProxyApplyingURLSessionFactory`: builds sessions for general requests without exposing proxy details to callers.
- `NetworkProxyConfiguration+Preferences`: maps the general-downloads and BitTorrent proxy profiles into a Swift-native proxy configuration without exposing preferences to network callers.

## Implemented macOS slice

- `MacOSPlatformIntegrationService` provides the Swift-native platform boundary for Dock badge state, menu bar speed state, sleep inhibition, notifications, external URL opening, and testable runtime adapters.
- `AppRuntimeCoordinator` owns app-lifetime startup, status polling, watched-folder imports, platform re-application, and external-open handler installation. Startup waits for the quiet session-settings apply to succeed before watched-folder imports can add torrents, and `MainWindowViewModel.scanAndImportWatchedFolders()` waits until the latest active session-settings apply chain revision has completed successfully before importing. It also rechecks that revision after async scan/reservation suspension points and once more before persistence, runs automatic adds through the shared session-settings engine-operation chain, removes stale in-flight handles without deleting files, and restarts stale scans, preventing persisted, manual, or overlapping proxy/rate settings changes from racing behind automatic adds.
- `MacOSApplicationDelegate` handles Dock reopen behavior, queues cold-launch `magnet:` and `.torrent` opens until the app handler exists, flushes queued opens on handler install, and clears delegate state on termination.
- `Info.plist` declares `magnet:` URL handling and `org.bittorrent.torrent` document support without forcing default handler registration.
- Sleep inhibition defaults off and, when enabled, is driven by torrent state rather than raw transfer rates.

## Implemented advanced network/session slice

- `NetworkPreferences` carries incoming-connection, listen-port, UPnP/NAT-PMP, per-torrent connection cap, HTTP/SOCKS5 proxy, per-feature proxy profile, and peer-proxy toggles.
- `TorrentSessionSettings` snapshots combine connection, proxy, speed, BitTorrent, and advanced libtorrent settings for the engine boundary.
- `LibtorrentNativeBridge` applies runtime-safe session settings to libtorrent settings packs: incoming interfaces, port mapping, DHT/LSD, connection limits, speed limits, HTTP/SOCKS5 proxy, peer proxying, rate-accounting flags, outgoing connection speed, request queue size, and DHT bootstrap nodes.
- PeX changes and per-torrent connection caps are applied to existing and future torrents through libtorrent torrent flags/handle settings at the narrow bridge boundary.

## Tests

- Download service maps success, failure, cancellation, byte-limit overflow, save-to-file, HTTP redirect, relative redirect, redirect limit, network-to-file redirect rejection, custom headers, proxy dictionary generation, and magnet redirect outcomes.
- Add-Torrent-Link view-model coverage maps remote `.torrent` URLs to `addTorrentFile`, magnet redirects to `addMagnet`, freezes submitted save path/category/tags/start-paused options, passes general proxy settings, and leaves UI/persistence state untouched when a URL download or non-cooperative engine add is canceled.
- Advanced session settings are tested for per-profile proxy mapping, scheduler evaluation, preferences validation/persistence, startup/manual engine applier delegation, overlapping latest-apply success/failure gating before watched-folder imports, failed runtime Settings Apply followed by metadata-only preference edits, stale-scan restart when Settings Apply starts after scan entry or during an in-flight engine add, stale-handle removal, libtorrent bridge payload mapping, and native future-torrent per-torrent connection caps.
- macOS services update Dock/menu-bar speed displays only when enabled and request/release sleep inhibition as activity changes.
