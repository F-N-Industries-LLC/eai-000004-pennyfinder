import Foundation

/// Reads one retailer's public site through an in-app browser tab: picks the store, looks up a
/// scanned code, and lists the deals the site shows for that store.
final class RetailerClient {
    /// Who asked for a lookup, which decides how far it goes.
    enum LookupPace {
        /// The user scanned or typed the code: the item's page, then each way of searching
        /// for it, as someone looking for it would.
        case asked
        /// The app is checking by itself (a reported penny, a tracked item): the one most
        /// likely page, and at most one search result followed after a pause. Two page
        /// loads at the most.
        case automatic
    }

    let retailer: Retailer
    let session: WebSession
    private let work = SerialWork.shared
    /// Pause between the pages of one listing.
    private let politePause = Pace.betweenListingPages
    /// The store this tab was last confirmed to be set to, so each lookup needn't re-check.
    private var confirmedStore: String?

    /// Asked when a product page offers the store's own map: whether the app wants it read
    /// (it has none for that store number, or an old one).
    var wantsStoreMap: ((String) -> Bool)?
    /// Handed the store's map when one was read.
    var onStoreMap: ((StoreFloorMap) -> Void)?

    init(retailer: Retailer) {
        self.retailer = retailer
        self.session = WebSession(site: Site(retailer))
    }

    /// The user cleared the site's cookies: the site no longer has a store set.
    func forgetSiteState() {
        confirmedStore = nil
        session.blank()
    }

    // MARK: Public operations (each runs alone on the tab)

    /// Looks up a scanned or typed code at a store and returns what the product page shows.
    /// Looks an item up at a store. `pageID` is the number in the item's page address when it is
    /// already known (a penny lead carries it); the page is then opened directly, which also
    /// finds items the site's search no longer lists.
    func lookup(
        _ code: ProductCode, pageID: String? = nil, at store: Store?, pace: LookupPace = .asked
    ) async throws -> ProductSnapshot {
        try await work.run { [self] in
            if let store, store.number != nil {
                try await selectStore(store)
            }
            var lastError: Error = ScrapeError.notFound(code.label)
            var pages: [(url: URL, term: String)] = []
            if let pageID, let url = productURL(pageID: pageID) { pages.append((url, code.digits)) }
            pages += code.searchTerms.map { (searchURL(term: $0), $0) }
            if pace == .automatic { pages = Array(pages.prefix(1)) }
            for page in pages {
                do {
                    var snapshot = try await product(at: page.url, term: page.term, pace: pace)
                    snapshot.query = code.digits
                    snapshot.storeState = store?.state
                    if snapshot.storeName == nil, snapshot.storeNumber == store?.number {
                        snapshot.storeName = store?.name
                    }
                    return snapshot
                } catch let error as ScrapeError {
                    lastError = error
                    if case .notFound = error { continue }
                    throw error
                }
            }
            throw lastError
        }
    }

    /// Lists the marked-down items the site shows for the store, best discount first.
    func deals(at store: Store) async throws -> [ProductSnapshot] {
        try await work.run { [self] in
            try await selectStore(store)
            var collected: [String: ProductSnapshot] = [:]
            let pages = dealsPages
            for (index, page) in pages.enumerated() {
                let reading = try await readListing(at: page.url)
                let listing = reading.listing
                for item in listing.items {
                    guard let snapshot = snapshot(from: item, listing: listing, store: store) else { continue }
                    if collected[snapshot.id] == nil { collected[snapshot.id] = snapshot }
                }
                // The listing's last page means the pages that continue it would be empty.
                if reading.isLastPage, pages.dropFirst(index + 1).allSatisfy(\.continuesPrevious) { break }
                if index + 1 < pages.count { try await Pace.wait(politePause) }
            }
            // The listing pages mix in items at their everyday price; only markdowns are deals.
            // Deepest markdown first, and within a level, items this store has on hand.
            return collected.values
                .map { (snapshot: $0, verdict: PennyAnalyzer.evaluate($0)) }
                .filter { $0.verdict.level > .regular }
                .sorted { first, second in
                    if first.verdict.level != second.verdict.level { return first.verdict.level > second.verdict.level }
                    let firstHere = (first.snapshot.stock ?? 0) > 0, secondHere = (second.snapshot.stock ?? 0) > 0
                    if firstHere != secondHere { return firstHere }
                    return first.verdict.score > second.verdict.score
                }
                .map(\.snapshot)
        }
    }

    /// The retailer's own clearance listing for the store: every item the listing shows as
    /// clearance or marked down, deduplicated, in the site's order. Nothing is filtered by depth
    /// of markdown here; that is for whoever shows the list.
    ///
    /// Home Depot: its "In-Store Clearance" listing. A card there gives the count on hand but
    /// only the online price (see `ProductSnapshot.clearancePriceHidden`). Lowe's: "The Back
    /// Aisle", on-sale items the store or one nearby has today, clearance price on the card.
    ///
    /// What the stock fields mean, the same for both retailers: `clearanceFlag` is true when the
    /// card itself marks the item clearance for the selected store (Lowe's "Clearance" badge;
    /// Home Depot's "In-Store Clearance: N at <store>"). `stock` is this store's own count and
    /// nothing else, so "on hand here" is `stock != nil` whatever the flag says. Stock that is
    /// only at another store leaves `stock` nil and reads "Nearby only: 5 at Keller (3.8 mi)" in
    /// `stockNote` (see `ProductSnapshot.nearbyOnly`).
    ///
    /// Use `clearanceListing(at:maxPages:)` to also learn whether the reading was cut short.
    func clearance(at store: Store, maxPages: Int? = nil) async throws -> [ProductSnapshot] {
        try await clearanceListing(at: store, maxPages: maxPages).items
    }

