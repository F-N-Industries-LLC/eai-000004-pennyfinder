import Foundation

/// Everything the app holds for one retailer's store, as one list the assistant can search:
/// the Clearance list, the reported pennies, the items being tracked, and what a search of
/// the store's own site turned up during the request. An item known from more than one of
/// them is one entry.
///
/// The assistant only ever names items by an entry's `id`. Every number the user then sees
/// in a list (SKU, price, aisle, stock) is read back from the entry, so a model cannot
/// invent one.
final class AssistantCatalog {
    enum Source: String, CaseIterable, Sendable {
        case clearance
        case pennyList = "penny_list"
        case tracking
        /// Found by searching the store's own site during this request.
        case storeSite = "store_site"

        var label: String {
            switch self {
            case .clearance: "Clearance"
            case .pennyList: "Reported penny"
            case .tracking: "Tracking"
            case .storeSite: "Store's site"
            }
        }
    }

    struct Entry: Identifiable {
        var id: String
        var retailer: Retailer
        var lead: PennyLead?
        var snapshot: ProductSnapshot?
        var tracked: WatchedItem?
        var sources: Set<Source>
        var strength: SignalStrength
        /// Lowercased title, brand, category and model, for matching keywords against.
        var haystack: String

        var title: String { snapshot?.title ?? lead?.title ?? tracked?.title ?? "Item" }
        var brand: String? { snapshot?.brand?.nilIfBlank ?? lead?.brand?.nilIfBlank }
        var category: String? { snapshot?.category?.nilIfBlank }
        var detailItem: DetailItem { DetailItem(lead: lead, snapshot: snapshot) }
        var inStock: Bool? { snapshot?.inStock }
    }

    struct Query {
        var keywords: [String] = []
        var source: Source?
        var minimum = SignalStrength.Tier.none
        var inStockOnly = false
        var limit = 20
        var offset = 0
    }

    let retailer: Retailer
    let store: Store?
    private(set) var entries: [Entry] = []
    private var index: [String: Int] = [:]
    /// Which entry each product number belongs to, so the same product found again joins it.
    private var byKey: [String: Int] = [:]
    private var usedIDs: Set<String> = []
    private var guide: StoreAreaGuide
    private var places: [String: Place] = [:]
    /// The department the assistant gave an entry, which the app then need not work out.
    private var departments: [String: StoreDepartment] = [:]
    /// What the assistant says each entry is, in a few words, and the name on the store's
    /// map it put the entry under.
    private var kinds: [String: String] = [:]
    private var shelfLabels: [String: String] = [:]
    private unowned let model: AppModel

    /// Where an entry is, or where to look for it. There is always an answer (`ItemPlace`).
    typealias Place = ItemPlace

    init(model: AppModel, retailer: Retailer) {
        self.model = model
        self.retailer = retailer
        store = model.selected[retailer]
        guide = model.areaGuide(for: retailer)
        build()
    }

    // MARK: Building

    private func build() {
        var built: [Entry] = []
        let number = store?.number

        func add(keys: [String], lead: PennyLead?, snapshot: ProductSnapshot?, tracked: WatchedItem?, source: Source) {
            if let at = keys.lazy.compactMap({ self.byKey[$0] }).first {
                built[at].sources.insert(source)
                if built[at].lead == nil { built[at].lead = lead }
                if built[at].snapshot == nil { built[at].snapshot = snapshot }
                if built[at].tracked == nil { built[at].tracked = tracked }
                for key in keys { byKey[key] = at }
                return
            }
            built.append(Entry(
                id: "", retailer: retailer, lead: lead, snapshot: snapshot, tracked: tracked,
                sources: [source], strength: .none, haystack: ""
            ))
            for key in keys { byKey[key] = built.count - 1 }
        }

        for item in model.clearanceItems(for: retailer) {
            let keys = item.matchKeys.isEmpty ? ["t:\(item.title)"] : item.matchKeys
            add(keys: keys, lead: model.lead(matching: item), snapshot: item, tracked: nil, source: .clearance)
        }
        for lead in model.leads where lead.retailer == retailer {
            var keys = ["s:\(lead.sku)"]
            if let item = lead.itemID?.nilIfBlank { keys.append("i:\(item)") }
            add(keys: keys, lead: lead, snapshot: model.check(for: lead), tracked: nil, source: .pennyList)
        }
        for watched in model.watchlist where watched.retailer == retailer {
            // A reading taken at another store says nothing about this one's price or shelf.
            let here = watched.snapshot.flatMap { StoreIdentity.same($0.storeNumber, number) ? $0 : nil }
            var keys = (watched.snapshot?.matchKeys ?? []) + ["s:\(watched.code)", "u:\(watched.code)"]
            if let page = watched.pageID?.nilIfBlank { keys.append("i:\(page)") }
            let lead = watched.snapshot.flatMap { model.lead(matching: $0) }
            add(keys: keys, lead: lead, snapshot: here, tracked: watched, source: .tracking)
        }

        for at in built.indices {
            built[at] = finished(built[at], at: at)
            index[built[at].id] = at
        }
        entries = built
    }

