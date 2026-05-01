import Foundation
import Testing
@testable import QBTSwift

struct AppDirectoriesTests {
    @Test func defaultDownloadsDirectoryUsesUserDownloadsFolder() throws {
        let expected = try FileManager.default.url(
            for: .downloadsDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )

        let actual = try AppDirectories.defaultDownloadsDirectory()

        #expect(actual.standardizedFileURL == expected.standardizedFileURL)
    }
}
