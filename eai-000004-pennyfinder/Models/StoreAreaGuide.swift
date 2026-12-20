import Foundation

/// Where things are in one store, worked out from the readings the app already holds for it.
///
/// A store page gives an item's aisle and bay ("Aisle 11, Bay 009"). The guide collects every
/// such reading for one store and answers three questions about an item:
///
/// - **Where is it?** Its own aisle and bay, when a reading for this store gave one.
/// - **What else is there?** Other marked-down or tracked items in the same aisle, nearest bay
///   first, so one stop can cover several.
/// - **Where is it likely to be?** For an item with no aisle on record, the aisle that holds
///   the items most like it (same department, same brand, similar name). That is an estimate
///   and is always worded as one.
///
/// Home Depot's product pages open the store's own map of its aisles ("Store Map" beside the
/// aisle and bay). When the app has read it (`StoreFloorMap`), the guide uses the names on it
/// to place an item no reading places, and `StoreMapSheet` draws it. Lowe's publishes none.
struct StoreAreaGuide: Sendable {
    /// A place in the store, and the reading that gave it.
    struct Spot: Hashable, Sendable {
        var aisle: String
        var bay: String?
        /// The reading the place came from, for its source and age.
        var source: ProductSnapshot

        var text: String { bay.map { "Aisle \(aisle), Bay \($0)" } ?? "Aisle \(aisle)" }
    }

    /// A guess at an item's aisle, from where similar items are.
    struct Estimate: Hashable, Sendable {
        enum Confidence: Sendable {
            /// Several similar items agree on the aisle.
            case likely
            /// One similar item, or similar items in more than one aisle.
            case possible
        }

        var aisle: String
        var confidence: Confidence
        /// What the similar items have in common with this one: "Ryobi", "Outdoor Power Equipment".
        var shared: String?
        /// The items the guess rests on, most alike first.
        var basis: [ProductSnapshot]
        /// Another aisle that holds similar items, when the guess is not clear-cut.
        var otherAisle: String?
    }

    /// One aisle the app has readings for.
    struct Aisle: Hashable, Identifiable, Sendable {
        var name: String
        /// Marked-down and tracked items read there.
        var count: Int
        var id: String { name }
    }

    /// One reading per product, each with an aisle: what the app holds for the store now.
    let placed: [ProductSnapshot]
    /// Shelf places remembered from readings the app no longer holds (`ShelfMemory`), for
    /// products not among `placed`. They say where a thing is shelved and nothing about its
    /// price or count, so they answer "where" and are left out of "what else is marked down
    /// in this aisle".
    let recalled: [ProductSnapshot]
    /// The store's own map of its aisles, when its site has shown one.
    let map: StoreFloorMap?

    /// - Parameter readings: Readings for one store. Those without an aisle are left out, and
    ///   a product read more than once keeps its newest reading from the store's own page, or
    ///   else its newest record.
    /// - Parameter remembered: Shelf places kept from earlier readings of the same store.
    /// - Parameter map: The store's own map of its aisles.
    init(readings: [ProductSnapshot], remembered: [ProductSnapshot] = [], map: StoreFloorMap? = nil) {
        self.map = map
        var kept: [ProductSnapshot] = []
        var index: [String: Int] = [:]
        for reading in readings {
            guard let aisle = reading.aisle?.nilIfBlank, Self.isAisle(aisle) else { continue }
            let keys = reading.matchKeys.isEmpty ? ["t:\(reading.title)"] : reading.matchKeys
            if let at = keys.lazy.compactMap({ index[$0] }).first {
                if Self.isBetter(reading, than: kept[at]) { kept[at] = reading }
                for key in keys { index[key] = at }
            } else {
                for key in keys { index[key] = kept.count }
                kept.append(reading)
            }
        }
        placed = kept
        recalled = remembered.filter { reading in
            guard let aisle = reading.aisle?.nilIfBlank, Self.isAisle(aisle) else { return false }
            let keys = reading.matchKeys.isEmpty ? ["t:\(reading.title)"] : reading.matchKeys
            return !keys.contains { index[$0] != nil }
        }
    }

