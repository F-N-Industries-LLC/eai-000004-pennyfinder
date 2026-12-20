import CoreGraphics
import Foundation

/// Pure rules that turn the text and barcodes found in a photo into shelf-tag readings, and a
/// reading into a plain-language assessment. No camera, no pixels: everything here can be
/// checked with a table of inputs and expected outputs.
///
/// What the rules know about a Home Depot shelf tag (from the PennyCentral guide and from
/// reading real tags):
/// - Layout, top to bottom: a black banner with the item name; the price in big print on the
///   left; on clearance tags a "WAS" marker with the old price under it on the right, then a
///   date; the SKU as 1234-567-890; the tag's own barcode; the package UPC digits along the
///   bottom (newer clearance tags print the word CLEARANCE just left of them); and in the
///   bottom-left corner a model/part line over an AISLE / BAY locator.
/// - A real clearance tag carries a DATE and a WAS price; regular and promo labels have neither,
///   even when they are yellow. Clearance sometimes prints on white paper.
/// - The price's cents are printed as a superscript with no decimal point, so the text reader
///   returns "$3469" for $34.69.
/// - A penny tag shows a big "1¢" drawing instead of a dollar price. The text reader cannot
///   read that drawing; see `pennyFromLayout` for how it is recognised.
/// - The tag's barcode is Code 128 holding "9807" + the SKU, so it gives the SKU even when the
///   printed digits were misread. It is not the package UPC.
nonisolated enum TagRules {
    /// One tag found in a photo, with the geometry the photo steps need afterwards.
    struct FoundTag: Sendable {
        var reading: TagReading
        /// Estimated outline of the tag (Vision-normalized, origin bottom-left).
        var rect: CGRect
        /// Boxes of the text lines that belong to the tag, for sampling the paper around them.
        var textBoxes: [CGRect]
        /// The outline was measured from the SKU line or barcode, not just guessed from the text.
        var hasOutline: Bool
        /// A field looked garbled or missing; a closer second read of this tag may fix it.
        var needsCloserLook: Bool
        /// Where a dollar price would be printed if this penny-layout tag were not a penny:
        /// the paper to the right of the "1¢" drawing. Nil unless the price was inferred.
        var pennyCheckArea: CGRect?
        /// The tag's own barcode, kept so a second read can reuse it.
        var barcodeBox: CGRect?
        /// Something that looks like a price sits in the price area but could not be read.
        /// A tag like that is never called a penny by layout.
        var sawUnreadPrice: Bool
        /// Whatever was printed under the WAS marker in this read, clean or not. A second read
        /// that shows different digits there is a reason to doubt the first.
        var wasPrint: String?
        /// Reads of this tag disagreed about the WAS price, so more reads will not settle it.
        var wasIsContested = false
        /// The SKU line and the first line of the title, kept for measuring the tag's
        /// proportions when the photo's are not known.
        var skuBox: CGRect?
        var titleBox: CGRect?
    }

    // MARK: Entry points

    /// One reading per tag found, most prominent first. Colour is left `.unknown`: it needs pixels.
    ///
    /// `aspect` is the photo's width divided by its height. The boxes are normalized per axis,
    /// so a tag's outline cannot be drawn without it. Pass it whenever it is known. Left nil,
    /// it is measured from the tags themselves (see `estimatedAspect`); if nothing in the photo
    /// allows that, everything read is taken as one tag with no outline, which gives up telling
    /// tags apart and the penny rule rather than guess at a shape.
    ///
    /// This is a single read. `TagAnalyzer.analyze` reads each tag several times and keeps only
    /// what the reads agree on, so prefer it whenever there is a photo to read.
    static func readings(lines: [TagTextLine], barcodes: [(payload: String, box: CGRect)],
                         retailer: Retailer, now: Date, aspect: CGFloat? = nil) -> [TagReading] {
        if let aspect, aspect > 0, aspect.isFinite {
            return find(lines: lines, barcodes: barcodes, retailer: retailer, now: now, aspect: aspect).map(\.reading)
        }
        switch retailer {
        case .lowes:
            // The generic reading takes no account of shape.
            return find(lines: lines, barcodes: barcodes, retailer: retailer, now: now, aspect: 1).map(\.reading)
        case .homeDepot:
            if let measured = estimatedAspect(lines: lines, barcodes: barcodes, now: now) {
                return find(lines: lines, barcodes: barcodes, retailer: retailer, now: now, aspect: measured).map(\.reading)
            }
            let lines = lines.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
            return readUnanchored(lines: lines, now: now, aspect: nil).map { [$0.reading] } ?? []
        }
    }

    /// The photo's width divided by its height, worked out from Home Depot tags in it, or nil
    /// when nothing in the photo has a known shape.
    ///
    /// Three things on a tag have fixed proportions: the tag's own barcode, the SKU line's
    /// lettering, and the distance from the SKU line up to the title, which is a fixed share of
    /// the tag's height while the SKU line is a fixed share of its width. The first two give a
    /// rough figure (the lettering within about 15%); the third, measured on the tags that rough
    /// figure finds, gives one within about 5%, which is as close as an outline needs.
    static func estimatedAspect(lines: [TagTextLine], barcodes: [(payload: String, box: CGRect)], now: Date) -> CGFloat? {
        let lines = lines.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        func median(_ values: [CGFloat]) -> CGFloat? {
            let sorted = values.filter { $0.isFinite && $0 > 0 }.sorted()
            guard !sorted.isEmpty else { return nil }
            return sorted.count.isMultiple(of: 2) ? (sorted[sorted.count / 2 - 1] + sorted[sorted.count / 2]) / 2 : sorted[sorted.count / 2]
        }
        // A barcode reported as a thin scan line says nothing about shape.
        let fromBarcodes = barcodes.filter { BarcodeNormalizer.shelfTagSKU($0.payload) != nil }.map(\.box)
            .filter { $0.width > 0 && $0.height > $0.width * 0.08 }
            .map { Shape.barcodeShape * $0.height / $0.width }
        let fromLettering = lines.filter { strictSKU($0.text) != nil && $0.box.width > 0 }
            .map { Shape.skuLineShape * $0.box.height / $0.box.width }
        guard let rough = median(fromBarcodes.isEmpty ? fromLettering : fromBarcodes), rough > 0.2, rough < 5 else { return nil }

        // Outlines drawn a little tall, so that a low first figure still takes in the titles.
        let found = findHomeDepot(lines: lines, barcodes: barcodes, now: now, aspect: rough * 1.12)
        let fromTitles = found.compactMap { tag -> CGFloat? in
            guard let sku = tag.skuBox, let title = tag.titleBox, sku.width > 0 else { return nil }
            let measured = Shape.aspect * ((title.midY - sku.midY) / Shape.titleAboveSKU) / (Shape.width * sku.width)
            // A title that puts the figure far from the rough one is some other text.
            return measured > rough * 0.75 && measured < rough * 1.3 ? measured : nil
        }
        return median(fromBarcodes + fromTitles) ?? rough
    }

    /// As `readings`, keeping each tag's geometry. `aspect` is the photo's width divided by its
    /// height; the boxes are normalized per axis, so a tag's proportions need it.
    static func find(lines: [TagTextLine], barcodes: [(payload: String, box: CGRect)],
                     retailer: Retailer, now: Date, aspect: CGFloat) -> [FoundTag] {
        let lines = lines.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        switch retailer {
        case .homeDepot:
            return findHomeDepot(lines: lines, barcodes: barcodes, now: now, aspect: aspect)
        case .lowes:
            guard let tag = readGeneric(lines: lines, barcodes: barcodes, now: now) else { return [] }
            return [tag]
        }
    }

    /// Reads one Home Depot tag whose outline is already known (used for the closer second read).
    static func readHomeDepotTag(lines: [TagTextLine], barcode: (payload: String, box: CGRect)?,
                                 rect: CGRect, now: Date, aspect: CGFloat) -> FoundTag {
        let inside = lines.filter { rect.contains(CGPoint(x: $0.box.midX, y: $0.box.midY)) }
        let skuLine = inside.first { strictSKU($0.text) != nil } ?? inside.first { looksLikeGarbledSKU($0.text) }
        var anchor = Anchor(skuLine: skuLine, barcode: barcode, rect: rect, hasOutline: true)
        if skuLine == nil, barcode == nil {
            // Nothing to measure from in this read: the SKU line is where the outline puts it.
            anchor.estimatedSKUMidY = rect.minY + rect.height * (Shape.slack + Shape.skuHeight) / (1 + 2 * Shape.slack)
        }
        return readHomeDepot(anchor, lines: inside, now: now, aspect: aspect)
    }

    // MARK: Kind

    /// The retailer's bottom price. A Home Depot penny is $0.01 in total. Lowe's has no penny:
    /// shoppers report written-off items ringing up at exactly $0.02 there. The same figures as
    /// `PennyAnalyzer.pennyRangeCents`, which is the rule for page prices; the `tagrules`
    /// self-test fails if the two ever differ.
    static func pennyRangeCents(for retailer: Retailer) -> Int {
        switch retailer {
        case .homeDepot: 1
        case .lowes: 2
        }
    }

    /// True for a price at exactly the retailer's bottom price: 1¢ at Home Depot, 2¢ at
    /// Lowe's. 1¢ at Lowe's is not its bottom price. Nothing costs zero: a price of zero
    /// cents is a garbled read (or a page that showed no price), never the bottom price.
    static func isBottomPrice(_ cents: Int?, for retailer: Retailer) -> Bool {
        guard let cents else { return false }
        return cents == pennyRangeCents(for: retailer)
    }

    /// Below this confidence the paper colour is not used to name a label. White paper under
    /// very warm light measured as weak yellow at 0.53; real yellow tags measured 0.94 and up
    /// in every light tried but one glare-washed tag under strongly blue light.
    static let minColourConfidence = 0.6

    /// Classifies a reading by what is printed on it. Colour only matters when there are no
    /// clearance marks: it separates a yellow promo label from a white regular one.
    static func kind(of reading: TagReading) -> TagKind {
        if reading.hasClearanceMarks {
            return isBottomPrice(reading.priceCents, for: reading.retailer) ? .penny : .clearance
        }
        // A date with no WAS price and no CLEARANCE word is half of what a clearance tag
        // carries: too much to call the label regular, too little to call it clearance.
        guard reading.tagDate == nil else { return .unknown }
        guard showsNoClearanceMarks(reading) else { return .unknown }
        guard reading.colorConfidence >= minColourConfidence else { return .unknown }
        switch reading.color {
        case .yellow: return .promo
        case .white: return .regular
        default: return .unknown
        }
    }

    /// True when the tag was read well enough to say that it carries no clearance marks.
    ///
    /// Calling a label "not clearance" needs proof, not just absence: its price, its number, and
    /// evidence that the small print was legible (the UPC digits, or the AISLE / BAY header).
    /// The date and the WAS marker are among the smallest print on a tag, and a slightly blurred
    /// photo of a real clearance tag still gives up its big price and, through the barcode, its
    /// SKU. Without the small print, marks that were merely missed must not read as "promo".
    static func showsNoClearanceMarks(_ reading: TagReading) -> Bool {
        !reading.hasClearanceMarks && reading.tagDate == nil && reading.priceCents != nil && reading.isUsable
            && (reading.smallPrintWasRead || reading.upc != nil)
    }

    // MARK: Stage and assessment

    /// The guide's rough stages, which are Home Depot's. By age: a fresh tag is early, three
    /// weeks after the tag date is middle, and 7 to 13 weeks after it (days 49 to 91) is late.
    /// By depth: about 10–25% off is early, 30–50% middle, 60–90% late.
    static let middleStageDays = 21
    static let lateStageDays = 49
    /// Thirteen weeks after the tag date: from this day on the late window has passed.
    static let overdueDays = 91
    static let middleStagePercent = 30
    static let lateStagePercent = 60

    /// Where the item sits in the markdown run. The tag date is read first, then the WAS gap;
    /// the later of the two wins, because either an old date or a deep cut is enough to say
    /// "late". Price endings play no part. A price at the retailer's bottom price is the last
    /// stage whatever else is known; a price of zero is no price at all.
    static func stage(percentOff: Int?, daysSinceTagDate: Int?, priceCents: Int?, retailer: Retailer = .homeDepot) -> MarkdownStage {
        if isBottomPrice(priceCents, for: retailer) { return .penny }
        var stage = MarkdownStage.unknown
        if let days = daysSinceTagDate, days >= 0 {
            stage = days >= lateStageDays ? .late : days >= middleStageDays ? .middle : .early
        }
        if let percent = percentOff, percent > 0 {
            let byDepth: MarkdownStage = percent >= lateStagePercent ? .late : percent >= middleStagePercent ? .middle : .early
            stage = max(stage, byDepth)
        }
        return stage
    }

    /// What the reader is built for, said wherever a reading came up short. The store listing
    /// describes the reader in the same words.
    static let readerScope = "The tag reader knows Home Depot's shelf tag layout best. On any other tag it looks for a price, a WAS price and an item number, and it may read little or nothing."

    /// How a Lowe's tag is read, said on every Lowe's tag result.
    static let lowesReadNote = "Lowe's tags are read without a layout: the reader takes the largest price, a WAS price when one is marked, and the item number. Check each against the tag."

    static func assess(_ reading: TagReading, now: Date) -> TagAssessment {
        let isHomeDepot = switch reading.retailer {
        case .homeDepot: true
        case .lowes: false
        }
        let bottom = pennyRangeCents(for: reading.retailer)
        // A price that was only worked out from the tag's layout was not read. The tag is
        // judged as it stands without it: by the marks that were read.
        let judged = reading.priceIsInferred ? reading.forPriceHistory : reading
        let kind = kind(of: judged)
        // Only Home Depot prints a penny tag, and only its reader works a price out.
        let looksLikePenny = reading.priceIsInferred && kind == .clearance && isHomeDepot
        let readPrice = judged.priceCents.flatMap { $0 > 0 ? $0 : nil }
        let isBottom = isBottomPrice(readPrice, for: reading.retailer)
        // A percentage beside a bottom price says nothing, and nothing with a price is 100%
        // off: a few cents against a WAS price rounds to it, and is said as 99%.
        let percent = isBottom ? nil : judged.percentOff.map { min($0, 99) }
        let days = reading.tagDate.flatMap { daysBetween($0, now) }
        // A date a few days ahead is accepted when a tag is read (`tagDate(in:now:)`), and
        // `daysBetween` never goes below zero: such a date is not worded as "today".
        let ahead = reading.tagDate.flatMap { daysBetween(now, $0) } ?? 0
        let isClearance = kind == .clearance || kind == .penny
        // The stages, by date and by depth, are the guide's to Home Depot's markdowns. A
        // Lowe's clearance tag is given no stage: it gets its age and what it prints. A date
        // that is still ahead says nothing about how far along the markdown is.
        let stage: MarkdownStage = switch kind {
        case .penny: .penny
        case .clearance: isHomeDepot ? stage(percentOff: percent, daysSinceTagDate: ahead > 0 ? nil : days, priceCents: nil) : .unknown
        default: .unknown
        }

        var points: [String] = []
        var warnings: [String] = []

        // 1. The price box, when it is the whole story.
        if looksLikePenny {
            // An inference, said as one: nothing was read in the price box.
            points.append("No dollar price was read in the price box, and the unit sits where a penny tag prints it, under the 1¢ mark. That is the layout of a penny tag, not a price that was read.")
        } else if kind == .penny, let price = readPrice {
            points.append(isHomeDepot
                ? "Tag prints \(price)¢. Only the register confirms that price."
                : "Tag prints \(price)¢. Shoppers report that \(bottom)¢ is the bottom price at Lowe's, the mark of an item written off. A store may decline to sell it, and that is the store's call. Only the register confirms the price.")
        }

        // 2. The date: the most trusted mark.
        if let date = reading.tagDate, let days {
            let stamp = ahead > 0
                ? "Dated \(shortDate(date)), \(ahead) day\(ahead == 1 ? "" : "s") from now."
                : "Dated \(shortDate(date)), \(isClearance ? age(days) : daysAgo(days))."
            if !isClearance {
                points.append("\(stamp) But no WAS price and no CLEARANCE word were read, and a clearance tag carries a date and a WAS price together. Retake the photo closer to be sure.")
            } else if !isHomeDepot || kind == .penny || ahead > 0 {
                // Lowe's publishes no pattern: how long the tag has been up, and no more.
                points.append(stamp)
            } else if days >= overdueDays {
                points.append("\(stamp) PennyCentral's guide puts Home Depot's late markdowns 7 to 13 weeks after the tag date, and those 13 weeks have passed. The item may ring up lower than the tag says, or it may be gone.")
            } else if days >= lateStageDays {
                points.append("\(stamp) That is inside the 7 to 13 weeks after the tag date, where PennyCentral's guide puts Home Depot's late markdowns.")
            } else if days >= middleStageDays {
                points.append("\(stamp) PennyCentral's guide puts Home Depot's late markdowns 7 to 13 weeks after the tag date, so deeper cuts may still be ahead.")
            } else {
                points.append("\(stamp) A recent markdown. PennyCentral's guide puts Home Depot's late markdowns 7 to 13 weeks after the tag date.")
            }
        } else if isClearance, isHomeDepot {
            points.append("No date was read. The date is the most telling mark on a clearance tag; retake the photo closer to get it.")
        }

        // 3. The WAS gap.
        if let was = reading.wasCents {
            if kind == .penny {
                points.append("Was \(money(was)).")
            } else if let price = readPrice, let percent {
                // The depth bands are the Home Depot guide's.
                let depth = !isHomeDepot ? ""
                    : percent >= lateStagePercent ? ". PennyCentral's guide calls 60 to 90% off a late markdown"
                    : percent >= middleStagePercent ? ". PennyCentral's guide calls 30 to 50% off a middle markdown"
                    : ". PennyCentral's guide calls 10 to 25% off an early markdown, usually too shallow to chase"
                points.append("\(money(price)), was \(money(was)): \(percent)% off\(depth).")
            } else if readPrice == nil {
                points.append("Was \(money(was)), but the current price was not read.")
            } else {
                points.append("Was \(money(was)).")
            }
        } else if reading.hasWasMarker {
            points.append("There is a WAS price, but its amount was not read.")
        } else if isClearance, isHomeDepot {
            points.append("No WAS price was read.")
        }

        // 4. What makes it clearance (or not), and the paper color.
        switch kind {
        case .penny, .clearance:
            if reading.saysClearance {
                points.append(isHomeDepot ? "Prints the word CLEARANCE beside the UPC digits, as newer tags do." : "Prints the word CLEARANCE.")
            } else if isHomeDepot, reading.tagDate != nil, reading.wasCents != nil {
                points.append("No CLEARANCE word, which is normal for older tags: the date and WAS price are what count.")
            }
            switch reading.color {
            case .white:
                points.append("Printed on white paper. Stores use white stock when yellow runs out; with these marks it is still clearance.")
            case .yellow, .unknown:
                break
            default:
                points.append("\(reading.color.displayName) paper. Color does not decide it; the marks above do.")
            }
        case .promo:
            points.append("No date and no WAS price, the two marks every clearance tag carries.")
            points.append("Yellow paper alone proves nothing: regular and promo labels print on yellow too.")
            if let price = readPrice { points.append("Shelf price \(money(price)).") }
        case .regular:
            points.append("White paper with no date, no WAS price and no CLEARANCE word: a regular price label.")
            if let price = readPrice { points.append("Shelf price \(money(price)).") }
        case .unknown:
            if reading.tagDate != nil {
                // Said with the date, above.
            } else if showsNoClearanceMarks(judged) {
                points.append("No date, no WAS price and no CLEARANCE word were read, so nothing marks this as clearance.")
                if reading.color == .unknown {
                    points.append("The paper color was not read.")
                } else if reading.colorConfidence < minColourConfidence {
                    points.append("The paper color is hard to tell in this light.")
                }
            } else if readPrice != nil {
                points.append("The price was read but the small print was not, so a date or a WAS price may have been missed. Retake the photo closer and straight on.")
            } else {
                points.append("Too little of the tag was read to judge it. Retake the photo closer and straight on.")
            }
        }

        // 5. The locator.
        if let location = reading.locationInStore {
            points.append("Home spot: \(location). Missed stock often sits there, on the overhead shelves or a bay over.")
        }

        // Warnings.
        if isHomeDepot {
            let ending = reading.upc.map { " (ends in \($0.suffix(5)))" } ?? ""
            warnings.append("Don't scan this tag's barcode at self-checkout: it is the shelf tag's own code, not the product's UPC. Scan the UPC on the package\(ending).")
        } else {
            warnings.append("At the register, scan the barcode on the package rather than the shelf tag.")
        }
        if isHomeDepot, let price = readPrice, price > bottom, price % 100 == bottom {
            warnings.append("\(money(price)) ends in .01, but that is not a penny. A penny is 1¢ in total.")
        }
        if looksLikePenny {
            warnings.append("The 1¢ mark is a drawing the camera cannot read as text, so no price was read from this tag: 1¢ is what its layout suggests. Check the price box with your own eyes.")
        }
        if isClearance {
            warnings.append("A tag shows the price on the day it was printed. Only a scan of the package proves today's price.")
        }
        if reading.isSmallInPhoto {
            warnings.append("This tag is small in the photo, so its prices are less certain. Fill the frame with one tag for a sure read.")
        }
        if !reading.isUsable {
            warnings.append("No SKU or UPC was read, so this tag can't be looked up. Retake the photo closer.")
        }

        // Signals the tag itself contributes. The seven-week mark and the 60% band are from
        // the guide to Home Depot's markdowns, so only a Home Depot tag is scored on them:
        // a Lowe's tag gets its age and what it prints, and no score.
        var checks: [TagSignal] = []
        if isHomeDepot {
            checks = [
                TagSignal(title: "Carries clearance marks", met: isClearance),
                TagSignal(title: "Dated 7 weeks ago or more", met: isClearance && ahead == 0 && (days ?? 0) >= lateStageDays),
                TagSignal(title: "60% off or more, or the tag prints \(bottom)¢",
                          met: isClearance && (kind == .penny || (percent ?? 0) >= lateStagePercent)),
            ]
        }

        let headline: String = switch kind {
        case .penny: bottomPriceHeadline(judged)
        case .clearance: looksLikePenny ? bottomPriceHeadline(reading)
            : stage == .unknown ? "Clearance tag" : "Clearance tag · \(stage.label.lowercased())"
        case .promo: "Yellow label, not clearance"
        case .regular: "Regular price label, not clearance"
        case .unknown: reading.tagDate != nil ? "Possible clearance tag"
            : showsNoClearanceMarks(judged) ? "No clearance marks found" : "Tag not fully read"
        }

        // The price slot, and what to say under it when it is not an ordinary price.
        let price: TagPriceLine = readPrice.map { isBottom ? .printsBottom(cents: $0) : .read(cents: $0) } ?? .notRead
        let priceCaution: String? = looksLikePenny
            ? "The tag is laid out like a penny tag, but no price was read from it. Check the price box on the tag. Only the register confirms a price."
            : isBottom ? "That is what the tag prints. Only the register confirms it: scan the UPC on the package." : nil

        // How long the tag has been up, in days and full weeks.
        var ageText: String?
        var windowNote: String?
        if let date = reading.tagDate, let days {
            if ahead > 0 {
                ageText = "\(ahead) day\(ahead == 1 ? "" : "s") from now. Check the date."
            } else {
                ageText = isClearance && days > 0 ? "\(daysAgo(days)) · \(weeksOnClearance(days))" : daysAgo(days)
                if isClearance, isHomeDepot, kind != .penny { windowNote = lateWindowNote(tagDate: date, days: days) }
            }
        }
        var stageNote: String?
        if isHomeDepot, stage != .unknown {
            stageNote = kind == .penny
                ? "The tag prints \(bottom)¢, the last stage. The stages are a rough guide, not a schedule."
                : "This tag reads as: \(stage.label.lowercased()). The stages are a rough guide, not a schedule."
                    + (readPrice == nil ? " The price was not read, so this comes from the tag date alone." : "")
        }

        let fields = fields(of: reading, readPrice: readPrice)
        return TagAssessment(
            kind: kind, looksLikePenny: looksLikePenny, stage: stage, percentOff: percent, daysSinceTagDate: days,
            headline: headline, name: looksLikePenny ? headline : kindName(kind, for: reading.retailer),
            price: price, priceCaution: priceCaution, age: ageText, windowNote: windowNote, stageNote: stageNote,
            points: points, warnings: warnings, signals: checks.count(where: \.met), signalChecks: checks,
            fieldsRead: fields.read, fieldsNotRead: fields.notRead
        )
    }

    /// The printed fields the reader looks for on a tag of this retailer, split into the ones
    /// this reading holds and the ones it does not. Aisle and bay are Home Depot's.
    private static func fields(of reading: TagReading, readPrice: Int?) -> (read: [String], notRead: [String]) {
        var all: [(String, Bool)] = [
            ("item name", reading.title != nil),
            ("price", readPrice != nil),
            ("WAS price", reading.wasCents != nil),
            ("date", reading.tagDate != nil),
        ]
        switch reading.retailer {
        case .homeDepot:
            all += [("SKU", reading.sku != nil), ("UPC", reading.upc != nil), ("aisle and bay", reading.aisle != nil)]
        case .lowes:
            all += [("item number", reading.sku != nil), ("UPC", reading.upc != nil)]
        }
        return (all.filter(\.1).map(\.0), all.filter { !$0.1 }.map(\.0))
    }

    /// Where a Home Depot tag date puts the item against the 7 to 13 weeks after it (days 49
    /// to 91), with the two dates. Arithmetic on the tag date only; what the window means is
    /// said, with its source, in the assessment's points.
    static func lateWindowNote(tagDate: Date, days: Int) -> String? {
        let start = calendar.startOfDay(for: tagDate)
        guard let opens = calendar.date(byAdding: .day, value: lateStageDays, to: start),
              let closes = calendar.date(byAdding: .day, value: overdueDays, to: start) else { return nil }
        if days >= overdueDays {
            return "The 7 to 13 weeks after the tag date ended \(shortDate(closes))."
        }
        let span = "\(shortDate(opens)) to \(shortDate(closes))"
        return days >= lateStageDays
            ? "Inside the 7 to 13 weeks after the tag date: \(span)."
            : "The 7 to 13 weeks after the tag date run \(span)."
    }

    /// The headline of a tag priced at the retailer's bottom price, built from that retailer's
    /// own words and the price the tag carries:
    /// - Home Depot, 1¢ read from the print: "Penny tag (1¢)".
    /// - Home Depot, 1¢ only worked out from the layout: "Looks like a penny tag". No price is
    ///   named, because none was read.
    /// - Lowe's, which has no penny: "Bottom-price tag (2¢)", with whatever the tag prints.
    static func bottomPriceHeadline(_ reading: TagReading) -> String {
        let name = kindName(.penny, for: reading.retailer)
        guard let price = reading.priceCents, !reading.priceIsInferred else {
            return "Looks like a \(name.lowercased())"
        }
        return "\(name) (\(money(price)))"
    }

    /// What a kind of tag is called at a retailer. Only the bottom-price tag differs: "Penny
    /// tag" at Home Depot, "Bottom-price tag" at Lowe's, where the bottom price is 2¢.
    static func kindName(_ kind: TagKind, for retailer: Retailer) -> String {
        switch (kind, retailer) {
        case (.penny, .lowes): "Bottom-price tag"
        default: kind.displayName
        }
    }

    // MARK: Home Depot: finding the tags

    /// Proportions of a Home Depot shelf tag, measured on real tags in units of the printed
    /// SKU line's width (the one thing every tag has, in one fixed size).
    private enum Shape {
        /// Tag width, in SKU-line widths.
        static let width: CGFloat = 3.05
        /// How far the tag's right edge lies beyond the SKU line's right edge.
        static let rightOfSKU: CGFloat = 0.33
        /// The barcode is this many SKU-line widths wide and ends where the SKU line ends.
        static let barcodeWidth: CGFloat = 1.55
        /// Tag width divided by tag height.
        static let aspect: CGFloat = 1.46
        /// The SKU line's centre sits this far up the tag (0 = bottom edge).
        static let skuHeight: CGFloat = 0.24
        /// Slack around the estimate, as a fraction of the tag's size.
        static let slack: CGFloat = 0.04
        /// The UPC digits line, in SKU-line widths, without and with the word CLEARANCE before it.
        static let upcWidth: CGFloat = 0.86
        static let upcWidthWithWord: CGFloat = 1.56
        /// How far below the SKU line the UPC digits sit, as a fraction of the tag's height.
        static let upcBelowSKU: CGFloat = 0.2
        /// How far above the SKU line the first line of the title sits, as a fraction of the
        /// tag's height (0.59–0.63 on the tags measured).
        static let titleAboveSKU: CGFloat = 0.615
        /// Width over height of the tag's barcode (4.6–4.9 measured) and of the SKU line's
        /// lettering (6.8–8.2: the reader's boxes are looser than the barcode detector's).
        static let barcodeShape: CGFloat = 4.8
        static let skuLineShape: CGFloat = 7.0
        /// The title banner begins this far up the tag; the price area lies below it.
        static let bannerFloor: CGFloat = 0.7
        /// The date is printed in the right half of the tag, within this share of the tag's
        /// height above the SKU line (0.05–0.08 measured).
        static let dateAboveSKU: CGFloat = 0.2
        static let dateLeftEdge: CGFloat = 0.45
    }

    private struct Anchor {
        var skuLine: TagTextLine?
        var barcode: (payload: String, box: CGRect)?
        var rect: CGRect
        var hasOutline: Bool
        /// The UPC digits line, when it is all that marks the tag.
        var upcLine: TagTextLine?
        /// Where the SKU line should be, worked out from the UPC line.
        var estimatedSKUMidY: CGFloat?

        /// The height of the SKU line's centre.
        var skuMidY: CGFloat? {
            if let skuLine { return skuLine.box.midY }
            if let barcode { return barcode.box.maxY + barcode.box.height * 0.1 }
            return estimatedSKUMidY
        }
    }

    private static func findHomeDepot(lines: [TagTextLine], barcodes: [(payload: String, box: CGRect)],
                                      now: Date, aspect: CGFloat) -> [FoundTag] {
        // The tag's own barcodes. A detector may report one barcode several times (as separate
        // scan lines, or once more with a looser box); reports of the same payload that lie
        // within one barcode's height of each other are one barcode, and their union is its box.
        // Tags hung in a column can carry the same SKU, but those sit a whole tag apart.
        var tagBarcodes: [(payload: String, box: CGRect)] = []
        for barcode in barcodes where BarcodeNormalizer.shelfTagSKU(barcode.payload) != nil {
            let box = barcode.box
            guard box.minX > -0.02, box.minY > -0.02, box.maxX < 1.02, box.maxY < 1.02 else { continue }
            let same = tagBarcodes.firstIndex { other in
                let overlap = min(box.maxX, other.box.maxX) - max(box.minX, other.box.minX)
                let apart = abs(box.midY - other.box.midY) / max(aspect, 0.01)
                return other.payload == barcode.payload && overlap > min(box.width, other.box.width) * 0.5
                    && apart < max(box.width, other.box.width) * 0.5
            }
            if let same {
                tagBarcodes[same].box = tagBarcodes[same].box.union(box)
            } else {
                tagBarcodes.append(barcode)
            }
        }

        // Every tag has a SKU line; pair each with the barcode printed right under it.
        let skuLines = lines.filter { strictSKU($0.text) != nil || looksLikeGarbledSKU($0.text) }
        var unpaired = tagBarcodes
        var anchors: [Anchor] = []
        for skuLine in skuLines {
            let box = skuLine.box
            // Measured in SKU-line heights, because some detectors report the barcode as a
            // thin scan line rather than its full box.
            let match = unpaired.enumerated().filter { _, barcode in
                let b = barcode.box
                return abs(b.maxX - box.maxX) < b.width * 0.4
                    && b.midY < box.midY && box.minY - b.maxY < box.height * 3
            }.min { abs($0.element.box.maxY - box.midY) < abs($1.element.box.maxY - box.midY) }
            if let match { unpaired.remove(at: match.offset) }
            anchors.append(Anchor(skuLine: skuLine, barcode: match?.element, rect: .zero, hasOutline: true))
        }
        // A barcode whose SKU line was not read still marks a tag.
        anchors += unpaired.map { Anchor(skuLine: nil, barcode: $0, rect: .zero, hasOutline: true) }
        for index in anchors.indices {
            anchors[index].rect = outline(of: anchors[index], aspect: aspect)
        }
        // So does a line of UPC digits that no tag found so far accounts for: its check digit
        // makes it hard to mistake, even when the SKU line and the barcode both failed.
        for line in lines where upcDigits(in: line.text) != nil {
            let centre = CGPoint(x: line.box.midX, y: line.box.midY)
            guard !anchors.contains(where: { $0.rect.contains(centre) }) else { continue }
            var anchor = Anchor(skuLine: nil, barcode: nil, rect: .zero, hasOutline: true, upcLine: line)
            anchor.rect = outline(of: anchor, aspect: aspect)
            anchor.estimatedSKUMidY = anchor.rect.minY + anchor.rect.height * (Shape.slack + Shape.skuHeight) / (1 + 2 * Shape.slack)
            anchors.append(anchor)
        }

        guard !anchors.isEmpty else {
            // Nothing marks a tag's place: treat everything read as one tag, if it looks like one.
            guard let tag = readUnanchored(lines: lines, now: now, aspect: aspect) else { return [] }
            return [tag]
        }
        // Tags hung one above another: a tag ends where the one above it begins. The bottom
        // edge is the better-measured one (the SKU line sits near it), so trim the tops.
        for index in anchors.indices {
            var rect = anchors[index].rect
            for other in anchors.indices where other != index {
                let above = anchors[other].rect
                let overlap = min(rect.maxX, above.maxX) - max(rect.minX, above.minX)
                guard overlap > rect.width * 0.5, above.minY > rect.minY, above.minY < rect.maxY else { continue }
                rect.size.height = above.minY - rect.minY
            }
            anchors[index].rect = rect
        }

        // Hand each line to the tag whose outline holds its centre.
        var linesByAnchor = [[TagTextLine]](repeating: [], count: anchors.count)
        for line in lines {
            let centre = CGPoint(x: line.box.midX, y: line.box.midY)
            let holders = anchors.indices.filter { anchors[$0].rect.contains(centre) }
            let nearest = holders.min { first, second in
                distance(centre, to: anchors[first].rect) < distance(centre, to: anchors[second].rect)
            }
            if let nearest { linesByAnchor[nearest].append(line) }
        }

        let found = anchors.indices.map { readHomeDepot(anchors[$0], lines: linesByAnchor[$0], now: now, aspect: aspect) }
        return byProminence(found)
    }

    /// Estimates a tag's outline from its SKU line and/or barcode.
    private static func outline(of anchor: Anchor, aspect: CGFloat) -> CGRect {
        if let upcLine = anchor.upcLine, anchor.skuLine == nil, anchor.barcode == nil {
            // The UPC digits end where the SKU line ends and sit a fifth of the tag below it.
            let hasWord = upcLine.text.uppercased().contains("CLEARANCE")
            let unit = upcLine.box.width / (hasWord ? Shape.upcWidthWithWord : Shape.upcWidth)
            let width = unit * Shape.width
            let height = width * aspect / Shape.aspect
            let bottom = upcLine.box.midY - height * (Shape.skuHeight - Shape.upcBelowSKU)
            return CGRect(x: upcLine.box.maxX + unit * Shape.rightOfSKU - width, y: bottom, width: width, height: height)
                .insetBy(dx: -width * Shape.slack, dy: -height * Shape.slack)
        }
        var widths: [CGFloat] = []
        if let skuLine = anchor.skuLine, strictSKU(skuLine.text) != nil { widths.append(skuLine.box.width) }
        if let barcode = anchor.barcode { widths.append(barcode.box.width / Shape.barcodeWidth) }
        if widths.isEmpty, let skuLine = anchor.skuLine { widths.append(skuLine.box.width) }
        let unit = widths.reduce(0, +) / CGFloat(max(widths.count, 1))
        let right = (anchor.skuLine?.box.maxX ?? anchor.barcode?.box.maxX ?? 1) + unit * Shape.rightOfSKU
        let width = unit * Shape.width
        let height = width * aspect / Shape.aspect
        let bottom = (anchor.skuMidY ?? 0) - height * Shape.skuHeight
        return CGRect(x: right - width, y: bottom, width: width, height: height)
            .insetBy(dx: -width * Shape.slack, dy: -height * Shape.slack)
    }

    /// Distance from a point to a rectangle's centre, in units of the rectangle's size.
    private static func distance(_ point: CGPoint, to rect: CGRect) -> CGFloat {
        guard rect.width > 0, rect.height > 0 else { return .infinity }
        let dx = (point.x - rect.midX) / rect.width
        let dy = (point.y - rect.midY) / rect.height
        return dx * dx + dy * dy
    }

    /// What several reads of one field agree on (nil entries are reads that gave nothing): the
    /// commonest value, if at least `needed` reads gave it and they are more than half of those
    /// that gave anything; with `unanimous`, only if no read gave anything else.
    static func agreed<Value: Hashable>(_ values: [Value?], needed: Int, unanimous: Bool) -> Value? {
        var votes: [Value: Int] = [:]
        for case let value? in values { votes[value, default: 0] += 1 }
        guard let top = votes.max(by: { $0.value < $1.value }), top.value >= needed,
              top.value * 2 > votes.values.reduce(0, +) else { return nil }
        if unanimous, votes.count > 1 { return nil }
        return top.key
    }

    /// The WAS price several reads of one tag agree on, and whether they contradict each other.
    /// Each read gives the amount it made of the print under the WAS marker, if a clean one,
    /// and that print as read.
    ///
    /// Any disagreement leaves the price empty; a majority is not enough, because the same
    /// misread (an 8 or 9 taken for a 0) has been seen to repeat at two sizes and outvote the
    /// one correct read. A read that was not clean disagrees too when its digits are not the
    /// agreed ones: "<4368" against $43.60 is a reason for doubt. One that merely adds a
    /// misread "$" ("52988" for $29.88) or stops short ("385" for $38.55) says nothing new.
    static func agreedWas(_ reads: [(cents: Int?, print: String?)], needed: Int) -> (cents: Int?, isContested: Bool) {
        let clean = reads.compactMap(\.cents)
        guard let value = clean.first else { return (nil, false) }
        guard clean.allSatisfy({ $0 == value }) else { return (nil, true) }
        let digits = String(value)
        for read in reads where read.cents == nil {
            guard let print = read.print else { continue }
            let seen = String(print.filter { $0.isASCII && $0.isNumber }.drop { $0 == "0" })
            guard !seen.isEmpty else { continue }
            let agrees = seen.count >= digits.count ? seen.hasSuffix(digits) : digits.contains(seen)
            if !agrees { return (nil, true) }
        }
        return (clean.count >= needed ? value : nil, false)
    }

    /// Places where a tag seems to have been missed: text that no found tag accounts for, bunched
    /// the way a tag's text is and including something only a shelf tag prints (a unit, a WAS
    /// marker, a price, a locator). A tag is missed when its SKU line, UPC digits and barcode all
    /// fail in the wide shot, which happens to small tags; a closer read of the spot usually
    /// finds them. Each rectangle is a region worth reading again, at most `limit` of them.
    ///
    /// Needs at least one found tag, which gives the size to expect of the others.
    static func missedTagRegions(lines: [TagTextLine], found: [FoundTag], limit: Int) -> [CGRect] {
        let outlines = found.filter(\.hasOutline).map(\.rect)
        let widths = outlines.map(\.width).sorted(), heights = outlines.map(\.height).sorted()
        guard limit > 0, !outlines.isEmpty else { return [] }
        let width = widths[widths.count / 2], height = heights[heights.count / 2]
        guard width > 0, height > 0 else { return [] }

        func centre(_ line: TagTextLine) -> CGPoint { CGPoint(x: line.box.midX, y: line.box.midY) }
        let orphans = readingOrder(lines).filter { line in
            !line.text.trimmingCharacters(in: .whitespaces).isEmpty && !outlines.contains { $0.contains(centre(line)) }
        }
        func isTagPrint(_ line: TagTextLine) -> Bool {
            unitToken(line.text) != nil || isWasMarker(line.text) || priceText(line.text) != .none || isLocatorHeader(line.text)
                || looksLikeDate(line.text) || line.text.uppercased().contains("CLEARANCE")
        }
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        var regions: [CGRect] = []
        for seed in orphans where isTagPrint(seed) {
            guard regions.count < limit, !regions.contains(where: { $0.contains(centre(seed)) }) else { continue }
            let bunch = orphans.filter { line in
                abs(line.box.midX - seed.box.midX) < width * 0.9 && abs(line.box.midY - seed.box.midY) < height * 0.9
            }
            // A tag shows half a dozen lines even when read badly; two stray words are not one.
            guard bunch.count >= 3 else { continue }
            let region = bunch.reduce(seed.box) { $0.union($1.box) }
                .insetBy(dx: -width * 0.4, dy: -height * 0.4).intersection(unit)
            if !region.isNull, region.width > 0, region.height > 0 { regions.append(region) }
        }
        return regions
    }

    /// Biggest first; tags of much the same size keep reading order (top to bottom, left to right).
    static func byProminence(_ tags: [FoundTag]) -> [FoundTag] {
        let areas = tags.map { $0.rect.width * $0.rect.height }
        guard let largest = areas.max(), let smallest = areas.min(), smallest > 0 else { return tags }
        if largest / smallest < 1.6 {
            return tags.sorted { first, second in
                if abs(first.rect.midY - second.rect.midY) > min(first.rect.height, second.rect.height) * 0.5 {
                    return first.rect.midY > second.rect.midY
                }
                return first.rect.midX < second.rect.midX
            }
        }
        return tags.sorted { $0.rect.width * $0.rect.height > $1.rect.width * $1.rect.height }
    }

    // MARK: Home Depot: reading one tag

    private static func readHomeDepot(_ anchor: Anchor, lines: [TagTextLine], now: Date, aspect: CGFloat?) -> FoundTag {
        let rect = anchor.rect
        let ordered = readingOrder(lines)
        var reading = TagReading(retailer: .homeDepot, capturedAt: now)
        reading.lines = ordered.map(\.text)
        var needsCloserLook = false
        var used = Set<TagTextLine>()

        // SKU. The barcode is checksummed, so it outranks the printed digits.
        let printedSKU = anchor.skuLine.flatMap { strictSKU($0.text) }
        if let barcode = anchor.barcode {
            reading.barcode = barcode.payload
            reading.sku = BarcodeNormalizer.shelfTagSKU(barcode.payload)
        } else {
            reading.sku = printedSKU.map(shortSKU)
            if printedSKU == nil { needsCloserLook = true }
        }
        if let skuLine = anchor.skuLine { used.insert(skuLine) }
        let skuMidY = anchor.skuMidY

        // UPC digits and the word CLEARANCE, both printed below the barcode.
        for line in ordered {
            let below = skuMidY.map { line.box.midY < $0 } ?? true
            guard below else { continue }
            if line.text.uppercased().contains("CLEARANCE") {
                reading.saysClearance = true
                used.insert(line)
            }
            if reading.upc == nil, let upc = upcDigits(in: line.text) {
                reading.upc = upc
                used.insert(line)
            }
        }

        // The WAS marker. Found before the date, because without an outline the marker is the
        // only thing that says where on the tag a date would be.
        let marker = ordered.first { isWasMarker($0.text) }

        // Date. Only from where tags print it: the right half, just above the SKU line. Digits
        // shaped like a date turn up in titles too ("ROMEX 12/2/25 NM-B"), and a date found
        // there would make a clearance tag of a regular label.
        func isWhereDatePrints(_ line: TagTextLine) -> Bool {
            if anchor.hasOutline, let skuMidY, rect.width > 0, rect.height > 0 {
                let above = line.box.midY - skuMidY
                return line.box.midX > rect.minX + rect.width * Shape.dateLeftEdge
                    && above > -rect.height * 0.02 && above < rect.height * Shape.dateAboveSKU
            }
            // No outline: the date is the small line under the WAS column, or nowhere.
            guard let marker, marker.box.height > 0 else { return false }
            let below = marker.box.minY - line.box.midY
            return below > 0 && below < marker.box.height * 8
                && abs(line.box.midX - marker.box.midX) < marker.box.width * 3
        }
        for line in ordered where isWhereDatePrints(line) {
            if let date = tagDate(in: line.text, now: now) {
                reading.tagDate = date
                used.insert(line)
                break
            }
            if looksLikeDate(line.text) { used.insert(line) }
        }
        if reading.tagDate == nil, let skuLine = anchor.skuLine {
            // The date sits just above the SKU line and is sometimes returned in two pieces
            // ("04" and "/ 28 / 26"); put pieces from that one row back together.
            let pieces = ordered.filter { line in
                line.box.minY >= skuLine.box.midY && line.box.minY - skuLine.box.maxY < skuLine.box.height * 1.2
                    && line.box.midX > skuLine.box.minX && line.box.midX < skuLine.box.maxX
                    && line.box.height < skuLine.box.height * 1.1 && line.text.filter(\.isNumber).count <= 6
                    && line.text.allSatisfy { ($0.isASCII && $0.isNumber) || $0 == "/" || $0 == " " }
            }.sorted { $0.box.minX < $1.box.minX }
            if pieces.count >= 2 {
                let first = pieces[0].text.trimmingCharacters(in: CharacterSet(charactersIn: " /"))
                let rest = pieces.dropFirst().map { $0.text.trimmingCharacters(in: CharacterSet(charactersIn: " /")) }
                if let date = tagDate(in: ([first] + rest).joined(separator: "/"), now: now) {
                    reading.tagDate = date
                    used.formUnion(pieces)
                }
            }
        }

        // The amount printed right under the WAS marker.
        let priceLines = ordered.filter { priceText($0.text) != .none }
        var wasLine: TagTextLine?
        var wasPrint: String?
        if let marker {
            reading.hasWasMarker = true
            used.insert(marker)
            // Whatever is printed directly under the marker is the old price. If that line was
            // not read as a clean dollar amount, the old price stays unknown: taking the next
            // amount down could pick up a different price printed lower on the tag.
            let under = ordered.filter { line in
                line != marker && line.box.midY < marker.box.minY
                    && marker.box.minY - line.box.maxY < marker.box.height * 3
                    && abs(line.box.midX - marker.box.midX) < max(line.box.width, marker.box.width) * 0.75
                    && line.text.contains(where: \.isNumber)
            }.max { $0.box.maxY < $1.box.maxY }
            // The old price is small print, where a "$" read as "S" comes with misread digits
            // often enough that the repair made for the big price is not trusted here.
            if let under {
                wasPrint = under.text
                if let cents = trustedCents(under, aspect: aspect, style: .smallPrint) {
                    reading.wasCents = cents
                    wasLine = under
                } else if case .cents(let cents) = priceText(marker.text, style: .smallPrint) {
                    reading.wasCents = cents
                } else {
                    needsCloserLook = true
                }
                used.insert(under)
            } else if case .cents(let cents) = priceText(marker.text, style: .smallPrint) {
                // "WAS $38.55" read as one line.
                reading.wasCents = cents
                wasPrint = marker.text
            } else {
                needsCloserLook = true
            }
        }

        // The main price: the biggest dollar amount in the price area, left of the WAS column
        // and above the SKU line.
        let wasColumn = marker.map { min($0.box.minX, wasLine?.box.minX ?? $0.box.minX) }
        // Where the price area ends on the right. Without a WAS marker to go by, the main
        // price is centred no further right than about half the tag, old prices at 75% or more.
        let priceAreaRight = wasColumn ?? (anchor.hasOutline ? rect.minX + rect.width * 0.66 : nil)
        // The main price is printed five to seven times the height of the SKU line; old prices
        // and other small amounts on the tag are about twice its height.
        let mainPriceHeight = anchor.skuLine.flatMap { strictSKU($0.text) == nil ? nil : $0.box.height * 3.8 }
        let mainCandidates = priceLines.filter { line in
            line != wasLine && !used.contains(line) && !isWasMarker(line.text)
                && (priceAreaRight.map { line.box.midX < $0 } ?? true)
                && (skuMidY.map { line.box.midY > $0 } ?? true)
                && (mainPriceHeight.map { line.box.height > $0 } ?? true)
        }
        let mainLine = mainCandidates.max { $0.box.height < $1.box.height }
        if let mainLine {
            used.insert(mainLine)
            if let cents = trustedCents(mainLine, aspect: aspect) {
                reading.priceCents = cents
            } else {
                needsCloserLook = true
            }
        }
        // A WAS price cannot be below the price it replaced; if it is, one of them was misread.
        if let price = reading.priceCents, let was = reading.wasCents, was <= price {
            reading.wasCents = nil
            needsCloserLook = true
        }

        // AISLE / BAY locator with the model line above it. The header is about the smallest
        // print on the tag, so reading it shows the date and WAS marker were legible too.
        let headers = ordered.filter { isLocatorHeader($0.text) }
        reading.smallPrintWasRead = reading.upc != nil || !headers.isEmpty
        if let first = headers.first {
            let header = headers.reduce(first.box) { $0.union($1.box) }
            used.formUnion(headers)
            let reach = header.insetBy(dx: -header.width * 0.3, dy: 0)
            let values = ordered.filter { line in
                !used.contains(line) && line.box.maxY <= header.midY
                    && header.minY - line.box.maxY < first.box.height * 2.5
                    && line.box.midX > reach.minX && line.box.midX < reach.maxX
            }.max { $0.box.maxY < $1.box.maxY }
            if let values, values.confidence > 0.5 {
                let tokens = values.text.split(separator: " ").map(String.init)
                let valid = tokens.allSatisfy { (1...4).contains($0.count) && $0.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber) } }
                if valid, tokens.count == 2, looksLikeBay(tokens[1]) {
                    reading.aisle = tokens[0]
                    reading.bay = tokens[1]
                    used.insert(values)
                } else if valid, tokens.count == 1, headers.count == 1, first.text.uppercased().contains("AISLE"), !first.text.uppercased().contains("BAY") {
                    reading.aisle = tokens[0]
                    used.insert(values)
                }
            }
            let model = ordered.filter { line in
                !used.contains(line) && line.box.minY >= header.midY
                    && line.box.minY - header.maxY < first.box.height * 2
                    && line.box.midX > reach.minX && line.box.midX < reach.maxX
                    && priceText(line.text) == .none && unitToken(line.text) == nil
            }.min { $0.box.minY < $1.box.minY }
            if let model {
                used.insert(model)
                let text = model.text.trimmingCharacters(in: .whitespaces)
                let clean = text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-/. #".contains($0)) }
                if model.confidence > 0.5, clean, (2...24).contains(text.count), text.contains(where: \.isNumber) || text.count >= 4 {
                    reading.model = text
                }
            }
        }

        // The unit ("ea", "bx"...). Where it sits tells a penny tag from a dollar tag. Taken
        // only from the price area: a title can end in a word like "FT" or "PK" on a line of
        // its own, up in the banner.
        let unitLine = ordered.first { line in
            guard !used.contains(line), unitToken(line.text) != nil else { return false }
            guard anchor.hasOutline else { return true }
            return line.box.midY < rect.minY + rect.height * Shape.bannerFloor
                && (skuMidY.map { line.box.midY > $0 } ?? true)
        }
        if let unitLine { used.insert(unitLine) }

        // Title: the lines in the banner, above everything else that was recognised.
        let floor = ([mainLine, wasLine, marker, unitLine, anchor.skuLine].compactMap { $0?.box.maxY }.max() ?? rect.midY)
        let banner = ordered.filter { line in
            !used.contains(line) && line.confidence > 0.4 && line.box.midY > floor
                && (!anchor.hasOutline || line.box.midY > rect.minY + rect.height * 0.55)
                && priceText(line.text) == .none && line.text.contains(where: \.isLetter)
        }
        if !banner.isEmpty {
            // Stray non-English marks are reader noise (an inch sign read as "Ị"); drop them.
            reading.title = banner.prefix(3).map(\.text).joined(separator: " ")
                .map { $0.isASCII ? $0 : " " }.reduce(into: "") { text, character in
                    if character != " " || text.last != " " { text.append(character) }
                }.trimmingCharacters(in: .whitespaces)
        }

        // A "1¢" that did come through as text settles the price on its own.
        if reading.priceCents == nil, ordered.contains(where: { isOneCentText($0.text) }) {
            reading.priceCents = 1
        }

        // Penny by layout.
        var pennyCheckArea: CGRect?
        let unexplained = ordered.filter { line in
            !used.contains(line) && !banner.contains(line) && line.box.midX < (priceAreaRight ?? 1)
        }
        let sawUnreadPrice = (mainLine != nil && reading.priceCents == nil)
            || hasUnreadBigPrint(unexplained, rect: rect, skuLine: anchor.skuLine, skuMidY: skuMidY, unit: unitLine)
        if reading.priceCents == nil, mainCandidates.isEmpty, !sawUnreadPrice, reading.hasClearanceMarks, anchor.hasOutline,
           let unitLine, pennyFromLayout(unit: unitLine, rect: rect) {
            reading.priceCents = 1
            reading.priceIsInferred = true
            let unit = unitLine.box
            let left = unit.maxX + unit.width * 0.6
            let right = min(wasColumn ?? 1, rect.minX + rect.width * 0.66) - rect.width * 0.03
            if right - left > rect.width * 0.08 {
                pennyCheckArea = CGRect(x: left, y: unit.minY, width: right - left, height: rect.height * 0.26)
            }
        }
        if reading.priceCents == nil { needsCloserLook = true }
        if reading.hasWasMarker, reading.tagDate == nil { needsCloserLook = true }

        reading.kind = kind(of: reading)
        // With no outline, only the lines that were recognised as parts of a tag are known to
        // be on its paper; other text in the photo may be on anything.
        let onPaper = anchor.hasOutline ? lines.map(\.box) : used.map(\.box)
        return FoundTag(reading: reading, rect: rect, textBoxes: onPaper, hasOutline: anchor.hasOutline,
                        needsCloserLook: needsCloserLook, pennyCheckArea: pennyCheckArea, barcodeBox: anchor.barcode?.box,
                        sawUnreadPrice: sawUnreadPrice, wasPrint: wasPrint,
                        skuBox: anchor.skuLine.flatMap { strictSKU($0.text) == nil ? nil : $0.box }, titleBox: banner.first?.box)
    }

    /// The penny rule. A Home Depot penny tag replaces the dollar price with a big "1¢" drawing
    /// that the text reader returns nothing for, so the price is recognised by what surrounds it:
    ///
    /// 1. the tag carries clearance marks (checked by the caller);
    /// 2. no dollar amount at all was read in the price area, clean or garbled (the caller), and
    ///    no other big print with digits sits there unread;
    /// 3. the unit ("ea", "bx") sits in the left third of the tag, directly under where the ¢ is
    ///    drawn. On a dollar tag the unit hangs off the right end of the big digits, which puts it
    ///    at 40% of the tag's width or further even for a short price like $8.33; on the penny
    ///    tags measured it sits at 18–25%.
    ///
    /// `TagAnalyzer` adds a fourth check on the photo itself: the paper to the right of the ¢,
    /// where dollar digits would be, must be nearly free of ink.
    private static func pennyFromLayout(unit: TagTextLine, rect: CGRect) -> Bool {
        guard rect.width > 0 else { return false }
        let position = (unit.box.midX - rect.minX) / rect.width
        return position < 0.33 && unit.box.midY > rect.minY + rect.height * 0.3
    }

    /// Big print with digits in the price area that was not recognised as anything: most
    /// likely a dollar price that lost its "$" on the way through the text reader.
    ///
    /// Printed price digits always end at or before the unit ("$34.69 ea"), so anything
    /// starting to the right of the unit is not a price: on penny tags that space is where
    /// staff circle and count with a pen, and the reader sometimes makes digits of it.
    private static func hasUnreadBigPrint(_ lines: [TagTextLine], rect: CGRect, skuLine: TagTextLine?, skuMidY: CGFloat?, unit: TagTextLine?) -> Bool {
        guard let skuHeight = skuLine?.box.height, let skuMidY else { return false }
        return lines.contains { line in
            line.box.height > skuHeight * 1.8 && line.box.midY > skuMidY
                && (unit.map { line.box.minX < $0.box.maxX } ?? true)
                && line.box.midY < rect.minY + rect.height * 0.75
                && line.text.filter(\.isNumber).count >= 2
        }
    }

    /// Everything in the photo as one tag, for when no SKU line or barcode anchors an outline.
    private static func readUnanchored(lines: [TagTextLine], now: Date, aspect: CGFloat?) -> FoundTag? {
        guard let first = lines.first else { return nil }
        let rect = lines.reduce(first.box) { $0.union($1.box) }
        let anchor = Anchor(skuLine: nil, barcode: nil, rect: rect, hasOutline: false)
        var tag = readHomeDepot(anchor, lines: lines, now: now, aspect: aspect)
        let reading = tag.reading
        // Without one price, mark or number it is just stray text, not a tag.
        guard reading.priceCents != nil || reading.hasClearanceMarks || reading.upc != nil else { return nil }
        tag.needsCloserLook = false
        return tag
    }

    // MARK: Generic reading (Lowe's for now)

    /// A layout-free reading: the largest price, a "was" price when one is marked, an item number
    /// (a standalone 4–7 digit number, nearest the barcode when there is one) and a model.
    /// Lowe's tag layout has not been studied yet, so the whole photo is taken as one tag.
    private static func readGeneric(lines: [TagTextLine], barcodes: [(payload: String, box: CGRect)], now: Date) -> FoundTag? {
        guard let first = lines.first else { return nil }
        let ordered = readingOrder(lines)
        let rect = lines.reduce(first.box) { $0.union($1.box) }
        var reading = TagReading(retailer: .lowes, capturedAt: now)
        reading.lines = ordered.map(\.text)
        reading.barcode = barcodes.first?.payload
        reading.saysClearance = ordered.contains { $0.text.uppercased().contains("CLEARANCE") }

        // Prices are taken only as written, with a decimal point (or as whole dollars with a
        // thousands comma). The fused cents and the "$" drawn like an S are quirks of Home
        // Depot's price print; nothing shows yet that Lowe's tags share them.
        func written(_ text: String) -> PriceText { priceText(text, style: .written) }

        // "Was $12.98" on one line, or a price sitting right under or beside the word.
        var wasLine: TagTextLine?
        if let marker = ordered.first(where: { startsWithWordWas($0.text) }) {
            reading.hasWasMarker = true
            let rest = String(marker.text.trimmingCharacters(in: .whitespaces).dropFirst(3))
            if case .cents(let cents) = written(rest) {
                reading.wasCents = cents
                wasLine = marker
            } else {
                let near = ordered.filter { line in
                    line != marker && line.confidence > 0.4 && written(line.text) != .none
                        && abs(line.box.midY - marker.box.midY) < marker.box.height * 3
                        && abs(line.box.midX - marker.box.midX) < max(line.box.width, marker.box.width) * 1.5
                }.min { distance(CGPoint(x: $0.box.midX, y: $0.box.midY), to: marker.box) < distance(CGPoint(x: $1.box.midX, y: $1.box.midY), to: marker.box) }
                if let near, case .cents(let cents) = written(near.text) {
                    reading.wasCents = cents
                    wasLine = near
                }
            }
        }
        let main = ordered.filter { $0 != wasLine && written($0.text) != .none }.max { $0.box.height < $1.box.height }
        if let main, case .cents(let cents) = written(main.text), main.confidence > 0.4 {
            reading.priceCents = cents
        }
        if let price = reading.priceCents, let was = reading.wasCents, was <= price { reading.wasCents = nil }

        for line in ordered {
            if reading.upc == nil, let upc = upcDigits(in: line.text) { reading.upc = upc }
            let upper = line.text.uppercased()
            if reading.model == nil, upper.hasPrefix("MODEL"), line.confidence > 0.5 {
                let rest = line.text.dropFirst(5).trimmingCharacters(in: CharacterSet(charactersIn: " #:."))
                if (2...24).contains(rest.count) { reading.model = rest }
            }
        }
        // A date counts only on a line of its own: one inside a title is part of the name.
        reading.tagDate = ordered.lazy.compactMap { line -> Date? in
            let isAlone = line.text.allSatisfy { ($0.isASCII && $0.isNumber) || $0 == "/" || $0 == " " }
            return isAlone ? tagDate(in: line.text, now: now) : nil
        }.first

        // Title: the topmost line of plain words.
        reading.title = ordered.first { line in
            let upper = line.text.uppercased()
            return line.confidence > 0.5 && line.text.filter(\.isLetter).count >= 6 && priceText(line.text) == .none
                && !upper.hasPrefix("ITEM") && !upper.hasPrefix("MODEL") && !startsWithWordWas(upper) && !upper.contains("CLEARANCE")
        }?.text.trimmingCharacters(in: .whitespaces)

        // Item number: "Item # 123456", else a standalone number, the one nearest the barcode.
        let labelled = ordered.lazy.compactMap { line -> String? in
            guard line.text.uppercased().hasPrefix("ITEM") else { return nil }
            let digits = line.text.filter(\.isNumber)
            return (4...7).contains(digits.count) ? digits : nil
        }.first
        if let labelled {
            reading.sku = labelled
        } else {
            let standalone = ordered.filter { line in
                let text = line.text.trimmingCharacters(in: .whitespaces)
                return line.confidence > 0.5 && (4...7).contains(text.count) && text.allSatisfy(\.isNumber)
            }
            if let barcode = barcodes.first {
                let centre = CGPoint(x: barcode.box.midX, y: barcode.box.midY)
                reading.sku = standalone.min { hypot($0.box.midX - centre.x, $0.box.midY - centre.y) < hypot($1.box.midX - centre.x, $1.box.midY - centre.y) }?
                    .text.trimmingCharacters(in: .whitespaces)
            } else if standalone.count == 1 {
                reading.sku = standalone[0].text.trimmingCharacters(in: .whitespaces)
            }
        }

        guard reading.priceCents != nil || reading.sku != nil || reading.upc != nil || reading.barcode != nil else { return nil }
        // The labelled item and model lines are this tag's small print.
        reading.smallPrintWasRead = labelled != nil || reading.model != nil || reading.upc != nil
        reading.kind = kind(of: reading)
        // The paper is sampled around the prices, the only lines sure to be on the tag.
        let onPaper = [main, wasLine].compactMap { $0?.box }
        return FoundTag(reading: reading, rect: rect, textBoxes: onPaper.isEmpty ? lines.map(\.box) : onPaper, hasOutline: false,
                        needsCloserLook: false, pennyCheckArea: nil, barcodeBox: barcodes.first?.box, sawUnreadPrice: false)
    }

    // MARK: Text helpers

    /// Top to bottom, then left to right. Two lines share a row only when they sit side by
    /// side: the boxes of a tilted two-line title overlap in height, but one is above the other.
    private static func readingOrder(_ lines: [TagTextLine]) -> [TagTextLine] {
        lines.sorted { first, second in
            let sideBySide = min(first.box.maxX, second.box.maxX) - max(first.box.minX, second.box.minX)
                < min(first.box.width, second.box.width) * 0.5
            if !sideBySide || abs(first.box.midY - second.box.midY) > min(first.box.height, second.box.height) * 0.5 {
                return first.box.midY > second.box.midY
            }
            return first.box.minX < second.box.minX
        }
    }

    /// "1006-605-421" (spaces tolerated) as ten digits; nil for anything else.
    static func strictSKU(_ text: String) -> String? {
        let parts = text.filter { !$0.isWhitespace }.split(separator: "-", omittingEmptySubsequences: false)
        guard parts.count == 3, parts[0].count == 4, parts[1].count == 3, parts[2].count == 3,
              parts.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }) else { return nil }
        return parts.joined()
    }

    /// A SKU line the reader mangled, such as "100 171-405": enough to mark where a tag is, never
    /// enough to supply the number.
    static func looksLikeGarbledSKU(_ text: String) -> Bool {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard strictSKU(trimmed) == nil, trimmed.allSatisfy({ ($0.isASCII && $0.isNumber) || $0 == "-" || $0 == " " }) else { return false }
        let digits = trimmed.filter(\.isNumber).count
        guard (8...10).contains(digits), let dash = trimmed.lastIndex(of: "-") else { return false }
        return trimmed[trimmed.index(after: dash)...].filter(\.isNumber).count == 3
    }

    /// Home Depot prints old six-digit SKUs as 0000-123-456.
    static func shortSKU(_ digits: String) -> String {
        digits.count == 10 && digits.hasPrefix("0000") ? String(digits.suffix(6)) : digits
    }

    enum PriceText: Equatable {
        /// Not a dollar amount at all.
        case none
        /// Starts like a dollar amount, but the digits cannot be trusted.
        case garbled
        case cents(Int)
    }

    /// How a price is printed, which decides how much of the text reader's output to accept.
    enum PriceStyle {
        /// Home Depot's big price: cents fused onto the dollars, and a "$" drawn like an S.
        case bigPrint
        /// Home Depot's small prices (the WAS amount): fused cents, but the "$" must be a "$".
        case smallPrint
        /// A price written out, "$12.98" or "$1,299".
        case written
    }

    /// Reads a printed dollar amount. Home Depot tags print cents as a superscript with no
    /// decimal point, so "$3469" is $34.69; "$34.69" is taken as written. Anything else that
    /// starts with "$" is reported as garbled rather than guessed at, and so is an amount of
    /// zero ("$000", "$0.00"): no tag prints one, so it can only be a misread.
    static func priceText(_ text: String, style: PriceStyle = .bigPrint) -> PriceText {
        var body = text.filter { !$0.isWhitespace }
        if body.uppercased().hasPrefix("WAS") { body.removeFirst(3) }
        if style == .bigPrint, body.hasPrefix("S") || body.hasPrefix("s"), body.count >= 4, body.dropFirst().allSatisfy({ $0.isASCII && $0.isNumber }) {
            // The tags' "$" is drawn like an S with a stroke through it and is often read as one.
            // No price starts with a letter, so an S in front of nothing but digits is that "$".
            body = "$" + body.dropFirst()
        }
        guard body.hasPrefix("$") else { return .none }
        body.removeFirst()
        // A unit read onto the end of the price ("$498ea").
        while let last = body.last, last.isLetter, last.isASCII { body.removeLast() }
        if body.hasSuffix("/") { body.removeLast() }
        // "$1,299": a comma followed by exactly three digits makes whole dollars certain.
        let groups = body.split(separator: ".", omittingEmptySubsequences: false).first?.split(separator: ",", omittingEmptySubsequences: false) ?? []
        let hasThousands = groups.count > 1 && (1...3).contains(groups[0].count) && groups.dropFirst().allSatisfy { $0.count == 3 }
        if body.contains(","), style == .written, !hasThousands { return .garbled }
        body.removeAll { $0 == "," }
        guard !body.isEmpty, body.allSatisfy({ ($0.isASCII && $0.isNumber) || $0 == "." }) else { return .garbled }
        let parts = body.split(separator: ".", omittingEmptySubsequences: false)
        switch parts.count {
        case 1:
            if style == .written {
                // Without a decimal point "$4998" could be $49.98 or $4,998: not guessed at.
                guard hasThousands, let dollars = Int(body), dollars > 0 else { return .garbled }
                return .cents(dollars * 100)
            }
            // Fused superscript cents need at least three digits; "$18" has lost its cents.
            // Nothing is priced at zero: "$000" is a misread, not a price.
            guard (3...7).contains(body.count), let value = Int(body), value > 0 else { return .garbled }
            return .cents(value)
        case 2:
            guard (1...5).contains(parts[0].count), parts[1].count == 2,
                  let dollars = Int(parts[0]), let cents = Int(parts[1]), dollars + cents > 0 else { return .garbled }
            return .cents(dollars * 100 + cents)
        default:
            return .garbled
        }
    }

    /// A printed dollar amount that can be relied on: cleanly read, with fair confidence, and
    /// with as many digits as its box has room for.
    ///
    /// The last test catches the text reader's most treacherous mistake on the tags' heavy
    /// lettering: dropping a digit with full confidence ("$469" for $34.69). The box it reports
    /// still spans the whole printed price, and four digits are printed in a box 2.0–2.5 times as
    /// wide as it is tall, three digits in one 1.7–1.8 times as wide. Three digits in a
    /// four-digit box is a misread.
    ///
    /// With no `aspect` the box's shape is unknown, so a three-digit price cannot be told from
    /// a four-digit one that lost a digit, and is not trusted.
    static func trustedCents(_ line: TagTextLine, aspect: CGFloat?, style: PriceStyle = .bigPrint) -> Int? {
        guard case .cents(let cents) = priceText(line.text, style: style), line.confidence > 0.4, line.box.height > 0 else { return nil }
        if line.text.filter(\.isNumber).count == 3 {
            guard let aspect, line.box.width * aspect / line.box.height <= threeDigitShapeLimit else { return nil }
        }
        return cents
    }

    static let threeDigitShapeLimit: CGFloat = 1.92

    /// Bays are numbered ("019"), with letters in front on end caps ("EC2"). The reader likes
    /// to turn a 1 into a T ("0T1", "ECT"); a bay that does not end in its number, or has a
    /// letter after a digit, is such a misread and the locator is left out.
    static func looksLikeBay(_ token: String) -> Bool {
        let digits = token.drop { $0.isLetter }
        return !digits.isEmpty && digits.allSatisfy(\.isNumber)
    }

    static func isWasMarker(_ text: String) -> Bool {
        let letters = text.uppercased().filter(\.isLetter)
        return letters == "WAS" && text.uppercased().trimmingCharacters(in: .whitespaces).hasPrefix("WAS")
    }

    /// "Was" as a word of its own at the start of a line ("Was $12.98", "WAS:"), not the first
    /// three letters of WASHER or WASP.
    static func startsWithWordWas(_ text: String) -> Bool {
        let upper = text.uppercased().trimmingCharacters(in: .whitespaces)
        guard upper.hasPrefix("WAS") else { return false }
        return upper.dropFirst(3).first.map { !$0.isLetter } ?? true
    }

    private static func isLocatorHeader(_ text: String) -> Bool {
        let words = text.uppercased().split(separator: " ")
        return !words.isEmpty && words.allSatisfy { $0 == "AISLE" || $0 == "BAY" }
    }

    private static let units: Set<String> = ["ea", "bx", "pk", "pc", "ct", "cs", "pr", "rl", "bg", "st", "kt", "lf", "sf", "ft"]

    /// The selling unit printed by the price ("ea", "bx"), or nil.
    static func unitToken(_ text: String) -> String? {
        let token = text.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: " /."))
        return units.contains(token) ? token : nil
    }

    private static func isOneCentText(_ text: String) -> Bool {
        let compact = text.lowercased().filter { !$0.isWhitespace }
        guard compact.hasPrefix("1¢") else { return false }
        let rest = String(compact.dropFirst(2))
        return rest.isEmpty || units.contains(rest)
    }

    /// The 12 UPC digits printed under the barcode ("8 50032 38912 9", sometimes after the word
    /// CLEARANCE), accepted only when the check digit agrees.
    static func upcDigits(in text: String) -> String? {
        var body = text.uppercased()
        if let range = body.range(of: "CLEARANCE") { body.removeSubrange(body.startIndex..<range.upperBound) }
        let stray = body.filter { !$0.isNumber && !$0.isWhitespace }
        let digits = body.filter { $0.isASCII && $0.isNumber }
        guard stray.count <= 1, digits.count == 12, BarcodeNormalizer.isValidGTIN(digits) else { return nil }
        return digits
    }

    private static var calendar: Calendar { Calendar(identifier: .gregorian) }

    private static func dateParts(in text: String) -> (month: Int, day: Int, year: Int)? {
        guard let match = text.firstMatch(of: #/(?<month>\d{1,2})\s*/\s*(?<day>\d{1,2})\s*/\s*(?<year>\d{4}|\d{2})(?!\d)/#),
              let month = Int(match.output.month), let day = Int(match.output.day), var year = Int(match.output.year) else { return nil }
        if year < 100 { year += 2000 }
        return (month, day, year)
    }

    private static func looksLikeDate(_ text: String) -> Bool {
        dateParts(in: text) != nil
    }

    /// The MM/DD/YY printed on clearance tags ("02 / 03 / 26"). Rejected unless it is a real
    /// calendar date no more than a few days ahead of today and no more than three years back:
    /// a misread digit usually lands outside that window.
    static func tagDate(in text: String, now: Date) -> Date? {
        guard let parts = dateParts(in: text) else { return nil }
        let components = DateComponents(calendar: calendar, year: parts.year, month: parts.month, day: parts.day, hour: 12)
        guard (1...12).contains(parts.month), (1...31).contains(parts.day),
              components.isValidDate(in: calendar), let date = calendar.date(from: components) else { return nil }
        let ahead = date.timeIntervalSince(now) / 86_400
        guard ahead <= 3, ahead >= -3 * 366 else { return nil }
        return date
    }

    /// Whole calendar days from `date` to `now`, never negative.
    static func daysBetween(_ date: Date, _ now: Date) -> Int? {
        let from = calendar.startOfDay(for: date)
        let to = calendar.startOfDay(for: now)
        guard let days = calendar.dateComponents([.day], from: from, to: to).day else { return nil }
        return max(days, 0)
    }

    private static func shortDate(_ date: Date) -> String {
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%02d/%02d/%02d", parts.month ?? 0, parts.day ?? 0, (parts.year ?? 0) % 100)
    }

    /// "9 weeks on clearance": the full weeks that have passed since the tag date (days / 7,
    /// rounded down), never an ordinal "week 10". Under seven days is "under a week".
    static func weeksOnClearance(_ days: Int) -> String {
        let weeks = max(days, 0) / 7
        return weeks == 0 ? "under a week on clearance" : "\(weeks) week\(weeks == 1 ? "" : "s") on clearance"
    }

    /// "today", "1 day ago", "64 days ago".
    static func daysAgo(_ days: Int) -> String {
        switch days {
        case ...0: "today"
        case 1: "1 day ago"
        default: "\(days) days ago"
        }
    }

    /// "64 days ago (9 weeks on clearance)", for a clearance tag's date. Full weeks, so a tag
    /// 46 to 48 days old reads "6 weeks" while the 7 weeks (49 days) the late window starts
    /// from are still ahead.
    static func age(_ days: Int) -> String {
        days <= 0 ? "today" : "\(daysAgo(days)) (\(weeksOnClearance(days)))"
    }

    private static func money(_ cents: Int) -> String {
        cents < 100 ? "\(cents)¢" : String(format: "$%d.%02d", cents / 100, cents % 100)
    }
}
