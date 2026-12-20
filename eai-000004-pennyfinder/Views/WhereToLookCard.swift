import SwiftUI

/// Where to walk to for one item at the user's store (`StoreAreaGuide`).
///
/// Three cases, each worded as what it is. An aisle and bay a reading gave is shown as that,
/// with its source and age. An item with no aisle on record gets the aisle that holds the
/// items most like it, called an estimate and shown with the items it rests on. And when
/// there is nothing to go on, the card says how to get the aisle: read the store's page.
///
/// Under any of them the card lists what else the app knows in that aisle, so one stop covers
/// several items, and a strip of the store's aisles in walking order with this one marked.
struct WhereToLookCard: View {
    @Environment(AppModel.self) private var model
    var snapshot: ProductSnapshot?
    var lead: PennyLead?
    var retailer: Retailer
    var title: String

    var body: some View {
        let guide = model.areaGuide(for: retailer)
        if let spot = guide.spot(for: snapshot, lead: lead) {
            known(spot, in: guide)
        } else if let estimate = guide.estimate(
            title: title, brand: snapshot?.brand ?? lead?.brand, category: snapshot?.category,
            excluding: snapshot, lead: lead
        ) {
            estimated(estimate, in: guide)
        } else if model.selected[retailer]?.number != nil {
            unknown(in: guide)
        }
    }

    // MARK: A place a reading gave

