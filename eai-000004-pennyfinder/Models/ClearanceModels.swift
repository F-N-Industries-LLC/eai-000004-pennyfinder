import Foundation

/// The two lists the Deals screen can show for a retailer.
enum DealsMode: String, CaseIterable, Identifiable, Codable, Sendable {
    /// The community list ("Reported pennies"): items shoppers reported at 1¢, checked
    /// against the user's store, with the user's tracked items above and PennyCentral's
    /// possible pennies below.
    case penny
    /// Items marked down at the user's store that have not reached the bottom price.
    case clearance

    var id: String { rawValue }

    var label: String {
        switch self {
        case .penny: "Reported pennies"
        case .clearance: "Clearance"
        }
    }

    /// The lists a retailer has. Only Home Depot has a community penny list; Lowe's has
    /// clearance alone, so its screen shows no switch.
    static func available(for retailer: Retailer) -> [DealsMode] {
        switch retailer {
        case .homeDepot: [.penny, .clearance]
        case .lowes: [.clearance]
        }
    }
}

/// How the app knows what it is showing for an item. The wording matters: a price is only
/// called a penny when a page or a register actually showed one.
enum Evidence: String, Codable, Sendable {
    /// The retailer's own page showed this price for the store.
    case storePage
    /// A shopper reported it ringing up at the bottom price somewhere.
    case reportedPenny
    /// A third-party record flags it as possibly at the bottom price. A guess, not a report.
    case possiblePenny
    /// A third-party record of the store's clearance price, made at some earlier time.
    case recordedClearance
    /// Read off a shelf tag by the camera.
    case shelfTag
    /// Home Depot lists the item as in-store clearance at this store but shows only its online
    /// price. The clearance price is on the shelf tag; the price held is not it.
    case onlinePriceOnly
    /// On Home Depot's in-store clearance listing, which also covers nearby stores, without
    /// being marked as clearance at this store. Not evidence of clearance here.
    case listedNearby

    var label: String {
        switch self {
        case .storePage: "Store page"
        case .reportedPenny: "Reported penny"
        case .possiblePenny: "Possible penny"
        case .recordedClearance: "Recorded clearance"
        case .shelfTag: "Shelf tag"
        case .onlinePriceOnly: "Online price only"
        case .listedNearby: "Clearance nearby"
        }
    }
}

extension ProductSnapshot {
    /// When the price in this snapshot was true, as far as the source says: the source's own
    /// check time when it gives one, else when the page was read.
    ///
    /// For a third party's record with no check time this is only when the app read it, which
    /// says nothing about the record's age. Use `knownDataDate` wherever age matters.
    var dataDate: Date { checkedAt ?? fetchedAt }

    /// When the price was true, where that is known: the reading time for the retailer's own
    /// page, the source's check time for a record. Nil for a record that gives no age.
    var knownDataDate: Date? { isThirdPartyRecord ? checkedAt : fetchedAt }

    /// Who said so: "PennyCentral" for Clearance Finder records, else the retailer's site.
    var sourceLabel: String { sourceName ?? retailer.host }

    /// True for a record someone else made earlier, rather than a page read for this store now.
    var isThirdPartyRecord: Bool { sourceName != nil }

    /// True for an item from Home Depot's In-Store Clearance listing that the site does not
    /// mark as clearance at the store asked for. The listing spans nearby stores, so such an
    /// item is most likely on clearance at one of them: either the card shows no stock here
    /// (`RetailerClient.clearanceNearbyNote`, stock note "Nearby only: …"), or this store
    /// stocks it and the card does not call it clearance (`clearanceUnmarkedNote`).
    /// It is not counted as clearance at the user's store.
    var clearanceElsewhere: Bool {
        guard !isThirdPartyRecord, !clearanceFlag else { return false }
        return notes.contains(RetailerClient.clearanceNearbyNote) || notes.contains(RetailerClient.clearanceUnmarkedNote)
    }

