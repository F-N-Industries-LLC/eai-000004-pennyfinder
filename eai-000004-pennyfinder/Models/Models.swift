import Foundation
import CoreLocation

/// The two retailers the app knows how to read.
enum Retailer: String, Codable, CaseIterable, Identifiable, Sendable {
    case homeDepot
    case lowes

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .homeDepot: "The Home Depot"
        case .lowes: "Lowe's"
        }
    }

    var shortName: String {
        switch self {
        case .homeDepot: "Home Depot"
        case .lowes: "Lowe's"
        }
    }

    /// Query handed to MapKit when looking for stores around the user.
    var mapQuery: String {
        switch self {
        case .homeDepot: "The Home Depot"
        case .lowes: "Lowe's Home Improvement"
        }
    }

    /// A map result must contain this to count as one of the retailer's stores.
    var nameMarker: String {
        switch self {
        case .homeDepot: "home depot"
        case .lowes: "lowe"
        }
    }

    var host: String {
        switch self {
        case .homeDepot: "www.homedepot.com"
        case .lowes: "www.lowes.com"
        }
    }

    /// What the retailer calls its in-store item number.
    var skuLabel: String {
        switch self {
        case .homeDepot: "Store SKU"
        case .lowes: "Item #"
        }
    }

    var itemIDLabel: String {
        switch self {
        case .homeDepot: "Internet #"
        case .lowes: "Web ID"
        }
    }
}

/// A physical store, found through MapKit and matched to the retailer's store number.
struct Store: Codable, Hashable, Identifiable, Sendable {
    var retailer: Retailer
    /// The retailer's own store number (for example "6814"). Nil until resolved.
    var number: String?
    var name: String
    var street: String
    var city: String
    var state: String
    var postalCode: String
    var latitude: Double
    var longitude: Double
    var website: URL?
    /// Path of this store's own page on the retailer's site, e.g. "/l/Keller/TX/Keller/76248/6548".
    var pagePath: String?

    var id: String {
        "\(retailer.rawValue)|\(String(format: "%.4f,%.4f", latitude, longitude))"
    }

    var coordinate: CLLocationCoordinate2D {
        CLLocationCoordinate2D(latitude: latitude, longitude: longitude)
    }

    var location: CLLocation {
        CLLocation(latitude: latitude, longitude: longitude)
    }

    var title: String {
        if let number {
            "\(retailer.shortName) \(shortLocality) #\(number)"
        } else {
            "\(retailer.shortName) \(shortLocality)"
        }
    }

    var shortLocality: String {
        city.isEmpty ? name : city
    }

    /// "2100 Market Street · Riverton, TX 75000". The ZIP stays with the town, as an address
    /// writes it: as a third part it wrapped onto a line of its own ("· 75000").
    var addressLine: String {
        [street, townLine].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    /// "Riverton, TX 75000".
    var townLine: String {
        [[city, state].filter { !$0.isEmpty }.joined(separator: ", "), postalCode]
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }
}

/// What one retailer page said about one product at one store, at one moment.
struct ProductSnapshot: Codable, Hashable, Identifiable, Sendable {
    var retailer: Retailer
    /// The store the retailer's site says it priced this for. May differ from the store asked for.
    var storeNumber: String?
    var storeName: String?
    /// Two-letter state of that store, when known.
    var storeState: String?
    var title: String
    var brand: String?
    /// Home Depot "Internet #" or Lowe's web product ID (the number in the page URL).
    var itemID: String?
    /// Home Depot "Store SKU" or Lowe's "Item #".
    var sku: String?
    var model: String?
    var upc: String?
    var priceCents: Int?
    var wasCents: Int?
    var stock: Int?
    /// Free-text availability when no count is shown, e.g. "Out of stock".
    var stockNote: String?
    var aisle: String?
    var bay: String?
    var clearanceFlag: Bool = false
    var notes: [String] = []
    var url: URL?
    var imageURL: URL?
    var fetchedAt: Date = .now
    /// The code the user scanned or typed that led here.
    var query: String?
    // The fields below were added after snapshots were first saved to disk. They stay optional
    // so files written by older versions still decode.
    /// Department or category, when the source gives one ("Outdoor Power Equipment").
    var category: String?
    /// The source itself flags the item as possibly ringing up at 1¢.
    var possiblePenny: Bool?
    /// "PennyCentral" for Clearance Finder records; nil means the retailer's own site.
    var sourceName: String?
    /// When the source says this store's price was last checked.
    var checkedAt: Date?
    /// That line as the source words it ("Updated 4 hours ago").
    var checkedText: String?
    /// Set on a page reading that was matched to a third party's earlier record of the same
    /// item at the same store: what the record said, and what was taken from it.
    var matchedRecord: RecordFacts?

