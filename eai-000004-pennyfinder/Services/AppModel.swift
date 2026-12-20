import CoreGraphics
import CoreLocation
import Foundation
import ImageIO
import Observation

/// The deals the site listed for one store.
struct NearbyProgress: Hashable, Sendable {
    var key: String
    var done: Int
    var total: Int
    var store: String
}

struct DealsState: Codable, Sendable {
    var items: [ProductSnapshot] = []
    var updated: Date?
    var storeNumber: String?
}

/// The last automatic try at one source, kept so a source that keeps failing is asked less
/// and less often instead of on every launch.
struct SourceTry: Codable, Hashable, Sendable {
    var at: Date
    /// Failed tries in a row.
    var failures: Int

    /// How long after a failed try the next automatic one waits: a quarter of an hour,
    /// doubling with each failure in a row, up to the source's own refresh age.
    static func wait(afterFailures failures: Int, maxAge: TimeInterval) -> TimeInterval {
        min(maxAge, 15 * 60 * pow(2, Double(min(max(failures - 1, 0), 10))))
    }

    /// Whether another automatic try is allowed yet. A try dated ahead of the clock (the
    /// clock was set back) holds nothing up.
    func allowsRetry(now: Date = .now, maxAge: TimeInterval) -> Bool {
        guard failures > 0, at <= now else { return true }
        return now.timeIntervalSince(at) >= Self.wait(afterFailures: failures, maxAge: maxAge)
    }
}

/// One element of a saved list or table that is allowed to fail on its own.
private nonisolated struct Tolerant<Value: Decodable>: Decodable {
    var value: Value?

    init(from decoder: any Decoder) throws {
        value = try? Value(from: decoder)
    }
}

/// A saved tracked item, read on its own. When its last page reading cannot be read, the
/// item is kept without it (`droppedReading`) rather than lost with it.
private struct TolerantWatched: Decodable {
    var value: WatchedItem?
    var droppedReading = false

    private struct Bare: Decodable {
        var retailer: Retailer
        var code: String
        var pageID: String?
        var title: String
        var imageURL: URL?
        var added: Date?
        var addedPriceCents: Int?
    }

    init(from decoder: any Decoder) throws {
        if let item = try? WatchedItem(from: decoder) {
            value = item
        } else if let bare = try? Bare(from: decoder) {
            value = WatchedItem(retailer: bare.retailer, code: bare.code, pageID: bare.pageID, title: bare.title,
                                imageURL: bare.imageURL, added: bare.added ?? .now, addedPriceCents: bare.addedPriceCents)
            droppedReading = true
        }
    }
}

/// Everything the app remembers between launches.
///
/// It is read part by part: each key is decoded on its own, and each tracked item, scan,
/// report and reading inside a list is decoded on its own too. A part this build cannot read
/// is left out and named in `lost`; the rest loads. Only a file that is not a JSON object at
/// all fails as a whole. Every key added since the first build is optional, so a file from
/// any earlier build still loads.
private struct SavedState: Codable {
    /// Bumped when the way listings are read changes, so lists saved by an older build are
    /// read again instead of being shown as they were.
    static let currentListingVersion = 2

    var listingVersion: Int?
    var activeRetailer: Retailer = .homeDepot
    var selected: [String: Store] = [:]
    var pinned: [String] = []
    /// The store the user chose for a retailer, kept apart from `selected` so the store the
    /// phone happens to be standing in can be used without replacing the choice.
    var pinnedStores: [String: Store]?
    var storeIdentities: [String: StoreIdentity] = [:]
    var deals: [String: DealsState] = [:]
    var leads: [PennyLead] = []
    var leadsUpdated: Date?
    var leadFilter: LeadFilter?
    var leadsKey: String?
    var leadsTotal: Int?
    var leadCities: [String]?
    var leadChecks: [String: ProductSnapshot] = [:]
    var watchlist: [WatchedItem]?
    var history: [ScanRecord] = []
    /// When a reported penny's page was last tried and could not be read, by `checkKey`.
    var leadTries: [String: Date]?
    /// When a tracked item was last re-checked without being asked, by item ID.
    var trackedTries: [String: Date]?
    /// The last automatic try at the markdown listing ("deals|<retailer>") and the list of
    /// reported pennies ("leads").
    var sourceTries: [String: SourceTry]?
    /// The Home Depot store the reported pennies were last checked at, and the reading of
    /// the list they were checked from.
    var radarStore: String?
    var radarLeadsRead: Date?
    /// The user's choice of another store while standing in one (see `StoreOverride`).
    var storeOverride: StoreOverride?

    /// What could not be read, in the user's words. Not saved.
    var lost: [String] = []

    enum CodingKeys: String, CodingKey {
        case listingVersion, activeRetailer, selected, pinned, pinnedStores, storeIdentities, deals, leads
        case leadsUpdated, leadFilter, leadsKey, leadsTotal, leadCities, leadChecks, watchlist, history
        case leadTries, trackedTries, sourceTries, radarStore, radarLeadsRead, storeOverride
    }

    init() {}

    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        var lost: [String] = []
        /// One value, on its own. Missing is not a loss; unreadable is.
        func part<Value: Decodable>(_ key: CodingKeys, _ name: String?) -> Value? {
            do {
                return try container.decodeIfPresent(Value.self, forKey: key)
            } catch {
                if let name, !lost.contains(name) { lost.append(name) }
                return nil
            }
        }
        /// A list whose elements are each read on their own.
        func list<Value: Decodable>(_ key: CodingKeys, _ name: String) -> [Value]? {
            guard let elements: [Tolerant<Value>] = part(key, name) else { return nil }
            let read = elements.compactMap(\.value)
            if read.count < elements.count { lost.append("\(elements.count - read.count) of \(elements.count) \(name)") }
            return read
        }
        /// A table whose values are each read on their own.
        func table<Value: Decodable>(_ key: CodingKeys, _ name: String) -> [String: Value]? {
            guard let elements: [String: Tolerant<Value>] = part(key, name) else { return nil }
            let read = elements.compactMapValues(\.value)
            if read.count < elements.count { lost.append("\(elements.count - read.count) of \(elements.count) \(name)") }
            return read
        }

        listingVersion = part(.listingVersion, nil)
        activeRetailer = part(.activeRetailer, nil) ?? .homeDepot
        selected = table(.selected, "chosen stores") ?? [:]
        pinned = part(.pinned, "chosen stores") ?? []
        pinnedStores = table(.pinnedStores, "chosen stores")
        storeIdentities = table(.storeIdentities, "store numbers") ?? [:]
        deals = table(.deals, "markdown lists") ?? [:]
        leads = list(.leads, "reported pennies") ?? []
        leadsUpdated = part(.leadsUpdated, nil)
        leadFilter = part(.leadFilter, "filters for reported pennies")
        leadsKey = part(.leadsKey, nil)
        leadsTotal = part(.leadsTotal, nil)
        leadCities = part(.leadCities, nil)
        leadChecks = table(.leadChecks, "store readings for reported pennies") ?? [:]
        // A tracked item whose last page reading this build cannot read keeps everything else:
        // the reading is only the latest look at the store's page, and is read again.
        if let elements: [TolerantWatched] = part(.watchlist, "tracked items") {
            watchlist = elements.compactMap(\.value)
            let unread = elements.count - elements.count { $0.value != nil }
            if unread > 0 { lost.append("\(unread) of \(elements.count) tracked items") }
            let readings = elements.count(where: \.droppedReading)
            if readings > 0 { lost.append("the last store reading of \(readings) tracked \(readings == 1 ? "item" : "items")") }
        }
        history = list(.history, "scans") ?? []
        leadTries = part(.leadTries, nil)
        trackedTries = part(.trackedTries, nil)
        sourceTries = part(.sourceTries, nil)
        radarStore = part(.radarStore, nil)
        radarLeadsRead = part(.radarLeadsRead, nil)
        storeOverride = part(.storeOverride, nil)
        self.lost = lost
    }
}

/// Keeps a saved file the app could not read, so the next save cannot destroy it.
enum SavedFiles {
    static var directory: URL {
        let directory = URL.applicationSupportDirectory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// Where the unreadable copy of a file goes: beside it, as `<name>.unreadable`. The first
    /// one is never overwritten; a later one goes to `<name>.unreadable.latest`.
    static func unreadableURL(for url: URL) -> URL {
        let first = url.appendingPathExtension("unreadable")
        return FileManager.default.fileExists(atPath: first.path) ? first.appendingPathExtension("latest") : first
    }

    /// Puts the file aside under its `.unreadable` name.
    /// - Parameter moving: Move it (nothing in it could be read, so the app starts that file
    ///   afresh) or copy it (part was read, and the app goes on with that part).
    @discardableResult
    static func keepUnreadable(_ url: URL, moving: Bool) -> URL? {
        let manager = FileManager.default
        guard manager.fileExists(atPath: url.path) else { return nil }
        let target = unreadableURL(for: url)
        try? manager.removeItem(at: target)
        do {
            if moving {
                try manager.moveItem(at: url, to: target)
            } else {
                try manager.copyItem(at: url, to: target)
            }
            return target
        } catch {
            return nil
        }
    }

    /// The file as a JSON object, nil when there is no file, and an error when it is there
    /// but is not one.
    static func object(at url: URL) throws -> [String: Any]? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let data = try Data(contentsOf: url)
        guard let object = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return object
    }
}

struct RadarProgress: Equatable {
    var done: Int
    var total: Int
    var current: String
}

/// The user's choice of another store, made while the phone was standing in one.
///
/// Walking into a store puts that store in play without being asked. This records that the
/// user then asked for a different one, so the next location fix leaves the choice alone.
/// It belongs to one visit: it ends when the phone arrives at another store, when the user
/// picks the store they are in again, or after `maxAge`, so coming back another day finds
/// the store picked automatically as before.
struct StoreOverride: Codable, Hashable, Sendable {
    /// The store the phone was in when the choice was made (`Store.id`).
    var atStoreID: String
    var chosen: Date

    static let maxAge: TimeInterval = 4 * 3600

    /// A choice dated ahead of the clock (the clock was set back) does not hold.
    func holds(now: Date = .now) -> Bool {
        chosen <= now.addingTimeInterval(60) && now.timeIntervalSince(chosen) < Self.maxAge
    }
}

/// App-wide state: where the user is, which store is in play, and what has been found there.
@Observable
final class AppModel {
    let location = LocationService()
    let pennyList = PennyListService()
    /// The user's own records: price history, shelf tags and register outcomes. Replaced by a
    /// separate, empty one while sample data is showing, so nothing sample is ever written to
    /// the user's file.
    private(set) var tracker: ClearanceTracker
    /// What is on clearance at the store in play, from every source, with its filters.
    private(set) var clearance: ClearanceStore
    /// Which sites have shown a human check and are not being read.
    let gate = SiteGate.shared
    /// What a refresh is doing, step by step and item by item, for the progress card.
    let activity = RefreshActivity()
    /// The shopping assistant, and the list it last made.
    let assistant = ShoppingAssistant()
    /// Shelf places read at the user's stores, kept after the reading is replaced. Sample
    /// data has its own, in memory only.
    private let userShelves: ShelfMemory
    private let sampleShelves = ShelfMemory(fileName: nil)
    var shelves: ShelfMemory { isDemo ? sampleShelves : userShelves }
    /// When the assistant last loaded a page of the store's site, so its pages keep the
    /// pause the app keeps between its own.
    var lastAssistantPage: Date?
    private let clients: [Retailer: RetailerClient]

    // Stores
    private(set) var nearby: [Retailer: [Store]] = [:]
    private(set) var selected: [Retailer: Store] = [:]
    /// The store the phone is physically at, if any.
    private(set) var atStore: Store?
    /// The store the user chose by hand for a retailer. Location does not replace it. While
    /// the phone is at another store of that retailer, that store is used (`selected`), and
    /// the chosen one comes back when the phone leaves.
    private(set) var pinnedStores: [Retailer: Store] = [:]
    /// The user chose another store while standing in one (`choose`). While it holds,
    /// location does not put the store the phone is in back in place of that choice.
    private(set) var storeOverride: StoreOverride?
    /// The store the phone was last seen leaving, and when, so a fix that strays outside a
    /// store for a moment is not taken for walking out and back in.
    private var leftStore: (id: String, at: Date)?
    var activeRetailer: Retailer = .homeDepot {
        didSet {
            guard oldValue != activeRetailer else { return }
            save()
            // The store in play changed with it.
            if started, !isLoading { Task { await autoRefresh() } }
        }
    }
    private(set) var storeStatus: String?
    private(set) var storeError: String?
    /// Store numbers and page paths already matched, keyed by store ID.
    private var storeIdentities: [String: StoreIdentity] = [:]
    /// Where the phone was when Apple Maps was last asked for stores.
    private var lastStoreSearch: CLLocation?

    // Deals and reported pennies
    private(set) var deals: [Retailer: DealsState] = [:]
    private(set) var dealsLoading: Set<Retailer> = []
    private var dealsFailure: [Retailer: String] = [:]
    private(set) var leads: [PennyLead] = []
    private(set) var leadsUpdated: Date?
    private(set) var leadsLoading = false
    private var leadsFailure: String?
    /// The penny-list filters in force (the same ones the list's own page offers).
    private(set) var leadFilter = LeadFilter()
    /// How many entries match the filters on the site; `leads` holds the first pages of them.
    private(set) var leadsTotal: Int?
    /// Cities with reports in the state the filters point at.
    private(set) var leadCities: [String] = []
    /// The filters and place `leads` was read for.
    private var leadsKey: String?
    private var leadsReloadWanted = false
    /// What the user's store shows for a reported penny, keyed by `checkKey`.
    private(set) var leadChecks: [String: ProductSnapshot] = [:]
    /// When a reported penny's page could not be read, keyed by `checkKey`.
    private var leadTries: [String: Date] = [:]
    /// Items the user is tracking; re-checked at their store when stale.
    private(set) var watchlist: [WatchedItem] = []
    /// When each tracked item was last re-checked without being asked.
    private var trackedTries: [String: Date] = [:]
    private var sourceTries: [String: SourceTry] = [:]
    /// What other nearby stores showed, keyed by item (`nearbyKey`). Not kept between launches.
    private(set) var nearbyChecks: [String: [StoreCheck]] = [:]
    /// The item being checked at nearby stores, and how far along it is.
    private(set) var nearbyProgress: NearbyProgress?
    private var watchTask: Task<Void, Never>?
    /// The item-by-item end of the user's own Refresh (`refreshEverything`).
    private var refreshTail: Task<Void, Never>?
    private(set) var radar: RadarProgress?
    private var radarTask: Task<Void, Never>?
    /// How many lookups the running radar may still make.
    private var radarBudget = 0
    /// The Home Depot store the reported pennies were last checked at, and the reading of
    /// the list (`leadsUpdated`) they were checked from.
    private var radarStore: String?
    private var radarLeadsRead: Date?

