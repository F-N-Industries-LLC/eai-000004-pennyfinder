import SwiftUI

/// The price part of the item page, worded by what kind of evidence it is.
///
/// The large numeral is a price a source showed, under a heading that says which: the store's
/// page, Home Depot's online price (not passed off as its in-store clearance price), or a
/// PennyCentral record with its age. A shopper's report is shown as a report and PennyCentral's
/// flag as their estimate.
///
/// The bottom price (1¢, or 2¢ at Lowe's) is written in cents, never "$0.01", and is shown as
/// a price only when the store's page showed it. A record of it is said in words, "Recorded
/// 1¢", with the record's age: it is a lead, not a price.
struct DetailPriceBlock: View {
    var snapshot: ProductSnapshot?
    var lead: PennyLead?
    var retailer: Retailer
    /// Set when the site priced the item for a store other than the user's: that store's number.
    var otherStoreNumber: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let snapshot {
                shown(snapshot)
                if snapshot.possiblePenny == true {
                    possiblePenny(snapshot)
                }
                if let lead {
                    report(lead, prominent: false)
                }
            } else if let lead {
                report(lead, prominent: true)
                notChecked
            } else {
                notChecked
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    // MARK: A price a page showed

    private func heading(_ snapshot: ProductSnapshot) -> String {
        // A price for another store is never headed as if it were this store's.
        let place = otherStoreNumber.map { " for store #\($0), not your store" } ?? ""
        if snapshot.isThirdPartyRecord {
            // A record of the bottom price gets no price heading: the line under says it.
            return (PennyAnalyzer.isBottomPrice(snapshot) ? "\(snapshot.sourceLabel) record" : "Recorded price") + place
        }
        if snapshot.clearancePriceHidden { return "Online price" + place }
        return otherStoreNumber == nil ? "Store page price" : "Page price" + place
    }

    @ViewBuilder
    private func shown(_ snapshot: ProductSnapshot) -> some View {
        let hidden = snapshot.clearancePriceHidden
        // Only a store page that showed the bottom price gets the penny colour: not a third
        // party's record of one, and not a price of nothing (a page that failed to show one).
        let isBottom = PennyAnalyzer.isBottomPrice(snapshot) && !snapshot.isThirdPartyRecord
        VStack(alignment: .leading, spacing: 4) {
            Text(heading(snapshot))
                .font(.caption.weight(.semibold))
                .foregroundStyle(otherStoreNumber == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.orange))
                .fixedSize(horizontal: false, vertical: true)
            if let price = snapshot.priceCents, snapshot.isThirdPartyRecord, PennyAnalyzer.isBottomPrice(snapshot) {
                // Someone else's earlier record of the bottom price: words, in no price style.
                Text("Recorded \(DetailText.smallAmount(price))")
                    .font(.title2.weight(.bold))
                if let was = snapshot.wasCents, was > price {
                    Text("WAS price in the record: \(Money.string(was))")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } else if let price = snapshot.priceCents, price > 0 {
                // A price of zero or less is a page that failed to show one: said in words below.
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(DetailText.smallAmount(price))
                        .font(.system(size: 44, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                        .foregroundStyle(isBottom ? PennyVerdict.Level.penny.color : .primary)
                    if !hidden, let was = snapshot.wasCents, was > price {
                        Text(Money.string(was))
                            .font(.title3)
                            .strikethrough()
                            .foregroundStyle(.secondary)
                            .accessibilityLabel("Was \(Money.string(was))")
                    }
                }
                .accessibilityElement(children: .combine)
            } else {
                Text(snapshot.isThirdPartyRecord ? "No price in the record" : "No price on the page")
                    .font(.title3.weight(.semibold))
            }

            // A bottom price is not worded as a percentage off.
            if !hidden, (snapshot.priceCents ?? 0) > 0, !PennyAnalyzer.isBottomPrice(snapshot), let percent = snapshot.percentOff, let savings = snapshot.savingsCents {
                Text("\(percent)% off the WAS price · save \(Money.string(savings))")
                    .font(.subheadline.weight(.semibold))
            }

            Label(DetailText.sourceLine(snapshot), systemImage: snapshot.isThirdPartyRecord ? "doc.text" : "clock")
                .font(.caption)
                .foregroundStyle(.secondary)

            if hidden {
                Label {
                    Text(hiddenText(snapshot))
                } icon: {
                    Image(systemName: "eye.slash")
                }
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            } else if snapshot.isThirdPartyRecord {
                Text("A record from earlier, not a live price\(PennyAnalyzer.isBottomPrice(snapshot) ? " and not a register scan" : ""). Check at your store to see what the store page shows now.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private func hiddenText(_ snapshot: ProductSnapshot) -> String {
        var text = "\(snapshot.retailer.shortName) lists this as in-store clearance but shows only the online price. The in-store clearance price is not shown online; it is on the shelf tag in the store."
        if let price = snapshot.priceCents, let was = snapshot.wasCents, was > price {
            text += " Regular price \(Money.string(was))."
        }
        return text
    }

    // MARK: PennyCentral's flag

    private func possiblePenny(_ snapshot: ProductSnapshot) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text("Possible penny")
                    .font(.subheadline.weight(.semibold))
                Text("PennyCentral's estimate from the item's markdown history. Not a report from a register, and not a price.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } icon: {
            Image(systemName: PennyVerdict.Level.possiblePenny.symbol)
                .foregroundStyle(PennyVerdict.Level.possiblePenny.color)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: A shopper's report

    @ViewBuilder
    private func report(_ lead: PennyLead, prominent: Bool) -> some View {
        let amount = DetailText.smallAmount(lead.pennyCents ?? PennyAnalyzer.pennyRangeCents(for: lead.retailer))
        if prominent {
            VStack(alignment: .leading, spacing: 4) {
                Text("Shopper report")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                Label {
                    Text("Reported at \(amount)")
                        .font(.title2.weight(.bold))
                } icon: {
                    Image(systemName: PennyVerdict.Level.pennyLead.symbol)
                        .foregroundStyle(PennyVerdict.Level.pennyLead.color)
                }
                if let regular = lead.originalCents {
                    Text("Regular price \(Money.string(regular))")
                        .font(.subheadline.weight(.semibold))
                }
                Text(DetailText.reportLine(lead) + " Reports from other shoppers, not a reading at your store.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
        } else {
            Label {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Reported at \(amount)")
                        .font(.subheadline.weight(.semibold))
                    Text(DetailText.reportLine(lead) + " Reports from other shoppers, not a reading at your store.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            } icon: {
                Image(systemName: PennyVerdict.Level.pennyLead.symbol)
                    .foregroundStyle(PennyVerdict.Level.pennyLead.color)
            }
            .accessibilityElement(children: .combine)
        }
    }

    private var notChecked: some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text("Not checked at your store yet")
                    .font(.subheadline.weight(.semibold))
                Text("Use Check at my store to read the \(retailer.shortName) page for your store. Only scanning the package UPC at a register proves a \(DetailText.bottomPrice(for: retailer)) price.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        } icon: {
            Image(systemName: "building.2")
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }
}
