import SwiftUI

/// The number a shopper holds against the shelf tag, on the front of a row.
///
/// The store SKU is what the tag prints, so it is set in heavier, evenly spaced digits and
/// grouped the way the tag groups it ("1001-234-567"). When no source gave a SKU the row shows
/// the next best number and says which it is: the UPC (on the package, not the tag) or the
/// web page's number (on neither).
struct ItemNumberChip: View {
    enum Kind: Hashable {
        case storeSKU, upc, pageNumber

        /// Whether the number is printed on the store's shelf tag.
        var isOnShelfTag: Bool { self == .storeSKU }
    }

    var kind: Kind
    var retailer: Retailer
    var digits: String

    /// The number to show for an item, from whatever is known about it. Nil when no source
    /// gave any number.
    static func number(sku: String?, upc: String?, pageID: String?) -> (kind: Kind, digits: String)? {
        if let sku = sku?.nilIfBlank { return (.storeSKU, sku) }
        if let upc = upc?.nilIfBlank { return (.upc, upc) }
        if let pageID = pageID?.nilIfBlank { return (.pageNumber, pageID) }
        return nil
    }

    private var label: String {
        switch kind {
        case .storeSKU: retailer == .homeDepot ? "SKU" : "Item #"
        case .upc: "UPC"
        case .pageNumber: retailer.itemIDLabel
        }
    }

    private var text: String {
        kind == .storeSKU ? TrackerText.sku(digits, retailer: retailer) : digits
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Text(label)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(.secondary)
            Text(text)
                .font(kind.isOnShelfTag ? .subheadline.weight(.semibold) : .caption)
                .monospacedDigit()
                .foregroundStyle(kind.isOnShelfTag ? .primary : .secondary)
        }
        .padding(.horizontal, kind.isOnShelfTag ? 7 : 0)
        .padding(.vertical, kind.isOnShelfTag ? 2 : 0)
        .background {
            if kind.isOnShelfTag { RoundedRectangle(cornerRadius: 6).fill(.quaternary.opacity(0.7)) }
        }
        // One line always: a number broken across two lines cannot be compared at a glance.
        .lineLimit(1)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    /// Digits are read one at a time, so "1001234567" is not read as a billion.
    private var spoken: String {
        let name = switch kind {
        case .storeSKU: retailer.skuLabel
        case .upc: "UPC"
        case .pageNumber: retailer.itemIDLabel
        }
        return "\(name) " + digits.map(String.init).joined(separator: " ")
    }
}

/// How strong an item's signals are, set against the other items on the list: four bars and a
/// few words. It ranks items to look at first. It is not a chance of anything.
struct SignalMeter: View {
    var strength: SignalStrength
    /// How many of the strength's parts to name after the tier. A row names two.
    var highlightLimit = 2

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: "cellularbars", variableValue: Double(strength.tier.bars) / 4)
                .imageScale(.small)
                .foregroundStyle(strength.tier >= .fair ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                .accessibilityHidden(true)
            Text(text)
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spoken)
    }

    private var highlights: [String] { Array(strength.highlights.prefix(highlightLimit)) }

    private var text: AttributedString {
        var tier = AttributedString(strength.tier.label)
        if strength.tier >= .fair {
            tier.font = .caption.weight(.semibold)
            tier.foregroundColor = .primary
        }
        guard !highlights.isEmpty else { return tier }
        return tier + AttributedString(" · " + highlights.joined(separator: " · "))
    }

    private var spoken: String {
        var text = "\(strength.tier.label), \(strength.tier.bars) of 4 bars"
        if !highlights.isEmpty { text += ": " + highlights.joined(separator: ", ") }
        return text
    }
}

extension SignalStrength {
    /// Whether a row is worth a meter line. An item with nothing going for it says so by
    /// having none, which keeps a long Clearance list quiet.
    var isWorthShowing: Bool { tier > .none }
}
