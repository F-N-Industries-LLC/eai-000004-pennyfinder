import Foundation

/// Reads PennyCentral's public "Home Depot Clearance Finder" (pennycentral.com/clearance) for
/// one store.
///
/// The Finder lists what its community-run checks recorded at a store: the clearance price, the
/// regular ("retail reference") price, the count on hand, the shelf location and when the store
/// was last checked. It also labels items that may ring up at 1¢ ("Possible penny"). These are
/// records made by someone else at some earlier time, not what the store's register says now,
/// so every item carries `sourceName`, and the page's own "Updated" line once its sheet has
/// been read.
///
/// The page is read once, as it first arrives: the count line, the store bar and the first
/// batch of result cards. Nothing on the page is pressed. The page's "Show more" button and
/// its item sheets are left to a person using the page; the app never adds a batch and
/// never opens a sheet from the list.
///
/// What the list alone does not give, and so what a record lacks until its own sheet is
/// read: the count on hand, the shelf location, the store SKU and UPC, the exact regular
/// price (the card shows only the percent off, so the regular price is worked out from it
/// and marked as such) and the line saying when the store was last checked. One item's sheet
/// can be read on its own, when the user opens that item, by loading the Finder at that
/// item's address: `detail(for:store:)`. That is one page load for one item, never a loop.
final class ClearanceFinderService {
    static let sourceName = "PennyCentral"
    static let pageURL = URL(string: "https://www.pennycentral.com/clearance")!

    /// The Finder's own views of a store, mirrored one for one.
    enum Listing: Hashable, Sendable {
        /// Everything recorded as clearance that the store has on hand (the page's default).
        case inStock
        /// Items labelled "Possible penny", on hand or not, optionally only those flagged
        /// within a recent window. A store can have hundreds without a window.
        case possiblePennies(within: PennyAge?)
        /// Everything recorded, including items out of stock. Often thousands of items.
        case everything
    }

    /// The Finder's "Last 24h / 7 days / 14 days" choices for possible pennies.
    enum PennyAge: String, CaseIterable, Hashable, Sendable {
        case day = "1d", week = "7d", twoWeeks = "14d"
    }

    /// What one reading of the Finder returned.
    struct Result: Sendable {
        /// One snapshot per item, in the page's "Best deals" order.
        var items: [ProductSnapshot]
        /// How many items the page says match; more than `items.count` when the site has more
        /// than the batch the page arrives with.
        var total: Int?
        /// The categories the items carry, most items first.
        var categories: [String]
        /// False when the Finder has no records at all for the store.
        var storeHasData: Bool
        /// Anything the user should know about this reading (first batch only, no data, and so on).
        var note: String?
        /// The store's name as the Finder gives it ("North Fort Worth").
        var storeName: String?
    }

    /// PennyCentral's one tab, shared with the penny list.
    let session = WebSession.pennyCentral
    private let work = SerialWork.shared
    /// How `notes` marks a regular price that was worked out rather than read.
    private static let derivedPricePrefix = "Regular price worked out from the "

    /// The Finder's address for a store and view. The page keeps its whole state in the address:
    /// `stores` (up to ten numbers, comma separated), `oos=1` to include out-of-stock items,
    /// `penny=1` for possible pennies only and `pennyAge` for how recently they were flagged.
    static func url(storeNumber: String, listing: Listing = .inStock) -> URL {
        // The Finder writes store numbers without leading zeros ("121" for store 0121).
        let number = Int(storeNumber).map(String.init) ?? storeNumber
        var items = [URLQueryItem(name: "stores", value: number)]
        switch listing {
        case .inStock:
            break
        case .everything:
            items.append(URLQueryItem(name: "oos", value: "1"))
        case .possiblePennies(let age):
            items.append(URLQueryItem(name: "oos", value: "1"))
            items.append(URLQueryItem(name: "penny", value: "1"))
            if let age { items.append(URLQueryItem(name: "pennyAge", value: age.rawValue)) }
        }
        return pageURL.appending(queryItems: items)
    }

    /// The Finder's address that opens one item's detail sheet for a store. Out-of-stock records
    /// are included (`oos=1`); without that the sheet has nothing for an item the store is out of.
    static func url(storeNumber: String, item: String) -> URL {
        url(storeNumber: storeNumber, listing: .everything).appending(queryItems: [URLQueryItem(name: "item", value: item)])
    }

    /// Clearance recorded for one Home Depot store that the store has on hand.
    func fetch(store: Store) async throws -> Result {
        try await fetch(store: store, listing: .inStock)
    }

