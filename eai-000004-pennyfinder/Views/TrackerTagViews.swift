import SwiftUI

/// The Tags segment: every shelf tag the camera has read, newest first.
struct TrackerTagList: View {
    @Environment(AppModel.self) private var model
    @Environment(\.layoutContext) private var layout
    /// Newest first.
    var tags: [TagReading]
    @Binding var selection: TrackerSelection?

    var body: some View {
        if tags.isEmpty {
            emptyState
        } else {
            Section {
                ForEach(tags) { reading in
                    let tracked = model.isTracking(reading)
                    Button {
                        selection = .tag(reading)
                    } label: {
                        TrackerTagRow(reading: reading, tracked: tracked)
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(isSelected(reading) ? Color.accentColor.opacity(0.12) : nil)
                    .swipeActions(edge: .trailing) {
                        Button("Delete", systemImage: "trash", role: .destructive) { delete(reading) }
                    }
                    .swipeActions(edge: .leading) {
                        if !tracked, reading.isUsable {
                            Button("Track item", systemImage: "plus.circle") { model.track(reading) }
                                .tint(.accentColor)
                        }
                    }
                }
            } header: {
                Text("\(tags.count) tag\(tags.count == 1 ? "" : "s") scanned")
            } footer: {
                Text("A clearance tag is one with a date and a WAS price, whatever color the paper is. Swipe left on a tag to delete it.")
            }
        }
    }

    private func delete(_ reading: TagReading) {
        if case let .tag(selected) = selection, selected.id == reading.id { selection = nil }
        model.tracker.removeTags([reading.id])
    }

    private func isSelected(_ reading: TagReading) -> Bool {
        guard layout.twoPane, case let .tag(selected) = selection else { return false }
        return selected.id == reading.id
    }

    @ViewBuilder
    private var emptyState: some View {
        Section {
            TrackerEmptyHeader(
                title: "No tags scanned yet",
                message: "Every shelf tag you photograph is kept here with its date, its WAS price and the color of its paper.",
                symbol: "tag"
            )
        }
        .listRowBackground(Color.clear)

        Section("How to scan a tag") {
            TrackerHintRow(
                title: "Open the Scan tab",
                detail: "Switch to Clearance tag and photograph the whole shelf tag.",
                symbol: "camera.viewfinder"
            )
            TrackerHintRow(
                title: "Read the date first",
                detail: "The date on a clearance tag is when its markdowns began. PennyCentral's guide puts Home Depot's late markdowns 7 to 13 weeks after it.",
                symbol: "calendar"
            )
        }
    }
}

/// One scanned tag: paper color, kind, what was printed on it, and when it was read.
///
/// The wording is `TagRules.assess`'s, the same as the tag result's: a tag laid out like a
/// penny tag is "Looks like a penny tag" with no price, and a printed bottom price is
/// "Tag prints 1¢", never an amount in price style.
struct TrackerTagRow: View {
    @Environment(\.dynamicTypeSize) private var typeSize
    var reading: TagReading
    var tracked: Bool
    var now: Date = .now

