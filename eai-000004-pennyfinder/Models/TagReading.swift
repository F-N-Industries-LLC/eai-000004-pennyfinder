import CoreGraphics
import Foundation

/// The colour of the paper a shelf tag is printed on.
///
/// Colour is a weak clue on its own: clearance tags are usually yellow, but regular and promo
/// labels print on yellow too, and stores print clearance on white stock when yellow runs out.
nonisolated enum TagColor: String, Codable, CaseIterable, Sendable {
    case yellow, white, orange, green, blue, red, pink, other, unknown

    var displayName: String {
        switch self {
        case .yellow: "Yellow"
        case .white: "White"
        case .orange: "Orange"
        case .green: "Green"
        case .blue: "Blue"
        case .red: "Red"
        case .pink: "Pink"
        case .other: "Other color"
        case .unknown: "Color not read"
        }
    }
}

/// What kind of shelf tag this is, judged by what is printed on it rather than by its colour.
nonisolated enum TagKind: String, Codable, Sendable {
    /// Clearance marks and the retailer's bottom price: 1¢ at Home Depot, 2¢ (or less) at
    /// Lowe's, where it is not called a penny (see `TagRules.kindName`). On a saved reading
    /// this is also the kind of a Home Depot tag whose 1¢ was only worked out from its layout
    /// (`TagReading.priceIsInferred`), which no screen may call a penny tag: show
    /// `TagRules.assess`, whose kind for such a tag is `.clearance` with `looksLikePenny`.
    case penny
    /// A WAS price, normally with a date, or the word CLEARANCE, whatever the paper colour.
    case clearance
    /// Yellow paper with no date and no WAS price: a regular or promotional label.
    case promo
    /// White paper with no clearance marks.
    case regular
    /// Not enough was read to say.
    case unknown

    var displayName: String {
        switch self {
        case .penny: "Penny tag"
        case .clearance: "Clearance tag"
        case .promo: "Promo label"
        case .regular: "Regular label"
        case .unknown: "Unrecognized tag"
        }
    }
}