    // Scans
    private(set) var history: [ScanRecord] = []
    private(set) var lookingUp: String?
    private(set) var latest: ScanRecord?
    /// The shelf tag the camera read last, and whether a photo is being read now.
    private(set) var latestTag: TagReading?
    private(set) var readingTag = false

    private var started = false
    /// Showing the built-in sample data: nothing is read from any site and nothing is saved
    /// to the user's files. Turned on by the Stores tab's "Show sample data" switch, or in
    /// debug builds by launching with `PF_DEMO=1`.
    private(set) var isDemo = false {
        didSet { gate.readingPaused = isDemo }
    }
    /// True while `tracker` and `clearance` are the sample ones, on their own files.
    private var usingSampleFiles = false
    private var locating = false
    private var isLoading = false
    /// Goes up whenever everything on show is replaced (sample data on or off), so work that
    /// was under way for the old state does not write into the new one.
    private(set) var epoch = 0

    // The automatic refresh (see "Automatic refresh" below).
    private var refreshRunning = false
    private var refreshAgain = false
    private var refreshAgainAsked = false
    private var lastRefresh: Date?
    private var lastRefreshStore: String?

    /// Something the user should be told once: a saved file that could not be read.
    private(set) var storageNotice: String?

    static let sampleDataKey = "showSampleData"

    /// Put before every file name. Empty in the app; the scripted checks in debug builds
    /// give each model a folder of its own, so they never touch the user's files.
    private let filePrefix: String

    init() {
        #if DEBUG
        filePrefix = Self.checkFilePrefix
        #else
        filePrefix = ""
        #endif
        userShelves = ShelfMemory(fileName: filePrefix + Self.shelvesFile)
        clients = Dictionary(uniqueKeysWithValues: Retailer.allCases.map { ($0, RetailerClient(retailer: $0)) })
        if Self.sampleDataWanted {
            // Sample data lives in its own files and never touches the user's.
            tracker = ClearanceTracker(fileName: filePrefix + Self.sampleTrackerFile, startEmpty: true)
            clearance = ClearanceStore(fileName: filePrefix + Self.sampleClearanceFile, startEmpty: true)
            usingSampleFiles = true
            isDemo = true
            SiteGate.shared.readingPaused = true
            return
        }
        SiteGate.shared.readingPaused = false
        let (tracker, clearance, problems) = Self.openUserStores(prefix: filePrefix)
        self.tracker = tracker
        self.clearance = clearance
        let lost = load()
        noteUnreadable(lost + problems)
        // A file read in part is written back at once with what was read (the file as it was
        // is kept beside it), so the same unreadable part is not reported at the next launch.
        if !lost.isEmpty, FileManager.default.fileExists(atPath: fileURL.path) { save() }
        keepStoreMaps()
    }

    /// Has each store's own map of its aisles kept when a product page offers it and the app
    /// has none for that store (`RetailerClient.readStoreMap`, `ShelfMemory`).
    private func keepStoreMaps() {
        for retailer in Retailer.allCases {
            let client = client(for: retailer)
            client.wantsStoreMap = { [weak self] number in
                guard let self, !self.isDemo else { return false }
                return self.shelves.wantsMap(retailer: retailer, store: number)
            }
            client.onStoreMap = { [weak self] map in
                guard let self, !self.isDemo else { return }
                self.shelves.keep(map, retailer: retailer)
            }
        }
    }

    func client(for retailer: Retailer) -> RetailerClient {
        clients[retailer]!
    }

    // MARK: Start-up

    func start() {
        guard !started, !isDemo else { return }
        started = true
        #if DEBUG
        // Debug builds can open on one retailer (`PF_RETAILER=lowes`) for command-line checks.
        if let name = ProcessInfo.processInfo.environment["PF_RETAILER"] {
            activeRetailer = name == "lowes" ? .lowes : .homeDepot
        }
        // `PF_FILTER=<window>|<sort>|<area>` sets the penny-list filters, e.g. `7d|newest|myCity`.
        if let fields = ProcessInfo.processInfo.environment["PF_FILTER"]?.split(separator: "|").map(String.init),
           fields.count == 3 {
            var filter = LeadFilter()
            filter.window = LeadFilter.Window(rawValue: fields[0]) ?? filter.window
            filter.sort = LeadFilter.Sort(rawValue: fields[1]) ?? filter.sort
            filter.area = LeadFilter.Area(rawValue: fields[2]) ?? filter.area
            leadFilter = filter
        }
        #endif
        parkTabs()
        location.onMove = { [weak self] location in
            Task { await self?.locationMoved(to: location) }
        }
        // (A model made for a scripted check keeps its files in its own folder and is given
        // its fixes by the check.)
        if filePrefix.isEmpty { location.start() }
        // One pass at launch, with the store the app already has or with none. A location fix
        // that arrives later re-picks the store, and only a changed store starts another.
        Task { await autoRefresh() }
        // A fix the phone already has (the app was started again after sample data was turned
        // off) is not reported again until the phone moves.
        if let fix = location.location { Task { await locationMoved(to: fix) } }
    }

    /// Called when the app returns to the foreground.
    func resume() {
        parkTabs()
        guard started, !isDemo else { return }
        location.refresh()
        Task { await autoRefresh() }
    }

    private func parkTabs() {
        for client in clients.values { client.session.park() }
        WebSession.pennyCentral.park()
    }

    // MARK: Stores

    var activeStore: Store? { selected[activeRetailer] }

    func distance(to store: Store) -> CLLocationDistance? {
        (location.location ?? searchedPlace?.location).map { store.location.distance(from: $0) }
    }

    /// The place the user last searched for stores around, when they typed one.
    private(set) var searchedPlace: (name: String, location: CLLocation)?

    /// Apple Maps is asked for stores again once the phone is about this far from where it
    /// was last asked. Short of that, the store is re-picked from the lists already held.
    static let storeSearchDistance: CLLocationDistance = 500
    /// A store that is not the one in use must be this much nearer before it takes over, so
    /// a phone halfway between two stores does not flip between them.
    static let storeSwitchMargin: CLLocationDistance = 200
    /// A phone seen outside a store and back inside it within this long never left: a fix
    /// that strays into the car park is not a new arrival, so nothing is picked again.
    static let storeReentryGrace: TimeInterval = 5 * 60

    /// Finds stores around a place the user typed (ZIP code, city or address), for people who keep
    /// location access off or want a store somewhere else. The nearest of each retailer is chosen
    /// and stays chosen until the user picks another.
    func findStores(matching text: String) async {
        let query = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, !locating, !isDemo else { return }
        let epoch = epoch
        locating = true
        defer { locating = false }
        storeStatus = "Looking up \(query)…"
        storeError = nil
        do {
            let place = try await StoreLocator.place(matching: query)
            guard epoch == self.epoch else { return }
            storeStatus = "Finding stores near \(place.name)…"
            var found = false
            for retailer in Retailer.allCases {
                let stores = ((try? await StoreLocator.stores(for: retailer, near: place.location)) ?? []).map(withKnownNumber)
                guard epoch == self.epoch else { return }
                guard let nearest = stores.first else { continue }
                found = true
                nearby[retailer] = stores
                selected[retailer] = nearest
                pinnedStores[retailer] = nearest
            }
            guard found else {
                storeStatus = nil
                storeError = "No Home Depot or Lowe's stores found near \(place.name)."
                return
            }
            searchedPlace = place
            // Searched from inside a store: the stores found are the user's choice, and the
            // next fix must not put the store the phone is in back in their place.
            if let here = atStore { storeOverride = StoreOverride(atStoreID: here.id, chosen: .now) }
            atStore = nil
            await resolveNumbers()
            storeStatus = nil
            save()
            await autoRefresh()
        } catch {
            storeStatus = nil
            storeError = error.localizedDescription
        }
    }

    /// The user asked to be located again: Apple Maps is asked for the stores around the fix.
    func updateStores(near fix: CLLocation) async {
        await searchStores(near: fix)
    }

    /// A new location fix. By itself it reads no page of any site: it re-picks the store,
    /// and only a store that changed leads to a refresh.
    func locationMoved(to fix: CLLocation) async {
        guard !isDemo else { return }
        let haveLists = Retailer.allCases.contains { !(nearby[$0] ?? []).isEmpty }
        if haveLists, let last = lastStoreSearch, last.distance(from: fix) < Self.storeSearchDistance {
            let before = storeKey
            repick(near: fix)
            guard storeKey != before else { return }
            await resolveNumbers()
            storeStatus = nil
            save()
            await autoRefresh()
        } else {
            await searchStores(near: fix)
        }
    }

    private func searchStores(near fix: CLLocation) async {
        guard !locating, !isDemo else { return }
        let epoch = epoch
        locating = true
        defer { locating = false }
        storeStatus = "Finding stores near you…"
        storeError = nil
        let before = storeKey

        var found: [Retailer: [Store]] = [:]
        var failures: [String] = []
        for retailer in Retailer.allCases {
            do {
                found[retailer] = try await StoreLocator.stores(for: retailer, near: fix).map(withKnownNumber)
            } catch {
                failures.append("\(retailer.shortName): \(error.localizedDescription)")
            }
        }
        guard epoch == self.epoch else { return }
        for (retailer, stores) in found { nearby[retailer] = stores }
        if !failures.isEmpty, found.values.allSatisfy(\.isEmpty) {
            storeError = "Couldn't search for stores. \(failures.joined(separator: " "))"
        } else {
            lastStoreSearch = fix
        }

        repick(near: fix)
        await resolveNumbers()
        storeStatus = nil
        save()
        // Only a store that changed is a reason to read anything.
        if storeKey != before { await autoRefresh() }
    }

    /// Chooses the store for each retailer from the lists held, for a phone at `fix`.
    ///
    /// Walking into a store (within `StoreLocator.atStoreRadius`) puts that store and its
    /// retailer in play, whatever was chosen. That happens on arrival, not on every fix:
    /// while the phone stays there the user may switch retailer, and may choose another
    /// store (`choose`, after the Stores tab asks), and neither is undone by the next fix.
    /// Otherwise a retailer keeps the store the user chose by hand, or else takes the
    /// nearest, switching only when another is clearly nearer.
    private func repick(near fix: CLLocation, now: Date = .now) {
        func meters(_ store: Store) -> CLLocationDistance { store.location.distance(from: fix) }
        let everything = Retailer.allCases.flatMap { nearby[$0] ?? [] }
        if let closest = everything.min(by: { meters($0) < meters($1) }), meters(closest) <= StoreLocator.atStoreRadius {
            // Two stores can share a parking lot: stay with the one already taken as "here"
            // until the other is clearly nearer.
            if let current = atStore, current.id != closest.id, everything.contains(where: { $0.id == current.id }),
               meters(current) <= StoreLocator.atStoreRadius, meters(current) - meters(closest) < Self.storeSwitchMargin / 2 {
                // Keep `current`.
            } else {
                // Back inside the store just left is the same visit, not a new arrival.
                let cameBack = leftStore.map { $0.id == closest.id && now.timeIntervalSince($0.at) < Self.storeReentryGrace } ?? false
                let arriving = atStore?.id != closest.id && !cameBack
                leftStore = nil
                atStore = closest
                // A choice made in one store says nothing about another, and does not last
                // past the visit it was made on.
                if let override = storeOverride, override.atStoreID != closest.id || !override.holds(now: now) {
                    storeOverride = nil
                }
                if storeOverride == nil {
                    selected[closest.retailer] = closest
                    if arriving { activeRetailer = closest.retailer }
                }
            }
        } else {
            if let here = atStore { leftStore = (here.id, now) }
            atStore = nil
        }
        // While the user's own choice stands in for the store the phone is in, that
        // retailer is picked like any other: the chosen store, or else the nearest.
        for retailer in Retailer.allCases where retailer != atStore?.retailer || storeOverride != nil {
            if let pinned = pinnedStores[retailer] {
                // The user's own choice comes back once the phone has left another store.
                if selected[retailer]?.id != pinned.id { selected[retailer] = withKnownNumber(pinned) }
                continue
            }
            guard let nearest = (nearby[retailer] ?? []).min(by: { meters($0) < meters($1) }) else { continue }
            if let current = selected[retailer], current.id != nearest.id,
               (nearby[retailer] ?? []).contains(where: { $0.id == current.id }),
               meters(current) - meters(nearest) < Self.storeSwitchMargin {
                continue
            }
            if selected[retailer]?.id != nearest.id { selected[retailer] = nearest }
        }
    }

    private func withKnownNumber(_ store: Store) -> Store {
        var store = store
        if store.number == nil, let known = storeIdentities[store.id] {
            store.number = known.number
            store.pagePath = known.pagePath ?? store.pagePath
        }
        return store
    }

