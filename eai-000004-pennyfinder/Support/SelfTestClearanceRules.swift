#if DEBUG
import Foundation
import SwiftUI
import UIKit

/// Table checks for the clearance core: what counts as clearance at the user's store, how
/// hidden-price items are filtered and sorted, what a page reading keeps of a third party's
/// record, how the verdict words each kind of evidence, when the sources are read again, and
/// that a file saved by an earlier version still loads. The second half (`dealsRules`) checks
/// the Deals screen's own rules: how money is parsed, where a nearby card with a record
/// belongs, how the shared rows word each kind of evidence, what a tracked item's change is
/// measured from, that one unreadable value never costs the saved file, every path of
/// `ClearanceStore.refresh` (with stand-in sources), the app's accent and its contrast, and
/// the footnotes. Nothing here reads a site.
///
/// Launch with `PF_DEMO=1 PF_CLEARANCE_CHECK=1` (prefix each with `SIMCTL_CHILD_` for
/// `simctl launch --console-pty`). Every check prints one line:
///
///     PF_CLEARANCE_CHECK ok   <name>: <value>
///     PF_CLEARANCE_CHECK FAIL <name>: got <value> | expected <value>
///
/// and the run ends with `PF_CLEARANCE_CHECK done: <passed> passed, <failed> failed`.
///
/// To check a file an earlier build really wrote, copy it into the app's Application Support
/// folder as `old-clearance-fixture.json` first; the check then loads it through
/// `ClearanceStore.init` and prints what it held. Without the file, only the built-in copy of
/// the old format is loaded (written to disk first, so the same loader reads it).
enum ClearanceRuleChecks {
    static var isRequested: Bool {
        ProcessInfo.processInfo.environment["PF_CLEARANCE_CHECK"] != nil
    }

    private static var passed = 0
    private static var failed = 0

    private static func check(_ name: String, _ got: String, _ expected: String) {
        if got == expected {
            passed += 1
            print("PF_CLEARANCE_CHECK ok   \(name): \(got)")
        } else {
            failed += 1
            print("PF_CLEARANCE_CHECK FAIL \(name): got \(got) | expected \(expected)")
        }
    }

    private static func check(_ name: String, _ got: Bool, _ expected: Bool = true) {
        check(name, "\(got)", "\(expected)")
    }

    /// Prints a value that is there to be read, not compared.
    private static func show(_ name: String, _ value: String) {
        print("PF_CLEARANCE_CHECK show \(name): \(value)")
    }

    // MARK: Sample snapshots

    private static let now = Date.now

    private static func page(_ id: String, price: Int?, was: Int? = nil, stock: Int? = nil, note: String? = nil,
                             flag: Bool = true, notes: [String] = [], retailer: Retailer = .homeDepot,
                             minutesAgo: Double = 20) -> ProductSnapshot {
        var snapshot = ProductSnapshot(retailer: retailer, title: "Item-\(id)")
        snapshot.storeNumber = "4102"
        snapshot.itemID = id
        snapshot.priceCents = price
        snapshot.wasCents = was
        snapshot.stock = stock
        snapshot.stockNote = note
        snapshot.clearanceFlag = flag
        snapshot.notes = notes
        snapshot.fetchedAt = now.addingTimeInterval(-minutesAgo * 60)
        return snapshot
    }

    private static func record(_ id: String, price: Int?, was: Int? = nil, stock: Int? = nil, aisle: String? = nil,
                               possiblePenny: Bool = false, daysAgo: Double? = 2, minutesSinceRead: Double = 20) -> ProductSnapshot {
        var snapshot = page(id, price: price, was: was, stock: stock, minutesAgo: minutesSinceRead)
        snapshot.sourceName = ClearanceFinderService.sourceName
        snapshot.possiblePenny = possiblePenny
        snapshot.aisle = aisle
        snapshot.bay = aisle == nil ? nil : "001"
        if let daysAgo {
            snapshot.checkedAt = now.addingTimeInterval(-daysAgo * 86_400)
            snapshot.checkedText = "Updated \(Int(daysAgo)) days ago"
        }
        return snapshot
    }

    private static let hidden = [RetailerClient.hiddenClearancePriceNote]
    private static let nearbyNote = [RetailerClient.clearanceNearbyNote]

    private static func ids(_ items: [ProductSnapshot]) -> String {
        items.map { $0.itemID ?? "?" }.joined(separator: ",")
    }

    private static func text(_ value: Int?) -> String { value.map(String.init) ?? "nil" }
    private static func text(_ value: Bool?) -> String { value.map { "\($0)" } ?? "nil" }

    // MARK: Run

    static func run(model: AppModel) async {
        passed = 0
        failed = 0
        stock()
        nearby()
        hiddenPrice()
        combine()
        verdicts()
        staleness()
        failures(model: model)
        oldFile()
        await filterSaves()
        sampleData(model: model)
        await dealsRules(model: model)
        print("PF_CLEARANCE_CHECK done: \(passed) passed, \(failed) failed")
    }

    // MARK: Stock here is this store's stock

    private static func stock() {
        let table: [(String, Int?, String?, Bool?)] = [
            ("count 3", 3, nil, true),
            ("count 0", 0, nil, false),
            ("nothing said", nil, nil, nil),
            ("Nearby only: 5 at Keller (3.8 mi)", nil, RetailerClient.nearbyOnlyPrefix + "5 at Keller (3.8 mi)", false),
            ("older wording, Pickup Nearby: 1 in stock at Lakeside", nil, "Pickup Nearby: 1 in stock at Lakeside", false),
            ("older Lowe's wording, 11 nearby", nil, "Pickup 11 nearby at Southlake Lowe's (7.9 mi. away)", false),
            ("Limited stock", nil, "Limited stock", true),
            ("In stock", nil, "In stock", true),
            ("Out of stock", nil, "Out of stock", false),
            ("Not available in store", nil, "Not available in store", false),
        ]
        for (name, count, note, expected) in table {
            check("inStock, \(name)", text(page("s", price: 500, stock: count, note: note).inStock), text(expected))
        }
        let items = [
            page("near", price: 500, was: 1000, note: RetailerClient.nearbyOnlyPrefix + "5 at Keller (3.8 mi)"),
            page("old", price: 600, was: 1000, note: "Pickup Nearby: 1 in stock at Lakeside"),
            page("unknown", price: 650, was: 1000),
            page("here", price: 700, was: 1000, stock: 3),
        ]
        var filter = ClearanceFilter()
        filter.inStockOnly = true
        check("In stock filter keeps only stock here", ids(filter.apply(to: items, now: now)), "here")
        filter = ClearanceFilter()
        filter.sort = .inStockFirst
        check("In stock here first", ids(filter.apply(to: items, now: now)), "here,near,old,unknown")
    }

    // MARK: Items only a nearby store has

    private static func nearby() {
        let site = [
            page("A", price: 24900, stock: 4, notes: hidden),
            page("B", price: 11900, note: RetailerClient.nearbyOnlyPrefix + "3 at Lakeside (6.2 mi)", flag: false, notes: nearbyNote),
            page("C", price: 8900, note: "Pickup Nearby: 1 in stock at Lakeside", flag: false, notes: nearbyNote),
            page("D", price: 4500, stock: 2, flag: false, notes: [RetailerClient.clearanceUnmarkedNote]),
            page("E", price: 3000, was: 6000, note: RetailerClient.nearbyOnlyPrefix + "2 at Mill Creek", flag: false, notes: nearbyNote),
            page("G", price: 5000, note: RetailerClient.nearbyOnlyPrefix + "1 at Lakeside", flag: false, notes: nearbyNote),
            page("B", price: 11900, note: RetailerClient.nearbyOnlyPrefix + "3 at Lakeside (6.2 mi)", flag: false, notes: nearbyNote),
        ]
        var listed = page("E", price: 3000, was: 6000, flag: false)
        listed.stockNote = nil
        let records = [
            record("A", price: 1092, was: 4368, stock: 5, aisle: "14"),
            record("F", price: 450, was: 1798, stock: 11, aisle: "46"),
            record("G", price: 874, was: 3497, stock: 2, aisle: "54", possiblePenny: true),
        ]
        let lists = ClearanceStore.merge(siteItems: site, listing: [listed], records: records)
        check("clearance at the store", ids(lists.here), "A,E,F,G")
        check("clearance count leaves nearby items out", "\(lists.here.count)", "4")
        check("at nearby stores (no duplicate)", ids(lists.nearby), "B,C,D")
        check("nearby items are not flagged clearance here", lists.nearby.allSatisfy { $0.clearanceElsewhere && !$0.clearanceFlag })
        check("nearby evidence", lists.nearby.map(\.evidence.rawValue).joined(separator: ","), "listedNearby,listedNearby,listedNearby")
        for item in lists.nearby {
            let verdict = PennyAnalyzer.evaluate(item, now: now)
            check("nearby \(item.itemID ?? "?") badge", "\(verdict.level) \(verdict.badgeTitle)", "regular CLEARANCE NEARBY")
        }
        // E is a markdown by the store's own markdown listing; the nearby card only adds its stock note.
        let e = lists.here.first { $0.itemID == "E" }
        check("E keeps the markdown listing's reading", "\(text(e?.percentOff)) elsewhere \(e?.clearanceElsewhere ?? true) stock \(text(e?.inStock)) note \(e?.stockNote ?? "nil")",
              "50 elsewhere false stock false note Nearby only: 2 at Mill Creek")
        // G is listed for a nearby store, and PennyCentral has a record of it for this one. It
        // is counted at the store on the record's word and stays the record: the card's price
        // is not this store's. The card's "none here" stands against the record's count.
        let g = lists.here.first { $0.itemID == "G" }
        check("G stays the record, with the card's word about this store",
              "record \(g?.isThirdPartyRecord ?? false) price \(text(g?.priceCents)) possible \(text(g?.possiblePenny)) nearby wording \(g?.clearanceElsewhere ?? true) site shows none here \(g?.siteShowsNoneHere ?? false) on hand \(text(g?.onHandBySource))",
              "record true price 874 possible true nearby wording false site shows none here true on hand false")
        var filter = ClearanceFilter()
        filter.search = "item-c"
        check("nearby section follows the search", ids(filter.applyToNearby(lists.nearby)), "C")
        filter = ClearanceFilter()
        filter.inStockOnly = true
        filter.depth = .late
        check("nearby section ignores price and stock filters", ids(filter.applyToNearby(lists.nearby)), "B,C,D")
    }

    // MARK: Hidden-price items have no known markdown

    private static func hiddenPrice() {
        let k1 = page("K1", price: 1000, was: 4000, stock: 1)
        let k2 = page("K2", price: 3000, was: 4000, stock: 1)
        let h1 = page("H1", price: 900, was: 9000, stock: 1, notes: hidden)
        let h2 = page("H2", price: 30000, stock: 1, notes: hidden)
        let n = page("N", price: 500, stock: 1)
        let items = [h1, k2, h2, n, k1]

        check("hidden price: no percent off", text(h1.percentOff), "nil")
        check("hidden price: no saving", text(h1.savingsCents), "nil")
        check("hidden price: no known price", text(h1.knownPriceCents), "nil")
        check("hidden price: stage", "\(h1.markdownStage)", "unknown")
        check("hidden price: evidence", h1.evidence.rawValue, "onlinePriceOnly")
        check("known price: percent off", text(k1.percentOff), "75")

        func order(_ sort: ClearanceFilter.Sort) -> String {
            var filter = ClearanceFilter()
            filter.sort = sort
            return ids(filter.apply(to: items, now: now))
        }
        check("sort, biggest markdown", order(.biggestMarkdown), "K1,K2,H1,H2,N")
        check("sort, lowest price", order(.lowestPrice), "N,K1,K2,H1,H2")
        check("sort, biggest saving", order(.biggestSaving), "K1,K2,H1,H2,N")

        func kept(_ change: (inout ClearanceFilter) -> Void) -> (String, Int) {
            var filter = ClearanceFilter()
            change(&filter)
            return (ids(filter.apply(to: items, now: now)), filter.hiddenPriceLeftOut(of: items, now: now))
        }
        for depth in ClearanceFilter.Depth.allCases {
            let expected: (String, Int) = switch depth {
            case .any: ("K1,K2,H1,H2,N", 0)
            case .early: ("K2", 2)
            case .middle: ("", 2)
            case .late, .nearPenny: ("K1", 2)
            case .deepest: ("", 2)
            }
            let got = kept { $0.depth = depth }
            check("depth \(depth.rawValue)", "\(got.0) | left out \(got.1)", "\(expected.0) | left out \(expected.1)")
        }
        // The clearance price is at or below the online price, so an online price under the
        // cap is certain to pass; one over it is unknown and left out.
        var got = kept { $0.priceCap = .ten }
        check("under $10", "\(got.0) | left out \(got.1)", "H1,N | left out 1")
        got = kept { $0.priceCap = .twentyFive }
        check("under $25", "\(got.0) | left out \(got.1)", "K1,H1,N | left out 1")
        got = kept { $0.priceCap = .ten; $0.depth = .late }
        check("under $10 and 60%+", "\(got.0) | left out \(got.1)", " | left out 2")

        // A record that gives no age is not passed off as fresh.
        let dated = record("R1", price: 700, was: 1400, daysAgo: 2)
        let undated = record("R2", price: 700, was: 1400, daysAgo: nil)
        let fresh = page("P", price: 700, was: 1400, minutesAgo: 30)
        var filter = ClearanceFilter()
        filter.freshness = .day
        check("checked in the last day", ids(filter.apply(to: [dated, undated, fresh], now: now)), "P")
        filter.freshness = .threeDays
        check("checked in the last 3 days", ids(filter.apply(to: [dated, undated, fresh], now: now)), "R1,P")
        filter = ClearanceFilter()
        filter.sort = .newestCheck
        check("most recently checked, no age last", ids(filter.apply(to: [undated, dated, fresh], now: now)), "P,R1,R2")
    }

