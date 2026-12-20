#if DEBUG
import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers

/// Launch options for checking the Tracker tab from the command line and for taking
/// screenshots. All of them are read from the environment, in debug builds only. Use them
/// with `PF_TAB=history`, which opens the Tracker tab, and usually with `PF_DEMO=1`.
///
/// - `PF_TRACKER=tracking|tags|register|scans`: the segment to open on.
/// - `PF_TRACK_OPEN=<sku>`: open the page of the tracked item with that SKU, UPC or web ID.
/// - `PF_TRACKER_OPEN=<n>`: open the n-th row (from 0) of the segment on show: an item's
///   page, a tag's result or a register result.
/// - `PF_TRACKER_SCROLL=<n>|end`: scroll the list so its n-th row (from 0) is at the top, or
///   to its last row.
/// - `PF_TRACKER_SORT=recentlyChanged|biggestDrop|oldestTag|lowestPrice`: the tracked list's
///   order. This is the saved setting, so it stays until changed.
/// - `PF_TRACKER_CONFIRM=<sku>`: show the "stop tracking" confirmation for a tracked item.
///   `PF_TRACKER_CONFIRM=clear` shows the Scans segment's "clear history" confirmation.
/// - `PF_TRACKER_EMPTY=1`: show every segment's empty state. Nothing stored is touched.
/// - `PF_TRACKER_PANES=1`: lay the tab out in two panes (stacked on a phone), to check the
///   iPhone Duo behaviour on a device with one screen.
/// - `PF_TRACKER_EXPORT=1`: run the CSV export the share button runs and print its file name,
///   size and every row.
/// - `PF_TRACKER_CHECK=1`: print the tag-week line for tag dates on each side of the window's
///   edges (dates stored at noon, as the tag reader stores them), the figures for an item
///   saved from a PennyCentral record before and after its store page is read, the figures
///   for an item whose tag prints 1¢, a CSV round trip, and one `row` line per tracked item
///   with the figures its row shows (price, change since saved, steps, the "New:" line).
/// - `PF_TRACKER_EXTRAS=1` (with `PF_DEMO=1` only): add sample items that show the rarer row
///   states: a reminder, a reminder that is due, a PennyCentral record, a Home Depot item whose
///   page shows only the online price with a lower shelf tag, a register result against a
///   tracked item, a Lowe's item tracked from a tag and never checked at the store, an item
///   tracked from a tag whose penny price was only worked out from its layout, an item
///   tracked from a tag that prints 1¢, an item tracked from its store page with a later
///   PennyCentral record at another price, an item whose page gave no price, a tracked
///   PennyCentral record that lists 1¢, and a Lowe's
///   register result at a store with the same number as the Home Depot store in play.
enum TrackerDebug {
    private static var environment: [String: String] { ProcessInfo.processInfo.environment }

    static var initialSegment: TrackerSegment? {
        if let name = environment["PF_TRACKER"], let segment = TrackerSegment(rawValue: name) { return segment }
        if environment["PF_TRACKER_CONFIRM"] == "clear" { return .scans }
        if environment["PF_TRACK_OPEN"] != nil || environment["PF_TRACKER_CONFIRM"] != nil { return .tracking }
        return nil
    }

    static var showsEmpty: Bool { environment["PF_TRACKER_EMPTY"] != nil }

    /// The layout the tab should believe it has: the real one, or a tall two-pane canvas.
    static func forcedLayout(over layout: LayoutContext) -> LayoutContext {
        guard environment["PF_TRACKER_PANES"] != nil, layout.isMeasured else { return layout }
        return LayoutContext(size: CGSize(width: 600, height: 1200), fold: .flat)
    }

    /// A row of the list on show: its scroll ID and what tapping it opens.
    struct Row {
        var selection: TrackerSelection?
        /// Scrolls the list to this row. The row's ID keeps its own type this way, which is
        /// what the scroll view matches on.
        var scroll: (ScrollViewProxy, UnitPoint) -> Void

