#if DEBUG
import SwiftUI

/// Launch hooks for checking the Deals screen, and taking its screenshots, from the command
/// line. Debug builds only. Each is an environment variable; with `simctl launch` prefix the
/// name with `SIMCTL_CHILD_`. They are meant to be used with `PF_DEMO=1`.
///
/// - `PF_DEALS=penny|clearance` opens the screen in that mode without changing the saved choice.
/// - `PF_DEALS_ONLY=tracking|leads|possible` shows only that section of Reported pennies (under
///   the store banner and the switch), so a section that sits below the fold can be seen.
///   `watching`, the section's earlier name, still works.
/// - `PF_DEALS_SCROLL=tracking|leads|possible|list|nearby|sources|footnote` scrolls the list to
///   that part once the data is in. `nearby` is the "At nearby stores" section. `sources` and
///   `footnote` both show the end of the list, where the Clearance sources line sits directly
///   above the footnote.
/// - `PF_CLEARANCE_FILTER=<key>=<value>,...` sets the Clearance filters for both retailers.
///   Keys: `depth` (any, early, middle, late, nearPenny, deepest), `cap` (cents: 500, 1000,
///   2500, 5000, 10000), `age` (any, day, threeDays, week), `source` (all, storeSite, records),
///   `sort` (biggestMarkdown, lowestPrice, biggestSaving, newestCheck, inStockFirst, aisle,
///   strongestSignals),
///   `stock` (1), `penny` (1), `category` (as the source words it), `search` (free text).
///   Example: `PF_CLEARANCE_FILTER=depth=late,stock=1,sort=aisle`.
/// - `PF_CLEARANCE_CHIPS=end` starts the filter chips scrolled to the far end of the row.
/// - `PF_CLEARANCE_STATE=` shows a state the sample data does not contain:
///   `loading` (the reading row), `errors` (every source failing, with a note, items kept),
///   `partial` (PennyCentral's possible-penny view failing on its own, its records read),
///   `failed` (every source failing with nothing held), `unread` (store known, nothing read),
///   `nostore` (store number not matched), `blocked` (the human-check message of each site
///   the list reads, at the top of the list, as when those sites have stopped), `hidden` (adds three invented Home Depot items as
///   its In-Store Clearance listing gives them: two whose clearance price the site does not
///   show, and one it lists without stock at this store, worded as files saved by earlier
///   versions word it), `bottom` (adds invented items at the bottom price: a Home Depot page
///   at 1¢, a Lowe's page at 2¢, a PennyCentral record at 1¢, and a record with no age),
///   `recordcard` (adds an invented item PennyCentral has a record of for this store, which
///   Home Depot's clearance listing has for a nearby store only),
///   `legacy` (the sources footer as for a file saved before each source kept its own
///   reading time: items held, no times).
/// - `PF_DEALS_PANES=1` lays the screen out as on the unfolded iPhone Duo: the list in one
///   pane and the selected item in a second pane below it.
/// - `PF_DEALS_SELECT=watch|lead|possible|clearance` selects the first item of that kind at
///   launch, standing in for a tap: the detail screen is pushed, or shown in the second pane.
enum DealsDebug {
    private static var environment: [String: String] { ProcessInfo.processInfo.environment }

    static var mode: DealsMode? {
        environment["PF_DEALS"].flatMap(DealsMode.init(rawValue:))
    }

    static var only: String? {
        // "watching" was the section's name before it became "Tracking".
        environment["PF_DEALS_ONLY"].map { $0 == "watching" ? "tracking" : $0 }
    }

    static var scrollAnchor: String? { environment["PF_DEALS_SCROLL"] }

    static var state: String? { environment["PF_CLEARANCE_STATE"] }

    static var chipsAtEnd: Bool { environment["PF_CLEARANCE_CHIPS"] == "end" }

    static var forcePanes: Bool { environment["PF_DEALS_PANES"] != nil }

    /// A window the size of the Duo's inner display held upright: wide and tall enough for two
    /// panes, taller than wide, so they stack.
    static let stackedPanes = LayoutContext(size: CGSize(width: 600, height: 900), fold: .flat)