    // MARK: A page reading and a third party's record

    private static func combine() {
        let bare = page("M", price: 2225, flag: false)
        let recorded = record("M", price: 874, was: 3497, stock: 2, aisle: "54", possiblePenny: true)
        func describe(_ item: ProductSnapshot) -> String {
            "record \(item.isThirdPartyRecord) price \(text(item.priceCents)) was \(text(item.wasCents)) stock \(text(item.stock)) inStock \(text(item.inStock)) "
                + "aisle \(item.aisle ?? "nil") clearance \(item.clearanceFlag) percent \(text(item.percentOff)) possible \(text(item.possiblePenny)) | "
                + "record's price \(text(item.matchedRecord?.priceCents)) was \(text(item.matchedRecord?.wasCents)) stock \(text(item.matchedRecord?.stock)) "
                + "aisle is the record's \(text(item.matchedRecord?.suppliedLocation))"
        }
        let expected = "record false price 2225 was nil stock nil inStock nil aisle 54 clearance false percent nil possible true | "
            + "record's price 874 was 3497 stock 2 aisle is the record's true"
        let merged = ClearanceStore.combine(bare, recorded)
        check("page + record", describe(merged), expected)
        check("record + page (same result)", describe(ClearanceStore.combine(recorded, bare)), expected)
        check("merged row line", merged.matchedRecordRowLine(now: now) ?? "nil",
              "PennyCentral record, updated 2 days ago: recorded $8.74 · 2 on hand · aisle is from the record")
        for line in merged.matchedRecordLines(now: now) { show("merged item page line", line) }
        check("merged item page lines name the record", merged.matchedRecordLines(now: now).count, 3)
        show("merged note", merged.notes.joined(separator: " | "))

        var placed = bare
        placed.aisle = "07"
        placed.stock = 6
        let own = ClearanceStore.combine(placed, recorded)
        check("page with its own aisle and stock keeps them",
              "aisle \(own.aisle ?? "nil") stock \(text(own.stock)) aisle is the record's \(text(own.matchedRecord?.suppliedLocation))",
              "aisle 07 stock 6 aisle is the record's nil")

        // The record's stock is not copied into the page reading, but reading the page must not
        // drop the item from "In stock" when the page says nothing about stock and the record
        // lists some. A page that shows none here stands against the record.
        var inStockOnly = ClearanceFilter()
        inStockOnly.inStockOnly = true
        var noted = record("M", price: 874, was: 3497, aisle: "54")
        noted.stockNote = "In stock"
        let byNote = ClearanceStore.combine(bare, noted)
        check("page with no stock + record with a count: kept by In stock",
              "\(text(merged.inStock)) \(text(merged.onHandBySource)) \(inStockOnly.matches(merged, now: now))", "nil true true")
        check("page with no stock + record noted In stock: kept by In stock",
              "\(text(byNote.stock)) \(byNote.stockNote ?? "nil") \(text(byNote.onHandBySource)) \(inStockOnly.matches(byNote, now: now))", "nil nil true true")
        check("record's In stock note is named as the record's", byNote.matchedRecordRowLine(now: now) ?? "nil",
              "PennyCentral record, updated 2 days ago: recorded $8.74 · in stock · aisle is from the record")
        let soldOut = ClearanceStore.combine(page("M", price: 2225, note: "Out of stock", flag: false), recorded)
        check("page showing none here stands against the record's count",
              "\(text(soldOut.onHandBySource)) \(inStockOnly.matches(soldOut, now: now))", "false false")
        let elsewhere = ClearanceStore.combine(page("M", price: 2225, note: "Nearby only: 2 at Keller (3.8 mi)", flag: false), recorded)
        check("page showing stock nearby only stands against the record's count", inStockOnly.matches(elsewhere, now: now), false)
        var order = ClearanceFilter()
        order.sort = .inStockFirst
        check("in-stock-first counts the record's stock when the page says nothing",
              ids(order.apply(to: [page("N", price: 500, was: 1000, note: "Out of stock"), merged], now: now)), "M,N")

        // A record of the bottom price matched to a page that shows another price: still a
        // lead, worded as a record, never the penny level and never "$0.01".
        let pennyRecord = ClearanceStore.combine(page("P", price: 1297, stock: 1, flag: false), record("P", price: 1, was: 1297, stock: 1))
        let pennyVerdict = PennyAnalyzer.evaluate(pennyRecord, now: now)
        check("page + record of 1¢: page price stands", "\(text(pennyRecord.priceCents)) \(PennyAnalyzer.isBottomPrice(pennyRecord))", "1297 false")
        check("page + record of 1¢: verdict", "\(pennyVerdict.level) \(pennyVerdict.badgeTitle)", "possiblePenny PENNY RECORD")
        check("page + record of 1¢: reason", pennyVerdict.reasons.first ?? "nil",
              "PennyCentral recorded 1¢ at this store, updated 2 days ago. A record from earlier, not a live price and not a register scan.")
        check("page + record of 1¢: row line", pennyRecord.matchedRecordRowLine(now: now) ?? "nil", "PennyCentral record, updated 2 days ago: recorded 1¢")

        // Two pages of the retailer's own site fill each other in, with nothing to attribute.
        let listing = page("M", price: 2225, was: 4450, stock: 3)
        let pages = ClearanceStore.combine(bare, listing)
        check("page + page", "was \(text(pages.wasCents)) stock \(text(pages.stock)) record \(pages.matchedRecord == nil ? "none" : "set")", "was 4450 stock 3 record none")

        // A record is never dated by when the app read it.
        let table: [(String, Double?, Double, String)] = [
            ("fresh reading repeats the source's words", 2, 20, "updated 2 days ago"),
            ("no age given", nil, 20, "age not given"),
            ("no age given, read long ago", nil, 3 * 24 * 60, "age not given"),
        ]
        for (name, days, minutes, expected) in table {
            check("record age, \(name)", record("R", price: 148, daysAgo: days, minutesSinceRead: minutes).recordAgeText(now: now), expected)
        }
        show("record age, source's words gone stale", record("R", price: 148, daysAgo: 2, minutesSinceRead: 5 * 60).recordAgeText(now: now))
        var words = record("R", price: 148, daysAgo: nil, minutesSinceRead: 5 * 60)
        words.checkedText = "Updated 4 hours ago"
        show("record age, words with no date, read 5 hours ago", words.recordAgeText(now: now))
    }

    // MARK: How the verdict words each kind of evidence

    private static func verdicts() {
        func line(_ snapshot: ProductSnapshot, lead: PennyLead? = nil) -> (PennyVerdict, String) {
            let verdict = PennyAnalyzer.evaluate(snapshot, lead: lead, now: now)
            return (verdict, "\(verdict.level) \"\(verdict.badgeTitle)\"")
        }
        func noPercent(_ verdict: PennyVerdict) -> Bool {
            !verdict.reasons.contains { $0.contains("% off") }
        }

        var result = line(page("V1", price: 1, was: 398, stock: 1))
        check("Home Depot page at 1¢", result.1, "penny \"PENNY PRICE\"")
        check("Home Depot page at 1¢, first reason", result.0.reasons.first ?? "", "The store page shows 1¢.")
        check("Home Depot page at 1¢, no percentage", noPercent(result.0))
        check("1¢ from $12.97 is not 100% off", text(page("V", price: 1, was: 1297).percentOff), "99")

        result = line(page("V2", price: 2, was: 248, stock: 1, retailer: .lowes))
        check("Lowe's page at 2¢", result.1, "penny \"2¢ PRICE\"")

        result = line(record("V3", price: 1, was: 1297, stock: 1, daysAgo: 3))
        check("PennyCentral record at 1¢ is not a penny price", result.1, "possiblePenny \"PENNY RECORD\"")
        check("PennyCentral record at 1¢, first reason", result.0.reasons.first ?? "",
              "PennyCentral recorded 1¢ at this store, updated 3 days ago. A record from earlier, not a live price and not a register scan.")
        check("PennyCentral record at 1¢, no percentage", noPercent(result.0))

        result = line(record("V4", price: 148, was: 498, daysAgo: nil))
        check("record with no age", result.0.reasons.first ?? "",
              "PennyCentral recorded $1.48 at this store, age not given. A record from earlier, not a live price.")
        check("record with no age never says checked", !result.0.reasons.contains { $0.contains("checked") })

        result = line(page("V5", price: 4498, was: 4498, note: "Not available in store", flag: false))
        check("WAS equal to the price is no markdown", "\(text(page("V5", price: 4498, was: 4498).percentOff)) \(result.1)", "nil regular \"REGULAR PRICE\"")
        check("WAS equal to the price, no percentage", noPercent(result.0))

        result = line(page("V6", price: 0, was: 1297, stock: 1))
        check("price of nothing is not a penny", result.1, "clearance \"NO PRICE SHOWN\"")
        check("price of nothing has no percent off", text(page("V6", price: 0, was: 1297).percentOff), "nil")

        result = line(page("V7", price: 24900, was: 32900, stock: 4, notes: hidden))
        check("online price only", result.1, "clearance \"IN-STORE CLEARANCE\"")
        check("online price only, no percentage", noPercent(result.0))

        result = line(page("V8", price: 11900, was: 14900, note: RetailerClient.nearbyOnlyPrefix + "3 at Lakeside", flag: false, notes: nearbyNote))
        check("nearby only", result.1, "regular \"CLEARANCE NEARBY\"")
        check("nearby only, no percentage", noPercent(result.0))

        let lead = PennyLead(retailer: .homeDepot, sku: "V9", title: "Check item V9", pennyCents: 1, reports: 7,
                             lastSeen: "Yesterday", sourceName: PennyListService.sourceName)
        result = line(page("V9", price: 4498, was: 4498, flag: false), lead: lead)
        check("shopper report", result.1, "pennyLead \"REPORTED PENNY\"")
        check("shopper report wording", result.0.reasons.first ?? "",
              "Reported at 1¢ on \(PennyAnalyzer.listName(PennyListService.sourceName)) by 7 shoppers, last seen yesterday. Shopper reports are leads, not the price at your store.")

        let merged = ClearanceStore.combine(page("V10", price: 2225, stock: 2, flag: false), record("V10", price: 874, was: 3497, stock: 2, aisle: "54", possiblePenny: true))
        result = line(merged)
        check("page matched to a flagged record", result.1, "possiblePenny \"POSSIBLE PENNY\"")
        check("the flag is named as PennyCentral's, not the store site's",
              result.0.reasons.contains { $0.hasPrefix("PennyCentral flags it as a possible penny (their record: updated 2 days ago)") }
                && !result.0.reasons.contains { $0.contains("homedepot.com flags") })
        check("a record's clearance mark is not the page's", !result.0.reasons.contains("The page marks this item as clearance."))
        for reason in result.0.reasons { show("page matched to a flagged record, reason", reason) }

        result = line(record("V11", price: 874, was: 3497, stock: 2, aisle: "54", possiblePenny: true))
        for reason in result.0.reasons { show("flagged record, reason", reason) }
        check("a record's stock is worded as the record's", result.0.reasons.contains { $0.hasPrefix("PennyCentral's record lists 2 on hand at this store") })
    }

    // MARK: When the sources are read again

