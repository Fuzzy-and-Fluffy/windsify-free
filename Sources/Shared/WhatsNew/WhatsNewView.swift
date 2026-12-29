import SwiftUI

struct WhatsNewView<Control, Content: View>: View {
    let history: ReleaseHistory
    let automatic: Bool
    let entries: [ReleaseEntry<Control>]
    @ViewBuilder var controls: (Control) -> Content
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("What’s New").font(.largeTitle.bold()).accessibilityAddTraits(.isHeader)
            if entries.isEmpty {
                Text("No new features in this version.").foregroundStyle(.secondary)
            }
            ForEach(entries) { entry in
                VStack(alignment: .leading, spacing: 12) {
                    Text(verbatim: entry.title).font(.headline).accessibilityAddTraits(.isHeader)
                    if let detail = entry.detail { Text(verbatim: detail) }
                    if let control = entry.control { controls(control) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background(.quaternary, in: RoundedRectangle(cornerRadius: 12))
            }
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
        }
        .toggleStyle(.switch)
        .fixedSize(horizontal: false, vertical: true)
        .padding(24)
        .frame(width: 520)
        .onAppear { recordIfPresented() }
        .onChange(of: entries.isEmpty) { recordIfPresented() }
        .onExitCommand { dismiss() }
    }

    private func recordIfPresented() {
        if automatic && !entries.isEmpty { history.record() }
    }
}
