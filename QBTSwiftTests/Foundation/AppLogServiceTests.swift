import Foundation
import Testing
@testable import QBTSwift

struct AppLogServiceTests {
    @Test func incrementalFetchReturnsEntriesAfterCursor() async {
        let logService = AppLogService(maximumEntryCount: 10)

        let first = await logService.append("Started", level: .info)
        let second = await logService.append("Listening", level: .notice)
        let third = await logService.append("Disk warning", level: .warning)

        #expect(await logService.entries(after: first.id) == [second, third])
        #expect(await logService.entries(after: third.id).isEmpty)
    }

    @Test func boundedEntriesKeepMostRecentItems() async {
        let logService = AppLogService(maximumEntryCount: 2)

        _ = await logService.append("One")
        let second = await logService.append("Two")
        let third = await logService.append("Three")

        #expect(await logService.entries() == [second, third])
        #expect(await logService.entries(after: second.id) == [third])
    }
}