    /// The clearance listing together with what the reader could not finish.
    ///
    /// Each page is its own turn on the browser tab, so a scan the user makes meanwhile is
    /// answered between two pages rather than after the whole listing. A page that had not
    /// finished filling in is read once more. If a later page fails, what was read so far is
    /// returned with a note saying so; a human check is always thrown, whichever page shows it,
    /// because only the user can clear it.
    func clearanceListing(at store: Store, maxPages: Int? = nil) async throws -> ClearanceListing {
        var result = ClearanceListing(items: [], total: nil, note: nil)
        var seen: Set<String> = []
        var notes: [String] = []
        var unfinished: [Int] = []
        var retriesLeft = 1
        var index: Int? = 0
        var pagesRead = 0
        while let current = index, pagesRead < (maxPages ?? clearancePageBudget) {
            try Task.checkCancellation()
            if pagesRead > 0 { try await Pace.wait(politePause) }
            do {
                var page = try await clearancePage(at: store, index: current)
                if !page.complete, retriesLeft > 0 {
                    // Slow to fill in rather than short: look again, as a person would reload.
                    // Only a few times in one listing, so a site having a bad day isn't hammered.
                    retriesLeft -= 1
                    try await Pace.wait(politePause)
                    let again = try await clearancePage(at: store, index: current)
                    if again.complete || again.items.count >= page.items.count { page = again }
                }
                if !page.complete { unfinished.append(pagesRead + 1) }
                result.items += page.items.filter { seen.insert($0.id).inserted }
                result.total = page.total ?? result.total
                index = page.next
            } catch let error as ScrapeError where error.isBlocked {
                throw error
            } catch {
                // The first page failing is a real failure; a later one ends the listing early.
                if pagesRead == 0 || error is CancellationError { throw error }
                notes.append("The listing stopped after \(pagesRead) \(pagesRead == 1 ? "page" : "pages"): \(error.localizedDescription)")
                break
            }
            pagesRead += 1
        }
        if !unfinished.isEmpty {
            let pages = unfinished.map(String.init).joined(separator: ", ")
            notes.insert("\(unfinished.count == 1 ? "Page" : "Pages") \(pages) of the listing hadn't finished loading, so some items or their stock may be missing.", at: 0)
        }
        result.note = notes.isEmpty ? nil : notes.joined(separator: " ")
        return result
    }

    /// One page of the store's clearance listing; `next` says where to carry on. Use this to
    /// show the listing as it arrives. `complete` is false when the page was still filling in
    /// when the reader gave up waiting; asking for the same index again reads it afresh.
    func clearancePage(at store: Store, index: Int = 0) async throws -> ClearancePage {
        try await work.run { [self] in
            try await selectStore(store)
            let plan = clearancePlan
            guard plan.indices.contains(index) || retailer == .homeDepot else {
                return ClearancePage(items: [], total: nil, next: nil)
            }
            let url = switch retailer {
            case .homeDepot: Self.homeDepotClearanceURL(page: index)
            case .lowes: plan[index].url
            }
            let reading = try await readListing(at: url, resultsOnly: true)
            let listing = reading.listing
            var items: [ProductSnapshot] = []
            for item in listing.items {
                guard var snapshot = snapshot(from: item, listing: listing, store: store, byTheCase: true) else { continue }
                switch retailer {
                case .homeDepot:
                    // Everything on this listing is clearance at this store or one nearby. The
                    // card only says which when this store has it on clearance and on hand.
                    if item.clearanceHere == true {
                        snapshot.clearanceFlag = true
                    } else {
                        snapshot.clearanceFlag = false
                        snapshot.notes.append(snapshot.stock == nil ? Self.clearanceNearbyNote : Self.clearanceUnmarkedNote)
                    }
                case .lowes:
                    // The Back Aisle mixes in items at their everyday price. A markdown is a
                    // Clearance badge or an earlier price the tile itself states.
                    if !snapshot.clearanceFlag, !item.statesMarkdown { continue }
                }
                items.append(snapshot)
            }
            var next: Int?
            switch retailer {
            case .homeDepot:
                // Twenty-four cards a page; stop at the site's own count or the page budget.
                if !reading.isLastPage, index + 1 < clearancePageBudget { next = index + 1 }
            case .lowes:
                // After a listing's last page, skip the pages that would continue it.
                let upcoming = index + 1
                if plan.indices.contains(upcoming) {
                    next = reading.isLastPage && plan[upcoming].continuesPrevious
                        ? plan.indices.dropFirst(upcoming + 1).first { !plan[$0].continuesPrevious }
                        : upcoming
                }
            }
            return ClearancePage(items: items, total: reading.total, next: next, complete: reading.complete)
        }
    }

    // MARK: Searching the store's site, as a shopper would

    /// Where a search of the site looks.
    enum SearchScope: String, Sendable {
        /// The store's clearance listing only (Home Depot's "In-Store Clearance").
        case clearance
        /// Everything the site sells.
        case everything
    }

    /// One page of search results for a store.
    struct SiteSearch: Sendable {
        var items: [ProductSnapshot]
        /// How many results the site says there are in all.
        var total: Int?
        /// False when the page had not finished filling in when the reader stopped waiting.
        var complete: Bool
        /// Where the results are from. Lowe's has no search inside its clearance listing, so a
        /// clearance search there comes back as a search of everything.
        var scope: SearchScope
    }

    /// Types a shopper's words into the store's own search, for the store given, and reads
    /// the first page of results: what each card shows of price, markdown and this store's
    /// stock. One page load. Advertisers' cards among the results are left out.
    ///
    /// For Home Depot a `.clearance` search is the same search made inside its "In-Store
    /// Clearance" listing, which covers the store and those nearby: a card says so when this
    /// store has the item on clearance and on hand, and "Unavailable" when it has none.
    func search(_ term: String, scope: SearchScope, at store: Store) async throws -> SiteSearch {
        try await work.run { [self] in
            try await selectStore(store)
            let scope: SearchScope = retailer == .homeDepot ? scope : .everything
            let reading = try await readListing(at: searchURL(term: term, scope: scope), resultsOnly: true, searching: term)
            let listing = reading.listing
            var items: [ProductSnapshot] = []
            var seen: Set<String> = []
            for item in listing.items where item.sponsored != true {
                guard var snapshot = snapshot(from: item, listing: listing, store: store, byTheCase: true),
                      seen.insert(snapshot.id).inserted else { continue }
                if retailer == .homeDepot, scope == .clearance {
                    // As on the clearance listing itself: the card marks the item only when
                    // this store has it on clearance and on hand.
                    if item.clearanceHere == true {
                        snapshot.clearanceFlag = true
                    } else {
                        snapshot.clearanceFlag = false
                        snapshot.notes.append(snapshot.stock == nil ? Self.clearanceNearbyNote : Self.clearanceUnmarkedNote)
                    }
                }
                items.append(snapshot)
            }
            return SiteSearch(items: items, total: reading.total, complete: reading.complete, scope: scope)
        }
    }

