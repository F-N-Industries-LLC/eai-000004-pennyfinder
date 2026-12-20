import Foundation
import Observation

/// One reading of an item's price, from whichever source saw it.
///
/// A reading says what kind of price it is, because the kinds are not interchangeable:
///
/// - `.site` is the retailer's page for the user's store. With `isOnlineOnly` set it is only
///   the ONLINE price: Home Depot marked the item as in-store clearance and did not show the
///   store's clearance price.
/// - `.tag` is a shelf tag the user photographed (`tagID` names the reading). With
///   `isInferred` set the price was worked out from the tag's layout, not read as text.
/// - `.record` is a third party's record (PennyCentral), which has an age.
/// - `.register` is what the register charged, from the user's own log (`outcomeID` names
///   the result).
///
/// Which of these may be shown or compared as the item's price is decided in one place,
/// `TrackLog.countsAsPrice(_:)`.
struct PriceObservation: Codable, Hashable, Identifiable, Sendable {
    enum Source: String, Codable, Sendable {
        /// The retailer's page for the user's store.
        case site
        /// A shelf tag read by the camera.
        case tag
        /// A third-party record (PennyCentral's Clearance Finder).
        case record
        /// What the register charged, from the user's own log.
        case register

        var label: String {
            switch self {
            case .site: "Store page"
            case .tag: "Shelf tag"
            case .record: "PennyCentral record"
            case .register: "Register"
            }
        }
    }

    var id = UUID()
    var date: Date
    var source: Source
    var priceCents: Int?
    var wasCents: Int?
    var stock: Int?
    var stockNote: String?
    var storeNumber: String?
    // The fields below were added after readings were first saved. They are decoded
    // tolerantly (see the extension), so a file written before them still loads.
    /// A shelf tag's price that was worked out from the tag's layout, not read as text
    /// (`TagReading.priceIsInferred`). An inference, never a price.
    var isInferred = false
    /// A store page price that is only the online price: the page marked the item as
    /// in-store clearance and hid the store's price (`ProductSnapshot.clearancePriceHidden`).
    var isOnlineOnly = false
    /// For a shelf tag reading, the `TagReading` it came from. Saving that reading again (a
    /// correction) replaces this entry; deleting the tag removes it.
    var tagID: UUID?
    /// For a register reading, the `RegisterOutcome` it came from. Deleting the result
    /// removes this entry.
    var outcomeID: UUID?

    enum CodingKeys: String, CodingKey {
        case id, date, source, priceCents, wasCents, stock, stockNote, storeNumber
        case isInferred, isOnlineOnly, tagID, outcomeID
    }
}

extension PriceObservation {
    /// Only the date and the source are required. Everything else falls back to "not known"
    /// when a file written by an earlier build does not have it.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        id = try container.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        date = try container.decode(Date.self, forKey: .date)
        source = try container.decode(Source.self, forKey: .source)
        priceCents = try container.decodeIfPresent(Int.self, forKey: .priceCents)
        wasCents = try container.decodeIfPresent(Int.self, forKey: .wasCents)
        stock = try container.decodeIfPresent(Int.self, forKey: .stock)
        stockNote = try container.decodeIfPresent(String.self, forKey: .stockNote)
        storeNumber = try container.decodeIfPresent(String.self, forKey: .storeNumber)
        isInferred = try container.decodeIfPresent(Bool.self, forKey: .isInferred) ?? false
        isOnlineOnly = try container.decodeIfPresent(Bool.self, forKey: .isOnlineOnly) ?? false
        tagID = try container.decodeIfPresent(UUID.self, forKey: .tagID)
        outcomeID = try container.decodeIfPresent(UUID.self, forKey: .outcomeID)
    }
}

/// A price moving from one reading to the next reading of the same kind, at the same store.
struct PriceChange: Hashable, Sendable {
    var from: Int
    var to: Int
    /// When the newer of the two readings was made.
    var date: Date
    /// The one source both readings came from.
    var source: PriceObservation.Source
}

/// Counts what a load had to leave out. The tracker hands one to the decoder; when the count
/// is not zero after a load, the file that was read is kept beside the saved one
/// (`ClearanceTracker.keepAside`), so saving again cannot destroy what this build could not
/// read.
nonisolated final class DecodeLosses: @unchecked Sendable {
    static let key = CodingUserInfoKey(rawValue: "pennyfinder.decodeLosses")!
    var count = 0

    static func counter(of decoder: any Decoder) -> DecodeLosses? {
        decoder.userInfo[key] as? DecodeLosses
    }
}

/// One element of a saved list that is allowed to fail on its own: a reading this build
/// cannot decode is left out (and counted) instead of taking the whole saved file with it.
private nonisolated struct Lossy<Value: Decodable>: Decodable {
    var value: Value?

    init(from decoder: any Decoder) throws {
        do {
            value = try Value(from: decoder)
        } catch {
            value = nil
            DecodeLosses.counter(of: decoder)?.count += 1
        }
    }
}

extension KeyedDecodingContainer {
    /// The elements of a list that decode; empty when the key is missing. A list that is not
    /// a list at all, and each element left out, is counted in `losses`.
    fileprivate nonisolated func lossyArray<Value: Decodable>(_ type: Value.Type, forKey key: Key, losses: DecodeLosses?) -> [Value] {
        do {
            return try decodeIfPresent([Lossy<Value>].self, forKey: key)?.compactMap(\.value) ?? []
        } catch {
            losses?.count += 1
            return []
        }
    }
}

/// Where in the store an item turned up. The choices are the ones penny hunters use when
/// they describe a find.
enum FoundPlace: String, Codable, CaseIterable, Identifiable, Sendable {
    case homeShelf, topStock, clearanceSection, behindNewStock, endcap, aisleDisplay, elsewhere

    var id: String { rawValue }

    var label: String {
        switch self {
        case .homeShelf: "On its normal shelf"
        case .topStock: "Overhead (top stock)"
        case .clearanceSection: "Clearance section"
        case .behindNewStock: "Behind newer stock"
        case .endcap: "Endcap"
        case .aisleDisplay: "Display in the aisle"
        case .elsewhere: "Somewhere else"
        }
    }
}

/// What happened when the user took an item to the register.
struct RegisterOutcome: Codable, Hashable, Identifiable, Sendable {
    enum Result: String, Codable, CaseIterable, Identifiable, Sendable {
        case penny, clearancePrice, fullPrice, stopSale, refused, notInSystem, notFound

        var id: String { rawValue }

