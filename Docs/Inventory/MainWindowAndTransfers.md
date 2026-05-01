# Main Window And Transfers Inventory

Inspected upstream paths:

- `qBittorrent/src/gui/mainwindow.cpp`
- `qBittorrent/src/gui/mainwindow.h`
- `qBittorrent/src/gui/mainwindow.ui`
- `qBittorrent/src/gui/transferlist*`
- `qBittorrent/src/gui/transferlistfilters*`
- `qBittorrent/src/gui/torrentoptionsdialog.cpp`
- `qBittorrent/src/gui/torrentoptionsdialog.ui`
- `qBittorrent/src/gui/torrentsharelimitswidget.*`
- `qBittorrent/src/base/bittorrent/sharelimits.h`
- `qBittorrent/src/base/bittorrent/torrentimpl.cpp`
- `qBittorrent/src/gui/properties/propertieswidget.cpp`
- `qBittorrent/src/gui/properties/propertieswidget.h`
- `qBittorrent/src/gui/properties/propertieswidget.ui`
- `qBittorrent/src/base/bittorrent/session.h`
- `qBittorrent/src/base/bittorrent/sessionimpl.cpp`

Retain:

- Primary transfers window with native macOS menus, toolbar, filter/search field, sidebar, transfer table, and selected-torrent detail/inspector area.
- Commands for adding torrent files/links, creating torrents, preferences, start/stop/force start, remove, session pause/resume, queue movement, speed limits, statistics, lock, close, and quit.
- Transfer table concepts: sortable configurable columns, extended selection, context menu actions, drag/drop inputs, rename, set location, category/tag assignment, tracker editing, recheck/reannounce, open destination, copy/export actions.
- Filter sidebar concepts: status, categories, tags, trackers, tracker status, counts, and visible-torrent actions.
- Window/status indicators: transfer count, paused marker, optional speed title, dock/menu-bar speed updates, alternative speed mode, connection/settings entry, restart/update notice, execution log severity toggles.
- Logs and statistics entry point with execution log, severity filtering, session counters, speed graph, diagnostics export, and clear-log action.

Drop or defer:

- Drop Qt-specific mechanics such as `QMainWindow`, `QAction`, `QSplitter`, `QTabWidget`, `QTreeView`, custom delegates, and Qt theme plumbing.
- Drop non-macOS minimize/tray and platform branches.
- Defer full Search/RSS, cookies, tracker favicons, updater/executable watcher, full lock-password UX, system shutdown actions, and deep torrent properties internals such as HTTP sources editing.
- Defer trash/move-content removal policy and complete libtorrent delete alert reconciliation.
- Defer persisted transfer-table sort settings, upstream-only columns, and secondary sort memory.
- Defer real libtorrent execution for rename, set location, recheck, reannounce, and share rules until Objective-C++ bridge methods and domain policy exist. Force start, queue movement, and speed limits now have bridge-backed libtorrent calls; normal add/start remains auto-managed, force start explicitly leaves auto-management, and pause clears auto-management so queued, forced, and user-stopped states stay distinct. Swift-native engine contracts are in place, the fake engine executes them for tests, and `LibtorrentTorrentEngine` explicitly reports `.unimplemented` only for bridge-missing workflow commands so the view model uses the documented persisted Swift fallback.
- Defer qBittorrent's full share-limit policy matrix, including inactive seeding time and match-any/all threshold semantics, until the Swift model grows beyond the current ratio, seeding-time, and stop-condition sheet.

Implemented in Swift:

- `TransferListView` uses native macOS `Table` sorting for current columns: queue position, name, size, progress, status, download speed, upload speed, ratio, ETA, category, and tags.
- `MainWindowViewModel` applies filtering/search first and then transfer sorting, with localized-standard name sort by default and selection retained by `TorrentID`.
- `MainWindowViewModel` now exposes separate stalled uploading/downloading filters, counts missing-files torrents in the Errors filter, and follows qBittorrent's distinction between Running (`!isStopped`) and Active (nonzero transfer rates).
- Status filters now mirror qBittorrent's state predicates: Downloading includes stopped-downloading torrents, Completed is upload-side state based rather than raw progress based, and Uploading excludes stopped-complete torrents.
- Live libtorrent status mapping distinguishes active uploading/downloading from stalled uploading/downloading, preserves bridge-reported force-start state across refreshes, and clears rates for paused or finished events.
- `MainWindowView` includes a lower selected-torrent details pane modeled after upstream properties. `TorrentDetailsView` covers General, Trackers, Files, Peers, Web Seeds, and Pieces surfaces using Swift-native snapshot models.
- `TorrentDetailsView` now includes a Speed tab. `MainWindowViewModel` records transient session-wide download/upload speed samples from `SessionSummary`, appends one aggregate sample per status refresh, and trims the graph history without persisting transient rate data.
- `MainWindowView` exposes a top-level Logs & Statistics section in the native toolbar selector. `QBTSwiftCommands` maps `Command-4` to that section, and `MainWindowViewModel` appends execution-log entries for startup and common transfer actions.
- `TorrentSnapshot` carries restored/live save-path information for details display, and `DownloadRecordStore` restores save paths from SwiftData records.
- `MainWindowView` exposes toolbar and Delete-key/menu removal for visible transfer selections.
- `MainWindowViewModel` presents a confirmation sheet, defaults to keeping downloaded files, supports an explicit delete-files opt-in, removes selected visible rows locally, deletes their SwiftData records, suppresses stale status events after removal, and avoids deleting selections hidden by search/filter.
- `LibtorrentTorrentEngine`, `LibtorrentDownloader`, and `QBTLibtorrentBridge` remove active libtorrent handles by info hash. The keep-content path mirrors upstream by deleting libtorrent's partfile while preserving downloaded content; the delete-files path passes libtorrent's delete-files flag.
- `DownloadRecordStore.delete(id:)` removes restored transfer records.
- `MainWindowView` adds transfer row context menus and Torrent menu commands for open destination, copy name/info-hash/magnet/id/content path, rename, set location, force start, force recheck, force reannounce, queue movement, speed limits, and share limits.
- `MainWindowView` presents native macOS sheets for per-torrent speed limits and share limits. Speed limits use KiB/s input where blank or `0` means unlimited and reject values above the bridge-backed libtorrent integer ceiling; share limits cover ratio, seeding time in minutes, and the current Swift stop conditions.
- `MainWindowViewModel` applies start, pause, removal, and transfer workflow actions to visible selections only. Live engine rows use `TorrentEngineServicing` commands when available; restored rows and unimplemented live commands fall back to local snapshot mutation and SwiftData persistence. Transfer command errors and status messages surface through the main status bar.
- `TorrentEngineServicing` and `FakeTorrentEngine` expose Swift-native workflow commands and `.updated` events without leaking C++ bridge types upward. `LibtorrentTorrentEngine` keeps the same public contract and bridges force start, queue movement, and speed limits while reporting `.unimplemented` for bridge-missing workflow commands.

Tests:

- `MainWindowViewModelTests.defaultSortUsesLocalizedTorrentNameOrder`
- `MainWindowViewModelTests.numericSortComposesWithSearchAndStatusFilterWithoutLosingSelection`
- `MainWindowViewModelTests.etaSortPlacesUnknownEtaAfterFiniteEta`
- `MainWindowViewModelTests.sidebarIncludesSpecificStalledFiltersAndErrorCountParity`
- `MainWindowViewModelTests.statusFiltersFollowQBittorrentStateSemantics`
- `MainWindowViewModelTests.runningAndActiveFiltersUseStoppedStateAndTransferRatesSeparately`
- `MainWindowViewModelTests.liveStatusMapsZeroRateDownloadingToStalledDownloading`
- `MainWindowViewModelTests.liveStatusMapsSeedingRatesToUploadingOrStalledUploading`
- `MainWindowViewModelTests.mergeWithLiveSnapshotPreservesRestoredSavePath`
- `MainWindowViewModelTests.selectedTorrentDetailsExposeGeneralRowsTrackersAndSavePath`
- `MainWindowViewModelTests.selectedTorrentDetailsExposeSessionSpeedSamples`
- `MainWindowViewModelTests.selectedTorrentDetailsExposeSessionWideSpeedSamples`
- `MainWindowViewModelTests.liveStatusRefreshRecordsOneAggregateSpeedSamplePerPoll`
- `MainWindowViewModelTests.liveStatusRefreshAppendsAndTrimsSpeedSamples`
- `MainWindowViewModelTests.localWorkflowMutationsDoNotAdvanceSpeedHistory`
- `MainWindowViewModelTests.selectedTorrentDetailsHideWhenSelectionIsFilteredOut`
- `AddMagnetViewModelTests.finishedRefreshStopsTransferAndClearsRates`
- `DownloadRecordStoreTests.fetchSnapshotsRestoresTransferRows` covers restored save paths.
- `DownloadRecordStoreTests.deleteRemovesMatchingRecordOnly`
- `MainWindowViewModelTests.removeSelectedTorrentUpdatesListSummarySelectionAndEngine`
- `MainWindowViewModelTests.removePersistedTorrentDeletesRecordWithoutEngineHandle`
- `MainWindowViewModelTests.removeSelectedTorrentCleansLocalStateWhenRecordDeleteFails`
- `MainWindowViewModelTests.staleStatusEventAfterRemovalDoesNotReinsertOrPersistTorrent`
- `MainWindowViewModelTests.removeIgnoresSelectedTorrentHiddenBySearchFilter`
- `MainWindowViewModelTests.startAndPauseUseVisibleMultiSelectionOnly`
- `MainWindowViewModelTests.removeUsesVisibleMultiSelectionAndKeepsNextSelection`
- `MainWindowViewModelTests.copyAndOpenTransferCommandsUseVisibleSelectionOnly`
- `MainWindowViewModelTests.renameSetLocationRecheckReannounceAndQueueFallbacksPersistSnapshots`
- `MainWindowViewModelTests.transferWorkflowCommandsUseEngineForLiveVisibleSelection`
- `MainWindowViewModelTests.multiQueueMoveKeepsViewModelAndReorderingEngineOrderAligned`
- `MainWindowViewModelTests.limitAndShareRuleFallbacksApplyToVisibleSelection`
- `MainWindowViewModelTests.forceStartFallbackAppliesToVisibleSelection`
- `MainWindowViewModelTests.speedLimitSheetSeedsFromSelectionAndAppliesKiBValues`
- `MainWindowViewModelTests.shareLimitSheetSeedsFromSelectionAndAppliesRules`
- `MainWindowViewModelTests.invalidTransferRuleSheetInputKeepsSheetOpenAndDoesNotMutate`
- `MainWindowViewModelTests.engineBackedLimitAndShareRuleClearsDoNotRestoreOldValues`
- `MainWindowViewModelTests.oversizedAndNonFiniteTransferRuleInputIsRejectedWithoutMutation`
- `MainWindowViewModelTests.startAndPauseFailuresUseTransferActionErrorState`
- `FakeTorrentEngineTests.workflowCommandsUpdateSnapshotsAndPublishEvents`
- `FakeTorrentEngineTests.queueMovementRenumbersSnapshotsAndPublishesUpdates`
- `LibtorrentTorrentEngineTests.actorUnsupportedWorkflowCommandsRemainExplicitlyUnimplementedUntilBridgeSupportExists`
- `LibtorrentTorrentEngineTests.actorWorkflowCommandsBridgeForceQueueAndLimitsWhenSupported`
- `LibtorrentTorrentEngineTests.actorDoesNotResurrectTorrentWhenStartCompletesAfterRemoval`
- `LibtorrentTorrentEngineTests.mapperPreservesForcedStartAndPausedAutoManagedState`
- `LibtorrentTorrentEngineTests.actorRefreshPreservesForcedStartFromBridgeFlags`
- `LibtorrentTorrentEngineTests.actorPauseAndRefreshClearPreviousForcedStartState`
- `MainWindowViewModelTests.liveStatusRefreshClearsForcedQueueStateForStoppedSnapshots`
- `MainWindowViewModelTests.startupAndRefreshDoNotRestoreForcedQueueForStoppedServiceSnapshot`
- `LibtorrentTorrentEngineTests.bridgeMissingTorrentErrorMapsToEngineMissingTorrent`
- `LibtorrentTorrentEngineTests.bridgeNSErrorCodeSixNormalizesToMissingTorrent`
- `MainWindowViewModelTests.appNavigationCanSelectLogsAndStatisticsSection`
- `MainWindowViewModelTests.addTorrentWorkflowAppendsExecutionLogEntry`
- `MainWindowViewModelTests.logsAndStatisticsUseLatestRefreshSummaryForCurrentRates`

Suggested Swift boundaries:

- `MainWindowView` / `MainWindowViewModel`
- `MainCommands`
- `TransfersShellView` / `TransfersViewModel`
- `TransferListView` / `TransferListViewModel`
- `TransferFiltersSidebarView` / `TransferFiltersViewModel`
- `SessionStatusBarView` / `SessionStatusViewModel`