/// Everything read off one shelf tag in one photo.
///
/// A field is nil when it was not read with confidence; nothing here is guessed.
nonisolated struct TagReading: Codable, Hashable, Identifiable, Sendable {
    var id: UUID
    var retailer: Retailer
    var capturedAt: Date

    var color: TagColor
    /// 0...1. Low when the paper sits between two colours (white under warm light, say).
    var colorConfidence: Double
    /// The paper colour as sRGB 0...1, for showing a swatch.
    var paperRGB: [Double]?

    var title: String?
    var priceCents: Int?
    var wasCents: Int?
    /// The date printed above the SKU on clearance tags.
    var tagDate: Date?
    /// Digits only. Home Depot: 10 digits, or 6 when the tag shows 0000-xxx-xxx.
    var sku: String?
    /// The 12 digits printed under the barcode (the package UPC), check digit verified.
    var upc: String?
    var model: String?
    var aisle: String?
    var bay: String?
    /// The word CLEARANCE is printed on the tag (newer Home Depot tags, beside the UPC digits).
    var saysClearance: Bool
    /// Raw payload of the tag's own barcode. This is the shelf-tag code, not the package UPC.
    var barcode: String?
    /// Every text line read, top to bottom, for a "what the camera read" disclosure.
    var lines: [String]

    var kind: TagKind
    var storeNumber: String?
    var photoFile: String?

    /// A "WAS" marker was seen, even if the amount under it could not be read.
    var hasWasMarker: Bool
    /// The 1¢ price was worked out from the tag's layout (the big "1¢" mark is a drawing the
    /// text reader cannot read) rather than read as text. Worth a glance at the price box.
    var priceIsInferred: Bool
    /// The tag took up little of the photo. Small print in the tags' heavy lettering is the
    /// least reliable thing to read, so prices from such a tag deserve a closer photo.
    var isSmallInPhoto: Bool
    /// The tag's small print came through in at least one read: the UPC digits or the
    /// AISLE / BAY header (on a Lowe's tag, the item or model line). Without that proof a
    /// missing date or WAS price says nothing, because it may simply not have been read, and
    /// the tag is never called a promo or regular label.
    var smallPrintWasRead: Bool

    init(
        id: UUID = UUID(), retailer: Retailer, capturedAt: Date,
        color: TagColor = .unknown, colorConfidence: Double = 0, paperRGB: [Double]? = nil,
        title: String? = nil, priceCents: Int? = nil, wasCents: Int? = nil, tagDate: Date? = nil,
        sku: String? = nil, upc: String? = nil, model: String? = nil, aisle: String? = nil, bay: String? = nil,
        saysClearance: Bool = false, barcode: String? = nil, lines: [String] = [],
        kind: TagKind = .unknown, storeNumber: String? = nil, photoFile: String? = nil,
        hasWasMarker: Bool = false, priceIsInferred: Bool = false, isSmallInPhoto: Bool = false,
        smallPrintWasRead: Bool = false
    ) {
        self.id = id
        self.retailer = retailer
        self.capturedAt = capturedAt
        self.color = color
        self.colorConfidence = colorConfidence
        self.paperRGB = paperRGB
        self.title = title
        self.priceCents = priceCents
        self.wasCents = wasCents
        self.tagDate = tagDate
        self.sku = sku
        self.upc = upc
        self.model = model
        self.aisle = aisle
        self.bay = bay
        self.saysClearance = saysClearance
        self.barcode = barcode
        self.lines = lines
        self.kind = kind
        self.storeNumber = storeNumber
        self.photoFile = photoFile
        self.hasWasMarker = hasWasMarker
        self.priceIsInferred = priceIsInferred
        self.isSmallInPhoto = isSmallInPhoto
        self.smallPrintWasRead = smallPrintWasRead
    }

    private enum CodingKeys: String, CodingKey {
        case id, retailer, capturedAt, color, colorConfidence, paperRGB, title, priceCents, wasCents, tagDate
        case sku, upc, model, aisle, bay, saysClearance, barcode, lines, kind, storeNumber, photoFile
        case hasWasMarker, priceIsInferred, isSmallInPhoto, smallPrintWasRead
    }

    /// Readings are saved to disk and read back by later builds, and one reading that fails to
    /// decode takes the whole saved file with it. So only the two fields a reading cannot exist
    /// without are required; everything else falls back to "not read" when it is missing (a
    /// file written before the field existed) or holds a colour or kind this build does not know.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        retailer = try container.decode(Retailer.self, forKey: .retailer)
        capturedAt = try container.decode(Date.self, forKey: .capturedAt)
        color = (try? container.decodeIfPresent(TagColor.self, forKey: .color)) ?? .unknown
        colorConfidence = try container.decodeIfPresent(Double.self, forKey: .colorConfidence) ?? 0
        paperRGB = try container.decodeIfPresent([Double].self, forKey: .paperRGB)
        title = try container.decodeIfPresent(String.self, forKey: .title)
        priceCents = try container.decodeIfPresent(Int.self, forKey: .priceCents)
        wasCents = try container.decodeIfPresent(Int.self, forKey: .wasCents)
        tagDate = try container.decodeIfPresent(Date.self, forKey: .tagDate)
        sku = try container.decodeIfPresent(String.self, forKey: .sku)
        upc = try container.decodeIfPresent(String.self, forKey: .upc)
        model = try container.decodeIfPresent(String.self, forKey: .model)
        aisle = try container.decodeIfPresent(String.self, forKey: .aisle)
        bay = try container.decodeIfPresent(String.self, forKey: .bay)
        saysClearance = try container.decodeIfPresent(Bool.self, forKey: .saysClearance) ?? false
        barcode = try container.decodeIfPresent(String.self, forKey: .barcode)
        lines = try container.decodeIfPresent([String].self, forKey: .lines) ?? []
        kind = (try? container.decodeIfPresent(TagKind.self, forKey: .kind)) ?? .unknown
        storeNumber = try container.decodeIfPresent(String.self, forKey: .storeNumber)
        photoFile = try container.decodeIfPresent(String.self, forKey: .photoFile)
        hasWasMarker = try container.decodeIfPresent(Bool.self, forKey: .hasWasMarker) ?? false
        priceIsInferred = try container.decodeIfPresent(Bool.self, forKey: .priceIsInferred) ?? false
        isSmallInPhoto = try container.decodeIfPresent(Bool.self, forKey: .isSmallInPhoto) ?? false
        // A reading saved before this field existed: its UPC digits are small print too.
        let hadUPC = upc != nil
        smallPrintWasRead = try container.decodeIfPresent(Bool.self, forKey: .smallPrintWasRead) ?? hadUPC

        // Readings saved under older rules. A price of zero was a misread ("$000") that used
        // to be kept as a price; it is "not read". And a tag saved as a penny that today's
        // rules would not call one (zero cents, or 3¢ to 6¢ at Lowe's, whose bottom price is
        // 2¢) is given the kind its fields add up to now.
        if let price = priceCents, price <= 0 {
            priceCents = nil
            priceIsInferred = false
        }
        // The same misread under the WAS marker: the marker was seen, its amount was not.
        if let was = wasCents, was <= 0 {
            wasCents = nil
            hasWasMarker = true
        }
        if kind == .penny {
            let current = TagRules.kind(of: self)
            if current != .penny { kind = current }
        }
    }

    /// Whole-number percent off, when both prices were read. A price of zero is not a price.
    var percentOff: Int? {
        guard let priceCents, let wasCents, priceCents > 0, wasCents > priceCents else { return nil }
        return Int((Double(wasCents - priceCents) / Double(wasCents) * 100).rounded())
    }

    /// True when the fields that matter were read well enough to act on (at least a SKU or UPC).
    var isUsable: Bool {
        sku != nil || upc != nil
    }

    /// A WAS price (its marker, or its amount) or the word CLEARANCE: marks that only clearance
    /// tags print and that are enough on their own. A date does not count by itself: the guide
    /// pairs it with the WAS price, and a few digits that look like a date turn up elsewhere.
    var hasClearanceMarks: Bool {
        wasCents != nil || hasWasMarker || saysClearance
    }

    /// This reading as it may enter an item's price history. A price that was read off the
    /// tag goes in as it is. A price that was only worked out from the tag's layout is left
    /// out: it is an inference, and a price history holds prices somebody saw. The mark that
    /// the tag is laid out like a penny tag (`priceIsInferred`) stays, so screens can still
    /// say so, and nothing else changes (same id). A price of zero or less is no price either
    /// (the reader and the edit sheet never give one; this is for a reading built in code).
    var forPriceHistory: TagReading {
        guard priceIsInferred || (priceCents ?? 1) <= 0 else { return self }
        var copy = self
        copy.priceCents = nil
        copy.kind = TagRules.kind(of: copy)
        return copy
    }

    /// The best number to look the item up with: the package UPC when read, else the SKU.
    var lookupCode: String? {
        upc ?? sku
    }

    var locationInStore: String? {
        switch (aisle, bay) {
        case let (aisle?, bay?): "Aisle \(aisle), Bay \(bay)"
        case let (aisle?, nil): "Aisle \(aisle)"
        default: nil
        }
    }
}

