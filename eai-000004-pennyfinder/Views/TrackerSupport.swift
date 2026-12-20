import CoreTransferable
import SwiftUI
import UniformTypeIdentifiers

/// The four lists inside the Tracker tab.
enum TrackerSegment: String, CaseIterable, Identifiable {
    case tracking, tags, register, scans

    var id: String { rawValue }

    var label: String {
        switch self {
        case .tracking: "Tracking"
        case .tags: "Tags"
        case .register: "Register"
        case .scans: "Scans"
        }
    }
}

/// What the Tracker's detail pane (or pushed screen) is showing.
enum TrackerSelection: Hashable, Identifiable {
    /// An item's page. `watchedID` is set when it was opened from the tracked list.
    case item(DetailItem, watchedID: String?)
    /// A tracked item whose store page has not been read yet (tracked from a shelf tag), by
    /// its watch-list ID. It has no page reading to show, so it opens `TrackerUncheckedItemView`.
    case unchecked(watchedID: String)
    case tag(TagReading)
    case outcome(RegisterOutcome)

    var id: String {
        switch self {
        case let .item(item, watchedID): "item|\(watchedID ?? "")|\(item.id)"
        case let .unchecked(watchedID): "unchecked|\(watchedID)"
        case let .tag(reading): "tag|\(reading.id.uuidString)"
        case let .outcome(outcome): "outcome|\(outcome.id.uuidString)"
        }
    }
}

/// How the tracked list is ordered.
enum TrackerSort: String, CaseIterable, Identifiable {
    case recentlyChanged, biggestDrop, oldestTag, lowestPrice

    var id: String { rawValue }

    var label: String {
        switch self {
        case .recentlyChanged: "Recently changed"
        case .biggestDrop: "Biggest drop"
        case .oldestTag: "Oldest tag date"
        case .lowestPrice: "Lowest price"
        }
    }

    /// Items the order cannot place (no change yet, no tag date, no price) go last, in the
    /// order they were added.
    func apply(to entries: [TrackerEntry]) -> [TrackerEntry] {
        func ordered<Key: Comparable>(_ key: (TrackerEntry) -> Key?, ascending: Bool) -> [TrackerEntry] {
            entries.enumerated().sorted { lhs, rhs in
                switch (key(lhs.element), key(rhs.element)) {
                case let (l?, r?) where l != r: ascending ? l < r : l > r
                case (_?, nil): true
                case (nil, _?): false
                default: lhs.offset < rhs.offset
                }
            }.map(\.element)
        }
        switch self {
        case .recentlyChanged: return ordered(\.lastChange, ascending: false)
        case .biggestDrop: return ordered({ $0.changeCents.flatMap { $0 < 0 ? $0 : nil } }, ascending: true)
        case .oldestTag: return ordered(\.log.tagDate, ascending: true)
        case .lowestPrice: return ordered(\.rankedCents, ascending: true)
        }
    }
}

/// A tracked item together with its history, and the figures the tracked list shows for it.
struct TrackerEntry: Identifiable {
    var watched: WatchedItem
    var log: TrackLog

    var id: String { watched.id }

    var snapshot: ProductSnapshot? { watched.snapshot }

    /// The markdown steps: the readings that count as a price of the item, in date order with
    /// repeats of the same price dropped. `TrackLog.priceSteps` decides what counts: never a
    /// tag's bottom-range or worked-out price, and never a page's online-only price.
    var steps: [PriceObservation] { log.priceSteps }

    /// The source the row's headline price comes from: the page (or the record standing in
    /// for it) once one has been read, else the source of the latest reading kept.
    var headlineSource: PriceObservation.Source? {
        if let snapshot { return snapshot.isThirdPartyRecord ? .record : .site }
        return steps.last?.source
    }

    /// The steps the row's small chart draws: ONE source's own series (`TrackLog.series`), the
    /// source the headline price comes from. The chart has no legend and no room for one, so
    /// it never mixes sources: a shelf tag, a PennyCentral record or a register result drawn
    /// into the store page's line would read as the store's price moving. The row says in
    /// words what those other sources showed.
    var chartSteps: [PriceObservation] {
        guard let source = headlineSource else { return [] }
        return log.series(from: source)
    }