        func label(for retailer: Retailer) -> String {
            switch self {
            // The bottom price as the item pages name it: 1¢ at Home Depot, exactly 2¢ at
            // Lowe's (`PennyAnalyzer.pennyRangeCents`).
            case .penny: retailer == .lowes ? "Rang up 2¢" : "Rang up 1¢"
            case .clearancePrice: "Rang up at a clearance price"
            case .fullPrice: "Rang up at full price"
            case .stopSale: "Register blocked the sale"
            case .refused: "Staff declined the sale"
            case .notInSystem: "Not in the system"
            case .notFound: "Couldn't find it in the store"
            }
        }

        var symbol: String {
            switch self {
            case .penny: "centsign.circle.fill"
            case .clearancePrice: "tag.fill"
            case .fullPrice: "equal.circle"
            case .stopSale: "exclamationmark.octagon"
            case .refused: "hand.raised"
            case .notInSystem: "questionmark.circle"
            case .notFound: "magnifyingglass"
            }
        }

        /// The item reached a register (or a price checker) and gave an answer.
        var wasScanned: Bool { self != .notFound }

        /// What the outcome teaches, in a sentence, in Home Depot's terms. Screens show
        /// `RegisterOutcome.lessonText`, which words the Lowe's bottom price as Lowe's.
        var lesson: String {
            switch self {
            case .penny:
                "Confirmed. Check the rest of its product line, and report the find so the list stays useful."
            case .clearancePrice:
                "It may still be on its way down. The tag date and the size of the cut are the best clues."
            case .fullPrice:
                "A false positive. Usually a newer UPC under the same SKU, or a status that looked like a signal but wasn't."
            case .stopSale:
                "A blocked sale is usually a recall or a hold, not a penny. The store cannot sell it."
            case .refused:
                "A store may decline a sale. That is the store's call."
            case .notInSystem:
                "The register had no record of the item. Shoppers report that most stores keep these and a few sell them at a price the store sets."
            case .notFound:
                "Stock counts run a unit or two off, and missed stock is often overhead or one bay over."
            }
        }
    }

    var id = UUID()
    var date: Date = .now
    var retailer: Retailer
    /// The watch-list ID of the item this was logged against, when it is one.
    var itemID: String?
    var title: String
    var sku: String?
    var upc: String?
    /// The number in the item's page address (Home Depot "Internet #", Lowe's web product
    /// ID). An item from a listing has only this, so it is what a result logged for an
    /// untracked listing item is matched back by. Added after results were first saved;
    /// optional, so older files still load.
    var pageID: String?
    var result: Result
    /// What the register charged for one, when it charged anything.
    var paidCents: Int?
    var bought: Int = 0
    var leftBehind: Int?
    var place: FoundPlace?
    var note: String = ""
    var storeNumber: String?
    var storeName: String?
}

/// Signals the user ticks by hand because only someone standing in the aisle can see them.
enum ManualSignal: String, Codable, CaseIterable, Identifiable, Sendable {
    case outOfPlace, noHome, oldPackaging, familyPennied, dusty

    var id: String { rawValue }

    var title: String {
        switch self {
        case .outOfPlace: "Found overhead or out of place"
        case .noHome: "Its shelf spot is gone or re-tagged"
        case .oldPackaging: "Older packaging than the one beside it"
        case .familyPennied: "Others in its line have pennied"
        case .dusty: "Dusty, faded or shopworn box"
        }
    }

    /// The title for one retailer's item. Lowe's has no penny: its bottom price is 2¢.
    func title(for retailer: Retailer) -> String {
        self == .familyPennied && retailer == .lowes ? "Others in its line rang up 2¢" : title
    }

    var detail: String {
        switch self {
        case .outOfPlace: "Missed stock is usually on the overhead shelves, behind newer stock or a bay over."
        case .noHome: "The bay now holds something else, or there's no tag for this item anywhere."
        case .oldPackaging: "One SKU can carry two UPCs. The older box may ring differently from the new one."
        case .familyPennied: "Product lines tend to be cleared together."
        case .dusty: "It has been sitting since before the last reset."
        }
    }
}

/// Everything the app has seen and the user has noted about one watched item.
struct TrackLog: Codable, Hashable, Identifiable, Sendable {
    /// The same ID as the `WatchedItem` it belongs to.
    var id: String
    /// Oldest first. `ClearanceTracker` keeps them in date order; the figures below put them
    /// in date order themselves, so a log built by hand is read the same way.
    var observations: [PriceObservation] = []
    /// Shelf-tag readings for this item, newest first.
    var tags: [TagReading] = []
    var signals: Set<ManualSignal> = []
    var note: String = ""
    /// When the user asked to be reminded to check again.
    var remindAt: Date?
    /// When the user last opened this item; changes after it are "new".
    var lastViewed: Date?

    enum CodingKeys: String, CodingKey {
        case id, observations, tags, signals, note, remindAt, lastViewed
    }

    /// The most recent tag reading that carries a date.
    var datedTag: TagReading? { tags.first { $0.tagDate != nil } }

    var latestTag: TagReading? { tags.first }

    /// The earliest clearance date printed on any tag read for the item.
    var tagDate: Date? { tags.compactMap(\.tagDate).min() }
}

extension TrackLog {
    /// Only the ID is required. A reading, tag or signal this build cannot decode is left out
    /// on its own, and a missing field falls back to empty.
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let losses = DecodeLosses.counter(of: decoder)
        id = try container.decode(String.self, forKey: .id)
        observations = container.lossyArray(PriceObservation.self, forKey: .observations, losses: losses)
        tags = container.lossyArray(TagReading.self, forKey: .tags, losses: losses)
        let named = container.lossyArray(String.self, forKey: .signals, losses: losses)
        signals = Set(named.compactMap(ManualSignal.init(rawValue:)))
        // A signal this build has no name for is left out too.
        losses?.count += Set(named).count - signals.count
        do { note = try container.decodeIfPresent(String.self, forKey: .note) ?? "" } catch { note = ""; losses?.count += 1 }
        do { remindAt = try container.decodeIfPresent(Date.self, forKey: .remindAt) } catch { remindAt = nil; losses?.count += 1 }
        do { lastViewed = try container.decodeIfPresent(Date.self, forKey: .lastViewed) } catch { lastViewed = nil; losses?.count += 1 }
    }
}

