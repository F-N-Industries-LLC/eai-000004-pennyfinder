import SwiftUI

/// One thing the detail pane can show: a product page reading, a community lead, or both.
struct DetailItem: Hashable, Identifiable {
    var lead: PennyLead?
    var snapshot: ProductSnapshot?

    var id: String { (lead?.id ?? "") + "#" + (snapshot?.id ?? "") }

    var title: String { snapshot?.title ?? lead?.title ?? "Item" }
    var retailer: Retailer { snapshot?.retailer ?? lead?.retailer ?? .homeDepot }
}

struct VerdictBadge: View {
    var level: PennyVerdict.Level
    var compact = false
    /// Wording to show in place of the level's own, for rows that know more (for example the
    /// markdown stage). The color and symbol still come from the level.
    var title: String?

    var body: some View {
        Label(title ?? level.label, systemImage: level.symbol)
            .font(compact ? .caption2.weight(.bold) : .caption.weight(.bold))
            .labelStyle(.titleAndIcon)
            // Two lines at the largest text sizes, where one line cut "CLEARANCE NEARBY" down
            // to "CLEARANCE NE…" and lost the word that matters.
            .lineLimit(2)
            .fixedSize(horizontal: false, vertical: true)
            .padding(.horizontal, compact ? 6 : 8)
            .padding(.vertical, compact ? 2 : 4)
            .foregroundStyle(level == .regular ? AnyShapeStyle(.secondary) : AnyShapeStyle(.white))
            .background(
                level == .regular ? AnyShapeStyle(.quaternary) : AnyShapeStyle(level.color),
                in: .capsule
            )
            .accessibilityLabel((title ?? level.label).capitalized)
    }
}

// MARK: Honest wording shared by the rows

extension Money {
    /// "1¢" for amounts under a dollar, for naming the bottom price in a sentence.
    static func centsText(_ cents: Int) -> String {
        cents < 100 ? "\(cents)¢" : string(cents)
    }

    /// A price as a row writes it in a sentence: the retailer's bottom price in cents ("1¢",
    /// and "2¢" at Lowe's), and 1¢ anywhere the same way (never "$0.01"); anything else in
    /// dollars.
    static func priceText(_ cents: Int, retailer: Retailer) -> String {
        PennyAnalyzer.isBottomPrice(cents, for: retailer) || cents == 1 ? "\(cents)¢" : string(cents)
    }
}

extension ProductSnapshot {
    /// The verdict a list row shows: `PennyAnalyzer`'s, which already reads no markdown depth
    /// into Home Depot's online price and never calls a record or a missing price a penny.
    func rowVerdict(lead: PennyLead?) -> PennyVerdict {
        PennyAnalyzer.evaluate(self, lead: lead)
    }

    /// The badge for that verdict. The verdict carries its own wording where the level's label
    /// would overstate what is known ("PENNY RECORD", "IN-STORE CLEARANCE", "2¢ PRICE"…).
    func rowBadge(for verdict: PennyVerdict) -> (level: PennyVerdict.Level, title: String?) {
        (verdict.level, verdict.title)
    }

    /// Wording for the bottom-price badge where "PENNY PRICE" would be wrong. At Lowe's the
    /// bottom price is 2¢ and is not called a penny: it is named as the price the page shows.
    var bottomPriceTitle: String? {
        guard retailer == .lowes, let price = priceCents else { return nil }
        return "\(Money.centsText(price)) PRICE"
    }

    /// The price as a row writes it: the bottom price in cents ("1¢", "2¢"), never "$0.01",
    /// and anything else in dollars. Nil when no price was shown (a price of nothing is a
    /// price that failed to show).
    var rowPriceText: String? {
        guard let priceCents, priceCents > 0 else { return nil }
        return Money.priceText(priceCents, retailer: retailer)
    }