    /// Matches each selected store to the retailer's store number (needed to price for that
    /// store). A retailer whose site is stopped for a human check is left for later.
    private func resolveNumbers() async {
        let epoch = epoch
        for retailer in [activeRetailer] + Retailer.allCases.filter({ $0 != activeRetailer }) {
            guard var store = selected[retailer], store.number == nil else { continue }
            guard !gate.isBlocked(Site(retailer)) else { continue }
            storeStatus = "Matching \(store.title) to its store number…"
            do {
                let identity = try await client(for: retailer).resolveStore(for: store)
                guard epoch == self.epoch, selected[retailer]?.id == store.id else { continue }
                store.number = identity.number
                store.pagePath = identity.pagePath ?? store.pagePath
                storeIdentities[store.id] = identity
                selected[retailer] = store
                if atStore?.id == store.id { atStore = store }
                if pinnedStores[retailer]?.id == store.id { pinnedStores[retailer] = store }
                nearby[retailer] = nearby[retailer]?.map { $0.id == store.id ? store : $0 }
            } catch let error as ScrapeError where error.isBlocked {
                // The site's flag carries the message.
            } catch {
                storeError = error.localizedDescription
            }
        }
    }

    /// The store the phone is in, when choosing `store` would go against it and the user
    /// has not already said, on this visit, that they want another store. The Stores tab
    /// asks before such a choice ("You're at … Switch anyway?"). Nil when there is nothing
    /// to ask: the phone is in no store, `store` is that store, or the user already chose
    /// away from it.
    func storeToConfirmLeaving(for store: Store) -> Store? {
        guard let here = atStore, here.id != store.id, storeOverride == nil else { return nil }
        return here
    }

    /// True while the user's own choice is in use although the phone is in another store.
    var isOverridingAtStore: Bool {
        guard let override = storeOverride, let here = atStore else { return false }
        return override.atStoreID == here.id
    }

    /// Puts the store the phone is in back in play, after the user chose another.
    func useStoreImIn() {
        guard let here = atStore else { return }
        storeOverride = nil
        selected[here.retailer] = here
        activeRetailer = here.retailer
        save()
        Task {
            await resolveNumbers()
            storeStatus = nil
            save()
            await autoRefresh()
        }
    }

    /// The user picked a store by hand. Picked while the phone is in another store, the
    /// choice stands until the phone leaves that store (see `StoreOverride`); picking the
    /// store the phone is in ends that.
    func choose(_ store: Store) {
        let chosen = withKnownNumber(store)
        if let here = atStore {
            storeOverride = here.id == chosen.id ? nil : StoreOverride(atStoreID: here.id, chosen: .now)
        }
        pinnedStores[store.retailer] = chosen
        selected[store.retailer] = chosen
        activeRetailer = store.retailer
        save()
        Task {
            await resolveNumbers()
            storeStatus = nil
            save()
            await autoRefresh()
        }
    }

    #if DEBUG
    /// Puts a store in play for the developer self-test, which drives the browser itself:
    /// nothing is refreshed and nothing is saved.
    func selfTestSelect(_ store: Store) {
        selected[store.retailer] = store
        activeRetailer = store.retailer
    }
    #endif

    /// Hands store choice for a retailer back to location.
    func unpin(_ retailer: Retailer) {
        pinnedStores[retailer] = nil
        if let here = atStore, here.retailer == retailer {
            // Location's pick for a retailer whose store the phone is in is that store.
            storeOverride = nil
            selected[retailer] = here
        } else {
            let fix = location.location ?? searchedPlace?.location
            let nearest = fix.flatMap { fix in
                (nearby[retailer] ?? []).min { $0.location.distance(from: fix) < $1.location.distance(from: fix) }
            } ?? nearby[retailer]?.first
            if let nearest { selected[retailer] = nearest }
        }
        save()
        Task {
            await resolveNumbers()
            storeStatus = nil
            save()
            await autoRefresh()
        }
    }

    func isPinned(_ retailer: Retailer) -> Bool { pinnedStores[retailer] != nil }

    // MARK: Human checks

    /// What went wrong reading a retailer's markdown listing. While the retailer's site is
    /// stopped for a human check this is the one message that says so, unless the Clearance
    /// list's own row for the site already carries it.
    var dealsError: [Retailer: String] {
        guard !isDemo else { return [:] }
        var errors = dealsFailure
        for retailer in Retailer.allCases where gate.isBlocked(Site(retailer)) {
            let message = gate.message(for: Site(retailer))
            let alreadyShown = clearance.siteError(for: retailer, storeNumber: selected[retailer]?.number) == message
            errors[retailer] = alreadyShown ? nil : message
        }
        return errors
    }

    /// What went wrong reading the reported pennies. A human check on PennyCentral comes
    /// first, then one on Home Depot (the reports are checked against its pages).
    var leadsError: String? {
        guard !isDemo else { return nil }
        if gate.isBlocked(.pennyCentral) { return gate.message(for: .pennyCentral) }
        if gate.isBlocked(.homeDepot) { return gate.message(for: .homeDepot) }
        return leadsFailure
    }

    /// The user closed a site's Browser sheet. If the site was stopped for a human check,
    /// that is the user saying it is cleared: the flag goes and one refresh is allowed.
    func browserClosed(_ site: Site) {
        guard gate.isBlocked(site) else { return }
        gate.clear(site)
        guard started, !isDemo else { return }
        Task { await autoRefresh(userAsked: true) }
    }

    /// Clears every cookie and all stored data the three sites keep in the app's web views,
    /// including a sign-in the user made there. Human-check flags are left as they are:
    /// clearing data is not a way past a check.
    func clearSiteData() async {
        await WebSession.clearSiteData()
        for client in clients.values { client.forgetSiteState() }
        WebSession.pennyCentral.blank()
    }

    // MARK: Automatic refresh
    //
    // What the app loads without a tap, and how much. One page is on the go at a time,
    // across all three sites (`SerialWork.shared`), and the steps below run one after another
    // with a pause between pages.
    //
    // WHEN A PASS RUNS. `autoRefresh` runs one pass: at launch, when the app comes back to the
    // foreground, when the store in play changes (location, a pick in Stores, the retailer
    // switch in Deals) and when the user closes a Browser sheet for a stopped site. It is
    // single-flight, and it does nothing if the last pass was under 10 minutes ago, unless
    // the store changed or the user asked. A location fix alone never starts one: it only
    // re-picks the store (Apple Maps is asked again after about 500 m).
    //
    // WHAT A PASS MAY LOAD, worst case, everything stale, nothing blocked:
    //
    //   pennycentral.com   6  the list of reported pennies (6 pages of about 50; every 6 h,
    //                         or when a "near me" filter follows a changed store)
    //                    + 2  the Clearance Finder for the store: on hand, possible pennies
    //                         (every 3 h; each read once as it arrives, nothing pressed)
    //                    = 8
    //   homedepot.com      2  store setup: the state's store directory (first time a store is
    //                         matched), the store's page (when the tab is on another store)
    //                    + 2  the markdown listing (every 3 h)
    //                    + 5  the in-store clearance listing: 4 pages, 1 re-read of a page
    //                         that had not finished loading (every 3 h)
    //                    +12  tracked items: 6 at most, each at most once every 4 h, each
    //                         its page and at most one search result followed
    //                    +12  reported pennies checked at the store: 6 at most, same two-load
    //                         limit, and only when the list was just re-read or the Home
    //                         Depot store changed
    //                    = 33 (typically 1 + 2 + 4 + 6 + 6 = 19)
    //   lowes.com          8  store setup: the state's directory, up to 6 candidate store
    //                         pages when a city has several stores (first time only), the
    //                         store's page
    //                    + 3  the markdown listing
    //                    + 5  The Back Aisle, as above
    //                    +12  tracked items, as above
    //                    = 28 (typically 1 + 3 + 4 + 6 = 14), and nothing on pennycentral.com
    //   Only the retailer in play is read. The other retailer's site gets store setup only,
    //   and only the first time its store is matched (`resolveNumbers`): homedepot.com 1 (the
    //   directory), lowes.com up to 7 (the directory and up to 6 candidate store pages). So a
    //   first launch with Home Depot in play can also load up to 7 lowes.com pages, and one
    //   with Lowe's in play 1 homedepot.com page; a later launch loads none on the other site.
    //   A record the user opens from the Clearance list loads its own Finder page once
    //   (`recordDetail`), but that is the user's tap, not part of a pass.
    //
    // ONE LAUNCH: one pass, so at most the figures above.
    //
    // ONE HOUR WITH NO TAPS:
    //   App left open, phone in one place: the launch pass and nothing more. There is no timer.
    //   App put away and brought back, same store: a pass at most every 10 minutes, so 6 in
    //   the hour, and each reads only what has come due. The lists come due every 3 or 6
    //   hours, and a source that fails is retried after 15, 30, 60 minutes and so on, so at
    //   most 3 tries in the hour; a retry of the Clearance list reads only the source that is
    //   due (`clearanceDueSources`), not the one that was read. That leaves tracked items as the only thing a later pass
    //   normally loads: 6 items a pass, so 36 items (72 loads at the two-load limit) if 36
    //   or more are tracked and due. Worst case for the hour, one store:
    //     homedepot.com  2 + 3x2 + 3x5 + 72 + 12 = 107 (typically 19 at launch, then 6 a pass
    //                    while tracked items are still due)
    //     pennycentral.com  3x6 + 3x2 = 24 (typically 8)
    //     lowes.com  8 + 3x3 + 3x5 + 72 = 104 (typically 14, then 6 a pass)
    //   Each time the store in play changes (walking into another store) one more pass may
    //   run for the new store; tracked items keep their once-in-4-hours limit across stores.
    //
    // A HUMAN CHECK on a site stops every step for that site until the user taps Refresh or
    // closes that site's Browser sheet (`SiteGate`). `WebSession.load` refuses the load, so
    // the most a stopped site can see is the one page that showed the check.

    static let autoRefreshInterval: TimeInterval = 10 * 60
    private static let dealsMaxAge: TimeInterval = 3 * 3600
    private static let leadsMaxAge: TimeInterval = 6 * 3600
    /// A reading of an item older than this is due to be read again.
    private static let checkMaxAge: TimeInterval = 12 * 3600
    /// A tracked item is re-checked without being asked at most this often, whatever store
    /// the phone moves to in between.
    static let trackedRetryAge: TimeInterval = 4 * 3600
    /// The most reported pennies checked at the store in one run, and the most tracked items
    /// re-checked in one pass.
    static let radarRunLimit = 6
    static let trackedRunLimit = 6

    /// The store in play, as the refresh sees it.
    private var storeKey: String {
        "\(activeRetailer.rawValue)|\(activeStore?.number ?? activeStore?.id ?? "-")"
    }

    /// Refreshes whatever is stale for the store in play. Safe to call often: a call while
    /// a pass is running, or within ten minutes of the last one with the same store, does
    /// nothing.
    /// - Parameter userAsked: The user did something that asks for fresh data now.
    func autoRefresh(userAsked: Bool = false) async {
        guard !isDemo else { return }
        if refreshRunning {
            // A pass for another store, or one the user asked for, follows this one.
            if userAsked { refreshAgainAsked = true }
            if userAsked || storeKey != lastRefreshStore { refreshAgain = true }
            return
        }
        var asked = userAsked
        refreshRunning = true
        defer { refreshRunning = false }
        repeat {
            asked = asked || refreshAgainAsked
            refreshAgain = false
            refreshAgainAsked = false
            let key = storeKey
            let recent = lastRefresh.map { Date.now.timeIntervalSince($0) < Self.autoRefreshInterval && $0 <= .now } ?? false
            if !asked, key == lastRefreshStore, recent { break }
            lastRefresh = .now
            lastRefreshStore = key
            asked = false
            await runPass(epoch: epoch)
        } while refreshAgain
    }

    /// One pass, one step after another. Each step is skipped when its source is not due, was
    /// tried too recently, or belongs to a site stopped for a human check.
    private func runPass(epoch: Int) async {
        #if DEBUG
        passCount += 1
        #endif
        let retailer = activeRetailer
        let key = storeKey
        func current() -> Bool { epoch == self.epoch && key == storeKey && !Task.isCancelled }
        var loaded = false
        /// The pause between two steps that each load pages.
        func breathe() async {
            if loaded { try? await Pace.wait(Pace.betweenAutomaticLookups) }
            loaded = true
        }

        // What this pass expects to read, for the progress card. A pass with nothing due
        // shows nothing; a user's own Refresh on show is left to report for itself.
        let leadsDue = retailer == .homeDepot && leadsAreDue && !gate.isBlocked(.pennyCentral)
        var plan: [RefreshActivity.StepKind] = leadsDue ? [.leads] : []
        if let store = activeStore, let number = store.number {
            let open = !gate.isBlocked(Site(retailer))
            if open, dealsAreDue(for: retailer, storeNumber: number) { plan.append(.deals) }
            if clearanceIsDue(for: store) { plan.append(.clearance) }
            if open, !dueTracked(at: store).isEmpty { plan.append(.tracked) }
            if retailer == .homeDepot, open, leadsDue || !leads.isEmpty,
               leadsDue || radarLeadsRead != leadsUpdated || !StoreIdentity.same(radarStore, number) {
                plan.append(.radar)
            }
        }
        let token = plan.isEmpty || activity.isRunning ? nil : activity.begin(store: activeStore, retailer: retailer, userAsked: false, plan: plan)
        defer { if let token { activity.end(token) } }
        /// Reports to the card only while this pass is the run on show.
        func report(_ change: () -> Void) { if token != nil { change() } }

        // The reported pennies need no store with the default "everywhere" filter, so a first
        // run without location still fills the Deals tab.
        if leadsDue {
            await breathe()
            report { activity.start(.leads) }
            await readLeads(automatic: true)
            report { activity.finish(.leads, note: leadsNote, failed: leadsError != nil) }
        }
        guard current(), let store = activeStore, let number = store.number else { return }
        let site = Site(retailer)

        if !gate.isBlocked(site), dealsAreDue(for: retailer, storeNumber: number) {
            await breathe()
            report { activity.start(.deals) }
            await readDeals(for: retailer, automatic: true)
            report { activity.finish(.deals, note: dealsNote(for: retailer), failed: dealsError[retailer] != nil) }
        }
        guard current() else { return }
        let clearanceDue = clearanceDueSources(for: store)
        if clearanceDue.site || clearanceDue.records {
            await breathe()
            report { activity.start(.clearance) }
            await readClearance(for: retailer, site: clearanceDue.site, records: clearanceDue.records)
            report { activity.finish(.clearance, note: clearanceNote(for: retailer), failed: clearanceFailed(for: retailer)) }
        }
        guard current() else { return }
        if !gate.isBlocked(site), !dueTracked(at: store).isEmpty {
            await breathe()
            await recheckTracked(at: store)
        }
        guard current() else { return }
        // Reported pennies are checked at the store only when the list has been re-read since
        // they were last checked, or the Home Depot store is not the one they were last
        // checked at. Otherwise the "Check more" button is the way.
        if retailer == .homeDepot, !gate.isBlocked(.homeDepot), !leads.isEmpty,
           radarLeadsRead != leadsUpdated || !StoreIdentity.same(radarStore, number) {
            await breathe()
            startRadar(limit: Self.radarRunLimit)
            await radarTask?.value
        }
    }