// MARK: - What counts as the item's price
//
// The one rule every figure in this file follows.
//
// 1. A reading COUNTS as a price of the item only when
//    - it is a store page reading that is not online-only (`isOnlineOnly`), or
//    - it is a shelf tag reading whose price was read as text (not `isInferred`) and is above
//      the retailer's bottom price (1¢ at Home Depot, 2¢ at Lowe's), or
//    - it is a third-party record above the retailer's bottom price (1¢ at Home Depot, 2¢ at
//      Lowe's), or
//    - it is a register reading: what the user's own register result charged.
//    So the bottom price itself is only ever counted from the store's page or the register.
//    A tag that prints it, a tag laid out like a penny tag, and a record that lists it stay
//    in `observations` (and in `tags`) for a screen to describe in words, and are never a
//    price, a markdown step, a lowest price or a drop.
//    A price of zero or less is a misread from any source ("$000" on a tag, an empty price
//    box on a page) and never counts.
//
// 2. A CHANGE (a drop or a rise) is only measured between two counted readings from the SAME
//    source at the same store: `series(from:)`. A shelf tag below the page price, a record
//    that disagrees with the page, or a register result is another source saying something
//    else, not the price moving.
//
// `priceSteps` is the history to list or draw: every counted reading in date order, whatever
// its source, each still carrying its source. `series(from:)`, `previous(of:)`,
// `lastChange(in:)` and `unseenChange` are what to compare.
extension TrackLog {
    /// The retailer, read from the watch-list ID ("homeDepot|1007733912").
    var retailer: Retailer? {
        id.split(separator: "|", maxSplits: 1).first.flatMap { Retailer(rawValue: String($0)) }
    }

    /// At or under this a shelf tag's price is in the bottom range (`TagRules`). With the
    /// retailer unknown, the widest range of any retailer.
    var tagBottomCents: Int {
        if let retailer { return TagRules.pennyRangeCents(for: retailer) }
        return Retailer.allCases.map { TagRules.pennyRangeCents(for: $0) }.max() ?? 1
    }

    /// At or under this a record's price is the bottom price (`PennyAnalyzer`).
    private var recordBottomCents: Int {
        if let retailer { return PennyAnalyzer.pennyRangeCents(for: retailer) }
        return Retailer.allCases.map { PennyAnalyzer.pennyRangeCents(for: $0) }.max() ?? 1
    }

    /// Rule 1 above: whether a reading may be shown or compared as a price of the item.
    func countsAsPrice(_ observation: PriceObservation) -> Bool {
        guard let cents = observation.priceCents, cents > 0 else { return false }
        switch observation.source {
        case .site: return !observation.isOnlineOnly
        case .tag: return !observation.isInferred && cents > tagBottomCents
        case .record: return cents > recordBottomCents
        case .register: return true
        }
    }

    /// Readings oldest first. Two with the same date keep the order they were given in.
    static func inDateOrder(_ observations: [PriceObservation]) -> [PriceObservation] {
        observations.enumerated()
            .sorted { $0.element.date != $1.element.date ? $0.element.date < $1.element.date : $0.offset < $1.offset }
            .map(\.element)
    }

    private static func withoutRepeats(_ readings: [PriceObservation]) -> [PriceObservation] {
        var steps: [PriceObservation] = []
        for reading in readings where steps.last?.priceCents != reading.priceCents { steps.append(reading) }
        return steps
    }

    /// Every reading that counts as a price, oldest first.
    var countedReadings: [PriceObservation] {
        Self.inDateOrder(observations).filter(countsAsPrice)
    }

    /// The history to list or draw: counted readings in date order with repeats of the same
    /// price dropped. Sources are mixed and each step says which it is. Two neighbouring
    /// steps from different sources are not a price change; use `series(from:)` for that.
    var priceSteps: [PriceObservation] {
        Self.withoutRepeats(countedReadings)
    }

    /// One source's own markdown steps, oldest first: its counted readings at the store its
    /// latest reading names, with repeats dropped. The only thing a change is measured in.
    func series(from source: PriceObservation.Source) -> [PriceObservation] {
        let own = countedReadings.filter { $0.source == source }
        guard let store = own.last(where: { $0.storeNumber != nil })?.storeNumber else {
            return Self.withoutRepeats(own)
        }
        return Self.withoutRepeats(own.filter { $0.storeNumber == nil || StoreIdentity.same($0.storeNumber, store) })
    }

    /// What a reading is measured against: the step before it in its own source's series, so
    /// at the same store. Nil for the first step of a series, for a reading at another store,
    /// and for a reading that repeats the price its own source showed last. This, not the
    /// step listed above it in `priceSteps`, is what a history row's "down $5.00" is counted
    /// from.
    func previous(of reading: PriceObservation) -> PriceObservation? {
        let own = series(from: reading.source)
        guard let index = own.firstIndex(where: { $0.id == reading.id }), index > 0 else { return nil }
        return own[index - 1]
    }

    /// The latest change within one source's own series.
    func lastChange(in source: PriceObservation.Source) -> PriceChange? {
        let steps = series(from: source)
        guard steps.count >= 2, let last = steps.last, let to = last.priceCents,
              let from = steps[steps.count - 2].priceCents else { return nil }
        return PriceChange(from: from, to: to, date: last.date, source: source)
    }

    /// The source whose series stands for the item's price over time: the store's page once
    /// it has given a price that counts, and a record until then. A record never stands in
    /// for a page that has been read, and an online-only price is not a page price.
    var pageSource: PriceObservation.Source? {
        if !series(from: .site).isEmpty { return .site }
        if !series(from: .record).isEmpty { return .record }
        return nil
    }

    /// The latest change in the item's page price (see `pageSource`), when it happened after
    /// the user last looked. Shelf tags and register results are things the user saw in the
    /// store; they are never reported as the price having changed.
    var unseenChange: (from: Int, to: Int, date: Date)? {
        guard let source = pageSource, let change = lastChange(in: source) else { return nil }
        if let lastViewed, change.date <= lastViewed { return nil }
        return (change.from, change.to, change.date)
    }

    /// The lowest price that counts, with the reading that showed it, so a screen can say
    /// where it was seen. The earliest reading when several showed the same price.
    var lowestReading: PriceObservation? {
        countedReadings.min { ($0.priceCents ?? .max) < ($1.priceCents ?? .max) }
    }

    /// The lowest price that counts, from any source. Say where it was seen: `lowestReading`.
    var lowestPriceCents: Int? { lowestReading?.priceCents }

