#if DEBUG
import Foundation

/// Table checks for the rules in `ClearanceTracker.swift` and `SignalStack.swift`: which
/// readings count as a price, how a change is measured, what attaching, correcting and
/// deleting do to an item's history, the tag-date window, the register tally, the CSV
/// export, and loading a file written by an earlier build. The "second pass" sections at the
/// end add the edge cases (nothing logged, one reading, a price of zero, a corrected SKU, a
/// result saved twice, a second hand-written old file, every day around the window) and
/// hold the tracked list's own figures (`TrackerEntry`) to the same rule.
///
/// Launch with `PF_TRACKERCORE_CHECK=1` (and `PF_DEMO=1`, so the app reads nothing from the
/// network). Every line is printed to the console with the prefix `PF_TRACKERCORE_CHECK`,
/// `ok` or `FAIL` first, and the last line gives the totals. Nothing the user saved is
/// touched: the checks use their own files and delete them.
///
/// `PF_TRACKERCORE_OLDFILE=<name>` also loads that file from the app's Application Support
/// folder (a tracker file saved by an earlier build, copied there by hand) and prints what
/// was read from it.
enum TrackerCoreChecks {
    private static var hasRun = false
    private static var passed = 0
    private static var failed = 0

    /// Called when a tracker is created; runs once, and not for the trackers it makes itself.
    static func runIfRequested() {
        guard !hasRun, ProcessInfo.processInfo.environment["PF_TRACKERCORE_CHECK"] != nil else { return }
        hasRun = true
        run()
    }

    private static func check(_ name: String, _ got: String, _ expected: String) {
        if got == expected {
            passed += 1
            print("PF_TRACKERCORE_CHECK ok   \(name): \(got)")
        } else {
            failed += 1
            print("PF_TRACKERCORE_CHECK FAIL \(name): got \(got) | expected \(expected)")
        }
    }

    private static func info(_ text: String) {
        print("PF_TRACKERCORE_CHECK info \(text)")
    }

    private static let calendar = Calendar.current
    /// 3 p.m. on a fixed day, in the device's own time zone.
    private static let now = calendar.date(from: DateComponents(year: 2026, month: 12, day: 14, hour: 15)) ?? .now

    private static func ago(days: Double = 0, hours: Double = 0) -> Date {
        now.addingTimeInterval(-(days * 86_400 + hours * 3_600))
    }

    private static func reading(
        _ source: PriceObservation.Source, _ cents: Int?, days: Double, store: String? = nil,
        inferred: Bool = false, onlineOnly: Bool = false
    ) -> PriceObservation {
        PriceObservation(date: ago(days: days), source: source, priceCents: cents, storeNumber: store,
                         isInferred: inferred, isOnlineOnly: onlineOnly)
    }

    private static func history(_ observations: [PriceObservation], id: String = "homeDepot|1", viewed: Date? = nil) -> TrackLog {
        var log = TrackLog(id: id)
        log.observations = observations
        log.lastViewed = viewed
        return log
    }

    private static func text(_ readings: [PriceObservation]) -> String {
        readings.isEmpty ? "none" : readings.map { "\($0.priceCents.map(String.init) ?? "nil") \($0.source.rawValue)" }.joined(separator: ", ")
    }

    private static func text(_ change: (from: Int, to: Int, date: Date)?) -> String {
        change.map { "\($0.from) to \($0.to)" } ?? "none"
    }

    private static func tag(
        _ cents: Int?, was: Int? = nil, hoursAgo: Double, tagDaysAgo: Int? = nil, inferred: Bool = false,
        retailer: Retailer = .homeDepot, title: String? = "CHECK TAG", id: UUID = UUID()
    ) -> TagReading {
        var reading = TagReading(
            id: id, retailer: retailer, capturedAt: ago(hours: hoursAgo), title: title, priceCents: cents, wasCents: was,
            tagDate: tagDaysAgo.flatMap { calendar.date(byAdding: .day, value: -$0, to: calendar.startOfDay(for: now)) },
            sku: "1000000009", saysClearance: true, storeNumber: "4102", hasWasMarker: was != nil, priceIsInferred: inferred
        )
        reading.kind = TagRules.kind(of: reading)
        return reading
    }

    /// Removes a check's file and the `.unreadable` copies kept beside it.
    private static func removeWithAsides(_ name: String) {
        try? FileManager.default.removeItem(at: fileURL(name))
        for url in ClearanceTracker.asideURLs(for: fileURL(name)) { try? FileManager.default.removeItem(at: url) }
    }

    /// The `.unreadable` copies kept beside a check's file, as "name:bytes".
    private static func asides(_ name: String) -> [Data] {
        ClearanceTracker.asideURLs(for: fileURL(name)).compactMap { try? Data(contentsOf: $0) }
    }

    private static func fileURL(_ name: String) -> URL {
        URL.applicationSupportDirectory.appending(path: name)
    }

    private static func run() {
        passed = 0
        failed = 0
        info("time zone \(TimeZone.current.identifier), reference time \(now.formatted(.iso8601))")
        ruleChecks()
        changeChecks()
        signalChecks()
        trackerChecks()
        oldFileChecks()
        windowChecks()
        exportChecks()
        edgeChecks()
        edgeTrackerChecks()
        edgeOldFileChecks()
        edgeWindowChecks()
        edgeExportChecks()
        edgeRowChecks()
        migrationChecks()
        unreadableFileChecks()
        wordingChecks()
        print("PF_TRACKERCORE_CHECK done: \(passed) passed, \(failed) failed")
    }

    // MARK: What counts as a price

    private static func ruleChecks() {
        // Given out of date order on purpose, with one of every kind.
        let mixed = history([
            reading(.site, 4900, days: 20),
            reading(.tag, 1, days: 1, inferred: true),
            reading(.site, 5900, days: 30),
            reading(.tag, 1, days: 2),
            reading(.site, 9900, days: 10, onlineOnly: true),
            reading(.record, 1, days: 9),
            reading(.record, 4500, days: 8),
            reading(.tag, 2998, days: 5),
            reading(.register, 1, days: 0.5),
            reading(.site, 4900, days: 15),
            reading(.site, nil, days: 3),
        ])
        check("steps: date order, no inferred tag, no bottom tag, no online-only, no bottom record",
              text(mixed.priceSteps), "5900 site, 4900 site, 4500 record, 2998 tag, 1 register")
        check("steps are in date order", "\(mixed.priceSteps.map(\.date) == mixed.priceSteps.map(\.date).sorted())", "true")
        check("store page series", text(mixed.series(from: .site)), "5900 site, 4900 site")
        check("lowest: the register's 1¢ counts", text([mixed.lowestReading].compactMap { $0 }), "1 register")
        check("online-only reading is kept apart", text([mixed.onlineOnlyReading].compactMap { $0 }), "9900 site")

        var noRegister = mixed
        noRegister.observations.removeAll { $0.source == .register }
        check("lowest without the register: never a tag's or a record's 1¢",
              text([noRegister.lowestReading].compactMap { $0 }), "2998 tag")
        check("lowestPriceCents agrees", "\(noRegister.lowestPriceCents ?? -1)", "2998")

        check("a store page 1¢ is a step", text(history([reading(.site, 1298, days: 3), reading(.site, 1, days: 1)]).priceSteps),
              "1298 site, 1 site")
        check("only an inferred tag: no step, no lowest",
              "\(text(history([reading(.tag, 1, days: 1, inferred: true)]).priceSteps)) / \(history([reading(.tag, 1, days: 1, inferred: true)]).lowestPriceCents.map(String.init) ?? "nil")",
              "none / nil")
        check("only an online-only page: no step, no lowest",
              "\(text(history([reading(.site, 5997, days: 1, onlineOnly: true)]).priceSteps)) / \(history([reading(.site, 5997, days: 1, onlineOnly: true)]).lowestPriceCents.map(String.init) ?? "nil")",
              "none / nil")

        // Lowe's: the bottom price is exactly 2¢, on a tag as in a record. 3¢ and up is a price.
        let lowes = history([
            reading(.tag, 2, days: 7), reading(.tag, 5, days: 6), reading(.tag, 7, days: 5), reading(.record, 2, days: 4),
            reading(.record, 3, days: 3), reading(.site, 2, days: 2),
        ], id: "lowes|1")
        check("Lowe's bottom price is 2¢: a tag's or a record's 2¢ is no step, 3¢ and up is", text(lowes.priceSteps), "5 tag, 7 tag, 3 record, 2 site")
        let unknown = history([reading(.tag, 2, days: 3), reading(.tag, 6, days: 2), reading(.tag, 7, days: 1)], id: "item-without-a-retailer")
        check("retailer unknown: the widest bottom range (2¢)", text(unknown.priceSteps), "6 tag, 7 tag")
    }

    // MARK: Changes compare like with like

    private static func changeChecks() {
        let tagBelowPage = history([reading(.site, 1298, days: 3), reading(.tag, 998, days: 1)])
        check("tag below the page price is not a change", text(tagBelowPage.unseenChange), "none")
        check("…but both are steps of the history", text(tagBelowPage.priceSteps), "1298 site, 998 tag")

        let pageDrop = history([reading(.site, 1298, days: 3), reading(.site, 998, days: 1)])
        check("page price drop is a change", text(pageDrop.unseenChange), "1298 to 998")
        check("…not once it has been seen", text(history(pageDrop.observations, viewed: ago(hours: 1)).unseenChange), "none")
        check("…still new when last viewed before it", text(history(pageDrop.observations, viewed: ago(days: 2)).unseenChange), "1298 to 998")

        let onlineOnly = history([reading(.site, 5997, days: 3), reading(.site, 2998, days: 1, onlineOnly: true)])
        check("online-only price is not a change", text(onlineOnly.unseenChange), "none")
        check("…and not a step", text(onlineOnly.priceSteps), "5997 site")

        let recordAfterPage = history([reading(.site, 1249, days: 0.2), reading(.record, 603, days: 0.05)])
        check("record after a page reading is not a change", text(recordAfterPage.unseenChange), "none")
        let pageAfterRecord = history([reading(.record, 603, days: 3), reading(.site, 1249, days: 0.05)])
        check("page after a record is not a change", text(pageAfterRecord.unseenChange), "none")
        let records = history([reading(.record, 1124, days: 3), reading(.record, 874, days: 1)])
        check("record to record, no page read: a change", text(records.unseenChange), "1124 to 874")
        let recordsWithPage = history([reading(.record, 1124, days: 3), reading(.site, 1249, days: 2), reading(.record, 874, days: 1)])
        check("record to record once the page has been read: not the item's change", text(recordsWithPage.unseenChange), "none")

        let registers = history([reading(.register, 3997, days: 3), reading(.register, 1, days: 1)])
        check("register results are never an unseen change", text(registers.unseenChange), "none")
        check("…their own series still has both", text(registers.series(from: .register)), "3997 register, 1 register")

        let twoStores = history([reading(.site, 1298, days: 3, store: "4102"), reading(.site, 998, days: 1, store: "0777")])
        check("another store's page is not a change", text(twoStores.unseenChange), "none")
        let sameStore = history([reading(.site, 1298, days: 3, store: "4102"), reading(.site, 998, days: 1, store: "04102")])
        check("same store written two ways is", text(sameStore.unseenChange), "1298 to 998")

        let outOfOrder = history([reading(.site, 998, days: 1), reading(.site, 1298, days: 3)])
        check("readings given newest first", text(outOfOrder.unseenChange), "1298 to 998")
    }

    // MARK: Signal stack

    private static func signal(_ id: String, snapshot: ProductSnapshot? = nil, lead: PennyLead? = nil, log: TrackLog?) -> String {
        guard let signal = SignalStack.build(snapshot: snapshot, lead: lead, log: log, now: now).first(where: { $0.id == id }) else {
            return "absent"
        }
        return "\(signal.state) | \(signal.detail)"
    }