    private func known(_ spot: StoreAreaGuide.Spot, in guide: StoreAreaGuide) -> some View {
        DetailCard(title: "Where to look", subtitle: Self.sourceLine(spot.source)) {
            Label {
                Text(spot.text)
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
            } icon: {
                Image(systemName: "signpost.right.fill").foregroundStyle(.tint)
            }
            if snapshot?.stock == 0, snapshot?.isThirdPartyRecord != true {
                // The case a hunter cares about: none on the count, a price still on the page.
                Text("The page shows none on hand. If one was missed it is usually at this spot, on the overhead shelf above it, behind newer stock, or a bay over.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            AisleStrip(aisles: guide.aisles, marked: spot.aisle, isEstimate: false)
            neighbors(of: spot, in: guide)
            mapNote
        }
    }

    /// "From homedepot.com, read 2 hours ago", or the record's name and age.
    static func sourceLine(_ source: ProductSnapshot) -> String {
        if source.isThirdPartyRecord {
            return "From the \(source.sourceLabel) record, \(source.recordAgeText()). Not the store's own page."
        }
        return "From \(source.retailer.host.replacing("www.", with: "")), read \(source.fetchedAt.agoText)"
    }

    @ViewBuilder
    private func neighbors(of spot: StoreAreaGuide.Spot, in guide: StoreAreaGuide) -> some View {
        let near = guide.neighbors(of: spot, excluding: snapshot, lead: lead)
        if !near.isEmpty {
            let more = guide.count(inAisle: spot.aisle, excluding: snapshot, lead: lead) - near.count
            VStack(alignment: .leading, spacing: 8) {
                Text("Also in Aisle \(spot.aisle)")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                ForEach(near) { item in
                    NeighborRow(item: item, strength: model.strength(of: item))
                }
                if more > 0 {
                    Text("and \(more) more marked-down item\(more == 1 ? "" : "s") the app has read in this aisle. Sort the Clearance list by aisle to see them all.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    // MARK: An estimate

    private func estimated(_ estimate: StoreAreaGuide.Estimate, in guide: StoreAreaGuide) -> some View {
        DetailCard(title: "Where to look", subtitle: "No aisle on record for this item at your store. This is an estimate.") {
            Label {
                Text("\(estimate.confidence == .likely ? "Likely" : "Possibly") near Aisle \(estimate.aisle)")
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
            } icon: {
                Image(systemName: "questionmark.diamond").foregroundStyle(.secondary)
            }
            Text(Self.reason(for: estimate))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            AisleStrip(aisles: guide.aisles, marked: estimate.aisle, isEstimate: true)
            VStack(alignment: .leading, spacing: 8) {
                Text("Similar items there")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .accessibilityAddTraits(.isHeader)
                ForEach(estimate.basis) { item in
                    NeighborRow(item: item, strength: nil)
                }
            }
            Text(recheckHint)
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            mapNote
        }
    }

    /// How to get the aisle, naming the button as the page words it
    /// (`ProductDetailView.recheckTitle`).
    private var recheckHint: String {
        let button = ProductDetailView.recheckTitle(for: snapshot)
        if snapshot == nil || snapshot?.isThirdPartyRecord == true {
            return "“\(button)” below reads the store's page, which gives the aisle and bay for most items it stocks."
        }
        return "The store's page gave no aisle for this item when it was read. “\(button)” below reads it again."
    }

    /// Why the estimate names that aisle, in a sentence, and where else to look when the
    /// similar items are split.
    static func reason(for estimate: StoreAreaGuide.Estimate) -> String {
        let count = estimate.basis.count
        let what = estimate.shared.map { "other \($0) item\(count == 1 ? "" : "s")" } ?? "similar item\(count == 1 ? "" : "s")"
        var text = "\(count) \(what) the app has read at this store \(count == 1 ? "is" : "are") in Aisle \(estimate.aisle)."
        if let other = estimate.otherAisle { text += " Some are in Aisle \(other) too." }
        return text + " Stores shelve a kind of item together, but not always."
    }

    // MARK: Nothing to go on

    private func unknown(in guide: StoreAreaGuide) -> some View {
        DetailCard(title: "Where to look", subtitle: "No aisle on record for this item at your store yet.") {
            Text(recheckHint)
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if !guide.aisles.isEmpty {
                AisleStrip(aisles: guide.aisles, marked: nil, isEstimate: false)
            }
            mapNote
        }
    }

    /// Why there is no floor plan, and the way to one. Home Depot draws its store map only in
    /// its own app, so the card offers the item's page: with that app installed the link
    /// opens there, where the map is, and otherwise in the browser.
    @ViewBuilder
    private var mapNote: some View {
        if retailer == .homeDepot {
            if let url = snapshot?.url, snapshot?.isThirdPartyRecord != true {
                Link(destination: url) {
                    Label("See it on Home Depot's store map", systemImage: "map")
                        .font(.subheadline)
                        .frame(maxWidth: .infinity, minHeight: 28)
                }
                .buttonStyle(.bordered)
                .accessibilityHint("Opens the item in the Home Depot app, or on homedepot.com")
                Text("The store map is in Home Depot's own app, not on a public page. This opens the item there if the app is installed, and on homedepot.com if not.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                Text("Home Depot's store map is only in its own app, not on a public page, so CentSeeker shows the aisle and bay instead.")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// One other item in the aisle: its name, its bay, the number to compare and its price.
private struct NeighborRow: View {
    var item: ProductSnapshot
    var strength: SignalStrength?

    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(item.title)
                .font(.footnote.weight(.medium))
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 8) { facts }
                VStack(alignment: .leading, spacing: 2) { facts }
            }
            if let strength, strength.isWorthShowing { SignalMeter(strength: strength, highlightLimit: 1) }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder
    private var facts: some View {
        if let number = ItemNumberChip.number(sku: item.sku, upc: nil, pageID: nil) {
            ItemNumberChip(kind: number.kind, retailer: item.retailer, digits: number.digits)
        }
        Text([item.bay.map { "Bay \($0)" }, priceText, stockText].compactMap { $0 }.joined(separator: " · "))
            .font(.caption)
            .monospacedDigit()
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var priceText: String? {
        guard !item.clearancePriceHidden, let text = item.rowPriceText else { return nil }
        return item.isThirdPartyRecord ? "recorded \(text)" : text
    }

    private var stockText: String? {
        guard let stock = item.stock else { return nil }
        if item.isThirdPartyRecord { return stock > 0 ? "record lists \(stock)" : "record lists none" }
        return stock > 0 ? "\(stock) here" : "0 on hand"
    }
}

/// The store's aisles the app has readings for, in walking order, with one marked.
///
/// It is an index, not a floor plan: it shows which aisles hold marked-down items and how
/// many, so the marked one can be placed among them ("between 31 and 34").
struct AisleStrip: View {
    var aisles: [StoreAreaGuide.Aisle]
    var marked: String?
    /// The marked aisle is an estimate: drawn dashed, and said as one.
    var isEstimate: Bool

    var body: some View {
        if aisles.count > 1 {
            VStack(alignment: .leading, spacing: 4) {
                Text("Aisles with marked-down items the app has read here, and how many in each")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                ScrollViewReader { proxy in
                    ScrollView(.horizontal) {
                        HStack(spacing: 6) {
                            ForEach(aisles) { aisle in
                                chip(aisle)
                                    .id(aisle.id)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .scrollIndicators(.hidden)
                    // More aisles than fit: the row fades out at its ends, where it used to
                    // cut a box in half ("12" read as "2").
                    .contentMargins(.horizontal, Self.fade, for: .scrollContent)
                    .mask {
                        HStack(spacing: 0) {
                            LinearGradient(colors: [.clear, .black], startPoint: .leading, endPoint: .trailing)
                                .frame(width: Self.fade)
                            Color.black
                            LinearGradient(colors: [.black, .clear], startPoint: .leading, endPoint: .trailing)
                                .frame(width: Self.fade)
                        }
                    }
                    .onAppear {
                        if let marked { proxy.scrollTo(marked, anchor: .center) }
                    }
                }
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(spoken)
        }
    }

    /// How far in from each end the row fades.
    private static let fade: CGFloat = 12

    private func chip(_ aisle: StoreAreaGuide.Aisle) -> some View {
        let isMarked = aisle.name == marked
        return VStack(spacing: 1) {
            Text(aisle.name)
                .font(.footnote.weight(isMarked ? .bold : .regular))
                .monospacedDigit()
            Text("\(aisle.count)")
                .font(.caption2)
                .monospacedDigit()
                .foregroundStyle(isMarked ? AnyShapeStyle(.primary) : AnyShapeStyle(.secondary))
        }
        .frame(minWidth: 34)
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .background {
            RoundedRectangle(cornerRadius: 8)
                .fill(isMarked && !isEstimate ? AnyShapeStyle(Color.appAccent.opacity(0.22)) : AnyShapeStyle(.quaternary.opacity(0.6)))
        }
        .overlay {
            if isMarked {
                RoundedRectangle(cornerRadius: 8)
                    .strokeBorder(Color.appAccent, style: StrokeStyle(lineWidth: 1.5, dash: isEstimate ? [4, 3] : []))
            }
        }
    }

    private var spoken: String {
        let list = "Aisles with marked-down items the app has read: " + aisles.map(\.name).joined(separator: ", ")
        guard let marked else { return list }
        return list + ". Aisle \(marked) is \(isEstimate ? "the estimate for this item" : "this item's")."
    }
}