    /// One of the Finder's views for a store: one page load, read as the page arrives.
    func fetch(store: Store, listing: Listing) async throws -> Result {
        let number = try Self.number(of: store)
        return try await work.run { [self] in
            try await read(store: store, number: number, listing: listing)
        }
    }

    /// Reads one item's detail sheet and returns the snapshot with the store's details filled
    /// in. It opens the Finder at that item's own address, so it works whether or not the item
    /// is in a list just read. One page load: use it for an item the user opens, not in a loop.
    func detail(for snapshot: ProductSnapshot, store: Store) async throws -> ProductSnapshot {
        let number = try Self.number(of: store)
        guard let item = snapshot.itemID, !item.isEmpty, item.allSatisfy(\.isNumber) else {
            throw ScrapeError.notFound("this item on the Clearance Finder (it has no Home Depot item number)")
        }
        return try await work.run { [self] in
            try await readDetail(for: snapshot, item: item, number: number)
        }
    }

    private func readDetail(for snapshot: ProductSnapshot, item: String, number: String) async throws -> ProductSnapshot {
        try await load(Self.url(storeNumber: number, item: item))
        let sheet: PageFinderSheet
        do {
            sheet = try await session.poll(
                PageScripts.clearanceFinderSheet(store: number), as: PageFinderSheet.self,
                timeout: 20, what: "opening the item on the Clearance Finder",
                until: { $0.open && $0.item == item && $0.storeNum != nil }
            )
        } catch ScrapeError.timedOut {
            try await throwIfBlocked()
            throw ScrapeError.notFound("item \(item) at store #\(number) on the Clearance Finder")
        }
        var detailed = snapshot
        Self.apply(sheet, to: &detailed, now: .now)
        await leavePage()
        return detailed
    }

    /// What the Finder's sheet for one item says of its shelf at the store.
    struct Shelf: Sendable {
        var aisle: String
        var bay: String?
        var sku: String?
        var upc: String?
        /// "Updated 4 hours ago".
        var checkedText: String?
    }

    /// The shelf location the Finder records for one Home Depot item at the store, by the
    /// item's number. One page load, and a short wait: nil when the Finder has no record of
    /// the item at this store, or its record gives no aisle. A record keeps its aisle after
    /// the store has sold out, which the store's own page does not.
    func shelf(item: String, store: Store) async throws -> Shelf? {
        let number = try Self.number(of: store)
        guard !item.isEmpty, item.allSatisfy(\.isNumber) else { return nil }
        return try await work.run { [self] in
            try await readShelf(item: item, number: number)
        }
    }

    private func readShelf(item: String, number: String) async throws -> Shelf? {
        try await load(Self.url(storeNumber: number, item: item))
        var found: Shelf?
        do {
            let sheet = try await session.poll(
                PageScripts.clearanceFinderSheet(store: number), as: PageFinderSheet.self,
                timeout: 8, what: "opening the item on the Clearance Finder",
                until: { $0.open && $0.item == item && $0.storeNum != nil }
            )
            if let aisle = sheet.aisle?.nilIfBlank {
                found = Shelf(
                    aisle: aisle, bay: sheet.bay?.nilIfBlank, sku: sheet.sku,
                    upc: sheet.upc.flatMap { BarcodeNormalizer.normalize($0)?.digits ?? $0 },
                    checkedText: sheet.checked?.nilIfBlank
                )
            }
        } catch ScrapeError.timedOut {
            try await throwIfBlocked()
        }
        await leavePage()
        return found
    }

    private static func number(of store: Store) throws -> String {
        guard store.retailer == .homeDepot else {
            throw ScrapeError.unexpected("The Clearance Finder covers Home Depot stores only.")
        }
        guard let number = store.number, !number.isEmpty else {
            throw ScrapeError.storeNotSet("\(store.title) (store number unknown)")
        }
        return number
    }

    // MARK: Reading the page

    /// One page load. A load that times out is reported as it is, not tried again.
    private func load(_ url: URL) async throws {
        try await session.load(url)
    }

    /// Throws when the page is showing a human check. The page is left as it is for the user.
    private func throwIfBlocked() async throws {
        if let page = try? await session.read(PageScripts.clearanceFinder, as: PageFinder.self), page.kind == "blocked" {
            throw session.reportBlocked()
        }
    }

