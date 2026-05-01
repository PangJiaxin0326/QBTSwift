import SwiftUI

struct EmptyTorrentLibraryView: View {
    var body: some View {
        ContentUnavailableView {
            Label("No Torrents", systemImage: "tray")
        } description: {
            Text("Add a torrent file or magnet link to begin.")
        } actions: {
            HStack {
                Button {} label: {
                    Label("Add File", systemImage: "plus")
                }

                Button {} label: {
                    Label("Add Link", systemImage: "link.badge.plus")
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