    /// The latest priced store page reading, when it showed only the online price. Not a
    /// price of the item at the store; kept so a screen can say that the page was read and
    /// what it showed. Nil once the page has shown the store's own price since.
    var onlineOnlyReading: PriceObservation? {
        let latest = Self.inDateOrder(observations).last { $0.source == .site && $0.priceCents != nil }
        return latest?.isOnlineOnly == true ? latest : nil
    }
}

/// How long an item has been on clearance, going by its tag date, and where that falls
/// against the weeks in which Home Depot's late markdowns usually happen.
///
/// The PennyCentral guide puts Home Depot's late markdowns at about 7 to 13 weeks after the
/// tag date and says plainly that the timing varies by store. This is a window to check in,
/// not a prediction. It is Home Depot's pattern only: Lowe's publishes no schedule, so a
/// Lowe's tag gets the time on clearance and nothing more (`summary(for:now:)`,
/// `rowText(retailer:now:)`).
///
/// Everything here is counted in whole calendar days from the day printed on the tag, the
/// way `TagRules` counts them: days 0 to 48 are before the window, days 49 to 91 (7 to 13
/// weeks after the tag date) are inside it, and from day 92 it has passed. The time of day
/// never matters, in the stored tag date or in `now`.
///
/// Weeks are always weeks that have ELAPSED since the tag date (`weeksElapsed`): "9 weeks on
/// clearance" is days 63 to 69. No text here numbers the week the item is "in".
struct PennyWindow: Hashable, Sendable {
    /// The start of the day printed on the tag.
    var tagDate: Date
    /// The start of the first day inside the window: 7 weeks after the tag date.
    var opens: Date
    /// The start of the last day inside the window: 13 weeks after the tag date.
    var closes: Date

    static let earlyDays = 49
    /// The last day inside the window.
    static let lateDays = 91

    enum Phase: Sendable {
        case before, inside, after
    }

    /// A tag date is stored at whatever time the reader gave it (noon, from `TagRules`); it
    /// is taken back to the start of its day here.
    init?(tagDate: Date?) {
        guard let tagDate else { return nil }
        let day = Calendar.current.startOfDay(for: tagDate)
        guard let opens = Calendar.current.date(byAdding: .day, value: Self.earlyDays, to: day),
              let closes = Calendar.current.date(byAdding: .day, value: Self.lateDays, to: day) else { return nil }
        self.tagDate = day
        self.opens = opens
        self.closes = closes
    }

    /// Whole calendar days since the tag date. Negative for a date that is still ahead.
    func daysIn(now: Date = .now) -> Int {
        Calendar.current.dateComponents([.day], from: tagDate, to: Calendar.current.startOfDay(for: now)).day ?? 0
    }

    /// The tag's date has not come yet: a tag printed ahead of its markdown, or a misread.
    func isAhead(now: Date = .now) -> Bool {
        daysIn(now: now) < 0
    }

    /// Full weeks since the tag date: 7 on day 49, 13 on day 91. Never negative.
    func weeksElapsed(now: Date = .now) -> Int {
        max(daysIn(now: now), 0) / 7
    }

    /// Where today falls against the window, in whole days: inside on days 49 to 91. A date
    /// still ahead is `.before`.
    func phase(now: Date = .now) -> Phase {
        let days = daysIn(now: now)
        return days < Self.earlyDays ? .before : days <= Self.lateDays ? .inside : .after
    }

    /// One more than `weeksElapsed`. Not for display: the app never numbers the week an item
    /// is "in". Kept for callers outside the tracker's own files.
    func weekNumber(now: Date = .now) -> Int {
        weeksElapsed(now: now) + 1
    }

    /// How long ago the tag date was, in elapsed weeks: "under a week", "1 week", "9 weeks".
    func elapsedText(now: Date = .now) -> String {
        let weeks = weeksElapsed(now: now)
        return weeks == 0 ? "under a week" : weeks == 1 ? "1 week" : "\(weeks) weeks"
    }

    /// "9 weeks on clearance", "Under a week on clearance". Elapsed weeks, for any retailer.
    func onClearanceText(now: Date = .now) -> String {
        let text = elapsedText(now: now)
        return text.prefix(1).uppercased() + text.dropFirst() + " on clearance"
    }

    /// Home Depot's wording (see `summary(for:now:)`).
    func summary(now: Date = .now) -> String {
        summary(for: .homeDepot, now: now)
    }

    /// A sentence or two on how long the item has been on clearance: "9 weeks on clearance
    /// (63 days)." For a Home Depot tag it goes on to say where that falls against the 7 to
    /// 13 weeks after the tag date. A Lowe's tag gets the time and no window: that pattern is
    /// Home Depot's, and Lowe's publishes none.
    func summary(for retailer: Retailer, now: Date = .now) -> String {
        let days = daysIn(now: now)
        guard days >= 0 else {
            let ahead = -days
            return "Tag dated \(tagDate.formatted(date: .abbreviated, time: .omitted)), \(ahead) day\(ahead == 1 ? "" : "s") from now. The markdown has not started, or the date was misread. Check it against the tag."
        }
        let count = days == 0 ? "tag dated today" : days == 1 ? "1 day" : "\(days) days"
        let when = "\(onClearanceText(now: now)) (\(count))."
        guard retailer == .homeDepot else {
            return "\(when) Lowe's publishes no markdown schedule, so the date says how long and nothing more."
        }
        switch phase(now: now) {
        case .before:
            return "\(when) PennyCentral's guide says Home Depot's late markdowns usually start 7 weeks after the tag date, about \(opens.formatted(date: .abbreviated, time: .omitted))."
        case .inside:
            return "\(when) That is 7 to 13 weeks after the tag date, when PennyCentral's guide says Home Depot's late markdowns and pulls usually happen. Worth checking often."
        case .after:
            return "\(when) That is past the 7 to 13 weeks after the tag date. It may already have been pulled, or this store runs slow. Check the shelf and the overhead."
        }
    }
}

/// The user's own records: price history and tag readings for watched items, shelf tags they
/// scanned, and what happened at the register.
@Observable
final class ClearanceTracker {
    private struct Saved: Codable {
        /// 1: files written before readings named their tag or register result (no number
        /// in the file). 2: this layout.
        var version = Saved.currentVersion
        var logs: [String: TrackLog] = [:]
        var tagLog: [TagReading] = []
        var outcomes: [RegisterOutcome] = []

        static let currentVersion = 2

        enum CodingKeys: String, CodingKey {
            case version, logs, tagLog, outcomes
        }

