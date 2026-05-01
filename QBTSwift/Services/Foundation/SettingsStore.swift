import Foundation

enum SettingsValue: Equatable, Sendable {
    case string(String)
    case bool(Bool)
    case int(Int)
    case double(Double)
}

actor SettingsStore {
    private var values: [String: SettingsValue]
    private var dirtyKeys: Set<String> = []

    init(values: [String: SettingsValue] = [:]) {
        self.values = values
    }

    var isDirty: Bool {
        dirtyKeys.isEmpty == false
    }

    var dirtyKeyCount: Int {
        dirtyKeys.count
    }

    func value(forKey key: String) -> SettingsValue? {
        values[key]
    }

    func string(forKey key: String) -> String? {
        guard case let .string(value) = values[key] else {
            return nil
        }

        return value
    }

    func bool(forKey key: String) -> Bool? {
        guard case let .bool(value) = values[key] else {
            return nil
        }

        return value
    }

    func int(forKey key: String) -> Int? {
        guard case let .int(value) = values[key] else {
            return nil
        }

        return value
    }

    func double(forKey key: String) -> Double? {
        guard case let .double(value) = values[key] else {
            return nil
        }

        return value
    }

    func set(_ value: String, forKey key: String) {
        set(.string(value), forKey: key)
    }

    func set(_ value: Bool, forKey key: String) {
        set(.bool(value), forKey: key)
    }

    func set(_ value: Int, forKey key: String) {
        set(.int(value), forKey: key)
    }

    func set(_ value: Double, forKey key: String) {
        set(.double(value), forKey: key)
    }

    func set(_ value: SettingsValue, forKey key: String) {
        guard values[key] != value else {
            return
        }

        values[key] = value
        dirtyKeys.insert(key)
    }

    func removeValue(forKey key: String) {
        guard values.removeValue(forKey: key) != nil else {
            return
        }

        dirtyKeys.insert(key)
    }

    func save() {
        dirtyKeys.removeAll()
    }

    func snapshot() -> [String: SettingsValue] {
        values
    }
}
