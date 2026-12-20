import Foundation
import Observation
import UIKit

/// What was read about clearance at one store, beyond the retailer's markdown listing that
/// `AppModel.deals` already holds.
struct ClearanceState: Codable, Sendable {
    /// The retailer's own clearance listing for the store.
    var siteItems: [ProductSnapshot] = []
    /// PennyCentral Clearance Finder records for the store (Home Depot only).
    var records: [ProductSnapshot] = []
    /// How many items the Finder says it has for the store; `records` may hold fewer.
    var recordsTotal: Int?
    /// Anything the reading wants the user to know (cut short, no data for the store…).
    var notes: [String] = []
    /// When a reading was last tried, whether or not any source answered. This says nothing
    /// about how old the items are: see `siteRead` and `recordsRead`.
    var updated: Date?
    var storeNumber: String?
    // The fields below were added after states were first saved to disk. They stay optional
    // so files written by older versions still decode. An older file has neither, and is
    // treated as never read successfully: its items stay on show and it is read again.
    /// When the retailer's clearance listing was last read successfully.
    var siteRead: Date?
    /// When PennyCentral's records were last read successfully (including a reading that
    /// found the store has none).
    var recordsRead: Date?
    /// How many readings in a row ended with a source failing; nil after one where every
    /// source in use answered.
    var failedTries: Int?

    enum CodingKeys: String, CodingKey {
        case siteItems, records, recordsTotal, notes, updated, storeNumber, siteRead, recordsRead, failedTries
    }

    /// Whether the sources should be read again without being asked.
    ///
    /// True once any source that is in use has gone `maxAge` without a successful reading. A
    /// reading that just failed is not repeated at once: after a try, the next automatic one
    /// waits (see `retryDelay`), so a site that is blocking or down is not asked on every launch.
    ///
    /// A time ahead of the clock (the clock was set back since) is not trusted: a reading
    /// dated in the future counts as due, and a try dated in the future holds nothing back.
    func needsReading(retailer: Retailer, usesRecords: Bool, now: Date = .now,
                      maxAge: TimeInterval = ClearanceStore.maxAge,
                      retryAfter: TimeInterval = ClearanceStore.retryAfter) -> Bool {
        var reads = [siteRead]
        if retailer == .homeDepot, usesRecords { reads.append(recordsRead) }
        let due = reads.contains { read in
            guard let read, read <= now else { return true }
            return now.timeIntervalSince(read) > maxAge
        }
        guard due else { return false }
        let wait = retryDelay(maxAge: maxAge, retryAfter: retryAfter)
        if let tried = updated, tried <= now, now.timeIntervalSince(tried) < wait { return false }
        return true
    }

    /// How long after a try the next automatic one waits: `retryAfter`, doubling with each
    /// failed reading in a row, up to `maxAge`. An automatic reading asks every source again,
    /// so while one source keeps failing (a site that blocks the app, say) the others are
    /// soon asked no more often than they would be if nothing had failed.
    func retryDelay(maxAge: TimeInterval = ClearanceStore.maxAge,
                    retryAfter: TimeInterval = ClearanceStore.retryAfter) -> TimeInterval {
        let doublings = min(max((failedTries ?? 1) - 1, 0), 10)
        return min(maxAge, retryAfter * pow(2, Double(doublings)))
    }

    // What a reading does to the state. A source that fails calls none of the first two, so
    // its items and its reading time stay as they were; only `tried` is stamped every time.

    mutating func siteWasRead(_ items: [ProductSnapshot], at now: Date = .now) {
        siteItems = items
        siteRead = now
    }

    mutating func recordsWereRead(_ items: [ProductSnapshot], total: Int?, at now: Date = .now) {
        records = items
        recordsTotal = total
        recordsRead = now
    }

    /// The Finder is turned off: nothing of it is kept.
    mutating func dropRecords() {
        records = []
        recordsTotal = nil
        recordsRead = nil
    }

    /// - Parameter failed: Whether any source in use failed in this reading.
    mutating func tried(at now: Date = .now, failed: Bool = false) {
        updated = now
        failedTries = failed ? (failedTries ?? 0) + 1 : nil
    }
}

