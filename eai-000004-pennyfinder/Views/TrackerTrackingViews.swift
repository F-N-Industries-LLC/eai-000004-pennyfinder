import Charts
import SwiftUI

/// The Tracking segment: every item the user is tracking, at both retailers.
struct TrackerTrackingList: View {
    @Environment(AppModel.self) private var model
    @Environment(\.layoutContext) private var layout
    /// In the order to show them.
    var entries: [TrackerEntry]
    @Binding var sort: TrackerSort
    @Binding var selection: TrackerSelection?
    /// Asks to stop tracking an item (the screen confirms when there is history to lose).
    var stop: (TrackerEntry) -> Void

    var body: some View {
        if entries.isEmpty {
            emptyState
        } else {
            // The tracking check as it runs: which item is being read at the store now, and
            // what the ones before it showed.
            if model.activity.isRunning || model.activity.summary != nil {
                Section {
                    RefreshProgressCard(showsSteps: false)
                }
            }

            Section {
                VStack(alignment: .leading, spacing: 10) {
                    TrackerSummary(entries: entries)
                    Menu {
                        Picker("Sort", selection: $sort) {
                            ForEach(TrackerSort.allCases) { sort in
                                Text(sort.label).tag(sort)
                            }
                        }
                    } label: {
                        TrackerChip(title: sort.label, symbol: "arrow.up.arrow.down", active: sort != .recentlyChanged)
                    }
                    // A borderless menu paints its label in the tint colour whatever the label
                    // asks for; the chip is tinted only when a non-default order is chosen.
                    .tint(sort == .recentlyChanged ? Color.primary : nil)
                    .accessibilityLabel("Sort")
                    .accessibilityValue(sort.label)
                }
                // The menu takes its own taps instead of the whole row.
                .buttonStyle(.borderless)
            }

            Section {
                ForEach(entries) { entry in
                    Button {
                        selection = Self.selection(for: entry.watched, in: model)
                    } label: {
                        TrackerItemRow(entry: entry)
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(isSelected(entry) ? Color.accentColor.opacity(0.12) : nil)
                    .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                        Button("Stop tracking", systemImage: "minus.circle") { stop(entry) }
                            .tint(.red)
                    }
                }
            } footer: {
                Text("Tracked items are re-checked at your store a few at a time, each at most every few hours. Swipe left on one to stop tracking it.")
            }
        }
    }

    /// What a tracked item opens. With a page reading (or a reported penny that can stand in
    /// for one) it is the item's page, the same one the Deals screen opens. An item tracked
    /// from a shelf tag and never checked at the store has neither; it opens the Tracker's
    /// own page for it, so its note, reminder and register results can still be reached.
    static func selection(for watched: WatchedItem, in model: AppModel) -> TrackerSelection {
        let lead = watched.snapshot.flatMap { model.lead(matching: $0) }
            ?? model.leads.first { $0.retailer == watched.retailer && $0.sku == watched.code }
        guard watched.snapshot != nil || lead != nil else { return .unchecked(watchedID: watched.id) }
        return .item(DetailItem(lead: lead, snapshot: watched.snapshot), watchedID: watched.id)
    }

    private func isSelected(_ entry: TrackerEntry) -> Bool {
        guard layout.twoPane else { return false }
        switch selection {
        case let .item(_, watchedID): return watchedID == entry.id
        case let .unchecked(watchedID): return watchedID == entry.id
        default: return false
        }
    }

    @ViewBuilder
    private var emptyState: some View {
        Section {
            TrackerEmptyHeader(
                title: "Nothing tracked yet",
                message: "Track a clearance item and its price history, tag date and your notes are kept here. It is re-checked at your store from time to time.",
                symbol: "chart.line.downtrend.xyaxis"
            )
        }
        .listRowBackground(Color.clear)

        Section("Three ways to start") {
            TrackerHintRow(
                title: "From an item's page",
                detail: "Open any item you scanned or found in a list and choose to track it.",
                symbol: "plus.circle"
            )
            TrackerHintRow(
                title: "From a scanned tag",
                detail: "In the Scan tab, switch to Clearance tag and photograph the shelf tag. The date on the tag says how long the item has been on clearance.",
                symbol: "tag"
            )
            TrackerHintRow(
                title: "From the Clearance list",
                detail: "In the Deals tab, open Clearance and pick an item that is part-way through its markdowns.",
                symbol: "list.bullet.rectangle"
            )
        }
    }
}

