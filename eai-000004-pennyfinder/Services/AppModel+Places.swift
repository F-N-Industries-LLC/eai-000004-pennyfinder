import Foundation

/// Where an item is, when no reading in hand says: the app's own answer from everything it
/// has read at the store, and the look-ups that improve on it. Also the store's site searched
/// as a shopper would, for the assistant.
///
/// Every page here is a public page read in the app's web view, one at a time, with the same
/// pauses the app keeps between its own readings. A site that asks for a human check is left
/// alone until the user has cleared it.
extension AppModel {
    // MARK: From what the app holds

    /// The keys an item is known by, for remembering what was looked up for it.
    static func placeKeys(snapshot: ProductSnapshot?, lead: PennyLead?, title: String) -> [String] {
        var keys = snapshot?.matchKeys ?? []
        if let lead {
            keys.append("s:\(lead.sku)")
            if let item = lead.itemID?.nilIfBlank { keys.append("i:\(item)") }
        }
        return keys.isEmpty ? ["t:\(title)"] : keys
    }

    /// Where to look for an item at the retailer's store in play, from what the app holds.
    /// Always an answer (`ItemPlace`).
    func place(
        snapshot: ProductSnapshot?, lead: PennyLead? = nil, title: String, brand: String? = nil, category: String? = nil,
        retailer: Retailer, department: StoreDepartment? = nil, kind: String? = nil, shelfLabel: String? = nil,
        guide: StoreAreaGuide? = nil
    ) -> ItemPlace {
        let guide = guide ?? areaGuide(for: retailer)
        let keys = Self.placeKeys(snapshot: snapshot, lead: lead, title: title)
        return guide.place(
            title: title, brand: brand, category: category, snapshot: snapshot, lead: lead,
            linked: shelves.linked(keys, retailer: retailer, store: selected[retailer]?.number),
            department: department, kind: kind?.nilIfBlank ?? Self.kindWords(title: title, brand: brand), shelfLabel: shelfLabel
        )
    }

    /// The store's own map of its aisles, for the retailer's store in play.
    func storeMap(for retailer: Retailer) -> StoreFloorMap? {
        shelves.map(retailer: retailer, store: selected[retailer]?.number)
    }

    // MARK: Pacing

    /// Waits out what is left of the pause between two pages the assistant loads from a
    /// store's site, and marks the next one as starting now.
    func assistantPause(_ gap: Duration) async throws {
        if let last = lastAssistantPage {
            let wanted = Double(gap.components.seconds) + Double(gap.components.attoseconds) / 1e18
            let left = wanted - Date.now.timeIntervalSince(last)
            if left > 0.05 { try await Pace.wait(.milliseconds(Int(left * 1000))) }
        }
        lastAssistantPage = .now
    }

    // MARK: Searching the store's site

    /// What a search of the store's site came to.
    enum SiteSearchOutcome {
        case found(RetailerClient.SiteSearch)
        /// The search ran and the site had nothing for those words.
        case nothing
        /// The site asked for a human check. Nothing more is loaded.
        case blocked
        case unavailable(String)
    }

    /// Searches the store's own site for the assistant, as a shopper would type it, with the
    /// store in play selected. One page load.
    func assistantSiteSearch(_ words: String, scope: RetailerClient.SearchScope, retailer: Retailer) async -> SiteSearchOutcome {
        let words = words.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else { return .unavailable("There were no words to search for.") }
        guard let store = selected[retailer], store.number != nil else { return .unavailable("No store is chosen.") }
        // Sample data reads nothing from the network: the search is answered from the sample.
        if isDemo {
            let finds = DemoData.siteFinds(matching: words, at: store)
            return finds.isEmpty ? .nothing : .found(.init(items: finds, total: finds.count, complete: true, scope: scope))
        }
        guard !gate.isBlocked(Site(retailer)) else { return .blocked }
        let epoch = epoch
        do {
            try await assistantPause(Pace.betweenListingPages)
            let result = try await client(for: retailer).search(words, scope: scope, at: store)
            lastAssistantPage = .now
            guard epoch == self.epoch else { return .unavailable("The store changed while the page was being read.") }
            return result.items.isEmpty ? .nothing : .found(result)
        } catch is CancellationError {
            return .unavailable("Stopped.")
        } catch let error as ScrapeError where error.isBlocked {
            return .blocked
        } catch ScrapeError.notFound {
            lastAssistantPage = .now
            return .nothing
        } catch {
            lastAssistantPage = .now
            return .unavailable(error.localizedDescription)
        }
    }

