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

    @Test func streamReceivesAppendedEvents() async throws {
        let logService = AppLogService()
        let stream = await logService.events()
        var iterator = stream.makeAsyncIterator()

        let entry = await logService.append("Magnet queued", level: .debug, subsystem: "AddTorrent")
        let event = try #require(await iterator.next())

        #expect(event == .appended(entry))
    }

    @Test func finishingStreamsEndsIteration() async {
        let logService = AppLogService()
        let stream = await logService.events()
        var iterator = stream.makeAsyncIterator()

        await logService.finishEventStreams()

        let nextEvent = await iterator.next()

        #expect(nextEvent == nil)
        #expect(await logService.eventSubscriberCount == 0)
    }

    @Test func clearRemovesEntriesAndBroadcastsEvent() async throws {
        let logService = AppLogService()
        let stream = await logService.events()
        var iterator = stream.makeAsyncIterator()

        _ = await logService.append("Disk warning", level: .warning)
        _ = try #require(await iterator.next())

        await logService.clear()
        let event = try #require(await iterator.next())

        #expect(event == .cleared)
        #expect(await logService.entries().isEmpty)
    }
}