        init(logs: [String: TrackLog], tagLog: [TagReading], outcomes: [RegisterOutcome]) {
            self.logs = logs
            self.tagLog = tagLog
            self.outcomes = outcomes
        }

        /// Every part is optional, and one item's log, one tag or one result that this build
        /// cannot decode is left out on its own.
        init(from decoder: any Decoder) throws {
            let container = try decoder.container(keyedBy: CodingKeys.self)
            let losses = DecodeLosses.counter(of: decoder)
            version = (try? container.decodeIfPresent(Int.self, forKey: .version)) ?? 1
            do {
                let logs = try container.decodeIfPresent([String: Lossy<TrackLog>].self, forKey: .logs)
                self.logs = (logs ?? [:]).compactMapValues(\.value)
            } catch {
                self.logs = [:]
                losses?.count += 1
            }
            tagLog = container.lossyArray(TagReading.self, forKey: .tagLog, losses: losses)
            outcomes = container.lossyArray(RegisterOutcome.self, forKey: .outcomes, losses: losses)
        }
    }

    /// Keyed by `WatchedItem.id`.
    private(set) var logs: [String: TrackLog] = [:]
    /// Every shelf tag scanned, newest first, whether or not the item is watched.
    private(set) var tagLog: [TagReading] = []
    /// Newest first.
    private(set) var outcomes: [RegisterOutcome] = []

    private let fileURL: URL
    /// The saved file is there but could not be opened, so nothing was loaded from it. It is
    /// moved aside before the first save instead of being written over.
    private var mustSetAsideBeforeSaving = false

    private static let maxObservations = 120
    private static let maxTagsPerItem = 12

    /// - Parameter startEmpty: Ignore what the file holds (used for sample data).
    init(fileName: String = "pennyfinder-tracker.json", startEmpty: Bool = false) {
        let directory = URL.applicationSupportDirectory
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        fileURL = directory.appending(path: fileName)
        if !startEmpty { load() }
        // The reminder dates live in this file. Their alerts have to be listened for from the
        // moment the app starts, or a tap on one that launches the app is never delivered; the
        // tracker is made while the app is starting, which is early enough.
        ReminderService.shared.activate()
        #if DEBUG
        TrackerCoreChecks.runIfRequested()
        #endif
    }

    // MARK: Loading

