#if DEBUG
import CoreLocation
import CryptoKit
import Foundation

/// Canned pages for the scripted checks. Installed as `WebSession.fake`, it answers every page
/// load and every page script, so the readers, the human-check flags, the pauses and the load
/// counts all run as they do for real while nothing is asked of any site.
final class CannedWeb: WebSession.FakeWeb {
    /// Sites whose every page shows a human check.
    var showingCheck: Set<Site> = []
    /// Loads a site still answers normally before its pages start showing a check.
    var checkAfter: [Site: Int] = [:]
    /// The store each site has set, and the store whose page is in the tab.
    var siteStore: [Site: String] = [:]
    private var pageStore: [Site: String] = [:]
    /// Items whose pages say "no results".
    var missing: Set<Int> = []
    /// A search shows a list of results (to follow) instead of going to the item.
    var searchListsResults = false
    /// Listings come back full, with more pages to follow, instead of empty.
    var fullListings = false
    var leadPages = 1
    var leadsPerPage = 20
    /// The store directory each retailer's site shows.
    var directory: [Site: [[String: String]]] = [:]
    var storeZips: [String: String] = [:]
    /// Every page script run, by site.
    private(set) var calls: [(site: Site, call: String)] = []

    static func pageID(_ n: Int) -> String { String(300_000_000 + n) }
    static func sku(_ n: Int) -> String { String(1_001_000_000 + n) }

    private static func item(for term: String?) -> Int? {
        guard let term, let number = Int(term) else { return nil }
        if (300_000_001...300_009_999).contains(number) { return number - 300_000_000 }
        if (1_001_000_001...1_001_009_999).contains(number) { return number - 1_001_000_000 }
        return nil
    }

    private static func storeNumber(inPage url: URL) -> String? {
        let parts = url.path().split(separator: "/").map(String.init)
        if parts.first == "l", parts.count >= 5 { return parts.last }
        if parts.first == "store", parts.count >= 3 { return parts.last }
        return nil
    }

    func load(_ url: URL, site: Site) throws {
        if let left = checkAfter[site] {
            if left == 0 {
                showingCheck.insert(site)
                checkAfter[site] = nil
            } else {
                checkAfter[site] = left - 1
            }
        }
        pageStore[site] = Self.storeNumber(inPage: url)
    }

    /// The call a script ends with: every script is the shared prelude and then one call.
    private static func call(in script: String) -> String {
        guard let range = script.range(of: "return JSON.stringify(", options: .backwards) else { return "other" }
        let tail = script[range.upperBound...]
        for (marker, name) in [
            ("PF.state(", "state"), ("PF.listing(", "listing"), ("PF.storePage(", "storePage"), ("PF.directory(", "directory"),
            ("{pressed: PF.press(", "press"), ("PF.pennyList()", "pennyList"), ("PF.finderSheet(", "finderSheet"),
            ("PF.finder()", "finder"), ("{height:", "scroll"),
        ] where tail.hasPrefix(marker) {
            return name
        }
        return "other"
    }

    private static func json(_ object: Any) -> String {
        (try? JSONSerialization.data(withJSONObject: object)).flatMap { String(data: $0, encoding: .utf8) } ?? "{}"
    }

    func evaluate(_ script: String, url: URL?, site: Site) -> String? {
        let call = Self.call(in: script)
        calls.append((site, call))
        let query = url.flatMap { URLComponents(url: $0, resolvingAgainstBaseURL: false)?.queryItems } ?? []
        func value(_ name: String) -> String? { query.first { $0.name == name }?.value }
        if call == "scroll" { return Self.json(["height": 1000, "atEnd": true]) }
        if showingCheck.contains(site) {
            switch call {
            case "finderSheet": return Self.json(["open": false])
            case "press": return Self.json(["pressed": false])
            case "directory": return Self.json(["kind": "blocked", "stores": [Any]()])
            default: return Self.json(["kind": "blocked", "items": [Any]()])
            }
        }
        switch call {
        case "press":
            siteStore[site] = pageStore[site] ?? siteStore[site]
            return Self.json(["pressed": true])
        case "storePage":
            guard let shown = pageStore[site] else {
                return Self.json(["kind": "other", "storeNum": siteStore[site] as Any])
            }
            var page: [String: Any] = ["kind": "store", "canSet": siteStore[site] != shown, "isMine": siteStore[site] == shown]
            if let set = siteStore[site] { page["storeNum"] = set }
            if let zip = storeZips[shown] { page["ldZip"] = zip }
            return Self.json(page)
        case "directory":
            return Self.json(["kind": "directory", "stores": directory[site] ?? []])
        case "state":
            guard let url else { return Self.json(["kind": "other"]) }
            let path = url.path()
            let term = path.hasPrefix("/p/") || path.hasPrefix("/s/") ? url.lastPathComponent : value("searchTerm")
            guard let n = Self.item(for: term), !missing.contains(n) else { return Self.json(["kind": "noresults"]) }
            if !path.hasPrefix("/p/"), searchListsResults {
                return Self.json(["kind": "results", "links": ["/p/\(Self.pageID(n))"]])
            }
            var product: [String: Any] = [
                "name": "Check item \(n)", "itemID": Self.pageID(n), "sku": Self.sku(n),
                "prices": ["$\(10 + n % 80).00"], "stock": "3", "settled": true,
            ]
            if let store = siteStore[site] { product["storeNum"] = store }
            return Self.json(["kind": "product", "href": url.absoluteString, "title": "Check item \(n)", "product": product])
        case "listing":
            guard fullListings else { return Self.json(["kind": "empty", "items": [Any]()]) }
            return Self.json([
                "kind": "listing", "total": "480", "cards": 24, "unpriced": 0, "unstocked": 0, "placeholders": 0,
                "progress": "steady", "ready": "complete", "items": [Any](),
            ])
        case "pennyList":
            let page = value("page").flatMap { Int($0) } ?? 1
            guard page <= leadPages else { return Self.json(["kind": "empty", "items": [Any]()]) }
            let items = (1...leadsPerPage).map { index -> [String: Any] in
                let n = (page - 1) * leadsPerPage + index
                return ["sku": Self.sku(n), "title": "Check item \(n)", "prices": ["$0.01", "$12.98"], "states": ["TX"], "itemID": Self.pageID(n)]
            }
            return Self.json(["kind": "list", "total": "\(leadPages * leadsPerPage)", "cities": ["Riverton"], "items": items])
        case "finder":
            let items = (1...2).map { n -> [String: Any] in
                ["item": Self.pageID(90 + n), "title": "Check record \(n)", "price": "$8.74", "category": "Checks"]
            }
            return Self.json(["kind": "list", "storeNum": value("stores") ?? "", "storeName": "Riverton", "total": "40", "items": items])
        case "finderSheet":
            guard let item = value("item"), let n = Self.item(for: item) else { return Self.json(["open": false]) }
            return Self.json([
                "open": true, "item": item, "storeNum": value("stores") ?? "", "sku": Self.sku(n), "stock": "2",
                "location": "Aisle 12 - Bay 3", "aisle": "12", "bay": "3", "checked": "Updated 4 hours ago", "price": "$8.74", "was": "$19.98",
            ])
        default:
            return Self.json(["kind": "other"])
        }
    }
}

/// Scripted checks of how the app reaches the sites: the human-check stop, the pace, the
/// identity of a tracked item, the chosen store, and what happens to saved files.
///
/// Launch a debug build with `PF_ACCESS_CHECK=all` (or a comma-separated list of groups:
/// `gate,pace,hour,identity,stores,files,first,price,merge,sample,lowes,finder,due,override,ads,
/// scan,signals,area,progress`). Every
/// page is canned (`CannedWeb`) and Apple Maps is stood in for, so nothing is asked of any
/// site. Each model keeps its files in a folder of its own under Application Support
/// (`access-check/`), never the user's. Prints one `PF_ACCESS` line per rule and a total.
enum AccessChecks {
    static var isRequested: Bool {
        ProcessInfo.processInfo.environment["PF_ACCESS_CHECK"] != nil
    }

    private static var passed = 0
    private static var failed = 0
    private static var web = CannedWeb()
    private static let gate = SiteGate.shared

    static func check(_ name: String, _ got: String, _ expected: String) {
        let ok = got == expected
        if ok { passed += 1 } else { failed += 1 }
        print("PF_ACCESS \(ok ? "ok  " : "FAIL") | \(name) | got: \(got) | want: \(expected)")
    }

    private static func checkAtMost(_ name: String, _ got: Int, _ limit: Int) {
        let ok = got <= limit
        if ok { passed += 1 } else { failed += 1 }
        print("PF_ACCESS \(ok ? "ok  " : "FAIL") | \(name) | got: \(got) | want: at most \(limit)")
    }

