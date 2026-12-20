import CoreGraphics
import CoreImage
import Foundation
import ImageIO
internal import Vision

/// Reads shelf tags out of a photo: finds the text and the tag's barcode, lets `TagRules` make
/// sense of them, then looks at the pixels for the two things text cannot tell: the colour of
/// the paper, and whether the price box of a penny-layout tag really is empty of dollar digits.
///
/// Everything here works on the photo alone; nothing is sent anywhere.
nonisolated enum TagAnalyzer {
    /// Photos are shrunk to this long side before the first read. Text on a tag that fills a
    /// fair part of the frame is still tens of pixels tall at this size, and the read stays
    /// well under a second on a phone.
    static let maxLongSide: CGFloat = 2200
    /// The widest a tag's crop is drawn for a closer read, and the sizes it is read at as
    /// fractions of that, in the order tried. Different sizes fail differently, which is what
    /// makes agreement between them meaningful. Large and small sizes alternate because they
    /// fail on different print: the small print (WAS price, date) reads best large, while a
    /// weaker reader drops a digit from the big price at large sizes (the Simulator's does:
    /// "$469" for $34.69) and gets it right small.
    static let closeReadWidth: CGFloat = 1560
    static let closeReadSteps: [CGFloat] = [1, 0.5, 0.7, 0.36, 0.83, 0.42, 0.3]
    /// Bounds on the closer reads. Every outlined tag gets one, up to `maxCloseReadTags` tags
    /// (biggest first); a tag beyond that keeps only what needs no second opinion. Further
    /// reads, for tags whose reads have not agreed yet, stop at `maxCloseReads` in all or when
    /// the time allowed has passed since the photo came in, whichever is first: on a slow
    /// reader an unsettled field is better left empty than waited ten seconds for. The time
    /// allowed is `closeReadSeconds` for one tag and `secondsPerFurtherTag` more for each
    /// other tag in the photo, to `maxCloseReadSeconds` at most. A fast reader (a Mac takes
    /// about 0.1 s a read) finishes long before; the Simulator, at 0.3–0.7 s a read, does not.
    static let maxCloseReadTags = 12
    static let maxCloseReads = 18
    static let closeReadSeconds: TimeInterval = 3.5
    static let secondsPerFurtherTag: TimeInterval = 1
    static let maxCloseReadSeconds: TimeInterval = 7.5
    /// How many spots that look like a missed tag are read again (see `TagRules.missedTagRegions`).
    static let maxRescueReads = 2
    /// A tag narrower than this many pixels of the original photo counts as small: its
    /// reading says so and the assessment warns. Below the second width it is tiny, and its
    /// prices need more agreement between reads.
    static let smallTagWidth: CGFloat = 700
    static let tinyTagWidth: CGFloat = 400
    /// How many reads must agree on a WAS price, with none disagreeing. It is the smallest of
    /// the price print, and the reader's commonest mistake there (an 8 or 9 read as 0) repeats
    /// at more than one size, so two matching reads have been seen to be wrong together.
    static let wasReadsNeeded = 2
    /// Closer reads after which a WAS price still unread is given up on.
    static let wasReadsTried = 4
    /// Heavy ink allowed on the paper right of the ¢ on a penny tag before the penny is
    /// withdrawn, and the stroke width (as a share of the tag's width) that counts as heavy.
    /// Measured on real tags at this stroke width: pen marks up to 0.08 (a circled count, where
    /// crossing strokes clot together); printed four-digit dollar prices 0.20–0.53. A short
    /// price like $8.33 leaves only 0.06 here, less than pen marks can, so this check does not
    /// catch it; the unit's position in `TagRules` does.
    static let pennyInkLimit = 0.12
    static let heavyStroke: CGFloat = 0.03

    /// One tag with the measurements behind its reading, for the self-test and tuning.
    struct Detail: Sendable {
        var reading: TagReading
        /// Estimated outline in the upright photo (Vision-normalized, origin bottom-left).
        var rect: CGRect
        /// Share of dark pixels right of the ¢, when the penny check ran.
        var inkBesideCent: Double?
        /// What each read of this tag returned, first read first: the wide shot, then each
        /// closer crop. Shows why a field was or was not agreed on.
        var reads: [String]
    }

    /// Reads every shelf tag in a photo: text, barcode, then the paper colour of each.
    /// Most prominent tag first. Runs off the main actor.
    @concurrent
    static func analyze(_ image: CGImage, orientation: CGImagePropertyOrientation, retailer: Retailer, now: Date) async -> [TagReading] {
        await analyzeInDetail(image, orientation: orientation, retailer: retailer, now: now).map(\.reading)
    }

    @concurrent
    static func analyzeInDetail(_ image: CGImage, orientation: CGImagePropertyOrientation, retailer: Retailer, now: Date) async -> [Detail] {
        let started = Date()
        let photo = UprightPhoto(image, orientation: orientation)
        guard let working = photo.render(maxLongSide: maxLongSide) else { return [] }
        let aspect = CGFloat(working.width) / CGFloat(max(working.height, 1))

        let seen = recognize(working, barcodes: true)
        var tags = TagRules.find(lines: seen.lines, barcodes: seen.barcodes, retailer: retailer, now: now, aspect: aspect)
        guard case .homeDepot = retailer else {
            return tags.map { detail(of: $0, in: working, reads: [$0.reading.lines.joined(separator: " ¦ ")]) }
        }

        // Nothing in the wide shot marked a tag's place (no SKU line, barcode or UPC digits came
        // through). Before settling for less, read the whole photo once more at another size:
        // larger when the photo is a small one, which is often all a low-resolution picture needs.
        var wideLines = seen.lines
        var secondLook: String?
        if !tags.contains(where: \.hasOutline) {
            let whole = CGRect(x: 0, y: 0, width: 1, height: 1)
            let sameSize = abs(photo.pixelWidth / closeReadWidth - 1) < 0.25
            let again = read(region: whole, of: photo, magnification: sameSize ? 0.7 : 1, barcodes: true)
            let found = again.map { TagRules.find(lines: $0.lines, barcodes: $0.barcodes, retailer: retailer, now: now, aspect: aspect) } ?? []
            if let again, found.contains(where: \.hasOutline) {
                tags = found
                wideLines = again.lines
            } else if let first = tags.first, let second = found.first {
                // Still one tag with no outline: its two reads vote like any others.
                tags = [merge(first: first, closer: [second], tiny: false)]
                secondLook = second.reading.lines.joined(separator: " ¦ ")
            } else {
                tags = tags.map(unconfirmed)
            }
        }

        // Tags the wide shot missed: read the spots again where stray tag print gives them away.
        for region in TagRules.missedTagRegions(lines: wideLines, found: tags, limit: maxRescueReads) {
            guard let again = read(region: region, of: photo, magnification: 1, barcodes: true) else { continue }
            let known = tags.filter(\.hasOutline).map(\.rect)
            let missed = TagRules.find(lines: again.lines, barcodes: again.barcodes, retailer: retailer, now: now, aspect: aspect).filter { tag in
                let centre = CGPoint(x: tag.rect.midX, y: tag.rect.midY)
                return tag.hasOutline && region.contains(centre)
                    && !known.contains { $0.contains(centre) || tag.rect.contains(CGPoint(x: $0.midX, y: $0.midY)) }
            }
            tags += missed
        }
        tags = TagRules.byProminence(tags)

        // Read each tag again from a crop, at a different size each time, until its reads
        // agree on everything it should carry (usually the second crop settles it). Tags take
        // turns, so each has its confirming read before any gets a third. One read at a time
        // on purpose: the text reader blocks its thread and queues its own work, and several
        // reads started together from a task group starve each other into a deadlock.
        var reads = tags.map { [$0.reading.lines.joined(separator: " ¦ ")] + ($0.hasOutline ? [] : [secondLook].compactMap { $0 }) }
        let firsts = tags
        var closer = [[TagRules.FoundTag]](repeating: [], count: tags.count)
        var tiny = [Bool](repeating: false, count: tags.count)
        for index in tags.indices where tags[index].hasOutline {
            let pixelWidth = tags[index].rect.width * photo.pixelWidth
            tags[index].reading.isSmallInPhoto = pixelWidth < smallTagWidth
            tiny[index] = pixelWidth < tinyTagWidth
        }
        var unsettled = tags.indices.filter { tags[$0].hasOutline }
            .sorted { tags[$0].rect.width > tags[$1].rect.width }.prefix(maxCloseReadTags).map { $0 }
        var readCount = 0
        let allowed = min(maxCloseReadSeconds, closeReadSeconds + secondsPerFurtherTag * Double(max(unsettled.count - 1, 0)))
        rounds: for (round, magnification) in closeReadSteps.enumerated() {
            for index in unsettled {
                if round > 0, readCount >= maxCloseReads || Date().timeIntervalSince(started) > allowed { break rounds }
                var first = firsts[index]
                first.reading.isSmallInPhoto = tags[index].reading.isSmallInPhoto
                guard let read = readCloser(first, in: photo, magnification: magnification, now: now, aspect: aspect) else { continue }
                readCount += 1
                closer[index].append(read)
                tags[index] = merge(first: first, closer: closer[index], tiny: tiny[index])
                reads[index].append(read.reading.lines.joined(separator: " ¦ "))
            }
            unsettled.removeAll { isSettled(tags[$0], tiny: tiny[$0], closerReads: closer[$0].count) }
            if unsettled.isEmpty { break }
        }
        // A price, a date or a printed number counts only when two reads agree on it. A tag
        // that never had its second read keeps none of them.
        for index in tags.indices where tags[index].hasOutline && closer[index].isEmpty {
            tags[index] = unconfirmed(tags[index])
        }

        return tags.indices.map { detail(of: tags[$0], in: working, reads: reads[$0]) }
    }

    /// Finishes one tag from the pixels: its paper colour, then the pixel half of the penny rule.
    private static func detail(of tag: TagRules.FoundTag, in working: CGImage, reads: [String]) -> Detail {
        var reading = tag.reading
        let rect = tag.rect.standardized
        let inside = tag.hasOutline ? tag.textBoxes.filter { rect.contains(CGPoint(x: $0.midX, y: $0.midY)) } : tag.textBoxes
        if let paper = paperColor(in: working, around: inside) {
            reading.color = paper.color
            reading.colorConfidence = paper.confidence
            reading.paperRGB = paper.rgb
        }
        var ink: Double?
        if reading.priceIsInferred, let area = tag.pennyCheckArea {
            ink = inkShare(in: working, area: area, paperRGB: reading.paperRGB, minStroke: rect.width * heavyStroke)
            if let ink, ink > pennyInkLimit {
                // Something is printed where dollar digits go: an unread price, not a penny.
                reading.priceCents = nil
                reading.priceIsInferred = false
            }
        }
        reading.kind = TagRules.kind(of: reading)
        return Detail(reading: reading, rect: rect, inkBesideCent: ink, reads: reads)
    }

    // MARK: Text and barcodes

    /// Runs the text reader (and optionally the barcode detector) on an upright image.
    /// The two run separately so that one failing does not cost the other's results;
    /// `problems` says what failed, for the self-test.
    static func recognize(_ image: CGImage, barcodes wantBarcodes: Bool)
        -> (lines: [TagTextLine], barcodes: [(payload: String, box: CGRect)], problems: [String], revision: Int) {
        var problems: [String] = []
        let handler = VNImageRequestHandler(cgImage: image, options: [:])

        let text = VNRecognizeTextRequest()
        text.recognitionLevel = .accurate
        // Tags are part numbers and abbreviations; language correction "fixes" them into words.
        text.usesLanguageCorrection = false
        text.recognitionLanguages = ["en-US"]
        do {
            try handler.perform([text])
        } catch {
            problems.append("text: \(error.localizedDescription)")
        }
        let lines = (text.results ?? []).compactMap { observation -> TagTextLine? in
            guard let best = observation.topCandidates(1).first else { return nil }
            return TagTextLine(text: best.string, box: observation.boundingBox, confidence: best.confidence)
        }

        var codes: [(payload: String, box: CGRect)] = []
        if wantBarcodes {
            // The newest detector needs hardware the Simulator lacks; older ones do not, so
            // step back through them rather than go without the barcode.
            let revisions = VNDetectBarcodesRequest.supportedRevisions.sorted(by: >)
            for revision in revisions {
                let bars = VNDetectBarcodesRequest()
                bars.revision = revision
                bars.symbologies = [.code128]
                do {
                    try handler.perform([bars])
                } catch {
                    if revision == revisions.last { problems.append("barcode: \(error.localizedDescription)") }
                    continue
                }
                codes = (bars.results ?? []).compactMap { observation in
                    guard let payload = observation.payloadStringValue else { return nil }
                    return (payload, observation.boundingBox)
                }
                break
            }
        }
        return (lines, codes, problems, text.revision)
    }

    /// An upright copy of a whole photo at a given pixel width, for the self-test's raw reads.
    static func resized(_ image: CGImage, orientation: CGImagePropertyOrientation, width: CGFloat) -> CGImage? {
        UprightPhoto(image, orientation: orientation).render(region: CGRect(x: 0, y: 0, width: 1, height: 1), width: width, magnification: 1)
    }

    /// Nothing more to gain from another read: the tag has its number, a price, and, if it
    /// is a clearance tag, both its date and its WAS price (unless the WAS price is past
    /// settling: a tiny tag never gets one, nor does a tag whose reads contradict each other).
    private static func isSettled(_ tag: TagRules.FoundTag, tiny: Bool, closerReads: Int) -> Bool {
        let reading = tag.reading
        guard reading.sku != nil, reading.priceCents != nil else { return false }
        if reading.hasClearanceMarks {
            // A WAS price that four closer reads could not make out is not worth three more.
            let wasIsDone = tiny || tag.wasIsContested || reading.wasCents != nil || closerReads >= wasReadsTried
            return reading.tagDate != nil && wasIsDone
        }
        // With no marks, the small print must have been read before their absence means anything.
        return reading.smallPrintWasRead
    }

    /// Text (and optionally barcodes) of one region of the photo, read from a crop drawn at
    /// `closeReadWidth` times `magnification`, with boxes given in the whole photo's terms.
    private static func read(region: CGRect, of photo: UprightPhoto, magnification: CGFloat, barcodes: Bool)
        -> (lines: [TagTextLine], barcodes: [(payload: String, box: CGRect)])? {
        guard region.width > 0.02, region.height > 0.02,
              let image = photo.render(region: region, width: closeReadWidth, magnification: magnification) else { return nil }
        let seen = recognize(image, barcodes: barcodes)
        func toPhoto(_ box: CGRect) -> CGRect {
            CGRect(x: region.minX + box.minX * region.width, y: region.minY + box.minY * region.height,
                   width: box.width * region.width, height: box.height * region.height)
        }
        let lines = seen.lines.map { TagTextLine(text: $0.text, box: toPhoto($0.box), confidence: $0.confidence) }
        guard !lines.isEmpty else { return nil }
        return (lines, seen.barcodes.map { ($0.payload, toPhoto($0.box)) })
    }

    /// Reads one tag again from a crop that brings it to a comfortable size. Small print that
    /// came out garbled in the wide shot (a SKU, a date, a WAS price) often reads cleanly here.
    private static func readCloser(_ tag: TagRules.FoundTag, in photo: UprightPhoto, magnification: CGFloat, now: Date, aspect: CGFloat) -> TagRules.FoundTag? {
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        let crop = tag.rect.insetBy(dx: -tag.rect.width * 0.03, dy: -tag.rect.height * 0.03).intersection(unit)
        guard !crop.isNull, let seen = read(region: crop, of: photo, magnification: magnification, barcodes: tag.reading.barcode == nil) else { return nil }
        var barcode: (payload: String, box: CGRect)?
        if let payload = tag.reading.barcode, let box = tag.barcodeBox {
            barcode = (payload, box)
        } else if let found = seen.barcodes.first(where: { BarcodeNormalizer.shelfTagSKU($0.payload) != nil }) {
            barcode = found
        }
        return TagRules.readHomeDepotTag(lines: seen.lines, barcode: barcode, rect: tag.rect, now: now, aspect: aspect)
    }

    /// A tag that was read only once. What one read can be trusted with stays: the barcode
    /// and the UPC digits check themselves, and words are rarely misread into other words. What
    /// needs a second opinion (prices, the date, a SKU known only from its print) is emptied.
    private static func unconfirmed(_ tag: TagRules.FoundTag) -> TagRules.FoundTag {
        var tag = tag
        var reading = tag.reading
        reading.priceCents = nil
        reading.priceIsInferred = false
        reading.wasCents = nil
        reading.tagDate = nil
        if reading.barcode == nil { reading.sku = nil }
        reading.kind = TagRules.kind(of: reading)
        tag.reading = reading
        tag.pennyCheckArea = nil
        return tag
    }

    /// Combines the first read of a tag with its closer reads.
    ///
    /// The tags' heavy price lettering is read wrongly now and then, and with full confidence:
    /// one $29.88 came back as $29.38, $29.80 and $29.88 at three sizes. So a price, a date or
    /// a locator counts only when two reads agree on it and they outnumber all the reads that
    /// say otherwise; if not, the field stays empty. On a tiny tag the price and the date need
    /// three reads and no read that says otherwise: at that size the same misread repeats from
    /// one read to the next. A SKU known only from its print (no barcode) is held to that at any
    /// size; on one tiny tag three reads of five agreed on 0000-314-261 for 0000-514-261.
    ///
    /// The WAS price is held to more, because majorities have been wrong about it: $429.00 read
    /// as $420.00 at two sizes outvoted the one correct read. It needs `wasReadsNeeded` reads
    /// that agree and not one that disagrees, and a read that came back unclean ("52988",
    /// "<4368") disagrees too when its digits are not the agreed ones. On a tiny tag it is left
    /// out altogether: at that size every read returned the same wrong digit ($32.98 as $37.98).
    private static func merge(first: TagRules.FoundTag, closer: [TagRules.FoundTag], tiny: Bool) -> TagRules.FoundTag {
        let reads = [first] + closer
        let agreement = closer.isEmpty ? 1 : 2
        var needed = closer.isEmpty ? 1 : tiny ? 3 : 2
        var merged = first
        var reading = first.reading

        /// The value most reads agree on, if enough do and they are more than half of the
        /// reads that offered any value; with `unanimous`, only if no read offered another.
        func agreed<Value: Hashable>(unanimous: Bool = false, _ value: (TagReading) -> Value?) -> Value? {
            TagRules.agreed(reads.map { value($0.reading) }, needed: needed, unanimous: unanimous)
        }
        /// For fields where a wrong value does little harm: the commonest reading.
        func commonest<Value: Hashable>(_ value: (TagReading) -> Value?) -> Value? {
            var votes: [Value: Int] = [:]
            var order: [Value] = []
            for read in reads.reversed() {
                guard let value = value(read.reading) else { continue }
                if votes[value] == nil { order.append(value) }
                votes[value, default: 0] += 1
            }
            return order.max { votes[$0, default: 0] < votes[$1, default: 0] }
        }

        reading.barcode = reads.lazy.compactMap(\.reading.barcode).first
        if let payload = reading.barcode, let sku = BarcodeNormalizer.shelfTagSKU(payload) {
            reading.sku = sku
        } else {
            // A SKU known only from its print looks an item up, so a wrong one does real harm.
            reading.sku = agreed(unanimous: true) { $0.sku }
        }
        reading.tagDate = agreed(unanimous: tiny) { $0.tagDate }
        let was = TagRules.agreedWas(reads.map { ($0.reading.wasCents, $0.wasPrint) }, needed: closer.isEmpty ? 1 : wasReadsNeeded)
        reading.wasCents = tiny ? nil : was.cents
        merged.wasIsContested = was.isContested
        let printed = agreed(unanimous: tiny) { $0.priceIsInferred ? nil : $0.priceCents }
        // Words and locators are less easily mistaken than prices; two reads will do.
        needed = agreement
        // The UPC carries its own check digit, so one clean read is enough.
        reading.upc = commonest { $0.upc }
        reading.title = commonest { $0.title }
        reading.model = agreed { $0.model }
        let locator = agreed { read in read.aisle.map { [$0, read.bay ?? ""] } }
        reading.aisle = locator?.first
        reading.bay = locator.flatMap { $0.count > 1 && !$0[1].isEmpty ? $0[1] : nil }
        reading.saysClearance = reads.contains { $0.reading.saysClearance }
        reading.hasWasMarker = reads.contains { $0.reading.hasWasMarker }
        reading.smallPrintWasRead = reads.contains { $0.reading.smallPrintWasRead }
        reading.lines = reads.map(\.reading.lines).max { $0.count < $1.count } ?? reading.lines

        // Price. A dollar price needs agreement like the rest; a penny inferred from the layout
        // also needs that no read saw anything price-like where the ¢ should be.
        let sawPrice = reads.contains { $0.sawUnreadPrice || ($0.reading.priceCents != nil && !$0.reading.priceIsInferred) }
        let inferring = reads.filter(\.reading.priceIsInferred)
        merged.pennyCheckArea = nil
        if let printed {
            reading.priceCents = printed
            reading.priceIsInferred = false
        } else if !sawPrice, inferring.count >= agreement, reading.hasClearanceMarks {
            reading.priceCents = 1
            reading.priceIsInferred = true
            merged.pennyCheckArea = inferring.last?.pennyCheckArea
        } else {
            reading.priceCents = nil
            reading.priceIsInferred = false
        }
        if let price = reading.priceCents, let was = reading.wasCents, was <= price { reading.wasCents = nil }

        reading.kind = TagRules.kind(of: reading)
        merged.reading = reading
        merged.textBoxes = reads.flatMap(\.textBoxes)
        merged.barcodeBox = reads.lazy.compactMap(\.barcodeBox).first
        merged.sawUnreadPrice = sawPrice
        merged.needsCloserLook = false
        return merged
    }

    // MARK: Paper colour

    /// Paper colour of the region around a tag's text, ignoring ink and the black title banner.
    ///
    /// Text is always printed on the tag, so the paper right around each line is the safest
    /// place to sample: it cannot be the orange shelf beam or the cardboard behind. Dark pixels
    /// (ink, banner, barcode bars) are dropped, and the median of what is left is classified.
    /// `boxes` are Vision-normalized rectangles in `image`, which must already be upright.
    static func paperColor(in image: CGImage, around boxes: [CGRect]) -> (color: TagColor, confidence: Double, rgb: [Double])? {
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        let aspect = CGFloat(image.width) / CGFloat(max(image.height, 1))
        // Grow each box by a third of its height on every side, to take in the paper around it.
        let grown = boxes.compactMap { box -> CGRect? in
            let rect = box.standardized
            guard rect.width > 0, rect.height > 0 else { return nil }
            let margin = rect.height * 0.35
            let around = rect.insetBy(dx: -margin / aspect, dy: -margin).intersection(unit)
            return around.isNull ? nil : around
        }
        guard let first = grown.first else { return nil }
        let region = grown.reduce(first) { $0.union($1) }
        guard let bitmap = Bitmap(image, region: region, maxSide: 256) else { return nil }

        var samples: [(r: UInt8, g: UInt8, b: UInt8, light: Int)] = []
        samples.reserveCapacity(bitmap.width * bitmap.height / 2)
        for y in 0..<bitmap.height {
            // Bitmap rows run top to bottom; normalized y runs bottom to top.
            let ny = region.maxY - (CGFloat(y) + 0.5) / CGFloat(bitmap.height) * region.height
            let rowBoxes = grown.filter { $0.minY <= ny && ny <= $0.maxY }
            guard !rowBoxes.isEmpty else { continue }
            for x in 0..<bitmap.width {
                let nx = region.minX + (CGFloat(x) + 0.5) / CGFloat(bitmap.width) * region.width
                guard rowBoxes.contains(where: { $0.minX <= nx && nx <= $0.maxX }) else { continue }
                let pixel = bitmap.pixel(x, y)
                samples.append((pixel.r, pixel.g, pixel.b, light(pixel.r, pixel.g, pixel.b)))
            }
        }
        guard samples.count >= 40 else { return nil }

        // Keep the paper: pixels close to the brightest ones. Ink is far darker; the grey rim
        // around each letter is cut too, so it does not muddy the colour.
        let lights = samples.map(\.light).sorted()
        let bright = lights[min(lights.count - 1, lights.count * 9 / 10)]
        let paper = samples.filter { $0.light * 10 >= bright * 7 }
        guard paper.count >= 20 else { return nil }
        func median(_ values: [UInt8]) -> Double {
            Double(values.sorted()[values.count / 2]) / 255
        }
        let rgb = [median(paper.map(\.r)), median(paper.map(\.g)), median(paper.map(\.b))]
        let verdict = classify(rgb: rgb)
        return (verdict.color, verdict.confidence, rgb)
    }

    /// Names a paper colour from its sRGB value, with a confidence that says how far the name
    /// can be trusted. `TagRules` names a label by its colour only at 0.6 and above.
    ///
    /// Saturation does most of the work. Tag yellow is a very saturated colour (its blue
    /// channel is nearly empty), and dimming a photo does not change saturation; white paper
    /// under neutral light has almost none. In between the two cannot be told apart from the
    /// paper alone: white paper under warm light and yellow paper washed out by haze or glare
    /// both come out as a weak warm tint (measured: white under tungsten light reaches hue 47,
    /// saturation 0.55; yellow in a hazy photo falls to hue 50, saturation 0.15). So a warm tint
    /// that is neither nearly absent nor strong gets a name with a confidence below 0.6, never a
    /// guess. Light strong enough to push yellow across into orange (sodium light) gets the same
    /// treatment near the line between them.
    static func classify(rgb: [Double]) -> (color: TagColor, confidence: Double) {
        guard rgb.count == 3 else { return (.unknown, 0) }
        let r = rgb[0], g = rgb[1], b = rgb[2]
        let high = max(r, g, b), low = min(r, g, b)
        // Too dark to tell paper from shadow.
        guard high >= 0.2 else { return (.unknown, 0) }
        let saturation = (high - low) / high
        var hue = 0.0
        if high > low {
            if high == r {
                hue = 60 * ((g - b) / (high - low))
            } else if high == g {
                hue = 60 * (2 + (b - r) / (high - low))
            } else {
                hue = 60 * (4 + (r - g) / (high - low))
            }
            if hue < 0 { hue += 360 }
        }
        func rounded(_ value: Double) -> Double { (value * 100).rounded() / 100 }

        let isWarmTint = hue >= warmHues.lowerBound && hue <= warmHues.upperBound
        if saturation < (isWarmTint ? neutralSaturation : whiteSaturation) {
            // Clearly neutral. Dim white paper reads as grey; still white, a little less surely.
            return (.white, high >= 0.45 ? 0.95 : 0.7)
        }
        if saturation < colourSaturation {
            if isWarmTint {
                // Warm-lit white or washed-out yellow: white is the likelier, but not by much.
                let depth = (saturation - neutralSaturation) / (colourSaturation - neutralSaturation)
                return (.white, rounded(0.58 - 0.28 * depth))
            }
            // A cool or green tint is only ever white paper in tinted light, down to a point.
            let depth = (saturation - whiteSaturation) / (colourSaturation - whiteSaturation)
            return (.white, rounded(0.8 - 0.5 * depth))
        }
        let bands: [(upTo: Double, color: TagColor)] = [
            (15, .red), (40, .orange), (85, .yellow), (165, .green), (265, .blue), (290, .other), (345, .pink), (360, .red),
        ]
        var lower = 0.0
        for band in bands {
            if hue < band.upTo {
                // Surer the further the hue is from the next colour over: under 0.6 within
                // `margin` degrees of the line, full trust a few degrees beyond that. Orange
                // gets a wider margin on its yellow side, because that stretch is where strong
                // warm light puts yellow and white paper alike.
                func trust(_ edge: Double, margin: Double) -> Double {
                    edge < margin ? min(0.59, 0.4 + 0.19 * edge / margin) : min(1, 0.6 + (edge - margin) * 0.16)
                }
                let hueTrust = band.color == .red ? 1 : min(trust(hue - lower, margin: 5.5),
                                                              trust(band.upTo - hue, margin: band.color == .orange ? 10 : 5.5))
                // Full trust only at `strongSaturation` and above; under it, never as much as 0.6.
                let depthTrust = saturation >= strongSaturation ? 1
                    : 0.3 + 0.29 * (saturation - colourSaturation) / (strongSaturation - colourSaturation)
                return (band.color, rounded(hueTrust * depthTrust))
            }
            lower = band.upTo
        }
        return (.other, 0.3)
    }

    /// Below this saturation paper with a cool or green tint is plainly white.
    static let whiteSaturation = 0.2
    /// Hues from orange to yellow-green, where white paper in warm light and washed-out yellow
    /// paper overlap, and the saturation below which paper tinted that way is plainly white.
    /// Measured: white paper that came out warm-tinted this weakly, 0.00–0.06; yellow tags in a
    /// very hazy photo, 0.10–0.19. (A cool tint is no such risk: white paper measured 0.13–0.15
    /// with one, and yellow paper never has it.)
    static let warmHues = 15.0...75.0
    static let neutralSaturation = 0.1
    /// At or above this saturation the paper is called a colour rather than tinted white, and
    /// at or above `strongSaturation` the call is trusted. Measured: tag yellow is 0.60–0.99 in
    /// any light short of haze; white paper reaches 0.32 under very warm light and 0.55 under
    /// tungsten light.
    static let colourSaturation = 0.39
    static let strongSaturation = 0.6

    /// Share of an area of the tag (0...1) covered by heavy ink: dark marks at least `minStroke`
    /// thick (a normalized width). Printed price digits have strokes around 5% of the tag's
    /// width; the pen marks stores make on tags (circles, counts) are far thinner and are
    /// ignored, however much of the paper they cover.
    static func inkShare(in image: CGImage, area: CGRect, paperRGB: [Double]?, minStroke: CGFloat) -> Double? {
        let unit = CGRect(x: 0, y: 0, width: 1, height: 1)
        let region = area.standardized.intersection(unit)
        guard !region.isNull, region.width > 0, region.height > 0, let bitmap = Bitmap(image, region: region, maxSide: 200) else { return nil }
        let width = bitmap.width, height = bitmap.height
        var lights = [Int](repeating: 0, count: width * height)
        for y in 0..<height {
            for x in 0..<width {
                let pixel = bitmap.pixel(x, y)
                lights[y * width + x] = light(pixel.r, pixel.g, pixel.b)
            }
        }
        var paperLight = 0
        if let paperRGB, paperRGB.count == 3 {
            let bytes = paperRGB.map { UInt8(max(0, min(255, $0 * 255))) }
            paperLight = light(bytes[0], bytes[1], bytes[2])
        }
        if paperLight == 0 {
            let sorted = lights.sorted()
            paperLight = sorted[min(sorted.count - 1, sorted.count * 9 / 10)]
        }
        // Running totals of dark pixels, so "is this whole square dark?" is four lookups.
        var totals = [Int](repeating: 0, count: (width + 1) * (height + 1))
        for y in 0..<height {
            var row = 0
            for x in 0..<width {
                if lights[y * width + x] * 2 < paperLight { row += 1 }
                totals[(y + 1) * (width + 1) + x + 1] = totals[y * (width + 1) + x + 1] + row
            }
        }
        let side = max(2, Int((minStroke / region.width * CGFloat(width)).rounded()))
        guard side < width, side < height else { return 0 }
        // Mark every pixel that lies inside some fully dark square of that side.
        var heavy = [Bool](repeating: false, count: width * height)
        for y in 0...(height - side) {
            for x in 0...(width - side) {
                let dark = totals[(y + side) * (width + 1) + x + side] - totals[y * (width + 1) + x + side]
                    - totals[(y + side) * (width + 1) + x] + totals[y * (width + 1) + x]
                guard dark == side * side else { continue }
                for row in y..<(y + side) {
                    for column in x..<(x + side) { heavy[row * width + column] = true }
                }
            }
        }
        return Double(heavy.filter { $0 }.count) / Double(width * height)
    }

    /// Perceived lightness of a pixel, 0...255.
    private static func light(_ r: UInt8, _ g: UInt8, _ b: UInt8) -> Int {
        (Int(r) * 299 + Int(g) * 587 + Int(b) * 114) / 1000
    }
}