    /// The price to show for the item. Once the store's page (or the record that stands in
    /// for it) has been read, it is that page's price and nothing else: an older reading is
    /// never passed off as what the page says now. Before that, the latest reading kept.
    /// `headline` says what kind of price it is, which is what a row must show with it.
    var currentCents: Int? {
        if let snapshot { return snapshot.priceCents }
        return steps.last?.priceCents
    }

    /// What the row's big line is, by the evidence behind it. Only `storePrice` and a
    /// register reading are a price the store charged; everything else is named for what it is.
    enum Headline: Equatable {
        /// The store's page showed this price for the store (it may be the bottom price).
        case storePrice(Int)
        /// The page showed only the online price of an in-store clearance item.
        case onlinePrice(Int)
        /// A third party's record. `atBottom` when it is the retailer's bottom price, which a
        /// record never makes a price: the row says "Recorded 1¢" in words.
        case record(Int, atBottom: Bool)
        /// No page read yet: the latest reading kept, with its source.
        case reading(Int, PriceObservation.Source)
        /// The page was read and showed no price.
        case noPagePrice
        /// Nothing read yet.
        case nothing
    }

    var headline: Headline {
        if let snapshot {
            guard let price = snapshot.priceCents, price > 0 else { return .noPagePrice }
            if snapshot.isThirdPartyRecord {
                return .record(price, atBottom: PennyAnalyzer.isBottomPrice(price, for: snapshot.retailer))
            }
            return snapshot.clearancePriceHidden ? .onlinePrice(price) : .storePrice(price)
        }
        guard let latest = steps.last, let price = latest.priceCents else { return .nothing }
        return .reading(price, latest.source)
    }

    /// The price the "Lowest price" order ranks by: the headline when it is a price somebody
    /// was shown for the store. A record's bottom price is not one, so it does not rank an
    /// item first.
    var rankedCents: Int? {
        switch headline {
        case .record(_, atBottom: true), .noPagePrice, .nothing: return nil
        default: return currentCents
        }
    }

    /// The price "since you started tracking" is measured from. Like every change, it is measured within
    /// one source at one store (`TrackLog.series(from:)`): once the store's page (or the
    /// record that stands in for it) has been read, the start is the first price that same
    /// source showed for that store. So an item saved from a shelf tag, or from a PennyCentral
    /// record whose store page has been read since, does not show the gap between the tag or
    /// the record and the page as the price moving: that is two sources disagreeing.
    ///
    /// Before any page has been read, the start is the price the item was saved with, unless
    /// that was a tag's bottom price, which is never the item's price.
    private var startCents: Int? {
        guard let snapshot else {
            guard let saved = watched.addedPriceCents else { return steps.first?.priceCents }
            // A saved bottom price (or nothing) came from a tag, read or worked out: never a start.
            if saved <= bottomCents {
                return steps.first?.priceCents
            }
            return saved
        }
        let source: PriceObservation.Source = snapshot.isThirdPartyRecord ? .record : .site
        if let first = log.series(from: source).first?.priceCents { return first }
        // None of that source's readings counts as a price (a page that shows only the online
        // price). The saved price still stands when it was that same source's first reading.
        let earliest = log.observations.first { $0.source == source && $0.priceCents != nil }
        return earliest?.priceCents == watched.addedPriceCents ? watched.addedPriceCents : nil
    }

    /// At or under this, a tag's price is never shown as the item's price: the bottom price
    /// itself (1¢ at Home Depot, 2¢ at Lowe's) and, at Lowe's, a 1¢ that can only be a misread.
    private var bottomCents: Int { TagRules.pennyRangeCents(for: watched.retailer) }

    /// The newest attached tag priced in the bottom range, whether the 1¢ was read from its
    /// print or only worked out from its layout. A tag's bottom price is never shown as the
    /// item's price, in the figures or in the chart: only a store page or a register can put
    /// 1¢ on screen.
    var pennyTag: TagReading? {
        // A tag whose penny was only worked out from its layout is attached without a price.
        log.tags.filter { $0.priceIsInferred || ($0.priceCents ?? .max) <= bottomCents }.max { $0.capturedAt < $1.capturedAt }
    }

