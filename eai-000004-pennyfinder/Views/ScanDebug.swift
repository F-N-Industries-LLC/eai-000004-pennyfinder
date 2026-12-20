#if DEBUG
import SwiftUI
import UIKit

/// Launch options for checking the Scan screen from the command line, where the Simulator has
/// no camera and cannot be tapped or scrolled. Each is an environment variable.
///
///   PF_SCAN=barcode|tag           opens the Scan tab in that mode
///   PF_TAG=<file in Documents>    reads that photo at launch, as if it had just been taken
///   PF_TAG_PICK=<n>               with PF_TAG, shows the n-th tag found (0 is the best one)
///   PF_TAG_SECTION=<id>           opens the tag result scrolled to a section: numbers, actions,
///                                 known, stage, details, evidence, warnings, signals, read
///   PF_TAG_EDIT=1|price|was|date|sku  opens the tag result with its Edit sheet up
///   PF_TAG_EDIT_FILL=<field:text,...>  with PF_TAG_EDIT: types that text into the sheet's price,
///                                 was or sku field (price:0 shows the "not a price" message)
///   PF_TAG_FIX=<field:value,...>  corrects the reading as the Edit sheet's Save would, e.g.
///                                 price:4.98,was:38.55,date:2026-02-03,sku:1014876169
///                                 (an empty value clears the field)
///   PF_TAG_LOOKUP=1               opens the tag result with "Look up at my store" already run
///                                 (with PF_DEMO it shows the sample listing, no network)
///   PF_TAG_SAMPLE=<name>          shows a built reading as if it had just been scanned: normal,
///                                 inferred (laid out like a penny tag), printed (prints 1¢),
///                                 lowes2, lowes5, lowesold (Lowe's, dated 100 days ago),
///                                 unplaced (another store's tag: a price and little else),
///                                 dateonly, old (Home Depot, 95 days), fresh (10 days)
///   PF_SCAN_CODE=<code>           with PF_DEMO: looks the code up as the barcode camera would
///                                 (9807 + a sample SKU is a shelf tag's own barcode) and prints
///                                 how many times the shelf-tag warning is shown
///   PF_SCAN_STATE=<state>         empty   no result showing (clears the sample scan and tag)
///                                 notag   the "no tag found" message
///                                 reading the "reading the tag" progress state
///                                 several a result with a choice of tags (uses the tag log)
///                                 denied  camera access refused
///                                 ask     camera access not asked yet
///                                 picker  the photo picker's sheet up over the tag camera;
///                                         prints whether the camera rests under it
///   PF_SCAN_SCROLL=result|<section>  barcode mode, one pane: starts the page scrolled to the
///                                 result (or to a section of it: price, store, location,
///                                 signals, numbers, actions…), which takes the camera off
///                                 screen, and prints whether the scanner is resting
///   PF_SCAN_NOTICE=shelftag|same|different  shows that barcode-mode notice over the result
///   PF_SCAN_PREVIEW=<file in Documents>     stands in for the live camera picture, so the
///                                 capture controls can be seen on a device without a camera
///   PF_SCAN_CHECK=1               runs the checks in `ScanDebug.runChecks` at launch and prints
///                                 one "PF_SCAN_CHECK ok|FAIL ..." line each (see the console)
///   PF_SCAN_LANDSCAPE=1           turns the window to landscape at launch. An iPhone on its
///                                 side is wide enough for the two-pane layout, so both panes
///                                 can be checked without an iPhone Duo or an iPad
enum ScanDebug {
    private static let environment = ProcessInfo.processInfo.environment

    static var mode: ScanMode? { environment["PF_SCAN"].flatMap(ScanMode.init(rawValue:)) }

    /// `PF_SCAN_SCROLL`: the part of the barcode page to start scrolled to.
    static var scrollTarget: String? { environment["PF_SCAN_SCROLL"] }

    /// Writes the `PF_SCAN` mode to the saved setting the first time it is asked, and never
    /// again: the screen is rebuilt often, and the option must not undo a mode the user (or
    /// "Read this tag") picked after launch.
    static func applyModeOnce() { _ = appliedMode }