extension ClearanceState {
    /// Nothing is required. An item this build cannot read is left out on its own, and a
    /// field that is missing or unreadable falls back to "not known", so one odd value never
    /// costs the rest of what was read for the store.
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        siteItems = SavedFileDecoding.array(c, .siteItems)
        records = SavedFileDecoding.array(c, .records)
        recordsTotal = SavedFileDecoding.optional(c, .recordsTotal)
        notes = SavedFileDecoding.array(c, .notes)
        updated = SavedFileDecoding.optional(c, .updated)
        storeNumber = SavedFileDecoding.optional(c, .storeNumber)
        siteRead = SavedFileDecoding.optional(c, .siteRead)
        recordsRead = SavedFileDecoding.optional(c, .recordsRead)
        failedTries = SavedFileDecoding.optional(c, .failedTries)
    }
}

/// The merged Clearance list for one store, in two parts that are never added together.
struct ClearanceLists: Sendable {
    /// Marked down at the user's store, by at least one source that says so for that store.
    var here: [ProductSnapshot] = []
    /// On Home Depot's in-store clearance listing only because the listing spans nearby
    /// stores (`ProductSnapshot.clearanceElsewhere`), with nothing else saying the user's
    /// store has them marked down. Not clearance at the user's store.
    var nearby: [ProductSnapshot] = []
}

/// The Clearance list: what is marked down at the user's store, from every source the app
/// reads, with the user's filters.
@Observable
final class ClearanceStore {
    private struct Saved: Codable {
        var states: [String: ClearanceState] = [:]
        var filters: [String: ClearanceFilter] = [:]

        enum CodingKeys: String, CodingKey {
            case states, filters
        }

        init() {}

        /// One retailer's state or filters that cannot be read is left out on its own. The
        /// only thing that fails the whole file is a file that is not a saved file at all.
        init(from decoder: any Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            states = SavedFileDecoding.dictionary(c, .states)
            filters = SavedFileDecoding.dictionary(c, .filters)
        }
    }

    /// Whether PennyCentral's Clearance Finder page is read at all. Off means the Clearance
    /// list comes from the retailer's own site alone.
    static let recordsSettingKey = "useClearanceFinderRecords"

    var usesRecords: Bool {
        didSet {
            guard usesRecords != oldValue else { return }
            UserDefaults.standard.set(usesRecords, forKey: Self.recordsSettingKey)
            if !usesRecords { clearRecords() }
        }
    }

    let finder = ClearanceFinderService()

    private(set) var states: [Retailer: ClearanceState] = [:]
    private(set) var loading: Set<Retailer> = []
    private(set) var filters: [Retailer: ClearanceFilter] = [:]

    /// What went wrong the last time a source was read, and for which store. Kept for the
    /// session only, and only shown for the store the reading was for.
    private struct Failure {
        var storeNumber: String?
        var message: String
        /// Only part of the source failed: the Finder's on-hand view was read and its
        /// possible-penny view was not. The records' reading time still moved.
        var isPartial = false
    }
    private var siteFailures: [Retailer: Failure] = [:]
    private var recordsFailure: Failure?

    private let fileURL: URL
    /// A filter change waiting to be written (see `setFilter`).
    private var pendingSave: Task<Void, Never>?
    static let maxAge: TimeInterval = 3 * 3600
    /// How long after a try (failed or not) before the next automatic one. Doubled for each
    /// failed reading in a row (see `ClearanceState.retryDelay`).
    static let retryAfter: TimeInterval = 15 * 60
    /// Pages of the retailer's clearance listing read in one refresh.
    static let sitePages = 4
    /// The Finder hands over its first 24 items with the page. The rest only come when a
    /// visitor presses "Show more", which the app leaves to the user in the page itself.
    static let recordsPerView = 24