    /// Whether a logged observation is a shelf tag's bottom-range price.
    private func isPennyTagReading(_ observation: PriceObservation) -> Bool {
        observation.source == .tag && (observation.priceCents ?? .max) <= bottomCents
    }

    /// Cents the price moved since tracking started (negative is a drop). Never measured to
    /// a record's bottom price: a record that lists 1¢ is not the price having dropped.
    var changeCents: Int? {
        if case .record(_, atBottom: true) = headline { return nil }
        // A page that showed no price (zero or less) has nothing to compare.
        guard let start = startCents, let current = currentCents, current > 0, start > 0, start != current else { return nil }
        return current - start
    }

    /// When the price last really moved while tracked: the newest change inside any one
    /// source's own series, at one store (`TrackLog.lastChange(in:)`). A first shelf tag
    /// reading, a record that disagrees with the page, or a register result beside a page
    /// price is another source speaking, not a change, and does not move the item up the
    /// "Recently changed" order.
    var lastChange: Date? {
        [PriceObservation.Source.site, .record, .tag, .register].compactMap { log.lastChange(in: $0)?.date }.max()
    }

    /// The latest step of the history, with the step listed before it, when it was made
    /// after the user last opened the item. The two may be from different sources, so this is
    /// "something new to read", not "the price moved": `unseenText` words it, and
    /// `hasUnseenPriceChange` says whether the item's own price moved.
    var unseenChange: (from: Int, to: Int, step: PriceObservation, previous: PriceObservation)? {
        let steps = steps
        guard steps.count >= 2, let last = steps.last, let to = last.priceCents else { return nil }
        let previous = steps[steps.count - 2]
        guard let from = previous.priceCents else { return nil }
        if let viewed = log.lastViewed, last.date <= viewed { return nil }
        return (from, to, last, previous)
    }

    /// The item's page price changed since the user last opened it (`TrackLog.unseenChange`):
    /// the store page against itself, or a record against itself while no page has been read.
    var hasUnseenPriceChange: Bool { log.unseenChange != nil }

    /// What the row's "New:" line says about `unseenChange`. Only a step of one source's own
    /// series, at one store, is worded as the price moving ("$44.50 to $22.25"). A shelf tag
    /// or a register result is worded as what was seen in the store, and a record beside a
    /// store page as the two saying different things.
    var unseenText: String? {
        func amount(_ cents: Int) -> String { PennyAnalyzer.amountText(cents) }
        guard let change = unseenChange else { return nil }
        let step = change.step
        let record = PriceObservation.Source.record.label
        switch step.source {
        case .tag, .register:
            return TrackerText.lowercasedFirst(TrackerText.sentence(for: step))
        case .site:
            if let before = log.previous(of: step)?.priceCents {
                return "store page went from \(amount(before)) to \(amount(change.to)), \(step.date.agoText)"
            }
            if change.previous.source == .record {
                // Two sources disagreeing is not the store changing its price.
                return "store page shows \(amount(change.to)); the \(record) said \(amount(change.from))"
            }
            return "store page shows \(amount(change.to)), \(step.date.agoText)"
        case .record:
            // Once the store's page has been read, a record is a second opinion beside it.
            if log.pageSource == .site, let page = log.series(from: .site).last?.priceCents {
                return "\(record) says \(amount(change.to)); the store page showed \(amount(page))"
            }
            if let before = log.previous(of: step)?.priceCents {
                return "\(record) went from \(amount(before)) to \(amount(change.to)), \(step.date.agoText)"
            }
            return "\(record) says \(amount(change.to)), \(step.date.agoText)"
        }
    }

    /// The latest shelf tag or register reading, when it says something the store page does
    /// not: it is newer than the page reading, or it is lower. Home Depot's page often shows
    /// only the online price, and a penny never shows on the site at all, so a lower price
    /// seen in the store stays worth showing after the page is read again.
    var storeReading: PriceObservation? {
        guard let snapshot else { return nil }
        let latest = log.observations
            .filter { $0.priceCents != nil && ($0.source == .tag || $0.source == .register) && !isPennyTagReading($0) }
            .max { $0.date < $1.date }
        guard let latest, let seen = latest.priceCents, seen != snapshot.priceCents else { return nil }
        guard latest.date > snapshot.dataDate || seen < (snapshot.priceCents ?? .max) else { return nil }
        return latest
    }

