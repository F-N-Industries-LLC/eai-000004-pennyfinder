import SwiftUI

/// Where to walk to for one item at the user's store (`ItemPlace`).
///
/// There is always an answer, and each is worded as what it is. An aisle and bay a reading
/// gave is shown as that, with its source and age. An item with no aisle on record gets the
/// aisle that holds the items most like it, called an estimate and shown with the items it
/// rests on. Failing that, the aisle the store's own map gives that kind of thing, or the
/// aisles of its department. For anything short of the item's own shelf the card offers to
/// find it: the app then looks for a record of the item, reads its page, and looks up a
/// similar item the store has on hand.
///
/// Under any of them the card lists what else the app knows in that aisle, so one stop covers
/// several items, a strip of the store's aisles in walking order with this one marked, and
/// the store's own map with the aisle coloured, once the app has read it.
struct WhereToLookCard: View {
    @Environment(AppModel.self) private var model
    var snapshot: ProductSnapshot?
    var lead: PennyLead?
    var retailer: Retailer
    var title: String

    /// How many look-ups this card has run. The card is drawn again after each, with what
    /// it found.
    @State private var lookups = 0
    @State private var isLooking = false
    @State private var lookupNote: String?
    @State private var mapMarking: StoreMapSheet.Marking?

    private var brand: String? { snapshot?.brand ?? lead?.brand }

    var body: some View {
        let _ = lookups
        let guide = model.areaGuide(for: retailer)
        let place = model.place(
            snapshot: snapshot, lead: lead, title: title, brand: brand, category: snapshot?.category,
            retailer: retailer, guide: guide
        )
        Group {
            switch place.basis {
            case .own(let spot):
                known(spot, in: guide)
            case .similar(let estimate):
                estimated(estimate, place: place, in: guide)
            case .lookedUp, .mapped, .department, .unplaced:
                if model.selected[retailer]?.number != nil { suggested(place, in: guide) }
            }
        }
        .sheet(item: $mapMarking) { marking in
            if let floor = model.storeMap(for: retailer) {
                StoreMapSheet(map: floor, storeName: storeName, marking: marking)
            }
        }
    }

    private var storeName: String {
        let number = model.selected[retailer]?.number.map { " #\($0)" } ?? ""
        return "\(retailer.shortName)\(number)"
    }

    // MARK: Finding the shelf, and the store's map

    /// Looks the item's shelf up: a record of it, its own page, then a similar item the
    /// store has on hand (`AppModel.lookUpPlace`). Up to three pages, one at a time.
    private func findShelf() async {
        guard !isLooking else { return }
        isLooking = true
        lookupNote = nil
        let found = await model.lookUpPlace(
            snapshot: snapshot, lead: lead, title: title, brand: brand, category: snapshot?.category, retailer: retailer
        )
        isLooking = false
        lookups += 1
        if found.blocked {
            lookupNote = "\(retailer.shortName)'s site asked for a human check. Clear it in Stores, under Browser, then try again."
        } else if found.place.isOwn {
            lookupNote = nil
        } else if case .lookedUp = found.place.basis {
            lookupNote = "No page gives this item's own shelf right now, so this is where a similar item is."
        } else {
            lookupNote = "No page gives this item's own shelf right now. The answer above is the best there is."
        }
    }

    /// The button that looks for the item's own shelf, for a place that is an estimate.
    @ViewBuilder
    private func finder(_ place: ItemPlace) -> some View {
        if place.isWorthLookingUp, !model.isDemo, model.selected[retailer]?.number != nil {
            Button {
                Task { await findShelf() }
            } label: {
                HStack(spacing: 8) {
                    if isLooking {
                        ProgressView().controlSize(.small)
                        Text("Looking for its shelf")
                    } else {
                        Label("Find its shelf", systemImage: "location.magnifyingglass")
                    }
                }
                .font(.subheadline)
                .frame(maxWidth: .infinity, minHeight: 28)
            }
            .buttonStyle(.bordered)
            .disabled(isLooking)
            .accessibilityHint("Looks for a record of this item, reads its page, and looks up a similar item this store has")
            if let lookupNote {
                Text(lookupNote)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The store's own map with this place marked, when the app has read the map.
    @ViewBuilder
    private func mapButton(_ place: ItemPlace) -> some View {
        if model.storeMap(for: retailer) != nil {
            Button {
                mapMarking = StoreMapSheet.Marking(aisles: place.aisles, caption: place.text, isEstimate: !place.isOwn)
            } label: {
                Label(place.aisles.isEmpty ? "See the store map" : "Show it on the store map", systemImage: "map")
                    .font(.subheadline)
                    .frame(maxWidth: .infinity, minHeight: 28)
            }
            .buttonStyle(.bordered)
        } else if retailer == .homeDepot, !model.isDemo {
            Text("The store's own map shows here once the app has read the page of an item this store has on its shelves.")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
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
            mapButton(ItemPlace(.own(spot)))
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

    private func estimated(_ estimate: StoreAreaGuide.Estimate, place: ItemPlace, in guide: StoreAreaGuide) -> some View {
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
            finder(place)
            mapButton(place)
        }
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

    // MARK: The store's map, the department, or a similar item looked up

    private func suggested(_ place: ItemPlace, in guide: StoreAreaGuide) -> some View {
        DetailCard(title: "Where to look", subtitle: "No page gives this item's own aisle at your store yet. This is the app's best answer.") {
            Label {
                Text(place.text)
                    .font(.title3.weight(.semibold))
                    .monospacedDigit()
                    .fixedSize(horizontal: false, vertical: true)
            } icon: {
                Image(systemName: "location.magnifyingglass").foregroundStyle(.secondary)
            }
            if let note = place.note() {
                Text(note + ".")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if snapshot?.inStock == false {
                Text("The page shows none on hand. If one was missed it is usually on its own shelf, on the overhead shelf above it, or on a clearance endcap nearby.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let aisle = place.aisle, !guide.aisles.isEmpty {
                AisleStrip(aisles: guide.aisles, marked: aisle, isEstimate: true)
            }
            finder(place)
            mapButton(place)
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