/// A photo turned the right way up, from which whole or cropped copies can be drawn at any size.
private nonisolated struct UprightPhoto: @unchecked Sendable {
    private let source: CGImage
    private let upright: CIImage
    private let needsRender: Bool
    /// Width of the upright photo in its own pixels.
    var pixelWidth: CGFloat { upright.extent.width }
    /// Thread-safe by Core Image's contract; one context is reused because making one is slow.
    private static let context = CIContext(options: [.cacheIntermediates: false])

    init(_ image: CGImage, orientation: CGImagePropertyOrientation) {
        source = image
        let oriented = CIImage(cgImage: image).oriented(orientation)
        upright = oriented.transformed(by: CGAffineTransform(translationX: -oriented.extent.minX, y: -oriented.extent.minY))
        needsRender = orientation != .up
    }

    /// The whole photo, upright, no longer than `maxLongSide` on its long side.
    func render(maxLongSide: CGFloat) -> CGImage? {
        let extent = upright.extent
        let longSide = max(extent.width, extent.height)
        guard longSide > 0 else { return nil }
        if !needsRender, longSide <= maxLongSide { return source }
        return draw(upright, scale: min(1, maxLongSide / longSide))
    }

    /// A region (normalized, origin bottom-left) scaled to `width` pixels, enlarging at most
    /// 3.2×, then by `magnification` (1 or less).
    func render(region: CGRect, width: CGFloat, magnification: CGFloat) -> CGImage? {
        let extent = upright.extent
        let pixels = CGRect(x: region.minX * extent.width, y: region.minY * extent.height,
                            width: region.width * extent.width, height: region.height * extent.height).integral.intersection(extent)
        guard pixels.width >= 8, pixels.height >= 8 else { return nil }
        let cropped = upright.cropped(to: pixels)
            .transformed(by: CGAffineTransform(translationX: -pixels.minX, y: -pixels.minY))
        return draw(cropped, scale: min(3.2, width / pixels.width) * magnification)
    }

    private func draw(_ image: CIImage, scale: CGFloat) -> CGImage? {
        guard image.extent.width >= 1, image.extent.height >= 1,
              let space = CGColorSpace(name: CGColorSpace.sRGB),
              let exact = Self.context.createCGImage(image, from: image.extent, format: .RGBA8, colorSpace: space) else { return nil }
        guard abs(scale - 1) > 0.01 else { return exact }
        // Resized with Core Graphics' smooth interpolation: sharper resampling rings around the
        // heavy price lettering and the text reader then misreads it more often.
        let width = max(1, Int((image.extent.width * scale).rounded(.down)))
        let height = max(1, Int((image.extent.height * scale).rounded(.down)))
        guard let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
                                      space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        context.interpolationQuality = .high
        context.draw(exact, in: CGRect(x: 0, y: 0, width: width, height: height))
        return context.makeImage()
    }
}