    /// Reads the product page at an address a listing card gave, for the store. One page load.
    func page(at url: URL, named title: String, at store: Store, pace: LookupPace = .asked) async throws -> ProductSnapshot {
        guard url.host()?.lowercased().hasSuffix(retailer.host.replacingOccurrences(of: "www.", with: "")) == true else {
            throw ScrapeError.notFound("“\(title)” at \(retailer.shortName)")
        }
        return try await work.run { [self] in
            try await selectStore(store)
            var snapshot = try await product(at: url, term: title, pace: pace)
            snapshot.storeState = store.state
            if snapshot.storeName == nil, snapshot.storeNumber == store.number { snapshot.storeName = store.name }
            return snapshot
        }
    }

    private func searchURL(term: String, scope: SearchScope) -> URL {
        guard retailer == .homeDepot, scope == .clearance else { return searchURL(term: term) }
        let encoded = term.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? term
        // The site's own "search within results" on the In-Store Clearance listing.
        return URL(string: "https://www.homedepot.com/b/In-Store-Clearance/N-5yc1vZbwo6v/Ntk-elasticplus/Ntt-\(encoded)?NCNI-5")!
    }

    /// Finds the retailer's store number (and store page) for a store MapKit located.
    func resolveStore(for store: Store) async throws -> StoreIdentity {
        if let identity = Self.identity(inWebsite: store.website, retailer: retailer) {
            return identity
        }
        return try await work.run { [self] in
            switch retailer {
            case .homeDepot: try await resolveHomeDepotNumber(store)
            case .lowes: try await resolveLowesNumber(store)
            }
        }
    }

    /// The store the site currently has selected, if it says.
    func siteStoreNumber() async -> String? {
        guard session.currentURL?.host()?.contains(retailer.host.replacing("www.", with: "")) == true else { return nil }
        let page = try? await session.read(PageScripts.storePage(retailer), as: PageStore.self)
        return page?.storeNum
    }

    // MARK: Store selection

    /// The store's own page on the retailer's site.
    private func storePageURL(for store: Store, number: String) async throws -> URL {
        if let path = store.pagePath, let url = URL(string: "https://\(retailer.host)\(path)") {
            return url
        }
        switch retailer {
        case .homeDepot:
            // Home Depot store pages need their full path; find it in the state's store directory.
            guard !store.state.isEmpty else {
                throw ScrapeError.storeNotSet("\(store.title): its state is unknown")
            }
            let directory = try await readDirectory(URL(string: "https://www.homedepot.com/l/\(store.state)")!)
            guard let entry = directory.stores.first(where: { sameStore($0.num, number) }) else {
                throw ScrapeError.storeNotSet("\(store.title): store \(number) isn't in the \(store.state) directory")
            }
            return URL(string: "https://www.homedepot.com\(Self.pagePath(for: entry, retailer: .homeDepot))")!
        case .lowes:
            // Lowe's finds the store by its number; the city part of the path is only a label.
            return URL(string: "https://www.lowes.com/store/\(store.state.isEmpty ? "US" : store.state)-x/\(number)")!
        }
    }

    static func pagePath(for entry: PageDirectory.Entry, retailer: Retailer) -> String {
        switch retailer {
        case .homeDepot: "/l/\(entry.name)/\(entry.state)/\(entry.city)/\(entry.zip ?? "00000")/\(entry.num)"
        case .lowes: "/store/\(entry.state)-\(entry.city)/\(entry.num)"
        }
    }

    private func sameStore(_ lhs: String?, _ rhs: String?) -> Bool {
        StoreIdentity.same(lhs, rhs)
    }

    private func selectStore(_ store: Store) async throws {
        guard let number = store.number else {
            throw ScrapeError.storeNotSet("\(store.title) (store number unknown)")
        }
        if sameStore(confirmedStore, number) { return }
        if sameStore(await siteStoreNumber(), number) {
            confirmedStore = number
            return
        }

        try await session.load(try await storePageURL(for: store, number: number))
        let page = try await session.poll(
            PageScripts.storePage(retailer), as: PageStore.self,
            timeout: 25, what: "opening the \(retailer.shortName) store page"
        ) { page in
            if page.kind == "blocked" { throw self.session.reportBlocked() }
            if page.kind == "missing" { throw ScrapeError.storeNotSet("\(store.title): the site has no page for store \(number)") }
            return page.kind == "store" && (page.canSet == true || page.isMine == true || self.sameStore(page.storeNum, number))
        }
        if sameStore(page.storeNum, number) || (page.canSet != true && page.isMine == true) {
            confirmedStore = number
            return
        }

        let label = retailer == .homeDepot ? "^Shop This Store$" : "^Set as My Store$"
        let press = try await session.read(PageScripts.press(labelPattern: label), as: PagePress.self)
        guard press.pressed else {
            throw ScrapeError.storeNotSet("\(store.title): the store button wasn't on the page")
        }
        let switched: (PageStore) -> Bool = { page in
            self.sameStore(page.storeNum, number) || (page.kind == "store" && page.canSet == false && page.isMine == true)
        }
        do {
            _ = try await session.poll(
                PageScripts.storePage(retailer), as: PageStore.self,
                timeout: 10, what: "switching \(retailer.shortName) to store \(number)", until: switched
            )
        } catch ScrapeError.timedOut {
            // A press that lands before the page has finished starting up does nothing (seen on
            // a first visit to Lowe's). Press once more, as a person would.
            _ = try? await session.read(PageScripts.press(labelPattern: label), as: PagePress.self)
            _ = try await session.poll(
                PageScripts.storePage(retailer), as: PageStore.self,
                timeout: 15, what: "switching \(retailer.shortName) to store \(number)", until: switched
            )
        }
        confirmedStore = number
    }