    var window: PennyWindow? { PennyWindow(tagDate: log.tagDate) }

    /// 7 to 13 weeks after its tag date (days 49 to 91), where the PennyCentral guide puts
    /// Home Depot's late markdowns. Never true for Lowe's, which publishes no schedule.
    func inLateWindow(now: Date = .now) -> Bool {
        watched.retailer == .homeDepot && window?.phase(now: now) == .inside
    }

    /// There is more here than the item itself: stopping would throw something away.
    var hasHistory: Bool {
        steps.count > 1 || !log.tags.isEmpty || !log.signals.isEmpty || log.remindAt != nil
            || !log.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}

extension PennyWindow {
    /// One more than the full weeks since the tag date. Not shown anywhere by the Tracker's
    /// own screens, which give elapsed weeks (`onClearanceText`); kept for the Tags list.
    func week(now: Date = .now) -> Int {
        weekNumber(now: now)
    }

    /// One line for a list row: "9 weeks on clearance · 7 to 13 weeks after the tag date".
    /// Weeks are weeks elapsed since the tag date. The 7 to 13 weeks are Home Depot's
    /// pattern, so a Lowe's item gets how long it has been on clearance and nothing more.
    func rowText(retailer: Retailer, now: Date = .now) -> String {
        // A date a day or two ahead is a tag printed for a markdown that has not begun.
        guard daysIn(now: now) >= 0 else { return "Tag dated \(TrackerText.day(tagDate, now: now)), not started yet" }
        let elapsed = onClearanceText(now: now)
        guard retailer == .homeDepot else { return elapsed }
        switch phase(now: now) {
        case .before: return "\(elapsed) · PennyCentral's guide puts late markdowns from about \(TrackerText.day(opens, now: now))"
        case .inside: return "\(elapsed) · 7 to 13 weeks after the tag date"
        case .after: return "\(elapsed) · past the 7 to 13 weeks after the tag date"
        }
    }
}

enum TrackerText {
    /// "1007-733-912" for a ten-digit Home Depot SKU, "514-706" for a six-digit one.
    static func sku(_ digits: String, retailer: Retailer) -> String {
        guard retailer == .homeDepot, digits.allSatisfy(\.isNumber) else { return digits }
        switch digits.count {
        case 10: return "\(digits.prefix(4))-\(digits.dropFirst(4).prefix(3))-\(digits.suffix(3))"
        case 6: return "\(digits.prefix(3))-\(digits.suffix(3))"
        default: return digits
        }
    }

    /// "Oct 10", with the year added when it is not this year.
    static func day(_ date: Date, now: Date = .now) -> String {
        if Calendar.current.isDate(date, equalTo: now, toGranularity: .year) {
            return date.formatted(.dateTime.month(.abbreviated).day())
        }
        return date.formatted(date: .abbreviated, time: .omitted)
    }

    /// "Shelf tag showed $29.98, 1 hour ago" for a reading made in the store; "You logged 1¢
    /// at the register, 3 hours ago" for the user's own register result.
    static func sentence(for reading: PriceObservation) -> String {
        let amount = reading.priceCents.map { PennyAnalyzer.amountText($0) } ?? "no price"
        return reading.source == .register
            ? "You logged \(amount) at the register, \(reading.date.agoText)"
            : "Shelf tag showed \(amount), \(reading.date.agoText)"
    }

    /// "$8.74", and "1¢" for a bottom price: never "$0.01".
    static func amount(_ cents: Int) -> String {
        PennyAnalyzer.amountText(cents)
    }

    /// "found: behind newer stock" reads better mid-line than the menu's capitalised label.
    static func lowercasedFirst(_ text: String) -> String {
        text.prefix(1).lowercased() + text.dropFirst()
    }