        init<ID: Hashable>(id: ID, selection: TrackerSelection?) {
            self.selection = selection
            scroll = { proxy, anchor in proxy.scrollTo(id, anchor: anchor) }
        }
    }

    enum Hook {
        case open(TrackerSelection)
        case confirmStop(WatchedItem)
        case confirmClear
        case sort(TrackerSort)
    }

    private static var hasRun = false

    /// Applies the launch options once, after the sample data (if asked for) has loaded.
    static func run(model: AppModel, proxy: ScrollViewProxy, rows: @escaping () -> [Row], apply: (Hook) -> Void) async {
        guard !hasRun else { return }
        hasRun = true
        let environment = environment

        if let name = environment["PF_TRACKER_SORT"], let sort = TrackerSort(rawValue: name) {
            apply(.sort(sort))
        }

        // The sample data is loaded by the root view's own task; give it a moment to land.
        if DemoData.isRequested {
            for _ in 0..<60 where model.watchlist.isEmpty {
                try? await Task.sleep(for: .milliseconds(50))
            }
            if environment["PF_TRACKER_EXTRAS"] != nil, model.isDemo {
                addExtras(to: model)
            }
        }
        // Let the list lay out before it is scrolled or a row is opened.
        try? await Task.sleep(for: .milliseconds(300))

        if environment["PF_TRACKER_CONFIRM"] == "clear" {
            apply(.confirmClear)
        } else if let code = environment["PF_TRACK_OPEN"] ?? environment["PF_TRACKER_CONFIRM"],
           let watched = watchedItem(matching: code, in: model) {
            if environment["PF_TRACKER_CONFIRM"] != nil {
                apply(.confirmStop(watched))
            } else {
                apply(.open(TrackerTrackingList.selection(for: watched, in: model)))
            }
        }

        if environment["PF_TRACKER_EXPORT"] != nil {
            let file = TrackerCSVFile(tracker: model.tracker)
            if let data = try? await file.exported(as: .commaSeparatedText) {
                print("PF_TRACKER_EXPORT \(file.fileName) \(data.count) bytes\n\(String(decoding: data, as: UTF8.self))")
            } else {
                print("PF_TRACKER_EXPORT failed")
            }
        }
        if environment["PF_TRACKER_CHECK"] != nil {
            printChecks()
            // Every tracked row's figures, as the list works them out.
            for watched in model.watchlist {
                let entry = TrackerEntry(watched: watched, log: model.tracker.log(for: watched.id))
                let pair = entry.unseenChange.map { "\($0.previous.source.rawValue) \($0.from) then \($0.step.source.rawValue) \($0.to)" } ?? "none"
                print("PF_TRACKER_CHECK row \(watched.title.prefix(28)) | saved \(watched.addedPriceCents.map(String.init) ?? "nil") | current \(entry.currentCents.map(String.init) ?? "nil") | change \(entry.changeCents.map(String.init) ?? "none") | steps \(entry.steps.map { "\($0.priceCents ?? -1) \($0.source.rawValue)" }.joined(separator: ", ")) | newest pair \(pair) | new line \(entry.unseenText ?? "none") | price change \(entry.hasUnseenPriceChange)")
            }
        }

        let rows = rows()
        if let text = environment["PF_TRACKER_OPEN"], let index = Int(text), rows.indices.contains(index),
           let selection = rows[index].selection {
            apply(.open(selection))
        }
        if let text = environment["PF_TRACKER_SCROLL"] {
            if text == "end", let last = rows.last {
                last.scroll(proxy, .bottom)
            } else if let index = Int(text), rows.indices.contains(index) {
                rows[index].scroll(proxy, .top)
            }
        }
    }

    private static func watchedItem(matching code: String, in model: AppModel) -> WatchedItem? {
        model.watchlist.first { watched in
            [watched.code, watched.pageID, watched.snapshot?.sku, watched.snapshot?.upc, watched.snapshot?.itemID]
                .contains(code)
        }
    }

    // MARK: Checks