    /// - Parameter startEmpty: Ignore what the file holds (used for sample data).
    init(fileName: String = "pennyfinder-clearance.json", startEmpty: Bool = false) {
        let directory = URL.applicationSupportDirectory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        fileURL = directory.appending(path: fileName)
        usesRecords = UserDefaults.standard.object(forKey: Self.recordsSettingKey) as? Bool ?? true
        if !startEmpty, let data = try? Data(contentsOf: fileURL) {
            if let saved = try? JSONDecoder().decode(Saved.self, from: data) {
                for (key, state) in saved.states {
                    if let retailer = Retailer(rawValue: key) { states[retailer] = state }
                }
                for (key, filter) in saved.filters {
                    if let retailer = Retailer(rawValue: key) { filters[retailer] = filter }
                }
                // What could be read is in use. But the next save writes only that, so when
                // the file held more (a part this build does not know, a retailer's entry it
                // could not read), the file as it was is kept too, as a copy.
                if Self.holdsMore(data, thanStates: states.count, filters: filters.count) {
                    Self.setAside(fileURL, keepingOriginal: true)
                }
            } else {
                // Not a file this build can make anything of. The next save would write over
                // it, so it is moved aside first, under a name that says what it is.
                Self.setAside(fileURL)
            }
        }
        // A filter change still waiting to be written goes out when the app is put away.
        NotificationCenter.default.addObserver(
            forName: UIApplication.willResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.saveNow() }
        }
    }

    // MARK: Filters

    func filter(for retailer: Retailer) -> ClearanceFilter {
        filters[retailer] ?? ClearanceFilter()
    }

    /// Sets the filters. The search box calls this on every keystroke, so the file (which
    /// also holds every item read) is written once the changes pause, not once per change.
    func setFilter(_ filter: ClearanceFilter, for retailer: Retailer) {
        guard filter != self.filter(for: retailer) else { return }
        filters[retailer] = filter
        pendingSave?.cancel()
        pendingSave = Task { [weak self] in
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled else { return }
            self?.save()
        }
    }

    /// Writes a filter change that is still waiting, for when the app is about to be put away.
    func saveNow() {
        if pendingSave != nil { save() }
    }

    // MARK: Reading

    func isStale(for store: Store, now: Date = .now) -> Bool {
        guard let state = states[store.retailer], StoreIdentity.same(state.storeNumber, store.number) else { return true }
        return state.needsReading(retailer: store.retailer, usesRecords: usesRecords, now: now)
    }

    /// What went wrong the last time the retailer's clearance listing was read for this store.
    /// Nil for any other store, and once a reading of it works.
    func siteError(for retailer: Retailer, storeNumber: String?) -> String? {
        guard let failure = siteFailures[retailer], StoreIdentity.same(failure.storeNumber, storeNumber) else { return nil }
        return failure.message
    }

    /// The same for PennyCentral's records (Home Depot only).
    func recordsError(storeNumber: String?) -> String? {
        guard let failure = recordsFailure, StoreIdentity.same(failure.storeNumber, storeNumber) else { return nil }
        return failure.message
    }

    /// True when that failure was of the Finder's possible-penny view alone: its records of
    /// what the store has on hand were read in the same try, so "couldn't read PennyCentral's
    /// records" would be saying too much.
    func recordsErrorIsPartial(storeNumber: String?) -> Bool {
        guard let failure = recordsFailure, StoreIdentity.same(failure.storeNumber, storeNumber) else { return false }
        return failure.isPartial
    }

    /// Reads the store's clearance from the retailer's site and, for Home Depot, from the
    /// Clearance Finder. Each source fails on its own; one being blocked leaves the other.
    ///
    /// A source that fails keeps the items and the reading time it had: `siteRead` and
    /// `recordsRead` only move when that source is read successfully.
    ///
    /// - Parameters:
    ///   - readSite: Read the retailer's clearance listing. An automatic refresh passes false
    ///     when only PennyCentral's records are due, so a fresh listing is not read again.
    ///   - readRecords: Read PennyCentral's records (Home Depot, when that source is on). False
    ///     keeps the records held. A reading for another store reads both whatever is passed.
    func refresh(store: Store, client: RetailerClient, readSite: Bool = true, readRecords: Bool = true) async {
        await refresh(
            store: store,
            siteDue: readSite,
            recordsDue: readRecords,
            readSite: { try await client.clearance(at: store, maxPages: Self.sitePages) },
            // Each view of the Finder is read once, as the page first arrives. "Show more" is
            // never pressed and no item sheet is opened.
            readRecords: { [finder] listing in
                try await finder.fetch(store: store, listing: listing)
            }
        )
    }

    /// The reading itself, with the two sources handed in, so the rule checks can run every
    /// path of it (a source failing, the second Finder view failing, a human check) without
    /// asking any site for anything.
    /// - Parameters:
    ///   - siteDue: False keeps the listing held (a new store reads it anyway).
    ///   - recordsDue: False keeps the Finder's records held (a new store reads them anyway).
    ///   - readSite: The retailer's own clearance listing for the store.
    ///   - readRecords: One view of PennyCentral's Clearance Finder for the store.
    ///   - pause: How long to wait between the Finder's two views.
    func refresh(
        store: Store,
        siteDue: Bool = true,
        recordsDue: Bool = true,
        readSite: () async throws -> [ProductSnapshot],
        readRecords: (ClearanceFinderService.Listing) async throws -> ClearanceFinderService.Result,
        pause: Duration = .seconds(2)
    ) async {
        let retailer = store.retailer
        guard store.number != nil, !loading.contains(retailer) else { return }
        loading.insert(retailer)
        defer { loading.remove(retailer) }

        var state = states[retailer] ?? ClearanceState()
        let newStore = !StoreIdentity.same(state.storeNumber, store.number)
        if newStore { state = ClearanceState() }
        let siteDue = siteDue || newStore
        let recordsDue = recordsDue || newStore
        state.storeNumber = store.number
        // The notes come from the Finder's reading, so they go when it is read again.
        if recordsDue { state.notes = [] }

        if siteDue {
            siteFailures[retailer] = nil
            do {
                state.siteWasRead(try await readSite())
            } catch is CancellationError {
                return
            } catch {
                siteFailures[retailer] = Failure(storeNumber: store.number, message: error.localizedDescription)
            }
        }

        if retailer == .homeDepot, recordsDue || !usesRecords {
            recordsFailure = nil
            if usesRecords {
                do {
                    // Two ordinary page views: what the store has on hand, and what is flagged
                    // as a possible penny. Each is read as the page first arrives.
                    let onHand = try await readRecords(.inStock)
                    var records = onHand.items
                    if onHand.storeHasData {
                        try await Task.sleep(for: pause)
                        do {
                            let flagged = try await readRecords(.possiblePennies(within: nil))
                            let known = Set(records.flatMap(\.matchKeys))
                            records += flagged.items.filter { item in !item.matchKeys.contains(where: known.contains) }
                        } catch is CancellationError {
                            return
                        } catch {
                            // The second view failed on its own (a human check, a page that did
                            // not load). That is said, not swallowed: the user is shown what
                            // went wrong, and the possible pennies read before stay on show,
                            // each still carrying its own age, instead of vanishing as if the
                            // store had none.
                            let known = Set(records.flatMap(\.matchKeys))
                            let kept = state.records.filter { item in
                                item.possiblePenny == true && !item.matchKeys.contains(where: known.contains)
                            }
                            records += kept
                            recordsFailure = Failure(
                                storeNumber: store.number,
                                message: Self.possiblePennyViewFailed(keptFromBefore: !kept.isEmpty) + " " + error.localizedDescription,
                                isPartial: true
                            )
                        }
                    }
                    state.recordsWereRead(records, total: onHand.total)
                    state.notes += [onHand.note].compactMap { $0 }
                } catch is CancellationError {
                    return
                } catch {
                    recordsFailure = Failure(storeNumber: store.number, message: error.localizedDescription)
                }
            } else {
                state.dropRecords()
            }
        }

        state.tried(failed: siteFailures[retailer] != nil || (retailer == .homeDepot && recordsFailure != nil))
        states[retailer] = state
        save()
    }

    /// What the user is told when the Finder's possible-penny view fails on its own. It only
    /// says possible pennies are from the reading before when some were kept from it.
    static func possiblePennyViewFailed(keptFromBefore: Bool) -> String {
        keptFromBefore
            ? "PennyCentral's on-hand records were read. Its possible-penny view could not be read, so the possible pennies not among them are from the reading before."
            : "PennyCentral's on-hand records were read. Its possible-penny view could not be read, so possible pennies may be missing."
    }

    /// Drops the Finder's records, for when the user turns that source off.
    func clearRecords() {
        guard var state = states[.homeDepot] else { return }
        state.dropRecords()
        states[.homeDepot] = state
        recordsFailure = nil
        save()
    }

    #if DEBUG
    /// Puts sample data in place of what was read (see `DemoData`).
    func applyDemo(_ demo: [Retailer: ClearanceState]) {
        states = demo
        siteFailures = [:]
        recordsFailure = nil
    }

    /// Stands in a failed reading for one store, for the rule checks.
    func applyFailureForCheck(retailer: Retailer, storeNumber: String?, message: String) {
        siteFailures[retailer] = Failure(storeNumber: storeNumber, message: message)
        if retailer == .homeDepot { recordsFailure = Failure(storeNumber: storeNumber, message: message) }
    }

    /// How many times the file has been written, for the rule checks.
    private(set) var writeCount = 0
    #endif

    // MARK: The merged list

    /// Every item marked down at the retailer's store, one entry per product. Items that are
    /// only on Home Depot's listing because a nearby store has them are not in it: see
    /// `nearbyItems(for:storeNumber:listing:)`.
    /// - Parameter listing: The retailer's markdown listing from `AppModel.deals`.
    func items(for retailer: Retailer, storeNumber: String?, listing: [ProductSnapshot]) -> [ProductSnapshot] {
        lists(for: retailer, storeNumber: storeNumber, listing: listing).here
    }

    /// Items on Home Depot's in-store clearance listing that nothing says are marked down at
    /// the user's store: the listing also covers nearby stores. Shown apart, never counted.
    func nearbyItems(for retailer: Retailer, storeNumber: String?, listing: [ProductSnapshot]) -> [ProductSnapshot] {
        lists(for: retailer, storeNumber: storeNumber, listing: listing).nearby
    }

    /// Both parts of the list for the retailer's store.
    func lists(for retailer: Retailer, storeNumber: String?, listing: [ProductSnapshot]) -> ClearanceLists {
        let state = states[retailer].flatMap { StoreIdentity.same($0.storeNumber, storeNumber) ? $0 : nil }
        return Self.merge(siteItems: state?.siteItems ?? [], listing: listing, records: state?.records ?? [])
    }

    /// Merges the three sources into one entry per product.
    ///
    /// An item is listed as marked down at the store when a source says so for that store: the
    /// retailer's clearance listing marks it clearance there, its markdown listing shows a
    /// markdown, or a third party has a record of it for that store. A page read for the store
    /// now outranks a record someone made earlier, so when both name the same product the
    /// page's price and stock stand and the record is kept beside them (see `combine`).
    ///
    /// An item the clearance listing shows without marking it clearance at the store
    /// (`clearanceElsewhere`) is only added to what another source already lists; on its own
    /// it goes to `nearby`.
    ///
    /// One case needed a decision: such a card for an item that PennyCentral has a record of
    /// for this store. It belongs in the store's own list and is counted there, once,
    /// because a source says it is clearance at this store: the record, the same footing
    /// every record-only item is listed on. But the entry stays the record. The card is not a
    /// reading of this store's clearance price (it is on the listing for a nearby store), so
    /// its price does not replace the record's and nothing on the row is worded as the
    /// site's clearance. The card adds only what it does say about this store (see
    /// `noting(card:on:)`): that the site shows none on hand here, which stands against the
    /// record's older count, or that the site lists it here without marking it clearance.
    static func merge(siteItems: [ProductSnapshot], listing: [ProductSnapshot], records: [ProductSnapshot]) -> ClearanceLists {
        var merged: [ProductSnapshot] = []
        var index: [String: Int] = [:]
        var nearby: [ProductSnapshot] = []
        var nearbyKeys: Set<String> = []

        func add(_ item: ProductSnapshot) {
            if let at = item.matchKeys.lazy.compactMap({ index[$0] }).first {
                merged[at] = Self.combine(merged[at], item)
                for key in merged[at].matchKeys { index[key] = at }
            } else {
                merged.append(item)
                for key in item.matchKeys { index[key] = merged.count - 1 }
            }
        }

        for item in siteItems where !item.clearanceElsewhere { add(item) }
        for item in listing where !item.clearanceElsewhere && (item.percentOff != nil || item.clearanceFlag) { add(item) }
        for item in records { add(item) }
        for item in siteItems where item.clearanceElsewhere {
            if let at = item.matchKeys.lazy.compactMap({ index[$0] }).first {
                if merged[at].isThirdPartyRecord {
                    merged[at] = Self.noting(card: item, on: merged[at])
                    for key in merged[at].matchKeys { index[key] = at }
                } else {
                    add(item)
                }
            } else if !item.matchKeys.contains(where: nearbyKeys.contains) {
                nearby.append(item)
                nearbyKeys.formUnion(item.matchKeys)
            }
        }
        return ClearanceLists(here: merged, nearby: nearby)
    }

    /// On a record: Home Depot's site shows none on hand at this store and has the item on
    /// its clearance listing for a nearby one. No age: a note can be kept with a tracked item.
    static let cardShowsNoneHereNote = "Home Depot's site shows none on hand at this store. Its clearance listing has the item for a store nearby."
    /// On a record: the site lists the item at this store without marking it clearance.
    static let cardUnmarkedHereNote = "Home Depot's clearance listing shows the item at this store without marking it as clearance here."

    /// A third party's record of an item that Home Depot's listing shows without marking it
    /// clearance at this store (`clearanceElsewhere`). The record stays the entry, with its
    /// own price, WAS price, stock and age. From the card it takes what identifies the
    /// product, and one note saying what the site shows for this store. The card's price is
    /// not taken: it is not this store's clearance price.
    static func noting(card: ProductSnapshot, on record: ProductSnapshot) -> ProductSnapshot {
        var item = record
        item.sku = item.sku ?? card.sku
        item.itemID = item.itemID ?? card.itemID
        item.upc = item.upc ?? card.upc
        item.model = item.model ?? card.model
        item.brand = item.brand ?? card.brand
        item.category = item.category ?? card.category
        item.imageURL = item.imageURL ?? card.imageURL
        item.url = item.url ?? card.url
        let note = card.inStock == true ? cardUnmarkedHereNote : cardShowsNoneHereNote
        if !item.notes.contains(note) { item.notes.append(note) }
        return item
    }

    /// Keeps `first` (the better source) and fills what it lacks from `second`.
    ///
    /// What identifies the product (numbers, brand, category, picture, link) is filled from
    /// either source. What is evidence about the store is not mixed between a retailer's page
    /// and a third party's record:
    /// - The record's price, WAS price and stock count are never copied into the page reading.
    ///   They are kept in `matchedRecord`, with the record's source and age, so a row or the
    ///   item page can show them as the record's.
    /// - The record's "clearance" mark is not passed on: the page either marks the item or not.
    /// - The record's shelf location is used when the page gave none, because a walk through
    ///   the store needs one, and `matchedRecord.suppliedLocation` says it is the record's.
    /// - The record's "possible penny" flag is passed on, with a note saying whose it is.
    static func combine(_ first: ProductSnapshot, _ second: ProductSnapshot) -> ProductSnapshot {
        // A page read just now beats an older record, whichever was listed first.
        if first.isThirdPartyRecord, !second.isThirdPartyRecord { return combine(second, first) }
        var item = first
        item.sku = item.sku ?? second.sku
        item.itemID = item.itemID ?? second.itemID
        item.upc = item.upc ?? second.upc
        item.model = item.model ?? second.model
        item.brand = item.brand ?? second.brand
        item.category = item.category ?? second.category
        item.imageURL = item.imageURL ?? second.imageURL
        item.url = item.url ?? second.url

        guard second.isThirdPartyRecord, !first.isThirdPartyRecord else {
            // Two readings of the same kind (two pages of the retailer's site, or two records).
            item.wasCents = item.wasCents ?? second.wasCents
            if item.aisle == nil {
                item.aisle = second.aisle
                item.bay = second.bay
            }
            if item.stock == nil, item.stockNote == nil {
                item.stock = second.stock
                item.stockNote = second.stockNote
            }
            item.clearanceFlag = item.clearanceFlag || second.clearanceFlag
            if second.possiblePenny == true { item.possiblePenny = true }
            item.matchedRecord = item.matchedRecord ?? second.matchedRecord
            return item
        }

        // A page reading and a third party's record of the same item.
        var facts = item.matchedRecord ?? ProductSnapshot.RecordFacts(of: second)
        if item.aisle?.nilIfBlank == nil, second.aisle?.nilIfBlank != nil {
            item.aisle = second.aisle
            item.bay = second.bay
            facts.suppliedLocation = true
        }
        item.matchedRecord = facts
        if second.possiblePenny == true, item.possiblePenny != true {
            item.possiblePenny = true
            // No age in the note: a note can be kept with a saved item, and an age goes stale.
            // `matchedRecord` carries the record's age for whoever words it.
            item.notes.append("\(second.sourceLabel) flags this as a possible penny. Their estimate, not a register scan.")
        }
        return item
    }

    /// The categories present, most items first, for the filter menu.
    static func categories(in items: [ProductSnapshot]) -> [String] {
        var counts: [String: Int] = [:]
        for item in items {
            if let category = item.category, !category.isEmpty { counts[category, default: 0] += 1 }
        }
        return counts.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.map(\.key)
    }

    // MARK: Persistence

    /// Where a file that could not be read is kept: "pennyfinder-clearance.json.unreadable".
    static func unreadableURL(for file: URL) -> URL {
        file.appendingPathExtension("unreadable")
    }

    /// Moves an unreadable file aside so that saving does not destroy it. An earlier
    /// unreadable file of the same name is replaced: one copy is kept, the latest.
    /// - Parameter keepingOriginal: Copy, not move, for a file that was read in part.
    private static func setAside(_ file: URL, keepingOriginal: Bool = false) {
        let aside = unreadableURL(for: file)
        try? FileManager.default.removeItem(at: aside)
        if keepingOriginal {
            try? FileManager.default.copyItem(at: file, to: aside)
        } else {
            try? FileManager.default.moveItem(at: file, to: aside)
        }
    }

    /// Whether a saved file holds something at its top level that loading left behind: a
    /// part other than `states` and `filters` (a newer build's layout), or an entry in
    /// either that did not load (a retailer this build does not know, a state that is not a
    /// state). An item or a field dropped from inside a state is not counted: the state it
    /// belongs to is read again from its sources.
    /// - Parameters:
    ///   - states: How many retailers' states were loaded.
    ///   - filters: How many retailers' filters were loaded.
    static func holdsMore(_ data: Data, thanStates states: Int, filters: Int) -> Bool {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return false }
        if object.keys.contains(where: { $0 != "states" && $0 != "filters" }) { return true }
        if let held = object["states"], (held as? [String: Any])?.count != states { return true }
        if let held = object["filters"], (held as? [String: Any])?.count != filters { return true }
        return false
    }

    private func save() {
        pendingSave?.cancel()
        pendingSave = nil
        var saved = Saved()
        saved.states = Dictionary(uniqueKeysWithValues: states.map { ($0.key.rawValue, $0.value) })
        saved.filters = Dictionary(uniqueKeysWithValues: filters.map { ($0.key.rawValue, $0.value) })
        if let data = try? JSONEncoder().encode(saved) {
            try? data.write(to: fileURL, options: .atomic)
        }
        #if DEBUG
        writeCount += 1
        #endif
    }
}
