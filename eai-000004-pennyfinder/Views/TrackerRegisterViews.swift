import SwiftUI

/// The Register segment: what happened each time the user took an item to the register.
struct TrackerRegisterList: View {
    @Environment(AppModel.self) private var model
    @Environment(\.layoutContext) private var layout
    /// Newest first.
    var outcomes: [RegisterOutcome]
    @Binding var selection: TrackerSelection?

    var body: some View {
        if outcomes.isEmpty {
            emptyState
        } else {
            Section {
                TrackerTallyHeader(
                    tally: model.tracker.tally(),
                    notFound: outcomes.count { !$0.result.wasScanned },
                    store: model.activeStore,
                    storeTally: storeTally
                )
            } header: {
                Text("Your results")
            } footer: {
                Text("Only items that reached a register count as tests. The bottom price is 1¢ at Home Depot and 2¢ at Lowe's.")
            }

            Section {
                ForEach(outcomes) { outcome in
                    Button {
                        selection = .outcome(outcome)
                    } label: {
                        TrackerOutcomeRow(outcome: outcome)
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(isSelected(outcome) ? Color.accentColor.opacity(0.12) : nil)
                    .swipeActions(edge: .trailing) {
                        Button("Delete", systemImage: "trash", role: .destructive) { delete(outcome) }
                    }
                }
            } header: {
                Text("Log")
            } footer: {
                Text("Results are logged from an item's page. Swipe left on one to delete it. Export shares this log and your tag log as a CSV file.")
            }
        }
    }

    /// The tally for the store in play: its retailer and its number together.
    private var storeTally: ClearanceTracker.Tally? {
        guard let store = model.activeStore, let number = store.number else { return nil }
        return model.tracker.tally(retailer: store.retailer, storeNumber: number)
    }

    private func delete(_ outcome: RegisterOutcome) {
        if case let .outcome(selected) = selection, selected.id == outcome.id { selection = nil }
        model.tracker.removeOutcomes([outcome.id])
    }

    private func isSelected(_ outcome: RegisterOutcome) -> Bool {
        guard layout.twoPane, case let .outcome(selected) = selection else { return false }
        return selected.id == outcome.id
    }

    @ViewBuilder
    private var emptyState: some View {
        Section {
            TrackerEmptyHeader(
                title: "No register results yet",
                message: "When you take an item to the register, log what happened. Your own store's results tell you more than anyone's list.",
                symbol: "checklist"
            )
        }
        .listRowBackground(Color.clear)

        Section("How it works") {
            TrackerHintRow(
                title: "Log it from the item's page",
                detail: "Open the item and record the result: the bottom price, a clearance price, full price, or a sale the register or staff stopped.",
                symbol: "square.and.pencil"
            )
            TrackerHintRow(
                title: "See your own hit rate",
                detail: "The results add up here, overall and for the store you are in, so you learn which signals hold at your store.",
                symbol: "chart.bar"
            )
            TrackerHintRow(
                title: "Only the register proves it",
                detail: "Scan the UPC on the package, never the shelf tag's barcode. No list or tag is proof.",
                symbol: "barcode"
            )
        }
    }
}

/// The user's own hit rate, overall and at the store in play.
struct TrackerTallyHeader: View {
    var tally: ClearanceTracker.Tally
    /// Entries where the item was never found, which are not tests.
    var notFound: Int
    var store: Store?
    var storeTally: ClearanceTracker.Tally?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if tally.tests > 0 {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 6) {
                        Text("\(tally.pennies)")
                            .font(.system(.largeTitle, design: .rounded, weight: .bold))
                            .monospacedDigit()
                            .foregroundStyle(tally.pennies > 0 ? AnyShapeStyle(PennyVerdict.Level.penny.color) : AnyShapeStyle(.primary))
                        Text("of \(tally.tests)")
                            .font(.system(.title2, design: .rounded, weight: .semibold))
                            .monospacedDigit()
                            .foregroundStyle(.secondary)
                    }
                    Text("register test\(tally.tests == 1 ? "" : "s") rang up at the bottom price")
                        .font(.subheadline)
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(tally.pennies) of \(tally.tests) register test\(tally.tests == 1 ? "" : "s") rang up at the bottom price")

                TrackerTallyBar(tally: tally)
            } else {
                Text(tally.summary)
                    .font(.subheadline)
            }