    private static func staleness() {
        func minutes(_ count: Double) -> Date { now.addingTimeInterval(-count * 60) }
        func state(tried: Double?, site: Double?, records: Double?) -> ClearanceState {
            ClearanceState(updated: tried.map(minutes), storeNumber: "4102", siteRead: site.map(minutes), recordsRead: records.map(minutes))
        }
        let table: [(String, ClearanceState, Retailer, Bool, Bool)] = [
            ("never tried", state(tried: nil, site: nil, records: nil), .homeDepot, true, true),
            ("every source failed 1 minute ago", state(tried: 1, site: nil, records: nil), .homeDepot, true, false),
            ("every source failed 16 minutes ago", state(tried: 16, site: nil, records: nil), .homeDepot, true, true),
            ("site read, records failed, 10 minutes ago", state(tried: 10, site: 10, records: nil), .homeDepot, true, false),
            ("site read, records failed, 20 minutes ago", state(tried: 20, site: 20, records: nil), .homeDepot, true, true),
            ("site failed 20 minutes ago, last read 2 hours ago", state(tried: 20, site: 120, records: 20), .homeDepot, true, false),
            ("site failed 20 minutes ago, last read 4 hours ago", state(tried: 20, site: 240, records: 20), .homeDepot, true, true),
            ("both read 1 hour ago", state(tried: 60, site: 60, records: 60), .homeDepot, true, false),
            ("both read 4 hours ago", state(tried: 240, site: 240, records: 240), .homeDepot, true, true),
            ("records turned off, site read 1 hour ago", state(tried: 60, site: 60, records: nil), .homeDepot, false, false),
            ("Lowe's, site read 1 hour ago", state(tried: 60, site: 60, records: nil), .lowes, true, false),
            ("file from an earlier version, stamped 1 hour ago", state(tried: 60, site: nil, records: nil), .homeDepot, true, true),
        ]
        for (name, state, retailer, usesRecords, expected) in table {
            check("read again? \(name)", state.needsReading(retailer: retailer, usesRecords: usesRecords, now: now), expected)
        }

        // A failed reading stamps only the try; what was read before keeps its own time.
        var state = ClearanceState(storeNumber: "4102")
        let first = minutes(200), second = minutes(5)
        state.siteWasRead([page("X", price: 500, stock: 1)], at: first)
        state.recordsWereRead([record("Y", price: 500)], total: 40, at: first)
        state.tried(at: first)
        state.tried(at: second)
        check("after a failed reading: tried", state.updated == second)
        check("after a failed reading: site still dated by its last good reading", state.siteRead == first)
        check("after a failed reading: records still dated by their last good reading", state.recordsRead == first)
        check("after a failed reading: items kept", "\(state.siteItems.count) site, \(state.records.count) records", "1 site, 1 records")
        check("after a failed reading: not retried at once", state.needsReading(retailer: .homeDepot, usesRecords: true, now: now), false)
        check("after a failed reading: retried after the wait", state.needsReading(retailer: .homeDepot, usesRecords: true, now: now.addingTimeInterval(11 * 60)), true)
        // Each failed reading in a row doubles the wait, up to the three hours a good reading
        // lasts, so a site that keeps blocking is not asked (with every other source) every
        // 15 minutes for as long as the app is open.
        var failing = ClearanceState(storeNumber: "4102")
        var waits: [Int] = []
        for _ in 0..<6 {
            failing.tried(at: now, failed: true)
            waits.append(Int(failing.retryDelay() / 60))
        }
        check("wait after 1 to 6 failed readings in a row, minutes", waits.map(String.init).joined(separator: ","), "15,30,60,120,180,180")
        failing.updated = minutes(100)
        check("fourth failure in a row 100 minutes ago: not yet", { var s = failing; s.failedTries = 4; return s.needsReading(retailer: .homeDepot, usesRecords: true, now: now) }(), false)
        check("second failure in a row 100 minutes ago: read again", { var s = failing; s.failedTries = 2; return s.needsReading(retailer: .homeDepot, usesRecords: true, now: now) }(), true)
        failing.tried(at: now)
        check("a reading with no failure ends the count", text(failing.failedTries), "nil")
        check("file with no count of failures waits the plain 15 minutes", Int(ClearanceState().retryDelay() / 60), 15)

        // A time ahead of the clock (the clock was set back) is not trusted.
        check("read again? both sources dated 10 hours in the future",
              ClearanceState(updated: minutes(-600), storeNumber: "4102", siteRead: minutes(-600), recordsRead: minutes(-600))
                  .needsReading(retailer: .homeDepot, usesRecords: true, now: now), true)
        check("read again? tried dated in the future, nothing read",
              ClearanceState(updated: minutes(-60), storeNumber: "4102").needsReading(retailer: .homeDepot, usesRecords: true, now: now), true)
        check("record dated in the future gives no age", ProductSnapshot.recordAge(checkedAt: minutes(-600), checkedText: nil, fetchedAt: minutes(20), now: now), "age not given")

        state.dropRecords()
        check("records turned off: nothing of them kept", "\(state.records.count) \(text(state.recordsTotal)) \(state.recordsRead == nil)", "0 nil true")
    }

    // MARK: A failure belongs to the store it was read for

    private static func failures(model: AppModel) {
        let store = ClearanceStore(fileName: "check-clearance-failures.json", startEmpty: true)
        store.applyFailureForCheck(retailer: .homeDepot, storeNumber: "4102", message: "The page didn't load.")
        check("failure shows for its own store", store.siteError(for: .homeDepot, storeNumber: "4102") ?? "nil", "The page didn't load.")
        check("failure shows for the same store written 04102", store.recordsError(storeNumber: "04102") ?? "nil", "The page didn't load.")
        check("failure does not show for another store", store.siteError(for: .homeDepot, storeNumber: "4117") ?? "nil", "nil")
        check("records failure does not show for another store", store.recordsError(storeNumber: "4117") ?? "nil", "nil")
        check("failure does not show for the other retailer", store.siteError(for: .lowes, storeNumber: "4102") ?? "nil", "nil")
    }

    // MARK: A file saved by an earlier version still loads

    /// The file as versions before per-source reading times wrote it: no `siteRead`, no
    /// `recordsRead`, and snapshots without `matchedRecord`. Dates are seconds since 2001.
    private static let oldFormat = """
    {"states":{"homeDepot":{"siteItems":[{"retailer":"homeDepot","storeNumber":"4102","title":"Old site item","itemID":"390000001","priceCents":8997,"stockNote":"Pickup Nearby: 1 in stock at Lakeside","clearanceFlag":false,"notes":["Listed as in-store clearance at this store or one nearby; the site shows none on hand here."],"fetchedAt":818917449.37}],"records":[{"retailer":"homeDepot","storeNumber":"4102","storeName":"Riverton","storeState":"TX","title":"Old record","itemID":"390000002","sku":"1000000002","priceCents":874,"wasCents":3497,"stock":2,"aisle":"54","bay":"001","clearanceFlag":true,"notes":[],"fetchedAt":818917449.37,"category":"Garden","possiblePenny":true,"sourceName":"PennyCentral","checkedAt":818748249.37,"checkedText":"Updated 2 days ago"}],"recordsTotal":86,"notes":["An old note."],"updated":818919609.37,"storeNumber":"4102"},"lowes":{"siteItems":[],"records":[],"notes":[],"updated":818918889.37,"storeNumber":"2205"}},"filters":{"homeDepot":{"depth":"late","priceCap":2500,"freshness":"any","source":"all","sort":"aisle","inStockOnly":true,"possiblePennyOnly":false,"search":"ladder"}}}
    """

    private static func oldFile() {
        let directory = URL.applicationSupportDirectory
        let home = Store(retailer: .homeDepot, number: "4102", name: "Check", street: "", city: "", state: "TX",
                         postalCode: "", latitude: 0, longitude: 0)

        let name = "check-clearance-old-format.json"
        try? Data(oldFormat.utf8).write(to: directory.appending(path: name))
        let store = ClearanceStore(fileName: name)
        let state = store.states[.homeDepot]
        check("old format: items loaded", "\(state?.siteItems.count ?? -1) site, \(state?.records.count ?? -1) of \(text(state?.recordsTotal)) records, notes \(state?.notes.count ?? -1)",
              "1 site, 1 of 86 records, notes 1")
        check("old format: Lowe's state loaded", store.states[.lowes]?.storeNumber ?? "nil", "2205")
        check("old format: no reading time is made up", "\(state?.siteRead == nil) \(state?.recordsRead == nil)", "true true")
        check("old format: read again", store.isStale(for: home, now: now), true)
        let filter = store.filter(for: .homeDepot)
        check("old format: filters loaded", "\(filter.depth.rawValue) \(filter.priceCap.rawValue) \(filter.sort.rawValue) \(filter.inStockOnly) \(filter.search)", "late 2500 aisle true ladder")
        let lists = store.lists(for: .homeDepot, storeNumber: "4102", listing: [])
        check("old format: older nearby wording is still kept out of the count", "here \(ids(lists.here)) nearby \(ids(lists.nearby))", "here 390000002 nearby 390000001")
        check("old format: snapshot has no matched record", "\(state?.records.first?.matchedRecord == nil)", "true")
        check("old format: nothing written by loading", store.writeCount, 0)

        // A file an earlier build really wrote, when one has been copied in.
        let fixture = "old-clearance-fixture.json"
        if FileManager.default.fileExists(atPath: directory.appending(path: fixture).path) {
            let real = ClearanceStore(fileName: fixture)
            let held = real.states.sorted { $0.key.rawValue < $1.key.rawValue }.map { retailer, state in
                "\(retailer.rawValue) store \(state.storeNumber ?? "nil"): \(state.siteItems.count) site, \(state.records.count) records of \(text(state.recordsTotal)), "
                    + "stamped \(state.updated != nil), siteRead \(state.siteRead == nil ? "nil" : "set"), recordsRead \(state.recordsRead == nil ? "nil" : "set")"
            }
            check("earlier build's own file: loaded", !real.states.isEmpty)
            for line in held { show("earlier build's own file", line) }
            show("earlier build's own file, filters", real.filters.sorted { $0.key.rawValue < $1.key.rawValue }
                .map { "\($0.key.rawValue) search \"\($0.value.search)\" sort \($0.value.sort.rawValue)" }.joined(separator: "; "))
            if let first = real.states[.homeDepot]?.records.first {
                show("earlier build's own file, first record", "\(first.title) \(Money.string(first.priceCents)) \(first.recordAgeText(now: now))")
            }
        } else {
            show("earlier build's own file", "not present (copy one to Application Support/\(fixture) to check it)")
        }

        // What this version writes loads back the same, new fields included.
        var merged = ClearanceStore.combine(page("RT", price: 2225, flag: false), record("RT", price: 874, was: 3497, stock: 2, aisle: "54"))
        merged.fetchedAt = Date(timeIntervalSinceReferenceDate: 818_917_449)
        var written = ClearanceState(siteItems: [merged], storeNumber: "4102")
        written.siteRead = Date(timeIntervalSinceReferenceDate: 818_917_500)
        written.recordsRead = Date(timeIntervalSinceReferenceDate: 818_917_600)
        let back = (try? JSONEncoder().encode(written)).flatMap { try? JSONDecoder().decode(ClearanceState.self, from: $0) }
        check("round trip: reading times", "\(back?.siteRead == written.siteRead) \(back?.recordsRead == written.recordsRead)", "true true")
        check("round trip: matched record", back?.siteItems.first == merged)
    }

    // MARK: Typing in the search box does not write the file on every key

    private static func filterSaves() async {
        let store = ClearanceStore(fileName: "check-clearance-filter.json", startEmpty: true)
        var filter = ClearanceFilter()
        for text in ["l", "la", "lad", "ladd", "ladde", "ladder"] {
            filter.search = text
            store.setFilter(filter, for: .homeDepot)
        }
        check("six keystrokes: nothing written yet", store.writeCount, 0)
        check("six keystrokes: the filter itself is current", store.filter(for: .homeDepot).search, "ladder")
        try? await Task.sleep(for: .milliseconds(1_600))
        check("six keystrokes: written once after the pause", store.writeCount, 1)
        check("what was written loads back", ClearanceStore(fileName: "check-clearance-filter.json").filter(for: .homeDepot).search, "ladder")
        filter.search = "ladders"
        store.setFilter(filter, for: .homeDepot)
        store.saveNow()
        check("a waiting change is written when the app is put away", store.writeCount, 2)
    }

    private static func check(_ name: String, _ got: Int, _ expected: Int) {
        check(name, "\(got)", "\(expected)")
    }

    // MARK: The sample data

    /// Names a shopper would know. No sample title may contain one.
    private static let realBrands = [
        "ryobi", "milwaukee", "dewalt", "makita", "bosch", "ridgid", "husky", "kobalt", "craftsman", "hdx",
        "hampton bay", "glacier bay", "home decorators", "commercial electric", "defiant", "everbilt", "behr",
        "valspar", "kwikset", "schlage", "honeywell", "nest", "ecobee", "weber", "traeger", "moen", "delta",
        "kohler", "american standard", "lithonia", "philips", "ge ", "leviton", "lutron", "ring", "toro", "ego",
        "greenworks", "black+decker", "stanley", "klein", "werner", "gorilla", "rubbermaid", "sterilite", "3m",
        "scotts", "miracle-gro", "vigoro", "shop-vac", "hart", "allen + roth", "project source", "style selections",
    ]