    /// Gives an entry its id, its signal strength and the text keywords are matched against.
    private func finished(_ entry: Entry, at: Int) -> Entry {
        var entry = entry
        if entry.id.isEmpty {
            let number = entry.snapshot?.sku?.nilIfBlank ?? entry.lead?.sku.nilIfBlank ?? entry.snapshot?.itemID?.nilIfBlank
                ?? entry.snapshot?.upc?.nilIfBlank ?? entry.tracked?.code ?? "N\(at)"
            var id = "\(retailer == .homeDepot ? "HD" : "LW")-\(number)"
            while usedIDs.contains(id) { id += "x" }
            usedIDs.insert(id)
            entry.id = id
        }
        entry.strength = entry.snapshot == nil && entry.lead == nil
            ? entry.tracked.map { model.strength(of: $0) } ?? .none
            : model.strength(for: entry.detailItem)
        entry.haystack = [entry.title, entry.brand, entry.category, entry.snapshot?.model]
            .compactMap { $0 }.joined(separator: " ").lowercased()
        return entry
    }

    /// Takes in what a search of the store's site showed, and returns the entries for it in
    /// the site's order, with how many of them the app did not hold before. A result for an
    /// item already held joins that entry: the card's fresh price and stock go on top of what
    /// the entry knew, which keeps the numbers and the shelf the card does not show.
    func add(site results: [ProductSnapshot]) -> (entries: [Entry], new: Int) {
        var found: [String] = []
        var new = 0
        for card in results {
            let keys = card.matchKeys.isEmpty ? ["t:\(card.title)"] : card.matchKeys
            if let at = keys.lazy.compactMap({ self.byKey[$0] }).first {
                var entry = entries[at]
                entry.snapshot = entry.snapshot.map { ClearanceStore.combine(card, $0) } ?? card
                entry.sources.insert(.storeSite)
                entries[at] = finished(entry, at: at)
                for key in keys { byKey[key] = at }
                places[entry.id] = nil
                found.append(entry.id)
            } else {
                let at = entries.count
                let entry = finished(Entry(
                    id: "", retailer: retailer, lead: model.lead(matching: card), snapshot: card, tracked: nil,
                    sources: [.storeSite], strength: .none, haystack: ""
                ), at: at)
                entries.append(entry)
                index[entry.id] = at
                for key in keys { byKey[key] = at }
                found.append(entry.id)
                new += 1
            }
        }
        var seen: Set<String> = []
        return (found.filter { seen.insert($0).inserted }.compactMap { entry($0) }, new)
    }

    func entry(_ id: String) -> Entry? {
        // The model may hand back an id in another case, or with spaces around it.
        let id = id.trimmingCharacters(in: .whitespacesAndNewlines)
        if let at = index[id] { return entries[at] }
        return entries.first { $0.id.caseInsensitiveCompare(id) == .orderedSame }
    }

    /// Puts a fresh reading of an entry in place of the one held, after a live check.
    func update(_ id: String, snapshot: ProductSnapshot) {
        guard let at = index[id] else { return }
        entries[at].snapshot = snapshot
        entries[at].strength = model.strength(for: entries[at].detailItem)
        model.shelves.absorb([snapshot], retailer: retailer, store: store?.number)
        relearnPlaces()
    }

    // MARK: Where

