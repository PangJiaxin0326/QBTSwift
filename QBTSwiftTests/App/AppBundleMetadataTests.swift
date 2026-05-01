import Foundation
import Testing

struct AppBundleMetadataTests {
    @Test func sourceInfoPlistDeclaresTorrentAndMagnetHandlers() throws {
        let plistURL = URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .appending(path: "QBTSwift/Info.plist")
        let data = try Data(contentsOf: plistURL)
        let plist = try #require(
            PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any]
        )

        let urlTypes = try #require(plist["CFBundleURLTypes"] as? [[String: Any]])
        #expect(urlTypes.contains { urlType in
            guard let schemes = urlType["CFBundleURLSchemes"] as? [String] else {
                return false
            }
            return schemes.contains("magnet")
        })

        let documentTypes = try #require(plist["CFBundleDocumentTypes"] as? [[String: Any]])
        #expect(documentTypes.contains { documentType in
            guard let contentTypes = documentType["LSItemContentTypes"] as? [String] else {
                return false
            }
            return contentTypes.contains("org.bittorrent.torrent")
        })

        let typeDeclarations = try #require(plist["UTImportedTypeDeclarations"] as? [[String: Any]])
        #expect(typeDeclarations.contains { declaration in
            declaration["UTTypeIdentifier"] as? String == "org.bittorrent.torrent"
        })
    }
}
