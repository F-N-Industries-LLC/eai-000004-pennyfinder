#if DEBUG
import CoreGraphics
import Foundation
import ImageIO

/// Self-test commands for the shelf-tag reader (see `SelfTest`).
///
///   tag:<file name in Documents>[:hd|lowes]   reads every tag in a photo and logs each reading
///                                             with its assessment
///   tagtext:<file name in Documents>[:<width>] logs the raw text lines and barcodes of a photo,
///                                             optionally read at another pixel width
///   tagrules                                  runs the pure-rule checks and logs pass/fail
///
/// `tagflow` and `tagfile`, which check what the app does with a reading once it has one, are
/// in SelfTestTagFlow.swift.
extension SelfTest {
    /// Returns true when `parts` was one of this file's commands.
    static func runTag(_ parts: [String], model: AppModel) async throws -> Bool {
        switch parts.first {
        case "tag" where parts.count >= 2:
            let chain = retailer(parts.count >= 3 ? parts[2] : "hd")
            guard let (image, orientation) = loadPhoto(parts[1]) else { return true }
            let now = Date.now
            let started = Date.now
            let details = await TagAnalyzer.analyzeInDetail(image, orientation: orientation, retailer: chain, now: now)
            let seconds = Date.now.timeIntervalSince(started)
            log("tag.summary", ["file": parts[1], "pixels": "\(image.width)x\(image.height)", "tags": "\(details.count)",
                                "seconds": String(format: "%.2f", seconds)])
            for detail in details {
                log("tag.reading", TagReport(detail, now: now))
            }
            return true
        case "tagtext" where parts.count >= 2:
            // The raw text lines and barcodes of a photo, before any rules.
            // tagtext:<file>[:<pixel width to read it at>]
            guard let (photo, orientation) = loadPhoto(parts[1]) else { return true }
            var image = photo
            if parts.count >= 3, let width = Double(parts[2]), let resized = TagAnalyzer.resized(image, orientation: orientation, width: width) {
                image = resized
            }
            let seen = TagAnalyzer.recognize(image, barcodes: true)
            log("tagtext", ["file": parts[1], "pixels": "\(image.width)x\(image.height)", "lines": "\(seen.lines.count)", "barcodes": seen.barcodes.map(\.payload).joined(separator: ","),
                            "problems": seen.problems.joined(separator: " | "),
                            "text": seen.lines.map { line in
                                String(format: "%@ [%.1f x%.3f y%.3f w%.3f h%.3f]", line.text, line.confidence, line.box.minX, line.box.minY, line.box.width, line.box.height)
                            }.joined(separator: " ¦ "),
                            "revision": "\(seen.revision)"])
            return true
        case "tagrules":
            var results = TagRuleChecks.run()
            // The tag rules and the page rules must name the same bottom price. (Checked here
            // because the page rules run on the main actor and the table above does not.)
            for retailer in Retailer.allCases {
                results.append(TagRuleChecks.Result(
                    name: "bottom price agrees with PennyAnalyzer: \(retailer.shortName)",
                    got: "\(TagRules.pennyRangeCents(for: retailer))", expected: "\(PennyAnalyzer.pennyRangeCents(for: retailer))"
                ))
            }
            let failures = results.filter { !$0.passed }
            log("tagrules", ["passed": "\(results.count - failures.count)", "failed": "\(failures.count)", "total": "\(results.count)"])
            for failure in failures {
                log("tagrules.failure", ["check": failure.name, "got": failure.got, "expected": failure.expected])
            }
            return true
        default:
            return await runTagFlow(parts, model: model)
        }
    }
}

extension SelfTest {
    /// Loads a photo from the app's Documents folder with the orientation stored in it.
    private static func loadPhoto(_ name: String) -> (CGImage, CGImagePropertyOrientation)? {
        let url = URL.documentsDirectory.appending(path: name)
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else {
            log("tag.error", ["file": name, "error": "cannot load image"])
            return nil
        }
        let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any]
        let orientation = (properties?[kCGImagePropertyOrientation] as? UInt32).flatMap(CGImagePropertyOrientation.init(rawValue:)) ?? .up
        return (image, orientation)
    }
}

/// One tag as the self-test logs it: the reading, how it was measured, and what the rules say.
nonisolated struct TagReport: Encodable {
    var summary: String
    var reading: TagReading
    var reads: [String]
    var inkBesideCent: Double?
    var headline: String
    /// What the result shows where a price would go: "$16.00", "Tag prints 1¢" or "Not read".
    var priceShown: String
    var stage: String
    var percentOff: Int?
    var daysSinceTagDate: Int?
    var signals: Int
    var points: [String]
    var warnings: [String]

    init(_ detail: TagAnalyzer.Detail, now: Date) {
        let reading = detail.reading
        let assessment = TagRules.assess(reading, now: now)
        func money(_ cents: Int?) -> String {
            cents.map { String(format: "$%d.%02d", $0 / 100, $0 % 100) } ?? "-"
        }
        let date = reading.tagDate.map { $0.formatted(.iso8601.year().month().day()) } ?? "-"
        summary = "\(reading.kind.rawValue) | \(reading.color.rawValue) \(String(format: "%.2f", reading.colorConfidence))"
            + " | \(money(reading.priceCents))\(reading.priceIsInferred ? " (inferred)" : "") was \(money(reading.wasCents))"
            + " | date \(date) | sku \(reading.sku ?? "-") | upc \(reading.upc ?? "-") | clearance word \(reading.saysClearance)"
            + " | model \(reading.model ?? "-") | aisle \(reading.aisle ?? "-") bay \(reading.bay ?? "-") | \(reading.title ?? "-")"
        self.reading = reading
        reads = detail.reads
        inkBesideCent = detail.inkBesideCent
        headline = assessment.headline
        priceShown = assessment.price.text
        stage = assessment.stage.rawValue
        percentOff = assessment.percentOff
        daysSinceTagDate = assessment.daysSinceTagDate
        signals = assessment.signals
        points = assessment.points
        warnings = assessment.warnings
    }
}

