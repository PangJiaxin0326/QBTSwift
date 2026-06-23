import SwiftUI

/// A transient status strip. It renders only when there is something to say —
/// counts now live in the navigation subtitle and global speeds in the sidebar
/// footer, so this chrome recedes entirely when idle.
struct StatusBarView: View {
    let statusMessage: String?
    let errorMessage: String?

    init(statusMessage: String? = nil, errorMessage: String? = nil) {
        self.statusMessage = statusMessage
        self.errorMessage = errorMessage
    }

    var body: some View {
        if let errorMessage {
            strip(errorMessage, systemImage: "exclamationmark.triangle", tint: .red)
        } else if let statusMessage {
            strip(statusMessage, systemImage: "checkmark.circle", tint: .secondary)
        }
    }

    private func strip(_ message: String, systemImage: String, tint: Color) -> some View {
        Label(message, systemImage: systemImage)
            .font(.caption)
            .foregroundStyle(tint)
            .lineLimit(1)
            .truncationMode(.tail)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(.bar)
    }
}