    private var assessment: TagAssessment { TagRules.assess(reading, now: now) }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            TrackerPaperSwatch(reading: reading)
            VStack(alignment: .leading, spacing: 4) {
                if tracked {
                    ViewThatFits(in: .horizontal) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            kindText.fixedSize()
                            Spacer(minLength: 4)
                            trackedBadge
                        }
                        VStack(alignment: .leading, spacing: 2) {
                            kindText
                            trackedBadge
                        }
                    }
                } else {
                    kindText
                }
                Text(reading.title ?? "Name not read")
                    .font(.subheadline.weight(.medium))
                    .foregroundStyle(reading.title == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.primary))
                    .lineLimit(typeSize.isAccessibilitySize ? 4 : 2)
                priceLine
                if let caution = Self.caution(assessment) {
                    Text(caution)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let dateLine {
                    Text(dateLine)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else if reading.hasClearanceMarks {
                    Text("Date not read")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let number = ItemNumberChip.number(sku: reading.sku, upc: reading.upc, pageID: nil) {
                    // The same chip the Tracking and Scans rows carry, so the number to hold
                    // against the shelf reads the same in all three lists.
                    ItemNumberChip(kind: number.kind, retailer: reading.retailer, digits: number.digits)
                }
                Text(Self.sourceLine(reading))
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
    }

    private var kindText: some View {
        let assessment = assessment
        return Text("\(Text(assessment.name).fontWeight(.bold).foregroundStyle(Self.kindStyle(assessment.kind))) · \(paperName)")
            .font(.caption)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private var trackedBadge: some View {
        HStack(spacing: 3) {
            Image(systemName: "checkmark.circle.fill")
                .accessibilityHidden(true)
            Text("Tracking")
        }
        .font(.caption2.weight(.semibold))
        .foregroundStyle(.tint)
        .fixedSize()
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("You are tracking this item")
    }

    private var paperName: String {
        switch reading.color {
        case .unknown: "color not read"
        case .other: "other color"
        default: "\(reading.color.displayName.lowercased()) paper"
        }
    }

    /// By the assessment's kind, so a tag that only looks like a penny tag is drawn as the
    /// clearance tag its marks make it.
    private static func kindStyle(_ kind: TagKind) -> AnyShapeStyle {
        switch kind {
        case .penny: AnyShapeStyle(PennyVerdict.Level.penny.color)
        case .clearance: AnyShapeStyle(.orange)
        case .promo, .regular, .unknown: AnyShapeStyle(.secondary)
        }
    }

    /// What a bottom-price tag does and does not show, in one line under the price.
    static func caution(_ assessment: TagAssessment) -> String? {
        if assessment.looksLikePenny {
            return "The tag is laid out like a penny tag, but no price was read from it. Only the register confirms a price."
        }
        if case .printsBottom = assessment.price {
            return "That is what the tag prints. Only the register confirms it."
        }
        return nil
    }

    /// The row's price words: "Tag $16.00", "Tag prints 1¢" or "Price not read".
    static func priceText(_ assessment: TagAssessment) -> String {
        switch assessment.price {
        case .read: "Tag \(assessment.price.text)"
        case .printsBottom: assessment.price.text
        case .notRead: "Price not read"
        }
    }

    private var priceLine: some View {
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .firstTextBaseline, spacing: 6) { priceParts }
            VStack(alignment: .leading, spacing: 2) { priceParts }
        }
    }

    @ViewBuilder
    private var priceParts: some View {
        let assessment = assessment
        switch assessment.price {
        case .read:
            // Marked as the tag's print: a tag price is not what the register will charge.
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text("Tag")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                Text(assessment.price.text)
                    .font(.headline)
                    .monospacedDigit()
            }
            .fixedSize()
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("Tag price \(assessment.price.text)")
        case .printsBottom:
            // Words, not an amount in price style: only a store page or a register result
            // shows 1¢ (2¢ at Lowe's) as a price.
            Text(assessment.price.text)
                .font(.subheadline.weight(.medium))
                .fixedSize()
        case .notRead:
            // Also a price worked out from the layout: that is not evidence of a price.
            Text(Self.priceText(assessment))
                .font(.subheadline.weight(assessment.looksLikePenny ? .medium : .regular))
                .foregroundStyle(.secondary)
                .fixedSize()
        }
        if let was = reading.wasCents {
            Text("WAS \(Money.string(was))")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize()
        } else if reading.hasWasMarker {
            Text("WAS not read")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize()
        }
        if let percent = assessment.percentOff {
            Text("\(percent)% off")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
                .fixedSize()
        }
    }

    /// "Dated Oct 10 · 64 days ago · 9 weeks on clearance". Full weeks since the tag date,
    /// never "week 10"; a tag with no clearance marks gets its date and days only.
    private var dateLine: String? {
        Self.dateLine(reading, assessment: assessment, now: now)
    }

    static func dateLine(_ reading: TagReading, assessment: TagAssessment, now: Date) -> String? {
        guard let date = reading.tagDate else { return nil }
        var parts = ["Dated \(TrackerText.day(date, now: now))"]
        if let age = assessment.age { parts += age.components(separatedBy: " · ") }
        // Non-breaking spaces inside each part, so a long line wraps between parts.
        return parts.map { $0.replacing(" ", with: "\u{00A0}") }.joined(separator: " · ")
    }

    /// "Home Depot · scanned 2 hours ago", and that no number was read when none was.
    static func sourceLine(_ reading: TagReading) -> String {
        var parts = [reading.retailer.shortName]
        if reading.sku?.nilIfBlank == nil, reading.upc?.nilIfBlank == nil { parts.append("number not read") }
        parts.append("scanned\u{00A0}\(reading.capturedAt.agoText.replacing(" ", with: "\u{00A0}"))")
        return parts.joined(separator: " · ")
    }
}

/// A patch of the tag's paper color, as the camera saw it.
struct TrackerPaperSwatch: View {
    var reading: TagReading

    private var paper: Color? {
        guard let rgb = reading.paperRGB, rgb.count >= 3 else { return nil }
        return Color(red: rgb[0], green: rgb[1], blue: rgb[2])
    }

    var body: some View {
        RoundedRectangle(cornerRadius: 6)
            .fill(paper.map { AnyShapeStyle($0) } ?? AnyShapeStyle(.quaternary))
            .overlay {
                RoundedRectangle(cornerRadius: 6)
                    .strokeBorder(.secondary.opacity(0.45), lineWidth: 1)
            }
            .overlay {
                if paper == nil {
                    Image(systemName: "questionmark")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)
                }
            }
            .frame(width: 52, height: 38)
            // The row names the paper color in words beside it.
            .accessibilityHidden(true)
    }
}

/// A tag-log entry opened on its own screen: the full tag result.
struct TrackerTagDetail: View {
    var reading: TagReading

    var body: some View {
        // The tag result scrolls and titles itself. It is shown once, as it is: wrapping it
        // (to measure it, say) would build a second copy with its own state and sheets.
        TagResultView(reading: reading)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
            .navigationTitle("Shelf tag")
            .navigationBarTitleDisplayMode(.inline)
    }
}
