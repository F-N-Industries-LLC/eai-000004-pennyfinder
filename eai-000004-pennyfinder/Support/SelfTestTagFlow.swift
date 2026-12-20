#if DEBUG
import CoreGraphics
import Foundation
import ImageIO

/// Checks of what `AppModel` does with a shelf-tag reading: which reading the Scan tab shows,
/// what reaches a tracked item's price history, what a tracked item's saved price is, and that
/// a lookup with sample data showing asks no site for anything.
///
/// They run on the real model with the sample data loaded, so launch with `PF_DEMO=1` as well:
/// the sample model reads nothing from the network and keeps its tracker in its own file.
///
///   tagflow[:<photo in Documents>]   runs the checks and logs pass/fail; with a photo of a
///                                    penny tag it also reads that photo through
///                                    `AppModel.readTag` while its item is tracked
///   tagfile:<file in Documents>      loads the tag readings of a saved tracker file (any build's)
///                                    with this build's decoder and logs what they come back as
///   tagstore[:<file in Application Support>]  opens a saved tracker file the way the app does at
///                                    launch (the app's own file when none is named) and logs
///                                    what it holds. Reads only; nothing is written
extension SelfTest {
    static func runTagFlow(_ parts: [String], model: AppModel) async -> Bool {
        switch parts.first {
        case "tagflow":
            guard model.isDemo else {
                log("tagflow.error", ["error": "run with PF_DEMO=1: these checks write to the tracker"])
                return true
            }
            let results = await TagFlowChecks.run(model: model, photo: parts.count >= 2 ? parts[1] : nil)
            let failures = results.filter { !$0.passed }
            log("tagflow", ["passed": "\(results.count - failures.count)", "failed": "\(failures.count)", "total": "\(results.count)"])
            for result in results {
                log(result.passed ? "tagflow.ok" : "tagflow.failure",
                    result.passed ? ["check": result.name, "got": result.got] : ["check": result.name, "got": result.got, "expected": result.expected])
            }
            return true
        case "tagfile" where parts.count >= 2:
            log("tagfile", TagFlowChecks.load(file: parts[1]))
            return true
        case "tagstore":
            // The tracker reads its file when it is made and writes only when something changes.
            let name = parts.count >= 2 ? parts[1] : "pennyfinder-tracker.json"
            let stored = ClearanceTracker(fileName: name)
            var kinds: [String: Int] = [:]
            for reading in stored.tagLog { kinds[reading.kind.rawValue, default: 0] += 1 }
            log("tagstore", [
                "file": name, "tagLog": "\(stored.tagLog.count)", "trackedItemLogs": "\(stored.logs.count)",
                "attachedTags": "\(stored.logs.values.reduce(0) { $0 + $1.tags.count })",
                "observations": "\(stored.logs.values.reduce(0) { $0 + $1.observations.count })",
                "registerResults": "\(stored.outcomes.count)",
                "kinds": kinds.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "),
                "headlines": Array(Set(stored.tagLog.map { TagRules.assess($0, now: .now).headline })).sorted().joined(separator: " | "),
            ])
            return true
        default:
            return false
        }
    }
}

enum TagFlowChecks {
    /// The parts of a saved tracker file that hold tag readings.
    private struct SavedTags: Decodable {
        struct Log: Decodable {
            var tags: [TagReading]?
        }

        var tagLog: [TagReading]?
        var logs: [String: Log]?
    }

