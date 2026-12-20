import SwiftUI
import UIKit

/// Built-in sample data, for seeing how the app works without reading any site.
///
/// Shown when the Stores tab's "Show sample data" switch is on, or when a debug build is
/// launched with `PF_DEMO=1`. Every product, number and price below is invented, no title
/// names a real brand, and every item carries the brand "Sample brand" so it cannot be taken
/// for a real listing. Nothing is fetched, and nothing is written to the user's own files:
/// the sample tracker and Clearance list live in files of their own (`AppModel.sampleTrackerFile`,
/// `AppModel.sampleClearanceFile`). A "Sample data" marker stays on every tab (`RootView`).
///
/// The Home Depot clearance list holds one of each kind of evidence without any other hook:
/// markdown-listing items with a page price, PennyCentral records (two flagged as possible
/// pennies), an in-store clearance item whose clearance price the site does not show, one of
/// those matched to a PennyCentral record, and an item only a nearby store has.
enum DemoData {
    #if DEBUG
    /// A debug build was launched with `PF_DEMO=1`.
    static var isRequested: Bool {
        ProcessInfo.processInfo.environment["PF_DEMO"] != nil
    }
    #endif

    struct State {
        var activeRetailer: Retailer
        var selected: [Retailer: Store]
        var nearby: [Retailer: [Store]]
        var deals: [Retailer: DealsState]
        var leads: [PennyLead]
        var leadChecks: [String: ProductSnapshot]
        var watchlist: [WatchedItem]
        var history: [ScanRecord]
        var latestTag: TagReading?
        var updated: Date
    }

    private struct Product {
        var title: String
        var symbol: String
        var hue: Double
        var sku: String
        var upc: String
        var model: String
        var category: String
        var wasCents: Int
        var aisle: String
        var bay: String
    }

    private static let products: [Product] = [
        Product(title: "18V Cordless Drill/Driver Kit with 2 Batteries", symbol: "wrench.and.screwdriver.fill", hue: 0.07, sku: "1009114207", upc: "840011200017", model: "DD18-2K", category: "Power Tools", wasCents: 12900, aisle: "12", bay: "011"),
        Product(title: "13 in. LED Flush Mount Ceiling Light, Brushed Nickel", symbol: "lightbulb.fill", hue: 0.14, sku: "1008620455", upc: "840011200024", model: "FM13-BN", category: "Lighting", wasCents: 3997, aisle: "44", bay: "007"),
        Product(title: "Smart Programmable Thermostat, 7-Day", symbol: "thermometer.medium", hue: 0.55, sku: "1007733912", upc: "840011200031", model: "TH7-W", category: "Heating & Cooling", wasCents: 7900, aisle: "32", bay: "001"),
        Product(title: "5 Gal. Wet/Dry Shop Vacuum, 4.5 Peak HP", symbol: "tornado", hue: 0.0, sku: "1006981340", upc: "840011200048", model: "WD5-45", category: "Power Tools", wasCents: 6497, aisle: "10", bay: "019"),
        Product(title: "48 ft. Outdoor String Lights, 24 Bulbs", symbol: "sparkles", hue: 0.11, sku: "1010255781", upc: "840011200055", model: "SL48-24", category: "Outdoor Lighting", wasCents: 4498, aisle: "51", bay: "001"),
        Product(title: "Single-Handle Bathroom Faucet, Matte Black", symbol: "drop.fill", hue: 0.58, sku: "1005402268", upc: "840011200062", model: "BF1-MB", category: "Bath", wasCents: 8900, aisle: "27", bay: "014"),
        Product(title: "16 in. Ceramic Planter, Lake Blue", symbol: "leaf.fill", hue: 0.36, sku: "1009870133", upc: "840011200079", model: "CP16-LB", category: "Garden", wasCents: 3497, aisle: "54", bay: "001"),
        Product(title: "Keyed Entry Deadbolt, Satin Nickel (2-Pack)", symbol: "lock.fill", hue: 0.75, sku: "1004417690", upc: "840011200086", model: "DB2-SN", category: "Hardware", wasCents: 4368, aisle: "14", bay: "017"),
        Product(title: "Folding Workbench, 550 lb. Capacity", symbol: "hammer.fill", hue: 0.04, sku: "1008033519", upc: "840011200093", model: "WB-550", category: "Tool Storage", wasCents: 5997, aisle: "11", bay: "004"),
        Product(title: "9 in. Paint Roller Kit, 6-Piece", symbol: "paintbrush.fill", hue: 0.9, sku: "514706", upc: "840011200109", model: "PR9-6", category: "Paint", wasCents: 1798, aisle: "46", bay: "013"),
        Product(title: "52 in. Ceiling Fan with Light, Walnut", symbol: "fan.fill", hue: 0.08, sku: "1010663402", upc: "840011200116", model: "CF52-W", category: "Lighting", wasCents: 14900, aisle: "43", bay: "009"),
        Product(title: "Landscape Path Light, Low Voltage (4-Pack)", symbol: "light.beacon.max.fill", hue: 0.3, sku: "1009581276", upc: "840011200123", model: "PL4-LV", category: "Outdoor Lighting", wasCents: 5988, aisle: "51", bay: "006"),
        // Only on the in-store clearance listing (see `listed`).
        Product(title: "30 in. Bath Vanity with Top, Dove Gray", symbol: "cabinet.fill", hue: 0.62, sku: "1011420066", upc: "840011200130", model: "BV30-DG", category: "Bath", wasCents: 24900, aisle: "28", bay: "003"),
        Product(title: "2-Burner Tabletop Gas Grill, Black", symbol: "flame.fill", hue: 0.02, sku: "1010937154", upc: "840011200154", model: "TG2-BK", category: "Outdoor Cooking", wasCents: 11900, aisle: "56", bay: "010"),
    ]

