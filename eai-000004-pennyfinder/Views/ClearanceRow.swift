import SwiftUI

/// A row in the Clearance list: one marked-down item at the user's store.
///
/// The row keeps the kinds of evidence apart. The badge is the markdown stage, judged by depth
/// alone. A PennyCentral flag is a separate "Possible penny" line worded as their estimate, and
/// a shopper report is a separate "Reported penny" line that names PennyCentral and says when
/// it was last seen. When the row is a PennyCentral record and the store's own page has been
/// read for the item (as a reported penny), a line gives the page's price and when it was
/// read, so the older record is never the only price on show. The last line always says where
/// the reading came from and how old it is. When Home Depot shows only the online price for an
/// in-store clearance item, the row says so and shows no WAS price, percent off or stage.
/// Home Depot's In-Store Clearance listing also spans nearby stores: an item it does not mark
/// as clearance at this store is worded as that, not as clearance here. When a page reading
/// was matched to a PennyCentral record, a line says what is the record's and how old it is.
struct ClearanceRow: View {
    @Environment(AppModel.self) private var model
    var snapshot: ProductSnapshot
    /// The matching community report, when the caller already has it.
    var lead: PennyLead?

    var body: some View {
        let lead = lead ?? model.lead(matching: snapshot)
        let badge = Self.stageBadge(for: snapshot)
        HStack(alignment: .top, spacing: 12) {
            Thumbnail(url: snapshot.imageURL)
            VStack(alignment: .leading, spacing: 4) {
                Text(snapshot.title)
                    .font(.subheadline.weight(.medium))
                    .rowTitleLines()
                // The number to hold against the shelf tag. A listing card often gives none,
                // and then the row says which number it does have.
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
                if snapshot.clearanceElsewhere {
                    Text(snapshot.stock != nil
                         ? "On the clearance listing, but not marked as clearance at this store. Most likely clearance at a store nearby."
                         : "Listed as clearance at this store or one nearby. The site shows none on hand here.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if snapshot.possiblePenny == true {
                    ClearanceEvidenceTag(text: "Possible penny, \(ClearanceFinderService.sourceName) estimate", level: .possiblePenny)
                }
                if let lead {
                    ClearanceEvidenceTag(text: Self.reportText(lead), level: .pennyLead)
                }
                if let note = snapshot.cardNoteOnRecord {
                    // A record that Home Depot's listing shows for a nearby store, or without
                    // a clearance mark here: what the site says about this store.
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if snapshot.isThirdPartyRecord, let lead, let check = model.check(for: lead), !check.isThirdPartyRecord {
                    // The store's own page was read for this item. Its price stands beside
                    // the record's, each with its age.
                    Text(LeadRow.storeLine(check))
                        .font(.caption)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(snapshot.rowSourceLine)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let line = snapshot.matchedRecordRowLine() {
                    // What a matched third-party record adds, named as the record's.
                    Text(line)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                let strength = model.strength(of: snapshot, lead: lead)
                if strength.isWorthShowing { SignalMeter(strength: strength) }
            }
            .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
            Spacer(minLength: 0)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
    }

    /// "Reported penny · PennyCentral report · last seen 5 hours ago · 41 reports · 4 states".
    /// The list does not say which stores the reports came from, so the row claims nothing
    /// about where: only whose report it is, how old and how many.
    static func reportText(_ lead: PennyLead, now: Date = .now) -> String {
        "Reported penny · " + LeadRow.reportLine(lead, homeState: nil, now: now)
    }

    /// The stage badge: how deep the markdown is, in the guide's rough stages. Depth is all a
    /// page gives; price endings play no part.
    static func stageBadge(for snapshot: ProductSnapshot) -> (level: PennyVerdict.Level, title: String?) {
        if snapshot.clearanceElsewhere {
            // The listing spans nearby stores and does not mark this one: not clearance here.
            return (.regular, "CLEARANCE NEARBY")
        }
        if snapshot.clearancePriceHidden {
            // The price shown is the online one, so the depth of the store's cut is unknown.
            return (.clearance, "IN-STORE CLEARANCE")
        }
        if let price = snapshot.priceCents, price <= 0 {
            // A price of nothing (or less, from a damaged file) is a page that failed to show
            // one, not the bottom price.
            return (.clearance, "NO PRICE SHOWN")
        }
        if let price = snapshot.priceCents, PennyAnalyzer.isBottomPrice(price, for: snapshot.retailer) {
            // Only a store page counts as showing the bottom price; a record is a record.
            // At Lowe's the bottom price is never called a penny: "2¢ RECORD", "2¢ PRICE".
            let record = snapshot.retailer == .lowes ? "\(Money.centsText(price)) RECORD" : "PENNY RECORD"
            return snapshot.isThirdPartyRecord ? (.possiblePenny, record) : (.penny, snapshot.bottomPriceTitle)
        }
        switch snapshot.markdownStage {
        case .late, .penny: return (.finalMarkdown, nil)
        case .middle: return (.clearance, "MIDDLE MARKDOWN")
        case .early: return (.deal, "EARLY MARKDOWN")
        case .unknown: return (.clearance, "CLEARANCE")
        }
    }
}

/// A quiet line naming one kind of evidence. The symbol carries the color; the words carry
/// the meaning, so it reads the same without color.
struct ClearanceEvidenceTag: View {
    var text: String
    var level: PennyVerdict.Level
    /// One width for every symbol, so stacked tags line their words up.
    @ScaledMetric(relativeTo: .caption) private var symbolWidth = 16

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Image(systemName: level.symbol)
                .imageScale(.small)
                .foregroundStyle(level.color)
                .frame(width: symbolWidth)
                .accessibilityHidden(true)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption.weight(.medium))
    }
}