    /// Where to look for an entry: its own aisle and bay when any reading at this store has
    /// given one, and otherwise the best the app can say (`ItemPlace`). Never nothing.
    func place(of entry: Entry) -> Place {
        if let known = places[entry.id] { return known }
        let place = model.place(
            snapshot: entry.snapshot, lead: entry.lead, title: entry.title, brand: entry.brand, category: entry.category,
            retailer: retailer, department: departments[entry.id], kind: kinds[entry.id], shelfLabel: shelfLabels[entry.id],
            guide: guide
        )
        places[entry.id] = place
        return place
    }

    /// The store's own map of its aisles, when the app has one.
    var storeMap: StoreFloorMap? { guide.map }

    /// What the assistant says an entry is, and where on the store's map it put it.
    func setKind(_ kind: String?, shelfLabel: String?, for id: String) {
        let kind = kind?.nilIfBlank, label = shelfLabel?.nilIfBlank
        guard kinds[id] != kind || shelfLabels[id] != label else { return }
        kinds[id] = kind
        shelfLabels[id] = label
        places[id] = nil
    }

    /// The department the assistant says an entry belongs to.
    func setDepartment(_ department: StoreDepartment?, for id: String) {
        guard let department, departments[id] != department else { return }
        departments[id] = department
        places[id] = nil
    }

    /// Reads the store's shelf places again, after a look-up has added to them. One new
    /// place can settle several entries: a shop light's aisle is every shop light's.
    func relearnPlaces() {
        guide = model.areaGuide(for: retailer)
        places = [:]
    }

    // MARK: Searching

    /// A keyword as it is matched: lowercased, and without a plural "s", so "lights" finds
    /// "light" and "lights" alike.
    static func stem(_ keyword: String) -> String {
        let word = keyword.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return word.count > 3 && word.hasSuffix("s") && !word.hasSuffix("ss") ? String(word.dropLast()) : word
    }

    /// Entries that match, the best first: those matching more of the keywords, then those
    /// with stronger signals. With no keywords, everything by signal strength.
    func search(_ query: Query) -> (total: Int, items: [Entry]) {
        let words = Array(Set(query.keywords.map { Self.stem($0) }.filter { !$0.isEmpty }))
        var matched: [(entry: Entry, hits: Int, at: Int)] = []
        for (at, entry) in entries.enumerated() {
            if let source = query.source, !entry.sources.contains(source) { continue }
            if entry.strength.tier < query.minimum { continue }
            if query.inStockOnly, entry.inStock != true { continue }
            let hits = words.count { entry.haystack.contains($0) }
            if !words.isEmpty, hits == 0 { continue }
            matched.append((entry, hits, at))
        }
        matched.sort { lhs, rhs in
            if lhs.hits != rhs.hits { return lhs.hits > rhs.hits }
            if lhs.entry.strength.score != rhs.entry.strength.score { return lhs.entry.strength.score > rhs.entry.strength.score }
            return lhs.at < rhs.at
        }
        let offset = max(0, query.offset)
        let page = matched.dropFirst(offset).prefix(max(1, query.limit)).map(\.entry)
        return (matched.count, page)
    }

    /// The departments the sources name, most items first, and how many items name none.
    func categories() -> (named: [(name: String, count: Int)], unnamed: Int) {
        var counts: [String: Int] = [:]
        var unnamed = 0
        for entry in entries {
            if let category = entry.category { counts[category, default: 0] += 1 } else { unnamed += 1 }
        }
        let named = counts.map { (name: $0.key, count: $0.value) }
            .sorted { $0.count != $1.count ? $0.count > $1.count : $0.name < $1.name }
        return (named, unnamed)
    }

    func count(of source: Source) -> Int {
        entries.count { $0.sources.contains(source) }
    }

    // MARK: What the model is told about an entry

