import Foundation

enum AppLogLevel: String, CaseIterable, Sendable {
    case debug
    case info
    case notice
    case warning
    case error

    var displayName: String {
        switch self {
        case .debug:
            "Debug"
        case .info:
            "Info"
        case .notice:
            "Notice"
        case .warning:
            "Warning"
        case .error:
            "Error"
        }
    }
}

struct AppLogEntry: Identifiable, Equatable, Sendable {
    typealias ID = Int

    let id: ID
    let timestamp: Date
    let level: AppLogLevel
    let message: String
    let subsystem: String?
}

enum AppLogEvent: Equatable, Sendable {
    case appended(AppLogEntry)
    case cleared
}

actor AppLogService {
    private let maximumEntryCount: Int
    private var nextEntryID: AppLogEntry.ID = 1
    private var entriesStorage: [AppLogEntry] = []
    private var continuations: [UUID: AsyncStream<AppLogEvent>.Continuation] = [:]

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

        let event = AppLogEvent.appended(entry)
        for continuation in continuations.values {
            continuation.yield(event)
        }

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

    func clear() {
        guard entriesStorage.isEmpty == false else {
            return
        }

        entriesStorage.removeAll()
        for continuation in continuations.values {
            continuation.yield(.cleared)
        }
    }

    func events(
        bufferingPolicy: AsyncStream<AppLogEvent>.Continuation.BufferingPolicy = .bufferingNewest(100)
    ) -> AsyncStream<AppLogEvent> {
        let subscriberID = UUID()
        let (stream, continuation) = AsyncStream.makeStream(
            of: AppLogEvent.self,
            bufferingPolicy: bufferingPolicy
        )

        continuation.onTermination = { [weak self] _ in
            Task {
                await self?.removeContinuation(withID: subscriberID)
            }
        }

        continuations[subscriberID] = continuation
        return stream
    }

    func finishEventStreams() {
        for continuation in continuations.values {
            continuation.finish()
        }
        continuations.removeAll()
    }

    var eventSubscriberCount: Int {
        continuations.count
    }

    private func removeContinuation(withID subscriberID: UUID) {
        continuations.removeValue(forKey: subscriberID)
    }

    private func trimEntriesIfNeeded() {
        guard entriesStorage.count > maximumEntryCount else {
            return
        }

        entriesStorage.removeFirst(entriesStorage.count - maximumEntryCount)
    }
}