    // MARK: Product lookup

    private func searchURL(term: String) -> URL {
        let encoded = term.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? term
        return switch retailer {
        case .homeDepot: URL(string: "https://www.homedepot.com/s/\(encoded)")!
        case .lowes: URL(string: "https://www.lowes.com/search?searchTerm=\(encoded)")!
        }
    }

    /// The item's own page, when the retailer addresses pages by number alone.
    private func productURL(pageID: String) -> URL? {
        guard !pageID.isEmpty, pageID.allSatisfy(\.isNumber) else { return nil }
        return switch retailer {
        case .homeDepot: URL(string: "https://www.homedepot.com/p/\(pageID)")
        case .lowes: nil
        }
    }

    private func product(at url: URL, term: String, pace: LookupPace = .asked) async throws -> ProductSnapshot {
        try await session.load(url)
        var followedResult = false
        var productSeenAt: Date?
        var settledAt: Date?
        var shelfShownAt: Date?
        var otherSince: Date?
        let deadline = Date.now.addingTimeInterval(40)

        while Date.now < deadline {
            try Task.checkCancellation()
            let state: PageState
            do {
                state = try await session.read(PageScripts.state(retailer), as: PageState.self)
            } catch let error as ScrapeError where error.isBlocked {
                throw error
            } catch {
                // The page is between documents; look again.
                try await Task.sleep(for: .milliseconds(400))
                continue
            }
            switch state.kind {
            case "blocked":
                throw session.reportBlocked()
            case "noresults":
                throw ScrapeError.notFound("“\(term)” at \(retailer.shortName)")
            case "product":
                if let product = state.product {
                    if productSeenAt == nil { productSeenAt = .now }
                    // Stock, aisle and savings arrive after the page first renders. Wait until the
                    // availability box has said something definite and stayed put for a moment.
                    if product.settled == true {
                        if settledAt == nil { settledAt = .now }
                    } else {
                        settledAt = nil
                    }
                    let waited = Date.now.timeIntervalSince(productSeenAt ?? .now)
                    let settledFor = settledAt.map { Date.now.timeIntervalSince($0) } ?? 0
                    if settledFor > 0.9 || waited > 9, await !waitsForShelf(product, shownAt: &shelfShownAt) {
                        if product.shelfSection == "filled" { await readStoreMap(for: product.storeNum) }
                        return makeSnapshot(product, state: state)
                    }
                }
            case "results":
                if !followedResult, let first = state.links?.first,
                   let url = URL(string: "https://\(retailer.host)\(first)") {
                    followedResult = true
                    productSeenAt = nil
                    settledAt = nil
                    shelfShownAt = nil
                    // Unasked, the app reads the results before opening one, as a person would.
                    if pace == .automatic { try await Pace.wait(Pace.betweenAutomaticLookups) }
                    try await session.load(url)
                }
            case "other":
                if otherSince == nil { otherSince = .now }
                if Date.now.timeIntervalSince(otherSince ?? .now) > 6 {
                    throw ScrapeError.notFound("“\(term)” at \(retailer.shortName)")
                }
            default:
                break
            }
            try await Task.sleep(for: .milliseconds(450))
        }
        throw ScrapeError.timedOut("looking up “\(term)” at \(retailer.shortName)")
    }

    /// How long the shelf section of a product page is given to fill in once it is in view.
    private static let shelfWait: TimeInterval = 3.5

    /// Home Depot puts an item's shelf ("Aisle 05, Bay 007") in a section further down its
    /// page, and fills that section in only when it is scrolled to. So the reader scrolls to
    /// it, once, as a shopper reading down the page does, and gives it a moment.
    ///
    /// True while the section is still worth waiting for. A page with no such section, or
    /// one whose aisle is already read, is not waited on at all.
    private func waitsForShelf(_ product: PageProduct, shownAt: inout Date?) async -> Bool {
        guard product.aisle == nil, product.shelfSection == "empty" else { return false }
        guard let shown = shownAt else {
            shownAt = .now
            _ = try? await session.evaluate(PageScripts.showShelfSection)
            return true
        }
        return Date.now.timeIntervalSince(shown) < Self.shelfWait
    }

    /// Beside an item's aisle and bay, Home Depot's page offers the store's own map ("Store
    /// Map"): a drawing of the store with what each aisle holds. That places items no page
    /// gives an aisle for, so it is read when the app has none for the store. The button is
    /// pressed, as a shopper would press it, and the drawing that opens on the page is read.
    /// No page is loaded for it, and a map that does not open costs the reading nothing.
    private func readStoreMap(for number: String?) async {
        guard retailer == .homeDepot, let number = number?.nilIfBlank, let onStoreMap, wantsStoreMap?(number) == true else { return }
        guard let pressed = try? await session.evaluate(PageScripts.press(labelPattern: "^Store Map$")), pressed.contains("true") else { return }
        let read = try? await session.poll(
            PageScripts.storeMap, as: PageStoreMap.self, timeout: 6, what: "opening the store map",
            until: { $0.open && !$0.aisles.isEmpty }
        )
        guard let read, read.store == nil || StoreIdentity.same(read.store, number) else { return }
        onStoreMap(StoreFloorMap(read, storeNumber: number))
    }

