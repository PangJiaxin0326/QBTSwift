# Foundation Inventory

Describes the foundational app-lifecycle and support code that exists today. QBTSwift is scoped solely to downloading torrents and magnets; only the foundation surface needed for that flow is implemented.

## Implemented

- `AppDirectories`: resolves the default downloads directory (with a temporary-directory fallback).
- `SettingsStore`: actor-backed typed settings storage used by preferences persistence.
- `AppLogService`: bounded in-memory app log actor with severity, timestamps, and incremental fetch (`append` / `entries`).
- `AppRuntimeCoordinator`: `@MainActor` startup/lifetime coordinator that sequences session-settings apply, status polling, watched-folder imports, platform re-application, and external-open handler installation.
- `MacOSApplicationDelegate`: queues cold-launch `magnet:`/`.torrent` open requests until the torrent services exist, then flushes them.

## Tests

- Settings store round-trips typed values and tracks save/flush.
- App log service bounds entry count and returns incremental entries after a given id.
- App startup/runtime coordination is covered through `AppRuntimeCoordinatorTests` and `MacOSApplicationDelegateTests`.