    static func note(_ text: String) {
        print("PF_ACCESS note | \(text)")
    }

    // MARK: The stand-in world

    static let hdA = Store(retailer: .homeDepot, number: "4102", name: "The Home Depot", street: "2100 Market Street", city: "Riverton",
                           state: "TX", postalCode: "75000", latitude: 32.9, longitude: -97.3, pagePath: "/l/Riverton/TX/Riverton/75000/4102")
    /// About 3.3 km north of `hdA`.
    static let hdB = Store(retailer: .homeDepot, number: "4117", name: "The Home Depot", street: "880 Lakeside Parkway", city: "Lakeside",
                           state: "TX", postalCode: "75010", latitude: 32.93, longitude: -97.3, pagePath: "/l/Lakeside/TX/Lakeside/75010/4117")
    static let lowesA = Store(retailer: .lowes, number: "2205", name: "Lowe's Home Improvement", street: "1500 Market Street", city: "Riverton",
                              state: "TX", postalCode: "75000", latitude: 32.86, longitude: -97.3, pagePath: "/store/TX-Riverton/2205")

    static func point(_ latitude: Double) -> CLLocation {
        CLLocation(latitude: latitude, longitude: -97.3)
    }

    /// Clears the flags and counts and puts a fresh set of canned pages in place.
    static func reset() {
        for site in Site.allCases { gate.clear(site) }
        gate.resetLoads()
        web = CannedWeb()
        WebSession.fake = web
        Pace.scale = 0.002
        StoreLocator.searchCount = 0
        StoreLocator.fakeStores = { retailer, _ in retailer == .homeDepot ? [hdA, hdB] : [lowesA] }
    }

    private static func folder(_ name: String) -> URL {
        SavedFiles.directory.appending(path: "access-check/\(name)")
    }

    /// A model with its files in a folder of its own.
    static func makeModel(_ name: String, files: [String: Data] = [:], wipe: Bool = true, begin: Bool = true) -> AppModel {
        let directory = folder(name)
        if wipe { try? FileManager.default.removeItem(at: directory) }
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (file, data) in files { try? data.write(to: directory.appending(path: file)) }
        AppModel.checkFilePrefix = "access-check/\(name)/"
        let model = AppModel()
        if begin { model.beginForCheck() }
        return model
    }

    private static func loads(_ site: Site) -> Int { gate.loadCount(site) }
    private static func addresses(_ site: Site) -> [String] { gate.loads.filter { $0.site == site }.map(\.url.absoluteString) }
    private static func productLoads() -> [String] { addresses(.homeDepot).filter { $0.contains("/p/") || $0.contains("/s/") } }
    private static var counts: String { Site.allCases.map { "\($0.rawValue) \(loads($0))" }.joined(separator: ", ") }

    static func page(_ n: Int, store: Store, priceCents: Int = 1234, hoursAgo: Double = 0) -> ProductSnapshot {
        var snapshot = ProductSnapshot(retailer: store.retailer, title: "Check item \(n)")
        snapshot.storeNumber = store.number
        snapshot.itemID = CannedWeb.pageID(n)
        snapshot.sku = CannedWeb.sku(n)
        snapshot.priceCents = priceCents
        snapshot.stock = 3
        snapshot.fetchedAt = Date.now.addingTimeInterval(-hoursAgo * 3600)
        return snapshot
    }

    /// An item as a listing gives it: its page number and no SKU or UPC.
    private static func listed(_ n: Int, store: Store) -> ProductSnapshot {
        var snapshot = page(n, store: store)
        snapshot.sku = nil
        return snapshot
    }

    private static func record(_ n: Int, store: Store, priceCents: Int, checkedHoursAgo: Double?) -> ProductSnapshot {
        var snapshot = page(n, store: store, priceCents: priceCents, hoursAgo: 1)
        snapshot.sourceName = ClearanceFinderService.sourceName
        snapshot.checkedAt = checkedHoursAgo.map { Date.now.addingTimeInterval(-$0 * 3600) }
        return snapshot
    }

    static func lead(_ n: Int) -> PennyLead {
        PennyLead(retailer: .homeDepot, sku: CannedWeb.sku(n), itemID: CannedWeb.pageID(n), title: "Check item \(n)", pennyCents: 1,
                  originalCents: 1298, sourceName: PennyListService.sourceName)
    }

    /// A tracked item known by its SKU (found by search) or with its page number too.
    static func watched(_ n: Int, withPage: Bool = true, snapshot: ProductSnapshot? = nil, daysAgo: Double = 1) -> WatchedItem {
        WatchedItem(retailer: .homeDepot, code: CannedWeb.sku(n), pageID: withPage ? CannedWeb.pageID(n) : nil, title: "Check item \(n)",
                    added: Date.now.addingTimeInterval(-daysAgo * 86_400), snapshot: snapshot)
    }

    private static func tag(_ n: Int, retailer: Retailer = .homeDepot, priceCents: Int? = 1800, inferred: Bool = false) -> TagReading {
        var reading = TagReading(
            retailer: retailer, capturedAt: .now, title: "CHECK ITEM \(n)", priceCents: priceCents, wasCents: 4368,
            sku: CannedWeb.sku(n), storeNumber: retailer == .homeDepot ? hdA.number : lowesA.number, hasWasMarker: true,
            priceIsInferred: inferred, smallPrintWasRead: true
        )
        reading.kind = TagRules.kind(of: reading)
        return reading
    }

    private static func object<Value: Encodable>(_ value: Value) -> Any {
        (try? JSONSerialization.jsonObject(with: JSONEncoder().encode(value), options: .fragmentsAllowed)) ?? NSNull()
    }

    private static func data(_ object: Any) -> Data {
        (try? JSONSerialization.data(withJSONObject: object)) ?? Data()
    }

    private static func digest(_ url: URL) -> String {
        guard let data = try? Data(contentsOf: url) else { return "none" }
        return SHA256.hash(data: data).prefix(6).map { String(format: "%02x", $0) }.joined() + ":\(data.count)"
    }

    // MARK: Run

    static func run() async {
        let wanted = ProcessInfo.processInfo.environment["PF_ACCESS_CHECK"] ?? "all"
        let groups: [(String, () async -> Void)] = [
            ("gate", gateChecks), ("pace", paceChecks), ("hour", hourCheck), ("identity", identityChecks),
            ("stores", storeChecks), ("files", fileChecks), ("first", firstRunCheck), ("price", savedPriceChecks),
            ("merge", mergeChecks), ("sample", sampleChecks), ("lowes", lowesChecks), ("finder", finderChecks), ("due", dueChecks),
            // The rules in `AccessChecksFeatures.swift`.
            ("override", overrideChecks), ("ads", adChecks), ("scan", scanChecks), ("signals", signalChecks),
            ("area", areaChecks), ("progress", progressChecks),
        ]
        let sampleWas = UserDefaults.standard.bool(forKey: AppModel.sampleDataKey)
        // The checks' models start on the user's side of the switch; it is put back below.
        UserDefaults.standard.set(false, forKey: AppModel.sampleDataKey)
        for (name, group) in groups where wanted == "all" || wanted == "1" || wanted.split(separator: ",").contains(Substring(name)) {
            print("PF_ACCESS group | \(name)")
            await group()
        }
        // Leave nothing behind: the flags, the stand-ins and the check folders.
        for site in Site.allCases { gate.clear(site) }
        UserDefaults.standard.set(sampleWas, forKey: AppModel.sampleDataKey)
        WebSession.fake = nil
        StoreLocator.fakeStores = nil
        Pace.scale = 1
        AppModel.checkFilePrefix = ""
        try? FileManager.default.removeItem(at: SavedFiles.directory.appending(path: "access-check"))
        print("PF_ACCESS total | passed \(passed) | failed \(failed)")
    }

    // MARK: A human check stops everything for that site