    /// The brand on every sample item: plainly not a real one.
    static let brand = "Sample brand"

    /// What a search of the store's site turns up in the sample: items that are on none of
    /// the sample lists. The shelf is where the item is kept, which a results card does not
    /// show (see `siteFinds`).
    private static let siteProducts: [Product] = [
        Product(title: "4 ft. LED Linkable Shop Light, 5000 Lumens", symbol: "light.panel.fill", hue: 0.13, sku: "1012200418", upc: "840011200208", model: "SL4-5K", category: "Lighting", wasCents: 3997, aisle: "43", bay: "014"),
        Product(title: "Solar LED Path Light, Bronze (6-Pack)", symbol: "sun.max.fill", hue: 0.16, sku: "1012200525", upc: "840011200215", model: "SP6-BZ", category: "Outdoor Lighting", wasCents: 3497, aisle: "51", bay: "008"),
        Product(title: "20V Brushless Impact Driver (Tool Only)", symbol: "bolt.fill", hue: 0.05, sku: "1012200632", upc: "840011200222", model: "ID20-B", category: "Power Tools", wasCents: 9900, aisle: "12", bay: "011"),
        Product(title: "40 in. Oscillating Tower Fan with Remote", symbol: "wind", hue: 0.52, sku: "1012200749", upc: "840011200239", model: "TF40-R", category: "Heating & Cooling", wasCents: 6998, aisle: "38", bay: "002"),
        Product(title: "Pull-Down Kitchen Faucet, Stainless Steel", symbol: "spigot.fill", hue: 0.6, sku: "1012200856", upc: "840011200246", model: "KF-PD-SS", category: "Kitchen", wasCents: 15900, aisle: "30", bay: "007"),
    ]

    /// The sample store's site searched for some words: the sample's site-only items whose
    /// name or department has one of them, as a results card gives them (a web ID and a
    /// model, the online price, this store's stock, and no SKU or shelf). The first that
    /// matches is one the store shows none of.
    static func siteFinds(matching words: String, at store: Store) -> [ProductSnapshot] {
        let wanted = words.lowercased().split { !$0.isLetter && !$0.isNumber }.map { AssistantCatalog.stem(String($0)) }.filter { $0.count > 1 }
        let matches = siteProducts.filter { product in
            let text = "\(product.title) \(product.category)".lowercased()
            return wanted.contains { text.contains($0) }
        }
        return matches.enumerated().map { at, product in
            var card = listed(product, store: store, onlineCents: product.wasCents, stock: at == 0 ? nil : 2 + at)
            card.fetchedAt = .now
            if at == 0 {
                card.clearanceFlag = false
                card.stockNote = "Pickup: Unavailable at \(store.city)"
                card.notes = [RetailerClient.clearanceNearbyNote]
            }
            return card
        }
    }