    var evidence: Evidence {
        if isThirdPartyRecord { return possiblePenny == true ? .possiblePenny : .recordedClearance }
        if clearanceElsewhere { return .listedNearby }
        if clearancePriceHidden { return .onlinePriceOnly }
        return .storePage
    }

    /// The store's own current price for the item, when a source showed it. Nil when Home
    /// Depot showed only the online price of an in-store clearance item, and for a price of
    /// nothing, which is a page that failed to show one.
    var knownPriceCents: Int? {
        guard !clearancePriceHidden, let priceCents, priceCents > 0 else { return nil }
        return priceCents
    }

    /// Where the item sits in the markdown run, judged by depth alone (a page gives no tag date).
    /// Unknown when the clearance price is not shown. The retailer is passed on because the
    /// bottom price differs: 2¢ is the bottom price at Lowe's and an ordinary price at Home
    /// Depot.
    var markdownStage: MarkdownStage {
        TagRules.stage(percentOff: percentOff, daysSinceTagDate: nil, priceCents: knownPriceCents, retailer: retailer)
    }

    /// Numbers that identify the same product across sources.
    var matchKeys: [String] {
        var keys: [String] = []
        if let sku, !sku.isEmpty { keys.append("s:\(sku)") }
        if let itemID, !itemID.isEmpty { keys.append("i:\(itemID)") }
        if let upc, !upc.isEmpty { keys.append("u:\(upc)") }
        return keys
    }

    // MARK: Wording for a third party's record

    /// How old a third party's record is, for use inside a sentence: "updated 2 days ago".
    ///
    /// The source words its age relative to when its page was read ("Updated 2 days ago"), so
    /// those words are only repeated while the reading is fresh; after that the time they stood
    /// for is used. A record that gives no age says so. It is never dated by when the app read
    /// it, because that would pass the reading off as the source's own check.
    func recordAgeText(now: Date = .now) -> String {
        Self.recordAge(checkedAt: checkedAt, checkedText: checkedText, fetchedAt: fetchedAt, now: now)
    }

    static func recordAge(checkedAt: Date?, checkedText: String?, fetchedAt: Date, now: Date = .now) -> String {
        let words = checkedText?.nilIfBlank.map { $0.prefix(1).lowercased() + $0.dropFirst() }
        if let words, now.timeIntervalSince(fetchedAt) < 3_600 { return words }
        // A check time ahead of the clock is a clock that was changed, not an age.
        if let checkedAt, checkedAt <= now { return "updated \(checkedAt.agoText)" }
        if let words { return "\(words) when it was read \(fetchedAt.agoText)" }
        return "age not given"
    }

    /// For a page reading matched to a third party's record: what the record said, in full
    /// sentences, so the item page can show it beside what the page said. Empty otherwise.
    func matchedRecordLines(now: Date = .now) -> [String] {
        guard let record = matchedRecord, !isThirdPartyRecord else { return [] }
        let age = record.ageText(now: now)
        var lines: [String] = []
        // A recorded price of nothing is a record with no price, so it is not quoted.
        if let price = record.priceCents, price > 0, price != knownPriceCents {
            // A recorded bottom price is worded as the verdict words a record of one.
            let bottom = record.isBottomPrice(for: retailer)
            lines.append("\(record.sourceName) recorded \(PennyAnalyzer.amountText(price)) at this store, \(age). A record from earlier, not a live price\(bottom ? " and not a register scan" : "").")
        }
        if let stock = record.stock, self.stock == nil {
            lines.append("\(record.sourceName)'s record lists \(stock) on hand at this store, \(age). The store page gave no count.")
        } else if inStock == nil, record.stock == nil, let note = record.stockNote?.nilIfBlank {
            lines.append("\(record.sourceName)'s record shows it as “\(note)” at this store, \(age). The store page did not say.")
        }
        if record.suppliedLocation == true, let place = locationInStore {
            lines.append("\(place) is from \(record.sourceName)'s record, \(age). The store page gave no shelf location.")
        }
        return lines
    }