            if notFound > 0 {
                Text("\(notFound)\(tally.tests > 0 ? " more" : "") logged as not found in the store.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.vertical, 2)

        if let store, let storeTally, storeTally.tests > 0 {
            VStack(alignment: .leading, spacing: 2) {
                Text("At \(store.title)")
                    .font(.subheadline.weight(.semibold))
                Text(storeTally.summary)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
        }
    }
}

/// The tally as one bar split by result, with a legend that names each part.
struct TrackerTallyBar: View {
    var tally: ClearanceTracker.Tally

    private struct Part: Identifiable {
        var id: String
        var label: String
        var count: Int
        var color: Color
    }

    private var parts: [Part] {
        [
            Part(id: "penny", label: "Bottom price", count: tally.pennies, color: PennyVerdict.Level.penny.color),
            Part(id: "clearance", label: "Clearance price", count: tally.clearance, color: PennyVerdict.Level.clearance.color),
            Part(id: "full", label: "Full price", count: tally.fullPrice, color: Color(.systemGray)),
            Part(id: "blocked", label: "Blocked or declined", count: tally.blocked, color: Color(.systemGray3)),
        ].filter { $0.count > 0 }
    }

    var body: some View {
        let parts = parts
        VStack(alignment: .leading, spacing: 6) {
            GeometryReader { proxy in
                let gap: CGFloat = 2
                let usable = max(proxy.size.width - gap * CGFloat(max(parts.count - 1, 0)), 0)
                HStack(spacing: gap) {
                    ForEach(parts) { part in
                        Rectangle()
                            .fill(part.color)
                            .frame(width: usable * CGFloat(part.count) / CGFloat(max(tally.tests, 1)))
                    }
                }
            }
            .frame(height: 10)
            .clipShape(.capsule)
            .accessibilityHidden(true)

            TrackerFlow(spacing: 10, lineSpacing: 4) {
                ForEach(parts) { part in
                    // A text bullet, so the dot grows with the text and sits on the label's
                    // first line when a long label wraps.
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(verbatim: "\u{25CF}")
                            .font(.caption2)
                            .foregroundStyle(part.color)
                            .accessibilityHidden(true)
                        Text("\(part.label) \(part.count)")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }
            .accessibilityHidden(true)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(tally.summary)
    }
}

/// Lays its children out in a row and wraps to the next line when they run out of width.
struct TrackerFlow: Layout {
    var spacing: CGFloat = 8
    var lineSpacing: CGFloat = 4

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        arrange(width: proposal.width ?? .infinity, subviews: subviews).size
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let origins = arrange(width: bounds.width, subviews: subviews).origins
        for (subview, origin) in zip(subviews, origins) {
            subview.place(at: CGPoint(x: bounds.minX + origin.x, y: bounds.minY + origin.y),
                          proposal: ProposedViewSize(width: bounds.width, height: nil))
        }
    }

    private func arrange(width: CGFloat, subviews: Subviews) -> (size: CGSize, origins: [CGPoint]) {
        var origins: [CGPoint] = []
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0, widest: CGFloat = 0
        for subview in subviews {
            // No child is ever wider than the layout: one too long for a line wraps inside it.
            let size = subview.sizeThatFits(ProposedViewSize(width: width.isFinite ? width : nil, height: nil))
            if x > 0, x + size.width > width {
                x = 0
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            origins.append(CGPoint(x: x, y: y))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
            widest = max(widest, x - spacing)
        }
        return (CGSize(width: widest, height: y + lineHeight), origins)
    }
}

extension RegisterOutcome.Result {
    /// A colour for the result's symbol. The label beside it always says the same in words.
    var tint: Color {
        switch self {
        case .penny: PennyVerdict.Level.penny.color
        case .clearancePrice: PennyVerdict.Level.clearance.color
        case .stopSale: .red
        case .refused: .orange
        case .fullPrice, .notInSystem, .notFound: .secondary
        }
    }

    /// Whether the item could have been bought, so "bought none" is worth saying.
    var couldBuy: Bool {
        switch self {
        case .penny, .clearancePrice, .fullPrice: true
        case .stopSale, .refused, .notInSystem, .notFound: false
        }
    }
}

extension RegisterOutcome {
    /// "1¢ at the register · bought 2 · left 1 behind"
    var purchaseLine: String? {
        var parts: [String] = []
        if result.wasScanned, let paidCents {
            parts.append("\(TrackerText.amount(paidCents)) at the register")
        }
        if bought > 0 {
            parts.append("bought \(bought)")
        } else if result.couldBuy {
            parts.append("bought none")
        }
        if let leftBehind {
            parts.append(leftBehind == 0 ? "left none behind" : "left \(leftBehind) behind")
        }
        // Non-breaking spaces inside each part, so a long line wraps between parts.
        return parts.isEmpty ? nil : parts.map { $0.replacing(" ", with: "\u{00A0}") }.joined(separator: " · ")
    }

    /// "Home Depot Riverton #4102"
    var storeLine: String {
        [retailer.shortName, TrackerText.store(name: storeName, number: storeNumber)]
            .compactMap { $0 }.joined(separator: " ")
    }
}

/// One register result in the log.
struct TrackerOutcomeRow: View {
    var outcome: RegisterOutcome

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: outcome.result.symbol)
                .font(.title2)
                .foregroundStyle(outcome.result.tint)
                .frame(width: 32)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(outcome.result.label(for: outcome.retailer))
                    .font(.subheadline.weight(.semibold))
                Text(outcome.title)
                    .font(.subheadline)
                    .lineLimit(3)
                if let line = outcome.purchaseLine {
                    Text(line)
                        .font(.caption)
                        .monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let place = outcome.place {
                    Text("Found: \(TrackerText.lowercasedFirst(place.label))")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if !outcome.note.isEmpty {
                    Text("Note: \(outcome.note)")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("\(outcome.storeLine) · \(TrackerText.day(outcome.date))")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Text(outcome.lessonText)
                    .font(.caption)
                    .italic()
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.top, 2)
            }
            Spacer(minLength: 0)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }
}

/// The full record of one register result.
struct TrackerOutcomeDetail: View {
    @Environment(AppModel.self) private var model
    var outcome: RegisterOutcome
    /// Called after the result is deleted from here.
    var deleted: () -> Void = {}
    @State private var confirmDelete = false

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 8) {
                    Label {
                        Text(outcome.result.label(for: outcome.retailer))
                            .font(.title3.weight(.bold))
                    } icon: {
                        Image(systemName: outcome.result.symbol)
                            .font(.title2)
                            .foregroundStyle(outcome.result.tint)
                    }
                    Text(outcome.title)
                        .font(.headline)
                    Text(outcome.lessonText)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
                .padding(.vertical, 4)
            }

            Section("At the register") {
                if outcome.result.wasScanned, let paid = outcome.paidCents {
                    row("Register price", TrackerText.amount(paid))
                }
                if outcome.bought > 0 || outcome.result.couldBuy {
                    row("Bought", outcome.bought == 0 ? "None" : "\(outcome.bought)")
                }
                if let left = outcome.leftBehind {
                    row("Left behind", left == 0 ? "None" : "\(left)")
                }
                if let place = outcome.place {
                    row("Where it was", place.label)
                }
                row("Store", outcome.storeLine)
                row("Date", outcome.date.formatted(date: .abbreviated, time: .shortened))
            }

            if !outcome.note.isEmpty {
                Section("Note") {
                    Text(outcome.note)
                }
            }

            if outcome.sku != nil || outcome.upc != nil {
                Section("Item") {
                    if let sku = outcome.sku {
                        row(outcome.retailer.skuLabel, TrackerText.sku(sku, retailer: outcome.retailer))
                    }
                    if let upc = outcome.upc {
                        row("UPC", upc)
                    }
                    if let itemID = outcome.itemID, model.watchlist.contains(where: { $0.id == itemID }) {
                        Label("You are tracking this item", systemImage: "checkmark.circle.fill")
                            .font(.subheadline)
                            .foregroundStyle(.tint)
                    }
                }
            }

            Section {
                Button(role: .destructive) {
                    confirmDelete = true
                } label: {
                    // Coloured here: left to the role, the symbol takes the app's tint while
                    // the words turn red.
                    Label("Delete this result", systemImage: "trash")
                        .foregroundStyle(.red)
                }
                .confirmationDialog("Delete this register result?", isPresented: $confirmDelete, titleVisibility: .visible) {
                    Button("Delete result", role: .destructive) {
                        model.tracker.removeOutcomes([outcome.id])
                        deleted()
                    }
                }
            } footer: {
                Text("A register scan of the package UPC is the only proof of a price. A result here is your own record of one.")
            }
        }
        .listStyle(.insetGrouped)
        .navigationTitle("Register result")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ label: String, _ value: String) -> some View {
        LabeledContent(label) {
            Text(value)
                .monospacedDigit()
                .multilineTextAlignment(.trailing)
        }
    }
}