    /// Draws a plain tile for a product, so sample rows have a picture without using anyone's.
    private static func image(for product: Product) -> URL? {
        let directory = URL.cachesDirectory.appending(path: "demo-images")
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appending(path: "\(product.sku).png")
        if FileManager.default.fileExists(atPath: url.path) { return url }
        let size = CGSize(width: 240, height: 240)
        let png = UIGraphicsImageRenderer(size: size).pngData { context in
            UIColor(hue: product.hue, saturation: 0.16, brightness: 0.97, alpha: 1).setFill()
            context.fill(CGRect(origin: .zero, size: size))
            let configuration = UIImage.SymbolConfiguration(pointSize: 110, weight: .regular)
            let tint = UIColor(hue: product.hue, saturation: 0.62, brightness: 0.62, alpha: 1)
            if let symbol = UIImage(systemName: product.symbol, withConfiguration: configuration)?
                .withTintColor(tint, renderingMode: .alwaysOriginal) {
                let origin = CGPoint(x: (size.width - symbol.size.width) / 2, y: (size.height - symbol.size.height) / 2)
                symbol.draw(at: origin)
            }
        }
        try? png.write(to: url)
        return url
    }

    private static func ago(days: Double = 0, hours: Double = 0) -> Date {
        Date.now.addingTimeInterval(-(days * 86_400 + hours * 3_600))
    }

    private static func snapshot(_ product: Product, store: Store, priceCents: Int?, stock: Int? = nil,
                                 stockNote: String? = nil, clearance: Bool = true, hoursAgo: Double = 1) -> ProductSnapshot {
        var snapshot = ProductSnapshot(retailer: store.retailer, title: product.title)
        snapshot.storeNumber = store.number
        snapshot.storeName = store.city
        snapshot.storeState = store.state
        snapshot.brand = brand
        snapshot.itemID = "3" + product.sku.suffix(8)
        snapshot.sku = product.sku
        snapshot.model = product.model
        snapshot.upc = product.upc
        snapshot.priceCents = priceCents
        snapshot.wasCents = product.wasCents
        snapshot.stock = stock
        snapshot.stockNote = stockNote
        snapshot.aisle = product.aisle
        snapshot.bay = product.bay
        snapshot.clearanceFlag = clearance
        snapshot.imageURL = image(for: product)
        snapshot.fetchedAt = ago(hours: hoursAgo)
        snapshot.category = product.category
        return snapshot
    }

    private static func record(_ product: Product, store: Store, priceCents: Int, stock: Int?, possiblePenny: Bool,
                               daysAgo: Double, text: String) -> ProductSnapshot {
        var snapshot = snapshot(product, store: store, priceCents: priceCents, stock: stock)
        snapshot.sourceName = ClearanceFinderService.sourceName
        snapshot.possiblePenny = possiblePenny
        snapshot.checkedAt = ago(days: daysAgo)
        snapshot.checkedText = text
        snapshot.fetchedAt = ago(hours: 1)
        return snapshot
    }

    /// An item as Home Depot's In-Store Clearance listing gives it: a web ID and a model but no
    /// SKU, UPC or shelf location, and only the online price.
    /// - Parameter nearby: Set for an item the listing shows with stock at another store only
    ///   ("3 at Lakeside (6.2 mi)"); the card then does not mark it clearance at this store.
    private static func listed(_ product: Product, store: Store, onlineCents: Int, stock: Int?, nearby: String? = nil) -> ProductSnapshot {
        var snapshot = snapshot(product, store: store, priceCents: onlineCents, stock: stock, clearance: nearby == nil, hoursAgo: 0.4)
        snapshot.sku = nil
        snapshot.upc = nil
        snapshot.aisle = nil
        snapshot.bay = nil
        snapshot.wasCents = nil
        if let nearby {
            snapshot.stockNote = RetailerClient.nearbyOnlyPrefix + nearby
            snapshot.notes = [RetailerClient.clearanceNearbyNote]
        } else {
            snapshot.notes = [RetailerClient.hiddenClearancePriceNote]
        }
        return snapshot
    }