    /// Whether any source shows the item on hand at this store: the page's own word when it
    /// says anything about stock here, else the matched record's. A page that shows none here
    /// (or stock at a nearby store only) stands against an older record that lists some.
    ///
    /// The "In stock" filter and the in-stock-first order use this, so reading the store's
    /// page never drops an item that its record alone would have kept.
    ///
    /// The same holds for a record that Home Depot's listing shows for a nearby store only
    /// (`siteShowsNoneHere`): the site's "none here" is the newer word.
    var onHandBySource: Bool? {
        if siteShowsNoneHere { return false }
        return inStock ?? matchedRecord?.onHand
    }

    /// True for a third party's record of an item that Home Depot's site, read since, shows
    /// with none on hand at this store (`ClearanceStore.noting(card:on:)`).
    var siteShowsNoneHere: Bool {
        isThirdPartyRecord && notes.contains(ClearanceStore.cardShowsNoneHereNote)
    }

    /// What Home Depot's listing card said about this store, for a record it was matched to.
    var cardNoteOnRecord: String? {
        guard isThirdPartyRecord else { return nil }
        return notes.first { $0 == ClearanceStore.cardShowsNoneHereNote || $0 == ClearanceStore.cardUnmarkedHereNote }
    }

    /// The same in one short line for a list row: "PennyCentral record, updated 2 days ago:
    /// recorded $10.92 · aisle is from the record". Nil when nothing from a record is on show.
    func matchedRecordRowLine(now: Date = .now) -> String? {
        guard let record = matchedRecord, !isThirdPartyRecord else { return nil }
        var parts: [String] = []
        if let price = record.priceCents, price > 0, price != knownPriceCents { parts.append("recorded \(PennyAnalyzer.amountText(price))") }
        // The record's stock is only named when the page says nothing about stock here.
        if inStock == nil, let stock = record.stockText { parts.append(stock) }
        if record.suppliedLocation == true, locationInStore != nil { parts.append("aisle is from the record") }
        guard !parts.isEmpty else { return nil }
        return "\(record.sourceName) record, \(record.ageText(now: now)): \(parts.joined(separator: " · "))"
    }
}

extension ProductSnapshot.RecordFacts {
    /// What a page reading keeps of a third party's record it was matched to.
    init(of record: ProductSnapshot) {
        self.init(sourceName: record.sourceLabel, checkedAt: record.checkedAt, checkedText: record.checkedText,
                  fetchedAt: record.fetchedAt, priceCents: record.priceCents, wasCents: record.wasCents,
                  stock: record.stock, stockNote: record.stockNote, suppliedLocation: nil)
    }

    /// Whether the record lists the item on hand (see `ProductSnapshot.inStock`).
    var onHand: Bool? { ProductSnapshot.onHand(stock: stock, note: stockNote) }

    /// "2 on hand", "none on hand" or the record's own note ("in stock"), for a row.
    var stockText: String? {
        if let stock { return stock > 0 ? "\(stock) on hand" : "none on hand" }
        return stockNote?.nilIfBlank.map { $0.prefix(1).lowercased() + $0.dropFirst() }
    }

    /// True when the record's price is exactly the retailer's bottom price (1¢ at Home Depot,
    /// 2¢ at Lowe's).
    func isBottomPrice(for retailer: Retailer) -> Bool {
        PennyAnalyzer.isBottomPrice(priceCents, for: retailer)
    }

    /// See `ProductSnapshot.recordAgeText(now:)`.
    func ageText(now: Date = .now) -> String {
        ProductSnapshot.recordAge(checkedAt: checkedAt, checkedText: checkedText, fetchedAt: fetchedAt, now: now)
    }
}

