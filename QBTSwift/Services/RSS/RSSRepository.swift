import Foundation

@MainActor
final class RSSRepository {
    private let store: SettingsStore
    private let userDefaults: UserDefaults?
    private let defaultSnapshotProvider: @Sendable () -> RSSLibrarySnapshot
    private let defaultAutoDownloadStateProvider: @Sendable () -> RSSAutoDownloadState
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(
        store: SettingsStore = SettingsStore(),
        userDefaults: UserDefaults? = nil,
        defaultSnapshotProvider: @escaping @Sendable () -> RSSLibrarySnapshot = { .empty },
        defaultAutoDownloadStateProvider: @escaping @Sendable () -> RSSAutoDownloadState = { .defaults }
    ) {
        self.store = store
        self.userDefaults = userDefaults
        self.defaultSnapshotProvider = defaultSnapshotProvider
        self.defaultAutoDownloadStateProvider = defaultAutoDownloadStateProvider
        encoder.dateEncodingStrategy = .iso8601
        decoder.dateDecodingStrategy = .iso8601
    }

    func load() async -> RSSLibrarySnapshot {
        guard
            let string = await string(forKey: Keys.librarySnapshot),
            let data = string.data(using: .utf8),
            let snapshot = try? decoder.decode(RSSLibrarySnapshot.self, from: data)
        else {
            return defaultSnapshotProvider()
        }

        return snapshot
    }

    func save(_ snapshot: RSSLibrarySnapshot) async {
        guard let string = Self.jsonString(from: snapshot, encoder: encoder) else {
            return
        }

        await store.set(string, forKey: Keys.librarySnapshot)
        await store.save()
        userDefaults?.set(string, forKey: Keys.librarySnapshot)
    }

    func reset() async -> RSSLibrarySnapshot {
        let snapshot = defaultSnapshotProvider()
        await save(snapshot)
        return snapshot
    }

    func loadAutoDownloadState() async -> RSSAutoDownloadState {
        guard
            let string = await string(forKey: Keys.autoDownloadState),
            let data = string.data(using: .utf8),
            let state = try? decoder.decode(RSSAutoDownloadState.self, from: data)
        else {
            return defaultAutoDownloadStateProvider()
        }

        return RSSAutoDownloadState(
            isProcessingEnabled: state.isProcessingEnabled,
            rules: state.rules.sortedByPriority()
        )
    }

    func saveAutoDownloadState(_ state: RSSAutoDownloadState) async {
        let normalizedState = RSSAutoDownloadState(
            isProcessingEnabled: state.isProcessingEnabled,
            rules: state.rules.sortedByPriority()
        )
        guard let string = Self.jsonString(from: normalizedState, encoder: encoder) else {
            return
        }

        await store.set(string, forKey: Keys.autoDownloadState)
        await store.save()
        userDefaults?.set(string, forKey: Keys.autoDownloadState)
    }

    func resetAutoDownloadState() async -> RSSAutoDownloadState {
        let state = defaultAutoDownloadStateProvider()
        await saveAutoDownloadState(state)
        return state
    }

    private func string(forKey key: String) async -> String? {
        if let userDefaults, userDefaults.object(forKey: key) != nil {
            return userDefaults.string(forKey: key)
        }

        return await store.string(forKey: key)
    }

    private static func jsonString<Value: Encodable>(from snapshot: Value, encoder: JSONEncoder) -> String? {
        guard
            let data = try? encoder.encode(snapshot),
            let string = String(data: data, encoding: .utf8)
        else {
            return nil
        }

        return string
    }

    private enum Keys {
        static let librarySnapshot = "rss.librarySnapshot"
        static let autoDownloadState = "rss.autoDownloadState"
    }
}