    private static func signalChecks() {
        check("dropping: tag below page", signal("dropping", log: history([reading(.site, 1298, days: 3), reading(.tag, 998, days: 1)])), "absent")
        check("dropping: page fell", signal("dropping", log: history([reading(.site, 1298, days: 3), reading(.site, 998, days: 1)])),
              "met | From $12.98 to $9.98 on the store page, over 1 change.")
        check("dropping: page rose", signal("dropping", log: history([reading(.site, 998, days: 3), reading(.site, 1298, days: 1)])),
              "notMet | No drop on the store page since you started tracking it.")
        check("dropping: online-only after a page price",
              signal("dropping", log: history([reading(.site, 5997, days: 3), reading(.site, 2998, days: 1, onlineOnly: true)])), "absent")
        check("dropping: record below page", signal("dropping", log: history([reading(.site, 1249, days: 1), reading(.record, 603, days: 0.1)])), "absent")
        check("dropping: inferred penny tag after a page price",
              signal("dropping", log: history([reading(.site, 1298, days: 1), reading(.tag, 1, days: 0.1, inferred: true)])), "absent")
        check("dropping: two printed tags, one page reading",
              signal("dropping", log: history([reading(.site, 5900, days: 40), reading(.tag, 3200, days: 30), reading(.tag, 1600, days: 1)])),
              "met | From $32.00 to $16.00 on its shelf tags, over 1 change.")
        check("dropping: page flat, tags fell (the fall is reported, from its own source)",
              signal("dropping", log: history([reading(.site, 5900, days: 40), reading(.site, 6100, days: 35), reading(.tag, 3200, days: 30), reading(.tag, 1600, days: 1)])),
              "met | From $32.00 to $16.00 on its shelf tags, over 1 change.")

        let lead = PennyLead(retailer: .homeDepot, sku: "1", title: "Lead", pennyCents: 1, reports: 7, sourceName: "PennyCentral")
        check("reported: worded as a report", signal("reported", lead: lead, log: nil),
              "met | Reported at 1¢ on PennyCentral's Penny List by 7 shoppers. Reports from other shoppers, not a reading at your store.")
        let lowesLead = PennyLead(retailer: .lowes, sku: "2", title: "Lead", sourceName: "PennyCentral")
        check("reported: Lowe's, no amount given", signal("reported", lead: lowesLead, log: nil),
              "met | Reported at 2¢ on PennyCentral's Penny List. Reports from other shoppers, not a reading at your store.")

        var inferredLog = TrackLog(id: "homeDepot|1")
        inferredLog.tags = [tag(1, was: 1798, hoursAgo: 2, inferred: true)]
        check("deep cut: inferred penny tag is not a percentage", signal("deepCut", log: inferredLog),
              "unknown | Looks like a penny tag, but its price was not read. Only the register can confirm it.")
        var printedLog = TrackLog(id: "homeDepot|1")
        printedLog.tags = [tag(1, was: 1298, hoursAgo: 2)]
        check("deep cut: a printed 1¢ is said as what the tag prints and does not tick the signal", signal("deepCut", log: printedLog),
              "unknown | Tag prints 1¢ against a WAS price of $12.98. That is the bottom price, not a markdown stage. Only the register can confirm it.")
        var plainLog = TrackLog(id: "homeDepot|1")
        plainLog.tags = [tag(2998, was: 5997, hoursAgo: 2)]
        check("deep cut: ordinary tag", signal("deepCut", log: plainLog), "notMet | 50% off the WAS price on the shelf tag.")

        var hidden = ProductSnapshot(retailer: .homeDepot, title: "Hidden")
        hidden.priceCents = 2998
        hidden.wasCents = 9997
        hidden.clearanceFlag = true
        hidden.notes = [RetailerClient.hiddenClearancePriceNote]
        check("deep cut: online-only page price is not a markdown", signal("deepCut", snapshot: hidden, log: nil),
              "unknown | The page shows only the online price. Read the shelf tag for the clearance price.")
        var shown = hidden
        shown.notes = []
        check("deep cut: the same page with its price shown", signal("deepCut", snapshot: shown, log: nil),
              "met | 70% off the WAS price on the store page.")

        var recorded = shown
        recorded.sourceName = ClearanceFinderService.sourceName
        recorded.checkedText = "Updated 2 days ago"
        check("deep cut: a record's percentage is the record's, with its age", signal("deepCut", snapshot: recorded, log: nil),
              "met | 70% off the WAS price in the PennyCentral record, updated 2 days ago.")
        var aheadLog = TrackLog(id: "homeDepot|1")
        aheadLog.tags = [tag(2998, was: 5997, hoursAgo: 2, tagDaysAgo: -2)]
        check("tag date: a date still ahead", signal("tagDate", log: aheadLog).components(separatedBy: " | ").first ?? "", "unknown")
        var oldLog = TrackLog(id: "homeDepot|1")
        oldLog.tags = [tag(2998, was: 5997, hoursAgo: 2, tagDaysAgo: 49)]
        check("tag date: 49 days", signal("tagDate", log: oldLog).components(separatedBy: " | ").first ?? "", "met")
        oldLog.tags = [tag(2998, was: 5997, hoursAgo: 2, tagDaysAgo: 48)]
        check("tag date: 48 days", signal("tagDate", log: oldLog).components(separatedBy: " | ").first ?? "", "notMet")
        // Weeks are weeks elapsed since the tag date, never "Week 10".
        oldLog.tags = [tag(2998, was: 5997, hoursAgo: 2, tagDaysAgo: 63)]
        let nineWeeks = SignalStack.build(snapshot: nil, lead: nil, log: oldLog, now: now).first { $0.id == "tagDate" }
        check("tag date: 63 days is 9 weeks on clearance, in elapsed weeks",
              "\(nineWeeks?.title ?? "absent") | \(nineWeeks.map { "\($0.state)" } ?? "") | \(nineWeeks?.detail.hasSuffix(", 63 days ago. 9 weeks on clearance.") ?? false) | \(nineWeeks?.detail.contains("Week") ?? true)",
              "Tag dated 7 weeks ago or more | met | true | false")
        // Lowe's: how long, no window, never ticked.
        var lowesDated = TrackLog(id: "lowes|5120447")
        lowesDated.tags = [tag(1247, was: 4998, hoursAgo: 2, tagDaysAgo: 100, retailer: .lowes)]
        let lowesDate = SignalStack.build(snapshot: nil, lead: nil, log: lowesDated, now: now).first { $0.id == "tagDate" }
        check("tag date: a Lowe's tag 100 days old gets its time on clearance, no window and no tick",
              "\(lowesDate?.title ?? "absent") | \(lowesDate.map { "\($0.state)" } ?? "") | \(lowesDate?.detail.hasSuffix(". 14 weeks on clearance. Lowe's publishes no markdown schedule, so this is how long and nothing more.") ?? false) | \(lowesDate?.detail.contains("7") ?? true)",
              "Time on clearance | unknown | true | false")
        let noList = signal("reported", snapshot: shown, log: nil)
        check("reported: the list is named", noList, "notMet | Not among the reported pennies loaded from PennyCentral's Penny List.")
        let dropTitle = SignalStack.build(snapshot: nil, lead: nil, log: history([reading(.site, 1298, days: 3), reading(.site, 1, days: 1)]), now: now).first { $0.id == "dropping" }
        check("dropping: a page that fell to 1¢ is written in cents, under the Tracking name",
              "\(dropTitle?.title ?? "absent") | \(dropTitle?.detail ?? "")", "Price has dropped since you started tracking | From $12.98 to 1¢ on the store page, over 1 change.")

        check("register label, Lowe's", RegisterOutcome.Result.penny.label(for: .lowes), "Rang up 2¢")
        check("register label, Home Depot", RegisterOutcome.Result.penny.label(for: .homeDepot), "Rang up 1¢")
    }

    // MARK: Attaching, correcting, deleting

    private static func trackerChecks() {
        let fileName = "trackercore-check.json"
        try? FileManager.default.removeItem(at: fileURL(fileName))
        let tracker = ClearanceTracker(fileName: fileName, startEmpty: true)
        let item = "homeDepot|1000000009"
        func tagReadings() -> [PriceObservation] { tracker.log(for: item).observations.filter { $0.source == .tag } }
        func registerReadings() -> [PriceObservation] { tracker.log(for: item).observations.filter { $0.source == .register } }

        // A misread price, then the same reading saved again with the price corrected.
        let misread = tag(2500, was: 7900, hoursAgo: 3, tagDaysAgo: 64)
        var corrected = misread
        corrected.priceCents = 1600
        tracker.noteTag(misread)
        tracker.attach(misread, to: item)
        check("attach: one reading, one entry", "\(tracker.log(for: item).tags.count) tag, \(text(tagReadings()))", "1 tag, 2500 tag")
        tracker.noteTag(corrected)
        tracker.attach(corrected, to: item)
        check("attach: a corrected reading replaces the misread one", "\(tracker.log(for: item).tags.count) tag, \(text(tagReadings()))", "1 tag, 1600 tag")
        check("attach: the entry names its tag", "\(tagReadings().first?.tagID == misread.id)", "true")
        tracker.attach(corrected, to: item)
        tracker.attach(corrected, to: item)
        check("attach: the same reading again adds nothing", text(tagReadings()), "1600 tag")

        // A tag whose 1¢ was worked out from its layout.
        let inferred = tag(1, was: 1798, hoursAgo: 2, inferred: true)
        tracker.noteTag(inferred)
        tracker.attach(inferred, to: item)
        let inferredEntry = tagReadings().first { $0.tagID == inferred.id }
        check("attach: inferred price is kept marked", "\(inferredEntry?.isInferred ?? false) \(inferredEntry?.priceCents ?? -1)", "true 1")
        check("attach: inferred price is not a step, the lowest or a change",
              "\(text(tracker.log(for: item).priceSteps)) / \(tracker.log(for: item).lowestPriceCents ?? -1) / \(text(tracker.log(for: item).unseenChange))",
              "1600 tag / 1600 / none")
        var confirmed = inferred
        confirmed.priceIsInferred = false
        tracker.attach(confirmed, to: item)
        let confirmedEntry = tagReadings().first { $0.tagID == inferred.id }
        check("attach: the user confirms the 1¢, still a tag's 1¢ and not a step",
              "\(confirmedEntry?.isInferred ?? true) / \(tagReadings().count) entries / \(text(tracker.log(for: item).priceSteps))", "false / 2 entries / 1600 tag")
        check("tags newest first", "\(tracker.log(for: item).tags.map(\.id) == [inferred.id, misread.id])", "true")

        // Deleting a tag from the tag log takes its copy and its entry off the item.
        check("before delete: the item's tag date comes from the tag", "\(tracker.log(for: item).tagDate != nil)", "true")
        tracker.removeTags([misread.id])
        check("removeTags: gone from the tag log, the item's tags and its history",
              "\(tracker.tagLog.contains { $0.id == misread.id }) \(tracker.log(for: item).tags.contains { $0.id == misread.id }) \(tagReadings().contains { $0.tagID == misread.id })",
              "false false false")
        check("removeTags: the other tag stays", "\(tracker.tagLog.count) in log, \(tracker.log(for: item).tags.count) on item, \(text(tagReadings()))", "1 in log, 1 on item, 1 tag")
        check("removeTags: the item's tag date went with it", "\(tracker.log(for: item).tagDate == nil)", "true")

        // Store page readings: the online-only mark, repeats, and date order.
        var page = ProductSnapshot(retailer: .homeDepot, title: "Check item")
        page.storeNumber = "4102"
        page.priceCents = 5997
        page.clearanceFlag = true
        page.notes = [RetailerClient.hiddenClearancePriceNote]
        page.fetchedAt = ago(hours: 5)
        tracker.record(page, for: item)
        let online = tracker.log(for: item).observations.last { $0.source == .site }
        check("record(snapshot): hidden clearance price is marked online-only", "\(online?.isOnlineOnly ?? false) \(online?.priceCents ?? -1)", "true 5997")
        check("…and is not a step", text(tracker.log(for: item).priceSteps), "none")
        page.fetchedAt = ago(hours: 4)
        tracker.record(page, for: item)
        check("record(snapshot): the same page again adds nothing", "\(tracker.log(for: item).observations.count { $0.source == .site })", "1")
        page.notes = []
        page.priceCents = 2998
        page.fetchedAt = ago(hours: 1)
        tracker.record(page, for: item)
        let shown = tracker.log(for: item).observations.last { $0.source == .site }
        check("record(snapshot): a page that shows its price is not", "\(shown?.isOnlineOnly ?? true) \(shown?.priceCents ?? -1)", "false 2998")
        check("…online-only to shown is not a price change", text(tracker.log(for: item).unseenChange), "none")
        var record = page
        record.sourceName = ClearanceFinderService.sourceName
        record.notes = [RetailerClient.hiddenClearancePriceNote]
        record.priceCents = 1124
        record.checkedAt = ago(days: 2)
        tracker.record(record, for: item)
        let kept = tracker.log(for: item).observations.first { $0.source == .record }
        check("record(snapshot): a third-party record is a record, never online-only", "\(kept?.isOnlineOnly ?? true) \(kept?.priceCents ?? -1)", "false 1124")
        let dates = tracker.log(for: item).observations.map(\.date)
        check("observations are kept oldest first", "\(dates == dates.sorted())", "true")

        // Register results: one entry each, removed exactly.
        func outcome(_ result: RegisterOutcome.Result, paid: Int?, days: Double, retailer: Retailer = .homeDepot,
                     itemID: String? = item, store: String = "4102") -> RegisterOutcome {
            RegisterOutcome(date: ago(days: days), retailer: retailer, itemID: itemID, title: "Check item", sku: "1000000009",
                            pageID: "308033519", result: result, paidCents: paid, bought: paid == nil ? 0 : 1, storeNumber: store)
        }
        let first = outcome(.penny, paid: 1, days: 2)
        let second = outcome(.penny, paid: 1, days: 1)
        tracker.add(first)
        tracker.add(second)
        check("add: a second result at the same price gets its own entry", text(registerReadings()), "1 register, 1 register")
        check("add: each entry names its result and carries its date",
              "\(registerReadings().map(\.outcomeID) == [first.id, second.id]) \(registerReadings().map(\.date) == [first.date, second.date])", "true true")
        check("lowest is the register's 1¢ while a result says so", text([tracker.log(for: item).lowestReading].compactMap { $0 }), "1 register")
        tracker.removeOutcomes([first.id])
        check("removeOutcomes: only that result's entry goes; the other keeps its own date",
              "\(text(registerReadings())) \(registerReadings().first?.outcomeID == second.id) \(registerReadings().first?.date == second.date)", "1 register true true")
        tracker.removeOutcomes([second.id])
        check("removeOutcomes: no result left, no register reading left", "\(text(registerReadings())) / lowest \(tracker.log(for: item).lowestPriceCents ?? -1)",
              "none / lowest 1124")
        tracker.add(outcome(.stopSale, paid: nil, days: 1))
        tracker.add(outcome(.notFound, paid: 500, days: 1))
        check("add: a blocked sale or an item not found adds no price", text(registerReadings()), "none")

        // The tally is by retailer and store number together.
        tracker.add(first)
        tracker.add(second)
        tracker.add(outcome(.fullPrice, paid: 398, days: 5, retailer: .lowes, itemID: nil))
        tracker.add(outcome(.clearancePrice, paid: 1092, days: 6, itemID: nil, store: "0777"))
        check("tally: everything", "\(tracker.tally().tests) tests, \(tracker.tally().pennies) pennies", "5 tests, 2 pennies")
        let home = tracker.tally(retailer: .homeDepot, storeNumber: "4102")
        check("tally: Home Depot #4102", "\(home.tests) tests, \(home.pennies) pennies, \(home.fullPrice) full price, \(home.blocked) blocked",
              "3 tests, 2 pennies, 0 full price, 1 blocked")
        let lowes = tracker.tally(retailer: .lowes, storeNumber: "4102")
        check("tally: Lowe's #4102, the same number", "\(lowes.tests) tests, \(lowes.pennies) pennies, \(lowes.fullPrice) full price", "1 tests, 0 pennies, 1 full price")
        check("tally: store number written with a leading zero", "\(tracker.tally(retailer: .homeDepot, storeNumber: "04102").tests)", "3")

        // What was saved loads back the same, new fields included.
        let reloaded = ClearanceTracker(fileName: fileName)
        check("saved file loads back identical", "\(reloaded.logs == tracker.logs) \(reloaded.tagLog == tracker.tagLog) \(reloaded.outcomes == tracker.outcomes)",
              "true true true")
        check("…with the marks and links", "\(reloaded.log(for: item).observations.contains { $0.isOnlineOnly }) \(reloaded.log(for: item).observations.contains { $0.tagID == inferred.id }) \(reloaded.log(for: item).observations.contains { $0.outcomeID == second.id }) \(reloaded.outcomes.first?.pageID ?? "nil")",
              "true true true 308033519")
        try? FileManager.default.removeItem(at: fileURL(fileName))
    }

    // MARK: Files from earlier builds