    // MARK: What a step found, for the progress card

    private var leadsNote: String {
        if let error = leadsError { return error }
        return "\(leads.count) reported \(leads.count == 1 ? "penny" : "pennies")"
    }

    private func dealsNote(for retailer: Retailer) -> String {
        if let error = dealsError[retailer] { return error }
        let count = deals[retailer]?.items.count ?? 0
        return "\(count) item\(count == 1 ? "" : "s")"
    }

    private func clearanceFailed(for retailer: Retailer) -> Bool {
        let number = selected[retailer]?.number
        return clearance.siteError(for: retailer, storeNumber: number) != nil
            || (retailer == .homeDepot && clearance.recordsError(storeNumber: number) != nil)
    }

    private func clearanceNote(for retailer: Retailer) -> String {
        let number = selected[retailer]?.number
        let count = clearanceItems(for: retailer).count
        var parts = ["\(count) item\(count == 1 ? "" : "s")"]
        if retailer == .homeDepot, clearance.usesRecords, let state = clearance.states[retailer], !state.records.isEmpty {
            parts.append("\(state.records.count) PennyCentral record\(state.records.count == 1 ? "" : "s")")
        }
        if let error = clearance.siteError(for: retailer, storeNumber: number) { parts.append(error) }
        if retailer == .homeDepot, let error = clearance.recordsError(storeNumber: number) { parts.append(error) }
        return parts.joined(separator: " · ")
    }

    // MARK: Refresh everything (the user asked)

    /// How long after a tracked item was last read the user's own Refresh reads it again.
    /// Short, because the user asked; not zero, so tapping Refresh twice does not read the
    /// same pages twice.
    static let askedTrackedAge: TimeInterval = 10 * 60

    /// The user tapped Refresh or pulled a list down: every source for the retailer's store
    /// is read again, one after another, and each step is reported to `activity`.
    ///
    /// Returns once the lists are read. The items that are then checked one by one (the
    /// tracked items, and for Home Depot the reported pennies) carry on afterwards, so a
    /// pull-to-refresh spinner is not held for them; the progress card shows each as it is read.
    func refreshEverything(for retailer: Retailer) async {
        if isDemo { return }
        var plan: [RefreshActivity.StepKind] = [.deals, .clearance]
        if retailer == .homeDepot { plan.append(.leads) }
        let trackedDue = selected[retailer].map { dueTracked(at: $0, retryAge: Self.askedTrackedAge, maxAge: Self.askedTrackedAge) } ?? []
        if !trackedDue.isEmpty { plan.append(.tracked) }
        if retailer == .homeDepot { plan.append(.radar) }
        let token = activity.begin(store: selected[retailer], retailer: retailer, userAsked: true, plan: plan)
        let epoch = epoch

        activity.start(.deals)
        await refreshDeals(for: retailer)
        if selected[retailer]?.number == nil {
            activity.skip(.deals, note: "No store matched yet")
        } else {
            activity.finish(.deals, note: dealsNote(for: retailer), failed: dealsError[retailer] != nil)
        }

        activity.start(.clearance)
        await refreshClearance(for: retailer)
        if selected[retailer]?.number == nil {
            activity.skip(.clearance, note: "No store matched yet")
        } else {
            activity.finish(.clearance, note: clearanceNote(for: retailer), failed: clearanceFailed(for: retailer))
        }

        if retailer == .homeDepot {
            activity.start(.leads)
            await refreshLeads()
            activity.finish(.leads, note: leadsNote, failed: leadsError != nil)
        }

        // The item-by-item part runs on after this returns.
        refreshTail?.cancel()
        refreshTail = Task { [weak self] in
            guard let self else { return }
            defer { activity.end(token) }
            guard epoch == self.epoch, !Task.isCancelled, let store = selected[retailer], store.number != nil else { return }
            let due = Array(dueTracked(at: store, retryAge: Self.askedTrackedAge, maxAge: Self.askedTrackedAge).prefix(Self.trackedRunLimit))
            if !due.isEmpty, watchTask == nil, !gate.isBlocked(Site(retailer)) {
                try? await Pace.wait(Pace.betweenAutomaticLookups)
                runTrackedChecks(due, at: store, pace: .automatic)
                await watchTask?.value
            }
            guard retailer == .homeDepot, epoch == self.epoch, !Task.isCancelled else { return }
            if gate.isBlocked(.homeDepot) {
                activity.skip(.radar, note: "Waiting for the human check on Home Depot")
            } else if nextLeadToCheck(at: store, skipping: []) == nil {
                activity.skip(.radar, note: leads.isEmpty ? "No reported pennies to check" : "All checked in the last 12 hours")
            } else {
                try? await Pace.wait(Pace.betweenAutomaticLookups)
                startRadar(limit: 12, userAsked: true)
                await radarTask?.value
            }
        }
    }

    private var leadsAreDue: Bool {
        let stale = leadsUpdated.map { Date.now.timeIntervalSince($0) > Self.leadsMaxAge || $0 > .now } ?? true
        // "Near me" filters follow the store, so a new store can mean a different list.
        guard stale || leadsKey != currentLeadsKey else { return false }
        return sourceTries["leads"]?.allowsRetry(maxAge: Self.leadsMaxAge) ?? true
    }

    private func dealsAreDue(for retailer: Retailer, storeNumber: String) -> Bool {
        let state = deals[retailer]
        let stale = state?.updated.map { Date.now.timeIntervalSince($0) > Self.dealsMaxAge || $0 > .now } ?? true
        // A listing held for another store is a new job, whatever was tried for the old one.
        guard StoreIdentity.same(state?.storeNumber, storeNumber) else { return true }
        guard stale else { return false }
        return sourceTries["deals|\(retailer.rawValue)"]?.allowsRetry(maxAge: Self.dealsMaxAge) ?? true
    }

    /// Whether the Clearance list should be read again without being asked. `ClearanceStore`
    /// decides staleness and its own wait after a failed try; this adds two things. While the
    /// retailer's own site is stopped for a human check the list waits. And when the only
    /// source that is due is one that cannot be read now (PennyCentral stopped), nothing is
    /// read: a refresh reads every source, and the one that is fresh should be left alone.
    func clearanceIsDue(for store: Store, now: Date = .now) -> Bool {
        let parts = clearanceDueSources(for: store, now: now)
        return parts.site || parts.records
    }

    /// Which of the Clearance list's sources an automatic refresh should read: only those
    /// that are due, so a retry after one source failed does not read the other again.
    func clearanceDueSources(for store: Store, now: Date = .now) -> (site: Bool, records: Bool) {
        let retailer = store.retailer
        guard store.number != nil, clearance.isStale(for: store, now: now) else { return (false, false) }
        guard !gate.isBlocked(Site(retailer)) else { return (false, false) }
        let usesRecords = retailer == .homeDepot && clearance.usesRecords
        guard let state = clearance.states[retailer], StoreIdentity.same(state.storeNumber, store.number) else {
            return (true, usesRecords)
        }
        func due(_ read: Date?) -> Bool {
            guard let read, read <= now else { return true }
            return now.timeIntervalSince(read) > ClearanceStore.maxAge
        }
        let site = due(state.siteRead)
        let records = usesRecords && due(state.recordsRead) && !gate.isBlocked(.pennyCentral)
        return (site, records)
    }

    private func noteTry(_ key: String, failed: Bool) {
        sourceTries[key] = failed ? SourceTry(at: .now, failures: (sourceTries[key]?.failures ?? 0) + 1) : nil
    }

    // MARK: Refresh (the user asked)

    /// The user tapped Refresh or pulled the Deals list down. This is the start of that
    /// gesture: the human-check flags for the retailer's site (and PennyCentral, for Home
    /// Depot) are cleared, which allows one more try, and the waits after failed tries are
    /// forgotten. The Deals screen then calls `refreshClearance` and `refreshLeads`, which
    /// respect the flags again, so a site that still shows its check gets one page and no more.
    func refreshDeals(for retailer: Retailer) async {
        if isDemo { return }
        gate.clear(Site(retailer))
        sourceTries["deals|\(retailer.rawValue)"] = nil
        if retailer == .homeDepot {
            gate.clear(.pennyCentral)
            sourceTries["leads"] = nil
        }
        await readDeals(for: retailer, automatic: false)
    }

    private func readDeals(for retailer: Retailer, automatic: Bool) async {
        if isDemo { return }
        guard let store = selected[retailer], store.number != nil, !dealsLoading.contains(retailer) else { return }
        guard !gate.isBlocked(Site(retailer)) else { return }
        let epoch = epoch
        dealsLoading.insert(retailer)
        dealsFailure[retailer] = nil
        defer { dealsLoading.remove(retailer) }
        do {
            let items = try await client(for: retailer).deals(at: store)
            guard epoch == self.epoch else { return }
            deals[retailer] = DealsState(items: items, updated: .now, storeNumber: store.number)
            noteTry("deals|\(retailer.rawValue)", failed: false)
            save()
        } catch is CancellationError {
        } catch let error as ScrapeError where error.isBlocked {
            // The site's flag carries the message (`dealsError`).
        } catch {
            guard epoch == self.epoch else { return }
            dealsFailure[retailer] = error.localizedDescription
            noteTry("deals|\(retailer.rawValue)", failed: true)
            save()
        }
    }

    // MARK: Clearance

    /// Reads the clearance sources for the retailer's store. The markdown listing itself is
    /// `refreshDeals`; this adds the retailer's clearance pages and the Finder's records.
    func refreshClearance(for retailer: Retailer) async {
        await readClearance(for: retailer)
    }

    /// - Parameters: site, records: Which sources to read (an automatic refresh reads only
    ///   those that are due; the user's Refresh reads both).
    private func readClearance(for retailer: Retailer, site: Bool = true, records: Bool = true) async {
        if isDemo { return }
        guard let store = selected[retailer], store.number != nil else { return }
        // While the retailer's site is stopped, its message is already on show and the list waits.
        guard !gate.isBlocked(Site(retailer)) else { return }
        let epoch = epoch
        await clearance.refresh(store: store, client: client(for: retailer), readSite: site, readRecords: records)
        guard epoch == self.epoch else { return }
        // Tracked items that turn up in the list get the reading added to their history.
        for item in clearanceItems(for: retailer) { noteForWatchlist(item, at: store) }
        save()
    }

    /// Every marked-down item known for the retailer's store, one entry per product, unfiltered.
    ///
    /// A PennyCentral record in the list is replaced by the store's own page for the same
    /// item when the app holds one that is newer (a reported penny checked at the store, a
    /// scan, a tracked item's reading): the page's price and stock stand and the record is
    /// kept beside them, exactly as for an item both the listing and a record name.
    func clearanceItems(for retailer: Retailer) -> [ProductSnapshot] {
        let store = selected[retailer]
        let listing = deals[retailer].flatMap { StoreIdentity.same($0.storeNumber, store?.number) ? $0.items : nil } ?? []
        let items = clearance.items(for: retailer, storeNumber: store?.number, listing: listing)
        return Self.withPageReadings(items, readings: pageReadings(for: retailer, storeNumber: store?.number))
    }

    /// Page readings the app holds for the retailer's store, apart from the listings: what
    /// the store's page showed for a reported penny, a scan or a tracked item.
    private func pageReadings(for retailer: Retailer, storeNumber: String?) -> [ProductSnapshot] {
        guard let storeNumber else { return [] }
        let held = Array(leadChecks.values) + history.compactMap(\.snapshot) + watchlist.compactMap(\.snapshot)
        return held.filter { reading in
            reading.retailer == retailer && !reading.isThirdPartyRecord && StoreIdentity.same(reading.storeNumber, storeNumber)
        }
    }

    /// Puts a newer page reading in place of a third party's record of the same item.
    ///
    /// Only records are touched: an item the list already has from the retailer's own pages
    /// stays as the list read it. A record with a known check time that is newer than the
    /// page reading stays too, since it is then the later word. A page reading never adds
    /// an item to the list; it only speaks for one that is there.
    static func withPageReadings(_ items: [ProductSnapshot], readings: [ProductSnapshot], now: Date = .now) -> [ProductSnapshot] {
        guard !readings.isEmpty, items.contains(where: \.isThirdPartyRecord) else { return items }
        var newest: [String: ProductSnapshot] = [:]
        for reading in readings where now.timeIntervalSince(reading.fetchedAt) <= checkMaxAge && reading.fetchedAt <= now {
            for key in reading.matchKeys {
                if let held = newest[key], held.fetchedAt >= reading.fetchedAt { continue }
                newest[key] = reading
            }
        }
        guard !newest.isEmpty else { return items }
        return items.map { item in
            guard item.isThirdPartyRecord,
                  let reading = item.matchKeys.lazy.compactMap({ newest[$0] }).max(by: { $0.fetchedAt < $1.fetchedAt }) else { return item }
            if let checked = item.checkedAt, checked > reading.fetchedAt { return item }
            return ClearanceStore.combine(reading, item)
        }
    }

