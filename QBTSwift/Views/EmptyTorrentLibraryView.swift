import SwiftUI

struct EmptyTorrentLibraryView: View {
    var onAddFile: () -> Void
    var onAddLink: () -> Void

    var body: some View {
        ContentUnavailableView {
            Label("No Torrents", systemImage: "tray")
        } description: {
            Text("Add a torrent file or magnet link to begin.")
        } actions: {
            HStack {
                Button {
                    onAddFile()
                } label: {
                    Label("Add File", systemImage: "plus")
                }

                Button {
                    onAddLink()
                } label: {
                    Label("Add Link", systemImage: "link.badge.plus")
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