    /// "Riverton #4102", from whichever parts are known.
    static func store(name: String?, number: String?) -> String? {
        switch (name?.trimmingCharacters(in: .whitespaces), number) {
        case let (name?, number?) where !name.isEmpty: "\(name) #\(number)"
        case let (name?, nil) where !name.isEmpty: name
        case let (_, number?): "Store #\(number)"
        default: nil
        }
    }
}

/// The register and tag logs as a .csv file for the share sheet. The text is put together
/// when the file is asked for, not every time the screen that offers it is drawn.
nonisolated struct TrackerCSVFile: Transferable, Sendable {
    var fileName: String
    var text: @MainActor @Sendable () -> String

    @MainActor
    init(tracker: ClearanceTracker, date: Date = .now) {
        // The user's own calendar day, not the day in UTC.
        fileName = "centseeker-log-\(TrackerCSV.day(date)).csv"
        text = { TrackerCSV.text(from: tracker) }
    }

    static var transferRepresentation: some TransferRepresentation {
        DataRepresentation(exportedContentType: .commaSeparatedText) { file in
            await Data(file.text().utf8)
        }
        .suggestedFileName { $0.fileName }
    }
}

/// The exported log, as `ClearanceTracker.exportCSV()` writes it: local calendar days, a
/// separate column for a tag's printed price (empty, with a note, when the price was only
/// worked out from the tag's layout), and cells that start like a formula made plain text.
@MainActor
enum TrackerCSV {
    /// "2026-12-13" in the user's own time zone.
    nonisolated static func day(_ date: Date) -> String {
        date.formatted(Date.ISO8601FormatStyle(timeZone: .current).year().month().day())
    }

    static func text(from tracker: ClearanceTracker) -> String {
        tracker.exportCSV()
    }

    /// Splits CSV text into records and fields, minding quoted cells (which may hold commas,
    /// quotes and line breaks).
    static func records(in text: String) -> [[String]] {
        var records: [[String]] = []
        var record: [String] = []
        var field = ""
        var quoted = false
        // Unicode scalars, so "\r\n" is seen as two characters and a lone "\n" ends a row.
        var scalars = text.unicodeScalars.makeIterator()
        var pending = scalars.next()
        while let scalar = pending {
            pending = scalars.next()
            if quoted {
                if scalar == "\"" {
                    if pending == "\"" {
                        field.unicodeScalars.append("\"")
                        pending = scalars.next()
                    } else {
                        quoted = false
                    }
                } else {
                    field.unicodeScalars.append(scalar)
                }
            } else if scalar == "\"", field.isEmpty {
                quoted = true
            } else if scalar == "," {
                record.append(field)
                field = ""
            } else if scalar == "\n" {
                record.append(field)
                records.append(record)
                record = []
                field = ""
            } else {
                field.unicodeScalars.append(scalar)
            }
        }
        if !field.isEmpty || !record.isEmpty {
            record.append(field)
            records.append(record)
        }
        return records
    }
}

/// A capsule label for a menu, in the style of the Deals filter chips.
struct TrackerChip: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    var title: String
    var symbol: String
    var active = false

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: symbol)
            Text(title)
                .multilineTextAlignment(.leading)
            Image(systemName: "chevron.down")
                .font(.caption2.weight(.semibold))
        }
        .font(.subheadline.weight(active ? .semibold : .regular))
        // One line at ordinary sizes; at the accessibility sizes the title wraps instead of
        // being cut short.
        .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        .foregroundStyle(active ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
        .background(.quaternary.opacity(0.6), in: .capsule)
    }
}

/// The empty state of a segment, as a row of the grouped list: a symbol, a title and a
/// sentence or two, centred on the list's own background.
struct TrackerEmptyHeader: View {
    var title: String
    var message: String
    var symbol: String

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: symbol)
                .font(.largeTitle)
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            Text(title)
                .font(.title3.weight(.bold))
            Text(message)
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
        .padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }
}

/// One of the steps an empty state lists: a symbol, what to do, and a line of detail.
struct TrackerHintRow: View {
    var title: String
    var detail: String
    var symbol: String

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Image(systemName: symbol)
                .font(.title3)
                .foregroundStyle(.tint)
                .frame(width: 30)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
        .accessibilityElement(children: .combine)
    }
}