    private static func gateChecks() async {
        // 1. All three sites stopped: nothing loads, whoever asks.
        reset()
        let model = makeModel("gate1")
        model.seedForCheck(stores: [.homeDepot: hdA, .lowes: lowesA], nearby: [.homeDepot: [hdA, hdB], .lowes: [lowesA]],
                           leads: (1...12).map(lead), leadsUpdated: nil, watchlist: [watched(21), watched(22)])
        for site in Site.allCases { gate.report(site) }
        await model.autoRefresh()
        await model.autoRefresh(userAsked: true)
        await model.locationMoved(to: point(32.9))
        model.startRadar(limit: 15)
        await model.idleForCheck()
        await model.refreshClearance(for: .homeDepot)
        await model.refreshLeads()
        let scan = await model.lookup(CannedWeb.sku(5))
        let item = DetailItem(lead: nil, snapshot: page(5, store: hdA))
        await model.checkNearbyStores(for: item)
        model.activeRetailer = .lowes
        await model.idleForCheck()
        await model.refreshClearance(for: .lowes)
        model.activeRetailer = .homeDepot
        await model.idleForCheck()
        check("all sites stopped: pages loaded by two refreshes, a location fix, the radar, the clearance list, the reported pennies, a scan, nearby stores and a retailer switch",
              counts, "homeDepot 0, lowes 0, pennyCentral 0")
        check("all sites stopped: the scan says where to clear the check", scan?.failure ?? "no failure",
              "Home Depot is asking for a human check, so CentSeeker has stopped reading it. Open the Stores tab, then Browser, then Home Depot. Complete the check on the page and close it, or tap Refresh in Deals.")
        let rows = model.nearbyChecks[AppModel.nearbyKey(item)] ?? []
        check("all sites stopped: nearby stores shows the message once and asks no store", "\(rows.count) row, message \(rows.first?.failure == gate.message(for: .homeDepot))", "1 row, message true")
        check("all sites stopped: the Deals list carries the message", model.dealsError[.homeDepot] ?? "nil", gate.message(for: .homeDepot))
        check("all sites stopped: the reported pennies carry PennyCentral's message", model.leadsError ?? "nil", gate.message(for: .pennyCentral))

        // 2. Refresh is one more try. The site still shows its check: one page, then nothing.
        gate.resetLoads()
        web.showingCheck = [.homeDepot, .pennyCentral]
        await model.refreshDeals(for: .homeDepot)
        await model.refreshClearance(for: .homeDepot)
        await model.refreshLeads()
        model.startRadar(limit: 12)
        await model.idleForCheck()
        check("Refresh while Home Depot and PennyCentral still show a check: pages loaded", counts, "homeDepot 1, lowes 0, pennyCentral 1")
        check("Refresh while they still show a check: both stopped again", "\(gate.isBlocked(.homeDepot)) \(gate.isBlocked(.pennyCentral))", "true true")
        await model.autoRefresh()
        await model.autoRefresh(userAsked: true)
        check("after that Refresh: pages loaded by two more refreshes", counts, "homeDepot 1, lowes 0, pennyCentral 1")

        // 3. Closing the site's Browser sheet clears its flag and allows a refresh.
        gate.resetLoads()
        web.showingCheck = []
        model.browserClosed(.homeDepot)
        await model.idleForCheck()
        check("Browser sheet closed for Home Depot: its flag is cleared and its pages are read again",
              "\(gate.isBlocked(.homeDepot)) loads \(loads(.homeDepot) > 0)", "false loads true")
        check("Browser sheet closed for Home Depot: PennyCentral and Lowe's stay stopped", "pennyCentral \(loads(.pennyCentral)), lowes \(loads(.lowes)), flags \(gate.isBlocked(.pennyCentral)) \(gate.isBlocked(.lowes))",
              "pennyCentral 0, lowes 0, flags true true")

        // 4. A check that appears part-way through the radar ends the run.
        reset()
        let radar = makeModel("gate4")
        radar.seedForCheck(stores: [.homeDepot: hdA], leads: (1...12).map(lead), leadsUpdated: .now)
        web.checkAfter[.homeDepot] = 3
        radar.startRadar(limit: 12)
        await radar.idleForCheck()
        check("check appears on the third item of a radar run: Home Depot pages loaded (store page, then items)", "\(loads(.homeDepot))", "4")
        check("check appears mid-radar: items read before it, and the flag", "\(radar.leadChecks.count) read, stopped \(gate.isBlocked(.homeDepot)), running \(radar.isRadarRunning)", "2 read, stopped true, running false")
        radar.startRadar(limit: 12)
        await radar.idleForCheck()
        check("check appeared mid-radar: \"Check more\" loads nothing", "\(loads(.homeDepot))", "4")

        // 5. The reported pennies: a check on a later page keeps the pages read and stops.
        reset()
        web.leadPages = 6
        web.leadsPerPage = 50
        web.checkAfter[.pennyCentral] = 2
        let list = makeModel("gate5")
        await list.autoRefresh()
        check("check on page 3 of the reported pennies: PennyCentral pages loaded", "\(loads(.pennyCentral))", "3")
        check("check on page 3: reports kept, flag, message", "\(list.leads.count) kept, stopped \(gate.isBlocked(.pennyCentral)), message \(list.leadsError == gate.message(for: .pennyCentral))", "100 kept, stopped true, message true")
        await list.refreshLeads()
        await list.autoRefresh(userAsked: true)
        check("after it: pages loaded by another try at the list and a refresh", "\(loads(.pennyCentral))", "3")

        // 6. A check on the first page is the human-check message, not a timeout.
        reset()
        web.showingCheck = [.pennyCentral]
        let first = makeModel("gate6")
        await first.autoRefresh()
        check("check on page 1 of the reported pennies", "\(loads(.pennyCentral)) page, \(first.leadsError ?? "nil")",
              "1 page, PennyCentral is asking for a human check, so CentSeeker has stopped reading it. Open the Stores tab, then Browser, then PennyCentral. Complete the check on the page and close it, or tap Refresh in Deals.")

        // 7. The Clearance Finder: a check there is PennyCentral's flag too, and the second view is not tried.
        reset()
        web.showingCheck = [.pennyCentral]
        let finder = makeModel("gate7")
        finder.seedForCheck(stores: [.homeDepot: hdA], leads: [], leadsUpdated: .now,
                            deals: [.homeDepot: DealsState(items: [], updated: .now, storeNumber: hdA.number)])
        await finder.refreshClearance(for: .homeDepot)
        check("check on the Clearance Finder: PennyCentral pages loaded for its two views", "\(loads(.pennyCentral)), stopped \(gate.isBlocked(.pennyCentral))", "1, stopped true")
        check("check on the Clearance Finder: the list's own row says so", finder.clearance.recordsError(storeNumber: hdA.number) ?? "nil", gate.message(for: .pennyCentral))
    }

    // MARK: Pace

