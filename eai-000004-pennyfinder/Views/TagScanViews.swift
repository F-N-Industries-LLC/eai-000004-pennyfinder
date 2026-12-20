import SwiftUI

/// Everything read off one shelf tag: paper color, what kind of tag it is, the date, the WAS
/// price and what they add up to.
///
/// The wording comes from `TagRules.assess`, which claims only what was read: a tag that is
/// laid out like a penny tag is headed "Looks like a penny tag" with its price "Not read", a
/// tag that prints the bottom price says "Tag prints 1¢", and neither is drawn as a price.
///
/// Show it inside a `NavigationStack`: the item lookup and the Learn page are pushed from it.
struct TagResultView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.bottomMarkerHeight) private var markerHeight
    var reading: TagReading
    /// Set where the view is the result of a scan, to offer "Scan another".
    var onScanAnother: (() -> Void)?
    /// Shown above the result and scrolled with it: the Scan tab's store line, mode buttons
    /// and "Scan another" in one pane, so the result is not left a short window under them.
    var top: AnyView?

    /// The reading after the user's corrections (same id as `reading`).
    @State private var edited: TagReading?
    @State private var editing: TagEditField?
    @State private var lookingUp = false
    @State private var lookupFailure: String?
    /// What the store's page showed when this view looked the item up.
    @State private var lookedUp: ProductSnapshot?
    @State private var shownItem: DetailItem?
    @State private var showsLines = false

    init(reading: TagReading, onScanAnother: (() -> Void)? = nil, top: AnyView? = nil) {
        self.reading = reading
        self.onScanAnother = onScanAnother
        self.top = top
    }

    private var current: TagReading {
        if let edited, edited.id == reading.id { return edited }
        return reading
    }

    var body: some View {
        let reading = current
        let assessment = TagRules.assess(reading, now: .now)
        let known = knownSnapshot(for: reading)
        let lead = knownLead(for: reading)
        ScrollViewReader { proxy in
            ScrollView {
                if let top { top }
                VStack(alignment: .leading, spacing: 18) {
                    header(reading, assessment)
                    readReport(reading, assessment).id("report")
                    numbers(reading, assessment).id("numbers")
                    actions(reading).id("actions")
                    knownBlock(reading, assessment, snapshot: known, lead: lead).id("known")
                    stageBlock(reading, assessment).id("stage")
                    details(reading).id("details")
                    evidence(assessment).id("evidence")
                    warnings(assessment).id("warnings")
                    signals(assessment).id("signals")
                    cameraLines(reading).id("read")
                    learnLink
                }
                .padding()
                .frame(maxWidth: 640, alignment: .leading)
                .frame(maxWidth: .infinity)
                // Room for the sample-data label, so the page's last line clears it.
                .padding(.bottom, markerHeight)
            }
            #if DEBUG
            .task { await runLaunchOptions(proxy) }
            #endif
        }
        // Set into the Scan tab's one pane it is that tab's page, under that tab's title.
        .navigationTitle(top == nil ? "Shelf tag" : "Scan")
        .navigationBarTitleDisplayMode(.inline)
        .navigationDestination(item: $shownItem) { item in
            ProductDetailView(item: item)
        }
        .sheet(item: $editing) { field in
            TagEditSheet(reading: current, focus: field) { updated in
                edited = updated
                // A correction, not a new scan: saved without becoming the Scan tab's reading
                // (this view is also shown from the Tracker).
                model.noteTag(updated, makeCurrent: false)
            }
        }
    }

    // MARK: Header

    private func header(_ reading: TagReading, _ assessment: TagAssessment) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            if let title = reading.title {
                // The black banner every shelf tag opens with, lettered in the paper's colour.
                Text(title)
                    .font(.subheadline.weight(.heavy))
                    .foregroundStyle(TagPaper.isLight(reading.paperRGB) ? TagPaper.color(reading.paperRGB) ?? .white : .white)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.black)
                    .accessibilityLabel("Item name on the tag: \(title.capitalized)")
            }
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 12) {
                    TagSwatch(rgb: reading.paperRGB)
                    VStack(alignment: .leading, spacing: 4) {
                        TagKindBadge(kind: assessment.kind, retailer: reading.retailer)
                        Text(assessment.headline)
                            .font(.title3.weight(.bold))
                            .fixedSize(horizontal: false, vertical: true)
                        // The tag is read by the rules of the retailer that was selected when
                        // it was scanned, which may not be the one selected now.
                        Text(Self.subtitle(reading, kind: assessment.kind))
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                }
                Label(Self.guideLine(reading, kind: assessment.kind),
                      systemImage: assessment.kind == .unknown ? "info.circle" : "checkmark.seal.fill")
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
                if reading.retailer == .lowes, assessment.kind != .unknown {
                    // Said on every Lowe's result; an unplaced tag says it in its own block.
                    Label(TagRules.lowesReadNote, systemImage: "info.circle")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(12)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5))
        .clipShape(.rect(cornerRadius: 12))
    }

    /// The guide's rule, said about this tag: the color is a clue, the date and WAS price decide.
    static func guideLine(_ reading: TagReading, kind: TagKind) -> String {
        var marks: [String] = []
        if reading.tagDate != nil { marks.append("a date") }
        if reading.wasCents != nil || reading.hasWasMarker { marks.append("a WAS price") }
        if reading.saysClearance { marks.append("the word CLEARANCE") }
        let carried = marks.count == 3
            ? "\(marks[0]), \(marks[1]) and \(marks[2])"
            : marks.joined(separator: " and ")
        switch kind {
        case .penny, .clearance:
            switch reading.color {
            case .yellow:
                return "Clearance because it carries \(carried). The yellow paper is only a clue."
            case .white:
                return "Clearance because it carries \(carried), even on white paper. Color is only a clue."
            default:
                return "Clearance because it carries \(carried). Paper color is only a clue."
            }
        case .promo:
            return "Yellow, but no date and no WAS price, so not clearance. Color is only a clue."
        case .regular:
            return "No date and no WAS price, so not clearance."
        case .unknown:
            let rule = "A clearance tag is known by its date and WAS price, not by its color."
            return reading.tagDate != nil ? "\(rule) Only the date was read here." : "\(rule) Neither was read here."
        }
    }

    // MARK: A tag the reader could not place

    /// For a tag whose kind could not be told: what was read, what was not, and what the
    /// reader is built for, so a short reading is not mistaken for a broken one.
    @ViewBuilder
    private func readReport(_ reading: TagReading, _ assessment: TagAssessment) -> some View {
        if assessment.kind == .unknown {
            VStack(alignment: .leading, spacing: 8) {
                sectionTitle("What was read")
                ForEach(Self.readReportLines(assessment), id: \.self) { line in
                    Text(line)
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(Self.readReportHelp(for: reading.retailer))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 12))
        }
    }

    /// The line under the headline. A tag the reader could not place may be another store's,
    /// so it is not called the chosen store's tag: it was only read as one.
    static func subtitle(_ reading: TagReading, kind: TagKind) -> String {
        let paper = TagPaper.colorText(reading)
        return kind == .unknown ? "Read as a \(reading.retailer.shortName) tag · \(paper)" : "\(reading.retailer.shortName) tag · \(paper)"
    }

    /// "Read: item name, price, SKU." and "Not read, or not on the tag: WAS price, date."
    static func readReportLines(_ assessment: TagAssessment) -> [String] {
        var lines: [String] = []
        lines.append(assessment.fieldsRead.isEmpty
            ? "Read: nothing the reader could use."
            : "Read: \(assessment.fieldsRead.joined(separator: ", ")).")
        if !assessment.fieldsNotRead.isEmpty {
            lines.append("Not read, or not on the tag: \(assessment.fieldsNotRead.joined(separator: ", ")).")
        }
        return lines
    }

    static func readReportHelp(for retailer: Retailer) -> String {
        let scope = retailer == .lowes ? TagRules.lowesReadNote : TagRules.readerScope
        return "\(scope) Type in what the tag shows with Edit, or retake the photo closer and straight on."
    }

    // MARK: Numbers

    private func numbers(_ reading: TagReading, _ assessment: TagAssessment) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                sectionTitle("Printed on the tag")
                Spacer(minLength: 8)
                Button {
                    editing = .price
                } label: {
                    Label("Edit", systemImage: "pencil")
                        .font(.subheadline.weight(.medium))
                        .frame(minHeight: 30)
                }
                .buttonStyle(.bordered)
                .accessibilityLabel("Edit what was read")
            }

            priceSlot(reading, assessment)

            if assessment.looksLikePenny, let caution = assessment.priceCaution {
                Label(caution, systemImage: "eye")
                    .font(.footnote)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(10)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.orange.opacity(0.12), in: .rect(cornerRadius: 10))
            }

            VStack(spacing: 0) {
                factRow("WAS price", value: reading.wasCents.map { Money.string($0) },
                        missing: reading.hasWasMarker ? "Amount not read" : "Not read", field: .was)
                Divider()
                factRow("Tag date", value: reading.tagDate.map { $0.formatted(date: .abbreviated, time: .omitted) },
                        detail: assessment.age, missing: "Not read", field: .date)
            }
            .padding(.horizontal, 12)
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 12))

            // Home Depot only: Lowe's publishes no pattern, so its tag gets its age and no more.
            if let window = assessment.windowNote {
                Label(window, systemImage: "calendar")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// The price slot. Only an ordinary price that was read is drawn as a price. A bottom
    /// price the tag prints is a sentence ("Tag prints 1¢"), and a price that was not read,
    /// or was only worked out from the tag's layout, is "Not read".
    @ViewBuilder
    private func priceSlot(_ reading: TagReading, _ assessment: TagAssessment) -> some View {
        switch assessment.price {
        case .read:
            VStack(alignment: .leading, spacing: 2) {
                slotLabel
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Text(assessment.price.text)
                        .font(.system(size: 44, weight: .bold, design: .rounded))
                        .monospacedDigit()
                        .minimumScaleFactor(0.6)
                        .lineLimit(1)
                    if let percent = assessment.percentOff {
                        Text("\(percent)% off")
                            .font(.headline)
                            .foregroundStyle(.secondary)
                    }
                }
                Text(Self.priceCaption(reading, assessment))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
        case .printsBottom:
            VStack(alignment: .leading, spacing: 4) {
                Text(assessment.price.text)
                    .font(.title2.weight(.bold))
                    .fixedSize(horizontal: false, vertical: true)
                Text(Self.priceCaption(reading, assessment))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .accessibilityElement(children: .combine)
        case .notRead:
            Button {
                editing = .price
            } label: {
                VStack(alignment: .leading, spacing: 2) {
                    slotLabel
                    Text(assessment.price.text)
                        .font(.title2.weight(.bold))
                        .foregroundStyle(Color.secondary)
                    Label("Enter the price printed on the tag", systemImage: "pencil")
                        .font(.subheadline)
                        .foregroundStyle(.tint)
                }
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("Tag price: not read")
            .accessibilityHint("Opens the editor so you can fill it in")
        }
    }

    private var slotLabel: some View {
        Text("Tag price")
            .font(.caption)
            .foregroundStyle(.secondary)
    }

    /// What stands under a price that was read off the tag.
    static func priceCaption(_ reading: TagReading, _ assessment: TagAssessment) -> String {
        // "Read now." reads as an instruction; a reading a moment old was read just now.
        let ago = reading.capturedAt.agoText
        let read = "Read \(ago == "now" ? "just now" : ago)."
        switch assessment.price {
        case .read: return "As printed. \(read) The register can ring up lower."
        case .printsBottom: return [assessment.priceCaution, read].compactMap { $0 }.joined(separator: " ")
        case .notRead: return read
        }
    }

    /// One printed fact. A fact that was not read says so and opens the editor when tapped.
    @ViewBuilder
    private func factRow(_ label: String, value: String?, detail: String? = nil, missing: String, field: TagEditField) -> some View {
        if let value {
            HStack(alignment: .firstTextBaseline) {
                Text(label)
                Spacer(minLength: 12)
                VStack(alignment: .trailing, spacing: 2) {
                    Text(value)
                        .monospacedDigit()
                        .fontWeight(.medium)
                    if let detail {
                        Text(detail)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
                .multilineTextAlignment(.trailing)
            }
            .font(.subheadline)
            .frame(minHeight: 44)
            .padding(.vertical, 2)
            .accessibilityElement(children: .combine)
        } else {
            Button {
                editing = field
            } label: {
                HStack(alignment: .firstTextBaseline) {
                    Text(label)
                        .foregroundStyle(Color.primary)
                    Spacer(minLength: 12)
                    Text(missing)
                        .foregroundStyle(Color.secondary)
                    Image(systemName: "pencil")
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                }
                .font(.subheadline)
                .frame(minHeight: 44)
                .padding(.vertical, 2)
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(label): \(missing.lowercased())")
            .accessibilityHint("Opens the editor so you can fill it in")
        }
    }

    // MARK: Actions

    private func actions(_ reading: TagReading) -> some View {
        let tracking = model.isTracking(reading)
        return VStack(alignment: .leading, spacing: 10) {
            Button {
                Task { await lookUp(reading) }
            } label: {
                HStack {
                    if lookingUp { ProgressView() }
                    Text("Look up at my store")
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .controlSize(.large)
            .tint(.appFill)
            .disabled(lookingUp || model.lookingUp != nil || !reading.isUsable)

            Text(lookupCaption(reading))
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let lookupFailure {
                Label(lookupFailure, systemImage: "exclamationmark.circle")
                    .font(.footnote)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            }

            Button {
                model.track(reading)
            } label: {
                Label(tracking ? "Tracking" : "Track this item", systemImage: tracking ? "checkmark.circle.fill" : "plus.circle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .controlSize(.large)
            .disabled(tracking || !reading.isUsable)
            .accessibilityHint(tracking ? "This item is already tracked" : "Saves the item and this tag to your tracked items")

            if let onScanAnother {
                Button(action: onScanAnother) {
                    Label("Scan another", systemImage: "camera.viewfinder")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
                .controlSize(.large)
            }
        }
    }

    private func lookupCaption(_ reading: TagReading) -> String {
        guard reading.isUsable else {
            return "No SKU or UPC was read, so there is nothing to look up or track yet. Edit the tag to add the SKU."
        }
        let store = model.selected[reading.retailer]?.title ?? "your \(reading.retailer.shortName)"
        return "Checks what \(store) shows for this item now. The store's system price can be lower than the printed tag."
    }

    private func lookUp(_ reading: TagReading) async {
        guard !lookingUp else { return }
        lookingUp = true
        lookupFailure = nil
        defer { lookingUp = false }
        guard let record = await model.lookup(reading) else {
            lookupFailure = "The lookup did not run. Try again in a moment."
            return
        }
        if let snapshot = record.snapshot {
            lookedUp = snapshot
            shownItem = DetailItem(lead: model.lead(matching: snapshot), snapshot: snapshot)
        } else {
            lookupFailure = record.failure ?? "No product matched \(record.code) at your store."
        }
    }

    // MARK: What the app already holds for this SKU

    private func matches(_ snapshot: ProductSnapshot, _ reading: TagReading) -> Bool {
        guard snapshot.retailer == reading.retailer else { return false }
        if let sku = reading.sku, let other = snapshot.sku, TagRules.shortSKU(sku) == TagRules.shortSKU(other) { return true }
        if let upc = reading.upc, upc == snapshot.upc { return true }
        return false
    }

    /// The freshest thing known about the tag's item at the user's store: the page this view
    /// just read, else the clearance list, else a tracked item's last check.
    private func knownSnapshot(for reading: TagReading) -> ProductSnapshot? {
        if let lookedUp, matches(lookedUp, reading) { return lookedUp }
        if let listed = model.clearanceItems(for: reading.retailer).first(where: { matches($0, reading) }) { return listed }
        return model.watchlist.lazy.compactMap(\.snapshot).first { matches($0, reading) }
    }

    private func knownLead(for reading: TagReading) -> PennyLead? {
        guard let sku = reading.sku else { return nil }
        return model.leads.first { $0.retailer == reading.retailer && TagRules.shortSKU($0.sku) == TagRules.shortSKU(sku) }
    }

    @ViewBuilder
    private func knownBlock(_ reading: TagReading, _ assessment: TagAssessment, snapshot: ProductSnapshot?, lead: PennyLead?) -> some View {
        // Only a price that was read off the tag is compared with the page's.
        let tagPrice = assessment.price.cents
        if snapshot != nil || lead != nil {
            VStack(alignment: .leading, spacing: 8) {
                sectionTitle("What is known about this item")
                Button {
                    shownItem = DetailItem(lead: lead, snapshot: snapshot)
                } label: {
                    HStack(alignment: .top, spacing: 10) {
                        VStack(alignment: .leading, spacing: 10) {
                            if let lead {
                                knownLine(Evidence.reportedPenny.label, symbol: PennyVerdict.Level.pennyLead.symbol,
                                          color: PennyVerdict.Level.pennyLead.color, text: Self.leadText(lead))
                            }
                            if let snapshot {
                                if snapshot.possiblePenny == true {
                                    knownLine(Evidence.possiblePenny.label, symbol: PennyVerdict.Level.possiblePenny.symbol,
                                              color: PennyVerdict.Level.possiblePenny.color,
                                              text: "\(ClearanceFinderService.sourceName) flags it as a possible penny. That is their estimate, not a register result.")
                                }
                                knownLine(snapshot.isThirdPartyRecord ? "\(snapshot.sourceLabel) record" : Evidence.storePage.label,
                                          symbol: snapshot.isThirdPartyRecord ? "doc.text" : "building.2.fill",
                                          color: reading.retailer.tint, text: Self.snapshotText(snapshot, tagPrice: tagPrice))
                            }
                        }
                        Spacer(minLength: 0)
                        Image(systemName: "chevron.right")
                            .font(.footnote.weight(.semibold))
                            .foregroundStyle(.tertiary)
                            .accessibilityHidden(true)
                    }
                    .padding(12)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 12))
                    .contentShape(.rect(cornerRadius: 12))
                }
                .buttonStyle(.plain)
                .accessibilityHint("Opens the item")
            }
        }
    }

    private func knownLine(_ title: String, symbol: String, color: Color, text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol)
                .foregroundStyle(color)
                .frame(width: 22)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.subheadline.weight(.semibold))
                Text(text)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                    .multilineTextAlignment(.leading)
            }
        }
    }

    static func leadText(_ lead: PennyLead) -> String {
        var text = "Shoppers reported it ringing up at \(PennyAnalyzer.amountText(lead.pennyCents ?? 1)) on \(lead.sourceName)'s Penny List"
        if let reports = lead.reports, reports > 0 { text += ", \(reports) report\(reports == 1 ? "" : "s")" }
        if let seen = lead.lastSeenDate { text += ", last seen \(seen.agoText)" }
        return text + ". Those are other stores, and a report is not proof."
    }

    static func snapshotText(_ snapshot: ProductSnapshot, tagPrice: Int?) -> String {
        if snapshot.isThirdPartyRecord {
            // "age not given" for a record with none: never dated by when it was read.
            let age = snapshot.recordAgeText()
            guard let price = snapshot.priceCents else {
                return "\(snapshot.sourceLabel) has a record for your store with no price, \(age)."
            }
            return "\(snapshot.sourceLabel) recorded \(PennyAnalyzer.amountText(price)) at your store, \(age). A record from earlier, not a live price."
        }
        if snapshot.clearancePriceHidden {
            let online = snapshot.priceCents.map { "; the online price is \(Money.string($0))" } ?? ""
            return "\(snapshot.sourceLabel) marks it as in-store clearance. In-store clearance price not shown online\(online). Read \(snapshot.dataDate.agoText)."
        }
        guard let price = snapshot.priceCents else {
            return "\(snapshot.sourceLabel) showed no price for your store. Read \(snapshot.dataDate.agoText)."
        }
        var text = "\(snapshot.sourceLabel) showed \(PennyAnalyzer.amountText(price)) for your store, read \(snapshot.dataDate.agoText)."
        if let tagPrice {
            if price < tagPrice {
                text += " That is lower than the tag."
            } else if price > tagPrice {
                text += " That is higher than the tag; the site often lags the shelf."
            } else {
                text += " The same as the tag."
            }
        }
        return text
    }

    // MARK: Stage

    @ViewBuilder
    private func stageBlock(_ reading: TagReading, _ assessment: TagAssessment) -> some View {
        // The stage table is the Home Depot guide's, so only a Home Depot tag is placed on it
        // (`stageNote` is nil for Lowe's, whose tag gets its age and nothing more).
        if let note = assessment.stageNote {
            VStack(alignment: .leading, spacing: 8) {
                sectionTitle("Markdown stage")
                Text(note)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                MarkdownStagesView(highlighted: assessment.stage.rawValue)
            }
        }
    }

    // MARK: Details

    private func details(_ reading: TagReading) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Item numbers on the tag")
            VStack(spacing: 0) {
                factRow(reading.retailer.skuLabel, value: reading.sku.map { TagPaper.printedSKU($0, retailer: reading.retailer) }, missing: "Not read", field: .sku)
                Divider()
                plainRow("UPC", value: reading.upc, note: "The package barcode. This is the one to scan.")
                Divider()
                plainRow("Model", value: reading.model)
                // Aisle and bay are printed on Home Depot's tags; the reader does not look
                // for them on a Lowe's tag, so their absence there is not a failed read.
                if reading.retailer == .homeDepot || reading.locationInStore != nil {
                    Divider()
                    plainRow("Aisle and bay", value: reading.locationInStore)
                }
            }
            .padding(.horizontal, 12)
            .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 12))
        }
    }

    private func plainRow(_ label: String, value: String?, note: String? = nil) -> some View {
        HStack(alignment: .firstTextBaseline) {
            Text(label)
            Spacer(minLength: 12)
            VStack(alignment: .trailing, spacing: 2) {
                if let value {
                    Text(value)
                        .monospacedDigit()
                        .fontWeight(.medium)
                        .textSelection(.enabled)
                } else {
                    Text("Not read")
                        .foregroundStyle(.secondary)
                }
                if let note, value != nil {
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .multilineTextAlignment(.trailing)
        }
        .font(.subheadline)
        .frame(minHeight: 44)
        .padding(.vertical, 2)
    }

    // MARK: Evidence

    @ViewBuilder
    private func evidence(_ assessment: TagAssessment) -> some View {
        if !assessment.points.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                sectionTitle("What the tag shows")
                ForEach(assessment.points, id: \.self) { point in
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Image(systemName: "circle.fill")
                            .font(.system(size: 5))
                            .foregroundStyle(.secondary)
                            .accessibilityHidden(true)
                        Text(point)
                            .font(.subheadline)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
    }

    private func warnings(_ assessment: TagAssessment) -> some View {
        var lines = assessment.warnings
        // The one rule that must always be on this page, whatever the assessment listed.
        if !lines.contains(where: { $0.localizedCaseInsensitiveContains("shelf tag") }) {
            lines.insert("Never scan the shelf tag's own barcode at self-checkout. Scan the UPC on the package.", at: 0)
        }
        return VStack(alignment: .leading, spacing: 8) {
            Label("Before you scan it", systemImage: "exclamationmark.triangle.fill")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.orange)
                .accessibilityAddTraits(.isHeader)
            ForEach(lines, id: \.self) { line in
                Text(line)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.orange.opacity(0.12), in: .rect(cornerRadius: 12))
    }

    /// Home Depot tags only: the checks come from the guide to its markdowns (see `TagRules.assess`).
    @ViewBuilder
    private func signals(_ assessment: TagAssessment) -> some View {
        if !assessment.signalChecks.isEmpty {
            signalsCard(assessment)
        }
    }

    private func signalsCard(_ assessment: TagAssessment) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            sectionTitle("Signals from this tag: \(assessment.signals) of \(assessment.signalChecks.count)")
            ForEach(assessment.signalChecks, id: \.title) { check in
                Label {
                    Text(check.title)
                        .foregroundStyle(check.met ? .primary : .secondary)
                } icon: {
                    Image(systemName: check.met ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(check.met ? AnyShapeStyle(.green) : AnyShapeStyle(.tertiary))
                }
                .font(.subheadline)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(check.title): \(check.met ? "yes" : "no")")
            }
            Text("Signals are stacked: one alone means little, and none is proof. Only a register scan of the package UPC shows today's price.")
                .font(.footnote)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 12))
    }

    // MARK: Raw text and the guide

    private func cameraLines(_ reading: TagReading) -> some View {
        DisclosureGroup(isExpanded: $showsLines) {
            VStack(alignment: .leading, spacing: 4) {
                if reading.lines.isEmpty {
                    Text("No text lines were kept for this tag.")
                        .foregroundStyle(.secondary)
                } else {
                    ForEach(Array(reading.lines.enumerated()), id: \.offset) { _, line in
                        Text(line)
                            .font(.footnote.monospaced())
                            .textSelection(.enabled)
                    }
                }
                if let barcode = reading.barcode {
                    Text("Tag barcode: \(barcode). This is the shelf tag's own code, not the UPC.")
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                }
                Text("Read \(reading.capturedAt.formatted(date: .abbreviated, time: .shortened)). Anything misread can be corrected with Edit.")
                    .foregroundStyle(.secondary)
                    .padding(.top, 4)
            }
            .font(.footnote)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.top, 8)
        } label: {
            Text("What the camera read")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .frame(minHeight: 44)
        }
        .tint(.primary)
    }

    @ViewBuilder
    private var learnLink: some View {
        if let topic = GuideContent.topic("tags") {
            NavigationLink {
                GuideTopicView(topic: topic)
            } label: {
                HStack(spacing: 10) {
                    Image(systemName: topic.symbol)
                        .foregroundStyle(.tint)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(topic.title)
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                        Text(topic.summary)
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.leading)
                    }
                    Spacer(minLength: 0)
                    Image(systemName: "chevron.right")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.tertiary)
                        .accessibilityHidden(true)
                }
                .padding(12)
                .frame(maxWidth: .infinity, minHeight: 44, alignment: .leading)
                .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 12))
                .contentShape(.rect(cornerRadius: 12))
            }
            .buttonStyle(.plain)
            .accessibilityHint("Opens the Learn page")
        }
    }

    private func sectionTitle(_ text: String) -> some View {
        Text(text)
            .font(.subheadline.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
    }

    // MARK: Launch options

    #if DEBUG
    /// The options are for the first result shown after launch only.
    private static var ranLaunchOptions = false

    private func runLaunchOptions(_ proxy: ScrollViewProxy) async {
        guard !Self.ranLaunchOptions else { return }
        guard ScanDebug.tagSection != nil || ScanDebug.tagEdit != nil || ScanDebug.opensLookup || ScanDebug.tagFix != nil else { return }
        // With `PF_TAG_SAMPLE` the result to act on is the sample, which replaces whatever
        // the sample data showed first: wait for it.
        try? await Task.sleep(for: .milliseconds(ScanDebug.sampleTagName == nil ? 400 : 1200))
        guard !Task.isCancelled, !Self.ranLaunchOptions else { return }
        Self.ranLaunchOptions = true
        // `PF_TAG_FIX=price:4.98,was:,date:2026-02-03,sku:1014876169` corrects the reading the
        // way the Edit sheet's Save does.
        if let fix = ScanDebug.tagFix {
            let updated = TagEditSheet.launchFix(fix, to: current)
            edited = updated
            model.noteTag(updated, makeCurrent: false)
        }
        // `PF_TAG_SECTION=<id>` opens the page at a section; "read" also opens the raw text.
        if let section = ScanDebug.tagSection {
            if section == "read" { showsLines = true }
            try? await Task.sleep(for: .milliseconds(100))
            proxy.scrollTo(section, anchor: .top)
        }
        // `PF_TAG_EDIT=1|price|was|date|sku` opens the Edit sheet.
        if let field = ScanDebug.tagEdit {
            editing = TagEditField(rawValue: field) ?? .price
        }
        // `PF_TAG_LOOKUP=1` shows the item as "Look up at my store" would. Sample data has no
        // store to ask, so there it opens what the sample lists hold for the SKU.
        if ScanDebug.opensLookup {
            if model.isDemo {
                if let snapshot = knownSnapshot(for: current) {
                    lookedUp = snapshot
                    shownItem = DetailItem(lead: model.lead(matching: snapshot), snapshot: snapshot)
                } else {
                    lookupFailure = "No product matched \(current.lookupCode ?? "this tag") at your store."
                }
            } else {
                await lookUp(current)
            }
        }
    }
    #endif
}