    private func read(store: Store, number: String, listing: Listing) async throws -> Result {
        try await load(Self.url(storeNumber: number, listing: listing))
        let page = try await session.poll(
            PageScripts.clearanceFinder, as: PageFinder.self,
            timeout: 30, what: "loading the PennyCentral Clearance Finder"
        ) { page in
            if page.kind == "blocked" { throw self.session.reportBlocked() }
            if page.kind == "picker" { throw ScrapeError.storeNotSet("\(store.title): the Clearance Finder didn't accept the store") }
            return page.kind == "list" || page.kind == "empty"
        }
        if let shown = page.storeNum, !StoreIdentity.same(shown, number) {
            throw ScrapeError.storeNotSet("\(store.title): the Clearance Finder is showing store \(shown)")
        }

        let result = Self.result(from: page, store: store, number: number, listing: listing, now: .now)
        await leavePage()
        return result
    }

    /// Turns one reading of the page into a result. The page is read once, so this is the
    /// whole of it: the cards it arrived with, and a note when the site has more than those.
    static func result(from page: PageFinder, store: Store, number: String, listing: Listing, now: Date) -> Result {
        // The Finder names stores it knows; "Store #9999" is its placeholder for one it doesn't.
        let storeName = page.storeName.flatMap { $0.nilIfBlank }.flatMap { $0 == "Store" ? nil : $0 }
        let total = page.total.flatMap { Int($0) }
        var seen: Set<String> = []
        var items = page.items.filter { seen.insert($0.item).inserted }.map { card in
            snapshot(card: card, sheet: nil, store: store, number: number, storeName: storeName, listing: listing, now: now)
        }
        noteSharedSKUs(in: &items)
        var notes: [String] = []
        var hasData = true
        if items.isEmpty {
            switch listing {
            case .inStock, .everything:
                hasData = false
                notes.append(storeName == nil
                    ? "PennyCentral doesn't list Home Depot store #\(number)."
                    : "PennyCentral has no clearance on record at \(storeName ?? store.title) right now.")
            case .possiblePennies:
                hasData = storeName != nil
                notes.append("PennyCentral flags no possible penny items at this store right now.")
            }
        } else if let total, total > items.count {
            notes.append("Showing the first \(items.count) of \(total) records. The rest are on PennyCentral's own page.")
        }
        return Result(
            items: items, total: total, categories: categories(in: items), storeHasData: hasData,
            note: notes.isEmpty ? nil : notes.joined(separator: " "), storeName: storeName
        )
    }

    /// Closes the Finder once it has been read. Left open, the page keeps running its adverts
    /// and timers for a visitor who is no longer looking, and that work slows the retailer tabs
    /// enough for their listings to come up short. A page that failed to read is left as it is,
    /// so a human check stays there for the user to clear.
    private func leavePage() async {
        guard let blank = URL(string: "about:blank") else { return }
        try? await session.load(blank, timeout: 5)
    }

    // MARK: Turning the page's text into snapshots

    static func snapshot(
        card: PageFinder.Item, sheet: PageFinderSheet?, store: Store, number: String,
        storeName: String?, listing: Listing, now: Date
    ) -> ProductSnapshot {
        let price = Money.cents(from: card.price)
        var notes: [String] = []
        var was: Int?
        if let price, let regular = Money.cents(from: card.regular), regular > price {
            // The card prints the regular price itself.
            was = regular
        } else if let price, let percent = card.percent.flatMap({ Int($0) }), percent > 0, percent < 100 {
            // A card that shows only "50% OFF"; the exact regular price is on the item's sheet.
            was = Int((Double(price) / (1 - Double(percent) / 100)).rounded())
            notes.append("\(derivedPricePrefix)\(percent)% off shown.")
        }
        let pennyText = card.penny?.nilIfBlank
        if let pennyText { notes.append(pennyText) }
        if card.lastRecorded == true { notes.append(lastRecordedNote) }

        var snapshot = ProductSnapshot(
            retailer: .homeDepot,
            storeNumber: number,
            storeName: storeName ?? store.name,
            storeState: store.state.isEmpty ? nil : store.state,
            title: card.title,
            brand: card.brand?.nilIfBlank,
            itemID: card.item,
            priceCents: price,
            wasCents: was,
            clearanceFlag: true,
            notes: notes,
            url: URL(string: "https://www.homedepot.com/p/\(card.item)"),
            imageURL: card.image.flatMap(URL.init(string:)),
            fetchedAt: now
        )
        // The in-stock view lists only what the store has on hand; the count is on the item's sheet.
        if listing == .inStock { snapshot.stockNote = "In stock" }
        snapshot.category = card.category?.nilIfBlank
        snapshot.possiblePenny = pennyText != nil
        snapshot.sourceName = sourceName
        if let sheet {
            apply(sheet, to: &snapshot, now: now)
        } else {
            // The app reads the list only, so the item page says what that leaves out.
            snapshot.notes.append(listOnlyNote)
        }
        return snapshot
    }

