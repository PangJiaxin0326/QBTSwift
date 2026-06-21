import Foundation

enum AppLogLevel: String, Sendable {
    case debug
    case info
    case notice
    case warning
    case error
}

struct AppLogEntry: Identifiable, Equatable, Sendable {
    typealias ID = Int

    let id: ID
    let timestamp: Date
    let level: AppLogLevel
    let message: String
    let subsystem: String?
}

actor AppLogService {
    private let maximumEntryCount: Int
    private var nextEntryID: AppLogEntry.ID = 1
    private var entriesStorage: [AppLogEntry] = []

    init(maximumEntryCount: Int = 1_000) {
        self.maximumEntryCount = max(1, maximumEntryCount)
    }

    @discardableResult
    func append(
        _ message: String,
        level: AppLogLevel = .info,
        subsystem: String? = nil,
        timestamp: Date = .now
    ) -> AppLogEntry {
        let entry = AppLogEntry(
            id: nextEntryID,
            timestamp: timestamp,
            level: level,
            message: message,
            subsystem: subsystem
        )
        nextEntryID += 1

        entriesStorage.append(entry)
        trimEntriesIfNeeded()

        return entry
    }

    func entries(after entryID: AppLogEntry.ID? = nil, limit: Int? = nil) -> [AppLogEntry] {
        let filteredEntries: [AppLogEntry]
        if let entryID {
            filteredEntries = entriesStorage.filter { $0.id > entryID }
        } else {
            filteredEntries = entriesStorage
        }

        guard let limit else {
            return filteredEntries
        }

        return Array(filteredEntries.suffix(max(0, limit)))
    }

    private func trimEntriesIfNeeded() {
        guard entriesStorage.count > maximumEntryCount else {
            return
        }

        entriesStorage.removeFirst(entriesStorage.count - maximumEntryCount)
    }
}