    /// The item `PF_DEALS_SELECT` names, built the way the row's own tap builds it.
    static func selection(in model: AppModel) -> DetailItem? {
        let retailer = model.activeRetailer
        switch environment["PF_DEALS_SELECT"] {
        case "watch":
            guard let entry = model.watchlist.first(where: { $0.retailer == retailer }) else { return nil }
            return DealsScreen.detailItem(for: entry, in: model)
        case "lead":
            return model.rankedLeads.first.map { DetailItem(lead: $0, snapshot: model.check(for: $0)) }
        case "possible":
            return model.clearanceItems(for: .homeDepot).first { $0.possiblePenny == true }
                .map { DetailItem(lead: model.lead(matching: $0), snapshot: $0) }
        case "clearance":
            return model.clearance.filter(for: retailer)
                .apply(to: model.clearanceItems(for: retailer), strength: { model.strength(of: $0).score }).first
                .map { DetailItem(lead: model.lead(matching: $0), snapshot: $0) }
        default:
            return nil
        }
    }

    static var filter: ClearanceFilter? {
        guard let text = environment["PF_CLEARANCE_FILTER"] else { return nil }
        var filter = ClearanceFilter()
        for field in text.split(separator: ",") {
            let pair = field.split(separator: "=", maxSplits: 1).map(String.init)
            guard pair.count == 2 else { continue }
            let value = pair[1]
            switch pair[0] {
            case "depth": filter.depth = ClearanceFilter.Depth(rawValue: value) ?? filter.depth
            case "cap": filter.priceCap = Int(value).flatMap(ClearanceFilter.PriceCap.init(rawValue:)) ?? filter.priceCap
            case "age": filter.freshness = ClearanceFilter.Freshness(rawValue: value) ?? filter.freshness
            case "source": filter.source = ClearanceFilter.Source(rawValue: value) ?? filter.source
            case "sort": filter.sort = ClearanceFilter.Sort(rawValue: value) ?? filter.sort
            case "stock": filter.inStockOnly = value == "1"
            case "penny": filter.possiblePennyOnly = value == "1"
            case "category": filter.category = value
            case "search": filter.search = value
            default: break
            }
        }
        return filter
    }

    /// Applies the hooks that change what the model holds. Safe to call on every appearance.
    static func apply(to model: AppModel) async {
        if let filter {
            for retailer in Retailer.allCases { model.clearance.setFilter(filter, for: retailer) }
        }
        // The sample data arrives a moment after launch; wait for it.
        for _ in 0..<40 where DemoData.isRequested && model.clearance.states[.homeDepot] == nil {
            try? await Task.sleep(for: .milliseconds(100))
        }
        var states = model.clearance.states
        switch state {
        case "hidden":
            // The sample data has hidden-price items of its own; these three are added once.
            guard var home = states[.homeDepot], !home.siteItems.contains(where: { $0.itemID == "399001201" }) else { return }
            home.siteItems = hiddenPriceItems(storeNumber: home.storeNumber) + home.siteItems
            states[.homeDepot] = home
        case "bottom":
            guard var home = states[.homeDepot], var lowes = states[.lowes],
                  !home.siteItems.contains(where: { $0.itemID == "399001301" }) else { return }
            let items = bottomPriceItems(home: home.storeNumber, lowes: lowes.storeNumber)
            home.siteItems = items.homeSite + home.siteItems
            home.records = items.homeRecords + home.records
            lowes.siteItems = items.lowesSite + lowes.siteItems
            states[.homeDepot] = home
            states[.lowes] = lowes
        case "recordcard":
            // Home Depot's clearance listing has a record's item, for a nearby store only.
            guard var home = states[.homeDepot], !home.siteItems.contains(where: { $0.itemID == "399001401" }) else { return }
            var record = ProductSnapshot(retailer: .homeDepot, title: "Patio Umbrella Base, 50 lb., Black (Record + Nearby Card)")
            record.storeNumber = home.storeNumber
            record.itemID = "399001401"
            record.priceCents = 1247
            record.wasCents = 4988
            record.stock = 2
            record.aisle = "58"
            record.bay = "003"
            record.clearanceFlag = true
            record.sourceName = ClearanceFinderService.sourceName
            record.checkedText = "Updated 2 days ago"
            record.checkedAt = Date.now.addingTimeInterval(-2 * 86_400)
            record.fetchedAt = Date.now.addingTimeInterval(-20 * 60)
            var card = ProductSnapshot(retailer: .homeDepot, title: "Patio Umbrella Base, 50 lb., Black")
            card.storeNumber = home.storeNumber
            card.itemID = "399001401"
            card.priceCents = 4988
            card.stockNote = "Pickup Nearby: 1 in stock at Lakeside"
            card.clearanceFlag = false
            card.notes = [RetailerClient.clearanceNearbyNote]
            card.fetchedAt = Date.now.addingTimeInterval(-20 * 60)
            home.siteItems = [card] + home.siteItems
            home.records = [record] + home.records
            states[.homeDepot] = home
        default:
            return
        }
        model.clearance.applyDemo(states)
    }

