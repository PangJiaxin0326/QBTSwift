# QBTSwift

QBTSwift is a macOS-only Swift implementation of qBittorrent. It keeps qBittorrent's mature BitTorrent workflows as the behavioral reference while replacing the Qt application, domain, and UI layers with Swift, Swift Concurrency, SwiftData, Swift Testing, and native SwiftUI/AppKit-facing macOS surfaces.

This repository is not the official qBittorrent project and is not affiliated with the qBittorrent maintainers. The upstream `qBittorrent/` tree in the parent workspace is reference material; all Swift implementation work lives in this project.

## Current Status

QBTSwift is an active port, not a release-ready replacement for qBittorrent. The app currently has:

- A runnable native macOS main window with sidebar filters, transfer table, toolbar actions, command menus, details pane, and status bar.
- Add flows for magnet links, local `.torrent` files, remote torrent URLs, and search/RSS-derived links.
- SwiftData-backed transfer restoration for user-visible transfer metadata.
- A narrow Objective-C++ bridge to libtorrent for session setup, add/status/start/pause/remove, force start, queue movement, per-torrent speed limits, and selected session settings.
- Native preferences for downloads, watched folders, connection, proxy, speed, BitTorrent, advanced session settings, and macOS integration.
- RSS, RSS auto-download, search, logs/statistics, watched folder, network download, torrent creator, and macOS platform service slices with focused Swift Testing coverage.

Some qBittorrent behavior is intentionally deferred, including full WebUI/API support, Nova/Python search execution, complete tracker/content mutation, full share-limit enforcement, persistent file-backed logs, full packaging/notarization policy, and deeper libtorrent resume-data parity.

## Requirements

- macOS with the current Xcode toolchain used by the project.
- Swift 6.
- Homebrew-provided libtorrent-rasterbar and Boost headers/libraries at the paths configured in `QBTSwift.xcodeproj`.

The Xcode project currently links libtorrent from:

- `/opt/homebrew/opt/libtorrent-rasterbar/include`
- `/opt/homebrew/opt/libtorrent-rasterbar/lib`
- `/opt/homebrew/opt/boost/include`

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

Run the Swift test suite from this `QBTSwift/` directory:

```sh
xcodebuild test -project QBTSwift.xcodeproj -scheme QBTSwift -destination 'platform=macOS' -derivedDataPath build/DerivedData
```

Focused tests live under `QBTSwiftTests/` and mirror the app modules: `App`, `Foundation`, `Persistence`, `Services`, `Support`, `TorrentEngine`, and `ViewModels`.

## Project Layout

- `QBTSwift/App`: app entry point, command menus, app delegate, runtime coordination, and dependency assembly.
- `QBTSwift/Models`: Swift value models, state snapshots, identifiers, and UI/domain enums.
- `QBTSwift/ViewModels`: `@MainActor` MVVM coordinators for the main window, preferences, RSS, search, logs, and add flows.
- `QBTSwift/Views`: SwiftUI views for transfers, details, RSS, search, logs, settings, sidebars, and status surfaces.
- `QBTSwift/Services`: torrent-list orchestration, preferences, RSS, search, networking, file watching, platform integration, logging, statistics, packaging checks, and import helpers.
- `QBTSwift/Persistence`: SwiftData models, repositories, and persistence configuration.
- `QBTSwift/TorrentEngine`: Swift torrent-engine protocols, fakes, and the isolated libtorrent bridge.
- `QBTSwift/Support`: formatters, path helpers, diagnostics, fixtures, and shared utilities.
- `Docs/Inventory`: migration notes recording upstream files inspected, retained behavior, dropped/deferred behavior, Swift boundaries, and tests.

## Architecture

The app follows MVVM:

- SwiftUI views render state and forward user intents.
- View models coordinate app services and expose UI-ready state.
- Services own torrent, network, persistence, RSS/search, file, and macOS side effects.
- `TorrentEngineServicing` is the Swift-native torrent engine boundary.
- Objective-C++ and libtorrent details stay inside `TorrentEngine/Libtorrent`.

New asynchronous work should use Swift Concurrency, structured tasks, cancellation-aware APIs, actors for shared mutable service state, and `AsyncSequence`/`AsyncStream` for event delivery.

## Upstream Reference Policy

The upstream qBittorrent source is used as a behavior reference for feature migration. Do not build or modify the upstream `qBittorrent/` repository while working on QBTSwift. Port behavior into Swift-native interfaces instead of carrying over Qt, cross-platform, or legacy compatibility paths.

## Licensing And Publication Notes

This project can be published on GitHub if the repository is prepared and distributed in a GPL-compliant way. This is a practical licensing checklist, not legal advice.

qBittorrent's upstream license states that source code is licensed under GPLv2-or-later, while binary distributions are GPLv3-or-later when they include GPLv3+ assets. It also includes an OpenSSL linking exception. Because QBTSwift is a qBittorrent-derived/reimplementation project using qBittorrent behavior and local upstream reference material, the safest publication path is:

- Publish QBTSwift source under a GPL-compatible license, preferably GPLv2-or-later for source-only publication, or GPLv3-or-later if GPLv3+ qBittorrent assets are included.
- Include the full applicable GPL license text in the published Swift repository.
- Preserve qBittorrent copyright notices and attribution for any copied or adapted upstream code, text, icons, translations, WebUI assets, or other assets.
- Keep third-party notices for libtorrent-rasterbar, Boost, and any other bundled dependencies or assets. The current Xcode project links libtorrent-rasterbar from Homebrew rather than vendoring it, but binary packaging still needs dependency-license review.
- Do not imply this is an official qBittorrent release. Keep clear naming and README wording that identifies the project as an independent Swift port.
- Audit generated or imported app icons and artwork before public release. If any qBittorrent GPLv3+ image assets are used in the app bundle, distribute binaries as GPLv3-or-later and keep their notices.
- Remove secrets, signing identifiers that should not be public, local machine paths if they are not intentional, build products, DerivedData, and personal configuration before publishing.
- For binary releases, provide corresponding source code and build scripts/configuration sufficient for users to rebuild the distributed binary, subject to the applicable GPL version.

Before a public GitHub release, add a repository-level `LICENSE` or `COPYING` file for QBTSwift, add a `NOTICE`/third-party notices file if assets or vendored libraries are included, and decide whether the public repository will include the upstream `qBittorrent/` tree or only the Swift implementation.