    /// Whether any clearance source is being read for the retailer.
    func clearanceLoading(for retailer: Retailer) -> Bool {
        dealsLoading.contains(retailer) || clearance.loading.contains(retailer)
    }

    /// Reads one PennyCentral record's own sheet, for the item the user has opened: the count
    /// on hand, the shelf location, the store SKU and UPC, the exact regular price and when
    /// the store was last checked. One page load, asked for by the user opening the item,
    /// and never part of a refresh. Returns the record with those filled in, or nil when it
    /// could not be read (a human check sets PennyCentral's flag as anywhere else).
    ///
    /// Only a record read from the list alone is read again (it carries
    /// `ClearanceFinderService.listOnlyNote`), and a sheet read in the last hour is answered
    /// from memory, so going back and forth to one item does not load its page each time.
    func recordDetail(for snapshot: ProductSnapshot) async -> ProductSnapshot? {
        guard !isDemo, snapshot.isThirdPartyRecord, snapshot.retailer == .homeDepot,
              snapshot.notes.contains(ClearanceFinderService.listOnlyNote),
              let store = selected[.homeDepot], StoreIdentity.same(store.number, snapshot.storeNumber),
              let item = snapshot.itemID, !gate.isBlocked(.pennyCentral) else { return nil }
        let key = "\(store.number ?? "-")|\(item)"
        if let held = recordDetails[key], Date.now.timeIntervalSince(held.at) < 3600, held.at <= .now {
            return held.snapshot
        }
        let epoch = epoch
        guard let detailed = try? await clearance.finder.detail(for: snapshot, store: store), epoch == self.epoch else { return nil }
        recordDetails[key] = (detailed, .now)
        return detailed
    }

    /// Record sheets read because the user opened the item, for this session only.
    @ObservationIgnored private var recordDetails: [String: (snapshot: ProductSnapshot, at: Date)] = [:]

    // MARK: Reported pennies

    /// The state and city the current filters ask the list for.
    var leadPlace: (state: String?, city: String?) {
        leadFilter.place(home: selected[.homeDepot])
    }

    private var currentLeadsKey: String {
        let place = leadPlace
        let filter = leadFilter
        return [filter.window.rawValue, filter.sort.siteValue, place.state ?? "", place.city ?? "",
                filter.search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()].joined(separator: "|")
    }

    /// Applies new penny-list filters and re-reads the list when they change what it returns.
    func setLeadFilter(_ filter: LeadFilter) {
        guard filter != leadFilter else { return }
        leadFilter = filter
        save()
        if isDemo { return }
        guard leadsKey != currentLeadsKey else { return }
        Task {
            if await readLeads(automatic: false, filterChanged: true) { startRadar(limit: Self.radarRunLimit) }
        }
    }

    /// Reads the list of reported pennies again because the user asked (Refresh).
    func refreshLeads() async {
        await readLeads(automatic: false)
    }

    /// - Parameter filterChanged: The filters were just changed. Only then does a call made
    ///   while a reading is under way ask for another reading when it ends; any other call
    ///   would only read the same list twice.
    /// - Returns: True when the list was read.
    @discardableResult
    private func readLeads(automatic: Bool, filterChanged: Bool = false) async -> Bool {
        if isDemo { return false }
        guard !leadsLoading else {
            if filterChanged { leadsReloadWanted = true }
            return false
        }
        guard !gate.isBlocked(.pennyCentral) else { return false }
        let epoch = epoch
        leadsLoading = true
        defer { leadsLoading = false }
        var read = false
        repeat {
            leadsReloadWanted = false
            leadsFailure = nil
            let filter = leadFilter
            let place = leadPlace
            let key = currentLeadsKey
            do {
                let result = try await pennyList.fetchLeads(filter: filter, state: place.state, city: place.city)
                guard epoch == self.epoch else { return false }
                leads = result.leads
                leadsTotal = result.total
                // The site only lists cities once a state is chosen; keep the last list otherwise.
                if place.state != nil { leadCities = result.cities }
                leadsKey = key
                leadsUpdated = .now
                noteTry("leads", failed: false)
                read = true
                save()
            } catch is CancellationError {
                return false
            } catch let error as ScrapeError where error.isBlocked {
                // PennyCentral's flag carries the message (`leadsError`), and nothing more is read.
                return false
            } catch {
                guard epoch == self.epoch else { return false }
                leadsFailure = error.localizedDescription
                noteTry("leads", failed: true)
                read = false
                save()
            }
        } while leadsReloadWanted && !gate.isBlocked(.pennyCentral)
        return read
    }

    // MARK: Reported pennies checked against the user's store

    func checkKey(_ lead: PennyLead, store: Store?) -> String {
        "\(lead.id)|\(store?.number ?? "-")"
    }

    func check(for lead: PennyLead) -> ProductSnapshot? {
        leadChecks[checkKey(lead, store: selected[lead.retailer])]
    }

    /// Reported pennies in the order the filters ask for. The list itself does the sorting;
    /// only the app's own "in stock at my store first" order is applied here, on top of
    /// newest-first.
    var rankedLeads: [PennyLead] {
        if leadFilter.sort == .strongest { return byStrength(leads) }
        guard leadFilter.sort == .inStockFirst else { return leads }
        func rank(_ lead: PennyLead) -> Int {
            guard let check = check(for: lead) else { return 1 }
            switch check.inStock {
            case true?: return 3
            // "Not available" still outranks unchecked: for a reported penny it is a signal.
            case nil, false?: return 2
            }
        }
        return leads.enumerated().sorted { lhs, rhs in
            let l = rank(lhs.element), r = rank(rhs.element)
            return l != r ? l > r : lhs.offset < rhs.offset
        }.map(\.element)
    }

    var isRadarRunning: Bool { radar != nil }

    /// Looks up unchecked reported pennies at the user's Home Depot, one at a time with a
    /// pause between them, in list order. A run checks `radarRunLimit` at the most, whatever
    /// `limit` asks for; the "Check more" button starts the next run. An item whose page
    /// could not be read is remembered, so the next run moves on down the list instead of
    /// asking for the same page again. A human check ends the run.
    func startRadar(limit: Int, userAsked: Bool = false) {
        if isDemo { return }
        guard let store = selected[.homeDepot], store.number != nil else { return }
        guard !gate.isBlocked(.homeDepot) else { return }
        radarBudget = min(max(limit, 1), Self.radarRunLimit)
        guard radarTask == nil else { return }
        radarStore = store.number
        radarLeadsRead = leadsUpdated
        guard nextLeadToCheck(at: store, skipping: []) != nil else { return }
        let epoch = epoch
        radarTask = Task { [weak self] in
            guard let self else { return }
            var token: Int?
            defer {
                activity.itemsEnded(.radar, token: token)
                radar = nil
                radarTask = nil
                save()
            }
            var tried: Set<String> = []
            var done = 0
            while !Task.isCancelled, epoch == self.epoch, done < radarBudget, !gate.isBlocked(.homeDepot),
                  let lead = nextLeadToCheck(at: store, skipping: tried) {
                // At a person's pace: a pause before every page after the first.
                if done > 0 {
                    try? await Pace.wait(Pace.betweenAutomaticLookups)
                    if Task.isCancelled || epoch != self.epoch { break }
                }
                tried.insert(lead.id)
                let waiting = pendingLeadCount(at: store, skipping: tried) + 1
                let total = min(radarBudget, done + waiting)
                radar = RadarProgress(done: done, total: total, current: lead.title)
                let started = activity.itemStarted(
                    .radar, itemID: lead.id, title: lead.title, done: done, total: total, store: store, userAsked: userAsked
                )
                token = token ?? started
                let code = ProductCode(kind: .storeNumber, digits: lead.sku, searchTerms: [lead.sku])
                let key = checkKey(lead, store: store)
                do {
                    let snapshot = try await client(for: .homeDepot).lookup(code, pageID: lead.itemID, at: store, pace: .automatic)
                    guard epoch == self.epoch else { break }
                    leadChecks[key] = snapshot
                    leadTries[key] = nil
                    noteForWatchlist(snapshot, at: store)
                    activity.itemFinished(.radar, itemID: lead.id, outcome: .read(Self.checkSummary(snapshot)))
                } catch is CancellationError {
                    activity.itemFinished(.radar, itemID: lead.id, outcome: .failed("Stopped"))
                    break
                } catch let error as ScrapeError where error.isBlocked {
                    // Home Depot's flag carries the message. Nothing more is loaded.
                    activity.itemFinished(.radar, itemID: lead.id, outcome: .failed("The site asked for a human check"))
                    break
                } catch {
                    // Often a delisted item. Remembered, so it is not asked for again soon.
                    leadTries[key] = .now
                    activity.itemFinished(.radar, itemID: lead.id, outcome: .failed("Not found on homedepot.com"))
                }
                done += 1
            }
        }
    }

    /// A reported penny is due when the store's page for it was never read, or was read (or
    /// tried and not found) longer ago than `checkMaxAge`.
    private func needsCheck(_ lead: PennyLead, at store: Store, now: Date = .now) -> Bool {
        let key = checkKey(lead, store: store)
        if let tried = leadTries[key], tried <= now, now.timeIntervalSince(tried) < Self.checkMaxAge { return false }
        guard let existing = leadChecks[key] else { return true }
        return now.timeIntervalSince(existing.fetchedAt) > Self.checkMaxAge
    }

    private func nextLeadToCheck(at store: Store, skipping tried: Set<String>) -> PennyLead? {
        leads.first { !tried.contains($0.id) && needsCheck($0, at: store) }
    }

    private func pendingLeadCount(at store: Store, skipping tried: Set<String>) -> Int {
        leads.count { !tried.contains($0.id) && needsCheck($0, at: store) }
    }

    func stopRadar() {
        radarTask?.cancel()
    }

    // MARK: The assistant's live checks

    /// What reading one item's page for the assistant came to.
    enum AssistantCheck {
        case read(ProductSnapshot)
        /// The site asked for a human check. Nothing more is loaded.
        case blocked
        case notFound
        case unavailable(String)
    }

    /// Reads one item's page at the store in play, for the assistant. It is the same reading
    /// the app makes by itself for a reported penny or a tracked item: the one most likely
    /// page, through the same web view, and nothing at all while the site is waiting on a
    /// human check. The caller keeps the pause between one of these and the next.
    func assistantCheck(_ item: DetailItem) async -> AssistantCheck {
        let retailer = item.retailer
        // Sample data reads nothing from the network: the answer is what the sample holds.
        if isDemo {
            return item.snapshot.map { .read($0) } ?? .unavailable("Sample data has no store page to read.")
        }
        guard let store = selected[retailer], store.number != nil else { return .unavailable("No store is chosen.") }
        guard !gate.isBlocked(Site(retailer)) else { return .blocked }
        guard let numbers = Self.lookupNumbers(for: item) else {
            return .unavailable("The app has no number to look this item up by.")
        }
        let code = item.lead.map { ProductCode(kind: .storeNumber, digits: $0.sku, searchTerms: [$0.sku]) }
            ?? BarcodeNormalizer.normalize(numbers.code)
        guard let code else { return .unavailable("The app has no number to look this item up by.") }
        let epoch = epoch
        do {
            let snapshot = try await client(for: retailer).lookup(code, pageID: numbers.pageID, at: store, pace: .automatic)
            guard epoch == self.epoch else { return .unavailable("The store changed while the page was being read.") }
            if let lead = item.lead ?? lead(matching: snapshot) {
                let key = checkKey(lead, store: store)
                leadChecks[key] = snapshot
                leadTries[key] = nil
            }
            noteForWatchlist(snapshot, at: store)
            save()
            return .read(snapshot)
        } catch is CancellationError {
            return .unavailable("Stopped.")
        } catch let error as ScrapeError where error.isBlocked {
            return .blocked
        } catch {
            return .notFound
        }
    }

    // MARK: Scanning

    func lead(matching snapshot: ProductSnapshot) -> PennyLead? {
        guard snapshot.retailer == .homeDepot else { return nil }
        return leads.first { lead in
            (snapshot.sku != nil && lead.sku == snapshot.sku) ||
                (lead.itemID != nil && lead.itemID == snapshot.itemID) ||
                (snapshot.query != nil && lead.sku == snapshot.query)
        }
    }

    func verdict(for snapshot: ProductSnapshot) -> PennyVerdict {
        PennyAnalyzer.evaluate(snapshot, lead: lead(matching: snapshot))
    }

    /// Looks up a scanned or typed code at the store in play and records the result.
    ///
    /// While the retailer's site is stopped for a human check nothing is loaded: the record
    /// comes back with the message that says where to clear it.
    @discardableResult
    func lookup(_ raw: String, retailer: Retailer? = nil, pageID: String? = nil) async -> ScanRecord? {
        let retailer = retailer ?? activeRetailer
        guard let code = BarcodeNormalizer.normalize(raw) else {
            let record = ScanRecord(code: raw, retailer: retailer, failure: "“\(raw)” isn't a product barcode or item number.")
            latest = record
            return record
        }
        guard lookingUp == nil else { return nil }
        // Sample data reads nothing from the network: the answer is what the sample lists hold.
        if isDemo { return demoLookup(code, retailer: retailer, pageID: pageID) }
        let epoch = epoch
        lookingUp = code.digits
        defer { lookingUp = nil }

        var record = ScanRecord(code: code.digits, retailer: retailer)
        do {
            record.snapshot = try await client(for: retailer).lookup(code, pageID: pageID, at: selected[retailer])
            if let note = Self.lookupNote(for: code) { record.snapshot?.notes.append(note) }
        } catch is CancellationError {
            return nil
        } catch {
            record.failure = error.localizedDescription
        }
        guard epoch == self.epoch else { return nil }
        if let snapshot = record.snapshot, let lead = lead(matching: snapshot) {
            leadChecks[checkKey(lead, store: selected[retailer])] = snapshot
        }
        if let snapshot = record.snapshot {
            noteForWatchlist(snapshot, at: selected[retailer])
        }
        latest = record
        history.removeAll { $0.code == record.code && $0.retailer == record.retailer }
        history.insert(record, at: 0)
        if history.count > 200 { history.removeLast(history.count - 200) }
        save()
        return record
    }