    /// Reads the saved file. What this build cannot read is never thrown away:
    ///
    /// - A file that is not a tracker file at all (cut short, or not JSON) loads as nothing,
    ///   and its bytes are kept beside it under an `.unreadable` name before anything is saved.
    /// - A file with parts this build cannot decode (one item's log, one tag, one result, a
    ///   value from a newer build) loads without those parts, and the whole file as it was is
    ///   kept the same way.
    /// - A file that is there but cannot be opened is moved aside when the first save comes.
    private func load() {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return }
        guard let data = try? Data(contentsOf: fileURL) else {
            mustSetAsideBeforeSaving = true
            return
        }
        let losses = DecodeLosses()
        let decoder = JSONDecoder()
        decoder.userInfo[DecodeLosses.key] = losses
        guard let saved = try? decoder.decode(Saved.self, from: data) else {
            if Self.keepAside(data, from: fileURL) == nil { mustSetAsideBeforeSaving = true }
            return
        }
        if losses.count > 0 { Self.keepAside(data, from: fileURL) }
        let current = Self.settled(saved.version < Saved.currentVersion ? Self.broughtUpToDate(saved) : saved)
        logs = current.logs.mapValues { log in
            var log = log
            log.observations = TrackLog.inDateOrder(log.observations)
            return log
        }
        tagLog = current.tagLog
        outcomes = current.outcomes
    }

    /// Where the bytes of a file this build could not read in full are kept:
    /// "pennyfinder-tracker.json.unreadable", then ".unreadable-2" and so on.
    static func asideURLs(for fileURL: URL) -> [URL] {
        (1...5).map { fileURL.appendingPathExtension($0 == 1 ? "unreadable" : "unreadable-\($0)") }
    }

    /// Keeps a copy of a saved file's bytes beside it, under the first free `.unreadable`
    /// name. The same bytes are not kept twice; when every name is taken the last is replaced.
    /// - Returns: Where the bytes are now, or nil when they could not be written.
    @discardableResult
    private static func keepAside(_ data: Data, from fileURL: URL) -> URL? {
        let names = asideURLs(for: fileURL)
        if let same = names.first(where: { (try? Data(contentsOf: $0)) == data }) { return same }
        let target = names.first { !FileManager.default.fileExists(atPath: $0.path) } ?? names[names.count - 1]
        do {
            try data.write(to: target, options: .atomic)
            return target
        } catch {
            return nil
        }
    }

    /// Gives the readings of a file written by an earlier build the links this build keeps,
    /// and puts right what the earlier builds left behind:
    ///
    /// - every tag still attached to an item gets exactly one reading, marked as worked out
    ///   when the tag's price was. A second reading from the same moment at another price is
    ///   a misread the user corrected and goes.
    /// - register readings are rebuilt from the results still in the log, one each. A
    ///   reading whose result was deleted goes, and a second result at the same price, which
    ///   used to add no reading, gets its own.
    ///
    /// Whether an old store page reading was online-only cannot be known from the file, so
    /// those are left as they are.
    private static func broughtUpToDate(_ old: Saved) -> Saved {
        // `settled` runs after this, on every load, and does the marking and the pairing up.
        var saved = old
        saved.version = Saved.currentVersion
        for (id, var log) in saved.logs {
            log.tags = log.tags.enumerated()
                .sorted { $0.element.capturedAt != $1.element.capturedAt ? $0.element.capturedAt > $1.element.capturedAt : $0.offset < $1.offset }
                .map(\.element)
            let tagMoments = Set(log.tags.map(\.capturedAt))
            log.observations.removeAll { reading in
                switch reading.source {
                case .tag: reading.tagID == nil && tagMoments.contains(reading.date)
                case .register: reading.outcomeID == nil
                case .site, .record: false
                }
            }
            for tag in log.tags where tag.priceCents != nil && !log.observations.contains(where: { $0.tagID == tag.id }) {
                log.observations.append(tagObservation(tag))
            }
            for outcome in saved.outcomes where outcome.itemID == id {
                if let reading = registerObservation(outcome), !log.observations.contains(where: { $0.outcomeID == outcome.id }) {
                    log.observations.append(reading)
                }
            }
            saved.logs[id] = log
        }
        return saved
    }

    /// Puts right, on every load, what any earlier build may have left in an item's shelf tag
    /// readings. Nothing here depends on the file's version, and a file that is already right
    /// comes out unchanged.
    ///
    /// - A shelf tag entry with no link is linked to the tag read at the same moment, when
    ///   that tag is still attached to the item or still in the tag log.
    /// - An entry whose tag is still attached takes that tag's price as it stands now, so a
    ///   price the user corrected does not stay in the history at its misread value. When the
    ///   attached tag has no price at all, and was not marked as worked out, the entry goes.
    /// - An entry at the bottom price is marked as worked out (`isInferred`) unless a tag says
    ///   the price was read as text: it is marked when its tag is marked as worked out, when
    ///   its tag carries no price, and when no tag is left to say either way. (A bottom price
    ///   on a tag is never counted as a price in any case; the mark keeps the wording honest.)
    /// - Two entries for one tag, or for one register result, become one: the entry that
    ///   agrees with the tag as it stands now, else the one saved last.
    private static func settled(_ saved: Saved) -> Saved {
        var saved = saved
        let logged = Dictionary(saved.tagLog.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        for (id, var log) in saved.logs {
            let attached = Dictionary(log.tags.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
            let bottom = log.tagBottomCents
            var readings: [PriceObservation] = []
            for var reading in log.observations {
                guard reading.source == .tag else {
                    readings.append(reading)
                    continue
                }
                if reading.tagID == nil {
                    reading.tagID = (log.tags.first { $0.capturedAt == reading.date }
                        ?? saved.tagLog.first { $0.capturedAt == reading.date && $0.retailer == (log.retailer ?? $0.retailer) })?.id
                }
                // The copy attached to the item is what the user last saved for it; the tag
                // log's copy speaks only when no copy is attached any more.
                let own = reading.tagID.flatMap { attached[$0] }
                let tag = own ?? reading.tagID.flatMap { logged[$0] }
                let workedOut = tag?.priceIsInferred == true
                if let own, !workedOut {
                    guard let price = own.priceCents else { continue }
                    if reading.priceCents != price {
                        reading.priceCents = price
                        reading.wasCents = own.wasCents
                    }
                }
                if let cents = reading.priceCents, cents > 0, cents <= bottom, !reading.isInferred,
                   workedOut || tag?.priceCents == nil {
                    reading.isInferred = true
                }
                readings.append(reading)
            }
            // One entry for each tag and for each register result: the last one kept. Entries
            // for one tag were all given that tag's present price above, so they agree.
            var tagsSeen: Set<UUID> = [], resultsSeen: Set<UUID> = []
            var kept: [PriceObservation] = []
            for reading in readings.reversed() {
                if let tagID = reading.tagID, !tagsSeen.insert(tagID).inserted { continue }
                if let outcomeID = reading.outcomeID, !resultsSeen.insert(outcomeID).inserted { continue }
                kept.append(reading)
            }
            kept.reverse()
            if kept != log.observations {
                log.observations = kept
                saved.logs[id] = log
            }
        }
        return saved
    }

    func log(for id: String) -> TrackLog {
        logs[id] ?? TrackLog(id: id)
    }

    private func update(_ id: String, _ change: (inout TrackLog) -> Void) {
        var log = log(for: id)
        change(&log)
        logs[id] = log
        save()
    }

    // MARK: Price history

    /// Puts a reading in its place by date, after any reading with the same date.
    private static func insert(_ observation: PriceObservation, into log: inout TrackLog) {
        let index = log.observations.lastIndex { $0.date <= observation.date }.map { $0 + 1 } ?? 0
        log.observations.insert(observation, at: index)
        if log.observations.count > maxObservations {
            log.observations.removeFirst(log.observations.count - maxObservations)
        }
    }

    /// Adds a reading to an item's history.
    ///
    /// The store page and a record are read over and over, so a reading from one of them that
    /// repeats what the same source said last time is skipped: the history holds changes, not
    /// every refresh. A register reading and a shelf tag reading are single events and are
    /// always kept; one that names its result or its tag replaces the entry already kept for
    /// that same result or tag.
    func record(_ observation: PriceObservation, for id: String) {
        guard observation.priceCents != nil || observation.stock != nil || observation.stockNote != nil else { return }
        update(id) { log in
            if let tagID = observation.tagID {
                log.observations.removeAll { $0.tagID == tagID }
            } else if let outcomeID = observation.outcomeID {
                log.observations.removeAll { $0.outcomeID == outcomeID }
            } else if observation.source == .site || observation.source == .record,
                      let last = log.observations.last(where: { $0.source == observation.source && $0.date <= observation.date }),
                      last.priceCents == observation.priceCents, last.stock == observation.stock,
                      last.stockNote == observation.stockNote, last.storeNumber == observation.storeNumber,
                      last.isOnlineOnly == observation.isOnlineOnly {
                // Same as this source said last time: keep the first sighting, add nothing.
                return
            }
            Self.insert(observation, into: &log)
        }
    }

    /// Adds what a page or a record showed. A Home Depot page that marks the item as in-store
    /// clearance and shows only its online price is kept as an online-only reading.
    func record(_ snapshot: ProductSnapshot, for id: String) {
        record(PriceObservation(
            date: snapshot.dataDate, source: snapshot.isThirdPartyRecord ? .record : .site,
            priceCents: snapshot.priceCents, wasCents: snapshot.wasCents, stock: snapshot.stock,
            stockNote: snapshot.stockNote, storeNumber: snapshot.storeNumber,
            isOnlineOnly: !snapshot.isThirdPartyRecord && snapshot.clearancePriceHidden
        ), for: id)
    }

    // MARK: Shelf tags

    /// Keeps a scanned tag in the tag log.
    ///
    /// A reading saved again with another SKU or UPC is a correction of a misread number: it
    /// no longer belongs to the item its earlier copy was attached to, so that copy and its
    /// entry in the item's history go. (`attach` puts it on the item its numbers name now.)
    func noteTag(_ reading: TagReading) {
        tagLog.removeAll { $0.id == reading.id }
        tagLog.insert(reading, at: 0)
        if tagLog.count > 150 { tagLog.removeLast(tagLog.count - 150) }
        let renumbered = logs.filter { _, log in
            log.tags.contains { $0.id == reading.id && ($0.sku != reading.sku || $0.upc != reading.upc) }
        }
        detach([reading.id], from: Set(renumbered.keys))
        save()
    }

    /// Takes tag readings, and the entries they put in the history, off the given items.
    /// Does not save.
    private func detach(_ ids: Set<UUID>, from items: Set<String>) {
        for item in items {
            guard var log = logs[item] else { continue }
            log.tags.removeAll { ids.contains($0.id) }
            log.observations.removeAll { $0.tagID.map(ids.contains) ?? false }
            logs[item] = log
        }
    }

    /// The items that hold a copy of any of these tag readings, or an entry one of them made.
    private func items(holding ids: Set<UUID>) -> Set<String> {
        Set(logs.filter { _, log in
            log.tags.contains { ids.contains($0.id) } || log.observations.contains { $0.tagID.map(ids.contains) ?? false }
        }.keys)
    }

    private static func tagObservation(_ reading: TagReading) -> PriceObservation {
        PriceObservation(
            date: reading.capturedAt, source: .tag, priceCents: reading.priceCents, wasCents: reading.wasCents,
            storeNumber: reading.storeNumber, isInferred: reading.priceIsInferred, tagID: reading.id
        )
    }

    /// Attaches a tag reading to a watched item, with one entry in the item's history for the
    /// tag's price. Attaching the same reading again (the user corrected it, or it was simply
    /// noted twice) replaces both the reading and its entry, so a misread price does not stay
    /// in the history next to the corrected one. A price the reader worked out from the
    /// tag's layout is kept marked as such; it is never a markdown step.
    ///
    /// A reading belongs to one item: attached to this one, it comes off any other item it
    /// was on (it was read with the wrong SKU first, and the user has put that right).
    func attach(_ reading: TagReading, to id: String) {
        detach([reading.id], from: items(holding: [reading.id]).subtracting([id]))
        update(id) { log in
            log.tags.removeAll { $0.id == reading.id }
            let index = log.tags.firstIndex { $0.capturedAt <= reading.capturedAt } ?? log.tags.count
            log.tags.insert(reading, at: index)
            while log.tags.count > Self.maxTagsPerItem, let oldest = log.tags.lastIndex(where: { $0.id != reading.id }) {
                log.tags.remove(at: oldest)
            }
            log.observations.removeAll { $0.tagID == reading.id }
            if reading.priceCents != nil {
                Self.insert(Self.tagObservation(reading), into: &log)
            }
        }
    }

    /// Deletes tags from the tag log, and with them the copies attached to tracked items and
    /// the entries those tags put in the items' histories. A deleted tag no longer gives an
    /// item its tag date or a note about its price.
    func removeTags(_ ids: Set<UUID>) {
        tagLog.removeAll { ids.contains($0.id) }
        detach(ids, from: items(holding: ids))
        save()
    }

    // MARK: Notes, signals, reminders

    func toggle(_ signal: ManualSignal, for id: String) {
        update(id) { log in
            if log.signals.contains(signal) { log.signals.remove(signal) } else { log.signals.insert(signal) }
        }
    }

    func setNote(_ note: String, for id: String) {
        guard log(for: id).note != note else { return }
        update(id) { $0.note = note }
    }

    func setReminder(_ date: Date?, for id: String) {
        update(id) { $0.remindAt = date }
    }

    func markViewed(_ id: String) {
        guard logs[id] != nil else { return }
        update(id) { $0.lastViewed = .now }
    }

    /// Forgets the history of items that are no longer watched. Register outcomes stay.
    func remove(_ ids: Set<String>) {
        for id in ids { logs[id] = nil }
        save()
    }

    // MARK: Register log

    /// The history entry for a register result: only when it was logged against a watched
    /// item, reached a register and was charged something.
    private static func registerObservation(_ outcome: RegisterOutcome) -> PriceObservation? {
        guard outcome.itemID != nil, outcome.result.wasScanned, let paid = outcome.paidCents else { return nil }
        return PriceObservation(date: outcome.date, source: .register, priceCents: paid,
                                storeNumber: outcome.storeNumber, outcomeID: outcome.id)
    }

    /// Logs a register result. Logged against a watched item, what the register charged also
    /// goes into that item's history as the result's own entry: a second result at the same
    /// price gets a second entry, with its own date. A result saved again (the same id)
    /// replaces its earlier entry, wherever that was, and leaves none when it no longer has
    /// a price or an item.
    func add(_ outcome: RegisterOutcome) {
        outcomes.removeAll { $0.id == outcome.id }
        outcomes.insert(outcome, at: 0)
        removeReadings(of: [outcome.id])
        if let id = outcome.itemID, let reading = Self.registerObservation(outcome) {
            record(reading, for: id)
        }
        save()
    }

    /// Deletes register results, and with each the entry it put in its item's history.
    func removeOutcomes(_ ids: Set<UUID>) {
        outcomes.removeAll { ids.contains($0.id) }
        removeReadings(of: ids)
        save()
    }

    /// Takes the history entries of these register results out of every item. Does not save.
    private func removeReadings(of ids: Set<UUID>) {
        for (id, var log) in logs where log.observations.contains(where: { $0.outcomeID.map(ids.contains) ?? false }) {
            log.observations.removeAll { $0.outcomeID.map(ids.contains) ?? false }
            logs[id] = log
        }
    }

    func outcomes(for id: String) -> [RegisterOutcome] {
        outcomes.filter { $0.itemID == id }
    }

    /// How the user's register tests have gone: the personal hit rate.
    struct Tally: Hashable, Sendable {
        var tests = 0
        var pennies = 0
        var clearance = 0
        var fullPrice = 0
        var blocked = 0

        var summary: String {
            guard tests > 0 else { return "No register tests logged yet." }
            var parts = ["\(tests) register test\(tests == 1 ? "" : "s")"]
            if pennies > 0 { parts.append("\(pennies) at the bottom price") }
            if clearance > 0 { parts.append("\(clearance) at a clearance price") }
            if fullPrice > 0 { parts.append("\(fullPrice) at full price") }
            if blocked > 0 { parts.append("\(blocked) blocked or declined") }
            return parts.joined(separator: " · ")
        }
    }

    /// Every register test, at any store.
    func tally() -> Tally {
        tally(of: outcomes)
    }

    /// The register tests at one store. A store is its retailer and its number together:
    /// Home Depot and Lowe's number their stores in the same range.
    func tally(retailer: Retailer, storeNumber: String) -> Tally {
        tally(of: outcomes.filter { $0.retailer == retailer && StoreIdentity.same($0.storeNumber, storeNumber) })
    }

    private func tally(of outcomes: [RegisterOutcome]) -> Tally {
        var tally = Tally()
        for outcome in outcomes where outcome.result.wasScanned {
            tally.tests += 1
            switch outcome.result {
            case .penny: tally.pennies += 1
            case .clearancePrice: tally.clearance += 1
            case .fullPrice: tally.fullPrice += 1
            case .stopSale, .refused, .notInSystem: tally.blocked += 1
            case .notFound: break
            }
        }
        return tally
    }

    // MARK: Export

    static let csvHeader = "type,date,retailer,store,title,sku,upc,price,tag_price,was,result,bought,left_behind,place,tag_date,tag_color,aisle,bay,note"
    /// The note on a tag row whose price was worked out from the tag's layout. "Penny" is
    /// Home Depot's word; a Lowe's row says only that the price was not read.
    static func csvUnreadPriceNote(for retailer: Retailer) -> String {
        retailer == .homeDepot ? "Price not read: the tag is laid out like a penny tag" : "Price not read"
    }
    /// What such a row says in place of the tag's kind.
    static func csvUnreadPriceResult(for retailer: Retailer) -> String {
        retailer == .homeDepot ? "Looks like a penny tag" : "Price not read"
    }
    /// What a tag row says in place of the tag's kind when the tag prints the bottom price.
    /// Never "Penny tag": a tag is not a register result.
    static func csvBottomPriceResult(_ cents: Int) -> String {
        "Tag prints \(cents)¢"
    }
    /// The note on a tag row whose printed price is the retailer's bottom price.
    static func csvBottomPriceNote(_ cents: Int) -> String {
        "Tag prints \(cents)¢. Only the register can confirm that price."
    }

    /// One cell of a CSV row. A cell holding a comma, a quote or a line break (either kind)
    /// is quoted. A cell that starts with a character a spreadsheet takes as the start of a
    /// formula is made plain text with a leading apostrophe: names and notes come from store
    /// pages, camera-read tags and the keyboard.
    static func csvCell(_ text: String?) -> String {
        var text = text ?? ""
        if let first = text.unicodeScalars.first, "=+-@\t\r".unicodeScalars.contains(first) { text = "'" + text }
        let needsQuotes = text.unicodeScalars.contains { ",\"\n\r".unicodeScalars.contains($0) }
        return needsQuotes ? "\"\(text.replacing("\"", with: "\"\""))\"" : text
    }

    /// The register log and tag log as CSV text, for the user's own spreadsheet.
    ///
    /// - `price` is what the register charged, on register rows only.
    /// - `tag_price` is the price printed on a shelf tag, on tag rows only, and only when it
    ///   was read as text and is above the bottom price. A tag laid out like a penny tag has
    ///   no price to export, and a tag that prints the bottom price is not a register result:
    ///   for both the cell is left empty, and `result` and `note` say what the tag showed
    ///   ("Looks like a penny tag", "Tag prints 1¢", "Tag prints 2¢"). So the bottom price
    ///   appears as a value only where the register charged it, and no tag row is called a
    ///   penny tag.
    /// - Dates are calendar days in the user's own time zone.
    func exportCSV() -> String {
        func money(_ cents: Int?) -> String {
            cents.map { String(format: "%d.%02d", $0 / 100, $0 % 100) } ?? ""
        }
        func count(_ number: Int?) -> String {
            number.map { String($0) } ?? ""
        }
        func cell(_ text: String?) -> String {
            Self.csvCell(text)
        }
        let day = Date.ISO8601FormatStyle(timeZone: .current).year().month().day()
        var rows = [Self.csvHeader]
        for outcome in outcomes {
            rows.append([
                "register", outcome.date.formatted(day), cell(outcome.retailer.shortName), cell(outcome.storeNumber),
                cell(outcome.title), cell(outcome.sku), cell(outcome.upc), money(outcome.paidCents), "", "",
                cell(outcome.result.label(for: outcome.retailer)), count(outcome.bought),
                count(outcome.leftBehind), cell(outcome.place?.label), "", "", "", "", cell(outcome.note),
            ].joined(separator: ","))
        }
        for tag in tagLog {
            let unread = tag.priceIsInferred
            // A price of zero or less is a misread, not a price the tag prints.
            let printed = tag.priceCents.flatMap { $0 > 0 ? $0 : nil }
            // A bottom price a tag prints is said in words, like everywhere else: only the
            // register (or the store's page) puts that amount in a price cell.
            let bottom = printed.flatMap { $0 <= TagRules.pennyRangeCents(for: tag.retailer) ? $0 : nil }
            // The kind is worked out again from the reading, so a kind saved by an earlier
            // build (which called a Lowe's tag of a few cents a penny tag) is not repeated.
            let result: String
            let note: String
            if unread {
                result = Self.csvUnreadPriceResult(for: tag.retailer)
                note = Self.csvUnreadPriceNote(for: tag.retailer)
            } else if let bottom {
                result = Self.csvBottomPriceResult(bottom)
                note = Self.csvBottomPriceNote(bottom)
            } else {
                result = TagRules.kindName(TagRules.kind(of: tag), for: tag.retailer)
                note = ""
            }
            rows.append([
                "tag", tag.capturedAt.formatted(day), cell(tag.retailer.shortName), cell(tag.storeNumber),
                cell(tag.title), cell(tag.sku), cell(tag.upc), "", unread || bottom != nil ? "" : money(printed),
                money(tag.wasCents), cell(result), "", "", "",
                tag.tagDate?.formatted(day) ?? "", cell(tag.color.displayName), cell(tag.aisle), cell(tag.bay), cell(note),
            ].joined(separator: ","))
        }
        return rows.joined(separator: "\n") + "\n"
    }

    // MARK: Persistence

    private func save() {
        if mustSetAsideBeforeSaving {
            // The file that is there was never read. Move it out of the way; if that cannot be
            // done either, leave it alone and try again at the next save.
            let names = Self.asideURLs(for: fileURL)
            let target = names.first { !FileManager.default.fileExists(atPath: $0.path) } ?? names[names.count - 1]
            if FileManager.default.fileExists(atPath: fileURL.path) {
                // Every name taken: the last one is replaced.
                if FileManager.default.fileExists(atPath: target.path) { try? FileManager.default.removeItem(at: target) }
                guard (try? FileManager.default.moveItem(at: fileURL, to: target)) != nil else { return }
            }
            mustSetAsideBeforeSaving = false
        }
        let saved = Saved(logs: logs, tagLog: tagLog, outcomes: outcomes)
        if let data = try? JSONEncoder().encode(saved) {
            try? data.write(to: fileURL, options: .atomic)
        }
    }
}
