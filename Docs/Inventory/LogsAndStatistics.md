# Logs And Statistics Inventory

Inspected upstream paths:

- `qBittorrent/src/base/logger.h`
- `qBittorrent/src/base/logger.cpp`
- `qBittorrent/src/app/filelogger.cpp`
- `qBittorrent/src/gui/log/executionlogwidget.cpp`
- `qBittorrent/src/gui/log/executionlogwidget.h`
- `qBittorrent/src/gui/log/logwidget.cpp`
- `qBittorrent/src/gui/statsdialog.cpp`
- `qBittorrent/src/gui/properties/speedwidget.cpp`
- `qBittorrent/src/gui/properties/speedplotview.cpp`
- `qBittorrent/src/base/bittorrent/session.h`
- `qBittorrent/src/base/bittorrent/sessionimpl.cpp`
- `qBittorrent/src/base/bittorrent/sessionstatus.cpp`
- `qBittorrent/src/base/bittorrent/speedmonitor.cpp`

Swift target module:

- `QBTSwift/Services/Foundation/AppLogService.swift`
- `QBTSwift/Services/Statistics/SessionStatisticsService.swift`
- `QBTSwift/ViewModels/LogsAndStatisticsViewModel.swift`
- `QBTSwift/Views/LogsAndStatisticsView.swift`
- `QBTSwift/App/AppEnvironment.swift`
- `QBTSwift/App/AppNavigationActions.swift`
- `QBTSwift/App/QBTSwiftCommands.swift`
- `QBTSwift/Models/MainWindowSection.swift`
- `QBTSwift/ViewModels/MainWindowViewModel.swift`
- `QBTSwift/Views/MainWindowView.swift`

Swift contracts introduced:

- `AppLogLevel`, `AppLogEntry`, and `AppLogEvent` model execution-log severity, monotonic IDs, optional subsystem, append events, and clear events.
- `AppLogService` is an actor that keeps bounded in-memory log entries, supports incremental fetches by cursor, publishes append/clear events with `AsyncStream`, and finishes streams during shutdown/test cleanup.
- `SpeedHistorySample` and `SessionStatisticsSnapshot` represent transient session speed history, current rates, peaks, averages, and torrent/active counts.
- `SessionStatisticsService` is an actor that records bounded session speed samples, derives current rates from the latest `SessionSummary`, and exports a plain-text diagnostics report with recent logs.
- `LogsAndStatisticsViewModel` is a `@MainActor` observable view model for filtering logs, observing log events, refreshing statistics, copying diagnostics, and clearing logs. Refreshes are generation-guarded so stale async work cannot overwrite newer log/stat state.
- `LogsAndStatisticsView` provides the native macOS UI for stats, speed history, log table filtering/search, diagnostics export, refresh, copy, and clear actions.

Behavior retained:

- Execution logs have qBittorrent-style severity levels and a bounded retention policy.
- Logs can be filtered by severity and searched by message, level, or subsystem.
- Clear-log behavior updates the current UI and notifies subscribers.
- Session statistics show torrent count, active count, current download/upload, peak download/upload, average download/upload, and sample count.
- Speed history is transient runtime state and is not persisted, matching the rest of the Swift app's treatment of libtorrent runtime rates.
- Diagnostics export includes current statistics and recent execution logs in a copyable text format.
- The main window exposes Logs & Statistics as a top-level navigation section and command-menu target with `Command-4`.
- User-facing app actions append execution-log entries for startup, add/start/force-start/pause/remove flows, and status-refresh failures.

Behavior intentionally dropped as legacy or out of scope:

- Qt model/view plumbing, `QDockWidget`, `QTableView`, custom Qt delegates, and Qt signal routing.
- Cross-platform log-file path handling.
- Upstream file log rotation and durable execution-log persistence.
- Full libtorrent cache/statistics internals that are not exposed through the current Swift engine boundary.

Deferred:

- File-backed log sinks with rotation.
- Persistent diagnostics archive/export files.
- Richer per-torrent/session diagnostics for libtorrent internals that remain outside the current Swift snapshot boundary.
- UI automation for destructive Clear Logs; unit tests cover the behavior, and manual testing avoided deleting runtime log entries without explicit user confirmation.

Tests added or updated:

- `QBTSwiftTests/Foundation/AppLogServiceTests.swift`
- `QBTSwiftTests/Services/SessionStatisticsServiceTests.swift`
- `QBTSwiftTests/ViewModels/LogsAndStatisticsViewModelTests.swift`
- `QBTSwiftTests/ViewModels/MainWindowViewModelTests.swift`
- `QBTSwiftTests/App/AppEnvironmentTests.swift`

Verification:

- Focused Logs & Statistics verification passed with:

  ```sh
  xcodebuild test -project QBTSwift.xcodeproj -scheme QBTSwift -destination 'platform=macOS,arch=arm64' -derivedDataPath build/DerivedData -only-testing:QBTSwiftTests/AppLogServiceTests -only-testing:QBTSwiftTests/SessionStatisticsServiceTests -only-testing:QBTSwiftTests/LogsAndStatisticsViewModelTests -only-testing:QBTSwiftTests/MainWindowViewModelTests -only-testing:QBTSwiftTests/AppEnvironmentTests
  ```

  Result bundle: `build/DerivedData/Logs/Test/Test-QBTSwift-2026.04.30_22-39-38-+0800.xcresult`.

- Full suite passed with:

  ```sh
  xcodebuild test -project QBTSwift.xcodeproj -scheme QBTSwift -destination 'platform=macOS,arch=arm64' -derivedDataPath build/DerivedData
  ```

  Result bundle: `build/DerivedData/Logs/Test/Test-QBTSwift-2026.04.30_22-43-41-+0800.xcresult`.

- `./script/build_and_run.sh --verify` built and launched the app from the macOS entry point; `pgrep -fl QBTSwift` confirmed process `13031`.
- Computer Use verified the running app opens Logs & Statistics from the toolbar navigation, renders session statistics, speed graph, execution log table, diagnostics text, Refresh Diagnostics, Copy Diagnostics, severity filtering, and the Clear Logs toolbar action. Copy Diagnostics showed `Copied diagnostics.`. Clear Logs was left unclicked because it deletes current log entries.
- Read-only reviewer follow-up reported no blocking issues after the refresh/log-event race hardening.