    /// Decodes a saved tracker file's readings and says what each kind came back as, against
    /// the kind the file itself holds.
    static func load(file: String) -> [String: String] {
        let url = URL.documentsDirectory.appending(path: file)
        guard let data = try? Data(contentsOf: url) else { return ["file": file, "error": "cannot read the file"] }
        let saved: SavedTags
        do {
            saved = try JSONDecoder().decode(SavedTags.self, from: data)
        } catch {
            return ["file": file, "error": "decode failed: \(error)"]
        }
        let readings = (saved.tagLog ?? []) + (saved.logs ?? [:]).values.flatMap { $0.tags ?? [] }
        // What the file says, read without the decoder.
        var stored: [String: String] = [:]
        if let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] {
            let logs = (object["logs"] as? [String: [String: Any]] ?? [:]).values.flatMap { $0["tags"] as? [[String: Any]] ?? [] }
            for tag in (object["tagLog"] as? [[String: Any]] ?? []) + logs {
                if let id = tag["id"] as? String, let kind = tag["kind"] as? String { stored[id] = kind }
            }
        }
        var kinds: [String: Int] = [:]
        for reading in readings { kinds[reading.kind.rawValue, default: 0] += 1 }
        let changed = readings.filter { stored[$0.id.uuidString] != nil && stored[$0.id.uuidString] != $0.kind.rawValue }
        return [
            "file": file, "bytes": "\(data.count)", "readings": "\(readings.count)",
            "inTagLog": "\(saved.tagLog?.count ?? 0)", "attachedToItems": "\((saved.logs ?? [:]).values.reduce(0) { $0 + ($1.tags?.count ?? 0) })",
            "kinds": kinds.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", "),
            "inferredPennies": "\(readings.count { $0.priceIsInferred })",
            "zeroPrices": "\(readings.count { $0.priceCents == 0 })",
            "kindChangedOnLoad": changed.isEmpty ? "none" : changed.map { "\(stored[$0.id.uuidString] ?? "?")->\($0.kind.rawValue) \($0.retailer.rawValue) \($0.priceCents.map(String.init) ?? "nil")¢" }.joined(separator: ", "),
        ]
    }

    static func run(model: AppModel, photo: String?) async -> [TagRuleChecks.Result] {
        var results: [TagRuleChecks.Result] = []
        func check(_ name: String, _ got: String, _ expected: String) {
            results.append(TagRuleChecks.Result(name: name, got: got, expected: expected))
        }
        DemoData.load(into: model)
        let tracker = model.tracker
        let now = Date.now
        let home = model.selected[.homeDepot]

        func reading(sku: String, priceCents: Int?, inferred: Bool = false, title: String = "CHECK ITEM") -> TagReading {
            var reading = TagReading(
                retailer: .homeDepot, capturedAt: now, color: .yellow, colorConfidence: 0.95, title: title,
                priceCents: priceCents, wasCents: 4368, tagDate: now.addingTimeInterval(-60 * 86_400), sku: sku,
                storeNumber: home?.number, hasWasMarker: true, priceIsInferred: inferred, smallPrintWasRead: true
            )
            reading.kind = TagRules.kind(of: reading)
            return reading
        }
        func cents(_ value: Int?) -> String { value.map(String.init) ?? "nil" }
        /// An item's price history as "source price" pairs, and its attached tags.
        func history(_ id: String) -> String {
            let log = tracker.log(for: id)
            let observations = log.observations.map { "\($0.source.rawValue) \(cents($0.priceCents))" }.joined(separator: ", ")
            let tags = log.tags.map { "\(cents($0.priceCents))\($0.priceIsInferred ? " inferred" : "") \($0.kind.rawValue)" }.joined(separator: ", ")
            return "observations [\(observations)] tags [\(tags)]"
        }
        func saved(_ id: String) -> String {
            cents(model.watchlist.first { $0.id == id }?.addedPriceCents)
        }

        // 1. Which reading the Scan tab shows.
        guard let scanned = model.latestTag else {
            check("sample data has a current tag", "none", "one")
            return results
        }
        let other = reading(sku: "1008033519", priceCents: 2998, title: "FOLDING WORKBENCH 550 LB")
        model.noteTag(other, makeCurrent: false)
        check("save without making current: the Scan tab keeps its reading", "\(model.latestTag?.id == scanned.id)", "true")
        check("save without making current: the reading is in the tag log", "\(tracker.tagLog.first?.id == other.id)", "true")
        var corrected = scanned
        corrected.priceCents = 1500
        model.noteTag(corrected, makeCurrent: false)
        check("a correction to the Scan tab's own reading shows there, under the same id",
              "\(model.latestTag?.id == scanned.id) \(cents(model.latestTag?.priceCents))", "true 1500")
        var otherFixed = other
        otherFixed.priceCents = 2500
        model.noteTag(otherFixed, makeCurrent: false)
        check("a correction to another reading leaves the Scan tab alone",
              "\(model.latestTag?.id == scanned.id) log \(cents(tracker.tagLog.first { $0.id == other.id }?.priceCents)) entries \(tracker.tagLog.count { $0.id == other.id })", "true log 2500 entries 1")
        model.noteTag(otherFixed)
        check("a new scan or a pick becomes the Scan tab's reading", "\(model.latestTag?.id == other.id)", "true")
        model.dismissTag()
        model.noteTag(corrected, makeCurrent: false)
        check("with nothing showing, a saved correction shows nothing", "\(model.latestTag == nil)", "true")

        // 2. A penny worked out from the layout: tracked from the tag, with no page reading.
        let inferred = reading(sku: "1001262029", priceCents: 1, inferred: true, title: "PADLOCK 2PK")
        model.noteTag(inferred)
        check("inferred penny: the tag log keeps the reading whole",
              tracker.tagLog.first { $0.id == inferred.id }.map { "\(cents($0.priceCents)) inferred \($0.priceIsInferred) \($0.kind.rawValue)" } ?? "missing", "1 inferred true penny")
        check("inferred penny: not tracked yet", "\(model.isTracking(inferred))", "false")
        guard let entry = model.track(inferred) else {
            check("inferred penny: tracked", "nil", "an entry")
            return results
        }
        check("inferred penny: tracked", "\(model.isTracking(inferred))", "true")
        check("inferred penny: not the item's saved price", saved(entry.id), "nil")
        check("inferred penny: not in the price history", history(entry.id), "observations [] tags [nil inferred clearance]")
        check("inferred penny: the attached tag keeps its date and WAS price",
              tracker.log(for: entry.id).tags.first.map { "\(cents($0.wasCents)) dated \($0.tagDate != nil) id \($0.id == inferred.id)" } ?? "missing", "4368 dated true id true")
        // Reading the same tag again, or looking it up, must not log the price either.
        model.noteTag(inferred)
        _ = await model.lookup(inferred)
        _ = model.track(inferred)
        check("inferred penny: still not in the price history after a re-read, a lookup and a second track",
              history(entry.id), "observations [] tags [nil inferred clearance]")
        // The user checks the price box and confirms it in the edit sheet.
        let confirmed = TagEditSheet.corrected(inferred, priceCents: 1, wasCents: 4368, tagDate: inferred.tagDate, sku: inferred.sku, confirmedPenny: true)
        model.noteTag(confirmed, makeCurrent: false)
        check("confirmed penny: now a shelf-tag reading in the history", history(entry.id), "observations [tag 1] tags [1 penny]")
        check("confirmed penny: the saved price is still not the tag's", saved(entry.id), "nil")

        // 3. The same, for an item the app has a store page reading for (from the scan history).
        let known = reading(sku: "1004417690", priceCents: 1, inferred: true, title: "KEYED ENTRY DEADBOLT 2PK")
        let page = model.history.first { $0.snapshot?.sku == "1004417690" }?.snapshot
        model.noteTag(known)
        if let tracked = model.track(known) {
            check("inferred penny, page known: the saved price is the page's", "\(saved(tracked.id)) page \(cents(page?.priceCents))", "1092 page 1092")
            check("inferred penny, page known: the history holds the page reading only", history(tracked.id), "observations [site 1092] tags [nil inferred clearance]")
        } else {
            check("inferred penny, page known: tracked", "nil", "an entry")
        }

        // 4. A tag whose price was read off its print is logged as before.
        let printed = reading(sku: "1010663402", priceCents: 6998, title: "52 IN CEILING FAN")
        model.noteTag(printed, makeCurrent: false)
        if let tracked = model.track(printed) {
            check("printed price: saved price and history", "\(saved(tracked.id)) \(history(tracked.id))", "6998 observations [tag 6998] tags [6998 clearance]")
        } else {
            check("printed price: tracked", "nil", "an entry")
        }

        // 5. An inferred penny read for an item that is already tracked (what a new photo does).
        if let thermostat = model.watchlist.first(where: { $0.code == "1007733912" }) {
            let before = tracker.log(for: thermostat.id).observations
            let again = reading(sku: "1007733912", priceCents: 1, inferred: true, title: "SMART PROGRAMMABLE THERMOSTAT")
            model.noteTag(again)
            let after = tracker.log(for: thermostat.id)
            check("inferred penny, item already tracked: history unchanged", "\(after.observations == before) count \(after.observations.count)", "true count \(before.count)")
            check("inferred penny, item already tracked: tag attached without a price",
                  after.tags.first.map { "\(cents($0.priceCents)) inferred \($0.priceIsInferred) id \($0.id == again.id)" } ?? "missing", "nil inferred true id true")
            check("inferred penny, item already tracked: saved price unchanged", saved(thermostat.id), cents(thermostat.addedPriceCents))
            check("inferred penny, item already tracked: no 1¢ anywhere in its history",
                  "\(after.observations.contains { ($0.priceCents ?? .max) <= 1 })", "false")
        } else {
            check("sample thermostat is tracked", "missing", "tracked")
        }

        // 6. Saving an item whose tag was scanned earlier attaches that tag (toggleWatch).
        //    The sample tag log holds an inferred penny for the paint roller kit, SKU 514706.
        var roller = ProductSnapshot(retailer: .homeDepot, title: "9 in. Paint Roller Kit, 6-Piece")
        roller.sku = "514706"
        roller.priceCents = 899
        roller.storeNumber = home?.number
        let rollerItem = DetailItem(lead: nil, snapshot: roller)
        if !model.isWatching(rollerItem) { model.toggleWatch(rollerItem) }
        if let watched = model.watched(for: rollerItem) {
            check("saved from a page, inferred tag scanned earlier: page price only", "\(saved(watched.id)) \(history(watched.id))",
                  "899 observations [site 899] tags [nil inferred clearance]")
        } else {
            check("paint roller kit saved", "missing", "saved")
        }

        // 7. Sample data: a lookup asks no site.
        func pagesLoaded() -> String {
            Retailer.allCases.map { model.client(for: $0).session.currentURL?.absoluteString ?? "none" }.joined(separator: ",")
        }
        let inSample = await model.lookup("1007733912")
        check("sample lookup: an item the sample lists hold", "\(inSample?.snapshot?.sku ?? "nil") \(cents(inSample?.snapshot?.priceCents)) failure \(inSample?.failure ?? "none")", "1007733912 1600 failure none")
        check("sample lookup: it is the latest scan", "\(model.latest?.id == inSample?.id) history first \(model.history.first?.id == inSample?.id)", "true history first true")
        let missing = await model.lookup("1999999999", retailer: .homeDepot)
        check("sample lookup: an item they do not hold", missing?.failure ?? "no failure",
              "Sample data holds no item numbered 1999999999. Nothing is read from the store's site while sample data is showing.")
        let byTag = await model.lookup(reading(sku: "1009870133", priceCents: 874))
        check("sample lookup: from a tag", "\(byTag?.snapshot?.sku ?? "nil") failure \(byTag?.failure ?? "none")", "1009870133 failure none")
        let byPage = await model.lookup("1009870133", retailer: .homeDepot, pageID: "000")
        check("sample lookup: the item page's \"Check again\"", "\(byPage?.snapshot?.sku ?? "nil")", "1009870133")
        let garbage = await model.lookup("not a code")
        check("sample lookup: not a code", "\(garbage?.failure != nil) \(garbage?.snapshot == nil)", "true true")
        check("sample lookup: no lookup left running", "\(model.lookingUp ?? "none")", "none")
        check("sample lookup: no page was loaded in either retailer's tab", pagesLoaded(), "none,none")

        // 8. A reading can be noted for a tracked item from outside the model: an item saved
        //    from a PennyCentral record whose store page is read later.
        if let record = model.clearanceItems(for: .homeDepot).first(where: { item in
            item.isThirdPartyRecord && item.priceCents != nil && !model.isWatching(DetailItem(lead: nil, snapshot: item))
        }) {
            let item = DetailItem(lead: nil, snapshot: record)
            model.toggleWatch(item)
            var storePage = record
            storePage.sourceName = nil
            storePage.possiblePenny = nil
            storePage.checkedAt = nil
            storePage.checkedText = nil
            storePage.fetchedAt = now
            storePage.priceCents = (record.priceCents ?? 0) + 646
            model.noteForWatchlist(storePage, at: home)
            if let watched = model.watched(for: item) {
                // (A tag scanned earlier for the same item is attached when it is saved; left out here.)
                let sources = tracker.log(for: watched.id).observations.filter { $0.source != .tag }.map(\.source.rawValue).joined(separator: ",")
                check("saved from a record, page read later: the page is the item's reading",
                      "third-party \(watched.snapshot?.isThirdPartyRecord ?? true) price moved \((watched.snapshot?.priceCents ?? 0) - (record.priceCents ?? 0)) saved at the record's \(watched.addedPriceCents == record.priceCents) history \(sources)",
                      "third-party false price moved 646 saved at the record's true history record,site")
                model.noteForWatchlist(record, at: home)
                check("saved from a record, page read later: a later record does not replace the page",
                      "third-party \(model.watched(for: item)?.snapshot?.isThirdPartyRecord ?? true)", "third-party false")
            } else {
                check("record item saved", "missing", "saved")
            }
        } else {
            check("sample data has a PennyCentral record that is not tracked", "none", "one")
        }

        // 10. Edge cases.
        // A tag that gave no number cannot be tracked or looked up, and changes nothing.
        var numberless = reading(sku: "0", priceCents: 1, inferred: true, title: "NO NUMBER READ")
        numberless.sku = nil
        let countBefore = model.watchlist.count
        model.noteTag(numberless, makeCurrent: false)
        let noLookup = await model.lookup(numberless)
        check("no number: not tracked, not looked up, nothing added",
              "\(model.track(numberless) == nil) \(noLookup == nil) \(model.isTracking(numberless)) \(model.watchlist.count - countBefore)", "true true false 0")
        // Lowe's: 2¢ printed on the tag is the bottom price and is logged as the tag's print,
        // but it is not the item's saved price: a bottom price is only a price once a store
        // page or the register shows it. 5¢ is an ordinary clearance price.
        func lowesReading(sku: String, priceCents: Int) -> TagReading {
            var reading = TagReading(retailer: .lowes, capturedAt: now, title: "LOWES CHECK ITEM", priceCents: priceCents, wasCents: 9900,
                                     sku: sku, storeNumber: model.selected[.lowes]?.number, hasWasMarker: true, smallPrintWasRead: true)
            reading.kind = TagRules.kind(of: reading)
            return reading
        }
        for (sku, price, expected) in [("3300221", 2, "penny Bottom-price tag (2¢) saved nil observations [tag 2] tags [2 penny]"),
                                       ("3300222", 5, "clearance Clearance tag saved 5 observations [tag 5] tags [5 clearance]")] {
            let tag = lowesReading(sku: sku, priceCents: price)
            model.noteTag(tag, makeCurrent: false)
            if let tracked = model.track(tag) {
                check("lowes \(price)¢ printed: kind, headline, saved price and history",
                      "\(tag.kind.rawValue) \(TagRules.assess(tag, now: now).headline) saved \(saved(tracked.id)) \(history(tracked.id))", expected)
            } else {
                check("lowes \(price)¢ printed: tracked", "nil", "an entry")
            }
        }
        // A correction that replaces an inferred penny with a dollar price goes in as a tag reading.
        let repriced = reading(sku: "1002693066", priceCents: 1, inferred: true, title: "SOLAR GARDEN STAKE")
        model.noteTag(repriced, makeCurrent: false)
        if let tracked = model.track(repriced) {
            let fixed = TagEditSheet.corrected(repriced, priceCents: 500, wasCents: 4368, tagDate: repriced.tagDate, sku: repriced.sku)
            model.noteTag(fixed, makeCurrent: false)
            check("inferred penny corrected to $5.00: the correction is the only price logged", "\(saved(tracked.id)) \(history(tracked.id))",
                  "nil observations [tag 500] tags [500 clearance]")
            // A second photo of the same tag (a new reading, inferred again) adds no price.
            let second = reading(sku: "1002693066", priceCents: 1, inferred: true, title: "SOLAR GARDEN STAKE")
            model.noteTag(second)
            check("a later inferred read of the same tag adds no price", history(tracked.id),
                  "observations [tag 500] tags [nil inferred clearance, 500 clearance]")
            model.removeWatched([tracked.id])
            check("stopped tracking: the history is gone, the tag log is not",
                  "\(model.isTracking(second)) \(history(tracked.id)) log \(tracker.tagLog.contains { $0.id == second.id })", "false observations [] tags [] log true")
        } else {
            check("inferred penny to be corrected: tracked", "nil", "an entry")
        }
        // Six-digit Home Depot SKUs, however they are written, and the shelf tag's own barcode.
        for raw in ["514706", "0000-514-706", "9807514706", "98070000514706"] {
            let found = await model.lookup(raw, retailer: .homeDepot)
            let isTagCode = BarcodeNormalizer.normalize(raw)?.isShelfTag == true
            check("sample lookup by \(raw)",
                  "\(found?.snapshot?.sku ?? "nil") shelf-tag note \(found?.snapshot?.notes.count { $0.contains("shelf tag's own barcode") } ?? 0) store-number note \(found?.snapshot?.notes.count { $0.contains("Looked up by store SKU") } ?? 0) staff wording \(found?.snapshot?.notes.contains { $0.lowercased().contains("associate") } ?? false)",
                  "514706 shelf-tag note \(isTagCode ? 1 : 0) store-number note \(isTagCode ? 0 : 1) staff wording false")
        }
        check("sample lookup: still no page loaded", pagesLoaded(), "none,none")
        // A model that holds nothing at all: no scan history, no tracked items, no tags.
        let empty = AppModel()
        let lone = reading(sku: "1001262029", priceCents: 1, inferred: true, title: "PADLOCK 2PK")
        empty.noteTag(lone, makeCurrent: false)
        check("empty model: saving without making current shows nothing", "\(empty.latestTag == nil) log \(empty.tracker.tagLog.count)", "true log 1")
        if let tracked = empty.track(lone) {
            let log = empty.tracker.log(for: tracked.id)
            check("empty model: inferred penny tracked with no price anywhere",
                  "saved \(cents(tracked.addedPriceCents)) observations \(log.observations.count) tags \(log.tags.map { "\(cents($0.priceCents)) inferred \($0.priceIsInferred)" }) title \(tracked.title)",
                  "saved nil observations 0 tags [\"nil inferred true\"] title PADLOCK 2PK")
            let missing = await empty.lookup(lone)
            check("empty model: a lookup finds nothing and logs nothing",
                  "\(missing?.snapshot == nil) \(missing?.failure != nil) observations \(empty.tracker.log(for: tracked.id).observations.count)", "true true observations 0")
            empty.removeWatched([tracked.id])
        } else {
            check("empty model: tracked", "nil", "an entry")
        }

        // 9. The real path, with a photo of a penny tag whose item is already tracked.
        if let photo, let (image, orientation) = loadPhoto(photo) {
            let first = await TagAnalyzer.analyze(image, orientation: orientation, retailer: .homeDepot, now: now).first
            if let sku = first?.sku {
                var placeholder = reading(sku: sku, priceCents: nil, title: first?.title ?? "PHOTO ITEM")
                placeholder.wasCents = nil
                placeholder.hasWasMarker = false
                let tracked = model.track(placeholder)
                model.dismissTag()
                let readings = await model.readTag(image, orientation: orientation, retailer: .homeDepot)
                check("photo: read as a penny by its layout", readings.first.map { "\(cents($0.priceCents)) inferred \($0.priceIsInferred) \($0.kind.rawValue) | \(TagRules.assess($0, now: now).headline)" } ?? "no tag",
                      "1 inferred true penny | Looks like a penny tag")
                check("photo: it is the Scan tab's reading", "\(model.latestTag != nil && model.latestTag?.id == readings.first?.id)", "true")
                if let tracked {
                    let log = tracker.log(for: tracked.id)
                    check("photo: nothing priced reached the tracked item's history",
                          "\(log.observations.map { "\($0.source.rawValue) \(cents($0.priceCents))" }) saved \(saved(tracked.id)) newest tag \(log.tags.first.map { "\(cents($0.priceCents)) inferred \($0.priceIsInferred)" } ?? "none")",
                          "[] saved nil newest tag nil inferred true")
                }
            } else {
                check("photo: a tag with a SKU was read", "none", "one")
            }
        }
        return results
    }

    private static func loadPhoto(_ name: String) -> (CGImage, CGImagePropertyOrientation)? {
        let url = URL.documentsDirectory.appending(path: name)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientation = (properties?[kCGImagePropertyOrientation] as? UInt32).flatMap(CGImagePropertyOrientation.init(rawValue:)) ?? .up
        return (image, orientation)
    }
}
#endif
