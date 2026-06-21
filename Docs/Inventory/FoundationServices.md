# Foundation Services Inventory

Inspected upstream references:

- `qBittorrent/src/base/logger.cpp`
- `qBittorrent/src/app/filelogger.cpp`
- `qBittorrent/src/base/settingsstorage.cpp`
- `qBittorrent/src/base/preferences.cpp`
- `qBittorrent/src/base/preferences.h`

Swift target module:

- `QBTSwift/Services/Foundation/AppLogService.swift`
- `QBTSwift/Services/Foundation/SettingsStore.swift`

Swift contracts introduced:

- `AppLogService` actor with bounded in-memory entries, monotonic entry IDs, incremental fetch by cursor, and `AsyncStream<AppLogEvent>` append/clear notifications.
- `SettingsStore` actor with typed `String`, `Bool`, `Int`, and `Double` values, explicit removal, dirty-key tracking, and in-memory `save()` dirty-state clearing.

Behavior retained:

- Logs are kept in insertion order and trimmed to a configured maximum.
- Consumers can fetch only entries appended after the last ID they saw.
- Log consumers can subscribe to append/clear events and streams can be finished during shutdown.
- The main app dependency container wires the log service into the main-window flow. _(The Logs & Statistics view that also consumed it was removed in cleanup iteration 1; `AppLogService` is retained for core download/transfer logging.)_
- Settings reads are type-specific and do not coerce between stored value kinds.
- Settings only become dirty when a value actually changes or an existing key is removed.

Behavior intentionally dropped as legacy or out of scope:

- Qt signal delivery, file-backed log rotation, and cross-platform log paths.
- INI/QSettings compatibility and migration paths.
- SwiftData persistence for settings.

Tests added:

- `QBTSwiftTests/Foundation/AppLogServiceTests.swift`
- `QBTSwiftTests/Foundation/SettingsStoreTests.swift`

Deferred:

- Durable settings persistence.
- File log sinks and rotation.
- Persistent diagnostics export files.