    /// What to say about the number an item was looked up by, when it is not the package UPC.
    private static func lookupNote(for code: ProductCode) -> String? {
        if code.isShelfTag { return shelfTagCodeNote }
        // A typed SKU finds the item here, but it is not what the register should be shown.
        if code.kind == .storeNumber { return storeNumberNote }
        return nil
    }

    static let shelfTagCodeNote = "That was the shelf tag's own barcode. It finds the item here, but it isn't the product's UPC. At the register, scan the UPC on the package."
    static let storeNumberNote = "Looked up by store SKU, not a package UPC. At the register, scan the UPC printed on the package, not the shelf tag."

    /// A lookup answered from the sample data alone: the newest sample reading that carries
    /// the number, or a plain "not in the sample data". Nothing is asked of any site, and the
    /// sample lists are left as they were apart from the scan history, which gains the record
    /// as a real lookup's would.
    private func demoLookup(_ code: ProductCode, retailer: Retailer, pageID: String?) -> ScanRecord {
        var record = ScanRecord(code: code.digits, retailer: retailer)
        let numbers = Set(code.searchTerms + [code.digits] + [pageID].compactMap { $0 })
        func matches(_ snapshot: ProductSnapshot) -> Bool {
            snapshot.retailer == retailer
                && [snapshot.sku, snapshot.upc, snapshot.itemID].compactMap { $0 }.contains(where: numbers.contains)
        }
        let held = history.compactMap(\.snapshot) + Array(leadChecks.values) + watchlist.compactMap(\.snapshot)
            + clearanceItems(for: retailer)
        // The store's own page before anyone's record of it, then the newest.
        record.snapshot = held.filter(matches).max { lhs, rhs in
            lhs.isThirdPartyRecord != rhs.isThirdPartyRecord ? lhs.isThirdPartyRecord : lhs.dataDate < rhs.dataDate
        }
        // The note a real lookup adds for this number, in place of the one an earlier sample
        // lookup of the same reading left (the reading may come from the scan history).
        record.snapshot?.notes.removeAll { $0 == Self.shelfTagCodeNote || $0 == Self.storeNumberNote }
        if let note = Self.lookupNote(for: code) { record.snapshot?.notes.append(note) }
        if record.snapshot == nil {
            record.failure = "Sample data holds no item numbered \(code.digits). Nothing is read from the store's site while sample data is showing."
        }
        latest = record
        history.removeAll { $0.code == record.code && $0.retailer == record.retailer }
        history.insert(record, at: 0)
        if history.count > 200 { history.removeLast(history.count - 200) }
        return record
    }

    // MARK: Tracked items

    /// The number an item is looked up by again, and its page number when known.
    static func lookupNumbers(for item: DetailItem) -> (code: String, pageID: String?)? {
        let pageID = item.lead?.itemID ?? item.snapshot?.itemID
        guard let code = item.snapshot?.sku ?? item.lead?.sku ?? item.snapshot?.upc ?? pageID else { return nil }
        return (code, pageID)
    }

    private func watchIndex(for item: DetailItem) -> Int? {
        let numbers = [item.snapshot?.sku, item.lead?.sku, item.snapshot?.upc, item.snapshot?.itemID, item.lead?.itemID]
            .compactMap { $0 }
        return watchlist.firstIndex { watched in
            watched.retailer == item.retailer && Self.numbers(of: watched).contains(where: numbers.contains)
        }
    }

    /// Every number a tracked item is known by: the one it was tracked under, its page
    /// number, and the store SKU, UPC and page number its last reading gave.
    private static func numbers(of watched: WatchedItem) -> Set<String> {
        Set([watched.code, watched.pageID, watched.snapshot?.sku, watched.snapshot?.upc, watched.snapshot?.itemID]
            .compactMap { $0?.nilIfBlank })
    }

    func isWatching(_ item: DetailItem) -> Bool { watchIndex(for: item) != nil }

    /// The saved entry for an item, when it is being tracked.
    func watched(for item: DetailItem) -> WatchedItem? {
        watchIndex(for: item).map { watchlist[$0] }
    }

    /// The price history, tags and notes kept for an item, when it is being tracked.
    func trackLog(for item: DetailItem) -> TrackLog? {
        watched(for: item).map { tracker.log(for: $0.id) }
    }

    func toggleWatch(_ item: DetailItem) {
        if let index = watchIndex(for: item) {
            tracker.remove([watchlist[index].id])
            trackedTries[watchlist[index].id] = nil
            watchlist.remove(at: index)
        } else if let numbers = Self.lookupNumbers(for: item) {
            let entry = WatchedItem(
                retailer: item.retailer, code: numbers.code, pageID: numbers.pageID, title: item.title,
                imageURL: item.snapshot?.imageURL ?? item.lead?.imageURL,
                addedPriceCents: item.snapshot?.priceCents, snapshot: item.snapshot
            )
            watchlist.removeAll { $0.id == entry.id }
            watchlist.insert(entry, at: 0)
            if let snapshot = item.snapshot { tracker.record(snapshot, for: entry.id) }
            // A tag already scanned for this item belongs in its history.
            let known = Self.numbers(of: entry).union([item.lead?.sku].compactMap { $0 })
            if let tag = tracker.tagLog.first(where: { tag in
                tag.retailer == item.retailer && [tag.sku, tag.upc].compactMap({ $0 }).contains(where: known.contains)
            }) {
                attach(tag, to: entry.id)
            }
            // An item tracked from a listing is known by its page number alone, and one
            // tracked from a report has no reading at all. One look at its page, now, gives
            // it the SKU and UPC a shelf tag is matched by.
            if needsPageReading(entry) { checkTracked(entry.id) }
        }
        save()
    }

    func removeWatched(_ ids: Set<String>) {
        watchlist.removeAll { ids.contains($0.id) }
        for id in ids { trackedTries[id] = nil }
        tracker.remove(ids)
        save()
    }

    /// Records a fresh reading against a tracked item, if it is one: the reading goes into
    /// the item's price history and, unless it is a third-party record and the item already
    /// has the store's own page, becomes the item's current reading. Does nothing for an
    /// item that is not tracked, or a reading made for another store. Every lookup and list
    /// refresh calls this; it is not private so that a reading from elsewhere (a debug hook,
    /// a check) can be noted the same way.
    ///
    /// A page reading carries the store SKU, the UPC and the page number together, so it can
    /// show that two tracked entries are one product (one tracked from the Clearance list by
    /// its page number, one from its shelf tag by its SKU). They are then folded into the
    /// older entry (`fold`).
    func noteForWatchlist(_ snapshot: ProductSnapshot, at store: Store?) {
        guard StoreIdentity.same(snapshot.storeNumber, store?.number) || snapshot.storeNumber == nil else { return }
        // The page's own numbers say which product it is. The number it was looked up by
        // (`query`) finds the entry that asked, but proves nothing about any other entry.
        let own = [snapshot.sku, snapshot.upc, snapshot.itemID].compactMap { $0?.nilIfBlank }
        let numbers = own + [snapshot.query].compactMap { $0?.nilIfBlank }
        func matches(_ numbers: [String]) -> [Int] {
            watchlist.indices.filter { index in
                watchlist[index].retailer == snapshot.retailer && Self.numbers(of: watchlist[index]).contains(where: numbers.contains)
            }
        }
        if !snapshot.isThirdPartyRecord {
            let same = matches(own)
            if same.count > 1 { fold(same.map { watchlist[$0].id }) }
        }
        guard let index = matches(numbers).first else { return }
        tracker.record(snapshot, for: watchlist[index].id)
        // A third-party record never replaces what the store's own page said.
        if snapshot.isThirdPartyRecord, watchlist[index].snapshot?.isThirdPartyRecord == false { return }
        watchlist[index].snapshot = snapshot
        if watchlist[index].addedPriceCents == nil { watchlist[index].addedPriceCents = snapshot.priceCents }
        if watchlist[index].imageURL == nil { watchlist[index].imageURL = snapshot.imageURL }
        if watchlist[index].pageID == nil { watchlist[index].pageID = snapshot.itemID }
    }

    /// Makes one tracked item of several entries that are the same product. The entry tracked
    /// first is kept, under its own ID, and takes the others' price readings, shelf tags,
    /// register results, ticked signals, note and reminder. Returns the kept entry's index.
    @discardableResult
    private func fold(_ ids: [String]) -> Int {
        let entries = ids.compactMap { id in watchlist.first { $0.id == id } }.sorted { $0.added < $1.added }
        guard let keeper = entries.first else { return 0 }
        for duplicate in entries.dropFirst() {
            let from = tracker.log(for: duplicate.id)
            // Page and record readings. (Tag and register readings follow their tag or result.)
            for observation in from.observations where observation.tagID == nil && observation.outcomeID == nil {
                tracker.record(observation, for: keeper.id)
            }
            // Oldest first, so the newest ends up first as the tracker keeps them.
            for tag in from.tags.reversed() { tracker.attach(tag, to: keeper.id) }
            for outcome in tracker.outcomes(for: duplicate.id) {
                var moved = outcome
                moved.itemID = keeper.id
                tracker.add(moved)
            }
            let kept = tracker.log(for: keeper.id)
            for signal in from.signals where !kept.signals.contains(signal) { tracker.toggle(signal, for: keeper.id) }
            if !from.note.isEmpty, from.note != kept.note {
                tracker.setNote(kept.note.isEmpty ? from.note : kept.note + "\n" + from.note, for: keeper.id)
            }
            if let remind = from.remindAt, kept.remindAt == nil {
                tracker.setReminder(remind, for: keeper.id)
                let title = keeper.title, retailer = keeper.retailer, id = keeper.id
                Task { await ReminderService.shared.restore(itemID: id, title: title, retailer: retailer, at: remind) }
            }
            if from.remindAt != nil { ReminderService.shared.cancel(itemID: duplicate.id) }
            tracker.remove([duplicate.id])
            trackedTries[duplicate.id] = nil

            if let index = watchlist.firstIndex(where: { $0.id == keeper.id }) {
                // The entry tracked from a tag may hold only a placeholder for a name.
                if watchlist[index].snapshot == nil, duplicate.snapshot != nil { watchlist[index].title = duplicate.title }
                watchlist[index].pageID = watchlist[index].pageID ?? duplicate.pageID
                watchlist[index].imageURL = watchlist[index].imageURL ?? duplicate.imageURL
                watchlist[index].addedPriceCents = watchlist[index].addedPriceCents ?? duplicate.addedPriceCents
                if watchlist[index].snapshot == nil { watchlist[index].snapshot = duplicate.snapshot }
            }
            watchlist.removeAll { $0.id == duplicate.id }
        }
        save()
        return watchlist.firstIndex { $0.id == keeper.id } ?? 0
    }

    /// True for a tracked item that has no page reading, or one that gave no store SKU and
    /// no UPC (an item tracked from a listing): a shelf tag cannot be matched to it yet.
    private func needsPageReading(_ watched: WatchedItem) -> Bool {
        guard let snapshot = watched.snapshot, !snapshot.isThirdPartyRecord else { return true }
        return snapshot.sku?.nilIfBlank == nil && snapshot.upc?.nilIfBlank == nil
    }

    /// The tracked items due to be read again at the store: no reading yet, a reading from
    /// another store, one with no SKU or UPC, or one older than `checkMaxAge`. An item tried
    /// in the last `trackedRetryAge`, whether or not its page could be read, is left out,
    /// so each is re-checked at most once every few hours.
    /// - Parameters:
    ///   - retryAge: How long after a try an item is left alone.
    ///   - maxAge: How old a reading may be before it is due again. The user's own Refresh
    ///     passes short ages for both (`askedTrackedAge`).
    private func dueTracked(
        at store: Store, now: Date = .now, retryAge: TimeInterval = AppModel.trackedRetryAge, maxAge: TimeInterval = AppModel.checkMaxAge
    ) -> [WatchedItem] {
        watchlist.filter { watched in
            guard watched.retailer == store.retailer else { return false }
            if let tried = trackedTries[watched.id], tried <= now, now.timeIntervalSince(tried) < retryAge { return false }
            guard let snapshot = watched.snapshot else { return true }
            return needsPageReading(watched)
                || !StoreIdentity.same(snapshot.storeNumber, store.number)
                || now.timeIntervalSince(snapshot.fetchedAt) > maxAge
        }
    }

    /// Re-checks tracked items that are due, `trackedRunLimit` at the most, one at a time
    /// with a pause between them. A human check ends the run. Items never read at the store
    /// (no snapshot yet, such as one tracked from a shelf tag) go first, so a long watchlist
    /// cannot keep them waiting behind items that only need a fresher reading.
    private func recheckTracked(at store: Store) async {
        if isDemo { return }
        guard watchTask == nil, store.number != nil else { return }
        let all = dueTracked(at: store)
        let due = Array((all.filter { $0.snapshot == nil } + all.filter { $0.snapshot != nil }).prefix(Self.trackedRunLimit))
        guard !due.isEmpty else { return }
        runTrackedChecks(due, at: store, pace: .automatic)
        await watchTask?.value
    }

    /// Reads one tracked item's page now, because the user has just started tracking it.
    private func checkTracked(_ id: String) {
        guard !isDemo, started, watchTask == nil else { return }
        guard let watched = watchlist.first(where: { $0.id == id }),
              let store = selected[watched.retailer], store.number != nil,
              !gate.isBlocked(Site(watched.retailer)) else { return }
        runTrackedChecks([watched], at: store, pace: .asked)
    }