    private static func paceChecks() async {
        // 1. One pass at launch, everything stale.
        reset()
        web.fullListings = true
        web.leadPages = 6
        web.leadsPerPage = 50
        web.searchListsResults = true
        web.directory[.homeDepot] = [["name": "Riverton", "state": "TX", "city": "Riverton", "zip": "75000", "num": "4102"]]
        var bare = hdA
        bare.pagePath = nil
        let model = makeModel("pace1")
        model.seedForCheck(stores: [.homeDepot: bare, .lowes: lowesA], nearby: [.homeDepot: [bare, hdB], .lowes: [lowesA]],
                           watchlist: (101...110).map { watched($0, withPage: false) })
        async let one: Void = model.autoRefresh()
        async let two: Void = model.autoRefresh()
        async let three: Void = model.autoRefresh()
        _ = await (one, two, three)
        await model.idleForCheck()
        check("three refreshes started together (launch, resume, a location fix): passes run", "\(model.passCount)", "1")
        note("launch pass, everything stale: \(counts)")
        checkAtMost("launch pass: homedepot.com pages (directory 1, store 1, markdowns 2, clearance 4, tracked 6 x 2, reported pennies 6 x 1 = 26; worst case 33)", loads(.homeDepot), 33)
        check("launch pass: homedepot.com pages, as counted", "\(loads(.homeDepot))", "26")
        check("launch pass: pennycentral.com pages (list 6, Clearance Finder 2)", "\(loads(.pennyCentral))", "8")
        check("launch pass: lowes.com pages while Home Depot is in play", "\(loads(.lowes))", "0")
        check("launch pass: Clearance Finder item sheets opened", "\(addresses(.pennyCentral).count { $0.contains("item=") })", "0")
        check("launch pass: buttons pressed on PennyCentral", "\(web.calls.count { $0.site == .pennyCentral && $0.call == "press" })", "0")
        let items = productLoads()
        check("launch pass: tracked items re-checked (of 10 due), two pages each at the most",
              "\(Set(items.filter { $0.contains("/s/") }).count) items, \(items.count { $0.contains("/s/10010001") } + items.count { $0.contains("/p/3000001") }) pages", "6 items, 12 pages")
        check("launch pass: reported pennies checked at the store (of 300)", "\(model.leadChecks.count)", "6")

        // 2. Again at once: nothing. Ten minutes on: only what has come due.
        var before = gate.loads.count
        await model.autoRefresh()
        await model.autoRefresh()
        check("refresh again within ten minutes, same store: passes and pages", "\(model.passCount) passes, \(gate.loads.count - before) pages", "1 passes, 0 pages")
        model.advanceClockForCheck(by: 11 * 60)
        before = gate.loads.count
        await model.autoRefresh()
        await model.idleForCheck()
        check("eleven minutes later: a pass runs and reads only the 4 tracked items still due", "\(model.passCount) passes, \(gate.loads.count - before) pages, pennyCentral \(loads(.pennyCentral))", "2 passes, 8 pages, pennyCentral 8")
        model.advanceClockForCheck(by: 11 * 60)
        before = gate.loads.count
        await model.autoRefresh()
        await model.idleForCheck()
        check("another eleven minutes later: nothing is due", "\(model.passCount) passes, \(gate.loads.count - before) pages", "3 passes, 0 pages")

        // 3. Location: a fix re-picks the store and by itself reads nothing.
        await model.locationMoved(to: point(32.9))
        await model.idleForCheck()
        let searches = StoreLocator.searchCount
        before = gate.loads.count
        let passes = model.passCount
        await model.locationMoved(to: point(32.9009))
        await model.locationMoved(to: point(32.9027))
        await model.idleForCheck()
        check("moved 100 m, then 300 m: Apple Maps searches, pages, passes", "\(StoreLocator.searchCount - searches) searches, \(gate.loads.count - before) pages, \(model.passCount - passes) passes", "0 searches, 0 pages, 0 passes")
        await model.locationMoved(to: point(32.9063))
        await model.idleForCheck()
        check("moved 700 m, same nearest store: Apple Maps searches (one per retailer), pages, passes", "\(StoreLocator.searchCount - searches) searches, \(gate.loads.count - before) pages, \(model.passCount - passes) passes", "2 searches, 0 pages, 0 passes")
        await model.locationMoved(to: point(32.93))
        await model.idleForCheck()
        check("walked into the other Home Depot: store in play, and a pass for it", "store \(model.activeStore?.number ?? "nil"), \(model.passCount - passes) pass, pages \(gate.loads.count - before > 0)", "store 4117, 1 pass, pages true")

        // 4. The radar: six a run whatever is asked for, and a page that failed is not asked for again.
        reset()
        web.missing = Set(1...8)
        let radar = makeModel("pace4")
        radar.seedForCheck(stores: [.homeDepot: hdA], leads: (1...20).map(lead), leadsUpdated: .now)
        radar.startRadar(limit: 15)
        await radar.idleForCheck()
        let firstRun = productLoads()
        check("radar asked for 15: item pages loaded, one page each", "\(firstRun.count) pages for \(Set(firstRun).count) items", "6 pages for 6 items")
        radar.startRadar(limit: 15)
        await radar.idleForCheck()
        let secondRun = Array(productLoads().dropFirst(firstRun.count))
        check("\"Check more\" after six pages that were not found: moves on down the list",
              "\(secondRun.count) pages, repeats \(Set(secondRun).intersection(firstRun).count), read \(radar.leadChecks.count)", "6 pages, repeats 0, read 4")
        radar.startRadar(limit: 15)
        await radar.idleForCheck()
        check("a third run: no page asked for twice across the three", "\(productLoads().count) pages, \(Set(productLoads()).count) different", "18 pages, 18 different")
        let saved = makeModel("pace4", wipe: false)
        saved.startRadar(limit: 15)
        await saved.idleForCheck()
        check("after a relaunch the failed pages are still remembered: next run reads only the last two", "\(productLoads().count - 18)", "2")

        // 5. Tracked items: six a pass, each at most once every four hours.
        reset()
        web.missing = [203]
        let tracked = makeModel("pace5")
        tracked.seedForCheck(stores: [.homeDepot: hdA], leads: [], leadsUpdated: .now, watchlist: (201...210).map { watched($0) },
                             deals: [.homeDepot: DealsState(items: [], updated: .now, storeNumber: hdA.number)])
        var runs: [Int] = []
        for _ in 0..<3 {
            let had = productLoads().count
            await tracked.autoRefresh()
            await tracked.idleForCheck()
            runs.append(productLoads().count - had)
            tracked.advanceClockForCheck(by: 11 * 60)
        }
        check("10 tracked items due, one not found: item pages loaded in three passes eleven minutes apart", runs.map(String.init).joined(separator: ", "), "6, 4, 0")
        tracked.advanceClockForCheck(by: 4 * 3600)
        let had = productLoads().count
        await tracked.autoRefresh()
        await tracked.idleForCheck()
        check("four hours later: only the item that was not found is tried again", "\(productLoads().count - had)", "1")
    }

    /// One hour with no taps: a launch, then the app brought back every ten minutes.
    private static func hourCheck() async {
        reset()
        web.fullListings = true
        web.leadPages = 6
        web.leadsPerPage = 50
        web.searchListsResults = true
        let model = makeModel("hour")
        model.seedForCheck(stores: [.homeDepot: hdA, .lowes: lowesA], watchlist: (301...340).map { watched($0, withPage: false) })
        var perPass: [Int] = []
        for _ in 0...6 {
            let before = gate.loads.count
            await model.autoRefresh()
            await model.idleForCheck()
            perPass.append(gate.loads.count - before)
            model.advanceClockForCheck(by: 10 * 60 + 1)
        }
        note("one hour, launch then six returns ten minutes apart, 40 tracked items: pages per pass \(perPass.map(String.init).joined(separator: ", ")); totals \(counts)")
        check("one hour, no taps: passes run", "\(model.passCount)", "7")
        checkAtMost("one hour, no taps: homedepot.com pages (worst case in AppModel's comment: 107)", loads(.homeDepot), 107)
        checkAtMost("one hour, no taps: pennycentral.com pages (worst case 24)", loads(.pennyCentral), 24)
        check("one hour, no taps: pages on the retailer not in play", "\(loads(.lowes))", "0")
        check("one hour, no taps: no page asked for twice except the listings", "\(productLoads().count - Set(productLoads()).count) repeats", "0 repeats")
    }

    // MARK: One product, one tracked item

    private static func identityChecks() async {
        // 1. Tracked from a listing (page number only): its page is read at once, so its tag matches.
        reset()
        let model = makeModel("identity1")
        model.seedForCheck(stores: [.homeDepot: hdA])
        model.toggleWatch(DetailItem(lead: nil, snapshot: listed(31, store: hdA)))
        await model.idleForCheck()
        check("tracked from the Clearance list: its page is read once, and the entry gains its SKU",
              "\(productLoads().count) page, sku \(model.watchlist.first?.snapshot?.sku ?? "nil")", "1 page, sku \(CannedWeb.sku(31))")
        let shelf = tag(31)
        model.noteTag(shelf)
        check("its shelf tag (SKU only) is recognized as the tracked item", "\(model.isTracking(shelf))", "true")
        _ = model.track(shelf)
        await model.idleForCheck()
        check("tracking from the tag adds no second entry, and the tag is in its history",
              "\(model.watchlist.count) tracked, \(model.tracker.log(for: model.watchlist.first?.id ?? "").tags.count) tag", "1 tracked, 1 tag")

        // 2. No page reading yet (the app holds a reported penny that pairs the two numbers).
        reset()
        let offline = makeModel("identity2", begin: false)
        offline.seedForCheck(stores: [.homeDepot: hdA], leads: [lead(32)], leadsUpdated: .now)
        offline.toggleWatch(DetailItem(lead: nil, snapshot: listed(32, store: hdA)))
        let second = tag(32)
        offline.noteTag(second)
        _ = offline.track(second)
        check("no page read yet, a reported penny pairs the SKU with the page number: still one tracked item",
              "\(offline.isTracking(second)) \(offline.watchlist.count) tracked, \(gate.loads.count) pages", "true 1 tracked, 0 pages")

        // 3. A duplicate that already exists is folded into the older entry by a page reading.
        reset()
        let fold = makeModel("identity3", begin: false)
        let older = WatchedItem(retailer: .homeDepot, code: CannedWeb.pageID(33), pageID: CannedWeb.pageID(33), title: "Check item 33",
                                added: Date.now.addingTimeInterval(-10 * 86_400), addedPriceCents: 2500, snapshot: listed(33, store: hdA))
        let newer = WatchedItem(retailer: .homeDepot, code: CannedWeb.sku(33), title: "Store SKU \(CannedWeb.sku(33))",
                                added: Date.now.addingTimeInterval(-2 * 86_400))
        fold.seedForCheck(stores: [.homeDepot: hdA], watchlist: [newer, older])
        let tracker = fold.tracker
        tracker.record(listed(33, store: hdA), for: older.id)
        let third = tag(33)
        tracker.noteTag(third)
        tracker.attach(third, to: newer.id)
        tracker.setNote("Top shelf, bay 4.", for: newer.id)
        tracker.toggle(.dusty, for: newer.id)
        tracker.add(RegisterOutcome(date: .now, retailer: .homeDepot, itemID: newer.id, title: "Check item 33", sku: CannedWeb.sku(33),
                                    result: .clearancePrice, paidCents: 900, bought: 1, storeNumber: hdA.number))
        fold.noteForWatchlist(record(33, store: hdA, priceCents: 874, checkedHoursAgo: 5), at: hdA)
        check("a PennyCentral record naming both numbers does not fold the two entries", "\(fold.watchlist.count) tracked", "2 tracked")
        fold.noteForWatchlist(page(33, store: hdA, priceCents: 900), at: hdA)
        let log = tracker.log(for: older.id)
        check("a store page naming both numbers folds them into the older entry",
              "\(fold.watchlist.count) tracked, kept \(fold.watchlist.first?.id == older.id), saved price \(fold.watchlist.first?.addedPriceCents ?? -1)", "1 tracked, kept true, saved price 2500")
        check("folded entry keeps the other's tag, note, ticked signal and register result",
              "\(log.tags.count) tag, note \(log.note), dusty \(log.signals.contains(.dusty)), \(tracker.outcomes(for: older.id).count) result, register reading \(log.observations.contains { $0.source == .register })",
              "1 tag, note Top shelf, bay 4., dusty true, 1 result, register reading true")
        check("nothing is left under the newer entry's ID", "log \(tracker.logs[newer.id] == nil), results \(tracker.outcomes(for: newer.id).count)", "log true, results 0")
        let reopened = makeModel("identity3", wipe: false, begin: false)
        check("the fold is saved: after a relaunch", "\(reopened.watchlist.count) tracked, \(reopened.tracker.log(for: older.id).tags.count) tag", "1 tracked, 1 tag")

        // 4. A tag-tracked item with no page reading gets one at once.
        reset()
        let fresh = makeModel("identity4")
        fresh.seedForCheck(stores: [.homeDepot: hdA])
        let fourth = tag(34)
        fresh.noteTag(fourth)
        let entry = fresh.track(fourth)
        check("tracked from a tag: no page reading yet", "\(entry?.snapshot == nil)", "true")
        await fresh.idleForCheck()
        check("tracked from a tag: its page is read once, without waiting for a refresh",
              "\(productLoads().count) page, reading \(fresh.watchlist.first?.snapshot?.itemID ?? "nil")", "1 page, reading \(CannedWeb.pageID(34))")
    }

