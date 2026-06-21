import Foundation

enum AppDirectories {
    static func defaultDownloadsDirectory() throws -> URL {
        let directory = try FileManager.default.url(
            for: .downloadsDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        )
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    static func defaultDownloadsDirectoryOrTemporary() -> URL {
        (try? defaultDownloadsDirectory()) ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
    }
}
