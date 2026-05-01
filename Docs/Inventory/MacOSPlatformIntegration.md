# macOS Platform Integration Inventory

Inspected upstream paths:

- `qBittorrent/src/gui/mainwindow.cpp`
- `qBittorrent/src/gui/mainwindow.h`
- `qBittorrent/src/gui/optionsdialog.ui`
- `qBittorrent/src/base/preferences.cpp`
- `qBittorrent/src/gui/notifications/*`
- `qBittorrent/src/gui/macosdockbadge/*`
- `qBittorrent/src/gui/macosstatusitem/*`
- `qBittorrent/src/gui/powermanagement/*`
- `qBittorrent/src/gui/desktopintegration.*`
- `qBittorrent/src/gui/macutilities.*`

Swift target modules:

- `QBTSwift/App/MacOSApplicationDelegate.swift`
- `QBTSwift/App/AppRuntimeCoordinator.swift`
- `QBTSwift/App/QBTSwiftApp.swift`
- `QBTSwift/Info.plist`
- `QBTSwift/Models/AppPreferences.swift`
- `QBTSwift/Services/Platform/MacOSPlatformIntegrationService.swift`
- `QBTSwift/Services/Platform/ExternalTorrentOpenRouter.swift`
- `QBTSwift/ViewModels/MainWindowViewModel.swift`
- `QBTSwift/Views/MainWindowView.swift`
- `QBTSwift/Views/SettingsPlaceholderView.swift`

Public Swift surface:

- `MacOSPlatformIntegrating` is the Swift-facing app protocol for Dock badge state, menu bar speed state, sleep inhibition, notifications, and external URL opening.
- `MacOSPlatformApplyInput` carries both `SessionSummary` and optional torrent-state sleep inputs so the live app can make sleep decisions from torrent state instead of transfer rate.
- `MacOSPlatformRuntimeAdapting` keeps AppKit/UserNotifications side effects behind a narrow adapter, with a state-only adapter for tests.
- `ExternalTorrentOpenRouter` accepts `magnet:` URLs and local `.torrent` file URLs while rejecting unrelated URLs.
- `MacOSApplicationDelegate` handles reopen behavior, queues file/URL opens delivered before the SwiftUI window installs its handler, and clears queued platform state on termination.
- `AppRuntimeCoordinator` owns app-lifetime startup, watched-folder import, status polling, platform re-application, and external-open handler installation so those tasks do not stop just because a window view disappears.

Behavior retained:

- The app advertises `magnet:` URL handling and `.torrent` document handling in the built bundle.
- External magnets and torrent files open into the existing Add Torrent Link sheet with the current save path/category/tag/start-paused defaults.
- Duplicate external-open delivery for the same pending source does not reset the current add-link sheet state.
- Dock badge and menu bar speed text use current transfer rates when their preferences are enabled.
- Sleep inhibition defaults off, matching upstream qBittorrent's preference default, and when enabled is driven by torrent state for downloading, queued, stalled, uploading/seeding, checking, moving, and metadata states rather than raw rates.
- Notifications are preference-gated, check current authorization, request permission only when needed, and record denied/request/delivery failures instead of silently swallowing errors.
- Reopen behavior raises visible app windows without creating duplicate windows.
- Platform updates run from an app-owned coordinator and re-apply periodically from the detailed torrent-state input, so state-only transitions that leave `SessionSummary` unchanged still update Dock/menu/sleep state.

Behavior intentionally dropped or deferred:

- DBus, Windows, Linux tray, KDE workarounds, Windows startup, and other cross-platform platform branches are dropped for this macOS-only app.
- Default-app registration forcing is not automated; the bundle declares supported URL/document types and leaves final handler choice to Launch Services/user settings.
- Program updater and notarized distribution policy remain deferred to the packaging/distribution checklist item.
- Notification UI for reviewing delivery failures is deferred; failures are retained in platform runtime state for tests and future diagnostics.
- Separate upstream sleep preferences for downloading and seeding are represented by one Swift macOS integration toggle in this slice.

Tests added or updated:

- `MacOSPlatformIntegrationServiceTests`
- `ExternalTorrentOpenRouterTests`
- `MacOSApplicationDelegateTests`
- `AppRuntimeCoordinatorTests`
- `AppBundleMetadataTests`
- `AppEnvironmentTests.environmentWiresMacOSPlatformIntegrationService`
- `MainWindowViewModelTests.externalMagnetOpenPrefillsAddLinkSheet`
- `MainWindowViewModelTests.externalTorrentFileOpenPrefillsAddLinkSheet`
- `MainWindowViewModelTests.duplicateExternalOpenDoesNotResetPresentedAddLinkSheet`
- `MainWindowViewModelTests.platformIntegrationAppliesLatestSummaryAndPreferences`
- `MainWindowViewModelTests.platformIntegrationUsesTorrentStateWhenSummaryDoesNotChange`
- `MainWindowViewModelTests.torrentCompletionSendsOnePlatformNotification`
- `FeatureFallbackServicesTests.statisticsAndPlatformServicesDeriveRuntimeState`

Verification:

- Focused verification passed with:

  ```sh
  xcodebuild test -project QBTSwift.xcodeproj -scheme QBTSwift -destination 'platform=macOS,arch=arm64' -derivedDataPath build/DerivedData -only-testing:QBTSwiftTests/AppRuntimeCoordinatorTests -only-testing:QBTSwiftTests/MacOSApplicationDelegateTests -only-testing:QBTSwiftTests/MacOSPlatformIntegrationServiceTests -only-testing:QBTSwiftTests/MainWindowViewModelTests/platformIntegrationUsesTorrentStateWhenSummaryDoesNotChange -only-testing:QBTSwiftTests/MainWindowViewModelTests/platformIntegrationAppliesLatestSummaryAndPreferences
  ```

  Result bundle: `build/DerivedData/Logs/Test/Test-QBTSwift-2026.04.30_23-35-37-+0800.xcresult`.

- Full verification passed with:

  ```sh
  xcodebuild test -project QBTSwift.xcodeproj -scheme QBTSwift -destination 'platform=macOS,arch=arm64' -derivedDataPath build/DerivedData
  ```

  Result bundle: `build/DerivedData/Logs/Test/Test-QBTSwift-2026.04.30_23-36-15-+0800.xcresult`.

- `./script/build_and_run.sh --verify` built and launched the app from the macOS entry point.
- `PlistBuddy` inspection of the built app confirmed `CFBundleURLTypes` includes `magnet`, `CFBundleDocumentTypes` includes `org.bittorrent.torrent`, and `UTImportedTypeDeclarations` declares `org.bittorrent.torrent`.
- Computer Use confirmed the macOS Settings pane exposes Show notifications, Show Dock badge, Show menu bar speed item, and Prevent sleep while transfers are active; the sleep toggle defaults off.
- Computer Use confirmed running-app magnet and `.torrent` file opens present the Add Torrent Link sheet prefilled with the external source and `Ready to add external torrent.`
- Computer Use confirmed a cold-launch magnet open starts the app directly into the prefilled Add Torrent Link sheet.
- `pmset -g assertions` after launch and after quit showed no QBTSwift `PreventUserIdleSystemSleep` assertion while the sleep-prevention preference was off.
- Final read-only reviewer pass reported no blocking issues remain after moving platform/status tasks to `AppRuntimeCoordinator` and covering the state-only sleep transition.