    private func makeSnapshot(_ product: PageProduct, state: PageState) -> ProductSnapshot {
        // Prefer the price displayed for the selected store over the page's metadata price.
        let shown = Money.cents(from: product.prices?.first)
        let listed = Money.cents(from: product.ldPrice)
        let price = shown ?? listed
        // The site may have a different store selected than the one asked for; remember what it
        // reported so the next lookup re-selects if needed.
        confirmedStore = product.storeNum ?? confirmedStore
        var snapshot = ProductSnapshot(
            retailer: retailer,
            storeNumber: product.storeNum,
            storeName: product.storeName?.nilIfBlank,
            title: product.name?.nilIfBlank ?? state.title ?? "Unknown product",
            brand: product.brand?.nilIfBlank,
            itemID: product.itemID,
            sku: product.sku,
            model: product.model?.nilIfBlank,
            upc: product.gtin.flatMap { BarcodeNormalizer.normalize($0)?.digits },
            priceCents: price,
            wasCents: Self.wasPrice(price: price, product: product),
            stock: product.stock.flatMap { Int($0.filter(\.isNumber)) },
            aisle: product.aisle,
            bay: product.bay,
            clearanceFlag: !(product.clearance ?? []).isEmpty,
            url: state.href.flatMap(URL.init(string:)),
            imageURL: product.image.flatMap(URL.init(string:))
        )
        if snapshot.stock == nil {
            if product.outOfStock == true {
                snapshot.stockNote = "Out of stock"
            } else if product.unavailable == true {
                snapshot.stockNote = "Not available at this store"
            } else if product.limited == true {
                snapshot.stockNote = "Limited stock"
            }
        }
        snapshot.notes = product.clearance ?? []
        if let shown, let listed, shown != listed {
            snapshot.notes.append("Store price \(Money.string(shown)); the site's general listing says \(Money.string(listed)).")
        }
        return snapshot
    }

    /// Works out the earlier price from what the page shows, accepting only figures that agree
    /// with the current price (pages also carry prices for unrelated recommended products).
    static func wasPrice(price: Int?, product: PageProduct) -> Int? {
        guard let price else { return nil }
        let save = Money.cents(from: product.saveAmount)
        let percent = product.savePercent.flatMap { Int($0) }
        let stated = (product.was ?? []).compactMap { Money.cents(from: $0) }.filter { $0 > price }
        if let save, save > 0 {
            let implied = price + save
            if let percent {
                let check = Int((Double(save) / Double(implied) * 100).rounded())
                if abs(check - percent) <= 2 { return implied }
            }
            if stated.contains(where: { abs($0 - implied) <= 2 }) { return implied }
            let shown = (product.prices ?? []).compactMap { Money.cents(from: $0) }
            if shown.contains(where: { abs($0 - implied) <= 2 }) { return implied }
            return nil
        }
        // No "Save" figure: trust a stated "Was" only when it sits right beside the shown price.
        if let first = stated.first, let shown = product.prices?.prefix(3).compactMap({ Money.cents(from: $0) }),
           shown.contains(price) {
            return first
        }
        return nil
    }

    // MARK: Deals listing

    private struct DealsPage {
        var url: URL
        /// The next page of the listing before it, rather than a listing of its own.
        var continuesPrevious = false
    }

    /// The public listing pages read for the selected store's markdowns.
    private var dealsPages: [DealsPage] {
        switch retailer {
        case .homeDepot:
            // "Special Values" narrowed to "In Stock at Store Today" for the selected store.
            let base = "https://www.homedepot.com/b/Pick-Up-Today/Special-Values/N-5yc1vZ7Z1z175a5"
            return [
                DealsPage(url: URL(string: base)!),
                DealsPage(url: URL(string: "\(base)?Nao=24")!, continuesPrevious: true),
            ]
        case .lowes:
            // "The Back Aisle" is Lowe's clearance section. Its own filters narrow it to items
            // on sale (refinement=2) that the selected store or one nearby has today (inStock=1).
            // The cheapest come first, where deep markdowns sit, then the site's usual order.
            let base = "https://www.lowes.com/pl/The-back-aisle/2021454685607?inStock=1&refinement=2"
            return [
                DealsPage(url: URL(string: "\(base)&sortMethod=sortBy_priceLowToHigh")!),
                DealsPage(url: URL(string: base)!),
                DealsPage(url: URL(string: "\(base)&offset=24")!, continuesPrevious: true),
            ]
        }
    }

    /// Cards on one page of either retailer's listings.
    private static let listingPageSize = 24

    /// The most pages of the clearance listing read in one go. Home Depot's listing for a store
    /// runs to about 300 items (13 pages); Lowe's has a fixed plan (see `clearancePlan`).
    private var clearancePageBudget: Int {
        switch retailer {
        case .homeDepot: 15
        case .lowes: clearancePlan.count
        }
    }

    /// Home Depot's "In-Store Clearance" listing for the selected store and those nearby. It is
    /// the site's own refinement ("Clearance: In-Store Clearance" among the filters) and spans
    /// every department; `Nao` is the offset of the page's first card.
    static func homeDepotClearanceURL(page: Int) -> URL {
        let base = "https://www.homedepot.com/b/In-Store-Clearance/N-5yc1vZbwo6v"
        return URL(string: page > 0 ? "\(base)?Nao=\(page * listingPageSize)" : base)!
    }

    /// The Lowe's pages read for clearance. "The Back Aisle" has well over a thousand on-sale
    /// items for a store and no filter for its "Clearance" badge, so a few pages stand in for
    /// it: the cheapest first, where the deepest markdowns sit, then the site's usual order.
    private var clearancePlan: [DealsPage] {
        guard retailer == .lowes else { return [] }
        let base = "https://www.lowes.com/pl/The-back-aisle/2021454685607?inStock=1&refinement=2"
        let cheapest = "\(base)&sortMethod=sortBy_priceLowToHigh"
        return [
            DealsPage(url: URL(string: cheapest)!),
            DealsPage(url: URL(string: "\(cheapest)&offset=24")!, continuesPrevious: true),
            DealsPage(url: URL(string: base)!),
            DealsPage(url: URL(string: "\(base)&offset=24")!, continuesPrevious: true),
            DealsPage(url: URL(string: "\(base)&offset=48")!, continuesPrevious: true),
        ]
    }

