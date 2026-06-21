> **TorrentKit migration note:** the libtorrent Objective-C++ bridge was replaced by the in-tree pure-Swift `TorrentKit` package. Mentions below of `LibtorrentTorrentEngine`, `LibtorrentDownloader`, `LibtorrentNativeBridge`, or `LibtorrentTorrentEngineTests` are historical (those files were deleted); the live engine is `TorrentKitTorrentEngine` over `TorrentKit/`. See `TorrentEngineBoundary.md` and `TorrentKit/DESIGN.md`.

# Main Window And Transfers Inventory

Describes the main-window and transfers UI that exists today. The app shows a single Transfers view scoped to downloading torrents and magnets.

Implemented in Swift:

- `TransferListView` uses native macOS `Table` sorting for current columns: queue position, name, size, progress, status, download speed, upload speed, ratio, ETA, category, and tags.
- `MainWindowViewModel` applies filtering/search first and then transfer sorting, with localized-standard name sort by default and selection retained by `TorrentID`.
- `MainWindowViewModel` now exposes separate stalled uploading/downloading filters, counts missing-files torrents in the Errors filter, and follows qBittorrent's distinction between Running (`!isStopped`) and Active (nonzero transfer rates).
- Status filters now mirror qBittorrent's state predicates: Downloading includes stopped-downloading torrents, Completed is upload-side state based rather than raw progress based, and Uploading excludes stopped-complete torrents.
- Live libtorrent status mapping distinguishes active uploading/downloading from stalled uploading/downloading, preserves bridge-reported force-start state across refreshes, and clears rates for paused or finished events.
- `MainWindowView` includes a lower selected-torrent details pane modeled after upstream properties. `TorrentDetailsView` covers General, Trackers, Files, Peers, Web Seeds, and Pieces surfaces using Swift-native snapshot models.
- `TorrentDetailsView` now includes a Speed tab. `MainWindowViewModel` records transient session-wide download/upload speed samples from `SessionSummary`, appends one aggregate sample per status refresh, and trims the graph history without persisting transient rate data.
- _(Removed in cleanup iteration 1.)_ The Logs & Statistics section, its toolbar/section selector, and the `Command-4`/`Command-1` navigation were removed; the app now shows a single Transfers view. `MainWindowViewModel` still appends execution-log entries (via `AppLogService`) for startup and common transfer actions.
- `TorrentSnapshot` carries restored/live save-path information for details display, and `DownloadRecordStore` restores save paths from SwiftData records.
- `MainWindowView` exposes toolbar and Delete-key/menu removal for visible transfer selections.
- `MainWindowViewModel` presents a confirmation sheet, defaults to keeping downloaded files, supports an explicit delete-files opt-in, removes selected visible rows locally, deletes their SwiftData records, suppresses stale status events after removal, and avoids deleting selections hidden by search/filter.
- `LibtorrentTorrentEngine`, `LibtorrentDownloader`, and `LibtorrentNativeBridge` remove active libtorrent handles by info hash. The keep-content path mirrors upstream by deleting libtorrent's partfile while preserving downloaded content; the delete-files path passes libtorrent's delete-files flag.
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
- `LibtorrentTorrentEngineTests.bridgeMissingTorrentErrorNormalizesToMissingTorrent`
- `MainWindowViewModelTests.addTorrentWorkflowAppendsExecutionLogEntry`

Swift boundaries:

- `MainWindowView` / `MainWindowViewModel`
- `QBTSwiftCommands` (menu commands) and `TorrentCommandActions`
- `TransferListView` (native macOS `Table`)
- `SidebarView` / `SidebarFilterRow` (status, category, and tag filters)
- `StatusBarView`
- `TorrentDetailsView` (General, Trackers, Files, Peers, Web Seeds, Pieces, Speed)