/// A small RGBA copy of part of an image, for looking at pixels directly.
private nonisolated struct Bitmap {
    let width: Int
    let height: Int
    private let bytes: [UInt8]

    /// Copies `region` (normalized, origin bottom-left) of an upright image, shrunk so its long
    /// side is at most `maxSide`.
    init?(_ image: CGImage, region: CGRect, maxSide: Int) {
        let imageWidth = CGFloat(image.width), imageHeight = CGFloat(image.height)
        // CGImage cropping counts rows from the top.
        let pixels = CGRect(x: region.minX * imageWidth, y: (1 - region.maxY) * imageHeight,
                            width: region.width * imageWidth, height: region.height * imageHeight)
            .integral.intersection(CGRect(x: 0, y: 0, width: imageWidth, height: imageHeight))
        guard pixels.width >= 2, pixels.height >= 2, let cropped = image.cropping(to: pixels) else { return nil }
        let scale = min(1, CGFloat(maxSide) / max(pixels.width, pixels.height))
        let width = max(1, Int(pixels.width * scale)), height = max(1, Int(pixels.height * scale))
        var bytes = [UInt8](repeating: 0, count: width * height * 4)
        guard let space = CGColorSpace(name: CGColorSpace.sRGB) else { return nil }
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
                                          bytesPerRow: width * 4, space: space,
                                          bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return false }
            context.interpolationQuality = .medium
            context.draw(cropped, in: CGRect(x: 0, y: 0, width: width, height: height))
            return true
        }
        guard drawn else { return nil }
        self.width = width
        self.height = height
        self.bytes = bytes
    }

    /// Row 0 is the top of the region.
    func pixel(_ x: Int, _ y: Int) -> (r: UInt8, g: UInt8, b: UInt8) {
        let offset = (y * width + x) * 4
        return (bytes[offset], bytes[offset + 1], bytes[offset + 2])
    }
}