    /// Note on a Home Depot card that shows the online price while the store's clearance price
    /// is only on the shelf tag.
    static let hiddenClearancePriceNote = "Online price shown. The in-store clearance price is only shown in the store."
    /// Note on an item from the In-Store Clearance listing that this store doesn't have on hand.
    static let clearanceNearbyNote = "Listed as in-store clearance at this store or one nearby; the site shows none on hand here."
    /// Note on an item from the In-Store Clearance listing that this store stocks, where the
    /// card does not mark it as clearance here (it is then most likely clearance at a store nearby).
    static let clearanceUnmarkedNote = "On the site's in-store clearance listing, but the card doesn't mark it as clearance at this store."
    /// How `stockNote` begins when the only stock the card shows is at another store.
    static let nearbyOnlyPrefix = "Nearby only: "

    /// One reading of a listing page.
    private struct ListingReading {
        var listing: PageListing
        /// False when the reader gave up waiting with the page still filling in.
        var complete: Bool
        /// How many results the site says the whole listing has.
        var total: Int?
        /// Where this page starts in the listing (the `Nao` or `offset` in its address).
        var offset: Int

        /// True when the listing has nothing after this page. Judged from the site's own count
        /// when it gives one, otherwise from how many cards the page holds; never from how many
        /// cards happened to have a price when the reading stopped.
        var isLastPage: Bool {
            if listing.kind == "empty" { return true }
            if let total { return offset + RetailerClient.listingPageSize >= total }
            return complete && (listing.cards ?? listing.items.count) < RetailerClient.listingPageSize
        }
    }

    /// Loads a listing page and reads it once the page itself has finished.
    ///
    /// The sites put a listing up in stages: a first few cards, then the rest, with prices,
    /// stock lines and badges arriving after each card. A count that has stopped growing is not
    /// proof of a finished page (a slow page sits at two cards for seconds), so the page's own
    /// state decides: every card the site's count calls for is there, no row is still a
    /// placeholder, and nothing has changed between two looks. A card with no price or no stock
    /// line is given a few seconds more, since most are late and some never get one.
    ///
    /// - Parameter searching: The words searched for, when the page is a search. A search can
    ///   land on something that is not a listing (one product's own page, or "no results"),
    ///   and that is told apart early instead of waited out.
    private func readListing(at url: URL, resultsOnly: Bool = false, searching: String? = nil) async throws -> ListingReading {
        try await session.load(url)
        let started = Date.now
        let query = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let offset = query.first { $0.name == "Nao" || $0.name == "offset" }.flatMap { $0.value }.flatMap { Int($0) } ?? 0
        var last: PageListing?
        var progress: String?
        var stableRounds = 0
        let deadline = Date.now.addingTimeInterval(45)
        while Date.now < deadline {
            try Task.checkCancellation()
            // Moving down the page makes it render the rows further along.
            _ = try? await session.read(PageScripts.listingScroll, as: PageScroll.self)
            try await Task.sleep(for: .milliseconds(900))
            let listing: PageListing
            do {
                listing = try await session.read(PageScripts.listing(retailer, resultsOnly: resultsOnly), as: PageListing.self)
            } catch let error as ScrapeError where error.isBlocked {
                throw error
            } catch {
                continue
            }
            if listing.kind == "blocked" { throw session.reportBlocked() }
            let total = listing.total.flatMap { Int($0) }
            if listing.kind == "empty" {
                return ListingReading(listing: listing, complete: true, total: total, offset: offset)
            }
            guard listing.kind == "listing" else {
                if let searching, last == nil, Date.now.timeIntervalSince(started) > 12,
                   let state = try? await session.read(PageScripts.state(retailer), as: PageState.self),
                   state.kind == "product" || state.kind == "noresults" {
                    throw ScrapeError.notFound("results for “\(searching)” at \(retailer.shortName)")
                }
                continue
            }
            stableRounds = listing.progress == progress ? stableRounds + 1 : 0
            progress = listing.progress
            last = listing

            let cards = listing.cards ?? 0
            let expected = total.map { min(Self.listingPageSize, max($0 - offset, 0)) }
            let settled = listing.ready != "loading" && (listing.placeholders ?? 0) == 0
            let allThere = expected.map { cards >= $0 } ?? (cards > 0)
            var done = false
            if settled, allThere {
                // Everything is there; a second identical look confirms it. Without the site's
                // count there is less to go on, so wait longer. So too while a card still lacks
                // its price or stock line: most are just late, but a few never get one ("see
                // price in cart", delivery-only items), and those must not hold the page up.
                let waitingOn = (listing.unpriced ?? 0) + (listing.unstocked ?? 0)
                let needed = waitingOn == 0 ? (expected == nil ? 4 : 2) : 6
                done = stableRounds >= needed
            } else if settled, listing.ready == "complete", stableRounds >= 10 {
                // The page says it is finished and has not moved for ten looks: the site's count
                // is simply higher than what this page holds.
                done = true
            }
            if done { return ListingReading(listing: listing, complete: true, total: total, offset: offset) }
        }
        guard let last else { throw ScrapeError.timedOut("reading the \(retailer.shortName) listing page") }
        return ListingReading(listing: last, complete: false, total: last.total.flatMap { Int($0) }, offset: offset)
    }

    /// - Parameter byTheCase: Use the price of a whole case when the card gives one. Shelf tags
    ///   and clearance records are per case; the card leads with the price per square foot.
    private func snapshot(
        from item: PageListing.Item, listing: PageListing, store: Store, byTheCase: Bool = false
    ) -> ProductSnapshot? {
        let prices = item.prices.compactMap { Money.cents(from: $0) }
        guard let unitPrice = prices.first else { return nil }
        if byTheCase, let casePrice = Money.cents(from: item.casePrice), casePrice > unitPrice {
            // The card's "Save" figures are per square foot; only a percentage carries over.
            var was: Int?
            if let percent = item.savePercent.flatMap({ Int($0) }), percent > 0, percent < 100 {
                was = Int((Double(casePrice) / (1 - Double(percent) / 100)).rounded())
            }
            var snapshot = makeListingSnapshot(item, listing: listing, store: store, price: casePrice, was: was)
            snapshot.notes.append("Price for a case; \(Money.string(unitPrice)) a square foot.")
            return snapshot
        }
        let price = unitPrice
        // An earlier price only counts when the card says so: a "Save" figure, a "Was" price or
        // a struck-through one. A higher price further along the card is often the same item in
        // another unit (flooring: per square foot, then per case), not a markdown.
        var was: Int?
        let higher = prices.dropFirst().filter { $0 > price }
        if let save = Money.cents(from: item.saveAmount), save > 0 {
            was = price + save
        } else if let stated = Money.cents(from: item.was), stated > price {
            was = stated
        } else if let percent = item.savePercent.flatMap({ Int($0) }), percent > 0, percent < 100 {
            let implied = Int((Double(price) / (1 - Double(percent) / 100)).rounded())
            // Prefer the exact figure the card shows when it agrees with the percentage.
            was = higher.first { abs($0 - implied) * 100 <= implied * 3 } ?? implied
        }
        return makeListingSnapshot(item, listing: listing, store: store, price: price, was: was)
    }