    private static func tag(_ product: Product, store: Store, priceCents: Int?, tagDaysAgo: Int, capturedDaysAgo: Double,
                            color: TagColor = .yellow, saysClearance: Bool = true, inferredPenny: Bool = false) -> TagReading {
        var reading = TagReading(
            retailer: store.retailer, capturedAt: ago(days: capturedDaysAgo),
            color: color, colorConfidence: 0.93,
            paperRGB: color == .white ? [0.97, 0.97, 0.95] : [0.96, 0.85, 0.08],
            title: product.title.uppercased(), priceCents: priceCents, wasCents: product.wasCents,
            tagDate: Calendar.current.date(byAdding: .day, value: -tagDaysAgo, to: Calendar.current.startOfDay(for: .now)),
            sku: product.sku, upc: product.upc, model: product.model, aisle: product.aisle, bay: product.bay,
            saysClearance: saysClearance, barcode: "9807" + product.sku,
            lines: [product.title.uppercased(), "WAS", "\(product.sku.prefix(4))-\(product.sku.dropFirst(4).prefix(3))-\(product.sku.suffix(3))", product.model, "AISLE BAY", "\(product.aisle) \(product.bay)"],
            storeNumber: store.number, hasWasMarker: true, priceIsInferred: inferredPenny
        )
        reading.kind = TagRules.kind(of: reading)
        return reading
    }