    /// An aisle as a page gives it: a number ("32") or a short code ("GC", "BW"). Anything
    /// longer is a note that landed in the field, not a place.
    static func isAisle(_ text: String) -> Bool {
        text.count <= 6 && text.contains(where: \.isLetter) || Int(text) != nil
    }

    private static func isBetter(_ new: ProductSnapshot, than old: ProductSnapshot) -> Bool {
        if new.isThirdPartyRecord != old.isThirdPartyRecord { return !new.isThirdPartyRecord }
        return new.fetchedAt > old.fetchedAt
    }

    // MARK: Where an item is

    /// The item's own place at this store, when one of its readings gave it.
    func spot(for snapshot: ProductSnapshot?, lead: PennyLead? = nil) -> Spot? {
        if let snapshot, let aisle = snapshot.aisle?.nilIfBlank, Self.isAisle(aisle) {
            return Spot(aisle: aisle, bay: snapshot.bay?.nilIfBlank, source: snapshot)
        }
        let keys = Self.keys(snapshot: snapshot, lead: lead)
        guard !keys.isEmpty else { return nil }
        // A reading in hand first, then a place remembered from one that has been replaced:
        // where the item was shelved when a page last said.
        guard let match = placed.first(where: { !keys.isDisjoint(with: $0.matchKeys) })
            ?? recalled.first(where: { !keys.isDisjoint(with: $0.matchKeys) }),
            let aisle = match.aisle else { return nil }
        return Spot(aisle: aisle, bay: match.bay?.nilIfBlank, source: match)
    }

    private static func keys(snapshot: ProductSnapshot?, lead: PennyLead?) -> Set<String> {
        var keys = Set(snapshot?.matchKeys ?? [])
        if let lead {
            keys.insert("s:\(lead.sku)")
            if let item = lead.itemID?.nilIfBlank { keys.insert("i:\(item)") }
        }
        return keys
    }

    // MARK: What else is there

    /// Other items in the same aisle, nearest bay first. Leaves out the item itself.
    func neighbors(of spot: Spot, excluding snapshot: ProductSnapshot?, lead: PennyLead? = nil, limit: Int = 4) -> [ProductSnapshot] {
        let own = Self.keys(snapshot: snapshot, lead: lead)
        let here = Self.bayNumber(spot.bay)
        return placed
            .filter { $0.aisle == spot.aisle && own.isDisjoint(with: $0.matchKeys) }
            .enumerated()
            .sorted { lhs, rhs in
                let a = Self.bayDistance(lhs.element.bay, from: here), b = Self.bayDistance(rhs.element.bay, from: here)
                return a != b ? a < b : lhs.offset < rhs.offset
            }
            .prefix(limit)
            .map(\.element)
    }

    /// How many items the app holds for an aisle, apart from the item itself.
    func count(inAisle aisle: String, excluding snapshot: ProductSnapshot?, lead: PennyLead? = nil) -> Int {
        let own = Self.keys(snapshot: snapshot, lead: lead)
        return placed.count { $0.aisle == aisle && own.isDisjoint(with: $0.matchKeys) }
    }

    private static func bayNumber(_ bay: String?) -> Int? {
        bay.flatMap { Int($0.filter(\.isNumber)) }
    }

    private static func bayDistance(_ bay: String?, from here: Int?) -> Int {
        guard let here, let there = bayNumber(bay) else { return .max / 2 }
        return abs(there - here)
    }

    // MARK: Where an item is likely to be

    /// Words that say nothing about what kind of thing an item is.
    private static let fillerWords: Set<String> = [
        "the", "and", "with", "for", "pack", "kit", "set", "piece", "inch", "volt", "amp", "gal", "new", "home", "depot",
        "white", "black", "gray", "grey", "brown", "silver", "red", "blue", "green", "color", "finish", "size", "each",
    ]