    /// One search result: enough to choose by, and no more, since every row is paid for.
    func row(_ entry: Entry, now: Date = .now) -> [String: Any] {
        var row: [String: Any] = ["id": entry.id, "title": entry.title]
        if let brand = entry.brand { row["brand"] = brand }
        if let category = entry.category { row["category"] = category }
        if let snapshot = entry.snapshot {
            if let price = snapshot.knownPriceCents { row["price"] = Money.priceText(price, retailer: retailer) }
            if let was = snapshot.markdownWasCents { row["was"] = Money.string(was) }
            if let off = snapshot.percentOff { row["pct_off"] = off }
            if let stock = snapshot.stock { row["stock"] = stock } else if let note = snapshot.stockNote?.nilIfBlank { row["stock"] = note }
            row["read"] = AssistantText.ago(snapshot.fetchedAt, now: now)
        } else {
            row["read"] = "not checked at this store"
        }
        if let lead = entry.lead {
            if let reports = lead.reports { row["reports"] = reports }
            if let seen = lead.lastSeenDate { row["last_reported"] = AssistantText.ago(seen, now: now) }
        }
        let place = place(of: entry)
        row["place"] = place.isOwn ? place.text : "\(place.text) (the app's estimate)"
        if let snapshot = entry.snapshot {
            if snapshot.clearanceFlag { row["clearance_here"] = true }
            if let note = snapshot.notes.first(where: { Self.cardNotes.contains($0) }) { row["note"] = note }
        }
        row["signal"] = entry.strength.tier.word.lowercased()
        row["score"] = entry.strength.score
        if !entry.strength.highlights.isEmpty { row["why"] = Array(entry.strength.highlights.prefix(3)) }
        row["in"] = entry.sources.map(\.rawValue).sorted()
        return row
    }

    /// What a listing card says about an item's clearance, worth a line in a search result.
    private static let cardNotes: Set<String> = [
        RetailerClient.hiddenClearancePriceNote, RetailerClient.clearanceNearbyNote, RetailerClient.clearanceUnmarkedNote,
    ]

    /// Everything the app knows about one entry.
    func detail(_ entry: Entry, now: Date = .now) -> [String: Any] {
        var detail = row(entry, now: now)
        if let sku = model.storeSKU(snapshot: entry.snapshot, lead: entry.lead, trackedCode: entry.tracked?.code) {
            detail["store_sku"] = sku
        }
        if let model = entry.snapshot?.model?.nilIfBlank { detail["model"] = model }
        if entry.snapshot?.clearancePriceHidden == true {
            detail["price_note"] = "The store's page shows only the online price for this in-store clearance item."
        }
        let log = entry.tracked.map { model.tracker.log(for: $0.id) }
        detail["signals"] = SignalStack.build(snapshot: entry.snapshot, lead: entry.lead, log: log, now: now).map { signal -> [String: Any] in
            let state = switch signal.state {
            case .met: "met"
            case .notMet: "not met"
            case .unknown: "unknown"
            }
            return ["signal": signal.title, "state": state, "detail": signal.detail]
        }
        if let lead = entry.lead {
            if !lead.states.isEmpty { detail["reported_in"] = Array(lead.states.prefix(12)) }
            if let original = lead.originalCents { detail["original_price"] = Money.string(original) }
        }
        if let log, !log.observations.isEmpty {
            detail["price_history"] = log.observations.suffix(8).map { seen -> [String: Any] in
                var point: [String: Any] = ["when": AssistantText.ago(seen.date, now: now), "from": seen.source.label]
                if let price = seen.priceCents, !seen.isOnlineOnly { point["price"] = Money.priceText(price, retailer: retailer) }
                if let stock = seen.stock { point["stock"] = stock }
                return point
            }
            if let dated = log.tagDate { detail["tag_dated"] = AssistantText.ago(dated, now: now) }
        }
        let place = place(of: entry)
        if let basis = place.note(now: now) { detail["place_basis"] = basis }
        if let spot = place.spot {
            let near = guide.neighbors(of: spot, excluding: entry.snapshot, lead: entry.lead, limit: 4)
            if !near.isEmpty { detail["same_aisle"] = near.map { "\($0.title) (\($0.locationInStore ?? "aisle \(spot.aisle)"))" } }
        }
        if let notes = entry.snapshot?.notes, !notes.isEmpty { detail["notes"] = Array(notes.prefix(4)) }
        return detail
    }
}

/// Small wordings shared by the assistant's tools and its list.
enum AssistantText {
    /// "today", "yesterday", "3 days ago", "5 weeks ago".
    static func ago(_ date: Date, now: Date = .now) -> String {
        let seconds = now.timeIntervalSince(date)
        if seconds < 0 { return "today" }
        if seconds < 3600 { return "within the hour" }
        if seconds < 86_400 { return "\(Int(seconds / 3600)) hour\(seconds < 7200 ? "" : "s") ago" }
        let days = Int(seconds / 86_400)
        if days == 1 { return "yesterday" }
        if days < 14 { return "\(days) days ago" }
        return "\(days / 7) weeks ago"
    }
}