    /// What a third party's record said about an item, kept beside the retailer's own page
    /// reading so nothing from the record is passed off as read from the page.
    struct RecordFacts: Codable, Hashable, Sendable {
        /// "PennyCentral".
        var sourceName: String
        /// When the source says it last checked the store, if it says.
        var checkedAt: Date?
        var checkedText: String?
        /// When the app read the record.
        var fetchedAt: Date
        /// The record's own figures. They are never copied into the page reading's price,
        /// WAS price or stock.
        var priceCents: Int?
        var wasCents: Int?
        var stock: Int?
        /// The record's availability when it gives no count ("In stock").
        var stockNote: String?
        /// True when the page gave no shelf location and the reading's `aisle` and `bay` are
        /// the record's.
        var suppliedLocation: Bool?
    }

    enum CodingKeys: String, CodingKey {
        case retailer, storeNumber, storeName, storeState, title, brand, itemID, sku, model, upc
        case priceCents, wasCents, stock, stockNote, aisle, bay, clearanceFlag, notes, url, imageURL
        case fetchedAt, query, category, possiblePenny, sourceName, checkedAt, checkedText, matchedRecord
    }

    /// Two items that have no item number are told apart by UPC before falling back to the title.
    var id: String {
        "\(retailer.rawValue)|\(itemID ?? sku ?? upc.map { "upc\($0)" } ?? title)|\(storeNumber ?? "-")"
    }

    /// The WAS price when it is a markdown: an earlier, higher price than the store's own
    /// current one. A WAS price equal to the price is not a markdown, a price of nothing is a
    /// page that showed no price, and Home Depot's online price for an in-store clearance item
    /// (`clearancePriceHidden`) is not the clearance price, so none of those has one.
    var markdownWasCents: Int? {
        guard !clearancePriceHidden, let priceCents, let wasCents, priceCents > 0, wasCents > priceCents else { return nil }
        return wasCents
    }

    /// Whole-number percent off the WAS price, when the markdown is known (see
    /// `markdownWasCents`). Never 100: nothing with a price is 100% off, though rounding gets
    /// there for 1¢ from $12.97.
    var percentOff: Int? {
        guard let priceCents, let was = markdownWasCents else { return nil }
        return min(99, Int((Double(was - priceCents) / Double(was) * 100).rounded()))
    }

    var savingsCents: Int? {
        guard let priceCents, let was = markdownWasCents else { return nil }
        return was - priceCents
    }

    var locationInStore: String? {
        switch (aisle, bay) {
        case let (aisle?, bay?): "Aisle \(aisle), Bay \(bay)"
        case let (aisle?, nil): "Aisle \(aisle)"
        default: nil
        }
    }

    /// Whether the source shows the item on hand at this store: true for a count above zero
    /// (or a note such as "Limited stock"), false when it shows none here, nil when it does
    /// not say.
    ///
    /// Stock at another store is not stock here. A card that offers the item only from a
    /// nearby store ("Nearby only: 5 at Keller (3.8 mi)", or "Pickup Nearby: 1 in stock at
    /// Precinct Line" in files saved by earlier versions) is showing none on hand at this
    /// one, whatever words the note contains.
    var inStock: Bool? { Self.onHand(stock: stock, note: stockNote) }

