import SwiftUI

/// The Scans segment: past scans and lookups, newest first.
struct TrackerScanList: View {
    @Environment(AppModel.self) private var model
    @Environment(\.layoutContext) private var layout
    var history: [ScanRecord]
    @Binding var selection: TrackerSelection?

    var body: some View {
        if history.isEmpty {
            Section {
                TrackerEmptyHeader(
                    title: "No scans yet",
                    message: "Items you scan or look up are kept here.",
                    symbol: "clock"
                )
            }
            .listRowBackground(Color.clear)
        } else {
            Section {
                ForEach(history) { record in
                    if let snapshot = record.snapshot {
                        Button {
                            selection = .item(DetailItem(lead: model.lead(matching: snapshot), snapshot: snapshot), watchedID: nil)
                        } label: {
                            VStack(alignment: .leading, spacing: 4) {
                                SnapshotRow(snapshot: snapshot)
                                Text("\(record.retailer.shortName) · \(record.date.agoText)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .buttonStyle(.plain)
                        .listRowBackground(isSelected(snapshot) ? Color.accentColor.opacity(0.12) : nil)
                    } else {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(record.code)
                                .font(.subheadline.weight(.medium))
                                .monospacedDigit()
                            Text(record.failure ?? "Not found")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Text("\(record.retailer.shortName) · \(record.date.agoText)")
                                .font(.caption2)
                                .foregroundStyle(.secondary)
                        }
                        .accessibilityElement(children: .combine)
                    }
                }
            } footer: {
                Text("Every barcode you scan or number you look up, newest first. Clear removes them all.")
            }
        }
    }

    private func isSelected(_ snapshot: ProductSnapshot) -> Bool {
        guard layout.twoPane, case let .item(item, watchedID) = selection, watchedID == nil else { return false }
        return item.snapshot?.id == snapshot.id
    }
}