    /// The words of a title that say what kind of thing it is: three letters or more, no
    /// numbers or sizes, no filler.
    static func keywords(_ title: String) -> Set<String> {
        Set(title.lowercased()
            .split { !$0.isLetter }
            .map(String.init)
            .filter { $0.count >= 3 && !fillerWords.contains($0) })
    }

    /// How alike two items are, from 0. A shared department counts most, then a shared brand,
    /// then how much of their names they share.
    static func likeness(category: String?, brand: String?, words: Set<String>, to other: ProductSnapshot) -> Double {
        var score = 0.0
        if let category = category?.nilIfBlank?.lowercased(), category == other.category?.lowercased() { score += 3 }
        if let brand = brand?.nilIfBlank?.lowercased(), brand == other.brand?.lowercased() { score += 2 }
        let theirs = keywords(other.title)
        if !words.isEmpty, !theirs.isEmpty {
            let shared = words.intersection(theirs).count
            score += 4 * Double(shared) / Double(words.union(theirs).count)
            // Two items of one kind usually share the noun, whatever else differs.
            if shared >= 2 { score += 1 }
        }
        return score
    }

    /// An item that is like the one asked about, and how like.
    private struct Hint {
        var item: ProductSnapshot
        var score: Double
    }

    /// The hints one aisle holds, best first, and what its three best add up to.
    private struct AisleHints {
        var aisle: String
        var hints: [Hint]
        var total: Double
    }

    /// The least likeness that makes one item a hint to another's aisle: a shared brand or
    /// department with something of the name, or most of the name.
    static let hintLikeness = 2.5

    /// The aisle that holds the items most like this one. Nil when the item's own place is
    /// known (ask `spot` first), or when nothing alike has a place.
    func estimate(title: String, brand: String?, category: String?, excluding snapshot: ProductSnapshot? = nil, lead: PennyLead? = nil) -> Estimate? {
        let own = Self.keys(snapshot: snapshot, lead: lead)
        let words = Self.keywords(title)
        var byAisle: [String: [Hint]] = [:]
        for other in placed + recalled where own.isDisjoint(with: other.matchKeys) {
            guard let aisle = other.aisle else { continue }
            let score = Self.likeness(category: category, brand: brand, words: words, to: other)
            if score >= Self.hintLikeness { byAisle[aisle, default: []].append(Hint(item: other, score: score)) }
        }
        // An aisle is judged by its three best matches, so a long aisle of loosely similar
        // things does not outweigh a short one of the same thing.
        var ranked: [AisleHints] = []
        for (aisle, hints) in byAisle {
            let best = hints.sorted { $0.score > $1.score }
            let total = best.prefix(3).reduce(0.0) { $0 + $1.score }
            ranked.append(AisleHints(aisle: aisle, hints: best, total: total))
        }
        ranked.sort { lhs, rhs in
            lhs.total != rhs.total ? lhs.total > rhs.total : lhs.aisle < rhs.aisle
        }
        guard let top = ranked.first else { return nil }
        let second: AisleHints? = ranked.count > 1 ? ranked[1] : nil
        let clear = second.map { top.total >= $0.total * 1.5 } ?? true
        let basis: [ProductSnapshot] = top.hints.prefix(3).map { $0.item }
        return Estimate(
            aisle: top.aisle,
            confidence: clear && top.hints.count >= 2 ? .likely : .possible,
            shared: Self.shared(category: category, brand: brand, with: basis),
            basis: basis,
            otherAisle: clear ? nil : second?.aisle
        )
    }

    /// What the basis items all share with the item, in the source's own words.
    private static func shared(category: String?, brand: String?, with basis: [ProductSnapshot]) -> String? {
        if let brand = brand?.nilIfBlank, basis.allSatisfy({ $0.brand?.lowercased() == brand.lowercased() }) { return brand }
        if let category = category?.nilIfBlank, basis.allSatisfy({ $0.category?.lowercased() == category.lowercased() }) { return category }
        return nil
    }