    /// The rule behind `inStock`, for a count and a note from any source.
    static func onHand(stock: Int?, note: String?) -> Bool? {
        if let stock { return stock > 0 }
        if let note {
            let lower = note.lowercased()
            if lower.contains("nearby") { return false }
            if lower.contains("out of stock") || lower.contains("unavailable") || lower.contains("not available") {
                return false
            }
            if lower.contains("limited") || lower.contains("in stock") { return true }
        }
        return nil
    }
}

extension ProductSnapshot {
    /// Only the retailer is required. Every other field falls back to "not known" when the
    /// file does not have it or holds something this build cannot read, so one odd field
    /// costs that field and not the saved file it sits in. A reading with no `fetchedAt` is
    /// dated to the start of the reference era, never to now: an unknown age must not look
    /// fresh.
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        retailer = try c.decode(Retailer.self, forKey: .retailer)
        storeNumber = SavedFileDecoding.optional(c, .storeNumber)
        storeName = SavedFileDecoding.optional(c, .storeName)
        storeState = SavedFileDecoding.optional(c, .storeState)
        title = SavedFileDecoding.value(c, .title, default: "Item")
        brand = SavedFileDecoding.optional(c, .brand)
        itemID = SavedFileDecoding.optional(c, .itemID)
        sku = SavedFileDecoding.optional(c, .sku)
        model = SavedFileDecoding.optional(c, .model)
        upc = SavedFileDecoding.optional(c, .upc)
        priceCents = SavedFileDecoding.optional(c, .priceCents)
        wasCents = SavedFileDecoding.optional(c, .wasCents)
        stock = SavedFileDecoding.optional(c, .stock)
        stockNote = SavedFileDecoding.optional(c, .stockNote)
        aisle = SavedFileDecoding.optional(c, .aisle)
        bay = SavedFileDecoding.optional(c, .bay)
        clearanceFlag = SavedFileDecoding.value(c, .clearanceFlag, default: false)
        notes = SavedFileDecoding.array(c, .notes)
        url = SavedFileDecoding.optional(c, .url)
        imageURL = SavedFileDecoding.optional(c, .imageURL)
        fetchedAt = SavedFileDecoding.value(c, .fetchedAt, default: Date(timeIntervalSinceReferenceDate: 0))
        query = SavedFileDecoding.optional(c, .query)
        category = SavedFileDecoding.optional(c, .category)
        possiblePenny = SavedFileDecoding.optional(c, .possiblePenny)
        sourceName = SavedFileDecoding.optional(c, .sourceName)
        checkedAt = SavedFileDecoding.optional(c, .checkedAt)
        checkedText = SavedFileDecoding.optional(c, .checkedText)
        matchedRecord = SavedFileDecoding.optional(c, .matchedRecord)
    }
}

/// Decoding for saved files that gives up on one value, never on the whole file.
///
/// A synthesized decoder throws on the first field it cannot read (a filter value a newer
/// build added, a record missing one key), and the caller then loses everything in the file.
/// The stored types that can meet such a field decode through these instead.
nonisolated enum SavedFileDecoding {
    /// The value under a key, or `fallback` when it is missing or unreadable.
    static func value<Value: Decodable, Key: CodingKey>(
        _ container: KeyedDecodingContainer<Key>, _ key: Key, default fallback: Value
    ) -> Value {
        optional(container, key) ?? fallback
    }

    /// The value under a key, or nil when it is missing or unreadable.
    static func optional<Value: Decodable, Key: CodingKey>(_ container: KeyedDecodingContainer<Key>, _ key: Key) -> Value? {
        guard let value = try? container.decodeIfPresent(Value.self, forKey: key) else { return nil }
        return value
    }

    /// One element that is allowed to fail on its own.
    private struct Element<Value: Decodable>: Decodable {
        var value: Value?

        init(from decoder: any Decoder) throws {
            value = try? Value(from: decoder)
        }
    }

    /// The list under a key, without the elements this build cannot read. Empty when the key
    /// is missing or is not a list.
    static func array<Value: Decodable, Key: CodingKey>(_ container: KeyedDecodingContainer<Key>, _ key: Key) -> [Value] {
        let elements: [Element<Value>] = optional(container, key) ?? []
        return elements.compactMap(\.value)
    }

    /// The same for a dictionary keyed by text: an entry that cannot be read is left out.
    static func dictionary<Value: Decodable, Key: CodingKey>(
        _ container: KeyedDecodingContainer<Key>, _ key: Key
    ) -> [String: Value] {
        let entries: [String: Element<Value>] = optional(container, key) ?? [:]
        return entries.compactMapValues(\.value)
    }
}

/// A community report that an item rang up as a penny somewhere.
struct PennyLead: Codable, Hashable, Identifiable, Sendable {
    var retailer: Retailer
    /// Digits only.
    var sku: String
    var itemID: String?
    var title: String
    var pennyCents: Int?
    var originalCents: Int?
    var brand: String?
    var reports: Int?
    /// States named on the entry, most reports first.
    var states: [String] = []
    /// Reports per state, for the states named on the entry.
    var stateReports: [String: Int]?
    /// How many states have reports in all.
    var stateCount: Int?
    /// When it was last reported, as the list words it ("Today") and as a date.
    var lastSeen: String?
    var lastSeenDate: Date?
    var imageURL: URL?
    var sourceName: String
    var sourceURL: URL?

    var id: String { "\(retailer.rawValue)|\(sku)" }
}

/// The filters the community penny list offers, mirrored one for one.
struct LeadFilter: Codable, Hashable, Sendable {
    /// How far back the latest report may be.
    enum Window: String, Codable, CaseIterable, Identifiable, Sendable {
        case week = "7d", twoWeeks = "14d", month = "30d", twoMonths = "60d", quarter = "90d", allTime = "all"