    /// True for a third party's record of the bottom price. A row words that as "Recorded
    /// 1¢": only a store page or the user's own register result puts 1¢ on show as a price.
    var isBottomPriceRecord: Bool {
        isThirdPartyRecord && PennyAnalyzer.isBottomPrice(self)
    }

    /// Where a reading came from and how old it is: "homedepot.com · 20 minutes ago", or
    /// "PennyCentral record · updated 2 days ago" for someone else's earlier reading.
    ///
    /// A record's age is the source's own, counted from now. The source words it relative to
    /// when the page was read ("Updated 2 days ago"), so that wording is only repeated while
    /// the reading is fresh; later the time it stood for is used. A record that gave no age
    /// says so, and says when the app read it, rather than passing the reading off as a check.
    var rowSourceLine: String {
        if isThirdPartyRecord {
            let words = checkedText?.nilIfBlank.map { $0.prefix(1).lowercased() + $0.dropFirst() }
            let readRecently = Date.now.timeIntervalSince(fetchedAt) < 3_600
            let age: String
            if let words, readRecently {
                age = words
            } else if let checkedAt, checkedAt <= .now {
                // A check time ahead of the clock is a clock that was changed, not an age.
                age = "updated \(checkedAt.agoText)"
            } else if let words, let read = Self.knownAgo(fetchedAt) {
                age = "\(words), as read \(read)"
            } else {
                age = "age not given" + (Self.knownAgo(fetchedAt).map { " · read \($0)" } ?? "")
            }
            return "\(sourceLabel) record · \(age)"
        }
        let host = sourceLabel.hasPrefix("www.") ? String(sourceLabel.dropFirst(4)) : sourceLabel
        return "\(host) · \(Self.knownAgo(dataDate) ?? "age not known")"
    }

    /// "20 minutes ago", or nil for a time that says nothing: the stand-in a saved reading
    /// with no time decodes to (`init(from:)`), or a time ahead of the device's clock.
    private static func knownAgo(_ date: Date) -> String? {
        guard date.timeIntervalSinceReferenceDate > 0, date <= .now.addingTimeInterval(60) else { return nil }
        return date.agoText
    }
}

/// The price line of a row: the price, the WAS price struck through and the percent off.
///
/// Three cases are worded differently on purpose. A third party's record is marked
/// "recorded", and a record of the bottom price is not set as a price at all: it reads
/// "Recorded 1¢". The bottom price a store page shows is written in cents ("1¢"), never
/// "$0.01". And when Home Depot lists an item as in-store clearance but shows only its online
/// price, the line says so and shows no WAS price or percent off, because that price is not
/// the clearance price.
struct SnapshotPriceLine: View {
    var snapshot: ProductSnapshot
    /// Color for the percent off, normally the verdict's.
    var accent: Color = .secondary

    var body: some View {
        if snapshot.clearancePriceHidden {
            VStack(alignment: .leading, spacing: 2) {
                Text("In-store clearance price not shown online")
                    .font(.caption.weight(.semibold))
                    .fixedSize(horizontal: false, vertical: true)
                if let price = snapshot.priceCents, price > 0 {
                    Text("Online price \(Money.string(price))")
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                }
            }
        } else {
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .firstTextBaseline, spacing: 6) { parts }
                VStack(alignment: .leading, spacing: 2) { parts }
            }
        }
    }

    @ViewBuilder
    private var parts: some View {
        SnapshotPriceFigure(snapshot: snapshot)
        if let was = snapshot.wasCents, was > (snapshot.priceCents ?? 0) {
            Text(Money.string(was))
                .font(.caption)
                .monospacedDigit()
                .strikethrough()
                .foregroundStyle(.secondary)
                .accessibilityLabel("was \(Money.string(was))")
        }
        if let percent = snapshot.percentOff, !PennyAnalyzer.isBottomPrice(snapshot) {
            // A bottom price is not a stage of markdown, so it carries no percentage (which
            // rounding would put at 100 for 1¢ from $12.97; `percentOff` stops at 99).
            Text("\(percent)% off")
                .font(.caption.weight(.semibold))
                .foregroundStyle(accent)
        }
    }
}