    // MARK: Finding an item's shelf

    /// What looking for one item's shelf came to.
    struct PlaceLookup {
        var place: ItemPlace
        /// A fresh reading of the item's own page, when it was read on the way.
        var reading: ProductSnapshot?
        /// How many pages were loaded.
        var pages = 0
        /// The store's site asked for a human check, so nothing more should be asked of it.
        var blocked = false
    }

    /// The words a shopper would type to find things of an item's kind: the end of its
    /// name, where a product title keeps the noun ("Hanging Shop Light Fixture"), without
    /// the brand, sizes, counts or what follows "with", "for" and "in".
    static func kindWords(title: String, brand: String? = nil) -> String {
        var text = title
        if let brand = brand?.nilIfBlank, text.lowercased().hasPrefix(brand.lowercased() + " ") {
            text = String(text.dropFirst(brand.count + 1))
        }
        func words(_ text: String) -> [String] {
            text.split { !$0.isLetter && !$0.isNumber && $0 != "-" && $0 != "/" }
                .map(String.init)
                .filter { word in
                    word.count > 1 && !word.contains(where: \.isNumber)
                        && !["in", "ft", "lbs", "lb", "oz", "gal", "qt", "pack", "piece", "pc", "cu", "sq", "volt", "watt", "amp"].contains(word.lowercased())
                }
        }
        var head = text
        for cut in [" with ", " for ", " in ", " (", ", "] {
            if let range = head.range(of: cut, options: .caseInsensitive) { head = String(head[..<range.lowerBound]) }
        }
        var kept = words(head)
        if kept.count < 2 { kept = words(text) }
        return kept.suffix(4).joined(separator: " ")
    }

