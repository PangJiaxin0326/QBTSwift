> **TorrentKit migration note:** the libtorrent Objective-C++ bridge was replaced by the in-tree pure-Swift `TorrentKit` package. Mentions below of `LibtorrentTorrentEngine`, `LibtorrentDownloader`, `LibtorrentNativeBridge`, or `LibtorrentTorrentEngineTests` are historical (those files were deleted); the live engine is `TorrentKitTorrentEngine` over `TorrentKit/`. See `TorrentEngineBoundary.md` and `TorrentKit/DESIGN.md`.

# Torrent Fixtures Inventory

Inspected upstream paths:

- `qBittorrent/src/base/bittorrent/torrent.h`
- `qBittorrent/src/base/bittorrent/torrentimpl.cpp`
- `qBittorrent/src/base/torrentfilter.h`
- `qBittorrent/src/base/torrentfilter.cpp`
- `qBittorrent/src/base/bittorrent/trackerentrystatus.h`
- Relevant upstream value tests for tracker parsing and peer addresses.

Retain for Phase 1/3 fixtures:

- Snapshot-driven Swift value models, not engine behavior.
- Upstream torrent state names as Swift enum cases.
- Status filter groups: all, downloading, seeding, completed, running, stopped, active, inactive, stalled, stalled uploading/downloading, checking, moving, errored.
- Category, tag, privacy, and tracker status fixture dimensions.

Recommended minimal snapshot fields:

- Identity, name, state, progress, total size.
- Download/upload rates and limits.
- Total downloaded/uploaded, ETA, ratio.
- Seeds, peers, total seeds, total peers.
- Category, tags, privacy, trackers.

Recommended tracker snapshot fields:

- URL, tier, status, message, seeds, peers, leeches.
- Use `-1` for unknown counts if matching upstream behavior is required.

Current Phase 1 implementation starts with a smaller deterministic fixture set and keeps the contract free of libtorrent, Qt, C++, and bridge implementation details.
