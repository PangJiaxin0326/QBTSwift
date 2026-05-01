# RSS Inventory

Inspected upstream paths:

- `qBittorrent/src/base/rss/rss_session.h`
- `qBittorrent/src/base/rss/rss_session.cpp`
- `qBittorrent/src/base/rss/rss_item.h`
- `qBittorrent/src/base/rss/rss_item.cpp`
- `qBittorrent/src/base/rss/rss_folder.h`
- `qBittorrent/src/base/rss/rss_folder.cpp`
- `qBittorrent/src/base/rss/rss_feed.h`
- `qBittorrent/src/base/rss/rss_feed.cpp`
- `qBittorrent/src/base/rss/rss_article.h`
- `qBittorrent/src/base/rss/rss_article.cpp`
- `qBittorrent/src/base/rss/rss_parser.h`
- `qBittorrent/src/base/rss/rss_parser.cpp`
- `qBittorrent/src/base/rss/feed_serializer.*`
- `qBittorrent/src/base/rss/rss_autodownloader.*`
- `qBittorrent/src/base/rss/rss_autodownloadrule.*`
- `qBittorrent/src/gui/rss/*`

Retain:

- Feed tree model with folders, feeds, unique feed IDs, display names, URL lookup, add/move/remove operations, and unread counts that aggregate through folders.
- Feed refresh controls: global enable, global refresh interval, per-feed refresh interval, per-host fetch delay, loading/error state, and manual refresh.
- RSS and Atom parsing for title, author, date, description/content, link, GUID, torrent enclosure URL, and magnet links.
- Article persistence by feed, read/unread state, newest-first article lists, and max-articles-per-feed trimming.
- Feed configuration persistence as a tree-shaped document, with room for per-feed data files if SwiftData is not used for article storage.
- RSS UI concepts: feed sidebar, article list, article preview, unread-only/filter controls, add/edit feed dialog, context menus, refresh all/selected, mark read, and download selected torrent links.
- Auto-download rules: enabled flag, priority, affected feed URLs, must-contain, must-not-contain, regex/wildcard mode, episode filter, smart episode filter, ignore-days window, previously matched episodes, repack/proper policy, and add-torrent options.
- Import/export for RSS rules in a Swift-native JSON format, with compatibility for the qBittorrent-style keyed rule dictionaries used by existing profiles.

Drop or defer:

- Drop Qt tree/list widgets, Qt HTML browser behavior, Qt signal wiring, and legacy serialized UI state blobs.
- Defer legacy RSS settings/rule import unless migration from existing qBittorrent profiles becomes a goal.
- Defer custom feed icons/favicons if they complicate the first SwiftUI RSS slice.
- Defer WebUI/API exposure of RSS data.

Recommended Swift contracts:

- `RSSService`: actor owning feed tree mutations, refresh scheduling, and event streams.
- `RSSFeedRepository`: SwiftData or file-backed persistence for feeds, folders, articles, and read state.
- `RSSParser`: pure parser returning `RSSParsingResult` and `RSSArticleDraft` values.
- `RSSFeedFetcher`: async network fetcher with proxy/profile support and per-host throttling.
- `RSSRuleMatcher`: pure rule matching for article metadata.
- `RSSAutoDownloadService`: consumes new-article events and emits add-torrent requests.
- `RSSViewModel`: `@MainActor` sidebar/article/preview state and user intents.
- `RSSRuleEditorViewModel`: staged rule editing and validation.

Recommended tests:

- Path validation, parent/child moves, duplicate feed URL handling, and invalid destination errors.
- RSS and Atom fixtures parse torrent enclosures, magnet links, dates, authors, descriptions, and GUID fallbacks.
- Unread counts update when articles are added, marked read, and removed.
- Max-articles-per-feed trimming keeps the newest articles and preserves read state.
- Refresh scheduling honors global interval, per-feed override, processing disabled state, and fetch delay using a fake clock.
- Rule matching covers must/must-not tokens, regex mode, wildcard mode, episode ranges, smart episode duplicates, ignore days, and repack policy.
- Rule JSON import/export round-trips without losing add-torrent parameters.

Implemented Swift slice:

- Models live in `QBTSwift/Services/RSS/RSSModels.swift`: folders, subscriptions, library snapshots, articles with GUID/author/summary/torrent URL/read state, and the existing first-pass auto-download rule model.
- Parser support covers RSS and Atom-style entries, GUID/id fallback, author/creator/name, RSS and Atom links, typed torrent enclosures without requiring a `.torrent` suffix, magnet links, CDATA summaries, common HTML entities, nested summary/content text, and newest-first ordering.
- Persistence lives behind `RSSRepository`, using a compact Codable snapshot in the existing settings store/UserDefaults path as the nearest working fallback for this vertical slice. SwiftData-backed RSS article storage remains deferred to the later persistence/migration pass.
- Refresh lives behind `RSSFeedRefreshing` and `RSSFeedRefreshService`, using `NetworkDownloading` with RSS headers, proxy configuration, a 5 MB byte limit, disabled magnet redirects, read-state preservation, old-article retention, max-article trimming, and a view-model reentrancy guard.
- UI and app wiring live in `RSSViewModel`, `RSSView`, `MainWindowSection`, `AppNavigationActions`, `QBTSwiftCommands`, and `MainWindowViewModel`. The running app now exposes Transfers/RSS navigation, sidebar feed/folder/unread filters, article table/search/detail, add-feed and new-folder sheets, refresh, mark-read, and add-selected-article-to-transfers.
- Auto-downloader rules now live behind `RSSAutoDownloadRule`, `RSSAutoDownloadState`, `RSSAutoDownloadRuleFile`, and `RSSAutoDownloadService`, covering qBittorrent-style wildcard/regex matching, explicit feed scoping, priority-first matching, episode ranges, smart episode duplicate tracking, ignore-days cooldown, REPACK/PROPER policy, JSON import/export, and rule-specific add-torrent options.
- Rule import supports Swift-native `addOptions`, legacy qBittorrent top-level add fields, and modern qBittorrent `torrentParams` for `save_path`, `category`, `tags`, and `stopped`. Export/save rejects duplicate rule names instead of silently overwriting keyed JSON entries.
- `RSSViewModel` runs the auto-downloader after successful feed refreshes when enabled and from the manual Run Rules action. Successful matches flow into `MainWindowViewModel` through the same Swift-native add-torrent path as manual RSS adds, then mark the source article read and persist the updated rule/library state. Duplicate torrent add rejections are treated as consumed RSS articles, matching qBittorrent's repeat-attempt prevention.
- The running macOS app exposes a first native RSS Downloader sheet from the RSS toolbar with enable/disable state, rule creation/removal, matcher fields, feed scopes, add options, JSON import/export text, manual Run Rules, Save, and Close controls.

Current deferrals:

- Scheduled background refresh, per-host throttling, feed edit/move UI, native feed icons, SwiftData article entities, and qBittorrent profile import for RSS remain for later persistence/migration slices.
- Full Qt rule-manager parity, including profile migration UX, rule reordering affordances beyond numeric priority, and richer conflict/duplicate reporting, remains deferred until product direction asks for importing existing RSS automation setups.
- RSS WebUI/API exposure remains out of v1 scope per repository instructions.

Verification:

- Focused RSS verification passed with `xcodebuild test -project QBTSwift.xcodeproj -scheme QBTSwift -destination 'platform=macOS' -derivedDataPath build/DerivedData -only-testing:QBTSwiftTests/RSSParserTests -only-testing:QBTSwiftTests/RSSServiceTests -only-testing:QBTSwiftTests/RSSViewModelTests -only-testing:QBTSwiftTests/MainWindowViewModelTests/rssArticleAddUsesMainWindowTorrentWorkflowDefaults`; result bundle `build/DerivedData/Logs/Test/Test-QBTSwift-2026.04.30_20-02-53-+0800.xcresult`.
- Full verification passed with `xcodebuild test -project QBTSwift.xcodeproj -scheme QBTSwift -destination 'platform=macOS' -derivedDataPath build/DerivedData`; result bundle `build/DerivedData/Logs/Test/Test-QBTSwift-2026.04.30_20-03-02-+0800.xcresult`.
- `./script/build_and_run.sh --verify` built and launched `QBTSwift`.
- Computer Use verified the running app opens RSS with `Command-2`, shows All Feeds/Unread/Folders, article table columns, search, Add Feed/New Folder/Refresh toolbar actions, disabled Mark Read/Add Link without selection, add-feed and new-folder sheets, and returns to Transfers with `Command-1`.
- Focused RSS Auto Downloader verification passed after reviewer fixes with `xcodebuild test -project QBTSwift.xcodeproj -scheme QBTSwift -destination 'platform=macOS' -derivedDataPath build/DerivedData -only-testing:QBTSwiftTests/RSSAutoDownloadRuleTests -only-testing:QBTSwiftTests/RSSAutoDownloadRepositoryAndServiceTests -only-testing:QBTSwiftTests/RSSAutoDownloadViewModelTests -only-testing:QBTSwiftTests/MainWindowViewModelTests/rssAutoDownloadArticleAddUsesRuleSpecificOptions -only-testing:QBTSwiftTests/FeatureFallbackServicesTests/rssParserAndAutoDownloadRuleMapMatchingArticlesToAddRequests`; result bundle `build/DerivedData/Logs/Test/Test-QBTSwift-2026.04.30_20-33-59-+0800.xcresult`.
- Full verification passed after reviewer fixes with `xcodebuild test -project QBTSwift.xcodeproj -scheme QBTSwift -destination 'platform=macOS' -derivedDataPath build/DerivedData`; result bundle `build/DerivedData/Logs/Test/Test-QBTSwift-2026.04.30_20-34-22-+0800.xcresult`.
- `./script/build_and_run.sh --verify` built and launched `QBTSwift`; `pgrep -x QBTSwift` confirmed process `1201`.
- Computer Use verified the running app opens RSS with `Command-2`, exposes the RSS Downloader toolbar action, presents the native downloader sheet with enable toggle, JSON import/export text, Import JSON, Export JSON, Run Rules, Save, and Close controls, closes the sheet, and returns to Transfers with `Command-1`.
- Read-only follow-up reviewer reported no blocking issues for the feed-scope, duplicate-add, `torrentParams`, or duplicate-rule-name fixes.