/// The filters on the Clearance list. Everything is applied on the phone to what was read;
/// nothing here changes what the sites are asked for.
struct ClearanceFilter: Codable, Hashable, Sendable {
    /// How deep the markdown must be.
    enum Depth: String, Codable, CaseIterable, Identifiable, Sendable {
        case any, early, middle, late, nearPenny, deepest

        var id: String { rawValue }

        var label: String {
            switch self {
            case .any: "Any markdown"
            case .early: "Early (under 30%)"
            case .middle: "Middle (30 to 59%)"
            case .late: "Late (60% or more)"
            case .nearPenny: "75% off or more"
            case .deepest: "90% off or more"
            }
        }

        var shortLabel: String {
            switch self {
            case .any: "Markdown"
            case .early: "Early"
            case .middle: "Middle"
            case .late: "60%+"
            case .nearPenny: "75%+"
            case .deepest: "90%+"
            }
        }

        func matches(percentOff: Int?) -> Bool {
            switch self {
            case .any: true
            case .early: percentOff.map { $0 > 0 && $0 < 30 } ?? false
            case .middle: percentOff.map { $0 >= 30 && $0 < 60 } ?? false
            case .late: (percentOff ?? 0) >= 60
            case .nearPenny: (percentOff ?? 0) >= 75
            case .deepest: (percentOff ?? 0) >= 90
            }
        }
    }

    enum PriceCap: Int, Codable, CaseIterable, Identifiable, Sendable {
        case any = 0, five = 500, ten = 1000, twentyFive = 2500, fifty = 5000, hundred = 10000

        var id: Int { rawValue }

        var label: String {
            self == .any ? "Any price" : "Under $\(rawValue / 100)"
        }
    }

    /// How old the reading may be.
    enum Freshness: String, Codable, CaseIterable, Identifiable, Sendable {
        case any, day, threeDays, week

        var id: String { rawValue }

        var label: String {
            switch self {
            case .any: "Any age"
            case .day: "Checked in the last day"
            case .threeDays: "Checked in the last 3 days"
            case .week: "Checked in the last week"
            }
        }

        var shortLabel: String {
            switch self {
            case .any: "Any age"
            case .day: "Last day"
            case .threeDays: "Last 3 days"
            case .week: "Last week"
            }
        }

        var maxAge: TimeInterval? {
            switch self {
            case .any: nil
            case .day: 86_400
            case .threeDays: 3 * 86_400
            case .week: 7 * 86_400
            }
        }
    }

    enum Source: String, Codable, CaseIterable, Identifiable, Sendable {
        case all, storeSite, records

        var id: String { rawValue }

        func label(for retailer: Retailer) -> String {
            switch self {
            case .all: "All sources"
            case .storeSite: "\(retailer.shortName) site only"
            case .records: "PennyCentral records only"
            }
        }
    }

    enum Sort: String, Codable, CaseIterable, Identifiable, Sendable {
        case biggestMarkdown, lowestPrice, biggestSaving, newestCheck, inStockFirst, aisle
        /// The items with the most pointing to them first (`SignalRanker`).
        case strongestSignals

        var id: String { rawValue }

        var label: String {
            switch self {
            case .biggestMarkdown: "Biggest markdown"
            case .lowestPrice: "Lowest price"
            case .biggestSaving: "Biggest saving"
            case .newestCheck: "Most recently checked"
            case .inStockFirst: "In stock here first"
            case .aisle: "By aisle (walk order)"
            case .strongestSignals: "Strongest signals first"
            }
        }
    }

    var depth: Depth = .any
    var priceCap: PriceCap = .any
    var freshness: Freshness = .any
    var source: Source = .all
    var sort: Sort = .biggestMarkdown
    var inStockOnly = false
    var possiblePennyOnly = false
    /// One category, as the source words it; nil means all.
    var category: String?
    var search = ""

    var isDefault: Bool { self == ClearanceFilter() }

    enum CodingKeys: String, CodingKey {
        case depth, priceCap, freshness, source, sort, inStockOnly, possiblePennyOnly, category, search
    }