    // MARK: The chosen store and the store the phone is in

    private static func storeChecks() async {
        reset()
        let model = makeModel("stores1")
        await model.locationMoved(to: point(32.88))
        await model.idleForCheck()
        check("first fix, away from any store: nearest Home Depot in use, none chosen by hand", "\(model.activeStore?.number ?? "nil") pinned \(model.isPinned(.homeDepot))", "4102 pinned false")
        model.choose(hdB)
        await model.idleForCheck()
        check("store chosen by hand", "\(model.selected[.homeDepot]?.number ?? "nil") pinned \(model.isPinned(.homeDepot))", "4117 pinned true")
        await model.locationMoved(to: point(32.9))
        await model.idleForCheck()
        check("standing in the other Home Depot: that store is in use, the choice is kept",
              "in use \(model.selected[.homeDepot]?.number ?? "nil"), at \(model.atStore?.number ?? "nil"), chosen \(model.pinnedStores[.homeDepot]?.number ?? "nil")", "in use 4102, at 4102, chosen 4117")
        let reopened = makeModel("stores1", wipe: false)
        check("app closed while standing there and opened again: it opens on the chosen store", "\(reopened.selected[.homeDepot]?.number ?? "nil") pinned \(reopened.isPinned(.homeDepot))", "4117 pinned true")
        await model.locationMoved(to: point(32.88))
        await model.idleForCheck()
        check("left that store: the chosen store is back", "in use \(model.selected[.homeDepot]?.number ?? "nil"), at \(model.atStore?.number ?? "nil")", "in use 4117, at nil")
        model.unpin(.homeDepot)
        await model.idleForCheck()
        check("choice handed back to location: nearest store", "\(model.selected[.homeDepot]?.number ?? "nil") pinned \(model.isPinned(.homeDepot))", "4102 pinned false")

        // A file from before the chosen store was kept apart.
        let old: [String: Any] = ["activeRetailer": "homeDepot", "selected": ["homeDepot": object(hdB)], "pinned": ["homeDepot"],
                                  "storeIdentities": [String: Any](), "deals": [String: Any](), "leads": [Any](), "leadChecks": [String: Any](), "history": [Any]()]
        let migrated = makeModel("stores2", files: [AppModel.stateFile: data(old)])
        check("file from the earlier build (\"pinned\" names only): the pinned retailer's store is the choice",
              "\(migrated.pinnedStores[.homeDepot]?.number ?? "nil") notice \(migrated.storageNotice ?? "none")", "4117 notice none")
    }

    // MARK: Saved files