    /// Invented items at the bottom price, one for each kind of evidence, to check that each is
    /// worded as what it is: a Home Depot page showing 1¢, a Lowe's page showing 2¢, a
    /// PennyCentral record of 1¢, and a record that carries no age at all.
    private static func bottomPriceItems(home: String?, lowes: String?)
        -> (homeSite: [ProductSnapshot], homeRecords: [ProductSnapshot], lowesSite: [ProductSnapshot]) {
        func item(_ retailer: Retailer, _ title: String, id: String, price: Int, was: Int, store: String?) -> ProductSnapshot {
            var snapshot = ProductSnapshot(retailer: retailer, title: title)
            snapshot.storeNumber = store
            snapshot.itemID = id
            snapshot.priceCents = price
            snapshot.wasCents = was
            snapshot.stock = 1
            snapshot.clearanceFlag = true
            snapshot.fetchedAt = Date.now.addingTimeInterval(-20 * 60)
            return snapshot
        }
        var record = item(.homeDepot, "Solar Stake Light, Bronze (Record)", id: "399001302", price: 1, was: 1297, store: home)
        record.sourceName = ClearanceFinderService.sourceName
        record.checkedText = "Updated 3 days ago"
        record.checkedAt = Date.now.addingTimeInterval(-3 * 86_400)
        var undated = item(.homeDepot, "Cabinet Pull, 3 in., Chrome (Undated Record)", id: "399001303", price: 148, was: 498, store: home)
        undated.sourceName = ClearanceFinderService.sourceName
        undated.stock = nil
        undated.stockNote = "In stock"
        return (
            homeSite: [item(.homeDepot, "Ceramic Tile Sample, Gray (Page)", id: "399001301", price: 1, was: 398, store: home)],
            homeRecords: [record, undated],
            lowesSite: [item(.lowes, "Wall Plate, 1-Gang, White (Page)", id: "5990013", price: 2, was: 248, store: lowes)]
        )
    }

    /// Two invented items as Home Depot's in-store clearance listing gives them: a count on
    /// hand and the online price, with the store's clearance price left to the shelf tag.
    private static func hiddenPriceItems(storeNumber: String?) -> [ProductSnapshot] {
        func item(_ title: String, id: String, price: Int, was: Int?, stock: Int?, note: String?, category: String,
                  here: Bool = true) -> ProductSnapshot {
            var snapshot = ProductSnapshot(retailer: .homeDepot, title: title)
            snapshot.storeNumber = storeNumber
            snapshot.itemID = id
            snapshot.priceCents = price
            snapshot.wasCents = was
            snapshot.stock = stock
            snapshot.stockNote = note
            snapshot.clearanceFlag = here
            snapshot.category = category
            snapshot.notes = here ? [RetailerClient.hiddenClearancePriceNote] : [RetailerClient.clearanceNearbyNote]
            snapshot.fetchedAt = Date.now.addingTimeInterval(-20 * 60)
            return snapshot
        }
        return [
            item("24 in. Bathroom Vanity with Cultured Marble Top, White", id: "399001201", price: 24900, was: 32900,
                 stock: 4, note: nil, category: "Bath"),
            item("6 ft. Fiberglass Step Ladder, 250 lb. Load Capacity", id: "399001202", price: 8997, was: nil,
                 stock: nil, note: "Limited stock", category: "Tool Storage"),
            // On the listing because a nearby store has it on clearance; none shown here.
            item("Cordless Leaf Blower, 40V, Tool Only", id: "399001203", price: 11900, was: 14900,
                 stock: nil, note: "Pickup Nearby: 1 in stock at Lakeside", category: "Outdoor Power Equipment", here: false),
        ]
    }

    /// Stand-in failure text for `PF_CLEARANCE_STATE=errors`.
    static let sampleError = "The page didn't load. Check your connection and try again."
    static let sampleNote = "PennyCentral lists 86 items for this store. The first 24 are shown."
}
#endif