    private func makeListingSnapshot(
        _ item: PageListing.Item, listing: PageListing, store: Store, price: Int, was: Int?
    ) -> ProductSnapshot {
        var snapshot = ProductSnapshot(
            retailer: retailer,
            storeNumber: listing.storeNum ?? store.number,
            storeName: listing.storeName?.nilIfBlank ?? store.name,
            storeState: store.state,
            title: item.title,
            brand: item.brand?.nilIfBlank,
            itemID: item.id,
            model: item.model?.nilIfBlank,
            priceCents: price,
            wasCents: was,
            stock: item.stock.flatMap { Int($0.filter(\.isNumber)) },
            clearanceFlag: item.clearance == true,
            url: item.path.flatMap { URL(string: "https://\(retailer.host)\($0)") },
            imageURL: item.image.flatMap(URL.init(string:))
        )
        if snapshot.stock == nil {
            // Stock at another store is worded so it can't be taken for this store's.
            snapshot.stockNote = item.nearby?.nilIfBlank.map { Self.nearbyOnlyPrefix + $0 } ?? item.availability?.nilIfBlank
        }
        if item.onlinePriceOnly == true { snapshot.notes.append(Self.hiddenClearancePriceNote) }
        return snapshot
    }

    // MARK: Store number resolution

    /// Apple Maps often lists a store's own page as its website; that page's address carries the
    /// store number, so no lookup is needed.
    static func identity(inWebsite url: URL?, retailer: Retailer) -> StoreIdentity? {
        guard let url, let host = url.host()?.lowercased() else { return nil }
        var path = url.path()
        if path.hasSuffix("/") { path.removeLast() }
        switch retailer {
        case .homeDepot:
            guard host.contains("homedepot.com"),
                  let match = path.firstMatch(of: /^\/l\/[^\/]+\/[A-Za-z]{2}\/[^\/]+\/\d{5}\/(\d{3,4})$/) else { return nil }
            return StoreIdentity(number: String(match.1), pagePath: path)
        case .lowes:
            guard host.contains("lowes.com"),
                  let match = path.firstMatch(of: /^\/store\/[A-Za-z]{2}-[^\/]+\/(\d{3,4})$/) else { return nil }
            return StoreIdentity(number: String(match.1), pagePath: path)
        }
    }

    private func readDirectory(_ url: URL) async throws -> PageDirectory {
        try await session.load(url)
        return try await session.poll(
            PageScripts.storeDirectory(retailer), as: PageDirectory.self,
            timeout: 25, what: "reading the \(retailer.shortName) store directory"
        ) { directory in
            if directory.kind == "blocked" { throw self.session.reportBlocked() }
            return directory.kind == "directory"
        }
    }

    private func resolveHomeDepotNumber(_ store: Store) async throws -> StoreIdentity {
        guard !store.state.isEmpty else {
            throw ScrapeError.storeNotSet("\(store.title): the map gave no state for this store")
        }
        let directory = try await readDirectory(URL(string: "https://www.homedepot.com/l/\(store.state)")!)
        let zip = String(store.postalCode.prefix(5))
        let sameZip = directory.stores.filter { $0.zip == zip }
        func identity(_ entry: PageDirectory.Entry) -> StoreIdentity {
            StoreIdentity(number: entry.num, pagePath: Self.pagePath(for: entry, retailer: .homeDepot))
        }
        if sameZip.count == 1 { return identity(sameZip[0]) }
        let citySlug = Self.slug(store.city)
        let pool = sameZip.isEmpty ? directory.stores.filter { Self.slug($0.city) == citySlug } : sameZip
        if pool.count == 1 { return identity(pool[0]) }
        // Several stores share the ZIP or city: prefer the one whose name appears in the map name.
        let mapName = Self.slug(store.name)
        if let named = pool.first(where: { mapName.contains(Self.slug($0.name)) }) { return identity(named) }
        if let first = pool.first { return identity(first) }
        throw ScrapeError.storeNotSet("\(store.title): no matching store in the Home Depot directory")
    }