    private func runTrackedChecks(_ items: [WatchedItem], at store: Store, pace: RetailerClient.LookupPace) {
        let retailer = store.retailer
        let epoch = epoch
        watchTask = Task { [weak self] in
            guard let self else { return }
            // Each item is named on the progress card as its page is read (`RefreshActivity`).
            var token: Int?
            defer {
                activity.itemsEnded(.tracked, token: token)
                watchTask = nil
                save()
            }
            for (index, watched) in items.enumerated() {
                if Task.isCancelled || epoch != self.epoch || gate.isBlocked(Site(retailer)) { return }
                if index > 0 {
                    try? await Pace.wait(Pace.betweenAutomaticLookups)
                    if Task.isCancelled || epoch != self.epoch { return }
                }
                guard let code = BarcodeNormalizer.normalize(watched.code) else { continue }
                trackedTries[watched.id] = .now
                let started = activity.itemStarted(
                    .tracked, itemID: watched.id, title: watched.snapshot?.title ?? watched.title,
                    done: index, total: items.count, store: store, userAsked: pace == .asked
                )
                token = token ?? started
                do {
                    let snapshot = try await client(for: retailer).lookup(code, pageID: watched.pageID, at: store, pace: pace)
                    guard epoch == self.epoch else { return }
                    noteForWatchlist(snapshot, at: store)
                    activity.itemFinished(.tracked, itemID: watched.id, outcome: .read(Self.checkSummary(snapshot)))
                } catch let error as ScrapeError where error.isBlocked {
                    activity.itemFinished(.tracked, itemID: watched.id, outcome: .failed("The site asked for a human check"))
                    return
                } catch is CancellationError {
                    activity.itemFinished(.tracked, itemID: watched.id, outcome: .failed("Stopped"))
                    return
                } catch {
                    // Not found, or the page did not load. The try is remembered above.
                    activity.itemFinished(.tracked, itemID: watched.id, outcome: .failed(error.localizedDescription))
                }
            }
        }
    }

    /// What a store page showed, in a few words, for the progress card: "$8.74 · 3 here ·
    /// Aisle 32, Bay 004". A price the page did not show is said, not left blank.
    static func checkSummary(_ snapshot: ProductSnapshot) -> String {
        var parts: [String] = []
        if snapshot.clearancePriceHidden {
            parts.append("clearance price not shown online")
        } else {
            parts.append(snapshot.rowPriceText ?? "no price shown")
        }
        if let stock = StockText.text(for: snapshot) { parts.append(stock) }
        return parts.joined(separator: " · ")
    }

    // MARK: Shelf tags

    /// Reads a photo of a shelf tag (or several) and keeps what was found. Returns the
    /// readings, best first; empty when no tag could be made out.
    @discardableResult
    func readTag(_ image: CGImage, orientation: CGImagePropertyOrientation, retailer: Retailer? = nil) async -> [TagReading] {
        guard !readingTag else { return [] }
        readingTag = true
        defer { readingTag = false }
        let retailer = retailer ?? activeRetailer
        var readings = await TagAnalyzer.analyze(image, orientation: orientation, retailer: retailer, now: .now)
        for index in readings.indices { readings[index].storeNumber = selected[retailer]?.number }
        if let first = readings.first { noteTag(first) }
        return readings
    }

    /// Logs a reading and adds it to the item's history if the item is tracked.
    ///
    /// With `makeCurrent` (the default) the reading also becomes the one the Scan tab shows,
    /// which is what a new photo or a pick among a photo's tags wants. Pass `false` to save a
    /// reading without that: a correction made in the edit sheet, from any screen. The Scan
    /// tab's reading is then left alone, unless it is this same reading (same `id`), in which
    /// case it takes the corrected fields; its id does not change, so nothing on the Scan tab
    /// treats it as a new scan.
    func noteTag(_ reading: TagReading, makeCurrent: Bool = true) {
        if makeCurrent || latestTag?.id == reading.id { latestTag = reading }
        tracker.noteTag(reading)
        if let index = watchIndex(for: reading) {
            attach(reading, to: watchlist[index].id)
        }
    }

    /// Adds a tag reading to a tracked item's history.
    ///
    /// A price that was only worked out from the tag's layout (`priceIsInferred`) is not a
    /// reading of the price. The tracker would mark such a reading as worked out and keep
    /// it out of every comparison, but it would still hold the 1¢ as an entry in the item's
    /// history. Giving the tracker the reading without the price
    /// (`TagReading.forPriceHistory`) leaves no entry at all, which is the form that cannot
    /// be mistaken later. The copy keeps its "worked out" mark, so the item page can still
    /// say "Not read", and the tag log keeps the reading whole. Once the user confirms the
    /// price in the edit sheet the reading is no longer inferred and goes in as it is,
    /// replacing this copy (same id).
    private func attach(_ reading: TagReading, to id: String) {
        tracker.attach(reading.forPriceHistory, to: id)
    }

    func dismissTag() {
        latestTag = nil
    }

    /// The tracked item a shelf tag belongs to.
    ///
    /// A tag gives a store SKU or a UPC. An item tracked from a listing is known only by its
    /// page number until its page has been read, so besides the item's own numbers the match
    /// goes through anything else the app holds that pairs the tag's number with a page
    /// number: a reported penny, a scan, a reading of a reported penny at the store, a record.
    private func watchIndex(for reading: TagReading) -> Int? {
        let numbers = Set([reading.sku, reading.upc].compactMap { $0?.nilIfBlank })
        guard !numbers.isEmpty else { return nil }
        let retailer = reading.retailer
        if let direct = watchlist.firstIndex(where: { watched in
            watched.retailer == retailer
                && [watched.code, watched.snapshot?.sku, watched.snapshot?.upc].compactMap({ $0 }).contains(where: numbers.contains)
        }) {
            return direct
        }
        // Nothing to bridge to unless some tracked item is known by a page number.
        guard watchlist.contains(where: { $0.retailer == retailer && needsPageReading($0) }) else { return nil }
        var pageNumbers: Set<String> = []
        for lead in leads where lead.retailer == retailer && numbers.contains(lead.sku) {
            if let page = lead.itemID?.nilIfBlank { pageNumbers.insert(page) }
        }
        let held = history.compactMap(\.snapshot) + Array(leadChecks.values)
            + (clearance.states[retailer]?.records ?? []) + (clearance.states[retailer]?.siteItems ?? [])
        for snapshot in held where snapshot.retailer == retailer {
            guard let page = snapshot.itemID?.nilIfBlank else { continue }
            if [snapshot.sku, snapshot.upc].compactMap({ $0 }).contains(where: numbers.contains) { pageNumbers.insert(page) }
        }
        guard !pageNumbers.isEmpty else { return nil }
        return watchlist.firstIndex { watched in
            watched.retailer == retailer
                && [watched.code, watched.pageID, watched.snapshot?.itemID].compactMap({ $0 }).contains(where: pageNumbers.contains)
        }
    }

    func isTracking(_ reading: TagReading) -> Bool { watchIndex(for: reading) != nil }

    /// The price a tracked item is saved at when it is tracked from a shelf tag: the tag's,
    /// when it was read as text and is above the retailer's bottom range. A price worked out
    /// from the tag's layout was not read, and a bottom price a tag prints (1¢ at Home Depot,
    /// 2¢ at Lowe's) is only a price once a store page or the register shows it, so neither
    /// is saved as the item's price.
    static func savedPriceCents(from reading: TagReading) -> Int? {
        guard !reading.priceIsInferred, let cents = reading.priceCents,
              cents > TagRules.pennyRangeCents(for: reading.retailer) else { return nil }
        return cents
    }

    /// Starts tracking the item a shelf tag belongs to, with the tag as the first entry in
    /// its history. Returns the saved entry, or nil when the tag gave no number to track by.
    @discardableResult
    func track(_ reading: TagReading) -> WatchedItem? {
        if let index = watchIndex(for: reading) {
            attach(reading, to: watchlist[index].id)
            return watchlist[index]
        }
        guard let code = reading.sku ?? reading.upc else { return nil }
        let matching = history.first { record in
            record.retailer == reading.retailer
                && [record.snapshot?.sku, record.snapshot?.upc, record.code].compactMap({ $0 }).contains(code)
        }?.snapshot
        let entry = WatchedItem(
            retailer: reading.retailer, code: code, pageID: matching?.itemID,
            title: matching?.title ?? reading.title ?? "\(reading.retailer.skuLabel) \(code)",
            imageURL: matching?.imageURL, addedPriceCents: Self.savedPriceCents(from: reading) ?? matching?.priceCents,
            snapshot: matching
        )
        watchlist.removeAll { $0.id == entry.id }
        watchlist.insert(entry, at: 0)
        if let matching { tracker.record(matching, for: entry.id) }
        attach(reading, to: entry.id)
        save()
        // A tag gives no page reading. One look at the item's page, now, gives the entry one
        // to open, and shows whether the item is already tracked under its page number.
        if entry.snapshot == nil { checkTracked(entry.id) }
        return watchlist.first { $0.id == entry.id } ?? entry
    }

    /// Looks the tag's item up at the store in play. The tag gives the SKU; the page gives the
    /// price the store's system has now, which can be lower than the printed tag. With sample
    /// data showing, the answer comes from the sample lists and no site is asked.
    ///
    /// Returns nil when the tag gave no number, or another lookup is under way.
    @discardableResult
    func lookup(_ reading: TagReading) async -> ScanRecord? {
        guard let code = reading.sku ?? reading.upc else { return nil }
        let record = await lookup(code, retailer: reading.retailer)
        if let index = watchIndex(for: reading) {
            attach(reading, to: watchlist[index].id)
        }
        return record
    }

    // MARK: Other nearby stores

    static func nearbyKey(_ item: DetailItem) -> String {
        "\(item.retailer.rawValue)|\(lookupNumbers(for: item)?.code ?? item.title)"
    }

    /// Looks one item up at the next closest stores of the same chain, then goes back to the
    /// user's own store. Each store is a normal visit to that store's pages, one at a time
    /// with a pause between stores. A human check ends it: the stores not yet reached are
    /// not asked.
    func checkNearbyStores(for item: DetailItem, limit: Int = 4) async {
        guard !isDemo, nearbyProgress == nil, let numbers = Self.lookupNumbers(for: item),
              let code = BarcodeNormalizer.normalize(numbers.code) else { return }
        let retailer = item.retailer
        let site = Site(retailer)
        let home = selected[retailer]
        let others = (nearby[retailer] ?? []).filter { $0.id != home?.id }.prefix(limit)
        guard !others.isEmpty else { return }
        let epoch = epoch
        let key = Self.nearbyKey(item)
        nearbyChecks[key] = []
        defer { nearbyProgress = nil }
        for (index, candidate) in others.enumerated() {
            if Task.isCancelled || epoch != self.epoch { break }
            var store = withKnownNumber(candidate)
            var check = StoreCheck(store: store)
            if gate.isBlocked(site) {
                // One row carries the message; the rest of the stores are simply not asked.
                let message = gate.message(for: site)
                if !(nearbyChecks[key] ?? []).contains(where: { $0.failure == message }) {
                    check.failure = message
                    nearbyChecks[key, default: []].append(check)
                }
                break
            }
            if index > 0 {
                try? await Pace.wait(Pace.betweenListingPages)
                if Task.isCancelled || epoch != self.epoch { break }
            }
            nearbyProgress = NearbyProgress(key: key, done: index, total: others.count, store: store.title)
            do {
                if store.number == nil {
                    let identity = try await client(for: retailer).resolveStore(for: store)
                    store.number = identity.number
                    store.pagePath = identity.pagePath ?? store.pagePath
                    storeIdentities[store.id] = identity
                    nearby[retailer] = nearby[retailer]?.map { $0.id == store.id ? store : $0 }
                    check.store = store
                }
                let snapshot = try await client(for: retailer).lookup(code, pageID: numbers.pageID, at: store)
                if StoreIdentity.same(snapshot.storeNumber, store.number) {
                    check.snapshot = snapshot
                } else {
                    check.failure = "The site didn't switch to this store."
                }
            } catch is CancellationError {
                break
            } catch {
                check.failure = error.localizedDescription
            }
            guard epoch == self.epoch else { break }
            nearbyChecks[key, default: []].append(check)
        }
        save()
    }

    func clearHistory() {
        history.removeAll()
        latest = nil
        save()
    }

    func dismissLatest() {
        latest = nil
    }

    // MARK: Sample data

    static let sampleTrackerFile = "demo-tracker.json"
    static let sampleClearanceFile = "demo-clearance.json"

    /// Whether the app should open on sample data: the Stores tab's switch was left on, or a
    /// debug build was launched with `PF_DEMO=1`.
    static var sampleDataWanted: Bool {
        #if DEBUG
        if ProcessInfo.processInfo.environment["PF_DEMO"] != nil { return true }
        #endif
        return UserDefaults.standard.bool(forKey: sampleDataKey)
    }