        var id: String { rawValue }

        var label: String {
            switch self {
            case .week: "Last 7 days"
            case .twoWeeks: "Last 14 days"
            case .month: "Last 30 days"
            case .twoMonths: "Last 60 days"
            case .quarter: "Last 90 days"
            case .allTime: "All time"
            }
        }
    }

    enum Sort: String, Codable, CaseIterable, Identifiable, Sendable {
        case newest, oldest, mostReports = "most-reports", alphabetical
        /// The app's own order: leads this store has on hand first, newest within each group.
        case inStockFirst = "in-stock"
        /// The app's own order: the items with the most pointing to them first (`SignalRanker`).
        case strongest

        var id: String { rawValue }

        var label: String {
            switch self {
            case .newest: "Newest first"
            case .oldest: "Oldest first"
            case .mostReports: "Most reports"
            case .alphabetical: "A to Z"
            case .inStockFirst: "In stock at my store first"
            case .strongest: "Strongest signals first"
            }
        }

        /// True for an order the app applies itself, on top of the list's newest-first.
        var isAppOrder: Bool { self == .inStockFirst || self == .strongest }

        /// What the list itself is asked to sort by.
        var siteValue: String {
            isAppOrder ? Sort.newest.rawValue : rawValue
        }
    }

    /// Where the reports came from.
    enum Area: String, Codable, Sendable {
        case everywhere
        /// The state of the user's Home Depot.
        case myState
        /// The city of the user's Home Depot.
        case myCity
        /// A state (and optionally a city) the user picked.
        case chosen
    }

    var window: Window = .month
    var sort: Sort = .newest
    var area: Area = .everywhere
    /// Two-letter state for `.chosen`.
    var state: String?
    /// City for `.chosen`; nil means every city in the state.
    var city: String?
    var search: String = ""

    /// The state and city to ask the list for, given the user's store.
    func place(home: Store?) -> (state: String?, city: String?) {
        switch area {
        case .everywhere: (nil, nil)
        case .myState: (home?.state.nilIfEmpty, nil)
        case .myCity: (home?.state.nilIfEmpty, home?.city.nilIfEmpty)
        case .chosen: (state, state == nil ? nil : city)
        }
    }

    var isDefault: Bool { self == LeadFilter() }

    enum CodingKeys: String, CodingKey {
        case window, sort, area, state, city, search
    }
}

extension LeadFilter {
    /// A choice this build does not know (one a newer build saved) falls back to the default
    /// for that one filter; the rest of the filters, and the file they are saved in, load.
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let plain = LeadFilter()
        window = SavedFileDecoding.value(c, .window, default: plain.window)
        sort = SavedFileDecoding.value(c, .sort, default: plain.sort)
        area = SavedFileDecoding.value(c, .area, default: plain.area)
        state = SavedFileDecoding.optional(c, .state)
        city = SavedFileDecoding.optional(c, .city)
        search = SavedFileDecoding.value(c, .search, default: plain.search)
    }
}

private extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
}

/// An item the user is tracking. It is re-checked at their store automatically.
struct WatchedItem: Codable, Hashable, Identifiable, Sendable {
    var retailer: Retailer
    /// The number used to look it up again (store SKU, UPC or web ID).
    var code: String
    /// The number in the item's page address, when known.
    var pageID: String?
    var title: String
    var imageURL: URL?
    var added: Date = .now
    /// The price the item was first tracked with, when one was read. It may be a store
    /// page's, a record's or a shelf tag's, at whichever store was in play, so it is not a
    /// price to measure a change from: see `changeCents(in:)`.
    var addedPriceCents: Int?
    /// What the user's store showed last time it was checked.
    var snapshot: ProductSnapshot?

    var id: String { "\(retailer.rawValue)|\(code)" }

    /// Cents the item's own price at the store moved since tracking began (negative is a
    /// drop). Nil when there is nothing that can honestly be compared.
    ///
    /// The change is measured inside one source at one store, the way `TrackLog` measures
    /// every change: from the first price the source of the current reading showed for that
    /// store (`TrackLog.series(from:)`) to the price it shows now. `addedPriceCents` is not
    /// used, because it does not say where it came from: it can be a shelf tag's printed
    /// bottom price (1¢ against a page that shows $17.98 is two sources disagreeing, not a
    /// rise of $17.97) or a price read at another store. So:
    /// - a tag's price, read or worked out, is never one end of the change;
    /// - a price from another store is never one end of it;
    /// - Home Depot's online price for an in-store clearance item, a price of nothing, and a
    ///   third party's record of the bottom price are not the item's price, so none of them
    ///   is compared either.
    func changeCents(in log: TrackLog) -> Int? {
        guard let prices = comparedPrices(in: log), prices.start != prices.now else { return nil }
        return prices.now - prices.start
    }

