import Foundation

/// Shelf places the app has read, kept after the reading that gave them is gone.
///
/// A store's page shows an item's aisle and bay while the store has it on hand. Once the page
/// says "unavailable" the aisle is no longer on it, and the newer reading replaces the older
/// one in the app's lists. The item still belongs to the same bay, and a marked-down item the
/// page has stopped counting is exactly the one worth walking to. So every aisle and bay the
/// app reads is kept here, by store, with nothing else from the reading: no price and no
/// count, which go stale. `StoreAreaGuide` is given these beside the readings in hand.
///
/// It also keeps, for an item that has no place of its own, the similar item whose shelf was
/// looked up on the store's site for it, so the answer does not have to be looked up twice.
final class ShelfMemory {
    private struct Saved: Codable {
        var stores: [String: [ProductSnapshot]] = [:]
        var links: [String: [String: ProductSnapshot]] = [:]
        /// Each store's own map of its aisles, when its site has shown one.
        var maps: [String: StoreFloorMap]?
    }

    /// The most places kept for one store, and the most stores.
    private static let placesPerStore = 3000
    private static let storeLimit = 8

    private var saved = Saved()
    /// For each store, where each product key's place is in its list.
    private var index: [String: [String: Int]] = [:]
    /// What was last taken in for each store, so the same readings are not gone through twice.
    private var lastIntake: [String: String] = [:]
    private let url: URL?
    private var writing: Task<Void, Never>?

    /// - Parameter fileName: The file to keep the places in. Nil keeps them for this run
    ///   only, which is what sample data gets.
    init(fileName: String?) {
        url = fileName.map { SavedFiles.directory.appending(path: $0) }
        guard let url, let data = try? Data(contentsOf: url),
              let read = try? JSONDecoder().decode(Saved.self, from: data) else { return }
        saved = read
        for key in saved.stores.keys { reindex(key) }
    }

    static func storeKey(_ retailer: Retailer, _ number: String?) -> String? {
        guard let number = number?.nilIfBlank else { return nil }
        return "\(retailer.rawValue)|\(Int(number).map(String.init) ?? number)"
    }

    private static func keys(of reading: ProductSnapshot) -> [String] {
        reading.matchKeys.isEmpty ? ["t:\(reading.title)"] : reading.matchKeys
    }

    private func reindex(_ store: String) {
        var table: [String: Int] = [:]
        for (at, reading) in (saved.stores[store] ?? []).enumerated() {
            for key in Self.keys(of: reading) { table[key] = at }
        }
        index[store] = table
    }

    /// The reading cut down to what a place needs: which product, which shelf, who said so
    /// and when.
    private static func slim(_ reading: ProductSnapshot) -> ProductSnapshot {
        var kept = reading
        kept.priceCents = nil
        kept.wasCents = nil
        kept.stock = nil
        kept.stockNote = nil
        kept.notes = []
        kept.url = nil
        kept.imageURL = nil
        kept.query = nil
        kept.possiblePenny = nil
        kept.clearanceFlag = false
        // An aisle a third party's record supplied to a page reading is that record's.
        if let record = reading.matchedRecord, record.suppliedLocation == true {
            kept.sourceName = record.sourceName
            kept.checkedAt = record.checkedAt
            kept.checkedText = record.checkedText
            kept.fetchedAt = record.fetchedAt
        }
        kept.matchedRecord = nil
        return kept
    }

    private static func isBetter(_ new: ProductSnapshot, than old: ProductSnapshot) -> Bool {
        if new.isThirdPartyRecord != old.isThirdPartyRecord { return !new.isThirdPartyRecord }
        return new.fetchedAt > old.fetchedAt
    }

    // MARK: Taking readings in

