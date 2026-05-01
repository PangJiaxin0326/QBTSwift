# Search Inventory

Inspected upstream paths:

- `qBittorrent/src/base/search/searchpluginmanager.h`
- `qBittorrent/src/base/search/searchpluginmanager.cpp`
- `qBittorrent/src/base/search/searchhandler.h`
- `qBittorrent/src/base/search/searchhandler.cpp`
- `qBittorrent/src/base/search/searchdownloadhandler.h`
- `qBittorrent/src/base/search/searchdownloadhandler.cpp`
- `qBittorrent/src/gui/search/searchwidget.*`
- `qBittorrent/src/gui/search/searchjobwidget.*`
- `qBittorrent/src/gui/search/searchsortmodel.*`
- `qBittorrent/src/gui/search/pluginselectdialog.*`
- `qBittorrent/src/gui/search/pluginsourcedialog.*`
- `qBittorrent/src/searchengine/README.md`
- `qBittorrent/src/searchengine/nova3/*`

Retain:

- Plugin registry concepts: plugin ID, full display name, version, site URL, supported categories, icon path, enabled state, install/update/remove, and update checks.
- Category aggregation across selected plugins, including all plugins, enabled plugins, and explicit multi-plugin selection.
- Search job lifecycle with pattern, category, used plugins, active/cancelled/failed/finished states, timeout, and streaming result batches.
- Search result fields: file name, download URL, size in bytes, seeders, leechers, plugin/engine name, site URL, description link, and publication date.
- Result parsing compatibility for Nova pipe-delimited output where negative or invalid seed/leech counts become unknown.
- Search UI concepts: search input, category picker, plugin picker, tabbed jobs, status icons, stop/refresh tab, result table, result name filter, size/seed/leech filters, context actions, and search-to-add flow.
- Search history length, opened-tab restore, optional saved results, and disabled-plugin persistence.
- Python/Nova compatibility as an explicitly deferred adapter option behind Swift protocols, not as the core search model.

Drop or defer:

- Drop direct `QProcess`, Qt model/view, and widget-state persistence.
- Defer arbitrary Python plugin execution by current product policy because it carries packaging, sandboxing, update, and security policy decisions.
- Defer remote plugin update/install UX until product direction confirms Nova compatibility.
- Defer bundled Nova engine copying and Python executable discovery unless the compatibility adapter is selected.
- Defer WebUI/API search endpoints.

Recommended Swift contracts:

- `SearchPlugin`: value model for plugin metadata, categories, version, enabled state, and source.
- `SearchPluginRegistry`: actor for listing, enabling, installing, uninstalling, and checking plugin updates.
- `SearchProvider`: protocol that starts searches and downloads selected result payloads.
- `SearchJob`: async job handle exposing `AsyncStream<SearchJobEvent>`, cancellation, and current results.
- `SearchResult`: Swift value model matching the retained upstream fields.
- `SearchHistoryRepository`: durable bounded history store.
- `SearchSessionStore`: optional tab/result restoration store.
- `SearchViewModel` and `SearchJobViewModel`: `@MainActor` tab, filter, status, and command state.
- `SearchResultsFilter`: pure filtering/sorting for result tables.
- `SearchCompatibilityPolicy`: product policy describing which search-provider runtimes are allowed, which Nova capabilities are retained/deferred, and which blockers prevent execution.
- `SearchDownloadSource`: Swift-native handoff value for magnets, remote URLs, and local torrent files before search results enter the add-torrent flow.
- `NovaSearchProvider`: optional future compatibility adapter for Python/Nova.

Recommended tests:

- Nova output parser accepts complete lines, optional description/date fields, invalid counts, and names containing pipe characters after sanitization.
- Plugin enable/disable persists and changes category aggregation.
- Search history preserves insertion order, de-duplicates, and enforces configured length.
- Search job emits streaming results, timeout, cancellation, failure, and final states with a fake provider.
- Result filtering handles quoted phrases, multi-word terms, size ranges, seed ranges, leech ranges, and stable sorting.
- Session restore recreates tabs with or without saved results according to preferences.
- Search-to-add passes only Swift-native result/download data to the add-torrent flow.

Implemented Search MVP:

- Target modules: `QBTSwift/Services/Search`, `QBTSwift/ViewModels/SearchViewModel.swift`, `QBTSwift/Views/Search/SearchView.swift`, `QBTSwift/ViewModels/MainWindowViewModel.swift`, `QBTSwift/App/AppEnvironment.swift`, and `QBTSwift/App/QBTSwiftCommands.swift`.
- Public Swift surface introduced for this slice: `SearchPlugin`, `SearchPluginSource`, `SearchResult`, `SearchRequest`, `SearchJobSnapshot`, `SearchSessionSnapshot`, `SearchJobStatus`, `SearchResultFilter`, `SearchResultSort`, `SearchProviding`, actor `SearchService`, `StaticSearchProvider`, `SearchRepository`, and `SearchViewModel`.
- The live app uses `SearchService.defaultLive(policy: .current)` with a Swift-native sample provider so the Search screen is reachable and runnable without Python/Nova packaging.
- The Search screen is available from the main navigation and `Command-3`; it exposes query, category, plugin menu, search/stop/refresh/add actions, result text/seed/size filters, sort controls, a native results table, status text, and a job-history sidebar.
- Search-to-add flows through `MainWindowViewModel.addSearchResultToTransfers(_:)`, preserving the existing add-torrent boundary and passing only Swift-native magnet/download URL, display name, save path, category, tags, and start behavior.
- Search session state persists as a compact Codable snapshot through `SearchRepository`, using the same settings-store/UserDefaults fallback style as the current RSS slice.
- Reviewer follow-up fixes added safe MiB filter parsing, selected-plugin category aggregation, immediate running/cancelled job rows in the UI, and consistent job IDs across `SearchService.events(for:)` lifecycle events.

Implemented Nova/Python compatibility decision:

- Target modules: `QBTSwift/Services/Search/SearchCompatibilityPolicy.swift`, `QBTSwift/Services/Search/SearchService.swift`, `QBTSwift/ViewModels/SearchViewModel.swift`, `QBTSwift/ViewModels/MainWindowViewModel.swift`, `QBTSwift/Views/Search/SearchView.swift`, and `QBTSwift/App/AppEnvironment.swift`.
- The selected policy is Swift-native search providers only. `SearchCompatibilityPolicy.current` enables `.swiftNative`, disables `.novaPython`, and records retained capabilities, deferred capabilities, and blockers for Python packaging, sandboxed process execution, plugin trust/update policy, and process adapter contracts.
- `SearchService.defaultLive(policy:)` is the app-entry factory. Service plugin listing, provider selection, and download resolution all gate through `SearchCompatibilityPolicy`; Nova/Python and unknown/external runtimes are default-denied.
- `SearchDownloadSource` preserves a narrow Swift-native boundary for result handoff: magnets, remote torrent URLs, and local torrent files are resolved by providers before the main-window add-torrent pipeline consumes them.
- `SearchViewModel` surfaces the policy as `Swift-native search`, sanitizes restored plugin selections against currently enabled policy-visible providers, and falls back to enabled Swift-native providers when persisted Nova, external, stale, or disabled plugin IDs are restored.
- `SearchService.search(query:)` now reports cancellation as `CancellationError`, and `startSearch(_:)` checks cancellation before each provider invocation so a cancellation between providers does not start later network/process-backed providers.

Retained in the Nova/Python decision:

- qBittorrent's plugin/result/category concepts stay represented in Swift-native models.
- The architecture keeps a future Nova adapter possible behind `SearchProviding` and `resolveDownload(for:)` without exposing Python, process handles, or C++ details to SwiftUI, view models, persistence, or the main-window add flow.

Retained in the MVP:

- Plugin metadata, enabled-state filtering, category filtering, explicit plugin selection, bounded query history, job snapshots, failure/cancelled/finished statuses, result fields matching the upstream table surface, qBittorrent-style relevance sorting by seeders, unknown seed/leech/size ordering, quoted and multi-word result filtering, and search-to-add integration.

Deferred from the MVP:

- Nova/Python plugin execution, plugin install/update/remove UX, streaming process output, timeout policy, remote plugin feeds, plugin icons, multi-tab close/restore controls beyond the job-history list, WebUI/API search endpoints, and qBittorrent settings import for existing search plugins.
- Nova/Python remains deferred until product direction chooses a Python runtime packaging/discovery strategy, macOS sandbox/hardened-runtime process policy, plugin trust/signing/update consent model, proxy parity, and parser/process-runner contract.

Tests added:

- `QBTSwiftTests/Services/SearchTests.swift` covers result filtering/sorting, plugin/category selection, partial and total provider failure, no-enabled-provider errors, history/session snapshots, and repository persistence.
- `QBTSwiftTests/Services/SearchTests.swift` also covers lifecycle event job-ID consistency.
- `QBTSwiftTests/ViewModels/SearchViewModelTests.swift` covers SearchViewModel load/search/persist/add behavior, main-window search-result add defaults, selected-plugin category narrowing, overflow/negative/non-numeric MiB filter input, and visible running/cancelled jobs.
- `QBTSwiftTests/Services/SearchCompatibilityPolicyTests.swift` covers current policy selection, disabled Nova/Python execution, recorded retained/deferred capabilities and blockers, status lookup, allow-list behavior, and Codable round trip.
- `QBTSwiftTests/Services/SearchTests.swift` also covers default-live policy wiring, Nova and external/unknown runtime default-deny behavior, provider download-source resolution, `search(query:)` cancellation, and cancellation before later provider invocation.
- `QBTSwiftTests/ViewModels/SearchViewModelTests.swift` also covers restored Nova/stale plugin selection cleanup and disabled-plugin selection fallback to enabled Swift-native providers.
- `QBTSwiftTests/App/AppEnvironmentTests.swift` covers live app environment Search policy wiring.
- Existing fallback coverage still verifies `SearchService.search(query:)` compatibility.

Verification:

- Focused Search verification passed after reviewer fixes with `xcodebuild test -project QBTSwift.xcodeproj -scheme QBTSwift -destination 'platform=macOS' -derivedDataPath build/DerivedData -only-testing:QBTSwiftTests/SearchResultFilterTests -only-testing:QBTSwiftTests/SearchServiceTests -only-testing:QBTSwiftTests/SearchRepositoryTests -only-testing:QBTSwiftTests/SearchViewModelTests -only-testing:QBTSwiftTests/FeatureFallbackServicesTests/searchServiceFiltersSortsAndRecordsHistory -only-testing:QBTSwiftTests/AppEnvironmentTests`; result bundle `build/DerivedData/Logs/Test/Test-QBTSwift-2026.04.30_21-06-16-+0800.xcresult`.
- Full suite passed after reviewer fixes with `xcodebuild test -project QBTSwift.xcodeproj -scheme QBTSwift -destination 'platform=macOS' -derivedDataPath build/DerivedData`; result bundle `build/DerivedData/Logs/Test/Test-QBTSwift-2026.04.30_21-06-36-+0800.xcresult`.
- `./script/build_and_run.sh --verify` built and launched the macOS app; `pgrep -x QBTSwift` confirmed process `31529`.
- Computer Use verified `Command-3` opens Search, the sample provider returns persisted Ubuntu results and a fresh Fedora result, the job sidebar shows query/result counts, and Add Result imports the selected result into Transfers with status `Added search result to transfers.`
- Focused Nova/Python compatibility verification passed after policy hardening with `xcodebuild test -project QBTSwift.xcodeproj -scheme QBTSwift -destination 'platform=macOS' -derivedDataPath build/DerivedData -only-testing:QBTSwiftTests/SearchServiceTests -only-testing:QBTSwiftTests/SearchViewModelTests`; result bundle `build/DerivedData/Logs/Test/Test-QBTSwift-2026.04.30_21-36-44-+0800.xcresult`.
- Full Nova/Python compatibility verification passed with `xcodebuild test -project QBTSwift.xcodeproj -scheme QBTSwift -destination 'platform=macOS' -derivedDataPath build/DerivedData`; result bundle `build/DerivedData/Logs/Test/Test-QBTSwift-2026.04.30_21-37-13-+0800.xcresult`.
- `./script/build_and_run.sh --verify` built and launched the hardened app from the macOS entry point; `pgrep -x QBTSwift` confirmed process `56561`.
- Computer Use verified `Command-3` opens Search, the provider menu exposes only `Swift Sample`, the status strip reports `Swift-native search`, and a fresh Fedora query returns the expected Swift-native result.
- A process check with `pgrep -af 'nova2\\.py|nova2dl\\.py|python.*nova'` returned no matches while the app was running.
- Final read-only reviewer pass reported no blocking issues remain after the external/default-deny, stale/disabled plugin selection, and cancellation hardening fixes.
