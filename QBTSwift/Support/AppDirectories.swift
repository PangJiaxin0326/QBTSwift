import Foundation

enum AppDirectories {
    static func defaultDownloadsDirectory() throws -> URL {
        // The iOS app sandbox has no user Downloads folder; downloads live in the
        // app's Documents directory (exposed via Files.app when file sharing is on).
        #if os(macOS)
        let searchPathDirectory: FileManager.SearchPathDirectory = .downloadsDirectory
        #else
        let searchPathDirectory: FileManager.SearchPathDirectory = .documentDirectory
        #endif

        let directory = try FileManager.default.url(
            for: searchPathDirectory,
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