/// "3 items tracked", then "2 dropped since you started tracking · 1 in its late-markdown window"
struct TrackerSummary: View {
    var entries: [TrackerEntry]
    var now: Date = .now

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("\(entries.count) item\(entries.count == 1 ? "" : "s") tracked")
                .font(.headline)
            if !details.isEmpty {
                Text(details.joined(separator: " · "))
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    private var details: [String] {
        var parts: [String] = []
        let dropped = entries.count { ($0.changeCents ?? 0) < 0 }
        if dropped > 0 {
            parts.append("\(dropped) dropped since you started tracking")
        } else {
            parts.append("no price drops yet")
        }
        let inWindow = entries.count { $0.inLateWindow(now: now) }
        if inWindow > 0 {
            parts.append("\(inWindow) in \(inWindow == 1 ? "its" : "their") late-markdown window")
        }
        // Only the item's own price moving is a price change; a new shelf tag reading, or a
        // record that disagrees with the page, has its "New:" line on the row and no more.
        let unseen = entries.count { $0.hasUnseenPriceChange }
        if unseen > 0 {
            parts.append("\(unseen) new price change\(unseen == 1 ? "" : "s")")
        }
        let due = entries.count { $0.log.remindAt.map { $0 <= now } ?? false }
        if due > 0 {
            parts.append("\(due) reminder\(due == 1 ? "" : "s") due")
        }
        return parts
    }
}

/// One tracked item: the latest price reading and what kind of reading it is, how the price
/// moved, and how long the item has been on clearance.
///
/// The big line is a price only when the store's page (or the user's register result) showed
/// it. A PennyCentral record, a shelf tag and Home Depot's online price are each named for
/// what they are, and a bottom price that only a record or a tag showed is said in words.
struct TrackerItemRow: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dynamicTypeSize) private var typeSize
    var entry: TrackerEntry
    /// Whether tapping the row opens something.
    var opens = true
    var now: Date = .now

    private var snapshot: ProductSnapshot? { entry.snapshot }

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            Thumbnail(url: snapshot?.imageURL ?? entry.watched.imageURL)
            VStack(alignment: .leading, spacing: 4) {
                Text(snapshot?.title ?? entry.watched.title)
                    .font(.subheadline.weight(.medium))
                    .lineLimit(typeSize.isAccessibilitySize ? 4 : 2)
                if let number = ItemNumberChip.number(
                    sku: model.storeSKU(snapshot: snapshot, trackedCode: entry.watched.code),
                    upc: snapshot?.upc, pageID: snapshot?.itemID ?? entry.watched.pageID
                ) {
                    ItemNumberChip(kind: number.kind, retailer: entry.watched.retailer, digits: number.digits)
                }
                priceLine
                ForEach(priceNotes, id: \.self) { note in
                    Text(note)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let text = entry.unseenText {
                    unseenLine(text)
                }
                if let snapshot {
                    if snapshot.isThirdPartyRecord {
                        // A record's count is the record's, with its age in the note above:
                        // never the green "N here" a live page reading gets.
                        if let stock = recordStockText(snapshot) {
                            Label(stock, systemImage: "doc.text")
                                .labelStyle(CompactLabelStyle())
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } else {
                        StockText(snapshot: snapshot)
                    }
                }
                if let window = entry.window {
                    let inside = entry.inLateWindow(now: now)
                    let text = window.rowText(retailer: entry.watched.retailer, now: now)
                    Label(text, systemImage: "calendar")
                        .labelStyle(CompactLabelStyle())
                        .font(.caption.weight(inside ? .semibold : .regular))
                        .foregroundStyle(inside ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel("Tag dated \(TrackerText.day(window.tagDate)). \(text)")
                }
                if let remindAt = entry.log.remindAt {
                    let due = remindAt <= now
                    Label(
                        due ? "Reminder was due \(TrackerText.day(remindAt))" : "Reminder set for \(TrackerText.day(remindAt))",
                        systemImage: due ? "bell.badge" : "bell"
                    )
                    .labelStyle(CompactLabelStyle())
                    .font(.caption.weight(due ? .semibold : .regular))
                    .foregroundStyle(due ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                }
                if model.activity.isChecking(tracked: entry.id) { CheckingNowLabel() }
                Text(metaLine)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(opens ? .isButton : [])
    }

    // MARK: Price

    @ViewBuilder
    private var priceLine: some View {
        let steps = entry.chartSteps
        ViewThatFits(in: .horizontal) {
            HStack(alignment: .center, spacing: 6) {
                VStack(alignment: .leading, spacing: 2) {
                    priceText.fixedSize()
                    changeText.fixedSize()
                }
                Spacer(minLength: 6)
                if steps.count >= 2 { TrackerSparkline(steps: steps, now: now) }
            }
            // The last resort, at the largest text sizes: stacked, and free to wrap, so a line
            // is never wider than the row.
            VStack(alignment: .leading, spacing: 4) {
                priceText.fixedSize(horizontal: false, vertical: true)
                changeText.fixedSize(horizontal: false, vertical: true)
                if steps.count >= 2 { TrackerSparkline(steps: steps, now: now) }
            }
        }
    }

    /// A price in the headline style, with a small word after it saying what kind of price
    /// it is whenever it is not the store page's own price for this store.
    private func figure(_ cents: Int, kind: String?) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 4) {
            Text(TrackerText.amount(cents))
                .font(.headline)
                .monospacedDigit()
            if let kind {
                Text(kind)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }

    /// A line that is not a price, in a plainer style than one.
    private func words(_ text: String) -> some View {
        Text(text)
            .font(.subheadline.weight(.semibold))
            .foregroundStyle(.secondary)
    }

    @ViewBuilder
    private var priceText: some View {
        switch entry.headline {
        case let .storePrice(cents):
            figure(cents, kind: nil)
        case let .onlinePrice(cents):
            figure(cents, kind: "online price")
        case let .record(cents, atBottom):
            if atBottom {
                // A record of the bottom price is a lead, never a price: said in words.
                words("Recorded \(TrackerText.amount(cents))")
            } else {
                figure(cents, kind: "recorded")
            }
        case let .reading(cents, source):
            switch source {
            case .tag: figure(cents, kind: "on the shelf tag")
            case .register: figure(cents, kind: "at the register")
            case .record: figure(cents, kind: "recorded")
            case .site: figure(cents, kind: "on the store page")
            }
        case .noPagePrice:
            words(snapshot?.isThirdPartyRecord == true ? "No price in the record" : "No price on the page")
        case .nothing:
            words("No price yet")
        }
    }

    @ViewBuilder
    private var changeText: some View {
        if let change = entry.changeCents {
            HStack(alignment: .firstTextBaseline, spacing: 2) {
                Image(systemName: change < 0 ? "arrow.down" : "arrow.up")
                    .accessibilityHidden(true)
                Text("\(TrackerText.amount(abs(change))) since you started tracking")
            }
            .font(.caption.weight(.semibold))
            .foregroundStyle(change < 0 ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(change < 0 ? "Down" : "Up") \(TrackerText.amount(abs(change))) since you started tracking")
        } else if showsNoChange {
            Text("no change since you started tracking")
                .font(.caption)
                .foregroundStyle(.secondary)
        }
    }

    /// "No change" is only said of a price that can be compared: not of a record's bottom
    /// price, which is never a price, and not when there is no figure at all.
    private var showsNoChange: Bool {
        switch entry.headline {
        case .storePrice, .onlinePrice, .reading, .record(_, atBottom: false): true
        case .record(_, atBottom: true), .noPagePrice, .nothing: false
        }
    }

    /// "Record lists 2 on hand · Aisle 54, Bay 001", from a third party's record.
    private func recordStockText(_ snapshot: ProductSnapshot) -> String? {
        var parts: [String] = []
        if let stock = snapshot.stock {
            parts.append(stock > 0 ? "Record lists \(stock) on hand" : "Record lists none on hand")
        } else if let note = snapshot.stockNote?.nilIfBlank {
            parts.append("Record says: \(note)")
        }
        if let place = snapshot.locationInStore { parts.append(place) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    /// What kind of price the big line is, whenever it is not simply the store page's price
    /// for this store read just now, and what a shelf tag or the register showed beside it.
    private var priceNotes: [String] {
        var notes: [String] = []
        if let snapshot {
            if snapshot.isThirdPartyRecord {
                // "age not given" for a record with none: never dated by when it was read.
                let age = snapshot.recordAgeText()
                notes.append("\(snapshot.sourceLabel) record, \(age). A record from earlier, not a live price.")
                if snapshot.possiblePenny == true {
                    notes.append("Possible penny: \(snapshot.sourceLabel)'s estimate, not a register scan.")
                }
            } else if snapshot.clearancePriceHidden {
                notes.append("The in-store clearance price is not shown online. It is on the shelf tag.")
            }
            // Skipped when the "new" line under these notes is about the same reading.
            if let reading = entry.storeReading, reading.id != entry.unseenChange?.step.id {
                notes.append(TrackerText.sentence(for: reading) + ".")
            }
        } else if let latest = entry.steps.last {
            // No page yet: the figure is whatever was read last, so say when that was.
            let when = latest.date.agoText
            switch latest.source {
            case .tag: notes.append("Shelf tag read \(when).")
            case .register: notes.append("Logged \(when).")
            case .record: notes.append("Record read \(when). A record from earlier, not a live price.")
            case .site: notes.append("Store page read \(when).")
            }
        }
        if let tag = entry.pennyTag {
            // Never the item's price: said in words, with what would settle it.
            let scanned = "scanned \(tag.capturedAt.agoText)"
            if tag.priceIsInferred {
                notes.append(tag.retailer == .homeDepot
                    ? "Looks like a penny tag (\(scanned)). Its price was not read. Only the register can confirm it."
                    : "The price on the tag \(scanned) was not read. Only the register can confirm it.")
            } else {
                notes.append("Tag prints \(tag.priceCents ?? 1)¢ (\(scanned)). Only the register can confirm that price.")
            }
        }
        return notes
    }

    /// The "New:" line, worded by `TrackerEntry.unseenText`.
    private func unseenLine(_ text: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 5) {
            Image(systemName: "circle.fill")
                .imageScale(.small)
                .font(.caption2)
                .accessibilityHidden(true)
            Text("New: \(text)")
                .fixedSize(horizontal: false, vertical: true)
        }
        .font(.caption.weight(.semibold))
        .foregroundStyle(.blue)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("New: \(text)")
    }

    // MARK: Where and when

    private var metaLine: String {
        var parts = [entry.watched.retailer.shortName]
        if let snapshot {
            // Say which store only when it is not the one in play.
            if let number = snapshot.storeNumber,
               !StoreIdentity.same(number, model.selected[snapshot.retailer]?.number),
               let store = TrackerText.store(name: snapshot.storeName, number: number) {
                parts.append(store)
            }
            if snapshot.isThirdPartyRecord {
                parts.append("record read \(snapshot.fetchedAt.agoText)")
            } else {
                parts.append("store page checked \(snapshot.fetchedAt.agoText)")
            }
        } else {
            parts.append("not checked at your store yet")
        }
        return parts.joined(separator: " · ")
    }
}

/// The page of a tracked item whose store page has not been read yet: one tracked from its
/// shelf tag, in a store with no signal or with no store chosen. There is no page reading to
/// build the full item page from, so this shows what there is (the tag, the note, the
/// reminder, register results) and offers the check that gets the rest. Once the store's
/// page has been read, the full item page takes its place.
struct TrackerUncheckedItemView: View {
    @Environment(AppModel.self) private var model
    var watchedID: String
    /// Called after tracking is stopped from here.
    var stopped: () -> Void = {}
    @State private var checking = false
    @State private var failure: String?
    @State private var registerOpen = false
    @State private var confirmStop = false

    private var watched: WatchedItem? { model.watchlist.first { $0.id == watchedID } }

    var body: some View {
        if let watched {
            if let snapshot = watched.snapshot {
                ProductDetailView(item: DetailItem(lead: model.lead(matching: snapshot), snapshot: snapshot))
            } else {
                page(watched)
            }
        } else {
            PanePlaceholder(title: "No longer tracked", message: "This item is not in your tracked items any more.",
                            symbol: "minus.circle")
        }
    }

    private func page(_ watched: WatchedItem) -> some View {
        let outcomes = model.tracker.outcomes(for: watched.id)
        return ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 4) {
                    Text(watched.title)
                        .font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("\(watched.retailer.skuLabel) or UPC \(TrackerText.sku(watched.code, retailer: watched.retailer))")
                        .font(.subheadline)
                        .monospacedDigit()
                        .foregroundStyle(.secondary)
                        .textSelection(.enabled)
                }

                VStack(alignment: .leading, spacing: 10) {
                    Label {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Not checked at your store yet")
                                .font(.subheadline.weight(.semibold))
                            Text("You are tracking this item from its shelf tag. Check it at your store to read the \(watched.retailer.shortName) page for it. Only scanning the package UPC at a register proves a \(DetailText.bottomPrice(for: watched.retailer)) price.")
                                .font(.footnote)
                                .foregroundStyle(.secondary)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    } icon: {
                        Image(systemName: "building.2")
                            .foregroundStyle(.secondary)
                    }
                    Button {
                        Task { await check(watched) }
                    } label: {
                        HStack {
                            if checking { ProgressView() }
                            Text("Check at my store")
                        }
                        .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.appFill)
                    .disabled(checking || model.lookingUp != nil)
                    if let failure {
                        Label(failure, systemImage: "exclamationmark.triangle")
                            .font(.footnote)
                            .foregroundStyle(.red)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }

                DetailTrackingSection(entry: watched, unseen: nil, pageWasCents: nil)

                VStack(alignment: .leading, spacing: 10) {
                    Text("Register results")
                        .font(.subheadline.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    if outcomes.isEmpty {
                        Text("Nothing logged for this item yet. After you scan the package UPC at a register, log what happened.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    } else {
                        RegisterOutcomeList(outcomes: outcomes)
                    }
                    Button {
                        registerOpen = true
                    } label: {
                        Label("Log a register result", systemImage: "square.and.pencil")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                }

                VStack(alignment: .leading, spacing: 6) {
                    Button {
                        confirmStop = true
                    } label: {
                        Label("Tracking", systemImage: "checkmark.circle.fill")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .accessibilityHint("Stops tracking this item")
                    .confirmationDialog("Stop tracking this item?", isPresented: $confirmStop, titleVisibility: .visible) {
                        Button("Stop tracking", role: .destructive) { stop(watched) }
                    } message: {
                        Text("Its shelf tag readings, note, ticked signals and reminder are deleted from this phone. Register results are kept.")
                    }
                    Text("Tap Tracking to stop.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .padding()
            .frame(maxWidth: 640, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        #if DEBUG
        // `PF_DETAIL_END=1` starts this page at its end, as it does the item page.
        .defaultScrollAnchor(ProcessInfo.processInfo.environment["PF_DETAIL_END"] != nil ? .bottom : .top)
        #endif
        .scrollDismissesKeyboard(.interactively)
        .navigationTitle(watched.retailer.shortName)
        .navigationBarTitleDisplayMode(.inline)
        .sheet(isPresented: $registerOpen) {
            RegisterOutcomeSheet(subject: subject(watched))
        }
        .onAppear { model.tracker.markViewed(watched.id) }
    }

    /// The item as the register sheet needs it. The only prices known are the shelf tag's: a
    /// price read as text above the bottom price is offered as the clearance price, never a
    /// price worked out from the tag's layout and never the bottom price.
    private func subject(_ watched: WatchedItem) -> RegisterSubject {
        let tag = model.tracker.log(for: watched.id).latestTag
        let tagPrice = tag.flatMap { tag in
            tag.priceIsInferred || (tag.priceCents ?? 0) <= TagRules.pennyRangeCents(for: tag.retailer) ? nil : tag.priceCents
        }
        return RegisterSubject(
            retailer: watched.retailer, trackedID: watched.id, title: watched.title,
            sku: tag?.sku ?? (tag?.upc == nil ? watched.code : nil), upc: tag?.upc, pageID: watched.pageID,
            clearanceCents: tagPrice, regularCents: tag?.wasCents
        )
    }

    private func check(_ watched: WatchedItem) async {
        checking = true
        failure = nil
        defer { checking = false }
        guard let record = await model.lookup(watched.code, retailer: watched.retailer, pageID: watched.pageID) else {
            failure = "Another lookup is under way. Try again in a moment."
            return
        }
        if record.snapshot == nil {
            failure = record.failure ?? "No product was found for that number."
        }
    }

    private func stop(_ watched: WatchedItem) {
        ReminderService.shared.cancel(itemID: watched.id)
        model.removeWatched([watched.id])
        stopped()
    }
}

/// A small step chart of ONE source's price over time (`TrackerEntry.chartSteps`), ending
/// today. It has no legend, so it never mixes sources.
struct TrackerSparkline: View {
    /// At least two, in date order, all from one source.
    var steps: [PriceObservation]
    var now: Date = .now

    private struct Point: Identifiable {
        var id: Int
        var date: Date
        var dollars: Double
    }

    private var points: [Point] {
        var points = steps.enumerated().compactMap { index, step in
            step.priceCents.map { Point(id: index, date: step.date, dollars: Double($0) / 100) }
        }
        // The last price still stands, so the line runs on to today.
        if let last = points.last, last.date < now {
            points.append(Point(id: points.count, date: now, dollars: last.dollars))
        }
        return points
    }

    private var dropped: Bool {
        guard let first = steps.first?.priceCents, let last = steps.last?.priceCents else { return false }
        return last < first
    }

    var body: some View {
        let points = points
        let low = points.map(\.dollars).min() ?? 0
        let high = points.map(\.dollars).max() ?? 1
        let pad = max((high - low) * 0.12, 0.01)
        Chart {
            ForEach(points) { point in
                LineMark(x: .value("Date", point.date), y: .value("Price", point.dollars))
                    .interpolationMethod(.stepEnd)
                    .lineStyle(StrokeStyle(lineWidth: 1.5, lineCap: .round, lineJoin: .round))
            }
            if let last = points.last {
                PointMark(x: .value("Date", last.date), y: .value("Price", last.dollars))
                    .symbolSize(18)
            }
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartLegend(.hidden)
        .chartYScale(domain: (low - pad)...(high + pad))
        .foregroundStyle(dropped ? AnyShapeStyle(.green) : AnyShapeStyle(.secondary))
        .frame(width: 76, height: 32)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Price history")
        .accessibilityValue(summary)
    }

    private var summary: String {
        guard let first = steps.first, let last = steps.last else { return "" }
        let changes = steps.count - 1
        let source = switch first.source {
        case .site: "on the store page"
        case .tag: "on its shelf tags"
        case .record: "in the PennyCentral record"
        case .register: "in your register results"
        }
        let from = first.priceCents.map { TrackerText.amount($0) } ?? "no price"
        let to = last.priceCents.map { TrackerText.amount($0) } ?? "no price"
        return "\(changes) change\(changes == 1 ? "" : "s") \(source) since \(TrackerText.day(first.date)), from \(from) to \(to)"
    }
}