/// Where a clearance item sits in the markdown run, as a rough mental model (not a schedule).
nonisolated enum MarkdownStage: String, Codable, Sendable, Comparable, CaseIterable {
    case unknown, early, middle, late, penny

    private var rank: Int {
        switch self {
        case .unknown: 0
        case .early: 1
        case .middle: 2
        case .late: 3
        case .penny: 4
        }
    }

    static func < (lhs: MarkdownStage, rhs: MarkdownStage) -> Bool { lhs.rank < rhs.rank }

    /// Home Depot's name for the stage. The stage table is from the guide to Home Depot's
    /// markdowns, so it is never shown for a Lowe's tag (`TagAssessment.stageNote` is nil).
    var label: String {
        switch self {
        case .unknown: "Stage unknown"
        case .early: "Early markdown"
        case .middle: "Middle markdown"
        case .late: "Late markdown"
        case .penny: "Penny"
        }
    }
}

/// What a tag says its price is, worded by how the app came to know it.
///
/// One cent (two at Lowe's) is shown in price style only when a store page or the user's own
/// register result showed it. A tag is never that evidence: a tag that prints the bottom price
/// "prints 1¢", and a tag whose price was only worked out from its layout has no price at all.
nonisolated enum TagPriceLine: Hashable, Sendable {
    /// An ordinary price, read off the tag as text (or typed in by the user).
    case read(cents: Int)
    /// The tag prints the retailer's bottom price: 1¢ at Home Depot, 2¢ at Lowe's.
    case printsBottom(cents: Int)
    /// No price was read. This is also what a tag laid out like a penny tag gets.
    case notRead

    /// "$16.00", "Tag prints 1¢" or "Not read". An amount under a dollar that is not the
    /// bottom price (1¢ on a Lowe's tag, whose bottom price is 2¢) is in cents, never "$0.01".
    var text: String {
        switch self {
        case .read(let cents): cents < 100 ? "\(cents)¢" : String(format: "$%d.%02d", cents / 100, cents % 100)
        case .printsBottom(let cents): "Tag prints \(cents)¢"
        case .notRead: "Not read"
        }
    }

    /// The price as a number, when one was read off the tag.
    var cents: Int? {
        switch self {
        case .read(let cents), .printsBottom(let cents): cents
        case .notRead: nil
        }
    }
}