    /// Fills the model, the clearance list and the tracker with the sample state.
    static func load(into model: AppModel) {
        let home = Store(retailer: .homeDepot, number: "4102", name: "The Home Depot", street: "2100 Market Street",
                         city: "Riverton", state: "TX", postalCode: "75000", latitude: 32.9, longitude: -97.3)
        let second = Store(retailer: .homeDepot, number: "4117", name: "The Home Depot", street: "880 Lakeside Parkway",
                           city: "Lakeside", state: "TX", postalCode: "75010", latitude: 32.97, longitude: -97.21)
        let third = Store(retailer: .homeDepot, number: "4133", name: "The Home Depot", street: "45 Orchard Road",
                          city: "Mill Creek", state: "TX", postalCode: "75021", latitude: 32.81, longitude: -97.4)
        let lowes = Store(retailer: .lowes, number: "2205", name: "Lowe's Home Improvement", street: "1500 Market Street",
                          city: "Riverton", state: "TX", postalCode: "75000", latitude: 32.91, longitude: -97.31)
        let p = products

        // Home Depot's own markdown listing for the store.
        let listing: [ProductSnapshot] = [
            snapshot(p[2], store: home, priceCents: 1600, stock: 3, hoursAgo: 0.4),
            snapshot(p[5], store: home, priceCents: 2225, stock: 2, hoursAgo: 0.4),
            snapshot(p[3], store: home, priceCents: 2598, stock: 6, hoursAgo: 0.4),
            snapshot(p[10], store: home, priceCents: 7450, stock: 4, hoursAgo: 0.4),
            snapshot(p[8], store: home, priceCents: 4198, stock: 9, hoursAgo: 0.4),
            snapshot(p[0], store: home, priceCents: 9675, stock: 12, hoursAgo: 0.4),
        ]
        // PennyCentral-style records for the same store.
        let records: [ProductSnapshot] = [
            record(p[6], store: home, priceCents: 874, stock: 2, possiblePenny: true, daysAgo: 2, text: "Updated 2 days ago"),
            record(p[4], store: home, priceCents: 1124, stock: 0, possiblePenny: true, daysAgo: 4, text: "Updated 4 days ago"),
            record(p[7], store: home, priceCents: 1092, stock: 5, possiblePenny: false, daysAgo: 1, text: "Updated yesterday"),
            record(p[11], store: home, priceCents: 2994, stock: 7, possiblePenny: false, daysAgo: 0.3, text: "Updated 7 hours ago"),
            record(p[2], store: home, priceCents: 1600, stock: 3, possiblePenny: false, daysAgo: 1, text: "Updated yesterday"),
            record(p[9], store: home, priceCents: 450, stock: 11, possiblePenny: false, daysAgo: 6, text: "Updated 6 days ago"),
        ]

        // Home Depot's In-Store Clearance listing for the store. It shows the count on hand and
        // the online price, never the clearance price, and it also covers nearby stores.
        let site: [ProductSnapshot] = [
            listed(p[12], store: home, onlineCents: 24900, stock: 4),
            // The same item as a PennyCentral record above: the page stands, the record beside it.
            listed(p[7], store: home, onlineCents: 4368, stock: 5),
            listed(p[13], store: home, onlineCents: 11900, stock: nil, nearby: "3 at Lakeside (6.2 mi)"),
        ]

        // Community penny reports, and what the store's page shows for the ones checked.
        func lead(_ product: Product, reports: Int, states: [String: Int], seen: String, daysAgo: Double) -> PennyLead {
            PennyLead(retailer: .homeDepot, sku: product.sku, itemID: "3" + product.sku.suffix(8), title: product.title,
                      pennyCents: 1, originalCents: product.wasCents, brand: brand, reports: reports,
                      states: states.sorted { $0.value > $1.value }.map(\.key), stateReports: states,
                      stateCount: states.count, lastSeen: seen, lastSeenDate: ago(days: daysAgo),
                      imageURL: image(for: product), sourceName: PennyListService.sourceName, sourceURL: nil)
        }
        let leads = [
            lead(p[4], reports: 41, states: ["TX": 9, "FL": 7, "GA": 5, "OH": 4], seen: "Today", daysAgo: 0.2),
            lead(p[6], reports: 23, states: ["TX": 4, "CA": 6, "AZ": 3], seen: "Yesterday", daysAgo: 1),
            lead(p[9], reports: 12, states: ["NC": 5, "TX": 2], seen: "3 days ago", daysAgo: 3),
            lead(p[11], reports: 7, states: ["FL": 4, "AL": 2], seen: "5 days ago", daysAgo: 5),
            lead(p[1], reports: 3, states: ["MI": 2], seen: "6 days ago", daysAgo: 6),
        ]
        var checks: [String: ProductSnapshot] = [:]
        checks[model.checkKey(leads[0], store: home)] = snapshot(p[4], store: home, priceCents: 4498, stockNote: "Not available in store", clearance: false, hoursAgo: 2)
        checks[model.checkKey(leads[1], store: home)] = snapshot(p[6], store: home, priceCents: 874, stock: 2, hoursAgo: 2)
        checks[model.checkKey(leads[2], store: home)] = snapshot(p[9], store: home, priceCents: 1798, stock: 0, clearance: false, hoursAgo: 3)

        // Items being tracked.
        func watched(_ product: Product, snapshot: ProductSnapshot, addedDaysAgo: Double, addedPrice: Int) -> WatchedItem {
            WatchedItem(retailer: .homeDepot, code: product.sku, pageID: snapshot.itemID, title: product.title,
                        imageURL: image(for: product), added: ago(days: addedDaysAgo), addedPriceCents: addedPrice, snapshot: snapshot)
        }
        let watchlist = [
            watched(p[2], snapshot: listing[0], addedDaysAgo: 58, addedPrice: 5900),
            watched(p[6], snapshot: checks[model.checkKey(leads[1], store: home)]!, addedDaysAgo: 30, addedPrice: 1749),
            watched(p[5], snapshot: listing[1], addedDaysAgo: 12, addedPrice: 4450),
        ]

        let scanned = [
            ScanRecord(code: p[2].upc, retailer: .homeDepot, date: ago(hours: 0.2), snapshot: listing[0]),
            ScanRecord(code: p[0].upc, retailer: .homeDepot, date: ago(days: 1), snapshot: listing[5]),
            ScanRecord(code: p[7].sku, retailer: .homeDepot, date: ago(days: 2),
                       snapshot: snapshot(p[7], store: home, priceCents: 1092, stock: 5, hoursAgo: 48)),
        ]

        // Lowe's: clearance only.
        var lowesItems: [ProductSnapshot] = []
        for (index, cut) in [(1, 0.75), (8, 0.5), (3, 0.5), (10, 0.3), (0, 0.25)].enumerated() {
            let product = p[cut.0]
            var item = snapshot(product, store: lowes, priceCents: Int((Double(product.wasCents) * (1 - cut.1)).rounded()),
                                stock: 2 + index * 2, hoursAgo: 0.6)
            item.sku = String(700_000 + index * 4_513)
            lowesItems.append(item)
        }

        let latestTag = tag(p[2], store: home, priceCents: 1600, tagDaysAgo: 64, capturedDaysAgo: 0.01)

        var retailer = Retailer.homeDepot
        #if DEBUG
        // Debug builds can open the sample data on Lowe's (`PF_RETAILER=lowes`).
        if ProcessInfo.processInfo.environment["PF_RETAILER"] == "lowes" { retailer = .lowes }
        #endif
        model.applyDemo(State(
            activeRetailer: retailer,
            selected: [.homeDepot: home, .lowes: lowes],
            nearby: [.homeDepot: [home, second, third], .lowes: [lowes]],
            deals: [
                .homeDepot: DealsState(items: listing, updated: ago(hours: 0.4), storeNumber: home.number),
                .lowes: DealsState(items: lowesItems, updated: ago(hours: 0.6), storeNumber: lowes.number),
            ],
            leads: leads, leadChecks: checks, watchlist: watchlist, history: scanned,
            latestTag: latestTag, updated: ago(hours: 1)
        ))
        model.applyDemoClearance([
            .homeDepot: ClearanceState(siteItems: site, records: records, recordsTotal: 86, updated: ago(hours: 0.4),
                                       storeNumber: home.number, siteRead: ago(hours: 0.4), recordsRead: ago(hours: 0.4)),
            .lowes: ClearanceState(updated: ago(hours: 0.6), storeNumber: lowes.number, siteRead: ago(hours: 0.6)),
        ])

        // The tracker: price history, shelf tags and register results.
        let tracker = model.tracker
        let thermostat = watchlist[0].id
        for (days, price) in [(58.0, 5900), (44, 4900), (30, 3200), (16, 2500), (3, 1600)] {
            tracker.record(PriceObservation(date: ago(days: days), source: .site, priceCents: price, wasCents: p[2].wasCents,
                                            stock: days > 20 ? 6 : 3, storeNumber: home.number), for: thermostat)
        }
        tracker.attach(tag(p[2], store: home, priceCents: 3200, tagDaysAgo: 64, capturedDaysAgo: 30), to: thermostat)
        tracker.noteTag(latestTag)
        tracker.attach(latestTag, to: thermostat)
        tracker.toggle(.oldPackaging, for: thermostat)
        tracker.setNote("Two left on the shelf, one more in the overhead above bay 001.", for: thermostat)

        let planter = watchlist[1].id
        for (days, price) in [(30.0, 1749), (15, 874)] {
            tracker.record(PriceObservation(date: ago(days: days), source: .site, priceCents: price, wasCents: p[6].wasCents,
                                            stock: 2, storeNumber: home.number), for: planter)
        }
        let planterTag = tag(p[6], store: home, priceCents: 874, tagDaysAgo: 85, capturedDaysAgo: 4)
        tracker.noteTag(planterTag)
        tracker.attach(planterTag, to: planter)
        tracker.toggle(.outOfPlace, for: planter)
        tracker.toggle(.familyPennied, for: planter)

        let faucet = watchlist[2].id
        for (days, price) in [(12.0, 4450), (2, 2225)] {
            tracker.record(PriceObservation(date: ago(days: days), source: .site, priceCents: price, wasCents: p[5].wasCents,
                                            stock: 2, storeNumber: home.number), for: faucet)
        }
        tracker.markViewed(thermostat)
        tracker.markViewed(planter)

        tracker.noteTag(tag(p[9], store: home, priceCents: 1, tagDaysAgo: 97, capturedDaysAgo: 6, color: .white, inferredPenny: true))
        tracker.noteTag(tag(p[0], store: home, priceCents: 9675, tagDaysAgo: 9, capturedDaysAgo: 8))

        func outcome(_ product: Product, _ result: RegisterOutcome.Result, paid: Int?, bought: Int, left: Int?,
                     place: FoundPlace, daysAgo: Double, itemID: String? = nil, note: String = "") -> RegisterOutcome {
            RegisterOutcome(date: ago(days: daysAgo), retailer: .homeDepot, itemID: itemID, title: product.title,
                            sku: product.sku, upc: product.upc, result: result, paidCents: paid, bought: bought,
                            leftBehind: left, place: place, note: note, storeNumber: home.number, storeName: home.city)
        }
        tracker.add(outcome(p[1], .fullPrice, paid: 3997, bought: 0, left: nil, place: .homeShelf, daysAgo: 21,
                            note: "Newer box, different UPC from the tag."))
        tracker.add(outcome(p[7], .clearancePrice, paid: 1092, bought: 0, left: 5, place: .clearanceSection, daysAgo: 12))
        tracker.add(outcome(p[11], .stopSale, paid: nil, bought: 0, left: nil, place: .endcap, daysAgo: 9))
        tracker.add(outcome(p[9], .penny, paid: 1, bought: 3, left: 0, place: .topStock, daysAgo: 6,
                            note: "Above bay 013, behind the new rollers."))
        tracker.add(outcome(p[4], .penny, paid: 1, bought: 2, left: 1, place: .behindNewStock, daysAgo: 2))

        // The store's own map of its aisles, as the app keeps one for a real store.
        model.shelves.keep(sampleMap(for: home), retailer: .homeDepot)

        #if DEBUG
        // `PF_CLEARANCE_CHECK=1` prints the clearance rule table (see `ClearanceRuleChecks`).
        if ClearanceRuleChecks.isRequested {
            Task { await ClearanceRuleChecks.run(model: model) }
        }
        #endif
    }

