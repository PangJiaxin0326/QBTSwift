# Foundation Inventory

Inspected upstream paths:

- `qBittorrent/src/app/main.cpp`
- `qBittorrent/src/app/application.cpp`
- `qBittorrent/src/app/application.h`
- `qBittorrent/src/app/cmdoptions.cpp`
- `qBittorrent/src/app/cmdoptions.h`
- `qBittorrent/src/app/applicationinstancemanager.cpp`
- `qBittorrent/src/app/qtlocalpeer/qtlocalpeer.cpp`
- `qBittorrent/src/app/legalnotice.cpp`
- `qBittorrent/src/app/signalhandler.cpp`
- `qBittorrent/src/app/filelogger.cpp`
- `qBittorrent/src/app/upgrade.cpp`
- `qBittorrent/src/base/logger.cpp`
- `qBittorrent/src/base/profile.cpp`
- `qBittorrent/src/base/profile_p.cpp`
- `qBittorrent/src/base/settingsstorage.cpp`

Retain:

- Startup sequencing: launch options, logging, profile directories, single-instance coordination, settings, migration/defaults, service assembly.
- Profile concepts for cache, config, data, and downloads directories.
- Typed settings store with dirty tracking and explicit save/flush.
- Bounded in-memory app log with severity, timestamps, incremental fetch, and UI subscription stream.
- Optional file log sink with rotation and cleanup.
- Queued file/magnet open requests until torrent services exist.
- Legal notice acceptance state and idempotent shutdown cleanup.

Drop or defer:

- Drop Windows, Linux, daemon, console-only, and Qt-specific app paths.
- Defer SMTP, autorun commands, session restore, recursive torrent download, auto-shutdown actions, full settings migration, and Python path adjustment. _(WebUI, RSS, and search were evaluated and removed in cleanup iteration 1; QBTSwift is scoped solely to downloading torrents and magnets.)_

Recommended Swift contracts:

- `LaunchOptionsParser`
- `ProfileDirectoryProvider`
- `SettingsStore` actor
- `AppLogService` actor
- `FileLogSink`
- `SingleInstanceCoordinator`
- `LegalNoticeStore`
- `MigrationService`
- `@MainActor AppStartupCoordinator`