/// One of the signals a tag can contribute, and whether this tag does.
nonisolated struct TagSignal: Hashable, Sendable {
    var title: String
    var met: Bool
}

/// A plain-language reading of one tag, following the PennyCentral guide's order of trust:
/// date first, then the WAS gap, then the aisle/bay locator. Price endings are not used.
///
/// Everything here claims only what was read. A Home Depot tag that is laid out like a penny
/// tag, with no price read from it, is a clearance tag with `looksLikePenny` set: its kind,
/// stage and signals come from the marks that were read (the WAS price, the date), never
/// from the 1¢ nobody read. The saved `TagReading` still carries `kind == .penny` and
/// `priceIsInferred` for such a tag; screens show this assessment, not those two fields.
nonisolated struct TagAssessment: Hashable, Sendable {
    /// What the print on the tag supports. `.penny` only when the bottom price was read as
    /// text or confirmed by the user.
    var kind: TagKind
    /// The tag is laid out like a Home Depot penny tag, but no price was read from it.
    var looksLikePenny: Bool
    var stage: MarkdownStage
    /// Nil when no price was read, and for a bottom price (a percentage says nothing there).
    var percentOff: Int?
    var daysSinceTagDate: Int?
    /// For example "Clearance tag · late markdown", "Yellow label, not clearance",
    /// "Penny tag (1¢)", "Looks like a penny tag", "Bottom-price tag (2¢)" (Lowe's).
    var headline: String
    /// A short name for a list row: the kind's name at this retailer, or "Looks like a penny tag".
    var name: String
    /// What the price slot says.
    var price: TagPriceLine
    /// What to say under a bottom price or under a price that was not read. Nil for an
    /// ordinary price.
    var priceCaution: String?
    /// "64 days ago · 9 weeks on clearance". Elapsed weeks, never "week 10".
    var age: String?
    /// Home Depot clearance tags only: where the tag date puts the item against the 7 to 13
    /// weeks after it. Lowe's publishes no pattern, so a Lowe's tag gets its age and no more.
    var windowNote: String?
    /// Home Depot clearance tags only: one sentence on the stage this tag reads as.
    var stageNote: String?
    /// Observations, strongest first (date age, WAS gap, color note...).
    var points: [String]
    /// Things to be careful about (which barcode to scan, ".01 is not a penny"...).
    var warnings: [String]
    /// How many of `signalChecks` this tag meets.
    var signals: Int
    /// The signals a tag of this retailer can contribute. Home Depot: clearance marks, a date
    /// at least seven weeks old, 60% off or more (or the tag prints 1¢). Lowe's has no dated
    /// pattern, so the date is not one of its signals.
    var signalChecks: [TagSignal]
    /// The fields that were read off the tag, and the ones that were not, in plain words
    /// ("price", "WAS price", "date"...), for saying what a reading does and does not hold.
    var fieldsRead: [String]
    var fieldsNotRead: [String]
}

/// One line of text found in a photo.
nonisolated struct TagTextLine: Hashable, Sendable {
    var text: String
    /// Vision-normalized (0...1 on each axis), origin bottom-left.
    var box: CGRect
    var confidence: Float
}