    // MARK: Where its department is

    /// The aisles this store's readings put a department in, the busiest first up to three,
    /// then in walking order, and how many readings that rests on. Empty when the app has
    /// read no aisle for anything in that department here.
    func aisles(of department: StoreDepartment) -> (aisles: [String], count: Int) {
        var counts: [String: Int] = [:]
        for reading in placed + recalled {
            guard let aisle = reading.aisle,
                  StoreDepartment.guess(title: reading.title, brand: reading.brand, category: reading.category) == department
            else { continue }
            counts[aisle, default: 0] += 1
        }
        guard let most = counts.values.max() else { return ([], 0) }
        // An aisle with one stray item beside a department's main run is left out.
        let main = counts.filter { $0.value * 3 >= most }
            .sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }
            .prefix(3)
        let ordered = main.map(\.key).sorted { Self.walkKey($0) < Self.walkKey($1) }
        return (ordered, main.reduce(0) { $0 + $1.value })
    }

    // MARK: Where to look, whatever is known

    /// Where to look for an item. Always an answer: the firmest the readings give, and at
    /// the least the item's department (see `ItemPlace`).
    ///
    /// - Parameter linked: A similar item whose shelf was looked up on the store's site for
    ///   this one, if that was done.
    /// - Parameter department: The department someone has already worked out for the item.
    ///   Without it the app works one out from the title, brand and category.
    /// - Parameter kind: What the item is in a few words ("ceiling fan"), for finding it on
    ///   the store's map.
    /// - Parameter shelfLabel: The name on the store's map someone has picked for the item.
    func place(
        title: String, brand: String?, category: String?, snapshot: ProductSnapshot?, lead: PennyLead? = nil,
        linked: ProductSnapshot? = nil, department: StoreDepartment? = nil, kind: String? = nil, shelfLabel: String? = nil
    ) -> ItemPlace {
        if let spot = spot(for: snapshot, lead: lead) { return ItemPlace(.own(spot)) }
        let estimate = estimate(title: title, brand: brand, category: category, excluding: snapshot, lead: lead)
        if let estimate, estimate.confidence == .likely { return ItemPlace(.similar(estimate)) }
        // One similar item looked up for this very item beats a loose match among the rest.
        if let linked, let aisle = linked.aisle?.nilIfBlank, Self.isAisle(aisle) {
            return ItemPlace(.lookedUp(Spot(aisle: aisle, bay: linked.bay?.nilIfBlank, source: linked)))
        }
        // The store's own map, under the name picked for the item or one that is plainly
        // what the item is.
        if let map, let hit = shelfLabel?.nilIfBlank.flatMap({ map.aisles(named: $0) }) ?? map.match(kind: kind, title: title) {
            return ItemPlace(.mapped(name: hit.name, aisles: hit.aisles, byDepartment: false))
        }
        if let estimate { return ItemPlace(.similar(estimate)) }
        guard let department = department ?? StoreDepartment.guess(title: title, brand: brand, category: category) else {
            return ItemPlace(.unplaced)
        }
        if let hit = map?.aisles(of: department) {
            return ItemPlace(.mapped(name: hit.name, aisles: hit.aisles, byDepartment: true))
        }
        let found = aisles(of: department)
        return ItemPlace(.department(department, aisles: found.aisles, count: found.count))
    }

    // MARK: The aisles

    /// Every aisle with a reading, in walking order: numbers first, lowest first, then codes.
    var aisles: [Aisle] {
        Dictionary(grouping: placed, by: { $0.aisle ?? "" })
            .filter { !$0.key.isEmpty }
            .map { Aisle(name: $0.key, count: $0.value.count) }
            .sorted { Self.walkKey($0.name) < Self.walkKey($1.name) }
    }

    /// Sorts "02" before "10" before "BW".
    static func walkKey(_ aisle: String) -> String {
        Int(aisle).map { String(format: "0%04d", $0) } ?? "1\(aisle)"
    }
}