    /// What the sample store keeps in each aisle. It agrees with the aisles the sample items
    /// are in.
    private static let sampleAisles: [(number: Int, name: String)] = [
        (8, "FASTENERS"), (9, "HAND TOOLS"), (10, "PORTABLE POWER"), (11, "TOOL STORAGE"), (12, "PORTABLE POWER"),
        (13, "BUILDER'S HARDWARE"), (14, "DOOR LOCKS"), (15, "LADDERS"), (26, "PIPE AND FITTINGS"), (27, "FAUCETS"),
        (28, "VANITIES"), (29, "FIXTURES"), (30, "IN STOCK KITCHEN"), (31, "WATER HEATERS"), (32, "THERMOSTATS/AIR FILTERS"),
        (38, "AIR CIRCULATION"), (42, "LIGHT BULBS"), (43, "CEILING FANS/SHOP LIGHTS"), (44, "INTERIOR LIGHTING"),
        (45, "APPLICATORS"), (46, "INTERIOR PAINT"), (47, "EXTERIOR PAINT/STAIN"), (50, "WIRING DEVICES"),
        (51, "OUTDOOR LIGHTING"), (52, "EXT CORD/WORKLIGHT/SURGE"), (54, "PLANTERS"), (55, "SOILS AND AMENDMENTS"),
        (56, "BBQ GRILL"), (57, "PATIO FURNITURE"),
    ]

