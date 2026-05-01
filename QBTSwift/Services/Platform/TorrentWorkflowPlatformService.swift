import AppKit
import Foundation

@MainActor
protocol TorrentWorkflowPlatformServicing {
    func copyToPasteboard(_ text: String)
    func openFileURL(_ url: URL)
}

@MainActor
struct MacTorrentWorkflowPlatformService: TorrentWorkflowPlatformServicing {
    func copyToPasteboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }

    func openFileURL(_ url: URL) {
        NSWorkspace.shared.open(url)
    }
}