    /// A tracker file in the layout the earlier builds wrote: no version, readings without
    /// marks or links, results without a page number. It holds the leftovers those builds
    /// made (a corrected misread, a reading whose result was deleted, a second result with
    /// no reading) and three things this build cannot decode.
    private static let oldFile = """
    {"logs":{
      "homeDepot|100":{"id":"homeDepot|100","note":"keep me","signals":["dusty","aSignalFromTheFuture"],"lastViewed":818800000,
        "observations":[
          {"id":"00000000-0000-0000-0000-0000000000A1","date":818800000,"source":"site","priceCents":1298,"wasCents":2498,"stock":4,"storeNumber":"4102"},
          {"id":"00000000-0000-0000-0000-0000000000A2","date":818895000,"source":"tag","priceCents":2500,"storeNumber":"4102"},
          {"id":"00000000-0000-0000-0000-0000000000A3","date":818895000,"source":"tag","priceCents":1600,"storeNumber":"4102"},
          {"id":"00000000-0000-0000-0000-0000000000A4","date":818896000,"source":"register","priceCents":1,"storeNumber":"4102"},
          {"id":"00000000-0000-0000-0000-0000000000A5","date":818891000,"source":"register","priceCents":777},
          {"id":"00000000-0000-0000-0000-0000000000A6","date":818700000,"source":"record","priceCents":1500},
          {"id":"00000000-0000-0000-0000-0000000000A7","date":818899000,"source":"hologram","priceCents":5}
        ],
        "tags":[
          {"id":"00000000-0000-0000-0000-00000000007A","retailer":"homeDepot","capturedAt":818895000,"color":"yellow","colorConfidence":0.9,
           "title":"OLD TAG","priceCents":1600,"wasCents":7900,"tagDate":813000000,"sku":"1000000100","saysClearance":true,"lines":[],
           "kind":"clearance","hasWasMarker":true,"priceIsInferred":false,"isSmallInPhoto":false,"smallPrintWasRead":true}
        ]},
      "homeDepot|200":{"id":"homeDepot|200","note":"","signals":[],
        "observations":[{"id":"00000000-0000-0000-0000-0000000000B1","date":818897000,"source":"tag","priceCents":1,"wasCents":1798}],
        "tags":[
          {"id":"00000000-0000-0000-0000-00000000007B","retailer":"homeDepot","capturedAt":818897000,"color":"white","colorConfidence":0.9,
           "title":"OLD PENNY TAG","priceCents":1,"wasCents":1798,"sku":"1000000200","saysClearance":true,"lines":[],
           "kind":"penny","hasWasMarker":true,"priceIsInferred":true,"isSmallInPhoto":false,"smallPrintWasRead":true}
        ]},
      "homeDepot|300":{"id":"homeDepot|300"},
      "homeDepot|400":{"note":"a log with no id cannot be kept"}
    },
    "tagLog":[
      {"id":"00000000-0000-0000-0000-00000000007A","retailer":"homeDepot","capturedAt":818895000,"priceCents":1600,"kind":"clearance"},
      {"id":"00000000-0000-0000-0000-00000000007B","retailer":"homeDepot","capturedAt":818897000,"priceCents":1,"priceIsInferred":true,"kind":"penny"}
    ],
    "outcomes":[
      {"id":"00000000-0000-0000-0000-0000000000C2","date":818898000,"retailer":"homeDepot","itemID":"homeDepot|100","title":"Old item","sku":"1000000100","result":"penny","paidCents":1,"bought":1,"note":"","storeNumber":"4102"},
      {"id":"00000000-0000-0000-0000-0000000000C1","date":818896000,"retailer":"homeDepot","itemID":"homeDepot|100","title":"Old item","sku":"1000000100","result":"penny","paidCents":1,"bought":2,"leftBehind":0,"place":"topStock","note":"first","storeNumber":"4102","storeName":"Riverton"},
      {"id":"00000000-0000-0000-0000-0000000000C3","date":818898500,"retailer":"lowes","title":"A result this build has no name for","result":"teleported","bought":0,"note":""}
    ]}
    """

    private static func oldFileChecks() {
        let fileName = "trackercore-check-old.json"
        try? Data(oldFile.utf8).write(to: fileURL(fileName))
        let tracker = ClearanceTracker(fileName: fileName)
        check("old file: loads, leaving out only what cannot be decoded",
              "\(tracker.logs.keys.sorted().joined(separator: " ")) / \(tracker.tagLog.count) tags / \(tracker.outcomes.count) results",
              "homeDepot|100 homeDepot|200 homeDepot|300 / 2 tags / 2 results")
        let log = tracker.log(for: "homeDepot|100")
        check("old file: readings in date order; misread, orphan and unknown source gone; each result has its reading",
              text(log.observations), "1500 record, 1298 site, 1600 tag, 1 register, 1 register")
        check("old file: the tag reading is linked to its tag", "\(log.observations.first { $0.source == .tag }?.tagID?.uuidString.suffix(2) ?? "nil")", "7A")
        check("old file: register readings are linked to their results, oldest first",
              log.observations.filter { $0.source == .register }.map { String($0.outcomeID?.uuidString.suffix(2) ?? "nil") }.joined(separator: " "), "C1 C2")
        check("old file: old readings carry no marks", "\(log.observations.contains { $0.isInferred || $0.isOnlineOnly })", "false")
        check("old file: note, signals, last viewed and store fields survive",
              "\(log.note) / \(log.signals.map(\.rawValue).sorted()) / \(log.lastViewed != nil) / \(log.observations.first { $0.source == .site }?.stock ?? -1) / \(log.tags.first?.tagDate != nil)",
              "keep me / [\"dusty\"] / true / 4 / true")
        let penny = tracker.log(for: "homeDepot|200")
        check("old file: an inferred penny tag's reading is marked and is no step",
              "\(penny.observations.first?.isInferred ?? false) \(penny.observations.first?.tagID?.uuidString.suffix(2) ?? "nil") / \(text(penny.priceSteps))", "true 7B / none")
        check("old file: a log with nothing but its id", "\(tracker.log(for: "homeDepot|300").observations.count) \(tracker.log(for: "homeDepot|300").tags.count)", "0 0")
        check("old file: results keep their fields, no page number",
              "\(tracker.outcomes.map { String($0.id.uuidString.suffix(2)) }.joined(separator: " ")) / \(tracker.outcomes.last?.place?.rawValue ?? "nil") / \(tracker.outcomes.last?.pageID ?? "nil")",
              "C2 C1 / topStock / nil")
        // Changing something saves the file in this build's layout; it must load the same.
        tracker.setNote("still here", for: "homeDepot|100")
        let again = ClearanceTracker(fileName: fileName)
        check("old file: saved again and reloaded, nothing moves", "\(again.logs == tracker.logs) \(again.outcomes == tracker.outcomes) \(again.tagLog == tracker.tagLog)", "true true true")
        try? FileManager.default.removeItem(at: fileURL(fileName))

        let sparse = "trackercore-check-sparse.json"
        try? Data("{}".utf8).write(to: fileURL(sparse))
        let empty = ClearanceTracker(fileName: sparse)
        check("a file with no parts at all loads empty", "\(empty.logs.count) \(empty.tagLog.count) \(empty.outcomes.count)", "0 0 0")
        try? FileManager.default.removeItem(at: fileURL(sparse))

        // A real file from an earlier build, when one has been put in Application Support.
        if let name = ProcessInfo.processInfo.environment["PF_TRACKERCORE_OLDFILE"] {
            guard FileManager.default.fileExists(atPath: fileURL(name).path) else {
                info("old file \(name): not found in Application Support")
                return
            }
            let real = ClearanceTracker(fileName: name)
            info("old file \(name): \(real.logs.count) logs, \(real.tagLog.count) tags, \(real.outcomes.count) results")
            for id in real.logs.keys.sorted() {
                let log = real.log(for: id)
                let marks = log.observations.map { reading in
                    var mark = "\(reading.priceCents.map(String.init) ?? "nil") \(reading.source.rawValue)"
                    if reading.isInferred { mark += " inferred" }
                    if reading.tagID != nil { mark += " +tag" }
                    if reading.outcomeID != nil { mark += " +result" }
                    return mark
                }.joined(separator: ", ")
                info("old file \(id): \(log.tags.count) tags | readings: \(marks) | steps: \(text(log.priceSteps))")
            }
        }
    }

    // MARK: Tag-date window

    private static func windowChecks() {
        let today = calendar.startOfDay(for: now)
        func moment(_ day: Date, hour: Int, minute: Int = 0, second: Int = 0) -> Date {
            calendar.date(bySettingHour: hour, minute: minute, second: second, of: day) ?? day
        }
        let times = [moment(today, hour: 0, second: 1), moment(today, hour: 12), moment(today, hour: 23, minute: 59, second: 59)]
        // Days since the tag date, the phase, and how the count must read.
        // Weeks are full weeks ELAPSED since the tag date. The late window is days 49 to 91.
        let table: [(days: Int, phase: PennyWindow.Phase, starts: String)] = [
            (-2, .before, "Tag dated "), (0, .before, "Under a week on clearance (tag dated today)."), (1, .before, "Under a week on clearance (1 day)."),
            (6, .before, "Under a week on clearance (6 days)."), (7, .before, "1 week on clearance (7 days)."),
            (41, .before, "5 weeks on clearance (41 days)."),
            (42, .before, "6 weeks on clearance (42 days). PennyCentral's guide says Home Depot's late markdowns usually start 7 weeks after the tag date, about "),
            (48, .before, "6 weeks on clearance (48 days). PennyCentral's guide says Home Depot's late markdowns usually start 7 weeks after the tag date, about "),
            (49, .inside, "7 weeks on clearance (49 days). That is 7 to 13 weeks after the tag date"),
            (50, .inside, "7 weeks on clearance (50 days). That is 7 to 13 weeks after the tag date"),
            (63, .inside, "9 weeks on clearance (63 days). That is 7 to 13 weeks after the tag date"),
            (90, .inside, "12 weeks on clearance (90 days). That is 7 to 13 weeks after the tag date"),
            (91, .inside, "13 weeks on clearance (91 days). That is 7 to 13 weeks after the tag date"),
            (92, .after, "13 weeks on clearance (92 days). That is past the 7 to 13 weeks after the tag date."),
            (120, .after, "17 weeks on clearance (120 days). That is past the 7 to 13 weeks after the tag date."),
        ]
        for row in table {
            guard let day = calendar.date(byAdding: .day, value: -row.days, to: today) else { continue }
            // The tag reader stores noon; an edited date may be stored at any time of day.
            let stored = [moment(day, hour: 12), moment(day, hour: 0), moment(day, hour: 23, minute: 59)]
            var summaries: Set<String> = []
            var phases: Set<String> = []
            var counts: Set<Int> = []
            for tagDate in stored {
                guard let window = PennyWindow(tagDate: tagDate) else { continue }
                for time in times {
                    summaries.insert(window.summary(now: time))
                    phases.insert("\(window.phase(now: time))")
                    counts.insert(window.daysIn(now: time))
                }
            }
            let summary = summaries.first ?? ""
            let same = summaries.count == 1 && phases.count == 1 && counts == [row.days]
            check("window day \(row.days): one answer at midnight, noon and 23:59, tag stored at noon, 0:00 or 23:59",
                  "\(same) \(phases.sorted().joined(separator: "/")) \(summary.hasPrefix(row.starts))", "true \(row.phase) true")
            info("window day \(row.days): \(summary)")
            // Lowe's: the same count, and none of Home Depot's pattern.
            if row.days >= 0, let window = PennyWindow(tagDate: stored[0]) {
                let lowes = window.summary(for: .lowes, now: times[1])
                let count = row.starts.components(separatedBy: ").").first.map { $0 + ")." } ?? ""
                check("window day \(row.days), Lowe's: how long and nothing more",
                      "\(lowes == count + " Lowe's publishes no markdown schedule, so the date says how long and nothing more.") \(lowes.contains("13") && row.days / 7 != 13) \(lowes.contains("Home Depot"))",
                      "true false false")
                info("window day \(row.days), Lowe's: \(lowes)")
            }
            if row.phase == .before, row.days >= 0, let window = PennyWindow(tagDate: stored[0]) {
                // The date named as the start is never one that has already come.
                check("window day \(row.days): the start it names is still ahead", "\(window.opens > times[2])", "true")
            }
        }
        if let noon = calendar.date(byAdding: .day, value: -49, to: moment(today, hour: 12)), let window = PennyWindow(tagDate: noon) {
            check("window: tag date is taken back to the start of its day",
                  "\(window.tagDate == calendar.startOfDay(for: noon)) \(window.opens == today) \(window.weeksElapsed(now: now)) \(window.elapsedText(now: now)) | \(window.onClearanceText(now: now))", "true true 7 7 weeks | 7 weeks on clearance")
        }
        check("window: no tag date, no window", "\(PennyWindow(tagDate: nil) == nil)", "true")
    }

    // MARK: Export

    /// Splits CSV text into rows of cells, minding quoted cells.
    private static func cells(in csv: String) -> [[String]] {
        var rows: [[String]] = []
        var row: [String] = []
        var cell = String.UnicodeScalarView()
        var quoted = false
        var scalars = csv.unicodeScalars.makeIterator()
        var next = scalars.next()
        while let scalar = next {
            next = scalars.next()
            if quoted {
                if scalar == "\"", next == "\"" {
                    cell.append(scalar)
                    next = scalars.next()
                } else if scalar == "\"" {
                    quoted = false
                } else {
                    cell.append(scalar)
                }
            } else if scalar == "\"", cell.isEmpty {
                quoted = true
            } else if scalar == "," {
                row.append(String(cell))
                cell = String.UnicodeScalarView()
            } else if scalar == "\n" {
                row.append(String(cell))
                rows.append(row)
                row = []
                cell = String.UnicodeScalarView()
            } else {
                cell.append(scalar)
            }
        }
        return rows
    }