    /// An invented map for the sample store, drawn the way a store's site draws its own: a
    /// rack for each aisle, with its number and what it holds.
    static func sampleMap(for store: Store) -> StoreFloorMap {
        let perRow = 10
        var shapes = ""
        for (index, aisle) in sampleAisles.enumerated() {
            let x = 24 + (index % perRow) * 40, y = 34 + (index / perRow) * 172
            shapes += """
            <g class="aisle aisle-\(aisle.number)" style="fill: rgb(249, 249, 249); stroke: rgb(204, 204, 204); stroke-width: 0.5;">\
            <rect class="rack" x="\(x)" y="\(y)" width="9" height="140"></rect>\
            <text class="aisle-number" x="\(x)" y="\(y - 5)" style="font-size: 9px; font-family: sans-serif; fill: rgb(249, 99, 2); stroke: none;">\(aisle.number)</text>\
            <text class="aisle-name" x="\(x + 13)" y="\(y + 2)" transform="rotate(90,\(x + 13),\(y + 2))" style="font-size: 6px; font-family: sans-serif; fill: rgb(119, 119, 119); stroke: none;">\(aisle.name)</text>\
            </g>
            """
        }
        let rows = (sampleAisles.count + perRow - 1) / perRow
        return StoreFloorMap(
            storeNumber: store.number ?? "",
            aisles: sampleAisles.map { StoreFloorMap.Aisle(number: String($0.number), names: [$0.name]) },
            readAt: Date.now.addingTimeInterval(-3 * 86_400),
            drawing: StoreFloorMap.Drawing(
                view: [0, 0, Double(24 + perRow * 40), Double(34 + rows * 172)], spin: "",
                base: "stroke: rgb(204, 204, 204); stroke-width: 1; fill: none;", css: "", shapes: shapes
            )
        )
    }
}