    private static let appliedMode: Bool = {
        guard let mode else { return false }
        UserDefaults.standard.set(mode.rawValue, forKey: ScanMode.storageKey)
        return true
    }()
    static var tagFile: String? { environment["PF_TAG"] }
    static var tagPick: Int? { environment["PF_TAG_PICK"].flatMap { Int($0) } }
    static var tagSection: String? { environment["PF_TAG_SECTION"] }
    static var tagEdit: String? { environment["PF_TAG_EDIT"] }
    static var opensLookup: Bool { environment["PF_TAG_LOOKUP"] != nil }
    static var tagFix: String? { environment["PF_TAG_FIX"] }

    static var tagEditFill: [(field: String, text: String)] {
        (environment["PF_TAG_EDIT_FILL"] ?? "").split(separator: ",").compactMap { part in
            let pair = part.split(separator: ":", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            return pair.count == 2 ? (pair[0], pair[1]) : nil
        }
    }
    static var state: String? { environment["PF_SCAN_STATE"] }
    static var sampleTagName: String? { environment["PF_TAG_SAMPLE"] }
    static var scanCode: String? { environment["PF_SCAN_CODE"] }

    /// A built reading for `PF_TAG_SAMPLE`. Invented items; nothing is read from anywhere.
    static func sampleTag(_ name: String, model: AppModel, now: Date = .now) -> TagReading? {
        func daysAgo(_ days: Int) -> Date? {
            Calendar.current.date(byAdding: .day, value: -days, to: Calendar.current.startOfDay(for: now))
        }
        let yellow = [0.96, 0.85, 0.08], white = [0.97, 0.97, 0.95]
        func homeDepot(price: Int?, was: Int?, days: Int?, inferred: Bool = false) -> TagReading {
            TagReading(retailer: .homeDepot, capturedAt: now, color: .yellow, colorConfidence: 0.93, paperRGB: yellow,
                       title: "16 IN. GLAZED CERAMIC PLANTER", priceCents: price, wasCents: was, tagDate: days.flatMap(daysAgo),
                       sku: "1009915527", upc: "840011200031", model: "GCP-16B", aisle: "54", bay: "001",
                       saysClearance: true, barcode: "98071009915527",
                       lines: ["16 IN. GLAZED CERAMIC PLANTER", "WAS", "1009-915-527", "GCP-16B", "AISLE BAY", "54 001", "CLEARANCE 8 40011 20003 1"],
                       storeNumber: model.selected[.homeDepot]?.number, hasWasMarker: was != nil, priceIsInferred: inferred, smallPrintWasRead: true)
        }
        func lowes(price: Int?, days: Int?) -> TagReading {
            TagReading(retailer: .lowes, capturedAt: now, color: .yellow, colorConfidence: 0.9, paperRGB: yellow,
                       title: "24-V CORDLESS DRILL KIT", priceCents: price, wasCents: 9900, tagDate: days.flatMap(daysAgo),
                       sku: "1234567", model: "KDD 524B-03", lines: ["24-V CORDLESS DRILL KIT", "Was $99.00", "Item # 1234567", "Model # KDD 524B-03"],
                       storeNumber: model.selected[.lowes]?.number, hasWasMarker: true, smallPrintWasRead: true)
        }
        var reading: TagReading
        switch name {
        case "normal": reading = homeDepot(price: 1600, was: 2998, days: 64)
        case "fresh": reading = homeDepot(price: 2498, was: 2998, days: 10)
        case "old": reading = homeDepot(price: 900, was: 2998, days: 95)
        case "inferred": reading = homeDepot(price: 1, was: 2998, days: 64, inferred: true)
        case "printed": reading = homeDepot(price: 1, was: 2998, days: 97)
        case "lowes2": reading = lowes(price: 2, days: 100)
        case "lowes5": reading = lowes(price: 500, days: 64)
        case "lowesold": reading = lowes(price: 2475, days: 100)
        case "unplaced":
            // Another store's shelf label: the reader found a price and a name, nothing else.
            reading = TagReading(retailer: .homeDepot, capturedAt: now, color: .white, colorConfidence: 0.9, paperRGB: white,
                                 title: "ORGANIC WHOLE MILK 1 GAL", priceCents: 549, lines: ["ORGANIC WHOLE MILK 1 GAL", "$549", "UNIT PRICE 4.3¢ PER FL OZ"],
                                 storeNumber: model.selected[.homeDepot]?.number)
        case "dateonly":
            reading = TagReading(retailer: .homeDepot, capturedAt: now, color: .white, colorConfidence: 0.95, paperRGB: white,
                                 title: "LED SHOP LIGHT 4 FT", priceCents: 3298, tagDate: daysAgo(13), sku: "514261", upc: "085267406123",
                                 lines: ["LED SHOP LIGHT 4 FT", "$3298", "514-261"], smallPrintWasRead: true)
        default: return nil
        }
        reading.kind = TagRules.kind(of: reading)
        return reading
    }
    static var notice: String? { environment["PF_SCAN_NOTICE"] }
    static var landscape: Bool { environment["PF_SCAN_LANDSCAPE"] != nil }
    static var runsChecks: Bool { environment["PF_SCAN_CHECK"] != nil }

    /// Table checks of the Scan screen's own rules: what the edit sheet accepts and what a
    /// correction does to a reading, how ages, item numbers and tag names are worded.
    static func runChecks() {
        var failures = 0
        func check(_ name: String, _ got: String, _ want: String) {
            if got != want { failures += 1 }
            print("PF_SCAN_CHECK \(got == want ? "ok" : "FAIL") \(name): \(got)\(got == want ? "" : " (wanted \(want))")")
        }
        func amount(_ text: String) -> String {
            switch TagEditSheet.amount(text) {
            case .success(let cents?): "\(cents)"
            case .success(nil): "empty"
            case .failure: "invalid"
            }
        }
        for (text, want) in [("", "empty"), ("  ", "empty"), ("34.69", "3469"), ("34,69", "3469"), ("0.01", "1"), (".5", "50"),
                             ("12", "1200"), ("34.6", "3460"), ("0", "invalid"), ("0.00", "invalid"), (".", "invalid"),
                             ("1.234", "invalid"), ("1.2.3", "invalid"), ("$5", "invalid"), ("-5", "invalid"), ("٣٤", "3400")] {
            check("amount \"\(text)\"", amount(text), want)
        }

        // Ages are full weeks since the tag date, never "week 10" (the result's date row).
        func built(_ retailer: Retailer, price: Int?, days: Int?, inferred: Bool = false, was: Int? = 2998) -> TagReading {
            var reading = TagReading(retailer: retailer, capturedAt: Date.now, color: .yellow, colorConfidence: 0.9, priceCents: price, wasCents: was,
                                     tagDate: days.map { Date.now.addingTimeInterval(Double(-$0) * 86_400) }, sku: retailer == .homeDepot ? "1001262029" : "514261",
                                     hasWasMarker: was != nil, priceIsInferred: inferred, smallPrintWasRead: true)
            reading.kind = TagRules.kind(of: reading)
            return reading
        }
        for (days, want) in [(0, "today"), (1, "1 day ago · under a week on clearance"), (6, "6 days ago · under a week on clearance"),
                             (7, "7 days ago · 1 week on clearance"), (48, "48 days ago · 6 weeks on clearance"),
                             (49, "49 days ago · 7 weeks on clearance"), (64, "64 days ago · 9 weeks on clearance")] {
            check("age \(days)", TagRules.assess(built(.homeDepot, price: 1600, days: days), now: .now).age ?? "nil", want)
        }

        check("sku 10", TagPaper.printedSKU("1006605421", retailer: .homeDepot), "1006-605-421")
        check("sku 6", TagPaper.printedSKU("514261", retailer: .homeDepot), "514-261")
        check("sku padded", TagPaper.printedSKU("0000514261", retailer: .homeDepot), "514-261")
        check("sku lowes", TagPaper.printedSKU("514261", retailer: .lowes), "514261")

        let now = Date.now
        // (The small print counts as read: without that no label is called promo. See `TagRules.kind`.)
        var promo = TagReading(retailer: .homeDepot, capturedAt: now, color: .yellow, colorConfidence: 0.9,
                               priceCents: 498, sku: "1014876169", smallPrintWasRead: true)
        promo.kind = TagRules.kind(of: promo)
        check("promo kind", promo.kind.rawValue, "promo")
        // Adding a WAS price makes it clearance; taking it out again must undo that.
        let withWas = TagEditSheet.corrected(promo, priceCents: 498, wasCents: 998, tagDate: nil, sku: promo.sku)
        check("was added", "\(withWas.kind.rawValue) \(withWas.hasWasMarker)", "clearance true")
        let wasRemoved = TagEditSheet.corrected(withWas, priceCents: 498, wasCents: nil, tagDate: nil, sku: promo.sku)
        check("was removed", "\(wasRemoved.kind.rawValue) \(wasRemoved.hasWasMarker)", "promo false")
        // A WAS marker the camera saw with no amount is kept when the amount stays empty.
        var marker = promo
        marker.hasWasMarker = true
        let markerKept = TagEditSheet.corrected(marker, priceCents: 498, wasCents: nil, tagDate: nil, sku: promo.sku)
        check("marker kept", "\(markerKept.kind.rawValue) \(markerKept.hasWasMarker)", "clearance true")
        // An inferred penny stays inferred until the price changes or the user confirms it.
        var penny = TagReading(retailer: .homeDepot, capturedAt: now, color: .yellow, priceCents: 1, wasCents: 42900,
                               tagDate: now, sku: "1001262029", hasWasMarker: true, priceIsInferred: true)
        penny.kind = TagRules.kind(of: penny)
        let untouched = TagEditSheet.corrected(penny, priceCents: 1, wasCents: 42900, tagDate: now, sku: penny.sku)
        check("penny untouched", "\(untouched.kind.rawValue) \(untouched.priceIsInferred)", "penny true")
        let confirmed = TagEditSheet.corrected(penny, priceCents: 1, wasCents: 42900, tagDate: now, sku: penny.sku, confirmedPenny: true)
        check("penny confirmed", "\(confirmed.kind.rawValue) \(confirmed.priceIsInferred)", "penny false")
        let repriced = TagEditSheet.corrected(penny, priceCents: 10700, wasCents: 42900, tagDate: now, sku: penny.sku)
        check("penny repriced", "\(repriced.kind.rawValue) \(repriced.priceIsInferred)", "clearance false")
        check("id kept", "\(repriced.id == penny.id)", "true")

        // The headline is the rules' own. Lowe's bottom price is 2¢ and is not called a penny;
        // 3¢ there is ordinary clearance; a penny only worked out from the layout says so.
        var lowes = TagReading(retailer: .lowes, capturedAt: now, priceCents: 2, wasCents: 1298, sku: "514261", hasWasMarker: true)
        lowes.kind = TagRules.kind(of: lowes)
        check("lowes headline", TagRules.assess(lowes, now: now).headline, "Bottom-price tag (2¢)")
        lowes.priceCents = 3
        lowes.kind = TagRules.kind(of: lowes)
        check("lowes 3¢ headline", "\(lowes.kind.rawValue) | \(TagRules.assess(lowes, now: now).headline)", "clearance | Clearance tag")
        check("hd inferred headline", TagRules.assess(penny, now: now).headline, "Looks like a penny tag")
        check("hd confirmed headline", TagRules.assess(confirmed, now: now).headline, "Penny tag (1¢)")

        // What the result view and the Tags log row show for each kind of bottom-price tag.
        func shown(_ reading: TagReading) -> String {
            let a = TagRules.assess(reading, now: .now)
            let badge = TagRules.kindName(a.kind, for: reading.retailer)
            let row = [a.name, TrackerTagRow.priceText(a), TrackerTagRow.caution(a) ?? "-"].joined(separator: " / ")
            return "badge \(badge) | \(a.headline) | slot \(a.price.text) | \(a.signals) of \(a.signalChecks.count) | stage \(a.stage.rawValue) | row \(row)"
        }
        check("shown: inferred penny", shown(built(.homeDepot, price: 1, days: 64, inferred: true)),
              "badge Clearance tag | Looks like a penny tag | slot Not read | 2 of 3 | stage late | row Looks like a penny tag / Price not read / The tag is laid out like a penny tag, but no price was read from it. Only the register confirms a price.")
        check("shown: inferred penny, recent", shown(built(.homeDepot, price: 1, days: 10, inferred: true)),
              "badge Clearance tag | Looks like a penny tag | slot Not read | 1 of 3 | stage early | row Looks like a penny tag / Price not read / The tag is laid out like a penny tag, but no price was read from it. Only the register confirms a price.")
        check("shown: printed 1¢", shown(built(.homeDepot, price: 1, days: 64)),
              "badge Penny tag | Penny tag (1¢) | slot Tag prints 1¢ | 3 of 3 | stage penny | row Penny tag / Tag prints 1¢ / That is what the tag prints. Only the register confirms it.")
        check("shown: Lowe's 2¢", shown(built(.lowes, price: 2, days: 100)),
              "badge Bottom-price tag | Bottom-price tag (2¢) | slot Tag prints 2¢ | 0 of 0 | stage penny | row Bottom-price tag / Tag prints 2¢ / That is what the tag prints. Only the register confirms it.")
        check("shown: Lowe's $5", shown(built(.lowes, price: 500, days: 100)),
              "badge Clearance tag | Clearance tag | slot $5.00 | 0 of 0 | stage unknown | row Clearance tag / Tag $5.00 / -")
        check("shown: normal", shown(built(.homeDepot, price: 1600, days: 64)),
              "badge Clearance tag | Clearance tag · late markdown | slot $16.00 | 2 of 3 | stage late | row Clearance tag / Tag $16.00 / -")
        // No "$0.01" or "$0.02" and no 100% anywhere a bottom-price tag is described.
        func everyString(_ reading: TagReading) -> [String] {
            let a = TagRules.assess(reading, now: .now)
            return [a.headline, a.name, a.price.text, a.priceCaution, a.age, a.windowNote, a.stageNote, TagResultView.priceCaption(reading, a),
                    TagResultView.guideLine(reading, kind: a.kind), TagResultView.subtitle(reading, kind: a.kind), TrackerTagRow.priceText(a), TrackerTagRow.caution(a),
                    TrackerTagRow.dateLine(reading, assessment: a, now: .now), TagRules.kindName(a.kind, for: reading.retailer),
                    TagCandidateBar.names([reading, reading]).joined(separator: " "),
                    TagEditSheet.priceFooter(priceCents: a.price.cents, wasCents: reading.wasCents, isValid: true, retailer: reading.retailer, looksLikePenny: a.looksLikePenny),
                    TagEditSheet.priceFooter(priceCents: nil, wasCents: nil, isValid: false, retailer: reading.retailer, looksLikePenny: false)]
                .compactMap { $0 } + a.points + a.warnings + a.signalChecks.map(\.title) + TagResultView.readReportLines(a)
                + (a.kind == .unknown ? [TagResultView.readReportHelp(for: reading.retailer)] : [])
        }
        let bottomTags = [built(.homeDepot, price: 1, days: 64, inferred: true), built(.homeDepot, price: 1, days: 64), built(.lowes, price: 2, days: 100),
                          built(.lowes, price: 1, days: 100), built(.homeDepot, price: 1, days: nil, inferred: true, was: nil)]
        // The tag and string named, so a failure says where it is.
        check("no bottom price in dollar style", bottomTags.enumerated().flatMap { i, tag in everyString(tag).enumerated().map { "tag \(i) string \($0): \($1)" } }.first { $0.contains("$0.0") || $0.contains("100%") } ?? "none", "none")
        // Lowe's: no penny wording, no Home Depot window, no week ordinals, on any tag.
        let lowesTags = [nil, 2, 1, 5, 500, 2475, 102].flatMap { price in [nil, 3, 30, 64, 100].map { built(.lowes, price: price, days: $0) } }
            + [built(.lowes, price: 500, days: 64, was: nil), built(.lowes, price: nil, days: nil, was: nil)]
        let lowesStrings = lowesTags.flatMap(everyString)
        check("lowes: no penny wording", lowesStrings.first { $0.localizedCaseInsensitiveContains("penny") } ?? "none", "none")
        check("lowes: no Home Depot window or stages", lowesStrings.first { $0.contains("7 to 13") || $0.contains("7 weeks ago") || $0.contains("Home Depot") || $0.contains("stage") } ?? "none", "none")
        check("lowes: no window note, no stage note, no signal score", "\(lowesTags.map { TagRules.assess($0, now: .now) }.contains { $0.windowNote != nil || $0.stageNote != nil || !$0.signalChecks.isEmpty })", "false")
        check("lowes: dated tag gives elapsed weeks only", TagRules.assess(built(.lowes, price: 2475, days: 100), now: .now).points.first?.split(separator: ",").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? "nil",
              "100 days ago (14 weeks on clearance).")
        // The stage names are the Home Depot guide's too: a Lowe's tag is headed without one.
        check("lowes: no stage in any string", lowesStrings.first { $0.contains("markdown") } ?? "none", "none")
        check("lowes: no stage on a clearance tag", Set(lowesTags.map { TagRules.assess($0, now: .now) }.filter { $0.kind == .clearance }.map(\.stage.rawValue)).sorted().joined(separator: " "), "unknown")
        // Nothing with a price is 100% off: a few cents against a WAS price is said as 99%.
        let cents = [built(.homeDepot, price: 2, days: 64), built(.homeDepot, price: 5, days: nil), built(.lowes, price: 3, days: 100), built(.lowes, price: 9, days: nil)]
        check("never 100% off", "\(cents.flatMap(everyString).first { $0.contains("100%") } ?? "none") | \(cents.map { TagRules.assess($0, now: .now).percentOff ?? -1 })", "none | [99, 99, 99, 99]")
        // A date still ahead says nothing about the stage, the window or the seven-week signal.
        let ahead = TagRules.assess(built(.homeDepot, price: nil, days: -3), now: .now)
        check("date ahead: no stage, window or signal from it", "\(ahead.headline) | \(ahead.stage.rawValue) | \(ahead.age ?? "nil") | window \(ahead.windowNote ?? "nil") | \(ahead.signals) of \(ahead.signalChecks.count)",
              "Clearance tag | unknown | 3 days from now. Check the date. | window nil | 1 of 3")
        // The edit sheet's date footer: no Home Depot layout for a Lowe's tag, and a date alone
        // is not said to make a tag clearance.
        check("date footer", [Retailer.homeDepot, .lowes].flatMap { retailer in [false, true].map { TagEditSheet.dateFooter(retailer: retailer, startsAtToday: $0) } }
            .map { "\($0.contains("SKU") ? "sku" : "plain")\($0.contains("counts as clearance") ? " claims" : "")" }.joined(separator: ", "), "sku, sku, plain, plain")
        check("just read: not worded as an instruction", TagResultView.priceCaption(built(.homeDepot, price: 1600, days: 64), TagRules.assess(built(.homeDepot, price: 1600, days: 64), now: .now)),
              "As printed. Read just now. The register can ring up lower.")
        let hdTags = [nil, 1, 900, 1600, 2498].flatMap { price in [nil, 0, 3, 30, 48, 49, 64, 90, 91, 95, 400].flatMap { days in [false, true].map { built(.homeDepot, price: price, days: days, inferred: $0 && price == 1) } } }
        let allStrings = (hdTags + lowesTags).flatMap(everyString)
        check("no ordinal weeks", allStrings.first { $0.firstMatch(of: #/[Ww]eek \d/#) != nil || $0.contains("weeks 7") } ?? "none", "none")
        check("nothing about staff", (allStrings + [ScanScreen.shelfTagNoticeMessage]).first { line in ["associate", "staff", "employee"].contains { line.localizedCaseInsensitiveContains($0) } } ?? "none", "none")
        check("US spelling, plain punctuation", (allStrings + [ScanScreen.shelfTagNoticeMessage, TagRules.readerScope, TagRules.lowesReadNote]).first { $0.localizedCaseInsensitiveContains("colour") || $0.contains("recognis") || $0.contains("!") || $0.contains("—") } ?? "none", "none")
        // Home Depot's window, by day: before, inside (days 49 to 90) and past (from day 91).
        func window(_ days: Int) -> String {
            let note = TagRules.assess(built(.homeDepot, price: 1600, days: days), now: .now).windowNote ?? "nil"
            return note.hasPrefix("Inside") ? "inside" : note.hasPrefix("The 7 to 13 weeks after the tag date run") ? "before" : note.contains("ended") ? "past" : note
        }
        check("window by day 0,48,49,90,91,400", [0, 48, 49, 90, 91, 400].map(window).joined(separator: " "), "before before inside inside past past")

        // A tag the reader could not place says what was read and what was not.
        let stray = TagReading(retailer: .homeDepot, capturedAt: now, color: .white, colorConfidence: 0.9, title: "ORGANIC WHOLE MILK 1 GAL", priceCents: 549)
        let strayAssessment = TagRules.assess(stray, now: now)
        check("unplaced: headline", strayAssessment.headline, "Tag not fully read")
        check("unplaced: not called the store's tag", TagResultView.subtitle(stray, kind: strayAssessment.kind), "Read as a Home Depot tag · White paper")
        check("unplaced: what was read", TagResultView.readReportLines(strayAssessment).joined(separator: " "),
              "Read: item name, price. Not read, or not on the tag: WAS price, date, SKU, UPC, aisle and bay.")
        check("unplaced: nothing read", TagResultView.readReportLines(TagRules.assess(TagReading(retailer: .lowes, capturedAt: now), now: now)).joined(separator: " "),
              "Read: nothing the reader could use. Not read, or not on the tag: item name, price, WAS price, date, item number, UPC.")
        check("unplaced: says what the reader is built for", "\(TagResultView.readReportHelp(for: .homeDepot).hasPrefix(TagRules.readerScope)) \(TagResultView.readReportHelp(for: .lowes).hasPrefix(TagRules.lowesReadNote)) \(TagScanProblem.noTagFound.message?.hasSuffix(TagRules.readerScope) ?? false)", "true true true")

        // The edit sheet and a tag that is only laid out like a penny tag: the price field
        // starts empty, and saving another correction keeps the mark.
        func kept(_ reading: TagReading) -> String { "\(reading.priceCents.map(String.init) ?? "nil") inferred \(reading.priceIsInferred) | \(TagRules.assess(reading, now: now).headline)" }
        check("edit inferred: sku fixed, price left empty", kept(TagEditSheet.saved(penny, typedPrice: nil, wasCents: 42900, tagDate: now, sku: "1001262030", confirmedPenny: false)),
              "1 inferred true | Looks like a penny tag")
        check("edit inferred: switch on", kept(TagEditSheet.saved(penny, typedPrice: nil, wasCents: 42900, tagDate: now, sku: penny.sku, confirmedPenny: true)),
              "1 inferred false | Penny tag (1¢)")
        check("edit inferred: 0.01 typed", kept(TagEditSheet.saved(penny, typedPrice: 1, wasCents: 42900, tagDate: now, sku: penny.sku, confirmedPenny: false)),
              "1 inferred false | Penny tag (1¢)")
        check("edit inferred: a dollar price typed", kept(TagEditSheet.saved(penny, typedPrice: 10700, wasCents: 42900, tagDate: now, sku: penny.sku, confirmedPenny: false)),
              "10700 inferred false | Clearance tag · late markdown")
        check("edit read price: cleared", kept(TagEditSheet.saved(confirmed, typedPrice: nil, wasCents: 42900, tagDate: now, sku: penny.sku, confirmedPenny: false)),
              "nil inferred false | Clearance tag · early markdown")

        // The camera rests under the photo picker's sheet.
        check("camera rests: picker up", "\(ScanScreen.tagCameraRests(isLive: true, pickingPhoto: true, reading: false))", "true")
        check("camera rests: live, nothing up", "\(ScanScreen.tagCameraRests(isLive: true, pickingPhoto: false, reading: false))", "false")
        check("camera rests: tab hidden", "\(ScanScreen.tagCameraRests(isLive: false, pickingPhoto: false, reading: false))", "true")

        // Tags that share a SKU are told apart by price, then by place.
        var a = promo, b = promo, c = promo, d = withWas
        a.id = UUID(); b.id = UUID(); c.id = UUID(); d.id = UUID()
        b.priceCents = 1703; c.priceCents = nil; d.sku = "1001262029"
        check("names", TagCandidateBar.names([a, b, c, d]).joined(separator: " | "),
              "1014-876-169 · $4.98 | 1014-876-169 · $17.03 | 1014-876-169 · tag 3 | 1001-262-029")
        print("PF_SCAN_CHECK done, \(failures) failed")
    }

    static func requestLandscape() {
        for scene in UIApplication.shared.connectedScenes {
            (scene as? UIWindowScene)?.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight))
        }
    }

    static let preview: UIImage? = environment["PF_SCAN_PREVIEW"].flatMap { name in
        UIImage(contentsOfFile: URL.documentsDirectory.appending(path: name).path)
    }

    static var accessOverride: ScanCamera.Access? {
        switch state {
        case "denied": .denied
        case "ask": .undetermined
        default: preview == nil ? nil : .ready
        }
    }
}
#endif