    private static func printChecks() {
        let calendar = Calendar.current
        let now = Date.now
        // The tag reader stores a tag date at noon; the window's edges are the days in question.
        for days in [-2, 0, 6, 7, 48, 49, 90, 91, 92] {
            guard let day = calendar.date(byAdding: .day, value: -days, to: calendar.startOfDay(for: now)),
                  let noon = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: day),
                  let window = PennyWindow(tagDate: noon) else { continue }
            print("PF_TRACKER_CHECK \(days) days: HD \"\(window.rowText(retailer: .homeDepot, now: now))\" | Lowe's \"\(window.rowText(retailer: .lowes, now: now))\"")
        }
        // Saved from a PennyCentral record at $6.03; the store's page, read since, shows $12.49.
        var record = ProductSnapshot(retailer: .homeDepot, title: "Check item")
        record.sku = "1000000001"
        record.priceCents = 603
        record.sourceName = ClearanceFinderService.sourceName
        var page = record
        page.sourceName = nil
        page.priceCents = 1249
        var log = TrackLog(id: "check")
        log.observations = [
            PriceObservation(date: now.addingTimeInterval(-3 * 86400), source: .record, priceCents: 603),
            PriceObservation(date: now.addingTimeInterval(-3600), source: .site, priceCents: 1249),
        ]
        for (name, snapshot) in [("record still the reading", record), ("store page read since", page)] {
            let watched = WatchedItem(retailer: .homeDepot, code: "1000000001", title: "Check item",
                                      addedPriceCents: 603, snapshot: snapshot)
            let entry = TrackerEntry(watched: watched, log: log)
            print("PF_TRACKER_CHECK tracked from record, \(name): third-party \(snapshot.isThirdPartyRecord), headline \(entry.headline), change since tracking started \(entry.changeCents.map(String.init) ?? "none")")
        }
        // A record at the bottom price is words on the row, never a price or a drop.
        var bottomRecord = record
        bottomRecord.priceCents = 1
        var bottomLog = TrackLog(id: "check3")
        bottomLog.observations = [PriceObservation(date: now.addingTimeInterval(-86400), source: .record, priceCents: 1, isInferred: true)]
        let bottomEntry = TrackerEntry(
            watched: WatchedItem(retailer: .homeDepot, code: "1000000001", title: "Check item", addedPriceCents: 603, snapshot: bottomRecord),
            log: bottomLog
        )
        print("PF_TRACKER_CHECK record at 1¢: headline \(bottomEntry.headline), change \(bottomEntry.changeCents.map(String.init) ?? "none"), ranked \(bottomEntry.rankedCents.map(String.init) ?? "nil")")
        // A tag that prints 1¢ and a store page with no price: the tag is never the price.
        var pennyTag = TagReading(retailer: .homeDepot, capturedAt: now, color: .yellow, colorConfidence: 0.9,
                                  title: "CHECK", priceCents: 1, wasCents: 1298, sku: "1000000002")
        pennyTag.kind = TagRules.kind(of: pennyTag)
        var tagLog = TrackLog(id: "check2")
        tagLog.tags = [pennyTag]
        tagLog.observations = [
            PriceObservation(date: now.addingTimeInterval(-86400), source: .site, priceCents: 1298),
            PriceObservation(date: now, source: .tag, priceCents: 1),
        ]
        let tagEntry = TrackerEntry(
            watched: WatchedItem(retailer: .homeDepot, code: "1000000002", title: "CHECK", addedPriceCents: 1298), log: tagLog
        )
        print("PF_TRACKER_CHECK printed 1¢ tag after a $12.98 page: steps \(tagEntry.steps.map { $0.priceCents ?? -1 }), current \(tagEntry.currentCents.map(String.init) ?? "nil"), change \(tagEntry.changeCents.map(String.init) ?? "none"), penny tag noted \(tagEntry.pennyTag != nil)")

