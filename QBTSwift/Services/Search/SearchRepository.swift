import Foundation

@MainActor
final class SearchRepository {
    private let store: SettingsStore
    private let userDefaults: UserDefaults?
    private let defaultSnapshotProvider: @Sendable () -> SearchSessionSnapshot
    private let encoder = JSONEncoder()
    private let decoder = JSONDecoder()

    init(
        store: SettingsStore = SettingsStore(),
        userDefaults: UserDefaults? = nil,
        defaultSnapshotProvider: @escaping @Sendable () -> SearchSessionSnapshot = { .empty }
    ) {
        self.store = store
        self.userDefaults = userDefaults
        self.defaultSnapshotProvider = defaultSnapshotProvider
        encoder.dateEncodingStrategy = .iso8601
        decoder.dateDecodingStrategy = .iso8601
    }

    func load() async -> SearchSessionSnapshot {
        guard
            let string = await string(forKey: Keys.sessionSnapshot),
            let data = string.data(using: .utf8),
            let snapshot = try? decoder.decode(SearchSessionSnapshot.self, from: data)
        else {
            return defaultSnapshotProvider()
        }

        return snapshot
    }

    func save(_ snapshot: SearchSessionSnapshot) async {
        guard
            let data = try? encoder.encode(snapshot),
            let string = String(data: data, encoding: .utf8)
        else {
            return
        }

        await store.set(string, forKey: Keys.sessionSnapshot)
        await store.save()
        userDefaults?.set(string, forKey: Keys.sessionSnapshot)
    }

    func reset() async -> SearchSessionSnapshot {
        let snapshot = defaultSnapshotProvider()
        await save(snapshot)
        return snapshot
    }

    private func string(forKey key: String) async -> String? {
        if let userDefaults, userDefaults.object(forKey: key) != nil {
            return userDefaults.string(forKey: key)
        }

        return await store.string(forKey: key)
    }

    private enum Keys {
        static let sessionSnapshot = "search.sessionSnapshot"
    }
}
