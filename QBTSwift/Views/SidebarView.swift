import SwiftUI

struct SidebarView: View {
    let filters: [SidebarFilter]
    let summary: SessionSummary
    @Binding var selection: SidebarFilter.ID
    var onOpenSettings: () -> Void = {}

    // iOS's single-selection `List` requires an optional binding; this wrapper
    // adapts the non-optional model selection and works on both platforms.
    private var optionalSelection: Binding<SidebarFilter.ID?> {
        Binding(
            get: { selection },
            set: { newValue in
                if let newValue {
                    selection = newValue
                }
            }
        )
    }

    var body: some View {
        List(selection: optionalSelection) {
            ForEach(sectionNames, id: \.self) { section in
                Section(section) {
                    ForEach(filters.filter { $0.section == section }) { filter in
                        Label(filter.title, systemImage: filter.systemImage)
                            .badge(filter.count)
                            .tag(filter.id)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("QBTSwift")
        .safeAreaInset(edge: .bottom) {
            HStack(spacing: 14) {
                Label(TransferFormatters.rate(summary.downloadRateBytesPerSecond), systemImage: "arrow.down")
                    .foregroundStyle(.blue)

                Label(TransferFormatters.rate(summary.uploadRateBytesPerSecond), systemImage: "arrow.up")
                    .foregroundStyle(.green)

                Spacer()

                #if os(macOS)
                SettingsLink {
                    Image(systemName: "gearshape")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Settings")
                #else
                Button(action: onOpenSettings) {
                    Image(systemName: "gearshape")
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Settings")
                #endif
            }
            .font(.caption.weight(.semibold))
            .monospacedDigit()
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.bar)
        }
    }

    private var sectionNames: [String] {
        let preferredOrder = ["Status", "Categories", "Tags"]
        let presentSections = Set(filters.map(\.section))
        let orderedSections = preferredOrder.filter { presentSections.contains($0) }
        let remainingSections = presentSections.subtracting(preferredOrder).sorted()
        return orderedSections + remainingSections
    }
}
