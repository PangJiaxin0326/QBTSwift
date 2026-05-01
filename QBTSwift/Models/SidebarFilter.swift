import Foundation

struct SidebarFilter: Identifiable, Hashable, Sendable {
    enum Kind: Hashable, Sendable {
        case all
        case downloading
        case seeding
        case completed
        case running
        case stopped
        case paused
        case active
        case inactive
        case stalled
        case stalledUploading
        case stalledDownloading
        case checking
        case moving
        case errored
        case uncategorized
        case category(String)
        case untagged
        case tag(String)
    }

    let section: String
    let kind: Kind
    let title: String
    let systemImage: String
    let count: Int

    var id: Kind { kind }

    init(
        section: String = "Status",
        kind: Kind,
        title: String,
        systemImage: String,
        count: Int
    ) {
        self.section = section
        self.kind = kind
        self.title = title
        self.systemImage = systemImage
        self.count = count
    }
}
