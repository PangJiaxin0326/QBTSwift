# QBTSwift

QBTSwift is a macOS-only Swift implementation of qBittorrent, focused on its core
purpose: downloading torrents and magnet links. It keeps qBittorrent's mature
BitTorrent workflows as the behavioral reference while replacing the Qt
application, domain, and UI layers with Swift, Swift Concurrency, SwiftData,
Swift Testing, and native SwiftUI/AppKit-facing macOS surfaces.

This repository is not the official qBittorrent project and is not affiliated with
the qBittorrent maintainers. The upstream `qBittorrent/` tree in the parent
workspace is reference material; all Swift implementation work lives in this
project.

## Current Status

QBTSwift is an active port focused on downloading torrents and magnets. The app
currently has:

- A runnable native macOS main window with sidebar filters, transfer table,
  toolbar actions, command menus, details pane, and status bar.
- Add flows for magnet links, local `.torrent` files, and remote torrent URLs.
- SwiftData-backed transfer restoration for user-visible transfer metadata.
- A **pure-Swift BitTorrent engine** — `TorrentKit`, a standalone local SwiftPM
  package (no libtorrent, no Boost, no C++) — for session setup,
  add/status/start/pause/remove, force start, queue movement, per-torrent speed
  limits, and selected session settings.
- Native preferences for downloads, watched folders, connection, proxy, speed,
  BitTorrent, advanced session settings, and macOS integration.
- Watched-folder, network-download, torrent-creator, and macOS platform service
  slices with focused Swift Testing coverage.

Subsystems unrelated to the download-only purpose (RSS, search, logs/statistics,
settings import, packaging audit, WebUI) have been removed.

TorrentKit's confirmed scope is native TCP peer wire protocol (BEP-3), HTTP(S)
and UDP (BEP-15) tracker announce, mainline DHT (BEP-5) peer discovery, and
BEP-10/BEP-9 metadata exchange for magnets. Intentionally out of scope: µTP,
message-stream encryption (BEP-8), peer exchange (PEX), local service discovery,
web seeds (BEP-19), and NAT-PMP/UPnP port mapping; inbound connections are
best-effort (downloads work over outbound TCP to tracker/DHT-discovered peers).

## Requirements

- macOS with the current Xcode toolchain used by the project.
- Swift 6.4 / Xcode 27 (macOS 26+ deployment target).

No external native dependencies. The BitTorrent engine is the in-tree `TorrentKit`
Swift package, which uses only first-party frameworks (`Network`, `CryptoKit`,
`Foundation`). The Homebrew libtorrent-rasterbar / Boost dependency the project
previously linked has been removed.

## Build And Run

From this `QBTSwift/` directory:

```sh
./script/build_and_run.sh
```

To build, launch, and verify that the app process starts:

```sh
./script/build_and_run.sh --verify
```

To stream runtime logs after launch:

```sh
./script/build_and_run.sh --logs
```

## Tests

Run the app test suite from this `QBTSwift/` directory:

```sh
xcodebuild test -project QBTSwift.xcodeproj -scheme QBTSwift -destination 'platform=macOS' -derivedDataPath build/DerivedData
```

Run the engine package's tests from `TorrentKit/`:

```sh
cd TorrentKit && swift test
```

The `torrentkit-cli` executable in the package drives the engine for manual
checks: `swift run torrentkit-cli selftest` runs an offline loopback
create→seed→download→verify, and `swift run torrentkit-cli download <magnet|.torrent>`
downloads against a live swarm.

Focused app tests live under `QBTSwiftTests/` and mirror the app modules: `App`,
`Foundation`, `Persistence`, `Services`, `Support`, `TorrentEngine`, and
`ViewModels`.

## Project Layout

- `QBTSwift/App`: app entry point, command menus, app delegate, runtime
  coordination, and dependency assembly.
- `QBTSwift/Models`: Swift value models, state snapshots, identifiers, and
  UI/domain enums.
- `QBTSwift/ViewModels`: `@MainActor` MVVM coordinators for the main window,
  preferences, and add flows.