    private static func sampleData(model: AppModel) {
        guard model.isDemo, let home = model.selected[.homeDepot] else {
            show("sample data", "not loaded (launch with PF_DEMO=1)")
            return
        }
        let listing = model.deals[.homeDepot]?.items ?? []
        let lists = model.clearance.lists(for: .homeDepot, storeNumber: home.number, listing: listing)
        let state = model.clearance.states[.homeDepot]
        check("sample data: Clearance count is the store's own items", model.clearanceItems(for: .homeDepot).count, lists.here.count)
        show("sample data: Home Depot", "\(lists.here.count) at the store, \(lists.nearby.count) at nearby stores, from \(state?.siteItems.count ?? 0) clearance-listing items, \(listing.count) markdown-listing items, \(state?.records.count ?? 0) records")
        check("sample data: has a hidden-price item", lists.here.contains(where: \.clearancePriceHidden))
        check("sample data: has a nearby-only item", !lists.nearby.isEmpty && lists.nearby.allSatisfy(\.clearanceElsewhere))
        check("sample data: has a page reading matched to a record", lists.here.contains { $0.matchedRecord != nil && !$0.isThirdPartyRecord })
        check("sample data: no nearby item is in the store's list", !lists.here.contains { item in lists.nearby.contains { $0.id == item.id } })
        check("sample data: sources have their own reading times", state?.siteRead != nil && state?.recordsRead != nil)
        for item in lists.here where item.clearancePriceHidden || item.matchedRecord != nil {
            show("sample row", "\(item.title) | \(ClearanceRow.stageBadge(for: item).title ?? ClearanceRow.stageBadge(for: item).level.label) | \(item.rowSourceLine) | \(item.matchedRecordRowLine(now: now) ?? "-")")
        }
        for item in lists.nearby {
            show("sample nearby row", "\(item.title) | \(ClearanceRow.stageBadge(for: item).title ?? "-") | \(item.stockNote ?? "-")")
        }

        // Every sample product, wherever it shows up.
        var titled: [(String, String?)] = []
        for retailer in Retailer.allCases {
            titled += (model.deals[retailer]?.items ?? []).map { ($0.title, $0.brand) }
            titled += (model.clearance.states[retailer]?.siteItems ?? []).map { ($0.title, $0.brand) }
            titled += (model.clearance.states[retailer]?.records ?? []).map { ($0.title, $0.brand) }
        }
        titled += model.leads.map { ($0.title, $0.brand) }
        titled += model.watchlist.map { ($0.snapshot?.title ?? $0.title, $0.snapshot?.brand) }
        titled += model.history.compactMap(\.snapshot).map { ($0.title, $0.brand) }
        let named = titled.filter { entry in
            let lower = " " + entry.0.lowercased() + " "
            return realBrands.contains { lower.contains(" " + $0.trimmingCharacters(in: .whitespaces) + " ") || lower.contains(" " + $0.trimmingCharacters(in: .whitespaces) + ",") }
        }
        check("sample data: no title names a real brand (\(titled.count) checked)", named.map(\.0).joined(separator: "; "), "")
        check("sample data: every item carries the sample brand", titled.filter { $0.1 != DemoData.brand }.map(\.0).joined(separator: "; "), "")
    }
}

// MARK: - The Deals screen's own rules

extension ClearanceRuleChecks {
    static func dealsRules(model: AppModel) async {
        money()
        recordAndCard()
        rowWording()
        trackedChange(model: model)
        tolerantFiles()
        await refreshPaths()
        accent()
        dealsWording(model: model)
        verifierCases()
    }

    // MARK: Money

    private static func money() {
        let table: [(String, Int?)] = [
            ("8.74", 874), ("$0.01", 1), ("12", 1200), ("1,234.56", 123_456), ("$1,299", 129_900), ("1,234", 123_400),
            ("12,345,678", 1_234_567_800), ("WAS $34.97", 3497), ("1.02", 102),
            // A decimal comma, as a keypad set to a comma region types it.
            ("24,99", 2499), ("5,50", 550), ("5,5", 550), ("0,02", 2), ("1.234,56", 123_456), ("1.234.567", 123_456_700),
            // An amount of nothing is a price that failed to show.
            ("0.00", nil), ("0", nil), ("$0,00", nil), ("", nil), ("abc", nil), (".", nil),
            ("99999999999999999999", nil),
        ]
        for (input, expected) in table {
            check("Money.cents(\"\(input)\")", text(Money.cents(from: input)), text(expected))
        }
        check("Money.cents(nil)", text(Money.cents(from: String?.none)), "nil")
        let numbers: [(Double, Int?)] = [(8.74, 874), (0.01, 1), (0, nil), (0.004, nil), (-1, nil), (.infinity, nil)]
        for (input, expected) in numbers {
            check("Money.cents(\(input))", text(Money.cents(from: input)), text(expected))
        }
        check("a missing price is words, not a dash", Money.string(nil), "No price")
        check("Money.string", Money.string(874), "$8.74")
    }

    // MARK: A nearby card for an item PennyCentral has a record of

    private static func recordAndCard() {
        let site = [
            page("G", price: 5000, note: RetailerClient.nearbyOnlyPrefix + "1 at Lakeside (6.2 mi)", flag: false, notes: nearbyNote),
            page("U", price: 4500, stock: 2, flag: false, notes: [RetailerClient.clearanceUnmarkedNote]),
            page("B", price: 11900, note: RetailerClient.nearbyOnlyPrefix + "3 at Lakeside (6.2 mi)", flag: false, notes: nearbyNote),
        ]
        let records = [
            record("G", price: 874, was: 3497, stock: 2, aisle: "54", possiblePenny: true),
            record("U", price: 600, was: 2400, stock: 3, aisle: "12"),
            record("F", price: 450, was: 1798, stock: 11, aisle: "46"),
        ]
        let lists = ClearanceStore.merge(siteItems: site, listing: [], records: records)
        check("record + nearby card: counted once, at the store", "here \(ids(lists.here)) nearby \(ids(lists.nearby))", "here G,U,F nearby B")
        guard let g = lists.here.first(where: { $0.itemID == "G" }), let u = lists.here.first(where: { $0.itemID == "U" }),
              let f = lists.here.first(where: { $0.itemID == "F" }) else {
            check("record + nearby card: items present", false)
            return
        }
        check("record + nearby card: the entry is the record, with the record's figures",
              "record \(g.isThirdPartyRecord) price \(text(g.priceCents)) was \(text(g.wasCents)) percent \(text(g.percentOff)) stock \(text(g.stock)) aisle \(g.aisle ?? "nil")",
              "record true price 874 was 3497 percent 75 stock 2 aisle 54")
        check("record + nearby card: nothing of the card's price is kept", "\(g.priceCents != 5000) \(g.matchedRecord == nil)", "true true")
        check("record + nearby card: evidence and badge are the record's",
              "\(g.evidence.rawValue) \(ClearanceRow.stageBadge(for: g).title ?? ClearanceRow.stageBadge(for: g).level.label)", "possiblePenny LATE MARKDOWN")
        check("record + nearby card: source line", g.rowSourceLine, "PennyCentral record · updated 2 days ago")
        check("record + nearby card: what the site says about this store", g.cardNoteOnRecord ?? "nil", ClearanceStore.cardShowsNoneHereNote)
        check("record + nearby card: the site's none-here stands against the record's count",
              "\(text(g.inStock)) \(g.siteShowsNoneHere) \(text(g.onHandBySource))", "true true false")
        var inStock = ClearanceFilter()
        inStock.inStockOnly = true
        check("record + nearby card: In stock leaves it out", ids(inStock.apply(to: lists.here, now: now)), "U,F")
        check("record + unmarked card: the record, with the site's word", "\(u.isThirdPartyRecord) \(text(u.priceCents)) \(u.cardNoteOnRecord ?? "nil")",
              "true 600 \(ClearanceStore.cardUnmarkedHereNote)")
        check("record alone: no card note", "\(f.cardNoteOnRecord ?? "nil") \(f.siteShowsNoneHere)", "nil false")
        let again = ClearanceStore.noting(card: site[0], on: g)
        check("record + nearby card: the note is added once", again.notes.count, g.notes.count)
        // A markdown-listing reading of the same item is the store's own page: it still stands
        // over the record, as before.
        let listed = ClearanceStore.merge(siteItems: [site[0]], listing: [page("G", price: 3000, was: 6000, flag: false)], records: [records[0]])
        check("page markdown + record + nearby card: the page stands", "\(listed.here.first?.isThirdPartyRecord ?? true) \(text(listed.here.first?.priceCents)) recorded \(text(listed.here.first?.matchedRecord?.priceCents))",
              "false 3000 recorded 874")
    }

    // MARK: How the shared rows word things