    /// A choice this build does not know (one a newer build saved, or a damaged value) falls
    /// back to the default for that one filter. The other filters, and everything else in the
    /// file the filters are saved in, still load.
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        depth = SavedFileDecoding.value(c, .depth, default: .any)
        priceCap = SavedFileDecoding.value(c, .priceCap, default: .any)
        freshness = SavedFileDecoding.value(c, .freshness, default: .any)
        source = SavedFileDecoding.value(c, .source, default: .all)
        sort = SavedFileDecoding.value(c, .sort, default: .biggestMarkdown)
        inStockOnly = SavedFileDecoding.value(c, .inStockOnly, default: false)
        possiblePennyOnly = SavedFileDecoding.value(c, .possiblePennyOnly, default: false)
        category = SavedFileDecoding.optional(c, .category)
        search = SavedFileDecoding.value(c, .search, default: "")
    }

    init() {}

    /// How many filters narrow the list (sort order does not).
    var activeCount: Int {
        var count = 0
        if depth != .any { count += 1 }
        if priceCap != .any { count += 1 }
        if freshness != .any { count += 1 }
        if source != .all { count += 1 }
        if inStockOnly { count += 1 }
        if possiblePennyOnly { count += 1 }
        if category != nil { count += 1 }
        if !search.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { count += 1 }
        return count
    }

    /// Whether an item passes the filters.
    ///
    /// Three kinds of item have something unknown, and each filter treats the unknown the
    /// same way: an item is only kept by a filter it is known to pass.
    /// - Home Depot's in-store clearance items that show only the online price
    ///   (`clearancePriceHidden`) have no known markdown, so any depth filter other than "any"
    ///   leaves them out. Their clearance price is at or below the online price, so a price cap
    ///   keeps one only when the online price is already under the cap.
    /// - A third party's record that gives no age is left out by any data-age filter.
    /// - Stock shown only at a nearby store is not stock here (`ProductSnapshot.inStock`). When
    ///   the page says nothing about stock, a matched record's stock counts, as it would have
    ///   had the page not been read (`onHandBySource`).
    func matches(_ item: ProductSnapshot, now: Date) -> Bool {
        guard depth.matches(percentOff: item.percentOff) else { return false }
        if priceCap != .any {
            let online = item.clearancePriceHidden ? item.priceCents.flatMap { $0 > 0 ? $0 : nil } : nil
            guard let ceiling = item.knownPriceCents ?? online, ceiling < priceCap.rawValue else { return false }
        }
        if let maxAge = freshness.maxAge {
            guard let date = item.knownDataDate, now.timeIntervalSince(date) <= maxAge else { return false }
        }
        switch source {
        case .all: break
        case .storeSite: if item.isThirdPartyRecord { return false }
        case .records: if !item.isThirdPartyRecord { return false }
        }
        if inStockOnly, item.onHandBySource != true { return false }
        if possiblePennyOnly, item.possiblePenny != true { return false }
        return matchesText(item)
    }

    /// The category and search filters alone.
    private func matchesText(_ item: ProductSnapshot) -> Bool {
        if let category, item.category != category { return false }
        let words = search.lowercased().split(whereSeparator: \.isWhitespace)
        if !words.isEmpty {
            let digits = search.filter(\.isNumber)
            let haystack = [item.title, item.brand, item.model, item.category, item.sku, item.itemID, item.upc]
                .compactMap { $0?.lowercased() }.joined(separator: " ")
            // "1006-605-421" should find SKU 1006605421.
            let numberHit = digits.count >= 4 && haystack.contains(digits)
            if !numberHit, !words.allSatisfy({ haystack.contains($0) }) { return false }
        }
        return true
    }

    /// How many items the markdown-depth and price filters leave out only because Home Depot
    /// does not show their clearance price, for the count line to say so.
    func hiddenPriceLeftOut(of items: [ProductSnapshot], now: Date = .now) -> Int {
        guard depth != .any || priceCap != .any else { return 0 }
        var loose = self
        loose.depth = .any
        loose.priceCap = .any
        return items.count { $0.clearancePriceHidden && loose.matches($0, now: now) && !matches($0, now: now) }
    }

    /// The items listed apart from the store's own clearance (those only a nearby store has)
    /// that pass the search and category filters, in the order they were read. The other
    /// filters are about this store's price, markdown and stock, which these items do not have.
    func applyToNearby(_ items: [ProductSnapshot]) -> [ProductSnapshot] {
        items.filter(matchesText)
    }

    /// The items that pass, in the chosen order. Ties keep the order the list was read in.
    ///
    /// An item that lacks what the order sorts on comes after every item that has it, in the
    /// order it was read: an item with no known markdown (no WAS price, or only Home Depot's
    /// online price) after those with one under "Biggest markdown" and "Biggest saving", an
    /// item with no known clearance price last under "Lowest price", a record with no age last
    /// under "Most recently checked". The online price of a `clearancePriceHidden` item is
    /// never used to rank it.
    /// - Parameter strength: Each item's signal score, for "Strongest signals first". The
    ///   filter knows only the reading; the reports and the tracking log that the score also
    ///   draws on are the caller's. Without it that order falls back to the biggest markdown.
    func apply(to items: [ProductSnapshot], now: Date = .now, strength: ((ProductSnapshot) -> Int)? = nil) -> [ProductSnapshot] {
        let kept = items.filter { matches($0, now: now) }
        func ordered(_ before: (ProductSnapshot, ProductSnapshot) -> Bool?) -> [ProductSnapshot] {
            kept.enumerated().sorted { lhs, rhs in
                before(lhs.element, rhs.element) ?? (lhs.offset < rhs.offset)
            }.map(\.element)
        }
        /// Known values first, in the given order; unknown ones after, as read.
        func byKnown<Value: Comparable>(_ value: (ProductSnapshot) -> Value?, ascending: Bool) -> [ProductSnapshot] {
            ordered { l, r in
                switch (value(l), value(r)) {
                case let (a?, b?): a == b ? nil : (ascending ? a < b : a > b)
                case (_?, nil): true
                case (nil, _?): false
                case (nil, nil): nil
                }
            }
        }
        switch sort {
        case .biggestMarkdown:
            return byKnown(\.percentOff, ascending: false)
        case .lowestPrice:
            return byKnown(\.knownPriceCents, ascending: true)
        case .biggestSaving:
            return byKnown(\.savingsCents, ascending: false)
        case .newestCheck:
            return byKnown(\.knownDataDate, ascending: false)
        case .inStockFirst:
            return ordered { l, r in
                let a = l.onHandBySource == true, b = r.onHandBySource == true
                return a == b ? nil : a
            }
        case .aisle:
            return ordered { l, r in
                let a = Self.walkKey(l), b = Self.walkKey(r)
                return a == b ? nil : a < b
            }
        case .strongestSignals:
            guard let strength else { return byKnown(\.percentOff, ascending: false) }
            // Worked out once an item, not once a comparison.
            let scores = Dictionary(kept.map { ($0.id, strength($0)) }, uniquingKeysWith: { first, _ in first })
            return ordered { l, r in
                let a = scores[l.id] ?? 0, b = scores[r.id] ?? 0
                return a == b ? nil : a > b
            }
        }
    }

    /// Sorts "02" before "10" before "BW", and items with no location last.
    private static func walkKey(_ item: ProductSnapshot) -> String {
        guard let aisle = item.aisle, !aisle.isEmpty else { return "~" }
        func padded(_ text: String) -> String {
            Int(text).map { String(format: "%04d", $0) } ?? "9\(text)"
        }
        return padded(aisle) + "|" + padded(item.bay ?? "")
    }
}
