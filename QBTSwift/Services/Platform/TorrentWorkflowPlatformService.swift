import Foundation

@MainActor
protocol TorrentWorkflowPlatformServicing {
    func copyToPasteboard(_ text: String)
    func openFileURL(_ url: URL)
}

/// Platform-neutral factory for the default workflow service so call sites
/// (e.g. `MainWindowViewModel`) don't need their own `#if os(...)` seams.
@MainActor
enum DefaultTorrentWorkflowPlatformService {
    static func make() -> any TorrentWorkflowPlatformServicing {
        #if os(macOS)
        MacTorrentWorkflowPlatformService()
        #else
        UIKitTorrentWorkflowPlatformService()
        #endif
    }
}

#if os(macOS)
import AppKit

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
#elseif os(iOS)
import UIKit

@MainActor
struct UIKitTorrentWorkflowPlatformService: TorrentWorkflowPlatformServicing {
    func copyToPasteboard(_ text: String) {
        UIPasteboard.general.string = text
    }

    func openFileURL(_ url: URL) {
        // On iOS, `.torrent` files and external URLs are handed to the system,
        // which routes them to a capable app (or the share sheet).
        UIApplication.shared.open(url)
    }
}
#endif