/// The price itself, as every row sets it: "$8.74" for a store page's price, "$8.74 recorded"
/// for a third party's record, "Recorded 1¢" (words, not a price) for a record of the bottom
/// price, "1¢" for a bottom price the store's own page shows, and "No price shown" when the
/// source showed none.
struct SnapshotPriceFigure: View {
    var snapshot: ProductSnapshot

    var body: some View {
        if let text = snapshot.rowPriceText {
            if snapshot.isBottomPriceRecord {
                Text("Recorded \(text)")
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .accessibilityLabel("\(snapshot.sourceLabel) recorded \(text). Not a live price.")
            } else {
                // A price is never broken across lines. Where "recorded" does not fit beside
                // it (the largest text sizes), the word goes underneath.
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) { figure(text) }
                    VStack(alignment: .leading, spacing: 0) { figure(text) }
                }
                .accessibilityElement(children: .combine)
            }
        } else {
            Text("No price shown")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    @ViewBuilder
    private func figure(_ text: String) -> some View {
        Text(text)
            .font(.headline)
            .monospacedDigit()
            .fixedSize()
        if snapshot.isThirdPartyRecord {
            Text("recorded")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize()
        }
    }
}

/// A list row for a product reading.
struct SnapshotRow: View {
    @Environment(AppModel.self) private var model
    var snapshot: ProductSnapshot
    var lead: PennyLead?