    private static func fileChecks() async {
        reset()
        let manager = FileManager.default
        func describe(_ model: AppModel) -> String {
            "\(model.watchlist.count) tracked, \(model.history.count) scans, \(model.leads.count) reports, store \(model.selected[.homeDepot]?.number ?? "nil")"
        }
        func aside(_ name: String, _ file: String, _ suffix: String = ".unreadable") -> URL { folder(name).appending(path: file + suffix) }

        // The earlier build's layout, written by hand: no key added since.
        let scans = (1...3).map { ScanRecord(code: CannedWeb.sku($0), retailer: .homeDepot, snapshot: page($0, store: hdA)) }
        let old: [String: Any] = [
            "listingVersion": 2, "activeRetailer": "homeDepot", "selected": ["homeDepot": object(hdA)], "pinned": [String](),
            "storeIdentities": [String: Any](), "deals": ["homeDepot": object(DealsState(items: [page(9, store: hdA)], updated: .now, storeNumber: "4102"))],
            "leads": (1...5).map { object(lead($0)) }, "leadsUpdated": Date.now.timeIntervalSinceReferenceDate, "leadsTotal": 5,
            "leadChecks": [String: Any](), "watchlist": [object(watched(1, snapshot: page(1, store: hdA))), object(watched(2))],
            "history": scans.map { object($0) },
        ]
        let good = data(old)
        let fine = makeModel("files1", files: [AppModel.stateFile: good])
        check("file in the earlier build's layout", "\(describe(fine)), notice \(fine.storageNotice ?? "none"), put aside \(manager.fileExists(atPath: aside("files1", AppModel.stateFile).path))",
              "2 tracked, 3 scans, 5 reports, store 4102, notice none, put aside false")

        // A real file saved by an earlier build, when one is given.
        if let path = ProcessInfo.processInfo.environment["PF_ACCESS_OLDSTATE"], let real = try? Data(contentsOf: URL(filePath: path)) {
            let model = makeModel("files-real", files: [AppModel.stateFile: real])
            let keys = ((try? JSONSerialization.jsonObject(with: real)) as? [String: Any])?.keys.sorted().joined(separator: ",") ?? "?"
            note("real earlier file (\(real.count) bytes; keys \(keys)): \(describe(model))")
            check("real file saved by an earlier build: loads with nothing lost", "notice \(model.storageNotice ?? "none"), put aside \(manager.fileExists(atPath: aside("files-real", AppModel.stateFile).path)), something loaded \(model.watchlist.count + model.history.count + model.leads.count > 0)",
                  "notice none, put aside false, something loaded true")
        }

        // Cut short: not JSON at all.
        let cut = good.prefix(good.count / 2)
        let broken = makeModel("files2", files: [AppModel.stateFile: Data(cut)])
        let kept = aside("files2", AppModel.stateFile)
        check("file cut short: nothing loads, the file is moved beside itself, the user is told",
              "\(describe(broken)), kept whole \((try? Data(contentsOf: kept)) == Data(cut)), original gone \(!manager.fileExists(atPath: folder("files2").appending(path: AppModel.stateFile).path)), notice \(broken.storageNotice != nil)",
              "0 tracked, 0 scans, 0 reports, store nil, kept whole true, original gone true, notice true")
        broken.toggleWatch(DetailItem(lead: nil, snapshot: page(7, store: hdA)))
        check("file cut short: the next save does not touch what was kept", "kept whole \((try? Data(contentsOf: kept)) == Data(cut)), new file \(manager.fileExists(atPath: folder("files2").appending(path: AppModel.stateFile).path))", "kept whole true, new file true")
        broken.dismissStorageNotice()
        let again = makeModel("files2", wipe: false)
        check("told once: the next launch says nothing", "\(again.storageNotice ?? "none"), \(again.watchlist.count) tracked", "none, 1 tracked")
        try? Data("{ not json".utf8).write(to: folder("files2").appending(path: AppModel.stateFile))
        _ = makeModel("files2", wipe: false)
        check("a second unreadable file: kept under another name, the first is not overwritten",
              "first whole \((try? Data(contentsOf: kept)) == Data(cut)), second \(digest(aside("files2", AppModel.stateFile, ".unreadable.latest")) != "none")", "first whole true, second true")

        // One bad entry among good ones.
        var partly = old
        partly["watchlist"] = [object(watched(1, snapshot: page(1, store: hdA))), ["retailer": "homeDepot"]]
        partly["history"] = scans.map { object($0) } + [["code": 5]]
        partly["leadFilter"] = ["window": "1y", "sort": "newest", "area": "everywhere", "search": ""]
        partly["activeRetailer"] = "menards"
        let mixed = makeModel("files3", files: [AppModel.stateFile: data(partly)])
        check("one tracked item, one scan and the filters unreadable: everything else loads",
              describe(mixed) + ", filters default \(mixed.leadFilter.isDefault)", "1 tracked, 3 scans, 5 reports, store 4102, filters default true")
        check("the notice names what was left out", mixed.storageNotice ?? "none",
              // The filters are read value by value (`LeadFilter.init(from:)`): an unknown
              // window falls back to the default on its own and is not data left out.
              "Some saved data could not be read and was left out: 1 of 2 tracked items, 1 of 4 scans. Everything else was loaded. A copy of the file as it was has been kept on this phone.")
        check("a copy of that file is kept, and the original stays in use",
              "copy whole \((try? Data(contentsOf: aside("files3", AppModel.stateFile))) == data(partly)), original there \(manager.fileExists(atPath: folder("files3").appending(path: AppModel.stateFile).path))", "copy whole true, original there true")
        let mixedAgain = makeModel("files3", wipe: false)
        check("partly read file, next launch with nothing saved in between: told once, the copy untouched",
              "\(mixedAgain.storageNotice ?? "none"), \(mixedAgain.watchlist.count) tracked, copy whole \((try? Data(contentsOf: aside("files3", AppModel.stateFile))) == data(partly))",
              "none, 1 tracked, copy whole true")

        // A tracked item whose last page reading cannot be read: the item stays, without it.
        var staleReading = old
        var bad = object(watched(2)) as? [String: Any] ?? [:]
        bad["snapshot"] = ["title": 42]
        staleReading["watchlist"] = [object(watched(1, snapshot: page(1, store: hdA))), bad]
        let kept5 = makeModel("files5", files: [AppModel.stateFile: data(staleReading)])
        check("a tracked item whose page reading cannot be read: kept without the reading, the user told",
              "\(kept5.watchlist.count) tracked, reading \(kept5.watchlist.last?.snapshot == nil ? "none" : "kept"), \(kept5.storageNotice?.contains("the last store reading of 1 tracked item") ?? false), copy \(digest(aside("files5", AppModel.stateFile)) != "none")",
              "2 tracked, reading none, true, copy true")

        // A file with only some keys.
        let sparse = makeModel("files4", files: [AppModel.stateFile: data(["selected": ["homeDepot": object(hdA)], "history": scans.map { object($0) }])])
        check("file with most keys missing", "\(describe(sparse)), notice \(sparse.storageNotice ?? "none")", "0 tracked, 3 scans, 0 reports, store 4102, notice none")

        // The tracker's file: price history, tag log, register log.
        let trackerGarbage = Data("[1, 2".utf8)
        let lostTracker = makeModel("files5", files: [AppModel.stateFile: good, AppModel.trackerFile: trackerGarbage])
        check("tracker file unreadable: put aside whole before the tracker can save over it, the rest loads",
              "\(describe(lostTracker)), kept whole \((try? Data(contentsOf: aside("files5", AppModel.trackerFile))) == trackerGarbage), notice \(lostTracker.storageNotice?.contains("your price history, tag log and register log") ?? false)",
              "2 tracked, 3 scans, 5 reports, store 4102, kept whole true, notice true")
        lostTracker.noteTag(tag(1))
        check("tracker file unreadable: a new tag is saved to a new file, the old one is still kept",
              "kept whole \((try? Data(contentsOf: aside("files5", AppModel.trackerFile))) == trackerGarbage), tags \(lostTracker.tracker.tagLog.count)", "kept whole true, tags 1")
        let goodLog: [String: Any] = ["id": "homeDepot|1", "observations": [Any](), "tags": [Any](), "signals": [String](), "note": "kept"]
        let trackerPartly = data(["version": 2, "logs": ["homeDepot|1": goodLog, "homeDepot|2": ["note": "no id"]], "tagLog": [object(tag(1)), ["retailer": 7]], "outcomes": [Any]()])
        let partTracker = makeModel("files6", files: [AppModel.trackerFile: trackerPartly])
        check("tracker file with one unreadable history and one unreadable tag: the rest loads, a copy is kept, the user is told",
              "\(partTracker.tracker.logs.count) history, \(partTracker.tracker.tagLog.count) tag, copy whole \((try? Data(contentsOf: aside("files6", AppModel.trackerFile))) == trackerPartly), notice \(partTracker.storageNotice ?? "none")",
              "1 history, 1 tag, copy whole true, notice Some saved data could not be read and was left out: 1 of 2 price histories, 1 of 2 scanned tags. Everything else was loaded. A copy of the file as it was has been kept on this phone.")

        // The Clearance list's file.
        let clearanceBad = data(["states": "not a table", "filters": [String: Any]()])
        let lostClearance = makeModel("files7", files: [AppModel.stateFile: good, AppModel.clearanceFile: clearanceBad])
        check("Clearance list file unreadable: put aside, the rest loads, the user is told",
              "\(describe(lostClearance)), kept whole \((try? Data(contentsOf: aside("files7", AppModel.clearanceFile))) == clearanceBad), notice \(lostClearance.storageNotice?.contains("the saved Clearance lists and their filters") ?? false)",
              "2 tracked, 3 scans, 5 reports, store 4102, kept whole true, notice true")
        var state = ClearanceState(siteItems: [page(9, store: hdA)], updated: .now, storeNumber: hdA.number)
        state.siteRead = .now
        let clearanceGood = data(["states": ["homeDepot": object(state)], "filters": [String: Any]()])
        let keptClearance = makeModel("files8", files: [AppModel.clearanceFile: clearanceGood])
        check("Clearance list file that reads: left alone", "\(keptClearance.clearance.states[.homeDepot]?.siteItems.count ?? 0) item, put aside \(manager.fileExists(atPath: aside("files8", AppModel.clearanceFile).path)), notice \(keptClearance.storageNotice ?? "none")",
              "1 item, put aside false, notice none")

        // What this build writes, the next launch reads.
        let writer = makeModel("files9")
        writer.seedForCheck(stores: [.homeDepot: hdA], leads: (1...4).map(lead), leadsUpdated: .now, watchlist: [watched(1, snapshot: page(1, store: hdA))],
                            history: scans)
        writer.choose(hdB)
        await writer.idleForCheck()
        let reader = makeModel("files9", wipe: false)
        check("this build's own file, read back", "\(describe(reader)), chosen \(reader.pinnedStores[.homeDepot]?.number ?? "nil"), notice \(reader.storageNotice ?? "none")",
              "1 tracked, 3 scans, 4 reports, store 4117, chosen 4117, notice none")
    }

    // MARK: First run with location off

    private static func firstRunCheck() async {
        reset()
        let model = makeModel("first")
        await model.autoRefresh()
        await model.idleForCheck()
        check("first run, no store and no location: the reported pennies are read all the same", "\(model.leads.count) reports, \(counts)", "20 reports, homeDepot 0, lowes 0, pennyCentral 1")
    }

    // MARK: The price a tag-tracked item is saved at