    private static func rowWording() {
        check("list name", DealsMode.penny.label, "Reported pennies")

        // Stock: a record's count is the record's.
        var placed = page("S1", price: 500, stock: 3)
        placed.aisle = "32"
        placed.bay = "004"
        var noted = record("S5", price: 874, stock: nil)
        noted.stockNote = "In stock"
        let stock: [(String, ProductSnapshot, String?)] = [
            ("page, 3 on hand with a place", placed, "3 here · Aisle 32, Bay 004"),
            ("page, none", page("S2", price: 500, stock: 0), "0 on hand"),
            ("page, note", page("S3", price: 500, note: "Limited stock"), "Limited stock"),
            ("page, nothing said", page("S4", price: 500), nil),
            ("record, 2 on hand with a place", record("S6", price: 874, stock: 2, aisle: "54"), "Record lists 2 on hand · Aisle 54, Bay 001"),
            ("record, none", record("S7", price: 874, stock: 0), "Record lists none on hand"),
            ("record, note", noted, "Record says in stock"),
            ("record, nothing said", record("S8", price: 874), nil),
        ]
        for (name, snapshot, expected) in stock {
            check("stock line, \(name)", StockText.text(for: snapshot) ?? "nil", expected ?? "nil")
        }

        // Prices: the bottom price is written in cents, and a record of it is not a price.
        let prices: [(String, ProductSnapshot, String?, Bool)] = [
            ("Home Depot page at 1¢", page("P1", price: 1, was: 398), "1¢", false),
            ("Home Depot page at 2¢ (not its bottom price)", page("P2", price: 2, was: 398), "$0.02", false),
            ("Lowe's page at 2¢", page("P3", price: 2, was: 248, retailer: .lowes), "2¢", false),
            ("Lowe's page at $1.02", page("P4", price: 102, was: 248, retailer: .lowes), "$1.02", false),
            ("record at 1¢", record("P5", price: 1, was: 1297), "1¢", true),
            ("record at $8.74", record("P6", price: 874, was: 3497), "$8.74", false),
            ("page showing a price of nothing", page("P7", price: 0, was: 1297), nil, false),
            ("page showing no price", page("P8", price: nil), nil, false),
        ]
        for (name, snapshot, expected, bottomRecord) in prices {
            check("row price, \(name)", "\(snapshot.rowPriceText ?? "none") recorded-in-words \(snapshot.isBottomPriceRecord)", "\(expected ?? "none") recorded-in-words \(bottomRecord)")
        }

        // The markdown stage knows the retailer: 2¢ is the bottom price at Lowe's only.
        check("stage, Lowe's page at 2¢", "\(page("L1", price: 2, was: 248, retailer: .lowes).markdownStage)", "penny")
        check("stage, Lowe's page at $1.02 from $2.48", "\(page("L2", price: 102, was: 248, retailer: .lowes).markdownStage)", "middle")
        check("stage, Home Depot page at 2¢ from $2.48", "\(page("L3", price: 2, was: 248).markdownStage)", "late")
        check("stage, Home Depot page at 1¢", "\(page("L4", price: 1, was: 248).markdownStage)", "penny")
        func badge(_ snapshot: ProductSnapshot) -> String {
            let badge = ClearanceRow.stageBadge(for: snapshot)
            return badge.title ?? badge.level.label
        }
        var lowesRecord = record("L6", price: 2, was: 248)
        lowesRecord.retailer = .lowes
        check("badge, Lowe's page at 2¢", badge(page("L5", price: 2, was: 248, retailer: .lowes)), "2¢ PRICE")
        check("badge, Lowe's record at 2¢", badge(lowesRecord), "2¢ RECORD")
        check("badge, Home Depot record at 1¢", badge(record("L7", price: 1, was: 248)), "PENNY RECORD")
        check("badge, Home Depot page at 1¢", badge(page("L8", price: 1, was: 248)), "PENNY PRICE")

        // A reported penny says whose report it is and how old.
        func lead(seen: String?, hoursAgo: Double?, reports: Int? = 41) -> PennyLead {
            PennyLead(retailer: .homeDepot, sku: "1000000001", title: "Check lead", pennyCents: 1, reports: reports,
                      states: ["TX", "FL"], stateReports: ["TX": 9, "FL": 7], stateCount: 4, lastSeen: seen,
                      lastSeenDate: hoursAgo.map { now.addingTimeInterval(-$0 * 3600) }, sourceName: PennyListService.sourceName)
        }
        check("report line, dated", LeadRow.reportLine(lead(seen: "Today", hoursAgo: 5), homeState: "TX", now: now),
              "PennyCentral report · last seen \(now.addingTimeInterval(-5 * 3600).agoText) · 41 reports · 9 in TX")
        check("report line, the list's words only", LeadRow.reportLine(lead(seen: "Yesterday", hoursAgo: nil), homeState: nil, now: now),
              "PennyCentral report · last seen yesterday · 41 reports · 4 states")
        check("report line, no date at all", LeadRow.reportLine(lead(seen: nil, hoursAgo: nil, reports: nil), homeState: nil, now: now),
              "PennyCentral report · date not given · 4 states")
        check("report line, a date ahead of the clock falls back to the list's words",
              LeadRow.reportLine(lead(seen: "Today", hoursAgo: -30), homeState: nil, now: now), "PennyCentral report · last seen today · 41 reports · 4 states")
        show("report line as the list writes it", LeadRow.reportLine(lead(seen: "Today", hoursAgo: 5), homeState: "TX", now: now))
        check("clearance row, reported penny", ClearanceRow.reportText(lead(seen: "Yesterday", hoursAgo: nil), now: now),
              "Reported penny · PennyCentral report · last seen yesterday · 41 reports · 4 states")

        // What the store's own page showed, with when it was read.
        let read = page("C1", price: 4498, minutesAgo: 120)
        check("store line, a price", LeadRow.storeLine(read, now: now), "Your store's page: $44.98, read \(read.fetchedAt.agoText)")
        check("store line, the bottom price in cents", LeadRow.storeLine(page("C2", price: 1, minutesAgo: 120), now: now), "Your store's page: 1¢, read \(read.fetchedAt.agoText)")
        check("store line, no price", LeadRow.storeLine(page("C3", price: nil, minutesAgo: 120), now: now), "Your store's page shows no price, read \(read.fetchedAt.agoText)")
        check("store line, online price only", LeadRow.storeLine(page("C4", price: 24900, notes: hidden, minutesAgo: 120), now: now),
              "Your store's page: clearance price not shown online, read \(read.fetchedAt.agoText)")
        check("store line, a record is named as one", LeadRow.storeLine(record("C5", price: 1, was: 1297), now: now),
              "PennyCentral record for your store: recorded 1¢, updated 2 days ago")
        show("store line as the row writes it", LeadRow.storeLine(read, now: now))

        // Weeks are weeks elapsed since the tag date, never an ordinal.
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: now).addingTimeInterval(12 * 3600)
        let weeks: [(Int, String?)] = [
            (0, "Under a week on clearance"), (6, "Under a week on clearance"), (7, "1 week on clearance"), (13, "1 week on clearance"),
            (14, "2 weeks on clearance"), (48, "6 weeks on clearance"), (49, "7 weeks on clearance"), (63, "9 weeks on clearance"),
            (69, "9 weeks on clearance"), (91, "13 weeks on clearance"), (-1, nil), (-10, nil),
        ]
        for (days, expected) in weeks {
            let tagDate = calendar.date(byAdding: .day, value: -days, to: today)
            check("tag dated \(days) days ago", WatchRow.clearanceAgeText(tagDate, now: today) ?? "nil", expected ?? "nil")
        }
        check("no tag date", WatchRow.clearanceAgeText(nil, now: today) ?? "nil", "nil")
    }

    // MARK: What a tracked item's change is measured from

    private static func trackedChange(model: AppModel) {
        func days(_ count: Double) -> Date { now.addingTimeInterval(-count * 86_400) }
        func seen(_ source: PriceObservation.Source, _ price: Int?, daysAgo: Double, store: String? = "4102",
                  inferred: Bool = false, onlineOnly: Bool = false) -> PriceObservation {
            var observation = PriceObservation(date: days(daysAgo), source: source, priceCents: price, storeNumber: store)
            observation.isInferred = inferred
            observation.isOnlineOnly = onlineOnly
            return observation
        }
        func tracked(saved: Int?, snapshot: ProductSnapshot?) -> WatchedItem {
            WatchedItem(retailer: .homeDepot, code: "1000000001", title: "Change check", addedPriceCents: saved, snapshot: snapshot)
        }
        func log(_ observations: [PriceObservation]) -> TrackLog {
            TrackLog(id: "homeDepot|1000000001", observations: observations)
        }
        func current(_ price: Int?, store: String = "4102", notes: [String] = []) -> ProductSnapshot {
            var snapshot = page("1000000001", price: price, stock: 1, notes: notes)
            snapshot.storeNumber = store
            return snapshot
        }
        /// What the row would say, and what the rule this replaced (the saved price against
        /// the current one, whatever either was) would have said.
        func line(_ item: WatchedItem, _ log: TrackLog) -> String {
            let old: String = {
                guard let then = item.addedPriceCents, let now = item.snapshot?.priceCents, then != now else { return "none" }
                return "\(now - then)"
            }()
            let new: String
            if let prices = item.comparedPrices(in: log) {
                new = prices.start == prices.now ? "no change" : "\(prices.now - prices.start)"
            } else {
                new = "nothing to compare"
            }
            return "\(new) (was \(old))"
        }

        // Tracked from a tag whose 1¢ was worked out from its layout, then the page was read.
        var item = tracked(saved: 1, snapshot: current(1798))
        check("tracked from an inferred 1¢ tag, page then shows $17.98",
              line(item, log([seen(.tag, 1, daysAgo: 3, inferred: true), seen(.site, 1798, daysAgo: 2)])), "no change (was 1797)")
        // Tracked from a tag that prints 1¢.
        check("tracked from a tag that prints 1¢, page then shows $17.98",
              line(item, log([seen(.tag, 1, daysAgo: 3), seen(.site, 1798, daysAgo: 2)])), "no change (was 1797)")
        // Tracked from a tag at a clearance price, page shows another price: two sources.
        item = tracked(saved: 2998, snapshot: current(5997))
        check("tracked from a $29.98 tag, page shows $59.97",
              line(item, log([seen(.tag, 2998, daysAgo: 3), seen(.site, 5997, daysAgo: 2)])), "no change (was 2999)")
        check("and the page then drops to $44.98",
              line(tracked(saved: 2998, snapshot: current(4498)), log([seen(.tag, 2998, daysAgo: 3), seen(.site, 5997, daysAgo: 2), seen(.site, 4498, daysAgo: 1)])),
              "-1499 (was 1500)")
        // Two stores: tracked at #4102, re-checked at #4117.
        let twoStores = [seen(.site, 4450, daysAgo: 12), seen(.site, 2225, daysAgo: 2), seen(.site, 8900, daysAgo: 0.1, store: "4117")]
        check("tracked at store #4102 ($44.50, then $22.25), re-checked at #4117 ($89.00)",
              line(tracked(saved: 4450, snapshot: current(8900, store: "4117")), log(twoStores)), "no change (was 4450)")
        check("and store #4117 then drops to $79.00",
              line(tracked(saved: 4450, snapshot: current(7900, store: "4117")), log(twoStores + [seen(.site, 7900, daysAgo: 0.05, store: "4117")])),
              "-1000 (was 3450)")
        check("a reading for another store than the log's latest is not compared",
              line(tracked(saved: 4450, snapshot: current(8900, store: "4117")), log([seen(.site, 4450, daysAgo: 12), seen(.site, 2225, daysAgo: 2)])),
              "nothing to compare (was 4450)")
        // The ordinary case still works.
        check("one store, $44.50 then $22.25",
              line(tracked(saved: 4450, snapshot: current(2225)), log([seen(.site, 4450, daysAgo: 12), seen(.site, 2225, daysAgo: 2)])), "-2225 (was -2225)")
        check("one store, the page reaches 1¢ (a store page may show it)",
              line(tracked(saved: 4450, snapshot: current(1)), log([seen(.site, 4450, daysAgo: 12), seen(.site, 1, daysAgo: 2)])), "-4449 (was -4449)")
        // What is not the item's price is not compared.
        check("online price only",
              line(tracked(saved: 2225, snapshot: current(24900, notes: hidden)), log([seen(.site, 2225, daysAgo: 12), seen(.site, 24900, daysAgo: 2, onlineOnly: true)])),
              "nothing to compare (was 22675)")
        check("a price of nothing",
              line(tracked(saved: 2225, snapshot: current(0)), log([seen(.site, 2225, daysAgo: 12), seen(.site, 0, daysAgo: 2)])), "nothing to compare (was -2225)")
        var recorded = record("1000000001", price: 1, was: 1297)
        check("a record that drops to 1¢ is a record, not a drop",
              line(tracked(saved: 874, snapshot: recorded), log([seen(.record, 874, daysAgo: 12), seen(.record, 1, daysAgo: 2)])), "nothing to compare (was -873)")
        recorded.priceCents = 450
        check("a record against itself",
              line(tracked(saved: 874, snapshot: recorded), log([seen(.record, 874, daysAgo: 12), seen(.record, 450, daysAgo: 2)])), "-424 (was -424)")
        check("a record tracked, then nothing in the log", line(tracked(saved: 874, snapshot: recorded), log([])), "nothing to compare (was -424)")
        check("never checked at the store", line(tracked(saved: 2998, snapshot: nil), log([seen(.tag, 2998, daysAgo: 3)])), "nothing to compare (was none)")

        // The Tracker tab measures the same change (`TrackerEntry.changeCents`).
        guard model.isDemo else { return }
        for watched in model.watchlist {
            let trackLog = model.tracker.log(for: watched.id)
            let mine = watched.changeCents(in: trackLog)
            let theirs = TrackerEntry(watched: watched, log: trackLog).changeCents
            check("sample item \(watched.title.prefix(24)): Deals and Tracker agree on the change", text(mine), text(theirs))
            show("sample item \(watched.title.prefix(24))", "saved with \(text(watched.addedPriceCents)), change \(text(mine)), \(WatchRow.clearanceAgeText(trackLog.tagDate, now: now) ?? "no tag date")")
        }

        // A tracked item opens the report of its own retailer only.
        if let lead = model.leads.first {
            let lowes = WatchedItem(retailer: .lowes, code: lead.sku, title: "Lowe's item with a Home Depot lead's number")
            let home = WatchedItem(retailer: .homeDepot, code: lead.sku, title: "Home Depot item")
            check("a Lowe's item whose number equals a Home Depot report's SKU opens nothing", DealsScreen.detailItem(for: lowes, in: model) == nil)
            check("the Home Depot item with that SKU opens the report", DealsScreen.detailItem(for: home, in: model)?.lead?.id ?? "nil", lead.id)
        }
    }

    // MARK: One unreadable value never costs the saved file

    private static func tolerantFiles() {
        let directory = URL.applicationSupportDirectory
        func write(_ text: String, as name: String) -> URL {
            let url = directory.appending(path: name)
            try? FileManager.default.removeItem(at: ClearanceStore.unreadableURL(for: url))
            try? Data(text.utf8).write(to: url)
            return url
        }

        // A filter value this build does not know, as a newer build could save it.
        let unknownFilter = oldFormat
            .replacingOccurrences(of: "\"depth\":\"late\"", with: "\"depth\":\"deeperStill\"")
            .replacingOccurrences(of: "\"priceCap\":2500", with: "\"priceCap\":777")
            .replacingOccurrences(of: "\"freshness\":\"any\"", with: "\"freshness\":7")
        check("unknown filter value: the file was changed for the check", unknownFilter != oldFormat)
        var url = write(unknownFilter, as: "check-clearance-unknown-filter.json")
        var store = ClearanceStore(fileName: "check-clearance-unknown-filter.json")
        var state = store.states[.homeDepot]
        check("unknown filter value: what was read for the store still loads",
              "\(state?.siteItems.count ?? -1) site, \(state?.records.count ?? -1) of \(text(state?.recordsTotal)) records, Lowe's store \(store.states[.lowes]?.storeNumber ?? "nil")",
              "1 site, 1 of 86 records, Lowe's store 2205")
        var filter = store.filter(for: .homeDepot)
        check("unknown filter value: that filter falls back, the others load",
              "\(filter.depth.rawValue) \(filter.priceCap.rawValue) \(filter.freshness.rawValue) \(filter.sort.rawValue) \(filter.inStockOnly) \(filter.search)",
              "any 0 any aisle true ladder")
        check("unknown filter value: the file is left where it is",
              "\(FileManager.default.fileExists(atPath: url.path)) \(FileManager.default.fileExists(atPath: ClearanceStore.unreadableURL(for: url).path)) writes \(store.writeCount)",
              "true false writes 0")

        // One item that cannot be read, one field that cannot be read, and one retailer's state
        // that is not a state at all.
        let damaged = """
        {"states":{"homeDepot":{"siteItems":[{"retailer":"homeDepot","title":"Good item","itemID":"1","priceCents":500,"clearanceFlag":true,"notes":[],"fetchedAt":818917449.37},{"retailer":"someNewRetailer","title":"From a retailer this build does not know","itemID":"2","priceCents":500,"clearanceFlag":true,"notes":[],"fetchedAt":818917449.37},{"retailer":"homeDepot","title":"Price is text, no notes, no flag, no date","itemID":"3","priceCents":"about five dollars","matchedRecord":{"oops":true}},"not an item"],"records":"not a list","recordsTotal":"many","notes":["A note.",7],"updated":818919609.37,"storeNumber":"4102","siteRead":818919609.37},"lowes":5},"filters":{"homeDepot":{"sort":"aisle"},"lowes":"none"}}
        """
        url = write(damaged, as: "check-clearance-damaged.json")
        store = ClearanceStore(fileName: "check-clearance-damaged.json")
        state = store.states[.homeDepot]
        check("damaged values: the readable items load", ids(state?.siteItems ?? []), "1,3")
        let third = state?.siteItems.last
        check("damaged values: an unreadable field is that field alone",
              "price \(text(third?.priceCents)) notes \(third?.notes.count ?? -1) flag \(third?.clearanceFlag ?? true) record \(third?.matchedRecord == nil ? "none" : "set") dated \(third.map { $0.fetchedAt < now.addingTimeInterval(-86_400 * 365) } ?? false)",
              "price nil notes 0 flag false record none dated true")
        check("damaged values: the rest of the state",
              "records \(state?.records.count ?? -1) total \(text(state?.recordsTotal)) notes \(state?.notes.count ?? -1) store \(state?.storeNumber ?? "nil") site read \(state?.siteRead != nil) records read \(state?.recordsRead != nil)",
              "records 0 total nil notes 1 store 4102 site read true records read false")
        check("damaged values: the other retailer's bad state is left out alone", "\(store.states[.lowes] == nil) \(store.states.count)", "true 1")
        filter = store.filter(for: .homeDepot)
        check("damaged values: filters with fields missing load", "\(filter.sort.rawValue) \(filter.depth.rawValue) \(store.filters[.lowes] == nil)", "aisle any true")
        // The file held a retailer's state and filters that did not load. The next save
        // writes only what did, so the file as it was is kept too.
        check("damaged values: the file stays in use, and a copy of it as it was is kept",
              "\(FileManager.default.fileExists(atPath: url.path)) \((try? Data(contentsOf: ClearanceStore.unreadableURL(for: url))) == Data(damaged.utf8))", "true true")

        // A file that is not a saved file at all is kept, under a name that says so.
        let garbage = "not a saved file {{{ \u{0}\u{1}"
        url = write(garbage, as: "check-clearance-garbage.json")
        store = ClearanceStore(fileName: "check-clearance-garbage.json")
        let aside = ClearanceStore.unreadableURL(for: url)
        check("unreadable file: nothing loaded", "\(store.states.count) \(store.filters.count)", "0 0")
        check("unreadable file: kept as", aside.lastPathComponent, "check-clearance-garbage.json.unreadable")
        check("unreadable file: moved aside whole",
              "\(FileManager.default.fileExists(atPath: url.path)) \((try? Data(contentsOf: aside)) == Data(garbage.utf8))", "false true")
        var changed = ClearanceFilter()
        changed.search = "ladder"
        store.setFilter(changed, for: .homeDepot)
        store.saveNow()
        check("unreadable file: still there after the next save",
              "saved \(store.writeCount) new file \(FileManager.default.fileExists(atPath: url.path)) kept \((try? Data(contentsOf: aside)) == Data(garbage.utf8))",
              "saved 1 new file true kept true")
        check("unreadable file: what was saved loads", ClearanceStore(fileName: "check-clearance-garbage.json").filter(for: .homeDepot).search, "ladder")

        // What this build writes loads back the same, every field included.
        var full = ClearanceStore.combine(page("RT2", price: 2225, was: 4450, stock: 3, note: "Limited stock", flag: true, notes: ["A note."]),
                                          record("RT2", price: 874, was: 3497, stock: 2, aisle: "54", possiblePenny: true))
        full.storeName = "Riverton"
        full.storeState = "TX"
        full.brand = "Brand"
        full.sku = "1000000001"
        full.model = "M-1"
        full.upc = "012345678905"
        full.url = URL(string: "https://www.homedepot.com/p/1")
        full.imageURL = URL(string: "https://example.com/1.jpg")
        full.query = "012345678905"
        full.category = "Garden"
        full.fetchedAt = Date(timeIntervalSinceReferenceDate: 818_917_449)
        let snapshotBack = (try? JSONEncoder().encode(full)).flatMap { try? JSONDecoder().decode(ProductSnapshot.self, from: $0) }
        check("round trip: a snapshot with every field set", snapshotBack == full)
        var recordFull = record("RT3", price: 874, was: 3497, stock: 2, aisle: "54", possiblePenny: true)
        recordFull.fetchedAt = Date(timeIntervalSinceReferenceDate: 818_917_449)
        recordFull.checkedAt = Date(timeIntervalSinceReferenceDate: 818_748_249)
        let recordBack = (try? JSONEncoder().encode(recordFull)).flatMap { try? JSONDecoder().decode(ProductSnapshot.self, from: $0) }
        check("round trip: a record with its source and age", recordBack == recordFull)
        var everyFilter = ClearanceFilter()
        everyFilter.depth = .nearPenny
        everyFilter.priceCap = .twentyFive
        everyFilter.freshness = .threeDays
        everyFilter.source = .records
        everyFilter.sort = .inStockFirst
        everyFilter.inStockOnly = true
        everyFilter.possiblePennyOnly = true
        everyFilter.category = "Garden"
        everyFilter.search = "ladder"
        check("round trip: every clearance filter", (try? JSONEncoder().encode(everyFilter)).flatMap { try? JSONDecoder().decode(ClearanceFilter.self, from: $0) } == everyFilter)
        var leadFilter = LeadFilter()
        leadFilter.window = .quarter
        leadFilter.sort = .inStockFirst
        leadFilter.area = .chosen
        leadFilter.state = "TX"
        leadFilter.city = "Keller"
        leadFilter.search = "roller"
        check("round trip: every penny-list filter", (try? JSONEncoder().encode(leadFilter)).flatMap { try? JSONDecoder().decode(LeadFilter.self, from: $0) } == leadFilter)
        let oldLeadFilter = #"{"window":"365d","sort":"newest","area":"myState","search":"roller"}"#
        let loaded = try? JSONDecoder().decode(LeadFilter.self, from: Data(oldLeadFilter.utf8))
        check("penny-list filter with a period this build does not know",
              "\(loaded?.window.rawValue ?? "nil") \(loaded?.sort.rawValue ?? "nil") \(loaded?.area.rawValue ?? "nil") \(loaded?.search ?? "nil")", "30d newest myState roller")
    }

    // MARK: Every path of a reading, with stand-in sources

    private static func refreshPaths() async {
        let store = ClearanceStore(fileName: "check-clearance-refresh.json", startEmpty: true)
        guard store.usesRecords else {
            show("refresh", "skipped: PennyCentral records are turned off on this simulator")
            return
        }
        let home = Store(retailer: .homeDepot, number: "4102", name: "Check", street: "", city: "", state: "TX",
                         postalCode: "", latitude: 0, longitude: 0)
        var other = home
        other.number = "4117"
        var unmatched = home
        unmatched.number = nil
        func result(_ items: [ProductSnapshot], total: Int? = nil, note: String? = nil, hasData: Bool = true) -> ClearanceFinderService.Result {
            ClearanceFinderService.Result(items: items, total: total, categories: [], storeHasData: hasData, note: note, storeName: "Check")
        }
        var calls: [String] = []
        func describe() -> String {
            let state = store.states[.homeDepot]
            return "site \(ids(state?.siteItems ?? [])) records \(ids(state?.records ?? [])) total \(text(state?.recordsTotal)) failed tries \(text(state?.failedTries)) "
                + "site error \(store.siteError(for: .homeDepot, storeNumber: state?.storeNumber) != nil) records error \(store.recordsError(storeNumber: state?.storeNumber) != nil) loading \(store.loading.count)"
        }

        // 1. Every source answers.
        await store.refresh(
            store: home,
            readSite: { calls.append("site"); return [page("A", price: 500, was: 1000, stock: 1)] },
            readRecords: { listing in
                calls.append(listing == .inStock ? "on hand" : "possible pennies")
                return listing == .inStock
                    ? result([record("R1", price: 874, was: 3497, stock: 2)], total: 40, note: "A note.")
                    : result([record("R1", price: 874, was: 3497, stock: 2, possiblePenny: true), record("P1", price: 450, was: 1798, stock: 0, possiblePenny: true)])
            },
            pause: .zero
        )
        check("refresh, every source answers: what was asked, in order", calls.joined(separator: ", "), "site, on hand, possible pennies")
        check("refresh, every source answers", describe(), "site A records R1,P1 total 40 failed tries nil site error false records error false loading 0")
        let firstState = store.states[.homeDepot]
        check("refresh, every source answers: each source dated, note kept, file written",
              "\(firstState?.siteRead != nil) \(firstState?.recordsRead != nil) \(firstState?.notes ?? []) writes \(store.writeCount)", "true true [\"A note.\"] writes 1")
        let siteRead = firstState?.siteRead, recordsRead = firstState?.recordsRead
        try? await Task.sleep(for: .milliseconds(20))

        // 2. The possible-penny view meets a human check.
        await store.refresh(
            store: home,
            readSite: { [page("A", price: 500, was: 1000, stock: 1), page("A2", price: 700, was: 1000, stock: 1)] },
            readRecords: { listing in
                if listing != .inStock { throw ScrapeError.blocked("PennyCentral") }
                return result([record("R1", price: 874, was: 3497, stock: 2), record("R2", price: 600, was: 2400, stock: 1)], total: 41)
            },
            pause: .zero
        )
        check("refresh, second view blocked: said, and the possible penny from before stays",
              describe(), "site A,A2 records R1,R2,P1 total 41 failed tries 1 site error false records error true loading 0")
        show("refresh, second view blocked: message", store.recordsError(storeNumber: "4102") ?? "nil")
        check("refresh, second view blocked: the message says which view and passes on the site's own words",
              (store.recordsError(storeNumber: "4102") ?? "").hasPrefix("PennyCentral's on-hand records were read. Its possible-penny view could not be read, so the possible pennies not among them are from the reading before. PennyCentral is asking for a human check"))
        check("refresh, second view blocked: it is a failure of that view alone", store.recordsErrorIsPartial(storeNumber: "4102"))
        check("refresh, second view blocked: the on-hand records were read, so their time moves",
              (store.states[.homeDepot]?.recordsRead ?? .distantPast) > (recordsRead ?? .distantFuture))
        let secondRecordsRead = store.states[.homeDepot]?.recordsRead, secondSiteRead = store.states[.homeDepot]?.siteRead
        try? await Task.sleep(for: .milliseconds(20))

        // 3. The retailer's listing fails; the records answer.
        await store.refresh(
            store: home,
            readSite: { throw ScrapeError.timedOut("loading the Home Depot listing page") },
            readRecords: { listing in listing == .inStock ? result([record("R1", price: 874, was: 3497, stock: 2)], total: 41) : result([]) },
            pause: .zero
        )
        check("refresh, site fails: its items and its time stay", describe(), "site A,A2 records R1 total 41 failed tries 2 site error true records error false loading 0")
        check("refresh, site fails: site still dated by its last good reading", store.states[.homeDepot]?.siteRead == secondSiteRead && secondSiteRead != siteRead)

        // 4. The first Finder view fails: records and their time stay.
        let thirdRecordsRead = store.states[.homeDepot]?.recordsRead
        await store.refresh(
            store: home,
            readSite: { [page("A", price: 500, was: 1000, stock: 1)] },
            readRecords: { _ in throw ScrapeError.blocked("PennyCentral") },
            pause: .zero
        )
        check("refresh, records fail: their items and their time stay", describe(), "site A records R1 total 41 failed tries 3 site error false records error true loading 0")
        check("refresh, records fail: records still dated by their last good reading",
              store.states[.homeDepot]?.recordsRead == thirdRecordsRead && thirdRecordsRead != secondRecordsRead)
        check("refresh, records fail: not worded as one view alone", store.recordsErrorIsPartial(storeNumber: "4102"), false)

        // 4b. The possible-penny view fails with no possible penny held from before: the
        // message does not claim any are from an earlier reading.
        await store.refresh(
            store: home,
            readSite: { [page("A", price: 500, was: 1000, stock: 1)] },
            readRecords: { listing in
                if listing != .inStock { throw ScrapeError.timedOut("loading PennyCentral") }
                return result([record("R1", price: 874, was: 3497, stock: 2)], total: 41)
            },
            pause: .zero
        )
        check("refresh, second view fails with nothing kept: says possible pennies may be missing",
              (store.recordsError(storeNumber: "4102") ?? "").hasPrefix("PennyCentral's on-hand records were read. Its possible-penny view could not be read, so possible pennies may be missing. Timed out"))
        check("refresh, second view fails with nothing kept", describe(), "site A records R1 total 41 failed tries 4 site error false records error true loading 0")

        // 5. The store has no records: the second view is not asked for.
        calls = []
        await store.refresh(
            store: home,
            readSite: { calls.append("site"); return [page("A", price: 500, was: 1000, stock: 1)] },
            readRecords: { listing in
                calls.append(listing == .inStock ? "on hand" : "possible pennies")
                return result([], total: 0, note: "PennyCentral has no data for this store.", hasData: false)
            },
            pause: .zero
        )
        check("refresh, store with no records: the second view is not asked", calls.joined(separator: ", "), "site, on hand")
        check("refresh, store with no records", describe(), "site A records  total 0 failed tries nil site error false records error false loading 0")

        // 6. A reading that is cancelled changes nothing.
        let before = store.states[.homeDepot], writes = store.writeCount
        await store.refresh(store: home, readSite: { throw CancellationError() }, readRecords: { _ in result([]) }, pause: .zero)
        check("refresh, cancelled: nothing changed",
              "\(store.states[.homeDepot]?.updated == before?.updated) \(ids(store.states[.homeDepot]?.siteItems ?? [])) writes \(store.writeCount - writes) loading \(store.loading.count)",
              "true A writes 0 loading 0")

        // 7. Another store: nothing of the first store is carried over.
        await store.refresh(
            store: other,
            readSite: { throw ScrapeError.timedOut("loading the Home Depot listing page") },
            readRecords: { listing in listing == .inStock ? result([record("O1", price: 300, was: 900, stock: 1)], total: 1) : result([]) },
            pause: .zero
        )
        check("refresh, another store: starts empty", "store \(store.states[.homeDepot]?.storeNumber ?? "nil") " + describe(),
              "store 4117 site  records O1 total 1 failed tries 1 site error true records error false loading 0")
        check("refresh, another store: the failure is not shown for the first store", store.siteError(for: .homeDepot, storeNumber: "4102") ?? "nil", "nil")

        // 8. A store whose number is not matched is not read.
        calls = []
        await store.refresh(store: unmatched, readSite: { calls.append("site"); return [] }, readRecords: { _ in calls.append("records"); return result([]) }, pause: .zero)
        check("refresh, store number not matched: nothing asked", calls.count, 0)
    }

    // MARK: The app's accent

    private static func accent() {
        func components(_ color: UIColor, _ style: UIUserInterfaceStyle) -> (Double, Double, Double) {
            var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            color.resolvedColor(with: UITraitCollection(userInterfaceStyle: style)).getRed(&r, green: &g, blue: &b, alpha: &a)
            return (Double(r), Double(g), Double(b))
        }
        func hex(_ c: (Double, Double, Double)) -> String {
            String(format: "#%02X%02X%02X", Int((c.0 * 255).rounded()), Int((c.1 * 255).rounded()), Int((c.2 * 255).rounded()))
        }
        func luminance(_ c: (Double, Double, Double)) -> Double {
            func linear(_ v: Double) -> Double { v <= 0.04045 ? v / 12.92 : pow((v + 0.055) / 1.055, 2.4) }
            return 0.2126 * linear(c.0) + 0.7152 * linear(c.1) + 0.0722 * linear(c.2)
        }
        func contrast(_ a: (Double, Double, Double), _ b: (Double, Double, Double)) -> Double {
            let la = luminance(a), lb = luminance(b)
            return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
        }
        let accent = UIColor(Color.appAccent)
        let home = UIColor(Retailer.homeDepot.tint), lowes = UIColor(Retailer.lowes.tint)
        for (name, style) in [("light", UIUserInterfaceStyle.light), ("dark", .dark)] {
            let color = components(accent, style)
            check("accent, \(name): the same for both retailers", "\(hex(components(home, style))) \(hex(components(lowes, style)))", "\(hex(color)) \(hex(color))")
            // The surfaces the accent is set on: the plain background, the grouped background
            // behind a list, and the raised surface of a list row.
            let surfaces: [(String, UIColor)] = [
                ("background", .systemBackground), ("grouped background", .systemGroupedBackground),
                ("list row", .secondarySystemGroupedBackground),
            ]
            for (surface, background) in surfaces {
                let ratio = contrast(color, components(background, style))
                check("accent, \(name), on the \(surface) (\(hex(components(background, style)))): at least 4.5 to 1", ratio >= 4.5)
                show("accent, \(name), on the \(surface)", "\(hex(color)) \(String(format: "%.2f", ratio)) to 1")
            }
            let white = contrast((1, 1, 1), color)
            check("accent, \(name): white text on a button filled with it, at least 3 to 1", white >= 3)
            show("accent, \(name): white text on a filled button", "\(String(format: "%.2f", white)) to 1")
        }
        // Neither retailer's brand color, and not the green that means "in stock": at least
        // 30 degrees of hue from each, in both appearances.
        func hue(_ c: (Double, Double, Double)) -> Double {
            var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
            UIColor(red: c.0, green: c.1, blue: c.2, alpha: 1).getHue(&h, saturation: &s, brightness: &b, alpha: &a)
            return Double(h) * 360
        }
        let others: [(String, (Double, Double, Double))] = [
            ("Home Depot orange", (0.96, 0.41, 0.05)), ("Lowe's blue", (0.0, 0.33, 0.62)), ("the in-stock green", components(.systemGreen, .light)),
        ]
        for style in [UIUserInterfaceStyle.light, .dark] {
            let mine = hue(components(accent, style))
            for (name, other) in others {
                let apart = min(abs(mine - hue(other)), 360 - abs(mine - hue(other)))
                check("accent (\(style == .dark ? "dark" : "light"), hue \(Int(mine.rounded()))) is at least 30 degrees from \(name) (hue \(Int(hue(other).rounded())))", apart >= 30)
            }
        }
    }

    // MARK: The Deals screen's footnotes and footers

    private static func dealsWording(model: AppModel) {
        let exact = "CentSeeker is not affiliated with, endorsed by or sponsored by The Home Depot, Lowe's or PennyCentral."
        check("the not-affiliated sentence", DealsScreen.notAffiliated, exact)
        let notes: [(String, String)] = [
            ("Home Depot, Reported pennies", DealsScreen.footnote(retailer: .homeDepot, mode: .penny)),
            ("Home Depot, Clearance", DealsScreen.footnote(retailer: .homeDepot, mode: .clearance)),
            ("Lowe's, Clearance", DealsScreen.footnote(retailer: .lowes, mode: .clearance)),
            ("Reported pennies footer", DealsScreen.leadsFooter(shown: 41, total: 300, updated: now.addingTimeInterval(-3600))),
            ("Reported pennies footer, one", DealsScreen.leadsFooter(shown: 1, total: nil, updated: now.addingTimeInterval(-3600))),
            ("record + nearby card note", ClearanceStore.cardShowsNoneHereNote),
            ("record + unmarked card note", ClearanceStore.cardUnmarkedHereNote),
        ]
        /// Advice the app must never give, in any wording these notes could carry.
        let banned = ["!", "—", "quietly", "never ask", "don't ask", "do not ask", "say nothing", "hide", "cover any", "cover the", "thumb", "before staff", "before the store",
                      "argue", "insist", "demand", "watching", "since saved", "penny finds", "penny leads", "colour", "week 1"]
        for (name, note) in notes {
            show(name, note)
            let lower = note.lowercased()
            check("\(name): nothing it must not say", banned.filter { lower.contains($0) }.joined(separator: ", "), "")
            check("\(name): no emoji", !note.unicodeScalars.contains { $0.properties.isEmojiPresentation })
        }
        for (name, note) in notes.prefix(3) {
            check("\(name): ends with the not-affiliated sentence", note.hasSuffix(" " + exact))
        }
        let lowes = notes[2].1
        check("Lowe's: the bottom price is exactly 2¢ and is called the bottom price", lowes.contains("exactly 2¢, the bottom price"))
        // The one "penn" left is PennyCentral in the not-affiliated sentence.
        check("Lowe's: no penny wording", lowes.lowercased().components(separatedBy: "penn").count - 1, 1)
        check("Lowe's: no markdown window", !lowes.contains("week") && !lowes.contains("7 to 13"))
        check("Lowe's: a store may decline", lowes.contains("That is the store's call."))
        check("Home Depot pennies: a store may decline", notes[0].1.contains("A store may decline to sell an item at 1¢. That is the store's call."))
        check("Home Depot pennies: what the store does is attributed", notes[0].1.hasPrefix("PennyCentral's guide describes") && notes[0].1.contains("Shoppers report"))
    }
}