    private func resolveLowesNumber(_ store: Store) async throws -> StoreIdentity {
        guard let stateName = USStates.name(for: store.state) else {
            throw ScrapeError.storeNotSet("\(store.title): the map gave no state for this store")
        }
        let slugName = stateName.replacing(" ", with: "-")
        let directory = try await readDirectory(URL(string: "https://www.lowes.com/Lowes-Stores/\(slugName)/\(store.state)")!)
        let citySlug = Self.slug(store.city)
        let candidates = directory.stores.filter { Self.slug($0.city) == citySlug }
        func identity(_ entry: PageDirectory.Entry) -> StoreIdentity {
            StoreIdentity(number: entry.num, pagePath: Self.pagePath(for: entry, retailer: .lowes))
        }
        if candidates.count == 1 { return identity(candidates[0]) }
        // Several stores in one city: open each candidate's page in turn, pausing between
        // them, and compare its ZIP code with the map's. A human check on any of them ends
        // the search there, and so does a page that fails to read: the first store in the
        // directory is never taken on trust when a page went unread.
        let zip = store.postalCode.prefix(5)
        let pool = Array(candidates.prefix(Self.lowesCandidateLimit))
        var unread = candidates.count - pool.count
        if !zip.isEmpty {
            for (index, candidate) in pool.enumerated() {
                if index > 0 { try await Pace.wait(politePause) }
                try await session.load(URL(string: "https://www.lowes.com\(Self.pagePath(for: candidate, retailer: .lowes))")!)
                let page: PageStore
                do {
                    page = try await session.poll(
                        PageScripts.storePage(retailer), as: PageStore.self,
                        timeout: 20, what: "checking Lowe's store \(candidate.num)"
                    ) { page in
                        if page.kind == "blocked" { throw self.session.reportBlocked() }
                        return page.kind == "store" || page.kind == "missing"
                    }
                } catch ScrapeError.timedOut {
                    unread += 1
                    continue
                }
                let zips = [page.ldZip].compactMap { $0 } + (page.zips ?? [])
                if zips.contains(where: { $0.prefix(5) == zip }) { return identity(candidate) }
            }
        }
        // Every candidate's page was read and none gave the map's ZIP code (or the map gave
        // none to compare): the first in the directory is the best guess left.
        if unread == 0, let first = candidates.first { return identity(first) }
        if candidates.isEmpty {
            throw ScrapeError.storeNotSet("\(store.title): no matching store in the Lowe's directory")
        }
        throw ScrapeError.storeNotSet("\(store.title): couldn't tell which of the \(candidates.count) Lowe's stores in \(store.city) it is")
    }

    /// The most candidate store pages opened to match one Lowe's store.
    private static let lowesCandidateLimit = 6

    /// Lowercase letters and digits only, with common place-name abbreviations folded together
    /// ("Fort Worth", "Ft. Worth" and "Fort-Worth" all become "ftworth").
    static func slug(_ text: String) -> String {
        text.lowercased()
            .replacing("saint", with: "st")
            .replacing("fort", with: "ft")
            .replacing("mount", with: "mt")
            .filter { $0.isLetter || $0.isNumber }
    }
}

/// One page of a retailer's own clearance listing.
struct ClearancePage: Sendable {
    var items: [ProductSnapshot]
    /// How many results the site says the whole listing has.
    var total: Int?
    /// The page to ask for next; nil when the listing, or the pages the app reads of it, is done.
    var next: Int?
    /// False when the page was still filling in when the reader stopped waiting, so items,
    /// stock counts or clearance marks may be missing. Reading the same index again retries it.
    var complete = true
}

/// A retailer's clearance listing as far as it could be read.
struct ClearanceListing: Sendable {
    var items: [ProductSnapshot]
    /// How many results the site says the whole listing has.
    var total: Int?
    /// What the user should know about this reading: pages that had not finished loading, or
    /// a page that failed part-way through. Nil when everything asked for was read.
    var note: String?
}

extension ScrapeError {
    /// The site is showing a human check, which only the user can clear.
    var isBlocked: Bool {
        if case .blocked = self { return true }
        return false
    }
}

extension PageListing.Item {
    /// The card itself states an earlier price: a "Save" line, a "Was" price or a struck one.
    var statesMarkdown: Bool {
        saveAmount?.nilIfBlank != nil || savePercent?.nilIfBlank != nil || was?.nilIfBlank != nil
    }
}

extension ProductSnapshot {
    /// True when the only stock the retailer's card showed is at another store. `stock` is then
    /// nil and `stockNote` reads "Nearby only: 5 at Keller (3.8 mi)".
    var nearbyOnly: Bool {
        stockNote?.hasPrefix(RetailerClient.nearbyOnlyPrefix) == true
    }


    /// True when Home Depot marks the item as in-store clearance but shows only its online
    /// price: `priceCents` is then the online price, and the store's clearance price is lower
    /// or equal and printed only on the shelf tag.
    var clearancePriceHidden: Bool {
        notes.contains(RetailerClient.hiddenClearancePriceNote)
    }
}

/// A store's number and its page on the retailer's site.
struct StoreIdentity: Codable, Hashable, Sendable {
    var number: String
    var pagePath: String?

    /// Store numbers match when they are the same number; "0525" and "525" are one store.
    static func same(_ lhs: String?, _ rhs: String?) -> Bool {
        guard let lhs, let rhs else { return false }
        if let a = Int(lhs), let b = Int(rhs) { return a == b }
        return lhs == rhs
    }
}

extension String {
    var nilIfBlank: String? {
        let trimmed = trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

enum USStates {
    static let names: [String: String] = [
        "AL": "Alabama", "AK": "Alaska", "AZ": "Arizona", "AR": "Arkansas", "CA": "California",
        "CO": "Colorado", "CT": "Connecticut", "DE": "Delaware", "DC": "District of Columbia",
        "FL": "Florida", "GA": "Georgia", "HI": "Hawaii", "ID": "Idaho", "IL": "Illinois",
        "IN": "Indiana", "IA": "Iowa", "KS": "Kansas", "KY": "Kentucky", "LA": "Louisiana",
        "ME": "Maine", "MD": "Maryland", "MA": "Massachusetts", "MI": "Michigan", "MN": "Minnesota",
        "MS": "Mississippi", "MO": "Missouri", "MT": "Montana", "NE": "Nebraska", "NV": "Nevada",
        "NH": "New Hampshire", "NJ": "New Jersey", "NM": "New Mexico", "NY": "New York",
        "NC": "North Carolina", "ND": "North Dakota", "OH": "Ohio", "OK": "Oklahoma", "OR": "Oregon",
        "PA": "Pennsylvania", "RI": "Rhode Island", "SC": "South Carolina", "SD": "South Dakota",
        "TN": "Tennessee", "TX": "Texas", "UT": "Utah", "VT": "Vermont", "VA": "Virginia",
        "WA": "Washington", "WV": "West Virginia", "WI": "Wisconsin", "WY": "Wyoming",
    ]

    static func name(for code: String) -> String? {
        names[code.uppercased()]
    }

    static func code(forName name: String) -> String? {
        let lower = name.lowercased()
        return names.first { $0.value.lowercased() == lower }?.key
    }
}