    private static func savedPriceChecks() async {
        func cents(_ value: Int?) -> String { value.map { "\($0)" } ?? "none" }
        let rows: [(String, TagReading, String)] = [
            ("Home Depot, 1¢ worked out from the layout", tag(1, priceCents: 1, inferred: true), "none"),
            ("Home Depot, 1¢ printed on the tag", tag(1, priceCents: 1), "none"),
            ("Home Depot, $18.00 printed", tag(1, priceCents: 1800), "1800"),
            ("Home Depot, $18.00 worked out, not read", tag(1, priceCents: 1800, inferred: true), "none"),
            ("Home Depot, no price read", tag(1, priceCents: nil), "none"),
            ("Lowe's, 2¢ printed (the bottom price)", tag(1, retailer: .lowes, priceCents: 2), "none"),
            ("Lowe's, 1¢ printed", tag(1, retailer: .lowes, priceCents: 1), "none"),
            ("Lowe's, 5¢ printed", tag(1, retailer: .lowes, priceCents: 5), "5"),
        ]
        for (name, reading, expected) in rows {
            check("saved price from a tag: \(name)", cents(AppModel.savedPriceCents(from: reading)), expected)
        }
        reset()
        let model = makeModel("price", begin: false)
        model.seedForCheck(stores: [.homeDepot: hdA], history: [ScanRecord(code: CannedWeb.sku(52), retailer: .homeDepot, snapshot: page(52, store: hdA, priceCents: 1092))])
        let bare = model.track(tag(51, priceCents: 1))
        let known = model.track(tag(52, priceCents: 1, inferred: true))
        check("tracked from a printed 1¢ tag: saved price, and change shown once a page reads $17.98",
              "\(cents(bare?.addedPriceCents)) / \(cents({ var item = bare; item?.snapshot = page(51, store: hdA, priceCents: 1798); return item.flatMap { $0.changeCents(in: TrackLog(id: $0.id)) } }()))", "none / none")
        check("tracked from an unread tag of an item with a page reading: the page's price is the saved price", cents(known?.addedPriceCents), "1092")
    }

    // MARK: A newer page reading speaks for a record in the Clearance list

    private static func mergeChecks() async {
        func describe(_ items: [ProductSnapshot]) -> String {
            items.map { "\($0.isThirdPartyRecord ? "record" : "page") \($0.priceCents ?? -1) beside \($0.matchedRecord?.priceCents.map(String.init) ?? "-")" }.joined(separator: "; ")
        }
        let old = record(61, store: hdA, priceCents: 874, checkedHoursAgo: 48)
        let rows: [(String, [ProductSnapshot], [ProductSnapshot], String)] = [
            ("record checked 2 days ago, store page read 30 minutes ago", [old], [page(61, store: hdA, priceCents: 1, hoursAgo: 0.5)], "page 1 beside 874"),
            ("record checked 10 minutes ago, store page read 30 minutes ago", [record(61, store: hdA, priceCents: 874, checkedHoursAgo: 0.17)], [page(61, store: hdA, priceCents: 1, hoursAgo: 0.5)], "record 874 beside -"),
            ("record with no check time, store page read 30 minutes ago", [record(61, store: hdA, priceCents: 874, checkedHoursAgo: nil)], [page(61, store: hdA, priceCents: 1, hoursAgo: 0.5)], "page 1 beside 874"),
            ("store page read 13 hours ago", [old], [page(61, store: hdA, priceCents: 1, hoursAgo: 13)], "record 874 beside -"),
            ("two page readings: the newer one", [old], [page(61, store: hdA, priceCents: 500, hoursAgo: 6), page(61, store: hdA, priceCents: 1, hoursAgo: 0.5)], "page 1 beside 874"),
            ("page reading of another item", [old], [page(62, store: hdA, priceCents: 1, hoursAgo: 0.5)], "record 874 beside -"),
            ("item already from the retailer's own listing", [page(61, store: hdA, priceCents: 2000, hoursAgo: 1)], [page(61, store: hdA, priceCents: 1, hoursAgo: 0.5)], "page 2000 beside -"),
        ]
        for (name, items, readings, expected) in rows {
            check("clearance list: \(name)", describe(AppModel.withPageReadings(items, readings: readings)), expected)
        }
        // Through the model: a reading held for another store, or a record, is not used.
        reset()
        let model = makeModel("merge", files: [AppModel.clearanceFile: data(["states": ["homeDepot": object(ClearanceState(records: [old], updated: .now, storeNumber: hdA.number))], "filters": [String: Any]()])])
        var elsewhere = page(61, store: hdB, priceCents: 1, hoursAgo: 0.5)
        elsewhere.storeNumber = hdB.number
        model.seedForCheck(stores: [.homeDepot: hdA], leads: [lead(61)], leadsUpdated: .now, leadChecks: [model.checkKey(lead(61), store: hdB): elsewhere])
        check("through the model: a reading made at another store is not used", describe(model.clearanceItems(for: .homeDepot)), "record 874 beside -")
        model.seedForCheck(leadChecks: [model.checkKey(lead(61), store: hdA): page(61, store: hdA, priceCents: 1, hoursAgo: 0.5)])
        check("through the model: a reported penny checked at this store 30 minutes ago", describe(model.clearanceItems(for: .homeDepot)), "page 1 beside 874")
    }

    // MARK: Sample data never touches the user's files

    private static func sampleChecks() async {
        reset()
        var state = ClearanceState(siteItems: [page(9, store: hdA)], updated: .now, storeNumber: hdA.number)
        state.siteRead = .now
        let model = makeModel("sample", files: [AppModel.clearanceFile: data(["states": ["homeDepot": object(state)], "filters": [String: Any]()])])
        model.seedForCheck(stores: [.homeDepot: hdA], leads: [], leadsUpdated: .now, watchlist: [watched(41, snapshot: page(41, store: hdA))],
                           deals: [.homeDepot: DealsState(items: [], updated: .now, storeNumber: hdA.number)])
        model.noteTag(tag(41))
        let files = [AppModel.stateFile, AppModel.trackerFile, AppModel.clearanceFile].map { folder("sample").appending(path: $0) }
        gate.resetLoads()

        // Turning the switch on writes the user's own state one last time. From then on
        // nothing may write to the user's files.
        model.setSampleData(true)
        let before = files.map(digest)
        check("switch on: sample items showing", "sample \(model.isDemo), \(model.watchlist.count) tracked, \(model.leads.count) reports, brand \(model.watchlist.first?.snapshot?.brand ?? "nil")", "sample true, 3 tracked, 5 reports, brand Sample brand")
        // Use it as a user would: track, scan a tag, log a result, refresh, look something up.
        if let deal = model.deals[.homeDepot]?.items.last { model.toggleWatch(DetailItem(lead: nil, snapshot: deal)) }
        model.noteTag(tag(42))
        model.tracker.add(RegisterOutcome(date: .now, retailer: .homeDepot, title: "Sample result", result: .fullPrice, paidCents: 500, bought: 0))
        await model.autoRefresh(userAsked: true)
        await model.refreshDeals(for: .homeDepot)
        await model.refreshClearance(for: .homeDepot)
        await model.refreshLeads()
        model.startRadar(limit: 6)
        _ = await model.lookup("1007733912")
        await model.checkNearbyStores(for: DetailItem(lead: nil, snapshot: model.deals[.homeDepot]?.items.first))
        await model.locationMoved(to: point(32.9))
        await model.idleForCheck()
        try? await Task.sleep(for: .seconds(1))
        check("sample data on: pages loaded by a refresh, the lists, the radar, a lookup, nearby stores and a location fix", "\(gate.loads.count)", "0")
        check("sample data on, after tracking, a tag scan and a register result: the user's three files", "\(zip(files, before).filter { digest($0.0) != $0.1 }.map(\.0.lastPathComponent).joined(separator: ",").nilIfBlank ?? "unchanged") (\(before.count { $0 != "none" }) present)", "unchanged (3 present)")
        let userText = files.compactMap { try? String(contentsOf: $0, encoding: .utf8) }.joined()
        check("sample data on: the user's files hold the user's item and no sample item", "own item \(userText.contains("Check item 41")), sample brand \(userText.contains(DemoData.brand))", "own item true, sample brand false")
        check("sample data on: its own files", "\(digest(folder("sample").appending(path: AppModel.sampleTrackerFile)) != "none") \(digest(folder("sample").appending(path: AppModel.sampleClearanceFile)) != "none")", "true true")
        let relaunched = makeModel("sample", wipe: false, begin: false)
        check("relaunched with the switch still on: opens on sample data", "\(relaunched.isDemo)", "true")

        model.setSampleData(false)
        await model.idleForCheck()
        check("switch off: the user's own items are back", "sample \(model.isDemo), \(model.watchlist.count) tracked (\(model.watchlist.first?.title ?? "nil")), \(model.tracker.tagLog.count) tag, \(model.tracker.outcomes.count) results",
              "sample false, 1 tracked (Check item 41), 1 tag, 0 results")
        check("switch off: the user's tracker and Clearance files are as they were", "\(Array(files.map(digest).dropFirst()) == Array(before.dropFirst()))", "true")
        UserDefaults.standard.set(false, forKey: AppModel.sampleDataKey)

        // The switch turned on while a pass is reading the reported pennies: no further page.
        reset()
        Pace.scale = 0.1
        web.leadPages = 6
        web.leadsPerPage = 50
        let busy = makeModel("sample-pass")
        busy.seedForCheck(stores: [.homeDepot: hdA])
        let pass = Task { await busy.autoRefresh() }
        var waited = 0
        while loads(.pennyCentral) < 2, waited < 500 {
            waited += 1
            try? await Task.sleep(for: .milliseconds(10))
        }
        let atSwitch = gate.loads.count
        busy.setSampleData(true)
        await pass.value
        await busy.idleForCheck()
        try? await Task.sleep(for: .milliseconds(800))
        check("switch on while a pass reads the reported pennies: pages loaded before, and after the switch", "\(atSwitch > 0), \(gate.loads.count - atSwitch)", "true, 0")
        busy.setSampleData(false)
        await busy.idleForCheck()
        UserDefaults.standard.set(false, forKey: AppModel.sampleDataKey)
        Pace.scale = 0.002
    }

