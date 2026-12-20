import SwiftUI

/// Why a photo gave no tag result.
enum TagScanProblem: Equatable {
    /// The photo was read, and no shelf tag could be made out in it.
    case noTagFound
    /// The picked file could not be opened as a picture.
    case unreadablePhoto
    /// The camera failed to take the still.
    case camera(String)

    var title: String {
        switch self {
        case .noTagFound: "No tag found in that photo"
        case .unreadablePhoto: "That photo could not be opened"
        case .camera: "The camera could not take the photo"
        }
    }

    var message: String? {
        switch self {
        // Said here too: a tag from another store is the likeliest reason for this message.
        case .noTagFound: "No price, item number or tag barcode could be made out. \(TagRules.readerScope)"
        case .unreadablePhoto: "Choose another photo, or take one with the camera."
        case .camera(let reason): reason
        }
    }

    /// What to try next.
    var tips: [String] {
        switch self {
        case .noTagFound:
            [
                "Move closer, so one tag fills the frame.",
                "Tilt the phone a little to lose the glare, or turn on the light.",
                "Hold the phone flat to the tag, not at an angle.",
            ]
        case .unreadablePhoto, .camera:
            []
        }
    }
}

struct TagProblemView: View {
    var problem: TagScanProblem
    /// Leading-aligned and small, for the strip under the camera.
    var compact: Bool