    /// The two prices `changeCents(in:)` is measured between: the first price the source of
    /// the current reading showed for the store, and the price it shows now. Nil when there
    /// is nothing to compare, which is not the same as "no change".
    func comparedPrices(in log: TrackLog) -> (start: Int, now: Int)? {
        guard let snapshot, let now = snapshot.knownPriceCents else { return nil }
        let source: PriceObservation.Source = snapshot.isThirdPartyRecord ? .record : .site
        if source == .record, PennyAnalyzer.isBottomPrice(now, for: retailer) { return nil }
        let series = log.series(from: source)
        // The series is kept to the store its latest reading names. The current reading has
        // to be for that same store.
        if let read = series.last(where: { $0.storeNumber != nil })?.storeNumber, let here = snapshot.storeNumber,
           !StoreIdentity.same(read, here) { return nil }
        guard let start = series.first?.priceCents else { return nil }
        return (start, now)
    }
}

/// What one other store showed for an item.
struct StoreCheck: Identifiable, Hashable, Sendable {
    var store: Store
    var snapshot: ProductSnapshot?
    var failure: String?

    var id: String { store.id }
}

/// A scan or manual lookup the user made, kept for the history list.
struct ScanRecord: Codable, Hashable, Identifiable, Sendable {
    var id: UUID = UUID()
    var code: String
    var retailer: Retailer
    var date: Date = .now
    var snapshot: ProductSnapshot?
    var failure: String?
}

enum Money {
    /// Parses a price as a page, a tag or a person writes it into cents: "1,234.56", "$0.01",
    /// "12", and also "24,99" where the decimal mark is a comma. Nil for text with no
    /// amount in it and for an amount of nothing: "0.00" is a price that failed to show,
    /// not a price.
    ///
    /// Which mark is the decimal one:
    /// - a single comma is a decimal comma only when one or two digits follow it to the end
    ///   of the amount ("24,99", "5,5"), and any points before it group thousands
    ///   ("1.234,56");
    /// - any other comma groups thousands or is punctuation, and is dropped ("1,234",
    ///   "12,345,678", "$24.99,");
    /// - a lone point is a decimal point. Several points are only read when they group
    ///   thousands exactly ("1.234.567"). Anything else with several points is more than
    ///   one amount run together ("$24.97 - $34.97"), and is nil, never a guess.
    static func cents(from text: String?) -> Int? {
        guard let text else { return nil }
        var cleaned = text.filter { ("0"..."9").contains($0) || $0 == "." || $0 == "," }
        if cleaned.count(where: { $0 == "," }) == 1, let comma = cleaned.firstIndex(of: ",") {
            let whole = cleaned[..<comma], fraction = cleaned[cleaned.index(after: comma)...]
            if (1...2).contains(fraction.count), !fraction.contains("."),
               !whole.contains(".") || isGrouped(whole, by: ".") {
                cleaned = String(whole.filter { $0 != "." }) + "." + String(fraction)
            }
        }
        cleaned.removeAll { $0 == "," }
        if cleaned.count(where: { $0 == "." }) > 1 {
            guard isGrouped(cleaned[...], by: ".") else { return nil }
            cleaned.removeAll { $0 == "." }
        }
        guard !cleaned.isEmpty, let value = Double(cleaned) else { return nil }
        return cents(from: value)
    }

    /// "1.234.567": one to three digits, then groups of exactly three.
    private static func isGrouped(_ text: Substring, by mark: Character) -> Bool {
        let groups = text.split(separator: mark, omittingEmptySubsequences: false)
        guard groups.count > 1, let first = groups.first, (1...3).contains(first.count) else { return false }
        return groups.dropFirst().allSatisfy { $0.count == 3 }
    }

    /// Nil for an amount of nothing (see `cents(from:)` for text) and for anything that is
    /// not a positive, finite number.
    static func cents(from value: Double?) -> Int? {
        // Nothing sold in these stores costs a billion dollars; a figure that size is a run
        // of digits that was never a price (and would not fit in an `Int` of cents).
        guard let value, value.isFinite, value > 0, value < 1_000_000_000 else { return nil }
        let cents = Int((value * 100).rounded())
        return cents > 0 ? cents : nil
    }

    /// "$8.74". A missing price is "No price", in words.
    static func string(_ cents: Int?) -> String {
        guard let cents else { return "No price" }
        return String(format: "$%d.%02d", cents / 100, cents % 100)
    }
}