    /// Looks for an item's shelf at the retailer's store in play, when no reading in hand
    /// gives it. In order, stopping at the first that answers:
    ///
    /// 1. PennyCentral's record of the item at this store (Home Depot only). Its record keeps
    ///    the aisle and bay after the store has sold out, which the store's own page does not.
    /// 2. The item's own page on the store's site, which gives the aisle and bay while the
    ///    store has the item.
    /// 3. A similar item the store has on hand: the store's site is searched for the kind of
    ///    item, and the shelf of the closest match in stock is read. The item is then shown
    ///    as near that shelf, and never as on it.
    ///
    /// What is found is remembered (`ShelfMemory`), so it is looked up once. Sample data
    /// reads nothing and answers from what it holds.
    ///
    /// - Parameter kind: Words for the kind of item, when someone has already worked them
    ///   out. Without them the app takes them from the title.
    /// - Parameter pages: The most pages to load.
    /// - Parameter readsOwnPage: False when the item's page has just been read.
    func lookUpPlace(
        snapshot: ProductSnapshot?, lead: PennyLead? = nil, title: String, brand: String? = nil, category: String? = nil,
        retailer: Retailer, kind: String? = nil, department: StoreDepartment? = nil, shelfLabel: String? = nil,
        pages: Int = 3, readsOwnPage: Bool = true
    ) async -> PlaceLookup {
        func held(_ reading: ProductSnapshot? = nil) -> ItemPlace {
            place(
                snapshot: reading ?? snapshot, lead: lead, title: title, brand: brand, category: category, retailer: retailer,
                department: department, kind: kind, shelfLabel: shelfLabel
            )
        }
        var result = PlaceLookup(place: held())
        guard !result.place.isOwn, !isDemo, let store = selected[retailer], let number = store.number else { return result }
        let epoch = epoch
        let keys = Self.placeKeys(snapshot: snapshot, lead: lead, title: title)
        var current = snapshot

        // 1. PennyCentral's record of this item at this store.
        let itemID = snapshot?.itemID?.nilIfBlank ?? lead?.itemID?.nilIfBlank
        if retailer == .homeDepot, let itemID, result.pages < pages, !gate.isBlocked(.pennyCentral) {
            result.pages += 1
            // A breath before the page, so one record after another is not a burst.
            try? await Pace.wait(.seconds(1))
            if let shelf = try? await clearance.finder.shelf(item: itemID, store: store), epoch == self.epoch {
                var record = ProductSnapshot(retailer: retailer, title: title)
                record.storeNumber = number
                record.brand = brand
                record.category = category
                record.itemID = itemID
                record.sku = shelf.sku ?? snapshot?.sku ?? lead?.sku
                record.upc = shelf.upc ?? snapshot?.upc
                record.aisle = shelf.aisle
                record.bay = shelf.bay
                record.sourceName = ClearanceFinderService.sourceName
                record.checkedText = shelf.checkedText
                record.checkedAt = shelf.checkedText.flatMap { ClearanceFinderService.date(fromRelative: $0, now: .now) }
                shelves.absorb([record], retailer: retailer, store: number)
                result.place = held()
                if result.place.isOwn { return result }
            }
            if Task.isCancelled || epoch != self.epoch { return result }
        }

        // 2. The item's own page, which shows the shelf while the store has the item.
        let site = Site(retailer)
        if readsOwnPage, result.pages < pages, !gate.isBlocked(site), snapshot?.inStock != false,
           Self.lookupNumbers(for: DetailItem(lead: lead, snapshot: snapshot)) != nil {
            try? await assistantPause(Pace.betweenAutomaticLookups)
            if Task.isCancelled { return result }
            result.pages += 1
            let outcome = await assistantCheck(DetailItem(lead: lead, snapshot: snapshot))
            lastAssistantPage = .now
            switch outcome {
            case .read(let reading):
                result.reading = reading
                current = reading
                shelves.absorb([reading], retailer: retailer, store: number)
                result.place = held(reading)
                if result.place.isOwn { return result }
            case .blocked:
                result.blocked = true
                return result
            case .notFound, .unavailable:
                break
            }
            if Task.isCancelled || epoch != self.epoch { return result }
        }

        // 3. A similar item the store has on hand. Several held items that agree on an aisle,
        //    or the store's own map naming the aisle, are already as good as that, so nothing
        //    is loaded for those. (Reading the item's page may just have brought the map in.)
        result.place = held(current)
        if result.place.isNarrow { return result }
        guard result.pages < pages, !gate.isBlocked(site) else { return result }
        let words = kind?.nilIfBlank ?? Self.kindWords(title: title, brand: brand)
        guard !words.isEmpty else { return result }
        result.pages += 1
        let found: RetailerClient.SiteSearch
        switch await assistantSiteSearch(words, scope: .everything, retailer: retailer) {
        case .found(let search): found = search
        case .blocked:
            result.blocked = true
            return result
        case .nothing, .unavailable:
            return result
        }
        guard epoch == self.epoch, !Task.isCancelled else { return result }
        let own = Set(keys)
        let titleWords = StoreAreaGuide.keywords(title)
        let candidates = found.items.enumerated()
            .filter { ($0.element.stock ?? 0) > 0 && own.isDisjoint(with: $0.element.matchKeys) && $0.element.url != nil }
            .map { (item: $0.element, at: $0.offset, like: StoreAreaGuide.likeness(category: category, brand: brand, words: titleWords, to: $0.element)) }
            .sorted { $0.like != $1.like ? $0.like > $1.like : $0.at < $1.at }
            .prefix(2)
        let guide = areaGuide(for: retailer)
        for candidate in candidates {
            // A match whose shelf the app already knows costs nothing more.
            if let known = guide.spot(for: candidate.item) {
                shelves.link(keys, to: known.source, retailer: retailer, store: number)
                break
            }
            guard result.pages < pages, let url = candidate.item.url else { break }
            try? await assistantPause(Pace.betweenAutomaticLookups)
            if Task.isCancelled { return result }
            result.pages += 1
            do {
                let reading = try await client(for: retailer).page(at: url, named: candidate.item.title, at: store, pace: .automatic)
                lastAssistantPage = .now
                guard epoch == self.epoch else { return result }
                guard reading.aisle?.nilIfBlank != nil, StoreIdentity.same(reading.storeNumber, number) else { continue }
                shelves.absorb([reading], retailer: retailer, store: number)
                shelves.link(keys, to: reading, retailer: retailer, store: number)
                break
            } catch let error as ScrapeError where error.isBlocked {
                result.blocked = true
                return result
            } catch {
                lastAssistantPage = .now
                continue
            }
        }
        result.place = held(current)
        return result
    }
}