        let tricky = "type,note\nregister,\"a, \"\"b\"\"\nc\"\ntag,\n"
        print("PF_TRACKER_CHECK csv records \(TrackerCSV.records(in: tricky))")
    }

    // MARK: Extra sample states

    private static func ago(days: Double = 0, hours: Double = 0) -> Date {
        Date.now.addingTimeInterval(-(days * 86_400 + hours * 3_600))
    }

    /// Every product, number and price here is invented, like the rest of the sample data.
    private static func addExtras(to model: AppModel) {
        let tracker = model.tracker
        let home = model.selected[.homeDepot]

        // An item tracked from a tag whose penny price was only worked out from its layout.
        if let inferred = tracker.tagLog.first(where: \.priceIsInferred), !model.isTracking(inferred) {
            model.track(inferred)
        }

        // Reminders: one ahead, one overdue.
        if let thermostat = watchedItem(matching: "1007733912", in: model) {
            tracker.setReminder(Date.now.addingTimeInterval(5 * 86_400), for: thermostat.id)
        }
        if let faucet = watchedItem(matching: "1005402268", in: model) {
            tracker.setReminder(ago(days: 1), for: faucet.id)
        }

        // A register result logged against a tracked item.
        if let planter = watchedItem(matching: "1009870133", in: model) {
            tracker.add(RegisterOutcome(
                date: ago(hours: 3), retailer: .homeDepot, itemID: planter.id, title: planter.title,
                sku: planter.code, upc: planter.snapshot?.upc, result: .penny, paidCents: 1, bought: 2, leftBehind: 0,
                place: .topStock, note: "", storeNumber: home?.number, storeName: home?.city
            ))
        }

        // A PennyCentral record flagged as a possible penny, tracked from the Clearance list.
        if let record = model.clearanceItems(for: .homeDepot).first(where: { record in
            record.isThirdPartyRecord && record.possiblePenny == true
                && !model.isWatching(DetailItem(lead: nil, snapshot: record))
        }) {
            model.toggleWatch(DetailItem(lead: nil, snapshot: record))
        }

        // A Home Depot page that shows only the online price, with a lower shelf tag read later.
        var workbench = ProductSnapshot(retailer: .homeDepot, title: "Folding Workbench, 550 lb. Capacity")
        workbench.storeNumber = home?.number
        workbench.storeName = home?.city
        workbench.itemID = "308033519"
        workbench.sku = "1008033519"
        workbench.upc = "840011200093"
        workbench.priceCents = 5997
        workbench.stockNote = "Limited stock"
        workbench.aisle = "11"
        workbench.bay = "004"
        workbench.clearanceFlag = true
        workbench.notes = [RetailerClient.hiddenClearancePriceNote]
        workbench.fetchedAt = ago(hours: 5)
        let workbenchItem = DetailItem(lead: nil, snapshot: workbench)
        if !model.isWatching(workbenchItem) {
            model.toggleWatch(workbenchItem)
            if let watched = model.watched(for: workbenchItem) {
                var tag = TagReading(
                    retailer: .homeDepot, capturedAt: ago(hours: 1), color: .yellow, colorConfidence: 0.9,
                    paperRGB: [0.96, 0.85, 0.08], title: "FOLDING WORKBENCH 550 LB", priceCents: 2998, wasCents: 5997,
                    tagDate: Calendar.current.date(byAdding: .day, value: -23, to: Calendar.current.startOfDay(for: .now)),
                    sku: "1008033519", upc: "840011200093", aisle: "11", bay: "004", saysClearance: true,
                    storeNumber: home?.number, hasWasMarker: true
                )
                tag.kind = TagRules.kind(of: tag)
                tracker.noteTag(tag)
                tracker.attach(tag, to: watched.id)
            }
        }

        // A Lowe's item tracked from its shelf tag and never checked at the store. The tag
        // has no readable paper color, to show that state in the tag log too.
        var lowesTag = TagReading(
            retailer: .lowes, capturedAt: ago(days: 2), title: "4 FT LED SHOP LIGHT 5000 LUMEN",
            priceCents: 1247, wasCents: 4998,
            tagDate: Calendar.current.date(byAdding: .day, value: -100, to: Calendar.current.startOfDay(for: .now)),
            sku: "5120447", saysClearance: true, storeNumber: model.selected[.lowes]?.number, hasWasMarker: true
        )
        lowesTag.kind = TagRules.kind(of: lowesTag)
        if !model.isTracking(lowesTag) {
            tracker.noteTag(lowesTag)
            model.track(lowesTag)
        }

        // An item tracked from a tag that prints 1¢ in text, never checked at the store.
        var printedPenny = TagReading(
            retailer: .homeDepot, capturedAt: ago(hours: 2), color: .yellow, colorConfidence: 0.9,
            paperRGB: [0.96, 0.85, 0.08], title: "GARDEN HOSE NOZZLE 8 PATTERN", priceCents: 1, wasCents: 1298,
            tagDate: Calendar.current.date(byAdding: .day, value: -93, to: Calendar.current.startOfDay(for: .now)),
            sku: "1003377001", upc: "840011200147", saysClearance: true, storeNumber: home?.number, hasWasMarker: true
        )
        printedPenny.kind = TagRules.kind(of: printedPenny)
        if !model.isTracking(printedPenny) {
            tracker.noteTag(printedPenny)
            model.track(printedPenny)
        }

        // An item tracked from its store page; a PennyCentral record read later says another
        // price. (The store page stays the item's reading: a record never replaces it.)
        var paged = ProductSnapshot(retailer: .homeDepot, title: "Cabinet Pull, Matte Black (10-Pack)")
        paged.storeNumber = home?.number
        paged.storeName = home?.city
        paged.itemID = "306120045"
        paged.sku = "1006120045"
        paged.priceCents = 1249
        paged.wasCents = 2498
        paged.stock = 4
        paged.fetchedAt = ago(hours: 4)
        let pagedItem = DetailItem(lead: nil, snapshot: paged)
        if !model.isWatching(pagedItem) {
            model.toggleWatch(pagedItem)
            if let watched = model.watched(for: pagedItem) {
                tracker.record(PriceObservation(date: ago(hours: 1), source: .record, priceCents: 603,
                                                wasCents: 2498, storeNumber: home?.number), for: watched.id)
            }
        }

        // A page that was read and gave no price, after a shelf tag that did.
        var priceless = ProductSnapshot(retailer: .homeDepot, title: "Shelf Bracket, 12 in. White")
        priceless.storeNumber = home?.number
        priceless.storeName = home?.city
        priceless.itemID = "305550812"
        priceless.sku = "1005550812"
        priceless.stockNote = "Not available in store"
        priceless.fetchedAt = ago(hours: 6)
        let pricelessItem = DetailItem(lead: nil, snapshot: priceless)
        if !model.isWatching(pricelessItem) {
            model.toggleWatch(pricelessItem)
            if let watched = model.watched(for: pricelessItem) {
                tracker.record(PriceObservation(date: ago(days: 9), source: .site, priceCents: 498,
                                                storeNumber: home?.number), for: watched.id)
            }
        }

        // A PennyCentral record that lists the bottom price, tracked from the Clearance list.
        var bottom = ProductSnapshot(retailer: .homeDepot, title: "Drawer Organizer Tray, Bamboo")
        bottom.storeNumber = home?.number
        bottom.storeName = home?.city
        bottom.itemID = "307740266"
        bottom.sku = "1007740266"
        bottom.priceCents = 1
        bottom.wasCents = 1497
        bottom.stock = 2
        bottom.aisle = "23"
        bottom.bay = "009"
        bottom.sourceName = ClearanceFinderService.sourceName
        bottom.checkedAt = ago(days: 3)
        bottom.fetchedAt = ago(hours: 2)
        let bottomItem = DetailItem(lead: nil, snapshot: bottom)
        if !model.isWatching(bottomItem) { model.toggleWatch(bottomItem) }

        // A Lowe's result at a store that happens to share the Home Depot store's number.
        if let number = home?.number {
            tracker.add(RegisterOutcome(
                date: ago(days: 5), retailer: .lowes, title: "=Cedar Fence Picket, 6 ft.", sku: "704513",
                result: .fullPrice, paidCents: 398, bought: 0, storeNumber: number, storeName: "Mill Creek"
            ))
        }
    }
}
#endif