    var body: some View {
        let verdict = snapshot.rowVerdict(lead: lead ?? model.lead(matching: snapshot))
        let badge = snapshot.rowBadge(for: verdict)
        HStack(alignment: .top, spacing: 12) {
            Thumbnail(url: snapshot.imageURL)
            VStack(alignment: .leading, spacing: 4) {
                Text(snapshot.title)
                    .font(.subheadline.weight(.medium))
                    .rowTitleLines()
                if let number = ItemNumberChip.number(sku: model.storeSKU(snapshot: snapshot, lead: lead), upc: snapshot.upc, pageID: snapshot.itemID) {
                    ItemNumberChip(kind: number.kind, retailer: snapshot.retailer, digits: number.digits)
                }
                SnapshotPriceLine(snapshot: snapshot, accent: badge.level.color)
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 6) {
                        VerdictBadge(level: badge.level, compact: true, title: badge.title)
                        StockText(snapshot: snapshot)
                    }
                    VStack(alignment: .leading, spacing: 4) {
                        VerdictBadge(level: badge.level, compact: true, title: badge.title)
                        StockText(snapshot: snapshot)
                    }
                }
                if snapshot.possiblePenny == true {
                    // The flag is a third party's estimate; the badge alone does not say whose.
                    ClearanceEvidenceTag(text: "Possible penny, \(ClearanceFinderService.sourceName) estimate", level: .possiblePenny)
                }
                if snapshot.isThirdPartyRecord {
                    // Someone else's earlier reading: say whose, and how old.
                    Text(snapshot.rowSourceLine)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                } else if let line = snapshot.matchedRecordRowLine() {
                    // A page reading matched to a record: say what is the record's.
                    Text(line)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            Spacer(minLength: 0)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }
}

/// A list row for a reported penny, with what the user's store shows if it was checked.
///
/// Every line says where it came from and how old it is. The bottom price on a report is
/// what other shoppers reported somewhere, so it is worded "Reported 1¢", named as a
/// PennyCentral report with when it was last seen, and never shown as the price at this
/// store. What the store's own page showed is a separate line, with when it was read.
struct LeadRow: View {
    var lead: PennyLead
    var check: ProductSnapshot?
    /// The user's state, so reports from it can be called out.
    var homeState: String?
    /// How the item's signals compare with the rest of the list, when the caller worked it out.
    var strength: SignalStrength?
    /// Set while the store's page for this item is being read.
    var isChecking = false
    var now: Date = .now

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Thumbnail(url: check?.imageURL ?? lead.imageURL)
            VStack(alignment: .leading, spacing: 4) {
                Text(check?.title ?? lead.title)
                    .font(.subheadline.weight(.medium))
                    .rowTitleLines()
                // The number on the shelf tag, on the front of the row for comparing in the aisle.
                ItemNumberChip(kind: .storeSKU, retailer: lead.retailer, digits: lead.sku)
                Text("Reported \(Money.centsText(lead.pennyCents ?? 1))")
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                    .foregroundStyle(PennyVerdict.Level.pennyLead.color)
                Text(Self.reportLine(lead, homeState: homeState, now: now))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let check {
                    Text(Self.storeLine(check, now: now))
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        // Wrap, never cut: at large text sizes one line ended "Your store's
                        // page: $4…", losing the one number the line is there for.
                        .fixedSize(horizontal: false, vertical: true)
                    StockText(snapshot: check)
                } else if !isChecking {
                    Text("Not checked at your store yet")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if isChecking { CheckingNowLabel() }
                if let strength, strength.isWorthShowing { SignalMeter(strength: strength) }
            }
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            Spacer(minLength: 0)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    /// "Your store's page: $44.98, read 2 hours ago". The bottom price is written in cents.
    /// A reading that is a third party's record is named as that, with the record's own age.
    static func storeLine(_ check: ProductSnapshot, now: Date = .now) -> String {
        if check.isThirdPartyRecord {
            let price = check.rowPriceText.map { "recorded \($0)" } ?? "no price"
            return "\(check.sourceLabel) record for your store: \(price), \(check.recordAgeText(now: now))"
        }
        let read = "read \(check.fetchedAt.agoText)"
        if check.clearancePriceHidden { return "Your store's page: clearance price not shown online, \(read)" }
        guard let price = check.rowPriceText else { return "Your store's page shows no price, \(read)" }
        return "Your store's page: \(price), \(read)"
    }

    /// "PennyCentral report · last seen 5 hours ago · 41 reports · 9 in TX": whose report it
    /// is, then how old, then how many.
    ///
    /// The age is counted from the report's own time when the list gives one. The list's
    /// words ("Today") were true when the list was read, so they are the fallback only.
    static func reportLine(_ lead: PennyLead, homeState: String?, now: Date = .now) -> String {
        var parts = ["\(lead.sourceName) report"]
        if let date = lead.lastSeenDate, date <= now {
            parts.append("last seen \(date.formatted(.relative(presentation: .named)))")
        } else if let seen = lead.lastSeen?.nilIfBlank {
            parts.append("last seen \(seen.lowercased())")
        } else {
            parts.append("date not given")
        }
        if let reports = lead.reports {
            parts.append("\(reports) report\(reports == 1 ? "" : "s")")
        }
        if let homeState, let here = lead.stateReports?[homeState], here > 0 {
            parts.append("\(here) in \(homeState)")
        } else if let states = lead.stateCount, states > 1 {
            parts.append("\(states) states")
        } else if let state = lead.states.first {
            parts.append(state)
        }
        return parts.joined(separator: " · ")
    }
}

/// A tracked item on the Deals screen: what the user's store shows now, how its price moved
/// since tracking began, how long its shelf tag says it has been on clearance, and whether the
/// price changed since the user last opened it.
struct WatchRow: View {
    @Environment(AppModel.self) private var model
    var entry: WatchedItem