    /// Keeps the shelf place of every reading that has one. Readings for another store are
    /// left out, as are those with no aisle.
    func absorb(_ readings: [ProductSnapshot], retailer: Retailer, store number: String?) {
        guard let store = Self.storeKey(retailer, number) else { return }
        let placed = readings.filter { reading in
            guard let aisle = reading.aisle?.nilIfBlank, StoreAreaGuide.isAisle(aisle), reading.retailer == retailer else { return false }
            return reading.storeNumber == nil || StoreIdentity.same(reading.storeNumber, number)
        }
        guard !placed.isEmpty else { return }
        let newest = placed.map(\.fetchedAt).max() ?? .distantPast
        let intake = "\(placed.count)|\(newest.timeIntervalSinceReferenceDate)"
        guard lastIntake[store] != intake else { return }
        lastIntake[store] = intake

        var list = saved.stores[store] ?? []
        var table = index[store] ?? [:]
        var changed = false
        for reading in placed {
            let keys = Self.keys(of: reading)
            if let at = keys.lazy.compactMap({ table[$0] }).first {
                let held = list[at]
                guard Self.isBetter(reading, than: held) else { continue }
                // The same shelf read again is only a newer date, and not worth a write.
                if held.aisle != reading.aisle || held.bay != reading.bay || held.isThirdPartyRecord != reading.isThirdPartyRecord
                    || reading.fetchedAt.timeIntervalSince(held.fetchedAt) > 86_400 { changed = true }
                list[at] = Self.slim(reading)
                for key in keys { table[key] = at }
            } else {
                list.append(Self.slim(reading))
                for key in keys { table[key] = list.count - 1 }
                changed = true
            }
        }
        saved.stores[store] = list
        index[store] = table
        if changed {
            trim(store)
            scheduleWrite()
        }
    }

    private func trim(_ store: String) {
        if var list = saved.stores[store], list.count > Self.placesPerStore {
            list.sort { $0.fetchedAt > $1.fetchedAt }
            saved.stores[store] = Array(list.prefix(Self.placesPerStore))
            reindex(store)
        }
        guard saved.stores.count > Self.storeLimit else { return }
        // The stores read longest ago go first.
        let byAge = saved.stores.map { (key: $0.key, newest: $0.value.map(\.fetchedAt).max() ?? .distantPast) }
            .sorted { $0.newest > $1.newest }
        for old in byAge.dropFirst(Self.storeLimit) where old.key != store {
            saved.stores[old.key] = nil
            saved.links[old.key] = nil
            saved.maps?[old.key] = nil
            index[old.key] = nil
        }
    }

    // MARK: Asking

    /// Every shelf place kept for the store.
    func readings(retailer: Retailer, store number: String?) -> [ProductSnapshot] {
        guard let store = Self.storeKey(retailer, number) else { return [] }
        return saved.stores[store] ?? []
    }

    /// Notes that `similar`, a reading with a shelf place, was looked up for the item the
    /// keys name.
    func link(_ keys: [String], to similar: ProductSnapshot, retailer: Retailer, store number: String?) {
        guard let store = Self.storeKey(retailer, number), !keys.isEmpty, similar.aisle?.nilIfBlank != nil else { return }
        let kept = Self.slim(similar)
        for key in keys { saved.links[store, default: [:]][key] = kept }
        scheduleWrite()
    }

    /// The similar item looked up for an item, if one was.
    func linked(_ keys: [String], retailer: Retailer, store number: String?) -> ProductSnapshot? {
        guard let store = Self.storeKey(retailer, number), let table = saved.links[store] else { return nil }
        return keys.lazy.compactMap { table[$0] }.first
    }

    // MARK: The store's own map

    /// The most stores a map is kept for. A map with its drawing is a few hundred kilobytes.
    private static let mapLimit = 4

    /// The store's own map of its aisles, if its site has shown the app one.
    func map(retailer: Retailer, store number: String?) -> StoreFloorMap? {
        guard let store = Self.storeKey(retailer, number) else { return nil }
        return saved.maps?[store]
    }

    /// True when the app has no map for the store, or one old enough to read again.
    func wantsMap(retailer: Retailer, store number: String?, now: Date = .now) -> Bool {
        guard Self.storeKey(retailer, number) != nil else { return false }
        return map(retailer: retailer, store: number)?.isFresh(now: now) != true
    }

    func keep(_ map: StoreFloorMap, retailer: Retailer) {
        guard let store = Self.storeKey(retailer, map.storeNumber), !map.aisles.isEmpty else { return }
        var maps = saved.maps ?? [:]
        maps[store] = map
        // The maps read longest ago go first.
        for old in maps.sorted(by: { $0.value.readAt > $1.value.readAt }).dropFirst(Self.mapLimit) { maps[old.key] = nil }
        saved.maps = maps
        scheduleWrite()
    }

    func clear() {
        saved = Saved()
        index = [:]
        lastIntake = [:]
        scheduleWrite()
    }

    // MARK: Saving

    /// Writes a moment later, so a run of readings is one write.
    private func scheduleWrite() {
        guard let url, writing == nil else { return }
        writing = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            guard let self else { return }
            self.writing = nil
            guard let data = try? JSONEncoder().encode(self.saved) else { return }
            await Task.detached(priority: .utility) {
                try? data.write(to: url, options: .atomic)
            }.value
        }
    }
}