    private static let lastRecordedNote = "Last recorded clearance price"
    /// On a record read from the list alone, until its own sheet is read (`detail`).
    static let listOnlyNote = "PennyCentral's list gives no count on hand, shelf location or check time for this record. Its own page on PennyCentral has them."

    /// Fills a list-level snapshot in with what the item's sheet says about the store. The
    /// sheet's figures are the store's own, so they replace what the card showed.
    static func apply(_ sheet: PageFinderSheet, to snapshot: inout ProductSnapshot, now: Date) {
        snapshot.notes.removeAll { $0 == listOnlyNote }
        if let price = Money.cents(from: sheet.price) { snapshot.priceCents = price }
        if let stated = Money.cents(from: sheet.was), let price = snapshot.priceCents, stated > price {
            snapshot.wasCents = stated
            snapshot.notes.removeAll { $0.hasPrefix(derivedPricePrefix) }
        }
        snapshot.sku = sheet.sku ?? snapshot.sku
        snapshot.upc = sheet.upc.flatMap { BarcodeNormalizer.normalize($0)?.digits ?? $0 } ?? snapshot.upc
        snapshot.stock = sheet.stock.flatMap { Int($0.filter(\.isNumber)) }
        snapshot.stockNote = snapshot.stock == nil ? (sheet.stockText?.nilIfBlank ?? snapshot.stockNote) : nil
        snapshot.aisle = sheet.aisle?.nilIfBlank
        snapshot.bay = sheet.bay?.nilIfBlank
        func add(_ note: String?) {
            if let note = note?.nilIfBlank, !snapshot.notes.contains(note) { snapshot.notes.append(note) }
        }
        // A named place ("Front Wall - Bay 5") has no aisle number, so it is kept as written.
        if snapshot.aisle == nil, let location = sheet.location?.nilIfBlank {
            snapshot.notes.removeAll { $0.hasPrefix(shelfNotePrefix) }
            add(shelfNotePrefix + location)
        }
        if let penny = sheet.penny?.nilIfBlank {
            snapshot.notes.removeAll { $0.hasPrefix("Possible penny") }
            add(penny)
            snapshot.possiblePenny = true
        }
        add(sheet.pennyOnset)
        if let basis = sheet.priceBasis?.nilIfBlank, basis.lowercased() != "clearance price" { add(basis) }
        snapshot.checkedText = sheet.checked?.nilIfBlank
        snapshot.checkedAt = snapshot.checkedText.flatMap { date(fromRelative: $0, now: now) }
    }

    /// How `notes` gives a shelf location that has no aisle number.
    static let shelfNotePrefix = "Shelf location: "

    /// The Finder sometimes files one store SKU under two item numbers, each showing the same
    /// stock. Both are kept, as the page has them, with a note so the count isn't added twice.
    static func noteSharedSKUs(in items: inout [ProductSnapshot]) {
        var holders: [String: [Int]] = [:]
        for (index, item) in items.enumerated() {
            if let sku = item.sku?.nilIfBlank { holders[sku, default: []].append(index) }
        }
        for (sku, indices) in holders where indices.count > 1 {
            for index in indices {
                let others = indices.filter { $0 != index }.compactMap { items[$0].itemID }.joined(separator: ", ")
                items[index].notes.append("PennyCentral lists store SKU \(sku) under another item too (\(others)); the stock is likely one count, not two.")
            }
        }
    }

    /// The categories the items carry, most items first, then by name.
    static func categories(in items: [ProductSnapshot]) -> [String] {
        var counts: [String: Int] = [:]
        for item in items {
            if let category = item.category { counts[category, default: 0] += 1 }
        }
        return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key)
    }

    /// Turns the page's "Updated 4 hours ago" into a time. The page gives no exact timestamp,
    /// so the result is only as fine as its wording: to the hour, day or week.
    static func date(fromRelative text: String, now: Date) -> Date? {
        let lower = text.lowercased()
        if lower.contains("just now") || lower.contains("moments ago") { return now }
        if lower.contains("yesterday") { return now.addingTimeInterval(-86_400) }
        if lower.contains("today") { return now }
        guard let match = lower.firstMatch(of: /(\d+|an?|one)\+?\s*(min(?:ute)?|hour|hr|day|week|wk|month|mo|year|yr|m|h|d|w|y)s?\+?\s+ago/) else {
            return nil
        }
        let count = Double(Int(match.1) ?? 1)
        let unit: TimeInterval = switch match.2 {
        case "min", "minute", "m": 60
        case "hour", "hr", "h": 3_600
        case "day", "d": 86_400
        case "week", "wk", "w": 604_800
        case "month", "mo": 2_629_800
        default: 31_557_600
        }
        return now.addingTimeInterval(-count * unit)
    }
}