    /// The Stores tab's "Show sample data" switch.
    ///
    /// On: everything on show is replaced by the built-in sample items, the tracker and the
    /// Clearance list move to their own sample files, and nothing is read from any site or
    /// written to the user's files until it is turned off. Off: the user's own saved state is
    /// loaded again from its files and the app starts reading as usual.
    func setSampleData(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: Self.sampleDataKey)
        guard on != isDemo else { return }
        // What the user's own state and filters hold is written before they are put away.
        if on { save() }
        clearance.saveNow()
        epoch += 1
        radarTask?.cancel()
        watchTask?.cancel()
        clearEverything()
        if on {
            isDemo = true
            DemoData.load(into: self)
        } else {
            isDemo = false
            usingSampleFiles = false
            let (tracker, clearance, problems) = Self.openUserStores(prefix: filePrefix)
            self.tracker = tracker
            self.clearance = clearance
            let lost = load()
            noteUnreadable(lost + problems)
            if !lost.isEmpty, FileManager.default.fileExists(atPath: fileURL.path) { save() }
            started = false
            lastRefresh = nil
            lastRefreshStore = nil
            start()
        }
    }

    private func clearEverything() {
        isLoading = true
        defer { isLoading = false }
        nearby = [:]
        selected = [:]
        atStore = nil
        pinnedStores = [:]
        storeOverride = nil
        leftStore = nil
        storeStatus = nil
        storeError = nil
        searchedPlace = nil
        lastStoreSearch = nil
        deals = [:]
        dealsFailure = [:]
        leads = []
        leadsUpdated = nil
        leadsFailure = nil
        leadFilter = LeadFilter()
        leadsTotal = nil
        leadCities = []
        leadsKey = nil
        leadChecks = [:]
        leadTries = [:]
        watchlist = []
        trackedTries = [:]
        sourceTries = [:]
        nearbyChecks = [:]
        nearbyProgress = nil
        radar = nil
        radarStore = nil
        radarLeadsRead = nil
        history = []
        latest = nil
        latestTag = nil
        lookingUp = nil
    }

    /// Replaces everything on show with the given sample state (see `DemoData`).
    func applyDemo(_ demo: DemoData.State) {
        if !isDemo { epoch += 1 }
        isDemo = true
        // The sample tracker and Clearance list are never the user's files.
        if !usingSampleFiles {
            tracker = ClearanceTracker(fileName: filePrefix + Self.sampleTrackerFile, startEmpty: true)
            clearance = ClearanceStore(fileName: filePrefix + Self.sampleClearanceFile, startEmpty: true)
            usingSampleFiles = true
        } else if !tracker.logs.isEmpty || !tracker.tagLog.isEmpty || !tracker.outcomes.isEmpty {
            // Loading the sample again starts it afresh.
            tracker = ClearanceTracker(fileName: filePrefix + Self.sampleTrackerFile, startEmpty: true)
        }
        isLoading = true
        defer { isLoading = false }
        activeRetailer = demo.activeRetailer
        selected = demo.selected
        nearby = demo.nearby
        atStore = demo.selected[demo.activeRetailer]
        deals = demo.deals
        leads = demo.leads
        leadsUpdated = demo.updated
        leadsTotal = demo.leads.count
        leadChecks = demo.leadChecks
        watchlist = demo.watchlist
        history = demo.history
        latest = demo.history.first
        latestTag = demo.latestTag
        storeStatus = nil
    }

    /// Puts the sample Clearance list in place. The list's store reads its state from a file,
    /// so the sample state is written to the sample file (never the user's) and a store is
    /// opened on it.
    func applyDemoClearance(_ states: [Retailer: ClearanceState]) {
        guard isDemo else { return }
        struct File: Encodable {
            var states: [String: ClearanceState]
            var filters: [String: ClearanceFilter] = [:]
        }
        let file = File(states: Dictionary(uniqueKeysWithValues: states.map { ($0.key.rawValue, $0.value) }))
        let url = SavedFiles.directory.appending(path: filePrefix + Self.sampleClearanceFile)
        if let data = try? JSONEncoder().encode(file) {
            try? data.write(to: url, options: .atomic)
        }
        clearance = ClearanceStore(fileName: filePrefix + Self.sampleClearanceFile)
    }

    // MARK: Persistence

    static let stateFile = "pennyfinder-state.json"
    static let trackerFile = "pennyfinder-tracker.json"
    static let shelvesFile = "pennyfinder-shelves.json"
    static let clearanceFile = "pennyfinder-clearance.json"

    private var fileURL: URL {
        SavedFiles.directory.appending(path: filePrefix + Self.stateFile)
    }

    /// Opens the user's tracker and Clearance list. Both replace their file with what they
    /// could read as soon as anything changes, so a file either of them cannot read, wholly
    /// or in part, is kept beside the original first. Returns what was lost, in words.
    private static func openUserStores(prefix: String) -> (ClearanceTracker, ClearanceStore, [String]) {
        let trackerFile = prefix + Self.trackerFile
        let clearanceFile = prefix + Self.clearanceFile
        var problems: [String] = []
        let manager = FileManager.default

        // The tracker: the user's own price history, shelf tags and register results. It
        // drops any entry it cannot read on its own, so its counts are compared with the file's.
        let trackerURL = SavedFiles.directory.appending(path: trackerFile)
        var inFile: (logs: Int, tags: Int, outcomes: Int)?
        do {
            if let object = try SavedFiles.object(at: trackerURL) {
                inFile = ((object["logs"] as? [String: Any])?.count ?? 0, (object["tagLog"] as? [Any])?.count ?? 0,
                          (object["outcomes"] as? [Any])?.count ?? 0)
            }
        } catch {
            SavedFiles.keepUnreadable(trackerURL, moving: true)
            problems.append("your price history, tag log and register log")
        }
        let tracker = ClearanceTracker(fileName: trackerFile)
        if let inFile {
            var missing: [String] = []
            if tracker.logs.count < inFile.logs { missing.append("\(inFile.logs - tracker.logs.count) of \(inFile.logs) price histories") }
            if tracker.tagLog.count < inFile.tags { missing.append("\(inFile.tags - tracker.tagLog.count) of \(inFile.tags) scanned tags") }
            if tracker.outcomes.count < inFile.outcomes { missing.append("\(inFile.outcomes - tracker.outcomes.count) of \(inFile.outcomes) register results") }
            if !missing.isEmpty {
                SavedFiles.keepUnreadable(trackerURL, moving: false)
                problems += missing
            }
        }

        // The Clearance list: lists read from the sites, and the user's filters. It loads all
        // or nothing, so the file is tried here the way it will try it.
        let clearanceURL = SavedFiles.directory.appending(path: clearanceFile)
        if manager.fileExists(atPath: clearanceURL.path) {
            struct Probe: Decodable {
                var states: [String: ClearanceState]
                var filters: [String: ClearanceFilter]
            }
            let readable = (try? Data(contentsOf: clearanceURL)).flatMap { try? JSONDecoder().decode(Probe.self, from: $0) } != nil
            if !readable {
                SavedFiles.keepUnreadable(clearanceURL, moving: true)
                problems.append("the saved Clearance lists and their filters")
            }
        }
        return (tracker, ClearanceStore(fileName: clearanceFile), problems)
    }

    /// Words the one notice about saved data that could not be read.
    private func noteUnreadable(_ lost: [String]) {
        guard !lost.isEmpty else { return }
        storageNotice = "Some saved data could not be read and was left out: \(lost.joined(separator: ", ")). Everything else was loaded. A copy of the file as it was has been kept on this phone."
    }

    /// The user has seen the notice.
    func dismissStorageNotice() {
        storageNotice = nil
    }

    /// Loads the saved state. Returns what could not be read, in words; the unreadable file
    /// is kept beside the original before anything can be saved over it.
    private func load() -> [String] {
        isLoading = true
        defer { isLoading = false }
        let url = fileURL
        guard FileManager.default.fileExists(atPath: url.path) else { return [] }
        let saved: SavedState
        do {
            saved = try JSONDecoder().decode(SavedState.self, from: Data(contentsOf: url))
        } catch {
            SavedFiles.keepUnreadable(url, moving: true)
            return ["your stores, tracked items and scans"]
        }
        if !saved.lost.isEmpty { SavedFiles.keepUnreadable(url, moving: false) }
        apply(saved)
        return saved.lost
    }

    private func apply(_ saved: SavedState) {
        activeRetailer = saved.activeRetailer
        for (key, store) in saved.selected {
            if let retailer = Retailer(rawValue: key) { selected[retailer] = store }
        }
        if let stores = saved.pinnedStores {
            for (key, store) in stores {
                if let retailer = Retailer(rawValue: key) { pinnedStores[retailer] = store }
            }
        } else {
            // A file from before the chosen store was kept apart: the selected store of a
            // pinned retailer is the choice.
            for retailer in saved.pinned.compactMap(Retailer.init(rawValue:)) {
                pinnedStores[retailer] = selected[retailer]
            }
        }
        // The app may have been put away while standing in another store. The choice is what
        // it opens on; the first location fix says whether the phone is still in that store.
        for (retailer, store) in pinnedStores { selected[retailer] = store }
        storeIdentities = saved.storeIdentities
        if saved.listingVersion == SavedState.currentListingVersion {
            for (key, state) in saved.deals {
                if let retailer = Retailer(rawValue: key) { deals[retailer] = state }
            }
        }
        leads = saved.leads
        leadsUpdated = saved.leadsUpdated
        leadFilter = saved.leadFilter ?? LeadFilter()
        leadsKey = saved.leadsKey
        leadsTotal = saved.leadsTotal
        leadCities = saved.leadCities ?? []
        leadChecks = saved.leadChecks
        watchlist = saved.watchlist ?? []
        history = saved.history
        leadTries = saved.leadTries ?? [:]
        trackedTries = saved.trackedTries ?? [:]
        sourceTries = saved.sourceTries ?? [:]
        radarStore = saved.radarStore
        radarLeadsRead = saved.radarLeadsRead
        // A choice from an earlier visit is over; one made a moment ago still stands.
        storeOverride = saved.storeOverride.flatMap { $0.holds() ? $0 : nil }
    }

    private func save() {
        guard !isLoading, !isDemo else { return }
        var saved = SavedState()
        saved.listingVersion = SavedState.currentListingVersion
        saved.activeRetailer = activeRetailer
        saved.selected = Dictionary(uniqueKeysWithValues: selected.map { ($0.key.rawValue, $0.value) })
        saved.pinned = pinnedStores.keys.map(\.rawValue).sorted()
        saved.pinnedStores = Dictionary(uniqueKeysWithValues: pinnedStores.map { ($0.key.rawValue, $0.value) })
        saved.storeIdentities = storeIdentities
        saved.deals = Dictionary(uniqueKeysWithValues: deals.map { ($0.key.rawValue, $0.value) })
        saved.leads = leads
        saved.leadsUpdated = leadsUpdated
        saved.leadFilter = leadFilter
        saved.leadsKey = leadsKey
        saved.leadsTotal = leadsTotal
        saved.leadCities = leadCities
        saved.leadChecks = leadChecks
        saved.watchlist = watchlist
        saved.history = history
        // Tries for items no longer held are dropped, so the tables do not grow without end.
        let now = Date.now
        saved.leadTries = leadTries.filter { now.timeIntervalSince($0.value) < Self.checkMaxAge }
        saved.trackedTries = trackedTries.filter { now.timeIntervalSince($0.value) < Self.trackedRetryAge }
        saved.sourceTries = sourceTries
        saved.radarStore = radarStore
        saved.radarLeadsRead = radarLeadsRead
        saved.storeOverride = storeOverride
        if let data = try? JSONEncoder().encode(saved) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }

    #if DEBUG
    // MARK: Scripted checks (debug builds; see `AccessChecks`)

    /// The folder, under Application Support, a model made for a check keeps its files in.
    static var checkFilePrefix = ""
    /// How many refresh passes have run.
    private(set) var passCount = 0

    /// Starts the model for a check: as `start()`, without location and without a first pass.
    func beginForCheck() {
        started = true
    }

    /// Puts state in place for a check, as if it had been read earlier.
    func seedForCheck(
        stores: [Retailer: Store] = [:], nearby: [Retailer: [Store]] = [:], leads: [PennyLead]? = nil,
        leadsUpdated: Date? = nil, watchlist: [WatchedItem]? = nil, history: [ScanRecord]? = nil,
        leadChecks: [String: ProductSnapshot]? = nil, deals: [Retailer: DealsState]? = nil
    ) {
        for (retailer, store) in stores { selected[retailer] = store }
        for (retailer, list) in nearby { self.nearby[retailer] = list }
        if let leads {
            self.leads = leads
            self.leadsUpdated = leadsUpdated
            leadsKey = currentLeadsKey
        }
        if let watchlist { self.watchlist = watchlist }
        if let history { self.history = history }
        if let leadChecks { self.leadChecks = leadChecks }
        if let deals { self.deals = deals }
        save()
    }

    /// Makes everything the model remembers `seconds` older, as if that much time had passed.
    func advanceClockForCheck(by seconds: TimeInterval) {
        lastRefresh = lastRefresh?.addingTimeInterval(-seconds)
        trackedTries = trackedTries.mapValues { $0.addingTimeInterval(-seconds) }
        leadTries = leadTries.mapValues { $0.addingTimeInterval(-seconds) }
        sourceTries = sourceTries.mapValues { SourceTry(at: $0.at.addingTimeInterval(-seconds), failures: $0.failures) }
        leadsUpdated = leadsUpdated?.addingTimeInterval(-seconds)
        radarLeadsRead = radarLeadsRead?.addingTimeInterval(-seconds)
        for retailer in Retailer.allCases {
            let read = deals[retailer]?.updated?.addingTimeInterval(-seconds)
            deals[retailer]?.updated = read
        }
        for index in watchlist.indices {
            let read = watchlist[index].snapshot?.fetchedAt.addingTimeInterval(-seconds)
            if let read { watchlist[index].snapshot?.fetchedAt = read }
        }
        leadChecks = leadChecks.mapValues { check in
            var check = check
            check.fetchedAt = check.fetchedAt.addingTimeInterval(-seconds)
            return check
        }
    }

    /// Waits until no refresh, radar run or tracked-item check is under way.
    func idleForCheck() async {
        var quiet = 0
        while quiet < 3 {
            let busy = refreshRunning || radarTask != nil || watchTask != nil || leadsLoading || !dealsLoading.isEmpty || activity.isRunning
                || locating || lookingUp != nil
            quiet = busy ? 0 : quiet + 1
            try? await Task.sleep(for: .milliseconds(40))
        }
    }

    /// Whether the tracked item was re-checked, or tried, without being asked.
    func trackedTryForCheck(_ id: String) -> Date? { trackedTries[id] }
    var radarStoreForCheck: String? { radarStore }
    #endif
}