    var body: some View {
        let log = model.tracker.log(for: entry.id)
        HStack(alignment: .top, spacing: 12) {
            Thumbnail(url: entry.snapshot?.imageURL ?? entry.imageURL)
            VStack(alignment: .leading, spacing: 4) {
                Text(entry.snapshot?.title ?? entry.title)
                    .font(.subheadline.weight(.medium))
                    .rowTitleLines()
                if let number = ItemNumberChip.number(
                    sku: model.storeSKU(snapshot: entry.snapshot, trackedCode: entry.code),
                    upc: entry.snapshot?.upc, pageID: entry.snapshot?.itemID ?? entry.pageID ?? entry.code
                ) {
                    ItemNumberChip(kind: number.kind, retailer: entry.retailer, digits: number.digits)
                }
                if let change = log.unseenChange {
                    // A dot in the app's accent marks a price change not yet looked at.
                    Label(Self.unseenText(change, retailer: entry.retailer), systemImage: "circle.fill")
                        .font(.caption.weight(.semibold))
                        .labelStyle(CompactLabelStyle(iconColor: .appAccent))
                        .imageScale(.small)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(Self.unseenSpoken(change, retailer: entry.retailer))
                }
                if let snapshot = entry.snapshot {
                    if snapshot.clearancePriceHidden {
                        SnapshotPriceLine(snapshot: snapshot)
                    } else {
                        ViewThatFits(in: .horizontal) {
                            HStack(alignment: .firstTextBaseline, spacing: 6) { price(snapshot, log: log) }
                            VStack(alignment: .leading, spacing: 2) { price(snapshot, log: log) }
                        }
                    }
                    StockText(snapshot: snapshot)
                    if let age = Self.clearanceAgeText(log.tagDate) {
                        Label(age, systemImage: "calendar")
                            .labelStyle(CompactLabelStyle())
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                            .accessibilityLabel("\(age), by its shelf tag date")
                    }
                    Text(snapshot.rowSourceLine)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let line = snapshot.matchedRecordRowLine() {
                        // A page reading matched to a record: say what is the record's.
                        Text(line)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                } else if !isChecking {
                    Text("Not checked at your store yet")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if isChecking { CheckingNowLabel() }
                let strength = model.strength(of: entry)
                if strength.isWorthShowing { SignalMeter(strength: strength) }
            }
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            Spacer(minLength: 0)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    /// The store's page for this item is being read now (`RefreshActivity`).
    private var isChecking: Bool { model.activity.isChecking(tracked: entry.id) }

    @ViewBuilder
    private func price(_ snapshot: ProductSnapshot, log: TrackLog) -> some View {
        SnapshotPriceFigure(snapshot: snapshot)
        // Measured inside one source at one store (`WatchedItem.comparedPrices`): never from
        // a shelf tag's price, and never between two stores. Nothing to compare, no line.
        if let prices = entry.comparedPrices(in: log) {
            let change = prices.now - prices.start
            if change != 0 {
                Label("\(Money.string(abs(change))) since you started tracking", systemImage: change < 0 ? "arrow.down" : "arrow.up")
                    .labelStyle(CompactLabelStyle())
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(change < 0 ? .green : .secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel("\(change < 0 ? "Down" : "Up") \(Money.string(abs(change))) since you started tracking")
            } else {
                Text("No change since you started tracking")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// "9 weeks on clearance": the whole weeks that have passed since the date on the item's
    /// shelf tag (days divided by seven, rounded down). Under seven days is "Under a week on
    /// clearance". Always weeks elapsed, never an ordinal ("week 10"). The same line for both
    /// retailers, with no markdown window: Home Depot's 7 to 13 weeks is not Lowe's.
    ///
    /// Nil without a tag date, or for one still ahead (a misread tag, or one printed before
    /// its markdown began).
    static func clearanceAgeText(_ tagDate: Date?, now: Date = .now) -> String? {
        guard let window = PennyWindow(tagDate: tagDate) else { return nil }
        let days = window.daysIn(now: now)
        guard days >= 0 else { return nil }
        let weeks = days / 7
        return weeks == 0 ? "Under a week on clearance" : "\(weeks) week\(weeks == 1 ? "" : "s") on clearance"
    }

    /// The dot says "new"; the words say what it was before. The earlier price is a store
    /// page's (`TrackLog.unseenChange`), so it may be the bottom price, written in cents.
    static func unseenText(_ change: (from: Int, to: Int, date: Date), retailer: Retailer) -> String {
        "New price · was \(Money.priceText(change.from, retailer: retailer))"
    }

    static func unseenSpoken(_ change: (from: Int, to: Int, date: Date), retailer: Retailer) -> String {
        let direction = change.to < change.from ? "dropped" : "went up"
        return "Price \(direction) from \(Money.priceText(change.from, retailer: retailer)) since you last looked"
    }
}

/// Icon and text close together on one baseline. A plain `Label` in a list row sets its icon
/// in the list's wide icon column, which is too much air for a caption inside a row.
struct CompactLabelStyle: LabelStyle {
    /// Color for the icon alone; nil leaves it the same as the text.
    var iconColor: Color?

    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            if let iconColor {
                configuration.icon.foregroundStyle(iconColor)
            } else {
                configuration.icon
            }
            configuration.title
        }
    }
}

/// What a source says about stock at the user's store, in one line.
///
/// A store page read for this store says "3 here". A third party's record is someone else's
/// earlier count, so it is worded as the record's ("Record lists 3 on hand") and never drawn in
/// the green that marks stock the store's own page shows now. The line wraps; it is never cut.
struct StockText: View {
    var snapshot: ProductSnapshot

    var body: some View {
        if let text {
            Label(text, systemImage: icon)
                .labelStyle(CompactLabelStyle())
                .font(.caption)
                .foregroundStyle(color)
                // No line limit: cut short, "Pickup Nearby: 1 in stock at Lakeside" lost which
                // store, and "3 here · Aisle 32, Bay 004" lost the bay.
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityLabel(spokenText ?? text)
        }
    }

    private var isRecord: Bool { snapshot.isThirdPartyRecord }

    private var text: String? { Self.text(for: snapshot) }

    /// The line for a snapshot, or nil when the source says nothing about stock or place.
    static func text(for snapshot: ProductSnapshot) -> String? {
        let place = snapshot.locationInStore
        if snapshot.isThirdPartyRecord {
            // Worded as what the record lists, in the secondary color: never "N here".
            if let stock = snapshot.stock {
                return (stock > 0 ? "Record lists \(stock) on hand" : "Record lists none on hand") + (place.map { " · \($0)" } ?? "")
            }
            if let note = snapshot.stockNote?.nilIfBlank {
                return "Record says " + note.prefix(1).lowercased() + note.dropFirst() + (place.map { " · \($0)" } ?? "")
            }
            return place.map { "Record lists \($0)" }
        }
        if let stock = snapshot.stock {
            // None on hand keeps its place: for an item still priced, its shelf spot is
            // where a missed one would be.
            return (stock > 0 ? "\(stock) here" : "0 on hand") + (place.map { " · \($0)" } ?? "")
        }
        return snapshot.stockNote ?? place
    }

    /// For VoiceOver, a record's line names whose record it is and that it is not live.
    private var spokenText: String? {
        guard isRecord, let text else { return nil }
        return "\(snapshot.sourceLabel) record, not a live count. " + text.replacing("Record ", with: "It ")
    }

    /// Whether the item is on hand at this store. A note such as "Pickup Nearby: 1 in stock at
    /// Precinct Line" is another store's shelf, so it does not count as stock here even though
    /// it contains the words "in stock".
    private var onHandHere: Bool? {
        if snapshot.stock == nil, let note = snapshot.stockNote, note.localizedCaseInsensitiveContains("nearby") {
            return nil
        }
        return snapshot.inStock
    }

    private var icon: String {
        // A record keeps the outlined box: the filled one is for stock a store page shows.
        if isRecord { return onHandHere == nil ? "questionmark.circle" : "shippingbox" }
        return switch onHandHere {
        case true?: "shippingbox.fill"
        case false?: "shippingbox"
        case nil: "questionmark.circle"
        }
    }

    private var color: Color {
        // Green is for stock the store's own page shows now, never for an older record.
        onHandHere == true && !isRecord ? .green : .secondary
    }
}

struct Thumbnail: View {
    var url: URL?
    var size: CGFloat = 52

    var body: some View {
        AsyncImage(url: url) { phase in
            switch phase {
            case .success(let image):
                image.resizable().scaledToFit()
            default:
                Image(systemName: "shippingbox")
                    .font(.title3)
                    .foregroundStyle(.tertiary)
            }
        }
        .frame(width: size, height: size)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 8))
        .clipShape(.rect(cornerRadius: 8))
        .accessibilityHidden(true)
    }
}

/// Retailer switch plus the store in play, shown at the top of the main screens.
struct StoreBanner: View {
    @Environment(AppModel.self) private var model

    var body: some View {
        @Bindable var model = model
        VStack(alignment: .leading, spacing: 10) {
            Picker("Retailer", selection: $model.activeRetailer) {
                ForEach(Retailer.allCases) { retailer in
                    Text(retailer.shortName).tag(retailer)
                }
            }
            .pickerStyle(.segmented)

            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Image(systemName: model.atStore?.retailer == model.activeRetailer ? "location.fill" : "mappin.and.ellipse")
                    // The app's accent, the same for both retailers. The name beside it says
                    // which retailer's store it is.
                    .foregroundStyle(.tint)
                VStack(alignment: .leading, spacing: 2) {
                    if let store = model.activeStore {
                        Text(store.title)
                            .font(.subheadline.weight(.semibold))
                        Text(subtitle(for: store))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    } else {
                        Text(model.location.isDenied ? "Location is off" : "Looking for your store…")
                            .font(.subheadline.weight(.semibold))
                        Text(model.location.isDenied
                             ? "Turn on location in Settings, or pick a store in the Stores tab."
                             : "Prices are checked for the store you're in.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                    if let status = model.storeStatus {
                        Text(status)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                Spacer(minLength: 0)
                if model.storeStatus != nil {
                    ProgressView()
                }
            }
        }
    }

    private func subtitle(for store: Store) -> String {
        if model.atStore?.id == store.id {
            return "You're here · \(store.street)"
        }
        var parts: [String] = []
        // The user chose this store while the phone is in another: say so, so a price for
        // somewhere else is never taken for this building's.
        if model.isOverridingAtStore, let here = model.atStore, here.retailer == store.retailer {
            parts.append("Your choice, not the store you're in")
        }
        if let distance = model.distance(to: store) {
            parts.append(DistanceText.miles(distance))
        }
        parts.append(store.street)
        if store.number == nil { parts.append("store number not matched yet") }
        return parts.joined(separator: " · ")
    }
}

/// Shown in a pane that has nothing selected.
struct PanePlaceholder: View {
    var title: String
    var message: String
    var symbol: String

    var body: some View {
        ContentUnavailableView {
            Label(title, systemImage: symbol)
        } description: {
            // The default is close to title size, which ran a three-line message off the page.
            Text(message)
                .font(.subheadline)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

// MARK: - Row titles

/// An item's title in a list row: two lines at ordinary text sizes, and the whole title at the
/// accessibility sizes, where two lines hold only a couple of words and cut the name short.
private struct RowTitleLines: ViewModifier {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    func body(content: Content) -> some View {
        content
            .lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
            .fixedSize(horizontal: false, vertical: true)
    }
}

extension View {
    func rowTitleLines() -> some View { modifier(RowTitleLines()) }
}

/// "Checking at your store now…", on the row of the item whose page is being read.
struct CheckingNowLabel: View {
    var body: some View {
        HStack(spacing: 6) {
            ProgressView()
                .controlSize(.mini)
            Text("Checking at your store now…")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.tint)
                .fixedSize(horizontal: false, vertical: true)
        }
        .accessibilityElement(children: .combine)
    }
}
