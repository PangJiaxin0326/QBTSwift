import Foundation
import SwiftData

struct PersistenceConfiguration: Equatable, Sendable {
    var storesInMemoryOnly: Bool

    static let appDefault = PersistenceConfiguration(storesInMemoryOnly: false)
    static let inMemory = PersistenceConfiguration(storesInMemoryOnly: true)

    static func makeModelContainer(configuration: PersistenceConfiguration) throws -> ModelContainer {
        let schema = Schema([
            DownloadRecord.self
        ])
        let modelConfiguration = ModelConfiguration(
            schema: schema,
            isStoredInMemoryOnly: configuration.storesInMemoryOnly
        )

        return try ModelContainer(for: schema, configurations: [modelConfiguration])
    }
}
