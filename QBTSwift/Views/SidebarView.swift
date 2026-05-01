import SwiftUI

struct SidebarView: View {
    let filters: [SidebarFilter]
    @Binding var selection: SidebarFilter.ID

    var body: some View {
        List(selection: $selection) {
            ForEach(sectionNames, id: \.self) { section in
                Section(section) {
                    ForEach(filters.filter { $0.section == section }) { filter in
                        SidebarFilterRow(filter: filter)
                            .tag(filter.id)
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .navigationTitle("QBTSwift")
    }

    private var sectionNames: [String] {
        let preferredOrder = ["Status", "Categories", "Tags"]
        let presentSections = Set(filters.map(\.section))
        let orderedSections = preferredOrder.filter { presentSections.contains($0) }
        let remainingSections = presentSections.subtracting(preferredOrder).sorted()
        return orderedSections + remainingSections
    }
}

private struct SidebarFilterRow: View {
    let filter: SidebarFilter

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: filter.systemImage)
                .foregroundStyle(.secondary)
                .frame(width: 16)

            Text(filter.title)
                .lineLimit(1)

            Spacer()

            Text(filter.count, format: .number)
                .font(.caption)
                .foregroundStyle(.secondary)
                .monospacedDigit()
        }
    }
}