/// A table of inputs and expected outputs for the pure tag rules. Runs anywhere `TagRules`
/// compiles, so the same checks run in the app's self-test and on a Mac.
nonisolated enum TagRuleChecks {
    struct Result: Sendable {
        var name: String
        var got: String
        var expected: String
        var passed: Bool { got == expected }
    }

    /// Noon on 13 December 2026, so the dates printed on the sample tags are in range.
    static var now: Date {
        DateComponents(calendar: Calendar(identifier: .gregorian), year: 2026, month: 12, day: 13, hour: 12).date ?? Date(timeIntervalSince1970: 1_797_163_200)
    }

    private static func line(_ text: String, _ x: Double, _ y: Double, _ w: Double, _ h: Double, _ confidence: Float = 1) -> TagTextLine {
        TagTextLine(text: text, box: CGRect(x: x, y: y, width: w, height: h), confidence: confidence)
    }

    private static func day(_ date: Date?) -> String {
        guard let date else { return "nil" }
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// "02/03/26", as the assessments print a tag date.
    static func shortDay(_ date: Date) -> String {
        let parts = Calendar(identifier: .gregorian).dateComponents([.year, .month, .day], from: date)
        return String(format: "%02d/%02d/%02d", parts.month ?? 0, parts.day ?? 0, (parts.year ?? 0) % 100)
    }

    private static func describe(_ reading: TagReading?) -> String {
        guard let reading else { return "none" }
        return [reading.kind.rawValue, reading.priceCents.map(String.init) ?? "nil", reading.wasCents.map(String.init) ?? "nil",
                day(reading.tagDate), reading.sku ?? "nil", reading.upc ?? "nil", reading.saysClearance ? "CLEARANCE" : "-",
                reading.model ?? "nil", reading.aisle ?? "nil", reading.bay ?? "nil", reading.title ?? "nil"].joined(separator: "|")
    }

    // What the text reader returned for real tags (text, x, y, width, height, confidence).
    private static let newStyle = [
        line("85.8' X 4.9\" SEAM TAPE ROLL", 0.21, 0.82, 0.67, 0.089), line("$3469", 0.20, 0.46, 0.47, 0.287),
        line("WAS", 0.80, 0.59, 0.07, 0.036), line("$3855", 0.74, 0.46, 0.16, 0.107),
        line("02 / 03 / 26", 0.69, 0.43, 0.16, 0.031), line("1006-605-421", 0.62, 0.38, 0.25, 0.050),
        line("EBVWP12", 0.23, 0.37, 0.10, 0.034), line("AISLE BAY", 0.24, 0.35, 0.13, 0.028),
        line("10 019", 0.25, 0.30, 0.14, 0.047), line("CLEARANCE 8 50032 38912 9", 0.48, 0.26, 0.39, 0.064),
    ]
    private static let newStyleBarcode = [(payload: "98071006605421", box: CGRect(x: 0.48, y: 0.29, width: 0.39, height: 0.108))]

    private static let oldStyle = [
        line("16IN BLUE LAKE PLANTER", 0.11, 0.37, 0.58, 0.048), line("$1800", 0.12, 0.17, 0.43, 0.145),
        line("WAS", 0.71, 0.24, 0.07, 0.021), line("$3497", 0.65, 0.16, 0.15, 0.063),
        line("09 / 05 / 25", 0.60, 0.14, 0.15, 0.020), line("1000-637-292", 0.53, 0.11, 0.26, 0.032),
        line("HDR-021", 0.13, 0.11, 0.11, 0.019), line("AISLE", 0.14, 0.09, 0.07, 0.017), line("BAY", 0.23, 0.09, 0.05, 0.016),
        line("54 001", 0.15, 0.06, 0.15, 0.027), line("6 84143 02109 4", 0.56, 0.03, 0.21, 0.030),
    ]
    private static let oldStyleBarcode = [(payload: "98071000637292", box: CGRect(x: 0.40, y: 0.06, width: 0.39, height: 0.070))]

    private static let promo = [
        line("D 70 M", 0.74, 0.91, 0.25, 0.099, 0.3), line("EVERYDAY CLEAN LINT ROLLER", 0.10, 0.77, 0.70, 0.047),
        line("$498", 0.26, 0.54, 0.43, 0.199), line("1014-876-169", 0.53, 0.52, 0.26, 0.029),
        line("836RS-7", 0.12, 0.49, 0.11, 0.018), line("AISLE", 0.13, 0.47, 0.09, 0.018), line("BAY", 0.21, 0.48, 0.07, 0.015),
        line("836", 0.95, 0.49, 0.05, 0.017), line("AIS", 0.95, 0.47, 0.05, 0.017),
        line("0 21200 97962 0", 0.57, 0.44, 0.22, 0.022), line("LEVIT", 0.10, 0.14, 0.25, 0.029),
        line("hanical Time Switch", 0.0, 0.06, 0.40, 0.032), line("canique 24 heures", 0.0, 0.04, 0.39, 0.038),
    ]
    private static let promoBarcode = [(payload: "98071014876169", box: CGRect(x: 0.39, y: 0.46, width: 0.40, height: 0.063))]

    /// The drain-gun penny tag: no dollar price, "ea" under the ¢ drawing, no barcode detected.
    private static let pennyTag = [
        line("RIDGID K45 AUTO-FEED DRAIN", 0.12, 0.82, 0.68, 0.062), line("GUN", 0.12, 0.75, 0.11, 0.060),
        line("ea", 0.23, 0.44, 0.06, 0.047), line("WAS", 0.75, 0.56, 0.07, 0.040), line("$42900", 0.68, 0.40, 0.19, 0.129),
        line("07 / 18 / 25", 0.64, 0.34, 0.18, 0.050), line("0000-728-081", 0.58, 0.30, 0.27, 0.049),
        line("35473", 0.12, 0.23, 0.08, 0.039), line("AISLE BAY", 0.12, 0.19, 0.16, 0.033), line("T2 EC2", 0.13, 0.13, 0.16, 0.053),
        line("0 95691 21888 9", 0.59, 0.12, 0.25, 0.040),
    ]

    /// Four penny tags in one wide photo (1920x1081), as first read: one SKU garbled, one WAS
    /// price garbled, two dates unread.
    private static let fourTags = [
        line("1E", 0.0, 0.33, 0.09, 0.142), line("RANTY", 0.0, 0.20, 0.17, 0.090),
        line("PINK SOLAR FLAMINGO", 0.28, 0.76, 0.16, 0.049), line("GARDEN STAKE", 0.28, 0.74, 0.11, 0.048),
        line("ea", 0.31, 0.66, 0.02, 0.021), line("SPK1OC", 0.27, 0.60, 0.03, 0.013), line("AISLE", 0.27, 0.59, 0.02, 0.012),
        line("BAY", 0.30, 0.58, 0.02, 0.013), line("63 022", 0.27, 0.56, 0.05, 0.022), line("WAS", 0.46, 0.69, 0.02, 0.013),
        line("$2497", 0.44, 0.64, 0.05, 0.039), line("02/ 02 / 26", 0.43, 0.63, 0.05, 0.008), line("1002-693-066", 0.40, 0.61, 0.08, 0.015),
        line("CLEARANCE 8 10083 33605 3", 0.36, 0.56, 0.13, 0.018),
        line("ML 2\" SS 3/8\" SHKLKEY PDLCK", 0.28, 0.43, 0.23, 0.030), line("2PK", 0.28, 0.41, 0.03, 0.023),
        line("ea", 0.31, 0.30, 0.02, 0.021), line("WAS", 0.47, 0.38, 0.02, 0.021), line("268", 0.46, 0.35, 0.03, 0.026),
        line("7834", 0.48, 0.28, 0.03, 0.036, 0.3), line("1001-262-029", 0.42, 0.24, 0.09, 0.037), line("SSSTHC", 0.27, 0.21, 0.04, 0.021),
        line("AISLE", 0.27, 0.20, 0.03, 0.016), line("BAY", 0.31, 0.20, 0.02, 0.018), line("12 011", 0.27, 0.17, 0.06, 0.029),
        line("CLEARANCE 0 71649 26438 2", 0.37, 0.17, 0.14, 0.025),
        line("ANVIL 2PK 8.5ỊỊSTEP STOOL", 0.54, 0.78, 0.18, 0.069), line("ea", 0.57, 0.71, 0.02, 0.018), line("0103", 0.54, 0.65, 0.02, 0.013),
        line("BAY", 0.57, 0.63, 0.02, 0.013), line("14 017", 0.54, 0.61, 0.05, 0.027), line("WAS", 0.71, 0.72, 0.02, 0.015),
        line("$1188", 0.70, 0.68, 0.04, 0.034), line("100 171-405", 0.66, 0.64, 0.08, 0.039), line("194767 10103 9", 0.67, 0.59, 0.07, 0.021),
        line("50X60 HEATED THROW", 0.56, 0.44, 0.16, 0.023), line("BLANKET", 0.56, 0.41, 0.06, 0.026), line("WAS", 0.75, 0.35, 0.03, 0.018),
        line("$→988", 0.74, 0.29, 0.06, 0.054, 0.3), line("05 / 19/26", 0.73, 0.27, 0.06, 0.024), line("1014-166-111", 0.71, 0.25, 0.09, 0.025),
        line("HHTWBT-", 0.56, 0.22, 0.04, 0.015), line("AISLE", 0.57, 0.20, 0.03, 0.015), line("BAY", 0.60, 0.21, 0.02, 0.015),
        line("BW 013", 0.57, 0.18, 0.06, 0.023), line("CLEARANCE", 0.67, 0.18, 0.06, 0.020), line("7 35541 12625 3ł", 0.73, 0.19, 0.09, 0.024),
    ]
    private static let fourTagBarcodes = [
        (payload: "98071014166111", box: CGRect(x: 0.66, y: 0.20, width: 0.15, height: 0.058)),
        (payload: "98071001262029", box: CGRect(x: 0.37, y: 0.19, width: 0.14, height: 0.052)),
        (payload: "98071007171405", box: CGRect(x: 0.62, y: 0.61, width: 0.13, height: 0.043)),
        (payload: "98071002693066", box: CGRect(x: 0.36, y: 0.57, width: 0.13, height: 0.038)),
    ]

    static func run() -> [Result] {
        var results: [Result] = []
        func check(_ name: String, _ got: String, _ expected: String) {
            results.append(Result(name: name, got: got, expected: expected))
        }
        func find(_ lines: [TagTextLine], _ barcodes: [(payload: String, box: CGRect)], aspect: CGFloat, retailer: Retailer = .homeDepot) -> [TagReading] {
            TagRules.find(lines: lines, barcodes: barcodes, retailer: retailer, now: now, aspect: aspect).map(\.reading)
        }

        // Prices: fused superscript cents, written decimals, and things that must not be guessed.
        let prices: [(String, String)] = [
            ("$3469", "cents(3469)"), ("$42900", "cents(42900)"), ("$498", "cents(498)"), ("$1800", "cents(1800)"),
            ("$ 34.69", "cents(3469)"), ("$1,299.00", "cents(129900)"), ("$001", "cents(1)"), ("$498ea", "cents(498)"),
            ("$→988", "garbled"), ("$16°0", "garbled"), ("$83⅔", "garbled"), ("$18", "garbled"), ("$", "garbled"),
            ("3298", "none"), ("WAS", "none"), ("WAS $3855", "cents(3855)"), ("S4368", "cents(4368)"), ("SKU", "none"), ("S12", "none"),
            // Nothing is priced at zero: a read of all zeros is a misread, not a price.
            ("$000", "garbled"), ("$0000", "garbled"), ("$0000000", "garbled"), ("S000", "garbled"), ("$0.00", "garbled"),
            ("$00.00", "garbled"), ("WAS $000", "garbled"), ("$000ea", "garbled"), ("$002", "cents(2)"), ("$0.01", "cents(1)"),
        ]
        for (text, expected) in prices {
            check("price \(text)", "\(TagRules.priceText(text))", expected)
        }

        // The WAS price is small print: there an "S" is not taken for a "$".
        check("small print: S is not $", "\(TagRules.priceText("S4368", style: .smallPrint))", "none")
        check("small print: fused cents", "\(TagRules.priceText("$3855", style: .smallPrint))", "cents(3855)")
        check("small print: zero is garbled", "\(TagRules.priceText("$000", style: .smallPrint))", "garbled")
        // Prices written out (Lowe's): a decimal point or a thousands comma, nothing guessed.
        let written: [(String, String)] = [
            ("$49.98", "cents(4998)"), ("$0.05", "cents(5)"), ("$1,299", "cents(129900)"), ("$1,299.00", "cents(129900)"),
            ("$4998", "garbled"), ("$25", "garbled"), ("$12,99", "garbled"), ("S4000", "none"),
            ("$0.00", "garbled"), ("$0,000", "garbled"), ("$0.02", "cents(2)"),
        ]
        for (text, expected) in written {
            check("written price \(text)", "\(TagRules.priceText(text, style: .written))", expected)
        }

        // A dropped digit: "$469" reported in the box of a four-digit price is refused, while a
        // real three-digit price in its own narrower box stands.
        check("three digits in a four-digit box", "\(TagRules.trustedCents(line("$469", 0.217, 0.469, 0.449, 0.259), aspect: 1426.0 / 1055).map(String.init) ?? "nil")", "nil")
        check("three digits in a three-digit box", "\(TagRules.trustedCents(line("$498", 0.26, 0.54, 0.43, 0.199), aspect: 1100.0 / 1430).map(String.init) ?? "nil")", "498")
        check("four digits in a four-digit box", "\(TagRules.trustedCents(line("$3469", 0.204, 0.455, 0.471, 0.287), aspect: 1426.0 / 1055).map(String.init) ?? "nil")", "3469")
        check("low-confidence price", "\(TagRules.trustedCents(line("$3469", 0.204, 0.455, 0.471, 0.287, 0.3), aspect: 1426.0 / 1055).map(String.init) ?? "nil")", "nil")
        check("three digits, shape unknown", "\(TagRules.trustedCents(line("$498", 0.26, 0.54, 0.43, 0.199), aspect: nil).map(String.init) ?? "nil")", "nil")
        check("four digits, shape unknown", "\(TagRules.trustedCents(line("$3469", 0.204, 0.455, 0.471, 0.287), aspect: nil).map(String.init) ?? "nil")", "3469")

        // Several reads of one field. A majority is enough for most; a SKU known only from its
        // print must be unanimous (these five reads of a tiny tag once made 514261 into 314261).
        let skuReads: [String?] = ["514261", "314261", "314261", "514261", "314261"]
        check("votes: majority", TagRules.agreed(skuReads, needed: 3, unanimous: false) ?? "nil", "314261")
        check("votes: unanimous refuses a split", TagRules.agreed(skuReads, needed: 3, unanimous: true) ?? "nil", "nil")
        check("votes: unanimous, reads that gave nothing do not count against", TagRules.agreed(["1006331990", nil, "1006331990", nil], needed: 2, unanimous: true) ?? "nil", "1006331990")
        check("votes: too few", TagRules.agreed([3469, nil, nil], needed: 2, unanimous: false).map(String.init) ?? "nil", "nil")
        check("votes: a tie is no agreement", TagRules.agreed([2988, 2980, 2988, 2980], needed: 2, unanimous: false).map(String.init) ?? "nil", "nil")

        // WAS prices from several reads: any disagreement leaves the price empty. The first
        // three are reads that once outvoted the truth ($429.00, $43.68, $29.88).
        func was(_ reads: [(cents: Int?, print: String?)]) -> String {
            let result = TagRules.agreedWas(reads, needed: 2)
            return "\(result.cents.map(String.init) ?? "nil")\(result.isContested ? " contested" : "")"
        }
        check("was: two wrong reads do not outvote one", was([(42000, "$42000"), (42900, "$42900"), (42000, "$42000")]), "nil contested")
        check("was: S for $ casts no vote", was([(nil, "s4360"), (nil, "54368"), (nil, "s4360"), (nil, "<4368")]), "nil")
        check("was: three values, no agreement", was([(2988, "$2988"), (2980, "$2980"), (nil, "52988"), (2980, "$2980")]), "nil contested")
        check("was: an unclean read with other digits is dissent", was([(4360, "$4360"), (4360, "$4360"), (nil, "<4368")]), "nil contested")
        check("was: two clean reads agree", was([(3855, "$3855"), (3855, "$3855")]), "3855")
        check("was: a misread $ in front is not dissent", was([(2988, "$2988"), (2988, "$2988"), (nil, "52988")]), "2988")
        check("was: a read cut short is not dissent", was([(3855, "$3855"), (nil, "385"), (3855, "$3855")]), "3855")
        check("was: one read is not enough", was([(3855, "$3855"), (nil, nil)]), "nil")

        // Bays: a number, or letters and then a number.
        check("bay shapes", ["019", "EC2", "0T1", "ECT", "0T3", "1"].map { TagRules.looksLikeBay($0) ? "y" : "n" }.joined(), "yynnny")

        // SKU lines.
        check("sku strict", TagRules.strictSKU("1006-605-421") ?? "nil", "1006605421")
        check("sku spaced", TagRules.strictSKU("1006 - 605 - 421") ?? "nil", "1006605421")
        check("sku garbled is not strict", TagRules.strictSKU("100 171-405") ?? "nil", "nil")
        check("sku garbled still marks a tag", "\(TagRules.looksLikeGarbledSKU("100 171-405"))", "true")
        check("sku nine digits marks a tag", "\(TagRules.looksLikeGarbledSKU("001-262-020"))", "true")
        check("upc digits are not a sku", "\(TagRules.looksLikeGarbledSKU("8 50032 38912 9"))", "false")
        check("phone number is not a sku", "\(TagRules.looksLikeGarbledSKU("800-466-3337"))", "false")
        check("sku short form", TagRules.shortSKU("0000728081"), "728081")

        // UPC digits: check digit verified, CLEARANCE prefix and one stray mark tolerated.
        check("upc plain", TagRules.upcDigits(in: "8 50032 38912 9") ?? "nil", "850032389129")
        check("upc after CLEARANCE", TagRules.upcDigits(in: "CLEARANCE 8 50032 38912 9") ?? "nil", "850032389129")
        check("upc stray mark", TagRules.upcDigits(in: "7 35541 12625 3ł") ?? "nil", "735541126253")
        check("upc wrong check digit", TagRules.upcDigits(in: "8 50032 38912 8") ?? "nil", "nil")
        check("upc eleven digits", TagRules.upcDigits(in: "8 50032 38912") ?? "nil", "nil")

        // Dates.
        check("date spaced", day(TagRules.tagDate(in: "02 / 03 / 26", now: now)), "2026-02-03")
        check("date uneven", day(TagRules.tagDate(in: "05 / 19/26", now: now)), "2026-05-19")
        check("date four-digit year", day(TagRules.tagDate(in: "09/05/2025", now: now)), "2025-09-05")
        check("date in the future", day(TagRules.tagDate(in: "12 / 25 / 26", now: now)), "nil")
        check("date a couple of days ahead", day(TagRules.tagDate(in: "12/15/26", now: now)), "2026-12-15")
        check("date absurdly old", day(TagRules.tagDate(in: "03/ 31/ 20", now: now)), "nil")
        check("date month 13", day(TagRules.tagDate(in: "13/05/26", now: now)), "nil")
        check("date 30 February", day(TagRules.tagDate(in: "02/30/26", now: now)), "nil")
        check("date half read", day(TagRules.tagDate(in: "04 / 14", now: now)), "nil")

        // Barcodes.
        func code(_ raw: String) -> String {
            guard let code = BarcodeNormalizer.normalize(raw) else { return "nil" }
            return "\(code.kind.rawValue) \(code.digits)\(code.isShelfTag ? " shelfTag" : "")"
        }
        check("barcode shelf tag", code("98071006605421"), "storeNumber 1006605421 shelfTag")
        check("barcode shelf tag, short sku", code("98070000728081"), "storeNumber 728081 shelfTag")
        check("barcode old shelf tag", code("9807514261"), "storeNumber 514261 shelfTag")
        check("barcode real GTIN-14", code("10012345678902"), "upc 012345678905")
        // A real case code that happens to start 9807: valid check digit, and not SKU-shaped.
        check("barcode GTIN-14 with a 9807 prefix", code("98075551234568"), "ean 8075551234565")
        check("barcode 9807 with a bad check digit is a shelf tag", code("98075551234561"), "storeNumber 5551234561 shelfTag")
        check("barcode typed sku", code("1006-605-421"), "storeNumber 1006605421")
        check("barcode typed short sku", code("0000-728-081"), "storeNumber 728081")
        check("barcode shelf tag with a space", code("9807 1006605421"), "storeNumber 1006605421 shelfTag")
        check("barcode upc", code("850032389129"), "upc 850032389129")
        check("barcode ean with leading zero", code("0850032389129"), "upc 850032389129")

        // Stages: date first, then the WAS gap; the later of the two wins; endings never count.
        let stages: [(Int?, Int?, Int?, MarkdownStage)] = [
            (nil, nil, nil, .unknown), (10, 5, 3469, .early), (10, 30, 3469, .middle), (10, 60, 3469, .late),
            (10, 313, 3469, .late), (40, nil, 2000, .middle), (75, nil, 1000, .late), (75, 3, 1000, .late),
            (20, nil, 2003, .early), (nil, 10, nil, .early), (nil, nil, 1, .penny), (99, 400, 1, .penny),
        ]
        for (percent, days, price, expected) in stages {
            check("stage \(percent.map(String.init) ?? "-")% \(days.map(String.init) ?? "-")d \(price.map(String.init) ?? "-")c",
                  TagRules.stage(percentOff: percent, daysSinceTagDate: days, priceCents: price).rawValue, expected.rawValue)
        }
        // The bottom price is the retailer's own (1¢ at Home Depot, 2¢ at Lowe's), and a price of
        // zero is no price: it never makes a penny stage, a penny kind or a bottom price.
        check("bottom price: Home Depot 1¢, Lowe's 2¢", "\(TagRules.pennyRangeCents(for: .homeDepot)) \(TagRules.pennyRangeCents(for: .lowes))", "1 2")
        func bottoms(_ retailer: Retailer) -> String {
            [nil, -1, 0, 1, 2, 3, 6, 101, 102].map { TagRules.isBottomPrice($0, for: retailer) ? "y" : "n" }.joined()
        }
        check("bottom price: Home Depot nil,-1,0,1,2,3,6,101,102", bottoms(.homeDepot), "nnnynnnnn")
        check("bottom price: Lowe's nil,-1,0,1,2,3,6,101,102 (exactly 2¢)", bottoms(.lowes), "nnnnynnnn")
        check("stage: zero cents is not a penny", TagRules.stage(percentOff: nil, daysSinceTagDate: nil, priceCents: 0).rawValue, "unknown")
        check("stage: zero cents with a deep cut", TagRules.stage(percentOff: 100, daysSinceTagDate: 10, priceCents: 0).rawValue, "late")
        check("stage: Home Depot 2¢ is not a penny", TagRules.stage(percentOff: nil, daysSinceTagDate: nil, priceCents: 2).rawValue, "unknown")
        check("stage: Lowe's 2¢ is the bottom", TagRules.stage(percentOff: nil, daysSinceTagDate: nil, priceCents: 2, retailer: .lowes).rawValue, "penny")
        check("stage: Lowe's 3¢ is not", TagRules.stage(percentOff: nil, daysSinceTagDate: nil, priceCents: 3, retailer: .lowes).rawValue, "unknown")
        func kindAt(_ cents: Int?, _ retailer: Retailer) -> String {
            var reading = TagReading(retailer: retailer, capturedAt: now, priceCents: cents, wasCents: 1298, sku: "514261", hasWasMarker: true)
            reading.kind = TagRules.kind(of: reading)
            return "\(reading.kind.rawValue) | \(TagRules.assess(reading, now: now).headline)"
        }
        check("kind: zero cents with clearance marks is not a penny", kindAt(0, .homeDepot), "clearance | Clearance tag")
        check("kind: zero cents at Lowe's is not a penny", kindAt(0, .lowes), "clearance | Clearance tag")
        check("percent off: zero cents gives none", "\(TagReading(retailer: .homeDepot, capturedAt: now, priceCents: 0, wasCents: 1298).percentOff.map(String.init) ?? "nil")", "nil")
        check("kind: Home Depot 1¢", kindAt(1, .homeDepot), "penny | Penny tag (1¢)")
        check("kind: Home Depot 2¢", kindAt(2, .homeDepot), "clearance | Clearance tag · late markdown")
        // Lowe's bottom price is exactly 2¢: a 1¢ Lowe's tag is not at it.
        check("kind: Lowe's 1¢", kindAt(1, .lowes), "clearance | Clearance tag")
        check("kind: Lowe's 2¢", kindAt(2, .lowes), "penny | Bottom-price tag (2¢)")
        check("kind: Lowe's 3¢", kindAt(3, .lowes), "clearance | Clearance tag")
        check("kind: Lowe's 6¢", kindAt(6, .lowes), "clearance | Clearance tag")
        check("kind names", [Retailer.homeDepot, .lowes].map { TagRules.kindName(.penny, for: $0) + "/" + TagRules.kindName(.clearance, for: $0) }.joined(separator: ", "),
              "Penny tag/Clearance tag, Bottom-price tag/Clearance tag")

        // Ages: the full weeks since the tag date (days / 7, rounded down), never an ordinal
        // "week 10" and never a rounded "about 7 weeks": 46 to 48 days is 6 weeks, and the
        // seven-week mark (49 days) is still ahead. Under seven days is "under a week".
        let ages: [(Int, String)] = [
            (0, "today"), (1, "1 day ago (under a week on clearance)"), (6, "6 days ago (under a week on clearance)"),
            (7, "7 days ago (1 week on clearance)"), (13, "13 days ago (1 week on clearance)"), (14, "14 days ago (2 weeks on clearance)"),
            (46, "46 days ago (6 weeks on clearance)"), (48, "48 days ago (6 weeks on clearance)"), (49, "49 days ago (7 weeks on clearance)"),
            (64, "64 days ago (9 weeks on clearance)"), (91, "91 days ago (13 weeks on clearance)"), (313, "313 days ago (44 weeks on clearance)"),
        ]
        for (days, expected) in ages { check("age \(days) days", TagRules.age(days), expected) }
        check("weeks on clearance 0,6,7,13,14,63,64,91", [0, 6, 7, 13, 14, 63, 64, 91].map { TagRules.weeksOnClearance($0) }.joined(separator: " | "),
              "under a week on clearance | under a week on clearance | 1 week on clearance | 1 week on clearance | 2 weeks on clearance | 9 weeks on clearance | 9 weeks on clearance | 13 weeks on clearance")
        // The age in words, the late stage and Home Depot's window turn over on the same days:
        // the window is 7 to 13 weeks after the tag date, days 49 to 90, and day 91 is past it.
        func dated(_ days: Int, retailer: Retailer = .homeDepot, price: Int? = 2500) -> TagAssessment {
            var reading = TagReading(retailer: retailer, capturedAt: now, priceCents: price, wasCents: 2998,
                                     tagDate: now.addingTimeInterval(Double(-days) * 86_400), sku: "1001234567", hasWasMarker: true)
            reading.kind = TagRules.kind(of: reading)
            return TagRules.assess(reading, now: now)
        }
        func placed(_ assessment: TagAssessment) -> String {
            let point = assessment.points.first ?? ""
            return point.contains("have passed") ? "past" : point.contains("That is inside the 7 to 13 weeks") ? "inside"
                : point.contains("7 to 13 weeks after the tag date") ? "before" : "no window"
        }
        for (days, expected) in [(10, "early signals 1 before 1 week"), (46, "middle signals 1 before 6 weeks"), (48, "middle signals 1 before 6 weeks"),
                                 (49, "late signals 2 inside 7 weeks"), (90, "late signals 2 inside 12 weeks"),
                                 (91, "late signals 2 past 13 weeks"), (400, "late signals 2 past 57 weeks")] {
            let assessment = dated(days)
            let weeks = TagRules.weeksOnClearance(days).replacingOccurrences(of: " on clearance", with: "")
            check("age, stage and window agree at \(days) days", "\(assessment.stage.rawValue) signals \(assessment.signals) \(placed(assessment)) \(weeks)", expected)
            check("window note agrees at \(days) days", "\(assessment.windowNote?.hasPrefix("Inside") ?? false) \(assessment.windowNote?.contains("ended") ?? false)",
                  "\((49..<91).contains(days)) \(days >= 91)")
        }
        check("window note names the two dates", dated(64).windowNote ?? "nil", "Inside the 7 to 13 weeks after the tag date: 11/28/26 to 01/09/27.")
        check("window note before", dated(10).windowNote ?? "nil", "The 7 to 13 weeks after the tag date run 01/21/27 to 03/04/27.")
        check("window note after", dated(95).windowNote ?? "nil", "The 7 to 13 weeks after the tag date ended 12/09/26.")
        // Lowe's publishes no pattern: a dated Lowe's tag gets how long it has been up and
        // nothing more. No window, no stage from the date, no seven-week signal.
        for days in [10, 64, 95, 400] {
            let assessment = dated(days, retailer: .lowes)
            check("lowes: \(days) days is an age and no more", "\(assessment.points.first ?? "") | window \(assessment.windowNote ?? "nil") | stage note \(assessment.stageNote ?? "nil") | \(assessment.stage.rawValue) | \(assessment.signals) of \(assessment.signalChecks.count)",
                  "Dated \(TagRuleChecks.shortDay(now.addingTimeInterval(Double(-days) * 86_400))), \(TagRules.age(days)). | window nil | stage note nil | unknown | 0 of 0")
        }

        // Whole tags from what the text reader really returned.
        let newReadings = find(newStyle, newStyleBarcode, aspect: 1426.0 / 1055)
        check("new-style tag count", "\(newReadings.count)", "1")
        check("new-style tag", describe(newReadings.first),
              "clearance|3469|3855|2026-02-03|1006605421|850032389129|CLEARANCE|EBVWP12|10|019|85.8' X 4.9\" SEAM TAPE ROLL")
        let oldReadings = find(oldStyle, oldStyleBarcode, aspect: 922.0 / 1100)
        check("old-style tag", describe(oldReadings.first),
              "clearance|1800|3497|2025-09-05|1000637292|684143021094|-|HDR-021|54|001|16IN BLUE LAKE PLANTER")
        let promoReadings = find(promo, promoBarcode, aspect: 1100.0 / 1430)
        check("promo label count", "\(promoReadings.count)", "1")
        // Colour is unknown to the pure rules, so the kind stays open until the paper is seen.
        check("promo label", describe(promoReadings.first),
              "unknown|498|nil|nil|1014876169|021200979620|-|836RS-7|nil|nil|EVERYDAY CLEAN LINT ROLLER")
        let pennyReadings = find(pennyTag, [], aspect: 1344.0 / 896)
        check("penny tag", describe(pennyReadings.first),
              "penny|1|42900|2025-07-18|728081|095691218889|-|35473|T2|EC2|RIDGID K45 AUTO-FEED DRAIN GUN")
        check("penny tag price is inferred", "\(pennyReadings.first?.priceIsInferred ?? false)", "true")

        // The same penny tag with a dollar price where the ¢ would be is not a penny.
        let dollarTag = pennyTag.filter { $0.text != "ea" } + [line("$3469", 0.13, 0.40, 0.45, 0.30), line("ea", 0.56, 0.44, 0.06, 0.047)]
        check("dollar price beats penny layout", describe(find(dollarTag, [], aspect: 1.5).first).prefix(24).description, "clearance|3469|42900|202")
        // A unit sitting where a dollar tag prints it (right of the digits), price unread: not a penny.
        let unreadPrice = pennyTag.filter { $0.text != "ea" } + [line("ea", 0.56, 0.44, 0.06, 0.047)]
        check("unit on the right is not a penny", describe(find(unreadPrice, [], aspect: 1.5).first).prefix(19).description, "clearance|nil|42900")
        // A garbled dollar amount in the price area: not a penny either.
        let garbledPrice = pennyTag + [line("$3→69", 0.33, 0.42, 0.25, 0.25, 0.3)]
        check("garbled price is not a penny", describe(find(garbledPrice, [], aspect: 1.5).first).prefix(19).description, "clearance|nil|42900")
        // No clearance marks at all: the layout rule never fires.
        let noMarks = pennyTag.filter { !["WAS", "$42900", "07 / 18 / 25"].contains($0.text) }
        check("no marks, no penny", describe(find(noMarks, [], aspect: 1.5).first).prefix(11).description, "unknown|nil")

        // A garbled SKU line is repaired from the barcode on the same tag, and four tags stay four.
        let four = find(fourTags, fourTagBarcodes, aspect: 1920.0 / 1081)
        check("four tags count", "\(four.count)", "4")
        check("four tags skus", four.compactMap(\.sku).sorted().joined(separator: ","), "1001262029,1002693066,1007171405,1014166111")
        // In this first read the white tag's "ea" was missed, so nothing shows it is a penny yet;
        // the photo reader's closer reads find it.
        check("four tags kinds", four.map(\.kind.rawValue).joined(separator: ","), "penny,penny,penny,clearance")
        check("four tags order", four.compactMap { $0.sku?.suffix(3) }.joined(separator: ","), "066,405,029,111")
        let anvil = four.first { $0.sku == "1007171405" }
        check("garbled sku repaired from barcode", "\(anvil?.sku ?? "nil") was \(anvil?.wasCents.map(String.init) ?? "nil") upc \(anvil?.upc ?? "nil")",
              "1007171405 was 1188 upc 194767101039")
        let white = four.first { $0.sku == "1014166111" }
        check("garbled WAS price is left empty", "\(white?.wasCents.map(String.init) ?? "nil") marker \(white?.hasWasMarker ?? false) date \(day(white?.tagDate))",
              "nil marker true date 2026-05-19")
        let padlock = four.first { $0.sku == "1001262029" }
        check("digits without $ are not a WAS price", "\(padlock?.wasCents.map(String.init) ?? "nil")", "nil")

        // One barcode reported three times as thin scan lines is still one tag...
        let scanLines = (0..<3).map { (payload: "98071006605421", box: CGRect(x: 0.48, y: 0.31 + Double($0) * 0.03, width: 0.39, height: 0.004)) }
        let scanned = find(newStyle, scanLines, aspect: 1426.0 / 1055)
        check("scan-line barcodes are one tag", "\(scanned.count) \(scanned.first?.sku ?? "nil") \(scanned.first?.priceCents ?? -1)", "1 1006605421 3469")
        // ...while two tags of the same item, one above the other, stay two.
        let raised = oldStyle.map { TagTextLine(text: $0.text, box: $0.box.offsetBy(dx: 0, dy: 0.5), confidence: $0.confidence) }
        let stacked = find(oldStyle + raised, oldStyleBarcode + oldStyleBarcode.map { (payload: $0.payload, box: $0.box.offsetBy(dx: 0, dy: 0.5)) }, aspect: 922.0 / 1100)
        check("same item on two stacked tags", stacked.map { "\($0.sku ?? "nil") \($0.priceCents ?? -1)" }.joined(separator: ","), "1000637292 1800,1000637292 1800")
        // A tag whose SKU line and barcode both failed is still found by its UPC digits.
        let upcOnly = find(newStyle.filter { $0.text != "1006-605-421" }, [], aspect: 1426.0 / 1055)
        check("tag found by its UPC line", describe(upcOnly.first).prefix(57).description, "clearance|3469|3855|2026-02-03|nil|850032389129|CLEARANCE")

        // The contract's entry point, which is not told the photo's shape, measures it from the
        // tags and reads the same as the read that knows it.
        func readings(_ lines: [TagTextLine], _ barcodes: [(payload: String, box: CGRect)], retailer: Retailer = .homeDepot) -> [TagReading] {
            TagRules.readings(lines: lines, barcodes: barcodes, retailer: retailer, now: now)
        }
        check("readings: new-style", describe(readings(newStyle, newStyleBarcode).first), describe(newReadings.first))
        check("readings: old-style", describe(readings(oldStyle, oldStyleBarcode).first), describe(oldReadings.first))
        check("readings: promo", describe(readings(promo, promoBarcode).first), describe(promoReadings.first))
        check("readings: promo, tag count", "\(readings(promo, promoBarcode).count)", "1")
        check("readings: penny, no barcode", describe(readings(pennyTag, []).first), describe(pennyReadings.first))
        check("readings: penny price is inferred", "\(readings(pennyTag, []).first?.priceIsInferred ?? false)", "true")
        check("readings: four tags", readings(fourTags, fourTagBarcodes).map { "\($0.sku ?? "nil") \($0.kind.rawValue)" }.joined(separator: ","),
              four.map { "\($0.sku ?? "nil") \($0.kind.rawValue)" }.joined(separator: ","))
        check("readings: given the shape", describe(TagRules.readings(lines: promo, barcodes: promoBarcode, retailer: .homeDepot, now: now, aspect: 1100.0 / 1430).first),
              describe(promoReadings.first))
        let measured = TagRules.estimatedAspect(lines: promo, barcodes: [], now: now) ?? 0
        check("readings: shape measured from the lettering alone", "\(abs(measured / (1100.0 / 1430) - 1) < 0.08)", "true")
        // Nothing of known shape in the photo: one tag, no outline, and no three-digit price
        // (it cannot be told from a four-digit one that lost a digit).
        let shapeless = [line("$3469", 0.20, 0.46, 0.47, 0.287), line("WAS", 0.80, 0.59, 0.07, 0.036), line("$3855", 0.74, 0.46, 0.16, 0.107),
                         line("02 / 03 / 26", 0.69, 0.43, 0.16, 0.031)]
        check("readings: no shape to measure", describe(readings(shapeless, []).first).prefix(35).description, "clearance|3469|3855|2026-02-03|nil|")
        check("readings: no shape, three-digit price", describe(readings([line("$498", 0.26, 0.54, 0.43, 0.199), line("WAS", 0.80, 0.59, 0.07, 0.036)], []).first).prefix(13).description, "clearance|nil")

        // A date counts only where tags print it. One in the title is part of the name...
        let datedTitle = promo.map { $0.text == "EVERYDAY CLEAN LINT ROLLER" ? TagTextLine(text: "ROMEX 12/2/25 NM-B", box: $0.box, confidence: 1) : $0 }
        var datedPromo = find(datedTitle, promoBarcode, aspect: 1100.0 / 1430).first ?? TagReading(retailer: .homeDepot, capturedAt: now)
        check("date in the title is not a tag date", "\(day(datedPromo.tagDate)) \(datedPromo.title ?? "nil")", "nil ROMEX 12/2/25 NM-B")
        datedPromo.color = .yellow
        datedPromo.colorConfidence = 1
        check("date in the title leaves a promo label promo", TagRules.kind(of: datedPromo).rawValue, "promo")
        // ...and so is a stray one in the banner of a regular label.
        let strayDate = find(promo + [line("11/30/26", 0.12, 0.72, 0.10, 0.02)], promoBarcode, aspect: 1100.0 / 1430).first
        check("stray date in the banner", "\(day(strayDate?.tagDate)) \(strayDate?.priceCents ?? -1)", "nil 498")
        // A date in the right place but with no WAS price and no CLEARANCE word is half the
        // evidence: not clearance, not regular.
        var dateOnly = TagReading(retailer: .homeDepot, capturedAt: now, color: .white, colorConfidence: 0.95, priceCents: 3298,
                                  tagDate: now.addingTimeInterval(-13 * 86_400), sku: "514261", upc: "085267406123", smallPrintWasRead: true)
        dateOnly.kind = TagRules.kind(of: dateOnly)
        check("date alone is not clearance", "\(dateOnly.kind.rawValue) | \(TagRules.assess(dateOnly, now: now).headline)", "unknown | Possible clearance tag")
        check("date alone says what is missing", "\(TagRules.assess(dateOnly, now: now).points.first?.contains("no WAS price") ?? false)", "true")
        // The penny rule needs a WAS marker or the word CLEARANCE; a date and a unit on the left
        // are not enough.
        let noPricePromo = datedTitle.filter { $0.text != "$498" } + [line("ea", 0.20, 0.60, 0.05, 0.03)]
        check("no penny from a date and a unit", describe(find(noPricePromo, promoBarcode, aspect: 1100.0 / 1430).first).prefix(15).description, "unknown|nil|nil")
        // A unit word up in the banner ("... ROLL / FT") is part of the title, not the unit.
        let bannerUnit = newStyle.filter { $0.text != "$3469" } + [line("FT", 0.21, 0.76, 0.05, 0.05)]
        check("unit word in the banner is not the unit", describe(find(bannerUnit, newStyleBarcode, aspect: 1426.0 / 1055).first).prefix(18).description, "clearance|nil|3855")

        // Tags the wide shot missed. This is what a weaker reader returned for the four-tag
        // photo: the top-left tag lost its SKU line, UPC digits, WAS marker and barcode.
        let weakRead = [
            line("PINK SOLAR FLAMINGO", 0.281, 0.756, 0.161, 0.051), line("GARDEN STAKE", 0.279, 0.741, 0.108, 0.044),
            line("ea", 0.308, 0.660, 0.022, 0.019), line("50294", 0.444, 0.645, 0.041, 0.031, 0.3), line("63 022", 0.274, 0.565, 0.052, 0.019),
            line("ML 2\" SS 3/8\" SHKLKEY PDLCK", 0.278, 0.435, 0.228, 0.027), line("2PK", 0.278, 0.412, 0.034, 0.023),
            line("ea", 0.310, 0.298, 0.019, 0.019), line("WAS", 0.466, 0.378, 0.026, 0.019), line("$4368", 0.433, 0.321, 0.054, 0.057),
            line("1001-262-029", 0.411, 0.236, 0.097, 0.044), line("SSSTHC", 0.272, 0.210, 0.037, 0.019), line("BAY", 0.306, 0.195, 0.022, 0.023),
            line("ANVIL 2PK 8.5\" STEP STOOL", 0.539, 0.785, 0.182, 0.068), line("ea", 0.567, 0.706, 0.019, 0.019),
            line("WAS", 0.700, 0.718, 0.045, 0.019), line("$1188", 0.696, 0.676, 0.043, 0.038), line("1007-131-405", 0.659, 0.639, 0.086, 0.041),
            line("14 017", 0.534, 0.611, 0.052, 0.034), line("1E", 0.000, 0.336, 0.084, 0.137), line("RANTY", 0.000, 0.207, 0.171, 0.091),
        ]
        let weakFound = TagRules.find(lines: weakRead, barcodes: [], retailer: .homeDepot, now: now, aspect: 1920.0 / 1081)
        let missed = TagRules.missedTagRegions(lines: weakRead, found: weakFound, limit: 2)
        check("missed tag: found in the first read", "\(weakFound.count)", "2")
        check("missed tag: one spot to read again", "\(missed.count)", "1")
        check("missed tag: the spot covers its text", "\(missed.first?.contains(CGPoint(x: 0.319, y: 0.67)) ?? false) \(missed.first?.contains(CGPoint(x: 0.30, y: 0.575)) ?? false)", "true true")
        check("missed tag: stray words are not a tag", "\(TagRules.missedTagRegions(lines: newStyle + [line("1E", 0.0, 0.05, 0.05, 0.05), line("RANTY", 0.0, 0.12, 0.1, 0.05)], found: TagRules.find(lines: newStyle, barcodes: newStyleBarcode, retailer: .homeDepot, now: now, aspect: 1426.0 / 1055), limit: 2).count)", "0")

        // Kinds once the paper colour is known.
        var promoReading = promoReadings.first ?? TagReading(retailer: .homeDepot, capturedAt: now)
        promoReading.color = .yellow
        promoReading.colorConfidence = 1
        check("yellow, no marks", TagRules.kind(of: promoReading).rawValue, "promo")
        promoReading.color = .white
        check("white, no marks", TagRules.kind(of: promoReading).rawValue, "regular")
        // A colour the camera was unsure of names nothing.
        promoReading.colorConfidence = 0.53
        check("unsure colour, no marks", TagRules.kind(of: promoReading).rawValue, "unknown")
        promoReading.colorConfidence = 1
        // A slightly blurred photo of a real clearance tag: the big price reads, the barcode
        // gives the SKU, and none of the small print comes through. That is not a promo label.
        let blurred = [line("85.8\"X 4.9\" SEAM TAPE ROLL", 0.21, 0.82, 0.67, 0.089), line("$3469", 0.20, 0.46, 0.47, 0.287),
                       line("38ồại", 0.74, 0.46, 0.16, 0.107, 0.3), line("006-603-421", 0.62, 0.38, 0.25, 0.050), line("10 019", 0.25, 0.30, 0.14, 0.047)]
        var blurredReading = find(blurred, newStyleBarcode, aspect: 1426.0 / 1055).first ?? TagReading(retailer: .homeDepot, capturedAt: now)
        blurredReading.color = .yellow
        blurredReading.colorConfidence = 1
        blurredReading.kind = TagRules.kind(of: blurredReading)
        check("small print unread: read", "\(blurredReading.priceCents ?? -1) \(blurredReading.sku ?? "nil") small print \(blurredReading.smallPrintWasRead)", "3469 1006605421 small print false")
        check("small print unread: not promo", blurredReading.kind.rawValue, "unknown")
        let blurredAssessment = TagRules.assess(blurredReading, now: now)
        check("small print unread: headline", blurredAssessment.headline, "Tag not fully read")
        check("small print unread: says to retake", "\(blurredAssessment.points.contains { $0.contains("small print was not") && $0.contains("Retake") })", "true")
        promoReading.color = .yellow
        check("small print read: promo", "\(promoReading.smallPrintWasRead) \(TagRules.kind(of: promoReading).rawValue)", "true promo")
        var whiteClearance = newReadings.first ?? TagReading(retailer: .homeDepot, capturedAt: now)
        whiteClearance.color = .white
        check("white with marks", TagRules.kind(of: whiteClearance).rawValue, "clearance")

        // Assessments.
        if let reading = newReadings.first {
            let assessment = TagRules.assess(reading, now: now)
            check("assess new-style headline", assessment.headline, "Clearance tag · late markdown")
            check("assess new-style numbers", "\(assessment.percentOff ?? -1)% \(assessment.daysSinceTagDate ?? -1)d signals \(assessment.signals)", "10% 313d signals 2")
            check("assess date comes first", "\(assessment.points.first?.hasPrefix("Dated 02/03/26") ?? false)", "true")
            check("assess quotes the UPC ending", "\(assessment.warnings.first?.contains("ends in 89129") ?? false)", "true")
        }
        promoReading.color = .yellow
        promoReading.kind = TagRules.kind(of: promoReading)
        let promoAssessment = TagRules.assess(promoReading, now: now)
        check("assess promo headline", promoAssessment.headline, "Yellow label, not clearance")
        check("assess promo says why", "\(promoAssessment.points.first ?? "")", "No date and no WAS price, the two marks every clearance tag carries.")
        check("assess promo stage and signals", "\(promoAssessment.stage.rawValue) \(promoAssessment.signals)", "unknown 0")
        check("assess promo still warns about the tag barcode", "\(promoAssessment.warnings.first?.contains("self-checkout") ?? false)", "true")
        if let reading = pennyReadings.first {
            let assessment = TagRules.assess(reading, now: now)
            // This tag's 1¢ was worked out from its layout: the headline does not name a price.
            check("assess inferred penny headline", assessment.headline, "Looks like a penny tag")
            check("assess inferred penny says it is not a read price", "\(assessment.points.first?.contains("not a price that was read") ?? false) \(assessment.warnings.contains { $0.contains("no price was read from this tag") })", "true true")
            // It is judged by what was read: a clearance tag (WAS price and date), late by its
            // date, with two of three signals. The 1¢ nobody read adds no kind, stage or signal.
            check("assess inferred penny: kind, stage and signals", "\(reading.kind.rawValue) saved | \(assessment.kind.rawValue) looks like \(assessment.looksLikePenny) | \(assessment.stage.rawValue) \(assessment.signals) of \(assessment.signalChecks.count) | \(assessment.percentOff.map(String.init) ?? "no percent")",
                  "penny saved | clearance looks like true | late 2 of 3 | no percent")
            check("assess inferred penny: price slot and name", "\(assessment.price.text) | \(assessment.name) | \(assessment.price.cents.map(String.init) ?? "nil")", "Not read | Looks like a penny tag | nil")
            check("assess inferred penny: the WAS price is not turned into a percentage", assessment.points.first { $0.hasPrefix("Was") } ?? "none", "Was $429.00, but the current price was not read.")
            check("assess inferred penny: nothing says $0.01 or 1¢ as a price", ([assessment.headline, assessment.price.text, assessment.name] + assessment.signalChecks.filter(\.met).map(\.title)).first { $0.contains("$0.01") || $0.contains("1¢") } ?? "none", "none")
            // The same tag once the user has confirmed the price box (or the 1¢ was read as text).
            var printed = reading
            printed.priceIsInferred = false
            let printedAssessment = TagRules.assess(printed, now: now)
            check("assess printed penny headline", printedAssessment.headline, "Penny tag (1¢)")
            check("assess printed penny point", printedAssessment.points.first ?? "", "Tag prints 1¢. Only the register confirms that price.")
            check("assess printed penny: kind, stage, signals, price slot", "\(printedAssessment.kind.rawValue) looks like \(printedAssessment.looksLikePenny) | \(printedAssessment.stage.rawValue) \(printedAssessment.signals) of \(printedAssessment.signalChecks.count) | \(printedAssessment.price.text) | \(printedAssessment.name) | \(printedAssessment.percentOff.map(String.init) ?? "no percent")",
                  "penny looks like false | penny 3 of 3 | Tag prints 1¢ | Penny tag | no percent")
            check("assess printed penny caution", printedAssessment.priceCaution ?? "nil", "That is what the tag prints. Only the register confirms it: scan the UPC on the package.")
            // What goes into an item's price history: the inferred price is left out, the mark
            // that it looked like a penny tag stays, and a printed price goes in untouched.
            let logged = reading.forPriceHistory
            check("price history: inferred penny carries no price", "\(logged.priceCents.map(String.init) ?? "nil") inferred \(logged.priceIsInferred) \(logged.kind.rawValue) same id \(logged.id == reading.id) was \(logged.wasCents ?? -1) date \(day(logged.tagDate))",
                  "nil inferred true clearance same id true was 42900 date 2025-07-18")
            check("price history: printed penny is kept", "\(printed.forPriceHistory == printed) \(printed.forPriceHistory.priceCents ?? -1)", "true 1")
        }
        if let reading = newReadings.first {
            check("price history: a dollar price is kept", "\(reading.forPriceHistory == reading)", "true")
        }
        // No warning or point tells the shopper how staff will react, and US spelling throughout.
        let everyAssessment = (newReadings + oldReadings + promoReadings + pennyReadings + four + [promoReading, dateOnly, blurredReading, whiteClearance])
            .flatMap { reading -> [TagAssessment] in
                var lowes = reading
                lowes.retailer = .lowes
                var orange = reading
                orange.color = .orange
                var unsure = reading
                unsure.colorConfidence = 0.3
                return [reading, lowes, orange, unsure].map { TagRules.assess($0, now: now) }
            }
        let everyLine = everyAssessment.flatMap { [$0.headline] + $0.points + $0.warnings }
        func everyWord(_ assessment: TagAssessment) -> [String] {
            let heads: [String?] = [assessment.headline, assessment.name, assessment.price.text, assessment.priceCaution,
                                    assessment.age, assessment.stageNote, assessment.windowNote]
            let titles: [String] = assessment.signalChecks.map(\.title)
            return heads.compactMap { $0 } + assessment.points + assessment.warnings + titles
        }
        // Every fourth assessment, starting with the second, is the Lowe's copy of a reading.
        let lowesAssessments: [TagAssessment] = everyAssessment.enumerated().filter { $0.offset % 4 == 1 }.map(\.element)
        let lowesWords: [String] = lowesAssessments.flatMap(everyWord)
        check("wording: Lowe's tags are never worded as pennies", lowesWords.first { $0.lowercased().contains("penny") } ?? "none", "none")
        check("wording: Lowe's tags get no Home Depot window", lowesWords.first { $0.contains("7 to 13") || $0.contains("Home Depot") } ?? "none", "none")
        let everyWordShown: [String] = everyAssessment.flatMap(everyWord)
        func isOrdinalOrDollarBottom(_ text: String) -> Bool {
            text.firstMatch(of: #/[Ww]eek \d/#) != nil || text.contains("$0.01") || text.contains("$0.02")
        }
        check("wording: no ordinal weeks, no dollar-style bottom price", everyWordShown.first(where: isOrdinalOrDollarBottom) ?? "none", "none")
        check("wording: nothing about staff", everyLine.filter { line in ["associate", "staff", "employee"].contains { line.lowercased().contains($0) } }.first ?? "none", "none")
        check("wording: US spelling", everyLine.filter { $0.lowercased().contains("colour") || $0.contains("recognised") }.first ?? "none", "none")
        check("wording: colour names", TagColor.allCases.map(\.displayName).filter { $0.lowercased().contains("colour") }.first ?? "none", "none")
        let kindNames = [TagKind.penny, .clearance, .promo, .regular, .unknown].map(\.displayName)
        check("wording: kind names", kindNames.joined(separator: " | "), "Penny tag | Clearance tag | Promo label | Regular label | Unrecognized tag")
        check("wording: the tag barcode warning", promoAssessment.warnings.first ?? "",
              "Don't scan this tag's barcode at self-checkout: it is the shelf tag's own code, not the product's UPC. Scan the UPC on the package (ends in 79620).")
        var oddEnding = TagReading(retailer: .homeDepot, capturedAt: now, color: .yellow, priceCents: 6101, wasCents: 12900,
                                   tagDate: now.addingTimeInterval(-10 * 86_400), sku: "1001234567")
        oddEnding.kind = TagRules.kind(of: oddEnding)
        let oddAssessment = TagRules.assess(oddEnding, now: now)
        check("a .01 ending is not a penny", "\(oddAssessment.kind.rawValue) \(oddAssessment.warnings.contains { $0.contains("ends in .01, but that is not a penny") })", "clearance true")
        var lowesEnding = TagReading(retailer: .lowes, capturedAt: now, priceCents: 102, wasCents: 1298, sku: "514261", hasWasMarker: true)
        lowesEnding.kind = TagRules.kind(of: lowesEnding)
        // $1.02 at Lowe's is ordinary clearance, and nothing is said about its ending.
        check("lowes: a .02 ending is ordinary clearance, with no warning", "\(lowesEnding.kind.rawValue) | \(TagRules.assess(lowesEnding, now: now).warnings.first { $0.contains(".02") || $0.contains("ends in") } ?? "none")",
              "clearance | none")
        check("lowes: no .01 warning", "\(TagRules.assess(TagReading(retailer: .lowes, capturedAt: now, priceCents: 6101, wasCents: 12900, sku: "514261"), now: now).warnings.contains { $0.contains("ends in") })", "false")
        check("a .01 ending does not set the stage", oddAssessment.stage.rawValue, "middle")

        // Lowe's gets the generic reading.
        func lowesTag(_ title: String, _ price: String, _ extra: [TagTextLine] = []) -> TagReading? {
            find([line(title, 0.1, 0.8, 0.6, 0.06), line(price, 0.1, 0.4, 0.5, 0.3), line("Item # 1234567", 0.1, 0.2, 0.3, 0.04)] + extra, [], aspect: 1.4, retailer: .lowes).first
        }
        let lowes = lowesTag("KOBALT 24-V DRILL", "$49.98", [line("Was $99.00", 0.65, 0.5, 0.25, 0.05), line("Model # KDD 524B-03", 0.5, 0.2, 0.4, 0.04)])
        check("lowes generic", describe(lowes), "clearance|4998|9900|nil|1234567|nil|-|KDD 524B-03|nil|nil|KOBALT 24-V DRILL")
        // Nothing Home Depot's price print needs is assumed of Lowe's.
        check("lowes: fused cents are not guessed", describe(lowesTag("KOBALT 24-V DRILL", "$4998")).prefix(15).description, "unknown|nil|nil")
        check("lowes: S is not $", describe(lowesTag("SHOP VAC FILTER", "S4000")).prefix(15).description, "unknown|nil|nil")
        check("lowes: thousands comma", describe(lowesTag("SAMSUNG 28 CU FT FRIDGE", "$1,299")).prefix(18).description, "unknown|129900|nil")
        // WASHER and WASP start with "WAS" and are not the marker.
        let washer = lowesTag("WASHER FLUID 1 GAL", "$3.98")
        check("lowes: WASHER is not WAS", "\(washer?.kind.rawValue ?? "nil") marker \(washer?.hasWasMarker ?? true) \(washer?.title ?? "nil")", "unknown marker false WASHER FLUID 1 GAL")
        let wasp = lowesTag("WASP & HORNET KILLER", "$4.98")
        check("lowes: WASP is not WAS", "\(wasp?.priceCents ?? -1) was \(wasp?.wasCents.map(String.init) ?? "nil") marker \(wasp?.hasWasMarker ?? true)", "498 was nil marker false")
        check("lowes: WAS as a word", ["Was $12.98", "WAS", "was: $5.00", "WASHER", "Wasp spray"].map { TagRules.startsWithWordWas($0) ? "y" : "n" }.joined(), "yyynn")
        // Lowe's bottom price is 2¢, as `PennyAnalyzer` has it for page prices. A tag there at
        // 5¢ is ordinary clearance; one at 2¢ is headed with Lowe's own words and its price.
        func lowesHeadline(_ price: String) -> String {
            guard let reading = lowesTag("KOBALT 24-V DRILL", price, [line("Was $99.00", 0.65, 0.5, 0.25, 0.05)]) else { return "no tag" }
            let assessment = TagRules.assess(reading, now: now)
            return "\(reading.kind.rawValue) | \(assessment.kind.rawValue) | \(assessment.headline) | \(assessment.stage.rawValue)"
        }
        check("lowes: 5¢ is not the bottom price", lowesHeadline("$0.05"), "clearance | clearance | Clearance tag | unknown")
        check("lowes: 2¢ headline", lowesHeadline("$0.02"), "penny | penny | Bottom-price tag (2¢) | penny")
        check("lowes: zero is not read as a price", lowesHeadline("$0.00"), "clearance | clearance | Clearance tag | unknown")
        if let two = lowesTag("KOBALT 24-V DRILL", "$0.02", [line("Was $99.00", 0.65, 0.5, 0.25, 0.05)]) {
            let assessment = TagRules.assess(two, now: now)
            check("lowes: 2¢ says what it means", assessment.points.first ?? "",
                  "Tag prints 2¢. Shoppers report that 2¢ is the bottom price at Lowe's, the mark of an item written off. A store may decline to sell it, and that is the store's call. Only the register confirms the price.")
            check("lowes: 2¢ price slot, name and no signal score", "\(assessment.price.text) | \(assessment.name) | \(assessment.signalChecks.count) checks, \(assessment.signals) met",
                  "Tag prints 2¢ | Bottom-price tag | 0 checks, 0 met")
        }
        // A Home Depot tag whose price box came back as zeros: clearance with the price unread.
        let zeroTag = pennyTag + [line("$000", 0.13, 0.40, 0.33, 0.30)]
        check("a zero price is an unread price, not a penny", describe(find(zeroTag, [], aspect: 1.5).first).prefix(19).description, "clearance|nil|42900")

        // Saved readings must load in later builds, and readings saved by earlier ones here: a
        // reading that will not decode takes the whole saved file with it.
        func decoded(_ change: (inout [String: Any]) -> Void) -> String {
            var reading = TagReading(retailer: .homeDepot, capturedAt: now, color: .yellow, colorConfidence: 1, priceCents: 3469, wasCents: 3855,
                                     sku: "1006605421", upc: "850032389129", lines: ["$3469"], hasWasMarker: true, smallPrintWasRead: true)
            reading.kind = TagRules.kind(of: reading)
            guard let data = try? JSONEncoder().encode(reading), var object = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return "encode failed" }
            change(&object)
            guard let changed = try? JSONSerialization.data(withJSONObject: object) else { return "rebuild failed" }
            guard let back = try? JSONDecoder().decode(TagReading.self, from: changed) else { return "decode failed" }
            return "\(back.kind.rawValue) \(back.color.rawValue) \(back.priceCents ?? -1) marker \(back.hasWasMarker) inferred \(back.priceIsInferred) small \(back.isSmallInPhoto) print \(back.smallPrintWasRead) same \(back == reading)"
        }
        check("codable: round trip", decoded { _ in }, "clearance yellow 3469 marker true inferred false small false print true same true")
        check("codable: the contract's fields only", decoded { object in
            for key in ["hasWasMarker", "priceIsInferred", "isSmallInPhoto", "smallPrintWasRead"] { object.removeValue(forKey: key) }
        }, "clearance yellow 3469 marker false inferred false small false print true same false")
        check("codable: saved before isSmallInPhoto existed", decoded { $0.removeValue(forKey: "isSmallInPhoto") },
              "clearance yellow 3469 marker true inferred false small false print true same true")
        check("codable: only what a reading cannot do without", decoded { object in
            object = object.filter { ["retailer", "capturedAt"].contains($0.key) }
        }, "unknown unknown -1 marker false inferred false small false print false same false")
        check("codable: a colour and kind from a newer build", decoded { object in
            object["color"] = "teal"
            object["kind"] = "rollback"
        }, "unknown unknown 3469 marker true inferred false small false print true same false")
        check("codable: no retailer is still an error", decoded { $0.removeValue(forKey: "retailer") }, "decode failed")
        // Readings as builds before this one saved them (the JSON is what `JSONEncoder` wrote):
        // a Lowe's tag at 5¢ filed as a penny, and a misread "$000" kept as a price of zero and
        // filed as a penny. Both still load, and come back as what today's rules make of them.
        func loaded(_ json: String) -> String {
            guard let back = try? JSONDecoder().decode(TagReading.self, from: Data(json.utf8)) else { return "decode failed" }
            return "\(back.retailer.rawValue) \(back.kind.rawValue) price \(back.priceCents.map(String.init) ?? "nil") was \(back.wasCents.map(String.init) ?? "nil") inferred \(back.priceIsInferred) sku \(back.sku ?? "nil") | \(TagRules.assess(back, now: now).headline)"
        }
        let savedHead = #""id":"6F1C1B5A-6E0B-4C56-9E0B-0C4E6C1D2A10","capturedAt":802000000,"color":"yellow","colorConfidence":0.94,"saysClearance":false,"lines":["WAS"],"hasWasMarker":true,"isSmallInPhoto":false,"smallPrintWasRead":true,"wasCents":1298,"sku":"514261""#
        check("old file: a Lowe's 5¢ penny loads as clearance", loaded("{\(savedHead),\"retailer\":\"lowes\",\"kind\":\"penny\",\"priceCents\":5,\"priceIsInferred\":false}"),
              "lowes clearance price 5 was 1298 inferred false sku 514261 | Clearance tag")
        check("old file: a Lowe's 2¢ penny stays one", loaded("{\(savedHead),\"retailer\":\"lowes\",\"kind\":\"penny\",\"priceCents\":2,\"priceIsInferred\":false}"),
              "lowes penny price 2 was 1298 inferred false sku 514261 | Bottom-price tag (2¢)")
        check("old file: a zero-cent penny loads with the price unread", loaded("{\(savedHead),\"retailer\":\"homeDepot\",\"kind\":\"penny\",\"priceCents\":0,\"priceIsInferred\":false}"),
              "homeDepot clearance price nil was 1298 inferred false sku 514261 | Clearance tag")
        check("old file: an inferred penny stays inferred", loaded("{\(savedHead),\"retailer\":\"homeDepot\",\"kind\":\"penny\",\"priceCents\":1,\"priceIsInferred\":true}"),
              "homeDepot penny price 1 was 1298 inferred true sku 514261 | Looks like a penny tag")
        check("old file: a WAS amount of zero loads as a WAS marker with no amount", loaded("{\(savedHead.replacingOccurrences(of: "\"wasCents\":1298", with: "\"wasCents\":0").replacingOccurrences(of: "\"hasWasMarker\":true", with: "\"hasWasMarker\":false")),\"retailer\":\"homeDepot\",\"kind\":\"clearance\",\"priceCents\":500,\"priceIsInferred\":false}"),
              "homeDepot clearance price 500 was nil inferred false sku 514261 | Clearance tag")
        // A reading from the first builds, before the WAS marker, inferred-price and small-print
        // fields existed, still loads; and so does one that holds nothing but the two required fields.
        check("old file: a reading without the newer fields", loaded(#"{"retailer":"homeDepot","capturedAt":802000000,"color":"yellow","colorConfidence":0.9,"priceCents":1,"wasCents":42900,"sku":"728081","saysClearance":false,"lines":[],"kind":"penny"}"#),
              "homeDepot penny price 1 was 42900 inferred false sku 728081 | Penny tag (1¢)")
        check("old file: the two required fields alone", loaded(#"{"retailer":"lowes","capturedAt":802000000}"#),
              "lowes unknown price nil was nil inferred false sku nil | Tag not fully read")
        // A price of zero built in code never reaches a price history either.
        let zeroBuilt = TagReading(retailer: .homeDepot, capturedAt: now, priceCents: 0, wasCents: 1298, sku: "514261", hasWasMarker: true).forPriceHistory
        check("price history: a zero price is left out", "\(zeroBuilt.priceCents.map(String.init) ?? "nil") \(zeroBuilt.kind.rawValue)", "nil clearance")
        // A date a day or two ahead (the reader accepts up to three) is not worded as "today".
        func datedAhead(_ days: Int) -> String {
            var reading = TagReading(retailer: .homeDepot, capturedAt: now, priceCents: 2500, wasCents: 2998,
                                     tagDate: now.addingTimeInterval(Double(days) * 86_400), sku: "1001234567", hasWasMarker: true)
            reading.kind = TagRules.kind(of: reading)
            let assessment = TagRules.assess(reading, now: now)
            return "\(assessment.stage.rawValue) | \(assessment.points.first?.split(separator: ".").first.map(String.init)?.split(separator: ",").last.map { $0.trimmingCharacters(in: .whitespaces) } ?? "")"
        }
        check("a date two days ahead", datedAhead(2), "early | 2 days from now")
        check("a date one day ahead", datedAhead(1), "early | 1 day from now")
        check("today's date", datedAhead(0), "early | today")
        // The copy kept in an item's history (inferred mark, no price) loads back as it was saved.
        check("codable: the price-history copy round trips", {
            let copy = TagReading(retailer: .homeDepot, capturedAt: now, priceCents: 1, wasCents: 1298, sku: "514261", hasWasMarker: true, priceIsInferred: true).forPriceHistory
            guard let data = try? JSONEncoder().encode(copy), let back = try? JSONDecoder().decode(TagReading.self, from: data) else { return "failed" }
            return "\(back == copy) price \(back.priceCents.map(String.init) ?? "nil") inferred \(back.priceIsInferred) \(back.kind.rawValue)"
        }(), "true price nil inferred true clearance")

        // Paper colours that cannot be told apart get a name below the 0.6 the kind rule trusts.
        func colour(hue: Double, saturation: Double, value: Double = 0.85) -> String {
            // HSV to RGB for hues from red to green, which is all these checks use.
            let low = value * (1 - saturation)
            let rgb = hue <= 60 ? [value, low + (value - low) * hue / 60, low] : [low + (value - low) * (120 - hue) / 60, value, low]
            let verdict = TagAnalyzer.classify(rgb: rgb)
            return "\(verdict.color.rawValue) \(verdict.confidence >= TagRules.minColourConfidence ? "trusted" : "unsure")"
        }
        check("colour: tag yellow", colour(hue: 53, saturation: 0.98), "yellow trusted")
        check("colour: tag yellow in warm light", colour(hue: 48, saturation: 0.94), "yellow trusted")
        check("colour: tag yellow, dim", colour(hue: 53, saturation: 0.9, value: 0.27), "yellow trusted")
        check("colour: white paper", colour(hue: 0, saturation: 0.02), "white trusted")
        check("colour: white under tungsten light", colour(hue: 47, saturation: 0.55), "yellow unsure")
        check("colour: white under warm light", colour(hue: 48, saturation: 0.25), "white unsure")
        check("colour: yellow washed out by haze", colour(hue: 50, saturation: 0.23), "white unsure")
        check("colour: yellow washed out further", colour(hue: 50, saturation: 0.17), "white unsure")
        check("colour: glare-washed yellow", colour(hue: 57, saturation: 0.52), "yellow unsure")
        check("colour: yellow under sodium light", colour(hue: 37, saturation: 0.97), "orange unsure")
        check("colour: white under sodium light", colour(hue: 34, saturation: 0.70), "orange unsure")
        check("colour: on the yellow and orange line", colour(hue: 42, saturation: 0.95), "yellow unsure")
        check("colour: saturated orange", colour(hue: 25, saturation: 0.9), "orange trusted")
        let coolWhite = TagAnalyzer.classify(rgb: [0.73, 0.76, 0.84])
        check("colour: white with a cool tint", "\(coolWhite.color.rawValue) \(coolWhite.confidence)", "white 0.95")

        // Nothing tag-like in the photo.
        check("stray text is not a tag", "\(find([line("hanical Time Switch", 0.0, 0.06, 0.40, 0.032), line("LEVIT", 0.10, 0.14, 0.25, 0.029)], [], aspect: 1).count)", "0")
        return results
    }
}
#endif
