import Foundation

/// Signal strength and in-store location for the lists and the item page.
extension AppModel {
    // MARK: Signal strength

    /// How much points to an item, for setting it against others (`SignalRanker`). Built from
    /// the same reading, report and tracking log the item's page builds its scorecard from, so
    /// a row's meter and the page's scorecard agree.
    func strength(for item: DetailItem, now: Date = .now) -> SignalStrength {
        let snapshot = item.snapshot ?? item.lead.flatMap { check(for: $0) }
        let lead = item.lead ?? snapshot.flatMap { lead(matching: $0) }
        let whole = DetailItem(lead: lead, snapshot: snapshot)
        return SignalRanker.strength(
            snapshot: snapshot, lead: lead, log: trackLog(for: whole),
            homeState: selected[item.retailer]?.state, now: now
        )
    }

    func strength(of snapshot: ProductSnapshot, lead: PennyLead? = nil) -> SignalStrength {
        strength(for: DetailItem(lead: lead, snapshot: snapshot))
    }

    func strength(of lead: PennyLead) -> SignalStrength {
        strength(for: DetailItem(lead: lead, snapshot: check(for: lead)))
    }

    func strength(of entry: WatchedItem) -> SignalStrength {
        let lead = entry.snapshot.flatMap { lead(matching: $0) }
            ?? leads.first { $0.retailer == entry.retailer && $0.sku == entry.code }
        return SignalRanker.strength(
            snapshot: entry.snapshot, lead: lead, log: tracker.log(for: entry.id),
            homeState: selected[entry.retailer]?.state
        )
    }

    /// Reported pennies with the strongest signals first. Ties keep the list's own order.
    func byStrength(_ leads: [PennyLead]) -> [PennyLead] {
        leads.enumerated()
            .map { (offset: $0.offset, lead: $0.element, score: strength(of: $0.element).score) }
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.offset < $1.offset }
            .map(\.lead)
    }

    /// Readings with the strongest signals first. Ties keep the order given.
    func byStrength(_ items: [ProductSnapshot]) -> [ProductSnapshot] {
        items.enumerated()
            .map { (offset: $0.offset, item: $0.element, score: strength(of: $0.element).score) }
            .sorted { $0.score != $1.score ? $0.score > $1.score : $0.offset < $1.offset }
            .map(\.item)
    }

    // MARK: Where things are in the store

    /// Every reading the app holds for the retailer's store in play: the Clearance list, and
    /// what the store's page showed for a reported penny, a scan or a tracked item.
    func storeReadings(for retailer: Retailer) -> [ProductSnapshot] {
        guard let number = selected[retailer]?.number else { return [] }
        let held = Array(leadChecks.values) + history.compactMap(\.snapshot) + watchlist.compactMap(\.snapshot)
        let own = held.filter { $0.retailer == retailer && StoreIdentity.same($0.storeNumber, number) }
        return own + clearanceItems(for: retailer)
    }

    /// Where things are in the retailer's store in play (`StoreAreaGuide`): the readings in
    /// hand, the shelf places remembered from readings that have since been replaced, and the
    /// store's own map of its aisles when its site has shown one.
    /// Every place in the readings in hand is remembered on the way (`ShelfMemory`).
    func areaGuide(for retailer: Retailer) -> StoreAreaGuide {
        let readings = storeReadings(for: retailer)
        let number = selected[retailer]?.number
        shelves.absorb(readings, retailer: retailer, store: number)
        return StoreAreaGuide(
            readings: readings, remembered: shelves.readings(retailer: retailer, store: number),
            map: shelves.map(retailer: retailer, store: number)
        )
    }

    // MARK: The number to compare in the aisle

    /// The store SKU of an item, from whichever source knows it: its own reading, the report
    /// that matches it, or the number it was tracked under when that is a store SKU.
    func storeSKU(snapshot: ProductSnapshot?, lead: PennyLead? = nil, trackedCode: String? = nil) -> String? {
        if let sku = snapshot?.sku?.nilIfBlank { return sku }
        if let sku = lead?.sku.nilIfBlank { return sku }
        if let sku = snapshot.flatMap({ self.lead(matching: $0) })?.sku.nilIfBlank { return sku }
        // A tracked item's own number is a store SKU when it is not its UPC or its page number.
        if let code = trackedCode?.nilIfBlank, code != snapshot?.upc, code != snapshot?.itemID,
           BarcodeNormalizer.normalize(code)?.kind == .storeNumber {
            return code
        }
        return nil
    }
}