// MARK: - A second pass over the same rules, with the cases the first left out

extension ClearanceRuleChecks {
    static func verifierCases() {
        // Money: punctuation after an amount, and two amounts run together.
        let money: [(String, Int?)] = [
            ("$24.99,", 2499), ("24.99, each", 2499), ("$1,299.", 129_900), ("5,", 500), (",99", 99), ("$.01", 1),
            ("1 234,56", 123_456), ("$1.299,00", 129_900),
            // Two prices in one string were never one price.
            ("$24.97 - $34.97", nil), ("$3.98 / $4.50", nil), ("1.2.3", nil),
            ("24.99,5", 2500), ("0,0", nil), ("0.004", nil), ("0.005", 1), ("00012.50", 1250),
        ]
        for (input, expected) in money {
            check("Money.cents(\"\(input)\")", text(Money.cents(from: input)), text(expected))
        }
        check("Money.cents(.nan)", text(Money.cents(from: Double.nan)), "nil")
        check("Money.cents(999_999_999.99)", text(Money.cents(from: 999_999_999.99)), "99999999999")
        check("Money.cents(1e9)", text(Money.cents(from: 1e9)), "nil")

        // Saved files of another shape.
        let directory = URL.applicationSupportDirectory
        func load(_ text: String, as name: String) -> (store: ClearanceStore, url: URL, aside: URL) {
            let url = directory.appending(path: name)
            try? FileManager.default.removeItem(at: ClearanceStore.unreadableURL(for: url))
            try? Data(text.utf8).write(to: url)
            return (ClearanceStore(fileName: name), url, ClearanceStore.unreadableURL(for: url))
        }
        func kept(_ aside: URL, _ text: String) -> Bool { (try? Data(contentsOf: aside)) == Data(text.utf8) }
        // A newer build's layout: readable JSON, nothing in it this build knows.
        let newer = #"{"version":2,"stores":{"homeDepot":{"items":[{"title":"Kept"}]}}}"#
        var loaded = load(newer, as: "check-clearance-newer.json")
        check("file of another layout: nothing loaded, a copy kept", "\(loaded.store.states.count) \(loaded.store.filters.count) \(kept(loaded.aside, newer))", "0 0 true")
        var changed = ClearanceFilter()
        changed.search = "ladder"
        loaded.store.setFilter(changed, for: .homeDepot)
        loaded.store.saveNow()
        check("file of another layout: the copy outlives the next save", "\(kept(loaded.aside, newer)) \((try? Data(contentsOf: loaded.url)) != Data(newer.utf8))", "true true")
        // Parts of the wrong kind.
        let wrongKinds = #"{"states":["homeDepot"],"filters":7}"#
        loaded = load(wrongKinds, as: "check-clearance-wrong-kinds.json")
        check("states and filters of the wrong kind: nothing loaded, a copy kept", "\(loaded.store.states.count) \(kept(loaded.aside, wrongKinds))", "0 true")
        // A retailer this build does not know, beside one it does.
        let otherRetailer = #"{"states":{"homeDepot":{"storeNumber":"4102","siteItems":[]},"menards":{"storeNumber":"3001","siteItems":[]}},"filters":{}}"#
        loaded = load(otherRetailer, as: "check-clearance-other-retailer.json")
        check("a retailer this build does not know: the known one loads, a copy kept",
              "\(loaded.store.states[.homeDepot]?.storeNumber ?? "nil") \(loaded.store.states.count) \(kept(loaded.aside, otherRetailer))", "4102 1 true")
        // Files that lose nothing are not copied.
        for (name, text) in [("empty object", "{}"), ("empty parts", #"{"states":{},"filters":{}}"#),
                             ("one whole state", #"{"states":{"lowes":{"storeNumber":"2205"}},"filters":{"lowes":{"sort":"aisle"}}}"#)] {
            loaded = load(text, as: "check-clearance-whole.json")
            check("\(name): loads, no copy made", "\(FileManager.default.fileExists(atPath: loaded.aside.path)) writes \(loaded.store.writeCount)", "false writes 0")
        }
        // An empty file is not a saved file.
        loaded = load("", as: "check-clearance-empty.json")
        check("empty file: moved aside", "\(FileManager.default.fileExists(atPath: loaded.url.path)) \(FileManager.default.fileExists(atPath: loaded.aside.path))", "false true")

        // A snapshot with almost nothing in it, as a hand-edited file could hold.
        let bare = try? JSONDecoder().decode(ProductSnapshot.self, from: Data(#"{"retailer":"lowes"}"#.utf8))
        check("snapshot with only a retailer", "\(bare?.title ?? "nil") \(text(bare?.priceCents)) \(bare?.notes.count ?? -1) \(bare?.clearanceFlag ?? true) \(bare.map { $0.fetchedAt.timeIntervalSinceReferenceDate == 0 } ?? false)",
              "Item nil 0 false true")
        check("snapshot with only a retailer: its row gives no price and an age that is not fresh",
              "\(bare?.rowPriceText ?? "none") | \(bare.map { StockText.text(for: $0) ?? "nothing on stock" } ?? "nil")", "none | nothing on stock")
        show("snapshot with only a retailer: source line", bare?.rowSourceLine ?? "nil")
        check("snapshot with no retailer does not decode", (try? JSONDecoder().decode(ProductSnapshot.self, from: Data(#"{"title":"No retailer"}"#.utf8))) == nil)

        // Row prices at the edges.
        var lowesRecord = record("V1", price: 1, was: 248)
        lowesRecord.retailer = .lowes
        var lowesRecordTwo = lowesRecord
        lowesRecordTwo.priceCents = 2
        var lowesRecordThree = lowesRecord
        lowesRecordThree.priceCents = 3
        let rows: [(String, ProductSnapshot, String)] = [
            ("a negative price", page("V2", price: -5, was: 398), "none false"),
            ("Lowe's page at 1¢", page("V3", price: 1, was: 248, retailer: .lowes), "1¢ false"),
            ("Lowe's page at 3¢", page("V4", price: 3, was: 248, retailer: .lowes), "$0.03 false"),
            // Lowe's bottom price is exactly 2¢: a 1¢ record there is not a record of it.
            ("Lowe's record at 1¢", lowesRecord, "1¢ false"),
            ("Lowe's record at 2¢", lowesRecordTwo, "2¢ true"),
            ("Lowe's record at 3¢", lowesRecordThree, "$0.03 false"),
            ("Home Depot record at 2¢", record("V5", price: 2, was: 248), "$0.02 false"),
        ]
        for (name, snapshot, expected) in rows {
            check("row price, \(name)", "\(snapshot.rowPriceText ?? "none") \(snapshot.isBottomPriceRecord)", expected)
        }
        func badge(_ snapshot: ProductSnapshot) -> String {
            let badge = ClearanceRow.stageBadge(for: snapshot)
            return badge.title ?? badge.level.label
        }
        // 1¢ at Lowe's is not its bottom price (exactly 2¢): the badge is the markdown's depth.
        check("badge, Lowe's page at 1¢", badge(page("V7", price: 1, was: 248, retailer: .lowes)), "LATE MARKDOWN")
        check("badge, Lowe's record at 1¢", badge(lowesRecord), "LATE MARKDOWN")
        check("badge, Lowe's page at 2¢", badge(page("V9", price: 2, was: 248, retailer: .lowes)), "2¢ PRICE")
        check("badge, a negative price is no price", badge(page("V8", price: -5, was: 398)), "NO PRICE SHOWN")
        check("store line, a price of nothing", LeadRow.storeLine(page("V9", price: 0, minutesAgo: 120), now: now).hasPrefix("Your store's page shows no price, read "))
        var agelessRecord = record("V10", price: 1, was: 1297, daysAgo: nil)
        agelessRecord.checkedText = nil
        check("store line, a record with no age says so", LeadRow.storeLine(agelessRecord, now: now), "PennyCentral record for your store: recorded 1¢, age not given")

        // Stock: a record's note is never the green "here", whatever it says.
        var nearbyRecord = record("V11", price: 874)
        nearbyRecord.stockNote = "Limited stock"
        nearbyRecord.aisle = "12"
        show("stock line, record with a note and an aisle", StockText.text(for: nearbyRecord) ?? "nil")
        check("stock line, a record never reads as stock here", ["V11"].allSatisfy { _ in !(StockText.text(for: nearbyRecord) ?? "").contains(" here") })

        // A reported penny's age, however old.
        func lead(daysAgo: Double) -> PennyLead {
            PennyLead(retailer: .homeDepot, sku: "1000000009", title: "Age check", pennyCents: 1, reports: 1, states: ["TX"],
                      stateReports: ["TX": 1], stateCount: 1, lastSeen: "Today", lastSeenDate: now.addingTimeInterval(-daysAgo * 86_400),
                      sourceName: PennyListService.sourceName)
        }
        for days in [0.0, 0.0005, 1.2, 8, 40, 400] {
            show("report line, seen \(days) days ago", LeadRow.reportLine(lead(daysAgo: days), homeState: "CA", now: now))
        }
        check("report line, one report, another state", LeadRow.reportLine(lead(daysAgo: 3), homeState: "CA", now: now).hasSuffix("· 1 report · TX"))

        // The tracked change, at the edges.
        func seen(_ source: PriceObservation.Source, _ price: Int?, daysAgo: Double, store: String? = "2205") -> PriceObservation {
            PriceObservation(date: now.addingTimeInterval(-daysAgo * 86_400), source: source, priceCents: price, storeNumber: store)
        }
        func change(_ snapshot: ProductSnapshot?, _ observations: [PriceObservation], retailer: Retailer = .lowes) -> String {
            let item = WatchedItem(retailer: retailer, code: "5990001", title: "Edge", addedPriceCents: 1, snapshot: snapshot)
            guard let prices = item.comparedPrices(in: TrackLog(id: item.id, observations: observations)) else { return "nothing to compare" }
            return "\(prices.start) to \(prices.now)"
        }
        var lowesPage = page("5990001", price: 2, was: 248, retailer: .lowes)
        lowesPage.storeNumber = "2205"
        check("Lowe's page reaches 2¢: a page may show the bottom price", change(lowesPage, [seen(.site, 248, daysAgo: 9), seen(.site, 2, daysAgo: 1)]), "248 to 2")
        var lowesRecordHere = lowesRecordTwo
        lowesRecordHere.storeNumber = "2205"
        check("Lowe's record at 2¢ is not compared", change(lowesRecordHere, [seen(.record, 248, daysAgo: 9), seen(.record, 2, daysAgo: 1)]), "nothing to compare")
        check("one reading only: nothing moved", change(lowesPage, [seen(.site, 2, daysAgo: 1)]), "2 to 2")
        lowesPage.priceCents = -2
        check("a negative price is not compared", change(lowesPage, [seen(.site, 248, daysAgo: 9), seen(.site, -2, daysAgo: 1)]), "nothing to compare")
        lowesPage.priceCents = 199
        check("readings that never named a store are one series", change(lowesPage, [seen(.site, 248, daysAgo: 9, store: nil), seen(.site, 199, daysAgo: 1, store: nil)]), "248 to 199")
        lowesPage.storeNumber = nil
        check("a current reading that names no store is compared with the log's store", change(lowesPage, [seen(.site, 248, daysAgo: 9), seen(.site, 199, daysAgo: 1)]), "248 to 199")
        lowesPage.storeNumber = "02205"
        check("store numbers written 2205 and 02205 are one store", change(lowesPage, [seen(.site, 248, daysAgo: 9), seen(.site, 199, daysAgo: 1)]), "248 to 199")
        check("a reading dated ahead of the clock is still the latest", change(lowesPage, [seen(.site, 248, daysAgo: 9), seen(.site, 199, daysAgo: -2)]), "248 to 199")
        check("register results are never an end of the change", change(lowesPage, [seen(.site, 248, daysAgo: 9), seen(.register, 2, daysAgo: 3), seen(.site, 199, daysAgo: 1)]), "248 to 199")

        // A page price that was the bottom price is written in cents in the "new price" line.
        check("new price line, was 1¢ at Home Depot", WatchRow.unseenText((from: 1, to: 398, date: now), retailer: .homeDepot), "New price · was 1¢")
        check("new price line, was 2¢ at Home Depot", WatchRow.unseenText((from: 2, to: 398, date: now), retailer: .homeDepot), "New price · was $0.02")
        check("new price line, was 2¢ at Lowe's", WatchRow.unseenText((from: 2, to: 248, date: now), retailer: .lowes), "New price · was 2¢")
        check("new price line, spoken", WatchRow.unseenSpoken((from: 4450, to: 2225, date: now), retailer: .homeDepot), "Price dropped from $44.50 since you last looked")

        // Weeks on clearance: the same words for both retailers, and never an ordinal.
        let day = Calendar.current.startOfDay(for: now).addingTimeInterval(12 * 3600)
        for days in [0, 7, 48, 49, 91, 92, 400] {
            let words = WatchRow.clearanceAgeText(Calendar.current.date(byAdding: .day, value: -days, to: day), now: day) ?? "nil"
            check("tag dated \(days) days ago: weeks elapsed, no window, no ordinal",
                  !words.lowercased().hasPrefix("week ") && !words.contains("window") && !words.contains("13 weeks after") && words.hasSuffix("on clearance"))
        }
        check("tag dated 400 days ago", WatchRow.clearanceAgeText(Calendar.current.date(byAdding: .day, value: -400, to: day), now: day) ?? "nil", "57 weeks on clearance")

        savedSnapshots()

        // The message a failed possible-penny view shows carries no banned wording.
        for kept in [true, false] {
            let message = ClearanceStore.possiblePennyViewFailed(keptFromBefore: kept)
            check("possible-penny view message (kept \(kept)): plain", !message.contains("!") && !message.contains("—") && !message.contains("…"))
        }
    }
}

// MARK: - Every reading in a file an earlier build wrote

extension ClearanceRuleChecks {
    /// `ProductSnapshot` is saved inside the app's other files too (tracked items, scans, store
    /// checks of reported pennies, the markdown listing). Its decoder is written by hand now,
    /// so this checks it against files the synthesized one wrote: copy `pennyfinder-state.json`
    /// and `pennyfinder-clearance.json` from an earlier build into Application Support as
    /// `old-state-fixture.json` and `old-clearance-fixture.json`. Every reading found in them
    /// must decode, and must write back every value the file held, unchanged.
    static func savedSnapshots() {
        let directory = URL.applicationSupportDirectory
        for name in ["old-state-fixture.json", "old-clearance-fixture.json"] {
            guard let data = try? Data(contentsOf: directory.appending(path: name)),
                  let root = try? JSONSerialization.jsonObject(with: data) else {
                show("readings in \(name)", "not present")
                continue
            }
            var found: [[String: Any]] = []
            func walk(_ value: Any) {
                if let object = value as? [String: Any] {
                    if object["retailer"] is String, object["title"] is String, object["fetchedAt"] != nil { found.append(object) }
                    object.values.forEach(walk)
                } else if let list = value as? [Any] {
                    list.forEach(walk)
                }
            }
            walk(root)
            var decoded = 0, unchanged = 0, firstLoss = ""
            for object in found {
                guard let raw = try? JSONSerialization.data(withJSONObject: object),
                      let snapshot = try? JSONDecoder().decode(ProductSnapshot.self, from: raw) else { continue }
                decoded += 1
                guard let back = try? JSONEncoder().encode(snapshot),
                      let written = try? JSONSerialization.jsonObject(with: back) as? [String: Any] else { continue }
                let lost = object.keys.sorted().filter { !(written[$0] as AnyObject).isEqual(object[$0]) }
                if lost.isEmpty { unchanged += 1 } else if firstLoss.isEmpty { firstLoss = "\(object["title"] ?? "?"): \(lost.joined(separator: ", "))" }
            }
            check("readings in \(name): all \(found.count) decode and write back what the file held",
                  "\(decoded) decoded, \(unchanged) unchanged\(firstLoss.isEmpty ? "" : ", first loss in " + firstLoss)", "\(found.count) decoded, \(found.count) unchanged")
            if let filter = (root as? [String: Any])?["leadFilter"], let raw = try? JSONSerialization.data(withJSONObject: filter) {
                let loaded = try? JSONDecoder().decode(LeadFilter.self, from: raw)
                let written = loaded.flatMap { try? JSONEncoder().encode($0) }.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
                let held = filter as? [String: Any] ?? [:]
                check("reported-penny filters in \(name): write back what the file held",
                      held.keys.sorted().filter { !((written?[$0]) as AnyObject).isEqual(held[$0]) }.joined(separator: ", "), "")
            }
        }
    }
}
#endif