    // MARK: Matching a Lowe's store

    private static func lowesChecks() async {
        var unmatched = Store(retailer: .lowes, number: nil, name: "Lowe's Home Improvement", street: "1500 Market Street", city: "Riverton",
                              state: "TX", postalCode: "75000", latitude: 32.86, longitude: -97.3)
        unmatched.website = nil
        let entries = [("2201", "75001"), ("2202", "75002"), ("2203", "75000")]
        func prepare() {
            reset()
            web.directory[.lowes] = entries.map { ["name": "Riverton", "state": "TX", "city": "Riverton", "zip": $0.1, "num": $0.0] }
            web.storeZips = Dictionary(uniqueKeysWithValues: entries.map { ($0.0, $0.1) })
        }
        prepare()
        let model = makeModel("lowes1")
        let identity = try? await model.client(for: .lowes).resolveStore(for: unmatched)
        check("three Lowe's stores in one city: matched by ZIP code", "\(identity?.number ?? "nil"), \(loads(.lowes)) pages (directory and three store pages)", "2203, 4 pages (directory and three store pages)")

        prepare()
        web.checkAfter[.lowes] = 2
        var thrown = "nothing"
        do {
            _ = try await model.client(for: .lowes).resolveStore(for: unmatched)
        } catch {
            thrown = error.localizedDescription
        }
        check("a human check on the second store page: stops there", "\(loads(.lowes)) pages, stopped \(gate.isBlocked(.lowes))", "3 pages, stopped true")
        check("a human check on the second store page: no store is guessed", thrown, gate.message(for: .lowes))
        let chooser = makeModel("lowes2")
        chooser.choose(unmatched)
        await chooser.idleForCheck()
        check("while Lowe's is stopped, choosing that store loads nothing and saves no number", "\(loads(.lowes)) pages, number \(chooser.selected[.lowes]?.number ?? "none")", "3 pages, number none")
    }

    // MARK: The Clearance Finder is read once and nothing is pressed

    private static func finderChecks() async {
        reset()
        let model = makeModel("finder")
        model.seedForCheck(stores: [.homeDepot: hdA])
        let result = try? await model.clearance.finder.fetch(store: hdA, listing: .inStock)
        check("one view of the Clearance Finder: pages loaded, scripts run on it", "\(loads(.pennyCentral)) page, scripts \(Set(web.calls.filter { $0.site == .pennyCentral }.map(\.call)).sorted().joined(separator: ","))", "1 page, scripts finder")
        check("the site has 40 records and the page arrived with 2: what the list says", result?.note ?? "nil", "Showing the first 2 of 40 records. The rest are on PennyCentral's own page.")
        guard let first = result?.items.first else { return }
        let before = loads(.pennyCentral)
        let detailed = await model.recordDetail(for: first)
        check("the user opens one record: its own address is loaded once", "\(loads(.pennyCentral) - before) page, item= \(addresses(.pennyCentral).last?.contains("item=\(first.itemID ?? "?")") ?? false), stock \(detailed?.stock ?? -1), sku \(detailed?.sku ?? "nil")",
              "1 page, item= true, stock 2, sku \(CannedWeb.sku(91))")
        check("still nothing pressed on PennyCentral", "\(web.calls.count { $0.site == .pennyCentral && $0.call == "press" })", "0")
        let again = await model.recordDetail(for: first)
        var ofDetailed: ProductSnapshot?
        if let detailed { ofDetailed = await model.recordDetail(for: detailed) }
        check("the user opens the same record again, and a record already read in full: pages loaded", "\(loads(.pennyCentral) - before) page, again \(again?.stock ?? -1), full \(ofDetailed == nil)", "1 page, again 2, full true")
        gate.report(.pennyCentral)
        let stopped = await model.recordDetail(for: first)
        check("PennyCentral stopped: opening a record loads nothing", "\(loads(.pennyCentral) - before) page, \(stopped == nil)", "1 page, true")
    }

    // MARK: When the Clearance list is read without being asked

    private static func dueChecks() async {
        func state(site: Double?, records: Double?) -> ClearanceState {
            var state = ClearanceState(updated: .now, storeNumber: hdA.number)
            state.siteRead = site.map { Date.now.addingTimeInterval(-$0 * 3600) }
            state.recordsRead = records.map { Date.now.addingTimeInterval(-$0 * 3600) }
            state.updated = Date.now.addingTimeInterval(-(max(site ?? 0, records ?? 0, 0.5)) * 3600)
            return state
        }
        // Last field: which sources an automatic refresh reads ("site records").
        let rows: [(String, ClearanceState?, Set<Site>, Bool, String)] = [
            ("nothing read yet", nil, [], true, "true true"),
            ("both sources read an hour ago", state(site: 1, records: 1), [], false, "false false"),
            ("retailer's listing 4 hours old", state(site: 4, records: 1), [], true, "true false"),
            ("PennyCentral's records 4 hours old", state(site: 1, records: 4), [], true, "false true"),
            ("records 4 hours old, PennyCentral stopped: the fresh listing is left alone", state(site: 1, records: 4), [.pennyCentral], false, "false false"),
            ("listing 4 hours old, PennyCentral stopped", state(site: 4, records: 1), [.pennyCentral], true, "true false"),
            ("listing 4 hours old, Home Depot stopped", state(site: 4, records: 4), [.homeDepot], false, "false false"),
        ]
        for (index, row) in rows.enumerated() {
            reset()
            var files: [String: Data] = [:]
            if let state = row.1 { files[AppModel.clearanceFile] = data(["states": ["homeDepot": object(state)], "filters": [String: Any]()]) }
            let model = makeModel("due\(index)", files: files)
            for site in row.2 { gate.report(site) }
            check("Clearance list read without being asked: \(row.0)", "\(model.clearanceIsDue(for: hdA))", "\(row.3)")
            let parts = model.clearanceDueSources(for: hdA)
            check("  sources read: \(row.0)", "\(parts.site) \(parts.records)", row.4)
        }

        // Through a whole pass: only PennyCentral's records are due, so only they are read.
        reset()
        let recordsOnly = state(site: 1, records: 4)
        let model = makeModel("due-pass", files: [AppModel.clearanceFile: data(["states": ["homeDepot": object(recordsOnly)], "filters": [String: Any]()])])
        model.seedForCheck(stores: [.homeDepot: hdA], leads: [], leadsUpdated: .now,
                           deals: [.homeDepot: DealsState(items: [], updated: .now, storeNumber: hdA.number)])
        let siteItemsBefore = model.clearance.states[.homeDepot]?.siteRead
        await model.autoRefresh(userAsked: true)
        await model.idleForCheck()
        check("pass with only the records due: pages loaded, the listing's reading kept",
              "homeDepot \(loads(.homeDepot)), pennyCentral \(loads(.pennyCentral)), listing kept \(model.clearance.states[.homeDepot]?.siteRead == siteItemsBefore)",
              "homeDepot 0, pennyCentral 2, listing kept true")

        // A human check on the second view (possible pennies) is shown, and the first view's
        // records stay.
        reset()
        web.checkAfter[.pennyCentral] = 1
        let second = makeModel("due-second")
        second.seedForCheck(stores: [.homeDepot: hdA])
        await second.clearance.refresh(store: hdA, client: second.client(for: .homeDepot), readSite: false, readRecords: true)
        check("check on the possible-penny view: stopped, the message shown, the first view's records kept",
              "pennyCentral \(loads(.pennyCentral)), stopped \(gate.isBlocked(.pennyCentral)), message \(second.clearance.recordsError(storeNumber: hdA.number) == ClearanceStore.possiblePennyViewFailed(keptFromBefore: false) + " " + gate.message(for: .pennyCentral)), records \(second.clearance.states[.homeDepot]?.records.isEmpty == false)",
              "pennyCentral 2, stopped true, message true, records true")
        reset()
    }
}
#endif