    private static func exportChecks() {
        let fileName = "trackercore-check-export.json"
        let tracker = ClearanceTracker(fileName: fileName, startEmpty: true)
        // Half past eleven at night, local time: the next day already in UTC for the Americas.
        let lateEvening = calendar.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 23, minute: 30)) ?? now
        let earlyMorning = calendar.date(from: DateComponents(year: 2026, month: 12, day: 13, hour: 0, minute: 30)) ?? now
        info("export: 23:30 local is \(lateEvening.formatted(.iso8601)) and 00:30 local is \(earlyMorning.formatted(.iso8601)) in UTC")

        var printed = tag(2998, was: 5997, hoursAgo: 0, tagDaysAgo: 23, title: "A\rB")
        printed.capturedAt = earlyMorning
        var inferred = tag(1, was: 1798, hoursAgo: 0, tagDaysAgo: 97, inferred: true, title: "PENNY, \"LAYOUT\"")
        inferred.capturedAt = lateEvening
        var printedPenny = tag(1, was: 1298, hoursAgo: 0, title: "-PRINTED PENNY")
        printedPenny.capturedAt = lateEvening
        tracker.noteTag(printed)
        tracker.noteTag(printedPenny)
        tracker.noteTag(inferred)
        tracker.add(RegisterOutcome(date: earlyMorning, retailer: .lowes, title: "+1 pack", sku: "@704513", result: .fullPrice,
                                    paidCents: 398, bought: 0, note: "\ttabbed", storeNumber: "2205"))
        tracker.add(RegisterOutcome(date: lateEvening, retailer: .homeDepot, title: "=SUM(A1:A2)", sku: "514706", result: .penny,
                                    paidCents: 1, bought: 3, leftBehind: 0, place: .topStock, note: "line one\r\nline two, with a comma",
                                    storeNumber: "4102"))
        let csv = tracker.exportCSV()
        let rows = cells(in: csv)
        let column = Dictionary(uniqueKeysWithValues: (rows.first ?? []).enumerated().map { ($0.element, $0.offset) })
        func value(_ row: Int, _ name: String) -> String {
            guard rows.indices.contains(row), let index = column[name], rows[row].indices.contains(index) else { return "<missing>" }
            return rows[row][index]
        }
        check("export: header", csv.components(separatedBy: "\n").first ?? "", ClearanceTracker.csvHeader)
        check("export: every row has every column", "\(rows.count) rows, \(Set(rows.map(\.count)).sorted())", "6 rows, [19]")
        check("export: register row at 23:30 is that local day", value(1, "date"), "2026-12-13")
        check("export: register row at 00:30 is that local day", value(2, "date"), "2026-12-13")
        check("export: tag rows are local days too", "\(value(3, "date")) \(value(5, "date"))", "2026-12-13 2026-12-13")
        if let tagDay = printed.tagDate {
            let parts = calendar.dateComponents([.year, .month, .day], from: tagDay)
            check("export: tag date is the local day printed on the tag", value(5, "tag_date"),
                  String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0))
        }
        check("export: a register 1¢ is a price", "\(value(1, "price")) / tag_price \"\(value(1, "tag_price"))\" / \(value(1, "result"))", "0.01 / tag_price \"\" / Rang up 1¢")
        check("export: an inferred penny is no price in any column",
              "price \"\(value(3, "price"))\" tag_price \"\(value(3, "tag_price"))\" was \(value(3, "was")) / \(value(3, "result")) / \(value(3, "note"))",
              "price \"\" tag_price \"\" was 17.98 / Looks like a penny tag / Price not read: the tag is laid out like a penny tag")
        check("export: a printed tag price goes in tag_price, never in price",
              "price \"\(value(5, "price"))\" tag_price \(value(5, "tag_price"))", "price \"\" tag_price 29.98")
        check("export: a printed 1¢ is said in the note, not written as a price",
              "price \"\(value(4, "price"))\" tag_price \"\(value(4, "tag_price"))\" / \(value(4, "result")) / \(value(4, "note"))",
              "price \"\" tag_price \"\" / Tag prints 1¢ / Tag prints 1¢. Only the register can confirm that price.")
        check("export: no tag row is called a penny tag outright",
              "\(rows.dropFirst().filter { $0.first == "tag" }.map { value(rows.firstIndex(of: $0) ?? 0, "result") })",
              "[\"Looks like a penny tag\", \"Tag prints 1¢\", \"Clearance tag\"]")
        check("export: 0.01 is a cell's value only where the register showed it",
              "\(rows.indices.dropFirst().filter { rows[$0].contains("0.01") }.map { "\(value($0, "type")) \(value($0, "result"))" })", "[\"register Rang up 1¢\"]")
        check("export: cells that start like a formula are made text",
              "\(value(1, "title")) | \(value(2, "title")) | \(value(2, "sku")) | \(value(4, "title")) | \(value(2, "note") == "'\ttabbed")",
              "'=SUM(A1:A2) | '+1 pack | '@704513 | '-PRINTED PENNY | true")
        check("export: a note with CR LF and a comma comes back whole", "\(value(1, "note") == "line one\r\nline two, with a comma")", "true")
        check("export: a lone carriage return is quoted", "\(csv.contains("\"A\rB\"")) \(value(5, "title") == "A\rB")", "true true")
        check("export: quotes are doubled", "\(csv.contains("\"PENNY, \"\"LAYOUT\"\"\"")) \(value(3, "title"))", "true PENNY, \"LAYOUT\"")
        check("export: numbers are left alone", "\(value(1, "bought")) \(value(1, "left_behind")) \(value(2, "price")) \(value(1, "store"))", "3 0 3.98 4102")
        check("csvCell", "\(ClearanceTracker.csvCell(nil))|\(ClearanceTracker.csvCell("plain"))|\(ClearanceTracker.csvCell("a,b"))|\(ClearanceTracker.csvCell("@x"))|\(ClearanceTracker.csvCell("5-pack"))",
              "|plain|\"a,b\"|'@x|5-pack")
        for line in csv.split(separator: "\n", omittingEmptySubsequences: true) {
            // Control characters are spelled out so each row prints on one line.
            let shown = line.unicodeScalars.map { $0 == "\r" ? "\\r" : $0 == "\n" ? "\\n" : $0 == "\t" ? "\\t" : String($0) }.joined()
            info("export row: \(shown)")
        }
        try? FileManager.default.removeItem(at: fileURL(fileName))
    }

    // MARK: Second pass: edge cases

    private static func edgeChecks() {
        // Nothing at all, and one reading only. A six-digit SKU in the ID.
        let empty = TrackLog(id: "homeDepot|514706")
        check("empty log: every figure is empty",
              "\(text(empty.priceSteps)) / \(empty.lowestPriceCents.map(String.init) ?? "nil") / \(text(empty.unseenChange)) / \(empty.pageSource?.rawValue ?? "nil") / \(text(empty.series(from: .site))) / \(signal("dropping", log: empty))",
              "none / nil / none / nil / none / absent")
        check("empty log: a six-digit SKU still names the retailer", "\(empty.retailer?.rawValue ?? "nil") \(empty.tagBottomCents)", "homeDepot 1")
        let single = history([reading(.site, 1298, days: 1)])
        check("single reading: a step, the lowest, no change, no trend",
              "\(text(single.priceSteps)) / \(single.lowestPriceCents ?? -1) / \(text(single.unseenChange)) / \(signal("dropping", log: single))",
              "1298 site / 1298 / none / absent")

        // A price of zero is a misread ("$000" on a tag, an empty price box on a page).
        let zero = history([
            reading(.site, 1298, days: 3), reading(.site, 0, days: 2), reading(.tag, 0, days: 1),
            reading(.record, 0, days: 0.6), reading(.register, 0, days: 0.5),
        ])
        check("a price of zero is never a price", "\(text(zero.priceSteps)) / \(zero.lowestPriceCents ?? -1) / \(text(zero.unseenChange))",
              "1298 site / 1298 / none")

        // The page reaches the price a tag showed first, then goes lower.
        let followed = history([
            reading(.site, 5900, days: 10), reading(.tag, 2998, days: 5), reading(.site, 2998, days: 3), reading(.site, 2500, days: 1),
        ])
        check("page follows a tag: the page's own series keeps its step", text(followed.series(from: .site)), "5900 site, 2998 site, 2500 site")
        check("page follows a tag: the change is the page's last step", text(followed.unseenChange), "2998 to 2500")
        let rows = followed.priceSteps.map { step in
            "\(step.priceCents ?? -1) \(step.source.rawValue) after \(followed.previous(of: step)?.priceCents.map(String.init) ?? "nothing")"
        }.joined(separator: ", ")
        check("each step is measured against the one before it from its own source",
              rows, "5900 site after nothing, 2998 tag after nothing, 2500 site after 2998")
        let otherStore = history([
            reading(.site, 5900, days: 10, store: "0777"), reading(.site, 4900, days: 5, store: "4102"), reading(.site, 3900, days: 1, store: "4102"),
        ])
        check("a step is never measured against another store's reading",
              otherStore.priceSteps.map { "\($0.priceCents ?? -1) after \(otherStore.previous(of: $0)?.priceCents.map(String.init) ?? "nothing")" }.joined(separator: ", "),
              "5900 after nothing, 4900 after nothing, 3900 after 4900")
        let shownSince = history([reading(.site, 5997, days: 3, onlineOnly: true), reading(.site, 2998, days: 1)])
        check("online-only reading: none once the page has shown the store's price since",
              "\(text([shownSince.onlineOnlyReading].compactMap { $0 })) / \(text([history([reading(.site, 2998, days: 3), reading(.site, 5997, days: 1, onlineOnly: true)]).onlineOnlyReading].compactMap { $0 }))",
              "none / 5997 site")
        let back = history([reading(.site, 1298, days: 5), reading(.site, 998, days: 3), reading(.site, 1298, days: 1)])
        check("down and back up: not a drop", signal("dropping", log: back), "notMet | No drop on the store page since you started tracking it.")
        check("down and back up: the change is the rise", text(back.unseenChange), "998 to 1298")

        // Lowe's: a 2¢ page price and a 2¢ register result count; tags up to 6¢ and a 2¢ record do not.
        let lowes = history([
            reading(.site, 398, days: 9), reading(.tag, 6, days: 8), reading(.tag, 2, days: 7, inferred: true), reading(.record, 2, days: 6),
            reading(.site, 2, days: 5), reading(.register, 2, days: 4),
        ], id: "lowes|5120447")
        check("Lowe's: 2¢ only from the page or the register (a tag's 6¢ is an ordinary price)", text(lowes.priceSteps), "398 site, 6 tag, 2 site")
        check("Lowe's: lowest is the page's 2¢", text([lowes.lowestReading].compactMap { $0 }), "2 site")
        var lowesRecordOnly = lowes
        lowesRecordOnly.observations.removeAll { $0.source == .site || $0.source == .register || $0.priceCents == 6 }
        lowesRecordOnly.observations.append(reading(.tag, 2, days: 3))
        check("Lowe's: tags and a record at 2¢ give no price at all",
              "\(text(lowesRecordOnly.priceSteps)) / \(lowesRecordOnly.lowestPriceCents.map(String.init) ?? "nil")", "none / nil")

        // Signals at the bottom of the range.
        var lowesTagLog = TrackLog(id: "lowes|5120447")
        lowesTagLog.tags = [tag(5, was: 4998, hoursAgo: 2, retailer: .lowes)]
        check("deep cut: a Lowe's tag printing 5¢ is a markdown, and never 100% off", signal("deepCut", log: lowesTagLog),
              "met | Over 99% off the WAS price on the shelf tag.")
        lowesTagLog.tags = [tag(2, was: 4998, hoursAgo: 2, retailer: .lowes)]
        check("deep cut: a Lowe's tag printing 2¢ does not tick the signal", signal("deepCut", log: lowesTagLog),
              "unknown | Tag prints 2¢ against a WAS price of $49.98. That is the bottom price, not a markdown stage. Only the register can confirm it.")
        var pennyPage = ProductSnapshot(retailer: .homeDepot, title: "Penny page")
        pennyPage.priceCents = 1
        pennyPage.wasCents = 1298
        check("deep cut: a 1¢ page price is said as what the page shows, not a percentage, and does not tick the signal",
              signal("deepCut", snapshot: pennyPage, log: nil),
              "unknown | The store page shows 1¢ against a WAS price of $12.98. That is the bottom price, not a markdown stage.")
        var pennyRecord = pennyPage
        pennyRecord.sourceName = ClearanceFinderService.sourceName
        pennyRecord.checkedText = "Updated 3 days ago"
        pennyRecord.fetchedAt = now
        var shownPage = pennyPage
        shownPage.priceCents = 998
        var printedLogForTitles = TrackLog(id: "homeDepot|1")
        printedLogForTitles.tags = [tag(1, was: 1298, hoursAgo: 2)]
        check("deep cut: a record at 1¢ is a record with its age, and does not tick the signal",
              signal("deepCut", snapshot: pennyRecord, log: nil),
              "unknown | The PennyCentral record lists 1¢ against a WAS price of $12.98. That is the bottom price, not a markdown stage.")
        check("reported: a record at 1¢ is a lead with its age, like a report", signal("reported", snapshot: pennyRecord, log: nil),
              "met | PennyCentral recorded 1¢ at this store, updated 3 days ago. A record from earlier, not a live price and not a register scan.")
        func summary(_ snapshot: ProductSnapshot) -> String {
            SignalStack.verdict(SignalStack.build(snapshot: snapshot, lead: nil, log: nil, now: now), retailer: snapshot.retailer)
        }
        check("summary: a page at the bottom price is not 'nothing points to 1¢'",
              "\(summary(pennyPage)) | \(summary(pennyRecord)) | \(summary(shownPage))",
              "The store page already shows 1¢. Only the register can confirm it. | One signal on its own means little. Look for a second. | Nothing points to 1¢ yet.")
        var lowesFamily = TrackLog(id: "lowes|5120447")
        lowesFamily.tags = [tag(1247, was: 4998, hoursAgo: 2, retailer: .lowes)]
        check("manual signals: nothing 'pennied' at Lowe's",
              "\(SignalStack.build(snapshot: nil, lead: nil, log: lowesFamily, now: now).first { $0.manual == .familyPennied }?.title ?? "") | \(SignalStack.build(snapshot: nil, lead: nil, log: printedLogForTitles, now: now).first { $0.manual == .familyPennied }?.title ?? "")",
              "Others in its line rang up 2¢ | Others in its line have pennied")
        // A bottom price on the page beside an ordinary tag: the tag's own percentage stands.
        var besideLog = TrackLog(id: "homeDepot|1")
        besideLog.tags = [tag(2998, was: 5997, hoursAgo: 2)]
        check("deep cut: a 1¢ page beside a 50% tag is not ticked by the page", signal("deepCut", snapshot: pennyPage, log: besideLog),
              "notMet | 50% off the WAS price on the shelf tag.")
        var lowesPage = ProductSnapshot(retailer: .lowes, title: "Bottom page")
        lowesPage.priceCents = 2
        lowesPage.wasCents = 4998
        check("deep cut: a Lowe's page at 2¢", signal("deepCut", snapshot: lowesPage, log: nil),
              "unknown | The store page shows 2¢ against a WAS price of $49.98. That is the bottom price, not a markdown stage.")
        let futureWeek = SignalStack.build(snapshot: nil, lead: nil, log: {
            var log = TrackLog(id: "homeDepot|1")
            log.tags = [tag(2998, was: 5997, hoursAgo: 1, tagDaysAgo: -400)]
            return log
        }(), now: now).first { $0.id == "tagDate" }
        check("tag date: a date far ahead is unknown, not met", "\(futureWeek.map { "\($0.state)" } ?? "absent")", "unknown")
    }

    private static func edgeTrackerChecks() {
        let fileName = "trackercore-check-edge.json"
        try? FileManager.default.removeItem(at: fileURL(fileName))
        let tracker = ClearanceTracker(fileName: fileName, startEmpty: true)
        let itemA = "homeDepot|1000000009", itemB = "homeDepot|514706"

        // A reading whose SKU was misread goes to the wrong item; corrected, it must leave it.
        let wrong = tag(1, was: 1298, hoursAgo: 3, tagDaysAgo: 60)
        tracker.noteTag(wrong)
        tracker.attach(wrong, to: itemA)
        var right = wrong
        right.sku = "514706"
        tracker.noteTag(right)
        tracker.attach(right, to: itemB)
        check("corrected SKU: the reading moves to its item and leaves the wrong one",
              "A \(tracker.log(for: itemA).tags.count) tags \(tracker.log(for: itemA).observations.count) readings \(tracker.log(for: itemA).tagDate == nil) | B \(tracker.log(for: itemB).tags.count) tags \(tracker.log(for: itemB).observations.count) readings",
              "A 0 tags 0 readings true | B 1 tags 1 readings")
        var nowhere = right
        nowhere.sku = "1000000777"
        tracker.noteTag(nowhere)
        check("corrected SKU that matches no tracked item: the reading leaves the item it was on",
              "B \(tracker.log(for: itemB).tags.count) tags \(tracker.log(for: itemB).observations.count) readings / \(tracker.tagLog.count) in the tag log",
              "B 0 tags 0 readings / 1 in the tag log")
        var repriced = nowhere
        repriced.priceCents = 1600
        tracker.attach(nowhere, to: itemA)
        tracker.noteTag(repriced)
        check("a corrected price with the same numbers stays where it is until attached again",
              "\(tracker.log(for: itemA).tags.count) tags", "1 tags")
        tracker.attach(repriced, to: itemA)
        check("…and then replaces", text(tracker.log(for: itemA).observations), "1600 tag")
        tracker.removeTags([repriced.id])

        // Thirteen tags on one item: twelve copies kept, the newest among them.
        var ids: [UUID] = []
        for index in 0..<13 {
            let one = tag(2000 + index, was: 7900, hoursAgo: Double(100 - index))
            ids.append(one.id)
            tracker.noteTag(one)
            tracker.attach(one, to: itemA)
        }
        let kept = tracker.log(for: itemA)
        check("thirteen tags: twelve copies kept, newest first, the oldest dropped",
              "\(kept.tags.count) \(kept.tags.first?.id == ids.last) \(kept.tags.contains { $0.id == ids[0] })", "12 true false")
        tracker.removeTags([ids[0]])
        check("deleting a tag whose copy was dropped still takes its reading out",
              "\(tracker.log(for: itemA).observations.contains { $0.tagID == ids[0] }) \(tracker.log(for: itemA).observations.count)", "false 12")
        tracker.removeTags(Set(ids))
        check("deleting every tag leaves nothing behind", "\(tracker.log(for: itemA).tags.count) \(tracker.log(for: itemA).observations.count) \(tracker.tagLog.count)", "0 0 0")
        tracker.removeTags([UUID()])
        tracker.removeOutcomes([UUID()])

        // A result saved again under the same id.
        var result = RegisterOutcome(date: ago(days: 1), retailer: .homeDepot, itemID: itemA, title: "Edge", result: .clearancePrice,
                                     paidCents: 1092, bought: 1, storeNumber: "4102")
        tracker.add(result)
        result.paidCents = 874
        tracker.add(result)
        check("a result saved again replaces its reading", "\(text(tracker.log(for: itemA).observations)) / \(tracker.outcomes.count) result", "874 register / 1 result")
        result.result = .notFound
        result.paidCents = nil
        tracker.add(result)
        check("…and takes it out when it no longer has a price", text(tracker.log(for: itemA).observations), "none")
        result.result = .penny
        result.paidCents = 1
        result.itemID = itemB
        tracker.add(result)
        check("…and moves with it to another item",
              "A \(text(tracker.log(for: itemA).observations)) | B \(text(tracker.log(for: itemB).observations))", "A none | B 1 register")
        tracker.removeOutcomes([result.id])
        check("…and goes when the result is deleted", text(tracker.log(for: itemB).observations), "none")

        // Page readings: repeats, another store, a reading with stock and no price, an older reading arriving late.
        func page(_ cents: Int?, hours: Double, store: String = "4102", stock: Int? = nil) -> PriceObservation {
            PriceObservation(date: ago(hours: hours), source: .site, priceCents: cents, stock: stock, storeNumber: store)
        }
        tracker.record(page(1298, hours: 50), for: itemB)
        tracker.record(page(1298, hours: 40), for: itemB)
        tracker.record(page(1298, hours: 30, store: "0777"), for: itemB)
        tracker.record(page(nil, hours: 20, stock: 0), for: itemB)
        tracker.record(page(nil, hours: 19), for: itemB)
        tracker.record(page(998, hours: 60), for: itemB)
        let pageLog = tracker.log(for: itemB)
        check("page readings: repeat skipped, other store kept, stock-only kept, nothing-at-all skipped, kept oldest first",
              "\(pageLog.observations.count) \(pageLog.observations.map(\.date) == pageLog.observations.map(\.date).sorted()) \(text(pageLog.priceSteps))",
              "4 true 998 site, 1298 site")
        check("page readings: a change is only looked for at the store read last",
              "\(text(pageLog.unseenChange)) / \(text(pageLog.series(from: .site)))", "none / 1298 site")
        tracker.markViewed(itemB)
        tracker.record(PriceObservation(date: Date.now.addingTimeInterval(60), source: .site, priceCents: 798, storeNumber: "0777"), for: itemB)
        check("a new price after the last visit is unseen", text(tracker.log(for: itemB).unseenChange), "1298 to 798")
        tracker.markViewed("homeDepot|never-tracked")
        check("marking an untracked item viewed makes no log", "\(tracker.logs["homeDepot|never-tracked"] == nil)", "true")

        // The history is capped; the newest readings are the ones kept.
        let capped = "homeDepot|cap"
        for index in 0..<130 {
            tracker.record(PriceObservation(date: ago(hours: Double(200 - index)), source: .site, priceCents: 5000 - index), for: capped)
        }
        let cap = tracker.log(for: capped).observations
        check("history cap", "\(cap.count) \(cap.first?.priceCents ?? -1) \(cap.last?.priceCents ?? -1)", "120 4990 4871")

        // Tally: a result with no store number belongs to no store.
        tracker.add(RegisterOutcome(date: ago(days: 1), retailer: .lowes, title: "No store", result: .penny, paidCents: 2, bought: 1))
        check("tally: no store number, no store", "\(tracker.tally().tests) \(tracker.tally(retailer: .lowes, storeNumber: "2205").tests)", "1 0")
        check("tally: empty summary", ClearanceTracker(fileName: "trackercore-check-none.json", startEmpty: true).tally().summary, "No register tests logged yet.")
        try? FileManager.default.removeItem(at: fileURL(fileName))
    }

    /// A second file in the earlier builds' layout, written by hand: readings out of date
    /// order, one with no id, a tag reading whose tag is no longer attached, a tag attached at
    /// a price the earlier build had already logged (so it logged nothing), a register
    /// reading whose result was deleted, and results for an item that is no longer tracked.
    private static let secondOldFile = """
    {"logs":{
      "homeDepot|514706":{"id":"homeDepot|514706","note":"","signals":["noHome"],"observations":[
        {"id":"00000000-0000-0000-0000-0000000000D3","date":819000000,"source":"site","priceCents":998,"stock":2,"storeNumber":"4102"},
        {"id":"00000000-0000-0000-0000-0000000000D1","date":818000000,"source":"site","priceCents":1298,"stock":4,"storeNumber":"4102"},
        {"date":818500000,"source":"tag","priceCents":1},
        {"id":"00000000-0000-0000-0000-0000000000D4","date":819100000,"source":"tag","priceCents":1,"wasCents":1298}
      ],"tags":[
        {"id":"00000000-0000-0000-0000-0000000000E2","retailer":"homeDepot","capturedAt":819200000,"color":"yellow","colorConfidence":0.9,
         "priceCents":1,"wasCents":1298,"sku":"514706","saysClearance":true,"lines":[],"kind":"penny","hasWasMarker":true,
         "priceIsInferred":true,"isSmallInPhoto":false,"smallPrintWasRead":true},
        {"id":"00000000-0000-0000-0000-0000000000E1","retailer":"homeDepot","capturedAt":819100000,"color":"yellow","colorConfidence":0.9,
         "priceCents":1,"wasCents":1298,"sku":"514706","saysClearance":true,"lines":[],"kind":"penny","hasWasMarker":true,
         "priceIsInferred":true,"isSmallInPhoto":false,"smallPrintWasRead":true}
      ]},
      "lowes|5120447":{"id":"lowes|5120447","note":"","signals":[],"observations":[
        {"id":"00000000-0000-0000-0000-0000000000D5","date":819000000,"source":"tag","priceCents":5,"storeNumber":"2205"},
        {"id":"00000000-0000-0000-0000-0000000000D6","date":819050000,"source":"register","priceCents":2,"storeNumber":"2205"},
        {"id":"00000000-0000-0000-0000-0000000000D7","date":819060000,"source":"register","priceCents":398}
      ],"tags":[
        {"id":"00000000-0000-0000-0000-0000000000E3","retailer":"lowes","capturedAt":819000000,"color":"yellow","colorConfidence":0.9,
         "priceCents":5,"wasCents":4998,"sku":"5120447","saysClearance":true,"lines":[],"kind":"penny","hasWasMarker":true,
         "priceIsInferred":false,"isSmallInPhoto":false,"smallPrintWasRead":true,"storeNumber":"2205"}
      ]}
    },
    "tagLog":[],
    "outcomes":[
      {"id":"00000000-0000-0000-0000-0000000000F1","date":819050000,"retailer":"lowes","itemID":"lowes|5120447","title":"Shop light","result":"penny","paidCents":2,"bought":1,"note":"","storeNumber":"2205"},
      {"id":"00000000-0000-0000-0000-0000000000F2","date":819055000,"retailer":"lowes","itemID":"lowes|9999999","title":"No longer tracked","result":"penny","paidCents":2,"bought":1,"note":""},
      {"id":"00000000-0000-0000-0000-0000000000F3","date":819056000,"retailer":"lowes","itemID":"lowes|5120447","title":"Shop light","result":"notFound","bought":0,"note":""}
    ]}
    """

    private static func edgeOldFileChecks() {
        func marks(_ log: TrackLog) -> String {
            log.observations.map { reading in
                var mark = "\(reading.priceCents.map(String.init) ?? "nil") \(reading.source.rawValue)"
                if reading.isInferred { mark += " inferred" }
                if let tagID = reading.tagID { mark += " tag \(tagID.uuidString.suffix(2))" }
                if let outcomeID = reading.outcomeID { mark += " result \(outcomeID.uuidString.suffix(2))" }
                return mark
            }.joined(separator: ", ")
        }
        let fileName = "trackercore-check-old2.json"
        try? Data(secondOldFile.utf8).write(to: fileURL(fileName))
        let tracker = ClearanceTracker(fileName: fileName)
        check("second old file: loads; no log is made for an item no longer tracked",
              "\(tracker.logs.keys.sorted().joined(separator: " ")) / \(tracker.outcomes.count) results", "homeDepot|514706 lowes|5120447 / 3 results")
        let home = tracker.log(for: "homeDepot|514706")
        // The loose 1¢ tag reading has no tag left to say whether its price was printed, so it
        // is kept marked as not read: it can never be shown as a price read from a tag.
        check("second old file: date order, each attached tag has one marked reading, the loose 1¢ tag reading is marked too",
              marks(home), "1298 site, 1 tag inferred, 998 site, 1 tag inferred tag E1, 1 tag inferred tag E2")
        check("second old file: no 1¢ reaches a step, the lowest or a change",
              "\(text(home.priceSteps)) / \(home.lowestPriceCents ?? -1) / \(text(home.unseenChange))", "1298 site, 998 site / 998 / 1298 to 998")
        let lowes = tracker.log(for: "lowes|5120447")
        check("second old file: Lowe's tag linked, kept result linked, deleted result's reading gone, not-found adds none",
              marks(lowes), "5 tag tag E3, 2 register result F1")
        check("second old file: Lowe's steps (a tag's 5¢ is an ordinary price at Lowe's)", "\(text(lowes.priceSteps)) / \(text([lowes.lowestReading].compactMap { $0 }))", "5 tag, 2 register / 2 register")
        removeWithAsides(fileName)

        // What this build writes carries its version, and loads back without being converted again.
        let fresh = "trackercore-check-fresh.json"
        try? FileManager.default.removeItem(at: fileURL(fresh))
        let writer = ClearanceTracker(fileName: fresh, startEmpty: true)
        writer.record(PriceObservation(date: ago(days: 1), source: .register, priceCents: 1), for: "homeDepot|1")
        let written = (try? String(contentsOf: fileURL(fresh), encoding: .utf8)) ?? ""
        check("a file from this build says its version", "\(written.contains("\"version\":2"))", "true")
        check("…and a register reading with no result is not dropped on load (only an old file is converted)",
              text(ClearanceTracker(fileName: fresh).log(for: "homeDepot|1").observations), "1 register")
        try? FileManager.default.removeItem(at: fileURL(fresh))

        // Not a tracker file at all.
        let junk = "trackercore-check-junk.json"
        try? Data("[1,2,3]".utf8).write(to: fileURL(junk))
        let none = ClearanceTracker(fileName: junk)
        check("a file that is not a tracker file loads as empty, without a crash", "\(none.logs.count) \(none.tagLog.count) \(none.outcomes.count)", "0 0 0")
        removeWithAsides(junk)
    }

    private static func edgeWindowChecks() {
        let today = calendar.startOfDay(for: now)
        var wrong: [String] = []
        for days in -5...140 {
            guard let day = calendar.date(byAdding: .day, value: -days, to: today),
                  let stored = calendar.date(bySettingHour: 12, minute: 0, second: 0, of: day),
                  let window = PennyWindow(tagDate: stored) else {
                wrong.append("\(days): no window")
                continue
            }
            for hour in [0, 11, 12, 13, 23] {
                guard let time = calendar.date(bySettingHour: hour, minute: 30, second: 0, of: today) else { continue }
                let summary = window.summary(now: time)
                let phase = window.phase(now: time)
                let expected: PennyWindow.Phase = days < 49 ? .before : days <= 91 ? .inside : .after
                var problems: [String] = []
                if window.daysIn(now: time) != days { problems.append("days \(window.daysIn(now: time))") }
                if phase != expected { problems.append("phase \(phase)") }
                if window.weekNumber(now: time) != max(days, 0) / 7 + 1 { problems.append("week \(window.weekNumber(now: time))") }
                if window.isAhead(now: time) != (days < 0) { problems.append("ahead") }
                let lowes = window.summary(for: .lowes, now: time)
                let row = window.rowText(retailer: .homeDepot, now: time)
                let lowesRow = window.rowText(retailer: .lowes, now: time)
                // No ordinal weeks anywhere ("Week 10"), and no en dash ranges.
                for text in [summary, lowes, row, lowesRow] where text.contains("Week ") || text.contains("–") || text.contains("—") {
                    problems.append("ordinal week or dash")
                }
                if days < 0 {
                    if !summary.hasPrefix("Tag dated ") { problems.append("future wording") }
                    if !row.hasPrefix("Tag dated ") || !lowesRow.hasPrefix("Tag dated ") { problems.append("future row wording") }
                } else {
                    let weeks = days / 7
                    let count = weeks == 0 ? "Under a week on clearance (" : "\(weeks) week\(weeks == 1 ? "" : "s") on clearance (\(days) days)."
                    if !summary.hasPrefix(count) { problems.append("week wording") }
                    if !lowes.hasPrefix(count) || lowes.contains("Home Depot") || lowes.contains("usually") { problems.append("Lowe's wording") }
                    let rowCount = weeks == 0 ? "under a week on clearance" : "\(weeks) week\(weeks == 1 ? "" : "s") on clearance"
                    if lowesRow.lowercased() != rowCount { problems.append("Lowe's row \(lowesRow)") }
                    if !row.lowercased().hasPrefix(rowCount + " · ") { problems.append("row \(row)") }
                    if row.hasSuffix("· 7 to 13 weeks after the tag date") != (expected == .inside) { problems.append("row inside wording") }
                    if summary.contains("That is 7 to 13 weeks after the tag date") != (expected == .inside) { problems.append("inside wording") }
                    if summary.contains("past the 7 to 13 weeks after the tag date") != (expected == .after) { problems.append("passed wording") }
                    if summary.contains("usually start") != (expected == .before) { problems.append("before wording") }
                    // Never "inside" with fewer than 7 full weeks, never "before" with 7 or more.
                    if expected == .inside, !(7...13).contains(days / 7) { problems.append("inside at \(days / 7) full weeks") }
                    if expected == .before, days / 7 >= 7 { problems.append("before at 7 full weeks") }
                    if expected == .before, window.opens <= time { problems.append("names a start that has come") }
                }
                if !problems.isEmpty { wrong.append("day \(days) at \(hour):30: \(problems.joined(separator: ", ")) | \(summary)") }
            }
        }
        check("window: every day from 5 ahead to 140 back, at five times of day", wrong.isEmpty ? "consistent" : wrong.joined(separator: " || "), "consistent")
        for days in [-400, -1, 42, 48, 49, 90, 91, 92] {
            if let day = calendar.date(byAdding: .day, value: -days, to: today), let window = PennyWindow(tagDate: day) {
                info("window (second pass) day \(days): \(window.summary(now: now)) | row: \(window.rowText(retailer: .homeDepot, now: now)) | Lowe's row: \(window.rowText(retailer: .lowes, now: now))")
            }
        }
    }

    private static func edgeExportChecks() {
        let fileName = "trackercore-check-export2.json"
        try? FileManager.default.removeItem(at: fileURL(fileName))
        let tracker = ClearanceTracker(fileName: fileName, startEmpty: true)
        check("export: nothing logged gives the header alone", tracker.exportCSV(), ClearanceTracker.csvHeader + "\n")
        tracker.noteTag(tag(2, was: 4998, hoursAgo: 5, retailer: .lowes, title: "LOWES TWO"))
        tracker.noteTag(tag(3, was: 4998, hoursAgo: 4, retailer: .lowes, title: "LOWES THREE"))
        var lowesInferred = tag(2, was: 4998, hoursAgo: 4.5, inferred: true, retailer: .lowes, title: "LOWES UNREAD")
        lowesInferred.kind = TagRules.kind(of: lowesInferred)
        tracker.noteTag(lowesInferred)
        tracker.noteTag(tag(7, was: 4998, hoursAgo: 3, retailer: .lowes, title: "LOWES SEVEN"))
        tracker.noteTag(tag(nil, was: nil, hoursAgo: 2, title: nil))
        tracker.noteTag(tag(0, was: 1298, hoursAgo: 1, title: "ZERO"))
        tracker.add(RegisterOutcome(date: ago(hours: 6), retailer: .lowes, title: "Lowe's two", result: .penny, paidCents: 2, bought: 1,
                                    note: "\r", storeNumber: "-12"))
        tracker.add(RegisterOutcome(date: ago(hours: 7), retailer: .homeDepot, title: "Blocked", result: .stopSale, bought: 0))
        let rows = cells(in: tracker.exportCSV())
        let column = Dictionary(uniqueKeysWithValues: (rows.first ?? []).enumerated().map { ($0.element, $0.offset) })
        func row(titled title: String) -> [String] { rows.first { $0.indices.contains(column["title"] ?? 0) && $0[column["title"] ?? 0] == title } ?? [] }
        func value(_ title: String, _ name: String) -> String {
            let cells = row(titled: title)
            guard let index = column[name], cells.indices.contains(index) else { return "<missing>" }
            return cells[index]
        }
        check("export (second pass): every row has every column", "\(rows.count) rows, \(Set(rows.map(\.count)).sorted())", "9 rows, [19]")
        check("export: a Lowe's tag at 2¢ is words, 3¢ and 7¢ are tag prices",
              "\(value("LOWES TWO", "tag_price"))|\(value("LOWES TWO", "result"))|\(value("LOWES TWO", "note"))|\(value("LOWES THREE", "tag_price"))|\(value("LOWES THREE", "note"))|\(value("LOWES SEVEN", "tag_price"))|\(value("LOWES SEVEN", "note"))",
              "|Tag prints 2¢|Tag prints 2¢. Only the register can confirm that price.|0.03||0.07|")
        check("export: a Lowe's tag whose price was not read is never a penny tag and has no price",
              "\(value("LOWES UNREAD", "tag_price"))|\(value("LOWES UNREAD", "price"))|\(value("LOWES UNREAD", "result"))|\(value("LOWES UNREAD", "note").contains("penny"))",
              "||Price not read|false")
        check("export: a tag with no price and no title", "\(value("", "type"))|\(value("", "tag_price"))|\(value("", "price"))|\(value("", "note"))", "tag|||")
        check("export: a tag price of zero is not written, as a price or in words", "\(value("ZERO", "tag_price"))|\(value("ZERO", "price"))|\(value("ZERO", "note"))", "||")
        check("export: Lowe's register 2¢ is a price; a blocked sale has none",
              "\(value("Lowe's two", "price"))|\(value("Lowe's two", "result"))|\(value("Blocked", "price"))|\(value("Blocked", "result"))",
              "0.02|Rang up 2¢||Register blocked the sale")
        check("export: a store number that starts with a minus and a note that is one carriage return",
              "\(value("Lowe's two", "store"))|\(value("Lowe's two", "note") == "'\r")", "'-12|true")
        let bottoms = rows.dropFirst().filter { cells in cells.contains { ["0.00", "0.01", "0.02"].contains($0) } }
            .map { $0[column["type"] ?? 0] }
        check("export: a bottom price is a cell only on a register row", "\(bottoms)", "[\"register\"]")
        try? FileManager.default.removeItem(at: fileURL(fileName))
    }

    // MARK: Second pass: the tracked list's figures

    /// The Tracker list works out "since saved" and its "New:" line itself. These hold it to
    /// the same rule as the core: a change is one source against itself, at one store.
    private static func edgeRowChecks() {
        func recently(hours: Double) -> Date { Date.now.addingTimeInterval(-hours * 3_600) }
        func seen(_ source: PriceObservation.Source, _ cents: Int, hours: Double, store: String? = "4102", onlineOnly: Bool = false) -> PriceObservation {
            PriceObservation(date: recently(hours: hours), source: source, priceCents: cents, storeNumber: store, isOnlineOnly: onlineOnly)
        }
        func page(_ cents: Int, store: String = "4102", hidden: Bool = false, record: Bool = false) -> ProductSnapshot {
            var snapshot = ProductSnapshot(retailer: .homeDepot, title: "Row check")
            snapshot.sku = "1000000001"
            snapshot.storeNumber = store
            snapshot.priceCents = cents
            if hidden {
                snapshot.clearanceFlag = true
                snapshot.notes = [RetailerClient.hiddenClearancePriceNote]
            }
            if record { snapshot.sourceName = ClearanceFinderService.sourceName }
            return snapshot
        }
        func row(saved: Int?, snapshot: ProductSnapshot?, _ observations: [PriceObservation], tags: [TagReading] = []) -> String {
            var log = TrackLog(id: "homeDepot|1000000001")
            log.observations = TrackLog.inDateOrder(observations)
            log.tags = tags
            let entry = TrackerEntry(
                watched: WatchedItem(retailer: .homeDepot, code: "1000000001", title: "Row check", addedPriceCents: saved, snapshot: snapshot),
                log: log
            )
            // The age at the end of a line depends on the clock, so it is left off.
            let line = entry.unseenText.map { $0.components(separatedBy: ", ").first ?? $0 } ?? "none"
            return "current \(entry.currentCents.map(String.init) ?? "nil"), change \(entry.changeCents.map(String.init) ?? "none"), new: \(line), price change \(entry.hasUnseenPriceChange)"
        }

        check("row: saved from the page, the page dropped",
              row(saved: 1749, snapshot: page(874), [seen(.site, 1749, hours: 72), seen(.site, 874, hours: 2)]),
              "current 874, change -875, new: store page went from $17.49 to $8.74, price change true")
        check("row: saved from a tag, the page read since shows only the online price",
              row(saved: 2998, snapshot: page(5997, hidden: true), [seen(.tag, 2998, hours: 3), seen(.site, 5997, hours: 1, onlineOnly: true)]),
              "current 5997, change none, new: none, price change false")
        check("row: saved from a tag, the page read since shows another price",
              row(saved: 2998, snapshot: page(3498), [seen(.tag, 2998, hours: 48), seen(.site, 3498, hours: 1)]),
              "current 3498, change none, new: store page shows $34.98, price change false")
        check("row: saved from a tag, then the page moved",
              row(saved: 2998, snapshot: page(2500), [seen(.tag, 2998, hours: 48), seen(.site, 3498, hours: 24), seen(.site, 2500, hours: 1)]),
              "current 2500, change -998, new: store page went from $34.98 to $25.00, price change true")
        check("row: saved from a record with an older tag, the page read since",
              row(saved: 603, snapshot: page(1249), [seen(.tag, 2998, hours: 120), seen(.record, 603, hours: 72), seen(.site, 1249, hours: 1)]),
              "current 1249, change none, new: store page shows $12.49; the PennyCentral record said $6.03, price change false")
        check("row: saved from a record, the record still the reading, then the record moved",
              row(saved: 1124, snapshot: page(874, record: true), [seen(.record, 1124, hours: 72), seen(.record, 874, hours: 1)]),
              "current 874, change -250, new: PennyCentral record went from $11.24 to $8.74, price change true")
        check("row: a record that disagrees with a page read before it",
              row(saved: 1249, snapshot: page(1249), [seen(.record, 800, hours: 72), seen(.site, 1249, hours: 4), seen(.record, 603, hours: 1)]),
              "current 1249, change none, new: PennyCentral record says $6.03; the store page showed $12.49, price change false")
        check("row: the page reaches a price a tag showed first, then goes lower",
              row(saved: 5900, snapshot: page(2500), [seen(.site, 5900, hours: 240), seen(.tag, 2998, hours: 120), seen(.site, 2998, hours: 72), seen(.site, 2500, hours: 1)]),
              "current 2500, change -3400, new: store page went from $29.98 to $25.00, price change true")
        check("row: saved at one store, read at another",
              row(saved: 5900, snapshot: page(4900), [seen(.site, 5900, hours: 72, store: "0777"), seen(.site, 4900, hours: 1)]),
              "current 4900, change none, new: store page shows $49.00, price change false")
        check("row: the online price moved (online against online, still labelled as online)",
              row(saved: 5997, snapshot: page(4997, hidden: true), [seen(.site, 5997, hours: 72, onlineOnly: true), seen(.site, 4997, hours: 1, onlineOnly: true)]),
              "current 4997, change -1000, new: none, price change false")
        var printed = tag(1, was: 1298, hoursAgo: 0)
        printed.capturedAt = recently(hours: 1)
        check("row: a tag that prints 1¢ after a page price is never the price, a change or a new line",
              row(saved: 1298, snapshot: page(1298), [seen(.site, 1298, hours: 24), PriceObservation(date: printed.capturedAt, source: .tag, priceCents: 1, tagID: printed.id)], tags: [printed]),
              "current 1298, change none, new: none, price change false")
        check("row: tracked from a tag that prints 1¢, never read at the store",
              row(saved: 1, snapshot: nil, [PriceObservation(date: printed.capturedAt, source: .tag, priceCents: 1, tagID: printed.id)], tags: [printed]),
              "current nil, change none, new: none, price change false")
        check("row: a register result at 1¢ after a page price is said as the user's own result, in cents",
              row(saved: 1749, snapshot: page(874), [seen(.site, 1749, hours: 72), seen(.site, 874, hours: 24), seen(.register, 1, hours: 1)]),
              "current 874, change -875, new: you logged 1¢ at the register, price change true")
        edgeHeadlineChecks()
    }

    /// A file in THIS build's layout (version 2) that still holds what earlier development
    /// builds left in it: tag readings at 1¢ with no mark and no link, for tags whose price
    /// was only worked out from the layout (V1.5), and a corrected tag's earlier wrong price
    /// beside the corrected one (V1.6). The version check alone would never touch these.
    private static let leftoverFile = """
    {"version":2,"logs":{
      "homeDepot|300":{"id":"homeDepot|300","note":"","signals":[],"observations":[
        {"id":"00000000-0000-0000-0000-0000000000C1","date":818800000,"source":"site","priceCents":1798,"storeNumber":"4102","isInferred":false,"isOnlineOnly":false},
        {"id":"00000000-0000-0000-0000-0000000000C2","date":818897000,"source":"tag","priceCents":1,"wasCents":1798,"isInferred":false,"isOnlineOnly":false}
      ],"tags":[
        {"id":"00000000-0000-0000-0000-00000000007C","retailer":"homeDepot","capturedAt":818897000,"color":"yellow","colorConfidence":0.9,"wasCents":1798,"sku":"1000000300","saysClearance":true,"lines":[],"kind":"penny","hasWasMarker":true,"priceIsInferred":true,"isSmallInPhoto":false,"smallPrintWasRead":true}
      ]},
      "homeDepot|301":{"id":"homeDepot|301","note":"","signals":[],"observations":[
        {"id":"00000000-0000-0000-0000-0000000000C3","date":818897100,"source":"tag","priceCents":1,"wasCents":1798,"isInferred":false,"isOnlineOnly":false}
      ],"tags":[
        {"id":"00000000-0000-0000-0000-00000000007D","retailer":"homeDepot","capturedAt":818897100,"color":"yellow","colorConfidence":0.9,"priceCents":1,"wasCents":1798,"sku":"1000000300","saysClearance":true,"lines":[],"kind":"penny","hasWasMarker":true,"priceIsInferred":false,"isSmallInPhoto":false,"smallPrintWasRead":true}
      ]},
      "homeDepot|302":{"id":"homeDepot|302","note":"","signals":[],"observations":[
        {"id":"00000000-0000-0000-0000-0000000000C4","date":818897200,"source":"tag","priceCents":2500,"isInferred":false,"isOnlineOnly":false},
        {"id":"00000000-0000-0000-0000-0000000000C5","date":818897200,"source":"tag","priceCents":1600,"tagID":"00000000-0000-0000-0000-00000000007E","isInferred":false,"isOnlineOnly":false}
      ],"tags":[
        {"id":"00000000-0000-0000-0000-00000000007E","retailer":"homeDepot","capturedAt":818897200,"color":"yellow","colorConfidence":0.9,"priceCents":1600,"wasCents":1798,"sku":"1000000300","saysClearance":true,"lines":[],"kind":"clearance","hasWasMarker":true,"priceIsInferred":false,"isSmallInPhoto":false,"smallPrintWasRead":true}
      ]},
      "homeDepot|303":{"id":"homeDepot|303","note":"","signals":[],"observations":[
        {"id":"00000000-0000-0000-0000-0000000000C6","date":818897300,"source":"tag","priceCents":1,"isInferred":false,"isOnlineOnly":false}
      ],"tags":[]},
      "homeDepot|304":{"id":"homeDepot|304","note":"","signals":[],"observations":[
        {"id":"00000000-0000-0000-0000-0000000000C7","date":818897400,"source":"tag","priceCents":2998,"tagID":"00000000-0000-0000-0000-00000000008A","isInferred":false,"isOnlineOnly":false}
      ],"tags":[
        {"id":"00000000-0000-0000-0000-00000000008A","retailer":"homeDepot","capturedAt":818897400,"color":"yellow","colorConfidence":0.9,"priceCents":1998,"wasCents":1798,"sku":"1000000300","saysClearance":true,"lines":[],"kind":"clearance","hasWasMarker":true,"priceIsInferred":false,"isSmallInPhoto":false,"smallPrintWasRead":true}
      ]},
      "homeDepot|305":{"id":"homeDepot|305","note":"","signals":[],"observations":[
        {"id":"00000000-0000-0000-0000-0000000000C8","date":818897500,"source":"tag","priceCents":1,"tagID":"00000000-0000-0000-0000-00000000008B","isInferred":false,"isOnlineOnly":false}
      ],"tags":[
        {"id":"00000000-0000-0000-0000-00000000008B","retailer":"homeDepot","capturedAt":818897500,"color":"yellow","colorConfidence":0.9,"wasCents":1798,"sku":"1000000300","saysClearance":true,"lines":[],"kind":"penny","hasWasMarker":true,"priceIsInferred":true,"isSmallInPhoto":false,"smallPrintWasRead":true}
      ]}
    },
    "tagLog":[
      {"id":"00000000-0000-0000-0000-00000000007F","retailer":"homeDepot","capturedAt":818897300,"color":"yellow","colorConfidence":0.9,"priceCents":1,"wasCents":1798,"sku":"1000000300","saysClearance":true,"lines":[],"kind":"penny","hasWasMarker":true,"priceIsInferred":true,"isSmallInPhoto":false,"smallPrintWasRead":true}
    ],
    "outcomes":[]}
    """

    private static func migrationChecks() {
        func marks(_ log: TrackLog) -> String {
            log.observations.map { reading in
                var mark = "\(reading.priceCents.map(String.init) ?? "nil") \(reading.source.rawValue)"
                if reading.isInferred { mark += " inferred" }
                if let tagID = reading.tagID { mark += " tag \(tagID.uuidString.suffix(2))" }
                return mark
            }.joined(separator: ", ")
        }
        let fileName = "trackercore-check-leftover.json"
        removeWithAsides(fileName)
        try? Data(leftoverFile.utf8).write(to: fileURL(fileName))
        let tracker = ClearanceTracker(fileName: fileName)
        check("leftover file (version 2): every log loads", tracker.logs.keys.sorted().joined(separator: " "),
              "homeDepot|300 homeDepot|301 homeDepot|302 homeDepot|303 homeDepot|304 homeDepot|305")
        let attachedAgain = tracker.log(for: "homeDepot|300")
        check("V1.5: an old 1¢ reading whose tag was attached again without its price is linked and marked as worked out",
              marks(attachedAgain), "1798 site, 1 tag inferred tag 7C")
        check("V1.5: …and is no step, not the lowest price and no change",
              "\(text(attachedAgain.priceSteps)) / \(attachedAgain.lowestPriceCents ?? -1) / \(text(attachedAgain.unseenChange))", "1798 site / 1798 / none")
        check("V1.5: a 1¢ the tag really prints is linked and stays unmarked (still never a step)",
              "\(marks(tracker.log(for: "homeDepot|301"))) / \(text(tracker.log(for: "homeDepot|301").priceSteps))", "1 tag tag 7D / none")
        check("V1.6: the wrong price a corrected tag left behind is gone; the corrected one stays",
              "\(marks(tracker.log(for: "homeDepot|302"))) / \(text(tracker.log(for: "homeDepot|302").priceSteps))", "1600 tag tag 7E / 1600 tag")
        check("V1.5: a tag that is only in the tag log still marks its reading",
              marks(tracker.log(for: "homeDepot|303")), "1 tag inferred tag 7F")
        check("V1.6: a reading at the price its tag had before a correction takes the tag's price",
              marks(tracker.log(for: "homeDepot|304")), "1998 tag tag 8A")
        check("V1.5: a linked 1¢ reading whose tag was worked out is marked",
              marks(tracker.log(for: "homeDepot|305")), "1 tag inferred tag 8B")
        check("leftover file: nothing was lost in decoding, so no .unreadable copy is made", "\(asides(fileName).count)", "0")
        // Saving and loading again changes nothing more.
        tracker.setNote("saved again", for: "homeDepot|300")
        let again = ClearanceTracker(fileName: fileName)
        check("leftover file: saved and loaded again, nothing moves",
              "\(again.logs == tracker.logs) \(again.tagLog == tracker.tagLog) \(again.log(for: "homeDepot|300").note)", "true true saved again")
        removeWithAsides(fileName)
    }

    // MARK: Files that cannot be read

    private static func unreadableFileChecks() {
        // Not a tracker file at all: kept under .unreadable, and a later save does not destroy it.
        let junkName = "trackercore-check-unreadable.json"
        removeWithAsides(junkName)
        let junk = Data("{\"logs\": this is not JSON".utf8)
        try? junk.write(to: fileURL(junkName))
        let tracker = ClearanceTracker(fileName: junkName)
        check("unreadable file: loads empty", "\(tracker.logs.count) \(tracker.tagLog.count) \(tracker.outcomes.count)", "0 0 0")
        let first = ClearanceTracker.asideURLs(for: fileURL(junkName))[0]
        check("unreadable file: its bytes are kept as <file>.unreadable",
              "\(first.lastPathComponent) \((try? Data(contentsOf: first)) == junk)", "\(junkName).unreadable true")
        tracker.record(PriceObservation(date: ago(days: 1), source: .site, priceCents: 874), for: "homeDepot|1")
        let rewritten = (try? Data(contentsOf: fileURL(junkName))) ?? Data()
        check("unreadable file: the next save writes a new file and leaves the kept copy alone",
              "\(rewritten != junk && !rewritten.isEmpty) \((try? Data(contentsOf: first)) == junk) \(text(ClearanceTracker(fileName: junkName).log(for: "homeDepot|1").observations))",
              "true true 874 site")
        // The same bytes again are not kept twice; other bytes take the next name.
        try? junk.write(to: fileURL(junkName))
        _ = ClearanceTracker(fileName: junkName)
        check("unreadable file: the same bytes are kept once", "\(asides(junkName).count)", "1")
        for number in 2...7 {
            try? Data("junk \(number)".utf8).write(to: fileURL(junkName))
            _ = ClearanceTracker(fileName: junkName)
        }
        let kept = asides(junkName).map { String(decoding: $0, as: UTF8.self) }
        check("unreadable file: five copies at most, the first ones kept and the last name reused",
              "\(kept.count) | \(kept.first == String(decoding: junk, as: UTF8.self)) | \(kept.dropFirst().joined(separator: ", "))",
              "5 | true | junk 2, junk 3, junk 4, junk 7")
        removeWithAsides(junkName)

        // A file that loads, with parts this build cannot decode: what loads is used, and the
        // whole original is kept so the parts that were left out are not lost at the next save.
        let partName = "trackercore-check-partial.json"
        removeWithAsides(partName)
        let original = Data(oldFile.utf8)
        try? original.write(to: fileURL(partName))
        let partial = ClearanceTracker(fileName: partName)
        check("partly readable file: what can be read is loaded", "\(partial.logs.count > 0) \(partial.log(for: "homeDepot|100").note)", "true keep me")
        check("partly readable file: the original bytes are kept as .unreadable", "\(asides(partName).count) \(asides(partName).first == original)", "1 true")
        partial.setNote("changed", for: "homeDepot|100")
        check("partly readable file: …and survive the next save", "\(asides(partName).first == original) \(ClearanceTracker(fileName: partName).log(for: "homeDepot|100").note)", "true changed")
        check("partly readable file: the rewritten file has nothing left to lose, so no second copy", "\(asides(partName).count)", "1")
        removeWithAsides(partName)

        // A good file makes no copy.
        let goodName = "trackercore-check-good.json"
        removeWithAsides(goodName)
        let good = ClearanceTracker(fileName: goodName, startEmpty: true)
        good.record(PriceObservation(date: ago(days: 1), source: .site, priceCents: 874), for: "homeDepot|1")
        _ = ClearanceTracker(fileName: goodName)
        check("a file this build wrote makes no .unreadable copy", "\(asides(goodName).count)", "0")
        removeWithAsides(goodName)
    }

    // MARK: Row headlines, order and wording

    private static func edgeHeadlineChecks() {
        func recently(hours: Double) -> Date { Date.now.addingTimeInterval(-hours * 3_600) }
        func seen(_ source: PriceObservation.Source, _ cents: Int, hours: Double, store: String? = "4102", inferred: Bool = false) -> PriceObservation {
            PriceObservation(date: recently(hours: hours), source: source, priceCents: cents, storeNumber: store, isInferred: inferred)
        }
        func page(_ cents: Int?, retailer: Retailer = .homeDepot, hidden: Bool = false, record: Bool = false) -> ProductSnapshot {
            var snapshot = ProductSnapshot(retailer: retailer, title: "Headline check")
            snapshot.sku = "1000000001"
            snapshot.storeNumber = "4102"
            snapshot.priceCents = cents
            if hidden {
                snapshot.clearanceFlag = true
                snapshot.notes = [RetailerClient.hiddenClearancePriceNote]
            }
            if record { snapshot.sourceName = ClearanceFinderService.sourceName }
            return snapshot
        }
        func entry(_ name: String = "1000000001", saved: Int? = nil, snapshot: ProductSnapshot?, _ observations: [PriceObservation] = [], tags: [TagReading] = []) -> TrackerEntry {
            let retailer = snapshot?.retailer ?? .homeDepot
            var log = TrackLog(id: "\(retailer.rawValue)|\(name)")
            log.observations = TrackLog.inDateOrder(observations)
            log.tags = tags
            return TrackerEntry(watched: WatchedItem(retailer: retailer, code: name, title: name, addedPriceCents: saved, snapshot: snapshot), log: log)
        }
        check("headline: a store page at 1¢ is a store price", "\(entry(snapshot: page(1)).headline)", "storePrice(1)")
        let bottomRecord = entry(saved: 603, snapshot: page(1, record: true), [seen(.record, 603, hours: 72), seen(.record, 1, hours: 1)])
        check("headline: a record at 1¢ is a record at the bottom, never a price, a drop or the lowest (V3.3)",
              "\(bottomRecord.headline) / change \(bottomRecord.changeCents.map(String.init) ?? "none") / ranked \(bottomRecord.rankedCents.map(String.init) ?? "nil")",
              "record(1, atBottom: true) / change none / ranked nil")
        check("headline: a record above the bottom is a record", "\(entry(snapshot: page(1124, record: true)).headline)", "record(1124, atBottom: false)")
        check("headline: Lowe's record at 2¢ is at the bottom, at 3¢ it is not",
              "\(entry(snapshot: page(2, retailer: .lowes, record: true)).headline) \(entry(snapshot: page(3, retailer: .lowes, record: true)).headline)",
              "record(2, atBottom: true) record(3, atBottom: false)")
        check("headline: Lowe's store page at 2¢ is a store price", "\(entry(snapshot: page(2, retailer: .lowes)).headline)", "storePrice(2)")
        check("headline: a page that shows only the online price", "\(entry(snapshot: page(5997, hidden: true)).headline)", "onlinePrice(5997)")
        check("headline: a page with no price, or a price of zero", "\(entry(snapshot: page(nil)).headline) \(entry(snapshot: page(0)).headline)", "noPagePrice noPagePrice")
        check("headline: no page yet, a shelf tag read", "\(entry(snapshot: nil, [seen(.tag, 2998, hours: 2)]).headline == .reading(2998, .tag))", "true")
        check("headline: no page yet, only a tag at 1¢: nothing is shown as a price",
              "\(entry(snapshot: nil, [seen(.tag, 1, hours: 2)]).headline) \(entry(snapshot: nil, [seen(.tag, 1, hours: 2, inferred: true)]).headline)", "nothing nothing")
        check("headline: no page yet, a register result at 1¢ is the register's", "\(entry(snapshot: nil, [seen(.register, 1, hours: 2)]).headline == .reading(1, .register))", "true")

        // The row's small chart draws one source only.
        let mixed = entry(snapshot: page(874), [seen(.site, 1749, hours: 72), seen(.tag, 998, hours: 48), seen(.site, 874, hours: 24), seen(.record, 603, hours: 5), seen(.register, 1, hours: 1)])
        check("row chart: the store page's own series, no tag, record or register point (V3.5)", text(mixed.chartSteps), "1749 site, 874 site")
        let recordOnly = entry(snapshot: page(874, record: true), [seen(.record, 1124, hours: 72), seen(.tag, 998, hours: 48), seen(.record, 874, hours: 1)])
        check("row chart: a tracked record draws the record's series", text(recordOnly.chartSteps), "1124 record, 874 record")

        // "Recently changed" (V3.7): only a change inside one source, at one store, counts.
        let pageDropped = entry("page-dropped", snapshot: page(874), [seen(.site, 1749, hours: 72), seen(.site, 874, hours: 2)])
        let tagRead = entry("tag-read", snapshot: page(1298), [seen(.site, 1298, hours: 72), seen(.tag, 998, hours: 1)])
        let registered = entry("registered", snapshot: page(4900), [seen(.site, 5900, hours: 120), seen(.site, 4900, hours: 24), seen(.register, 1, hours: 0.5)])
        let otherStore = entry("other-store", snapshot: page(4900), [seen(.site, 5900, hours: 72, store: "0777"), seen(.site, 4900, hours: 0.2)])
        let recordMoved = entry("record-moved", snapshot: page(874, record: true), [seen(.record, 1124, hours: 72), seen(.record, 874, hours: 3)])
        let recordBeside = entry("record-beside", snapshot: page(1249), [seen(.site, 1249, hours: 96), seen(.record, 603, hours: 0.1)])
        let firstReading = entry("first-reading", snapshot: page(999), [seen(.site, 999, hours: 0.05)])
        let all = [tagRead, otherStore, registered, recordBeside, firstReading, recordMoved, pageDropped]
        check("recently changed: when each item last really changed",
              all.map { "\($0.watched.code) \($0.lastChange.map { "\(Int((Date.now.timeIntervalSince($0) / 3600).rounded()))h" } ?? "never")" }.joined(separator: ", "),
              "tag-read never, other-store never, registered 24h, record-beside never, first-reading never, record-moved 3h, page-dropped 2h")
        check("recently changed: real changes first, newest first; the rest keep their order",
              TrackerSort.recentlyChanged.apply(to: all).map(\.watched.code).joined(separator: ", "),
              "page-dropped, record-moved, registered, tag-read, other-store, record-beside, first-reading")
        check("lowest price: a record at 1¢ is not ranked as the lowest price",
              TrackerSort.lowestPrice.apply(to: [bottomRecord, registered, pageDropped]).map { "\($0.watched.code) \($0.headline)" }.joined(separator: ", "),
              "page-dropped storePrice(874), registered storePrice(4900), 1000000001 record(1, atBottom: true)")
    }

    private static func wordingChecks() {
        // Reminder choices: the 7 and 13 weeks are Home Depot's, so Lowe's is not offered them.
        let young = Date.now.addingTimeInterval(-20 * 86_400), middle = Date.now.addingTimeInterval(-60 * 86_400)
        let old = Date.now.addingTimeInterval(-100 * 86_400)
        func offered(_ retailer: Retailer, _ tagDate: Date?) -> String {
            DetailTrackingSection.reminderChoices(retailer: retailer, tagDate: tagDate).map(\.id).joined(separator: ",")
        }
        check("reminder choices: Home Depot, tag dated 20, 60 and 100 days ago, and no tag",
              [offered(.homeDepot, young), offered(.homeDepot, middle), offered(.homeDepot, old), offered(.homeDepot, nil)].joined(separator: " | "),
              "3days,week7,week13 | 3days,week13 | 3days | 3days")
        check("reminder choices: Lowe's gets no 7 or 13 week choice",
              [offered(.lowes, young), offered(.lowes, middle), offered(.lowes, old), offered(.lowes, nil)].joined(separator: " | "),
              "3days | 3days | 3days | 3days")
        check("reminder choices: titles are weeks after the tag date",
              DetailTrackingSection.reminderChoices(retailer: .homeDepot, tagDate: young).map(\.title).joined(separator: " | "),
              "In 3 days | 7 weeks after the tag date | 13 weeks after the tag date")
        check("amounts: a bottom price is written in cents, never $0.01",
              [0, 1, 2, 9, 10, 99, 874, 129800].map { PennyAnalyzer.amountText($0) }.joined(separator: " "), "0¢ 1¢ 2¢ 9¢ $0.10 $0.99 $8.74 $1298.00")
        check("amounts: the Tracker and the item page use the same writer", "\(TrackerText.amount(1)) \(DetailText.smallAmount(2)) \(TrackerText.amount(874))", "1¢ 2¢ $8.74")
        let register = PriceObservation(date: Date.now.addingTimeInterval(-3_600), source: .register, priceCents: 1)
        let shelf = PriceObservation(date: Date.now.addingTimeInterval(-3_600), source: .tag, priceCents: 2998)
        check("sentence: a register reading is the user's own result",
              "\(TrackerText.sentence(for: register).components(separatedBy: ", ").first ?? "") | \(TrackerText.sentence(for: shelf).components(separatedBy: ", ").first ?? "")",
              "You logged 1¢ at the register | Shelf tag showed $29.98")
        let penny = RegisterOutcome(date: now, retailer: .homeDepot, title: "x", result: .penny, paidCents: 1, bought: 2, leftBehind: 1)
        check("register log line", (penny.purchaseLine ?? "").replacing("\u{00A0}", with: " "), "1¢ at the register · bought 2 · left 1 behind")
        check("register counts line", penny.countsText ?? "", "1¢ each · bought 2 · left 1 behind")
        let lowesPenny = RegisterOutcome(date: now, retailer: .lowes, title: "x", result: .penny, paidCents: 2, bought: 1)
        check("register lesson, Lowe's 2¢: attributed, and no penny", lowesPenny.lessonText,
              "Confirmed at the register. Shoppers report that 2¢ at Lowe's marks an item as written off, and that many stores will not sell it.")
        check("register lessons carry no advice against staff and no claim a drop is coming",
              RegisterOutcome.Result.allCases.map(\.lesson).filter { $0.contains("!") || $0.contains("—") || $0.contains("Still on its way down") }.joined(separator: " | "), "")
        check("register lesson, refused", "\(RegisterOutcome.Result.refused.lesson.hasSuffix("A store may decline a sale. That is the store's call."))", "true")
        check("register sheet: a bottom-price result is saved at the bottom price whatever is typed",
              "\(RegisterOutcomeSheet.paidCents(for: .penny, typed: "5.00", retailer: .homeDepot) ?? -1) \(RegisterOutcomeSheet.paidCents(for: .penny, typed: "", retailer: .lowes) ?? -1) \(RegisterOutcomeSheet.paidCents(for: .clearancePrice, typed: "8,74", retailer: .lowes) ?? -1) \(RegisterOutcomeSheet.paidCents(for: .refused, typed: "8.74", retailer: .lowes).map(String.init) ?? "nil")",
              "1 2 874 nil")

        // One parser for every price field (A3.10).
        check("typed prices: decimal comma and point mean the same",
              ["24,99", "24.99", "5,50", "8.74", "$8.74", " 12 ", "1,234.56", "0,01", "1.2.3", "1,2,3", "abc", ""]
                .map { DetailText.typedCents($0).map(String.init) ?? "nil" }.joined(separator: " "),
              "2499 2499 550 874 874 1200 123456 1 nil nil nil nil")
        func sums(_ sells: String, _ shipping: String, _ paid: String, _ logged: Int?) -> String {
            guard let sums = ProductDetailView.resaleSums(sells: sells, feePercent: 13, shipping: shipping, paid: paid, registerPaid: logged) else { return "nothing" }
            return "sale \(sums.sale) fee \(sums.fee) shipping \(sums.shipping) paid \(sums.paid.map(String.init) ?? "nil") left \(sums.left.map(String.init) ?? "nil")"
        }
        check("resale: nothing is worked out until the user gives a selling price", sums("", "", "", 1), "nothing")
        check("resale: no price paid entered or logged, no figure (never 'if it rings up 1¢')", sums("24,99", "5,50", "", nil),
              "sale 2499 fee 325 shipping 550 paid nil left nil")
        check("resale: the price of the user's own register result", sums("24,99", "5,50", "", 1), "sale 2499 fee 325 shipping 550 paid 1 left 1623")
        check("resale: a typed price wins over the register result", sums("24.99", "5.50", "2,00", 1), "sale 2499 fee 325 shipping 550 paid 200 left 1424")
        check("resale: a typed price that cannot be read gives no figure", sums("24.99", "", "1.2.3", 1), "sale 2499 fee 325 shipping 0 paid nil left nil")
        check("nearby stores button (A2.21)",
              "\(ProductDetailView.nearbyButtonTitle(stores: 1, checked: false)) | \(ProductDetailView.nearbyButtonTitle(stores: 3, checked: false)) | \(ProductDetailView.nearbyButtonTitle(stores: 1, checked: true)) | \(ProductDetailView.nearbyButtonTitle(stores: 4, checked: true))",
              "Check the next closest store | Check the 3 next closest stores | Check it again | Check them again")

        // A tapped reminder names its item.
        let itemID = "homeDepot|1007733912"
        check("reminder: the alert's identifier names the tracked item",
              "\(ReminderService.itemID(from: ReminderService.identifier(for: itemID)) ?? "nil") \(ReminderService.itemID(from: "some-other-alert") ?? "nil") \(ReminderService.itemID(from: ReminderService.identifier(for: "")) ?? "nil")",
              "\(itemID) nil nil")
        let before = ReminderService.shared.tappedItemID
        ReminderService.shared.noteTap(onNotification: "some-other-alert")
        let ignored = ReminderService.shared.tappedItemID == before
        ReminderService.shared.noteTap(onNotification: ReminderService.identifier(for: itemID))
        let noted = ReminderService.shared.tappedItemID
        ReminderService.shared.clearTap()
        check("reminder: a tap is noted once and cleared by the screen that opens it",
              "\(ignored) \(noted ?? "nil") \(ReminderService.shared.tappedItemID ?? "nil")", "true \(itemID) nil")

        // Verdict wording.
        var pennyPage = ProductSnapshot(retailer: .homeDepot, title: "Verdict")
        pennyPage.priceCents = 1
        pennyPage.wasCents = 1298
        var pennyRecord = pennyPage
        pennyRecord.sourceName = ClearanceFinderService.sourceName
        pennyRecord.checkedText = "Updated 3 days ago"
        pennyRecord.fetchedAt = now
        var lowesBottom = ProductSnapshot(retailer: .lowes, title: "Verdict")
        lowesBottom.priceCents = 2
        var zero = pennyPage
        zero.priceCents = 0
        func verdict(_ snapshot: ProductSnapshot) -> String {
            let verdict = PennyAnalyzer.evaluate(snapshot, now: now)
            return "\(verdict.badgeTitle) | \(verdict.reasons.first ?? "")"
        }
        check("verdict: a store page at 1¢", verdict(pennyPage).components(separatedBy: " | ").first ?? "", "PENNY PRICE")
        check("verdict: a record at 1¢ is a record with its age (A2.3)", verdict(pennyRecord),
              "PENNY RECORD | PennyCentral recorded 1¢ at this store, updated 3 days ago. A record from earlier, not a live price and not a register scan.")
        check("verdict: Lowe's page at 2¢ is the bottom price, attributed, and never a penny", verdict(lowesBottom),
              "2¢ PRICE | The store page shows 2¢. Shoppers report that 2¢ at Lowe's marks an item as written off, and that many stores will not sell it.")
        check("verdict: a price of zero is no price (A3.9)", verdict(zero).components(separatedBy: " | ").first ?? "", "NO PRICE SHOWN")
        var texts: [String] = []
        for snapshot in [pennyPage, pennyRecord, lowesBottom, zero] {
            for percent in [0, 30, 55, 75, 99] {
                var one = snapshot
                if percent > 0, snapshot.priceCents != 0 { one.priceCents = 10_000 - percent * 100; one.wasCents = 10_000 }
                one.stock = 0
                let verdict = PennyAnalyzer.evaluate(one, now: now)
                texts.append(verdict.badgeTitle)
                texts.append(contentsOf: verdict.reasons)
            }
        }
        let bad = texts.filter { $0.contains("—") || $0.contains("–") || $0.contains("!") || $0.contains("$0.0") || $0.contains("reported penny") || $0.contains("100%") }
        check("verdict: no dash, exclamation mark, $0.0x or '100%' in any reason (\(texts.count) lines)", bad.joined(separator: " | "), "")
        let lowesLines = texts.filter { $0.contains("Lowe") }
        check("verdict: nothing calls a Lowe's price a penny",
              PennyAnalyzer.evaluate(lowesBottom, now: now).reasons.filter { $0.localizedCaseInsensitiveContains("penny") && !$0.contains("PennyCentral") }.joined(separator: " | ") + "\(lowesLines.isEmpty ? " (no lines)" : "")", "")

        // Zero and below with a WAS price: no depth, no markdown stage, no penny.
        var zeroWas = zero
        zeroWas.wasCents = 4368
        zeroWas.clearanceFlag = false
        var negative = zeroWas
        negative.priceCents = -5
        let zeroVerdicts = [zeroWas, negative].map { PennyAnalyzer.evaluate($0, now: now) }
        check("verdict: zero or negative price with a WAS price gives no stage or percent",
              zeroVerdicts.map { "\($0.badgeTitle) \($0.level == .regular) \($0.reasons.contains { $0.contains("% off") })" }.joined(separator: " | "),
              "NO PRICE SHOWN true false | NO PRICE SHOWN true false")
        check("signals: zero page price is no markdown",
              SignalStack.build(snapshot: zeroWas, lead: nil, log: nil, now: now).first { $0.id == "deepCut" }.map { "\($0.state)" } ?? "none", "unknown")
        // Lowe's deep cut is not Home Depot's "late markdown".
        var lowesDeep = ProductSnapshot(retailer: .lowes, title: "Verdict")
        lowesDeep.priceCents = 999
        lowesDeep.wasCents = 3997
        check("verdict: a Lowe's deep cut is not called a late markdown",
              "\(PennyAnalyzer.evaluate(lowesDeep, now: now).badgeTitle) | \(PennyAnalyzer.evaluate(lowesDeep, now: now).reasons.first ?? "")",
              "DEEP MARKDOWN | 75% off. A deep markdown.")
        // A page that showed no price is no drop from the price tracking started at.
        var zeroLog = TrackLog(id: "homeDepot|1000000009")
        zeroLog.observations = [PriceObservation(date: now.addingTimeInterval(-86_400 * 3), source: .site, priceCents: 1749),
                                PriceObservation(date: now, source: .site, priceCents: 0)]
        let zeroEntry = TrackerEntry(
            watched: WatchedItem(retailer: .homeDepot, code: "1000000009", title: "Zero", addedPriceCents: 1749, snapshot: zero),
            log: zeroLog)
        check("row: a page that showed no price is no change and not ranked",
              "\(zeroEntry.headline) \(zeroEntry.changeCents.map(String.init) ?? "none") \(zeroEntry.rankedCents.map(String.init) ?? "nil")",
              "noPagePrice none nil")
        // A saved bottom price from a tag that was attached without a price is no start.
        var unread = TrackLog(id: "homeDepot|1000000010")
        unread.observations = [PriceObservation(date: now, source: .tag, priceCents: 1298)]
        let unreadEntry = TrackerEntry(
            watched: WatchedItem(retailer: .homeDepot, code: "1000000010", title: "Unread", addedPriceCents: 1),
            log: unread)
        check("row: a saved 1¢ is never where a change is measured from",
              unreadEntry.changeCents.map(String.init) ?? "none", "none")
    }
}
#endif