    var body: some View {
        VStack(alignment: compact ? .leading : .center, spacing: compact ? 6 : 12) {
            if !compact {
                Image(systemName: "tag.slash")
                    .font(.largeTitle)
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
            }
            Label {
                Text(problem.title)
            } icon: {
                if compact {
                    Image(systemName: "exclamationmark.circle.fill")
                        .foregroundStyle(.orange)
                }
            }
            .font(compact ? .subheadline.weight(.semibold) : .title3.weight(.bold))
            .multilineTextAlignment(compact ? .leading : .center)
            .fixedSize(horizontal: false, vertical: true)
            if let message = problem.message {
                Text(message)
                    .font(compact ? .footnote : .subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(compact ? .leading : .center)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !problem.tips.isEmpty {
                VStack(alignment: .leading, spacing: compact ? 3 : 8) {
                    ForEach(problem.tips, id: \.self) { tip in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Image(systemName: "circle.fill")
                                .font(.system(size: 5))
                                .foregroundStyle(.secondary)
                                .accessibilityHidden(true)
                            Text(tip)
                                .font(compact ? .footnote : .subheadline)
                                .foregroundStyle(compact ? .secondary : .primary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: compact ? .leading : .center)
        .padding(compact ? 0 : 8)
    }
}

/// A dashed outline in a shelf tag's proportions, to frame the tag in.
struct TagFrameGuide: View {
    var body: some View {
        RoundedRectangle(cornerRadius: 10)
            .strokeBorder(.white.opacity(0.9), style: StrokeStyle(lineWidth: 2, dash: [12, 7]))
            .aspectRatio(1.46, contentMode: .fit)
            .shadow(color: .black.opacity(0.4), radius: 2)
            .allowsHitTesting(false)
            .accessibilityHidden(true)
    }
}

/// When one photo holds several tags: one chip per tag.
struct TagCandidateBar: View {
    var candidates: [TagReading]
    var selected: UUID
    var select: (TagReading) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(candidates.count) tags in this photo. Pick the one you mean.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .padding(.horizontal)
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    let names = Self.names(candidates)
                    ForEach(Array(candidates.enumerated()), id: \.element.id) { index, candidate in
                        chip(candidate, name: names[index], number: index + 1)
                    }
                }
                .padding(.horizontal)
            }
            .scrollIndicators(.hidden)
        }
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.bar)
    }

    private func chip(_ candidate: TagReading, name: String, number: Int) -> some View {
        let isSelected = candidate.id == selected
        return Button {
            select(candidate)
        } label: {
            HStack(spacing: 6) {
                Circle()
                    .fill(TagPaper.color(candidate.paperRGB) ?? Color(.systemGray4))
                    .overlay { Circle().strokeBorder(.primary.opacity(0.3), lineWidth: 1) }
                    .frame(width: 14, height: 14)
                    .accessibilityHidden(true)
                Text(name)
                    .lineLimit(1)
            }
            .font(.subheadline.weight(isSelected ? .semibold : .regular))
            .padding(.horizontal, 12)
            .frame(minHeight: 44)
            .foregroundStyle(isSelected ? AnyShapeStyle(.tint) : AnyShapeStyle(.primary))
            .background(
                isSelected ? AnyShapeStyle(.tint.opacity(0.16)) : AnyShapeStyle(.quaternary.opacity(0.6)),
                in: .capsule
            )
            .overlay {
                if isSelected {
                    Capsule().strokeBorder(.tint.opacity(0.6), lineWidth: 1)
                }
            }
            .contentShape(.capsule)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Tag \(number): \(name), \(candidate.color.displayName)")
        .accessibilityAddTraits(isSelected ? .isSelected : [])
    }

    /// One name per tag, in order. Tags that would share a name (one item's tags at several
    /// prices, hung together) also carry their price, or failing that their place in the row.
    /// A price that was not read (or only worked out from the tag's layout) is not a price
    /// here either, and a bottom price is given in cents.
    static func names(_ candidates: [TagReading], now: Date = .now) -> [String] {
        let plain = candidates.enumerated().map { name($1, number: $0 + 1) }
        return candidates.enumerated().map { index, candidate in
            guard plain.count(where: { $0 == plain[index] }) > 1 else { return plain[index] }
            let detail: String = switch TagRules.assess(candidate, now: now).price {
            case .read(let cents): PennyAnalyzer.amountText(cents)
            case .printsBottom(let cents): "prints \(cents)¢"
            case .notRead: "tag \(index + 1)"
            }
            return "\(plain[index]) · \(detail)"
        }
    }

    /// The SKU as printed when it was read; else the start of the item name.
    static func name(_ candidate: TagReading, number: Int) -> String {
        if let sku = candidate.sku { return TagPaper.printedSKU(sku, retailer: candidate.retailer) }
        if let title = candidate.title {
            let words = title.split(separator: " ").prefix(3).joined(separator: " ")
            return words.capitalized
        }
        return "Tag \(number)"
    }
}

/// Small helpers for showing what a tag reading holds.
enum TagPaper {
    /// The sampled paper color, when there is one.
    static func color(_ rgb: [Double]?) -> Color? {
        guard let rgb, rgb.count >= 3 else { return nil }
        return Color(.sRGB, red: rgb[0], green: rgb[1], blue: rgb[2])
    }

    /// Whether dark ink reads on this paper (true) or light ink is needed.
    static func isLight(_ rgb: [Double]?) -> Bool {
        guard let rgb, rgb.count >= 3 else { return false }
        return 0.2126 * rgb[0] + 0.7152 * rgb[1] + 0.0722 * rgb[2] > 0.5
    }

    /// A store number the way the tag prints it. Home Depot: 1006-605-421, or 514-261 for six
    /// digits. Lowe's prints its item numbers plain.
    static func printedSKU(_ digits: String, retailer: Retailer = .homeDepot) -> String {
        guard retailer == .homeDepot else { return digits }
        let short = TagRules.shortSKU(digits)
        guard short.allSatisfy(\.isNumber) else { return digits }
        switch short.count {
        case 10: return "\(short.prefix(4))-\(short.dropFirst(4).prefix(3))-\(short.suffix(3))"
        case 6: return "\(short.prefix(3))-\(short.suffix(3))"
        default: return short
        }
    }

    /// "Yellow paper", "Color not read", with a note when the sample sat between two colors.
    static func colorText(_ reading: TagReading) -> String {
        switch reading.color {
        case .unknown, .other:
            return reading.color.displayName
        default:
            let name = "\(reading.color.displayName) paper"
            return reading.colorConfidence < 0.5 ? "\(name) · color uncertain" : name
        }
    }
}

/// The detected paper color, drawn as a small shelf tag.
struct TagSwatch: View {
    var rgb: [Double]?

    var body: some View {
        let paper = TagPaper.color(rgb)
        let ink: Color = TagPaper.isLight(rgb) ? .black : .white
        RoundedRectangle(cornerRadius: 5)
            .fill(paper ?? Color(.systemGray4))
            .overlay(alignment: .top) {
                Rectangle()
                    .fill(.black)
                    .frame(height: 11)
            }
            .overlay(alignment: .bottomTrailing) {
                if paper != nil {
                    HStack(spacing: 1.5) {
                        ForEach(0..<9, id: \.self) { index in
                            Rectangle()
                                .fill(ink.opacity(0.75))
                                .frame(width: index.isMultiple(of: 3) ? 2.5 : 1.2, height: 9)
                        }
                    }
                    .padding(5)
                } else {
                    Image(systemName: "questionmark")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(.secondary)
                        .padding(6)
                }
            }
            .clipShape(.rect(cornerRadius: 5))
            .overlay {
                RoundedRectangle(cornerRadius: 5).strokeBorder(.primary.opacity(0.25), lineWidth: 1)
            }
            .frame(width: 60, height: 42)
            .accessibilityHidden(true)
    }
}

extension TagKind {
    var scanSymbol: String {
        switch self {
        case .penny: "centsign.circle.fill"
        case .clearance: "tag.fill"
        case .promo, .regular: "tag"
        case .unknown: "questionmark.circle"
        }
    }

    /// Nil for the kinds that are not clearance: those are drawn plain.
    var scanBadgeColor: Color? {
        switch self {
        case .penny: PennyVerdict.Level.penny.color
        case .clearance: PennyVerdict.Level.clearance.color
        case .promo, .regular, .unknown: nil
        }
    }
}

/// The tag's kind as a capsule, in the style of `VerdictBadge`.
struct TagKindBadge: View {
    var kind: TagKind
    /// The retailer whose tag it is: Lowe's bottom-price tag is not called a penny tag.
    var retailer: Retailer = .homeDepot

    private var name: String { TagRules.kindName(kind, for: retailer) }

    var body: some View {
        Label(name.uppercased(), systemImage: kind.scanSymbol)
            .font(.caption.weight(.bold))
            .labelStyle(.titleAndIcon)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .foregroundStyle(kind.scanBadgeColor == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.white))
            .background(
                kind.scanBadgeColor.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.quaternary),
                in: .capsule
            )
            .accessibilityLabel(name)
    }
}