- `QBTSwift/Views`: SwiftUI views for transfers, details, settings, sidebars, and
  status surfaces.
- `QBTSwift/Services`: torrent-list orchestration, preferences, networking, file
  watching, platform integration, logging, and torrent creation.
- `QBTSwift/Persistence`: SwiftData models, repositories, and persistence
  configuration.
- `QBTSwift/TorrentEngine`: the Swift-native `TorrentEngineServicing` boundary,
  test fakes, and the `TorrentKit`-backed engine adapter.
- `QBTSwift/Support`: formatters, path helpers, diagnostics, fixtures, and shared
  utilities.
- `TorrentKit/`: the standalone pure-Swift BitTorrent engine package (library +
  `torrentkit-cli`). See `TorrentKit/DESIGN.md` for the module map and per-BEP
  protocol details.
- `Docs/Inventory`: migration notes recording upstream files inspected, retained
  behavior, dropped/deferred behavior, Swift boundaries, and tests.

## Architecture

The app follows MVVM:

- SwiftUI views render state and forward user intents.
- View models coordinate app services and expose UI-ready state.
- Services own torrent, network, persistence, file, and macOS side effects.
- `TorrentEngineServicing` is the Swift-native torrent engine boundary. The live
  implementation, `TorrentKitTorrentEngine`, adapts the `TorrentKit` package's
  `Session` actor to that boundary; a `FakeTorrentEngine` backs tests.
- All BitTorrent protocol work lives inside the `TorrentKit` package, behind its
  `Session` API — no C++ and no libtorrent anywhere in the app.

New asynchronous work should use Swift Concurrency, structured tasks,
cancellation-aware APIs, actors for shared mutable service state, and
`AsyncSequence`/`AsyncStream` for event delivery.

## Upstream Reference Policy

The upstream qBittorrent source is used as a behavior reference for feature
migration. Do not build or modify the upstream `qBittorrent/` repository while
working on QBTSwift. Port behavior into Swift-native interfaces instead of
carrying over Qt, cross-platform, or legacy compatibility paths.

## Licensing And Publication Notes

This project can be published on GitHub if the repository is prepared and
distributed in a GPL-compliant way. This is a practical licensing checklist, not
legal advice.

qBittorrent's upstream license states that source code is licensed under
GPLv2-or-later, while binary distributions are GPLv3-or-later when they include
GPLv3+ assets. It also includes an OpenSSL linking exception. Because QBTSwift is
a qBittorrent-derived/reimplementation project using qBittorrent behavior and
local upstream reference material, the safest publication path is:

- Publish QBTSwift source under a GPL-compatible license, preferably
  GPLv2-or-later for source-only publication, or GPLv3-or-later if GPLv3+
  qBittorrent assets are included.
- Include the full applicable GPL license text in the published Swift repository.
- Preserve qBittorrent copyright notices and attribution for any copied or adapted
  upstream code, text, icons, translations, WebUI assets, or other assets.
- The BitTorrent engine is now the in-tree pure-Swift `TorrentKit` package, which
  has no third-party native dependencies (no libtorrent-rasterbar or Boost), so
  there is no longer a libtorrent/Boost notice obligation; it uses only Apple
  first-party frameworks.
- Do not imply this is an official qBittorrent release. Keep clear naming and
  README wording that identifies the project as an independent Swift port.
- Audit generated or imported app icons and artwork before public release. If any
  qBittorrent GPLv3+ image assets are used in the app bundle, distribute binaries
  as GPLv3-or-later and keep their notices.
- Remove secrets, signing identifiers that should not be public, local machine
  paths if they are not intentional, build products, DerivedData, and personal
  configuration before publishing.
- For binary releases, provide corresponding source code and build
  scripts/configuration sufficient for users to rebuild the distributed binary,
  subject to the applicable GPL version.

Before a public GitHub release, add a repository-level `LICENSE` or `COPYING` file
for QBTSwift, add a `NOTICE`/third-party notices file if assets or vendored
libraries are included, and decide whether the public repository will include the
upstream `qBittorrent/` tree or only the Swift implementation.
