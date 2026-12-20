import SwiftUI

/// Everything known about one item: what the evidence is, the price at the user's store, the
/// tracking history, the signal scorecard and what happened at the register.
struct ProductDetailView: View {
    @Environment(AppModel.self) private var model
    @Environment(\.isDetailLaunchTarget) private var isLaunchTarget
    /// The scroll view of the page this one is set into, when it is embedded.
    @Environment(\.hostScrollProxy) private var hostScroll
    var item: DetailItem
    /// The page is part of a longer page that does the scrolling (the Scan tab's result under
    /// the camera). It then brings no scroll view and no title of its own.
    var embedded = false
    @Environment(\.bottomMarkerHeight) private var markerHeight
    @State private var rechecking = false
    @State private var recheckError: String?
    @State private var refreshed: ProductSnapshot?
    @State private var resaleOpen = DetailLaunchOptions.current.startsAtEnd
    @State private var salePrice = DetailLaunchOptions.current.startsAtEnd ? "24.99" : ""
    @AppStorage("resaleFeePercent") private var feePercent = 13.0
    @State private var shipping = ""
    /// What the user paid for one, typed into the resale math. Empty means "use the price of
    /// my latest register result", when there is one.
    @State private var paidPrice = ""
    @State private var confirmStop = false
    @State private var registerOpen = false
    /// A price change since the user's last visit, captured before this visit is recorded.
    @State private var unseen: DetailUnseenChange?
    /// The scorecard row to bring back into view after the Tracking section appears above it.
    /// Set when Track is tapped or tracking stops: the Tracking section appears or goes above
    /// the button, which moved the page under the user's finger. The page follows instead.
    @State private var sectionToReveal: DetailSection?
    @State private var rowToReveal: String?

    private var snapshot: ProductSnapshot? {
        refreshed ?? item.snapshot ?? item.lead.flatMap { model.check(for: $0) }
    }

    private var lead: PennyLead? {
        item.lead ?? snapshot.flatMap { model.lead(matching: $0) }
    }

    /// The snapshot as evidence of a markdown. Home Depot's in-store clearance listing shows
    /// only the online price, so a percent off worked out from it says nothing about the
    /// clearance price and is left out of the verdict and the scorecard.
    private var evidenceSnapshot: ProductSnapshot? {
        guard var snapshot else { return nil }
        if snapshot.clearancePriceHidden { snapshot.wasCents = nil }
        return snapshot
    }

    private var verdict: PennyVerdict {
        if let evidenceSnapshot {
            return PennyAnalyzer.evaluate(evidenceSnapshot, lead: lead)
        }
        guard let lead else {
            return PennyVerdict(level: .regular, score: 0, reasons: ["Not checked at your store yet."])
        }
        let amount = DetailText.smallAmount(lead.pennyCents ?? PennyAnalyzer.pennyRangeCents(for: lead.retailer))
        return PennyVerdict(level: .pennyLead, score: 70, reasons: [
            "Reported at \(amount). \(DetailText.reportLine(lead))",
            "Not checked at your store yet.",
        ])
    }

    /// The item with whatever is known about it now, for saving and for other-store checks.
    private var current: DetailItem {
        DetailItem(lead: lead, snapshot: snapshot)
    }

    private var canTrack: Bool {
        AppModel.lookupNumbers(for: current) != nil
    }

    var body: some View {
        Group {
            if embedded, let hostScroll {
                page(scroll: hostScroll)
            } else {
                ScrollViewReader { proxy in
                    ScrollView {
                        page(scroll: proxy)
                    }
                    .defaultScrollAnchor(DetailLaunchOptions.current.startsAtEnd ? .bottom : .top)
                    .scrollDismissesKeyboard(.interactively)
                }
                .navigationTitle(item.retailer.shortName)
                .navigationBarTitleDisplayMode(.inline)
            }
        }
        .sheet(isPresented: $registerOpen) {
            RegisterOutcomeSheet(subject: registerSubject, memoryKey: item.id)
        }
        .onChange(of: registerOpen) { _, open in
            // Not reached when the page itself is taken away with the sheet still open, which
            // is what a change of layout does. Then the next page for this item reopens it.
            if open {
                DetailPageMemory.shared.registerOpened(for: item.id)
            } else {
                DetailPageMemory.shared.registerClosed(for: item.id)
            }
        }
        .onAppear {
            if DetailPageMemory.shared.shouldReopenRegister(for: item.id) { registerOpen = true }
        }
        .onAppear(perform: recordVisit)
        // A PennyCentral record read from the Finder's list alone lacks the count on hand,
        // shelf location and check time. Opening it reads its own page, once (`recordDetail`).
        .task(id: item.id) {
            guard refreshed == nil, let record = item.snapshot,
                  let detailed = await model.recordDetail(for: record), refreshed == nil else { return }
            refreshed = detailed
        }
        #if DEBUG
        // Fallback for `PF_DETAIL` should the hook on the root view ever go missing.
        .modifier(DetailLaunchHook())
        #endif
    }

    /// The page's sections, scrolled by `scroll`: the page's own scroll view, or its host's.
    private func page(scroll proxy: ScrollViewProxy) -> some View {
                VStack(alignment: .leading, spacing: 18) {
                    header
                    DetailPriceBlock(snapshot: snapshot, lead: lead, retailer: item.retailer,
                                     otherStoreNumber: snapshot.flatMap(otherStoreNumber))
                        .id(DetailSection.price)
                    if let snapshot {
                        storeBlock(snapshot)
                            .id(DetailSection.store)
                        notesBlock(snapshot)
                    }
                    WhereToLookCard(snapshot: snapshot, lead: lead, retailer: item.retailer, title: snapshot?.title ?? item.title)
                        .id(DetailSection.location)
                    if let entry = model.watched(for: current) {
                        DetailTrackingSection(entry: entry, unseen: unseen, pageWasCents: snapshot?.wasCents)
                            .id(DetailSection.tracking)
                    }
                    SignalScorecard(
                        signals: signals,
                        retailer: item.retailer,
                        isTracked: model.isWatching(current),
                        canToggle: canTrack,
                        strength: model.strength(for: current),
                        onToggle: toggle
                    )
                    .id(DetailSection.signals)
                    reasonsBlock
                        .id(DetailSection.why)
                    identifiers
                        .id(DetailSection.numbers)
                    confirmBlock
                        .id(DetailSection.confirm)
                    actions
                        .id(DetailSection.actions)
                    registerBlock
                        .id(DetailSection.register)
                    nearbyBlock
                        .id(DetailSection.nearby)
                    resaleBlock
                        .id(DetailSection.resale)
                }
                .padding()
                .frame(maxWidth: 640, alignment: .leading)
                .frame(maxWidth: .infinity)
                // Room for the sample-data label, so the page's last line clears it. (Set
                // into another page, that page leaves the room.)
                .padding(.bottom, embedded ? 0 : markerHeight)
            .onChange(of: sectionToReveal) { _, section in
                guard let section else { return }
                sectionToReveal = nil
                Task {
                    try? await Task.sleep(for: .milliseconds(60))
                    withAnimation(.snappy) {
                        // Show the new Tracking section from its top; after stopping, keep the
                        // button that was tapped in view.
                        proxy.scrollTo(section, anchor: section == .tracking ? .top : .center)
                    }
                }
            }
            .onChange(of: rowToReveal) { _, row in
                // Ticking a signal on an untracked item puts the Tracking section above the
                // scorecard, which pushes the row just tapped off the screen. Bring it back.
                guard let row else { return }
                rowToReveal = nil
                Task {
                    try? await Task.sleep(for: .milliseconds(60))
                    withAnimation(.snappy) { proxy.scrollTo(SignalScorecard.rowID(row), anchor: .center) }
                }
            }
            #if DEBUG
            .task {
                // `PF_DETAIL_SECTION=<name>` starts the page at a section (see `DetailLaunchOptions`).
                let options = DetailLaunchOptions.current
                guard options.applies(toLaunchTarget: isLaunchTarget), let section = options.section else { return }
                try? await Task.sleep(for: .milliseconds(600))
                proxy.scrollTo(section, anchor: .top)
            }
            #endif
    }

    /// Notes what changed since the last visit, then marks the item as seen.
    private func recordVisit() {
        if let entry = model.watched(for: current) {
            if let change = model.pageLog(for: entry.id).unseenChange {
                unseen = DetailUnseenChange(from: change.from, to: change.to, date: change.date)
            }
            model.tracker.markViewed(entry.id)
        }
        if !model.isDemo {
            // Tracking can be stopped from other screens; drop alerts for items no longer tracked.
            let tracked = Set(model.watchlist.map(\.id))
            Task { await ReminderService.shared.removeAll(except: tracked) }
        }
        #if DEBUG
        // `PF_DETAIL_SHEET=register` opens the register sheet once (see `DetailLaunchOptions`).
        let options = DetailLaunchOptions.current
        if options.applies(toLaunchTarget: isLaunchTarget), !DetailLaunch.sheetShown,
           options.sheet == .register || options.sheet == .registerSaved {
            DetailLaunch.sheetShown = true
            registerOpen = true
        }
        // `PF_DETAIL_ACTION=tick:<signal>|track` stands in for a tap, once.
        if options.applies(toLaunchTarget: isLaunchTarget), !DetailLaunch.actionDone, let action = options.action {
            DetailLaunch.actionDone = true
            Task {
                try? await Task.sleep(for: .milliseconds(150))
                if action == "track" {
                    trackTapped()
                } else if action.hasPrefix("tick:"), let signal = ManualSignal(rawValue: String(action.dropFirst(5))) {
                    toggle(signal)
                } else if action.hasPrefix("log:") || action.hasPrefix("logdelete:"),
                          let result = RegisterOutcome.Result(rawValue: String(action.split(separator: ":").last ?? "")) {
                    // The entry the register sheet would save for this result (sample data only).
                    guard model.isDemo else { return }
                    let subject = registerSubject
                    let paid: Int? = switch result {
                    case .penny: PennyAnalyzer.pennyRangeCents(for: subject.retailer)
                    case .clearancePrice: subject.clearanceCents
                    case .fullPrice: subject.regularCents
                    default: nil
                    }
                    let outcome = RegisterOutcomeSheet.outcome(
                        for: subject, store: model.selected[subject.retailer], result: result, paidCents: paid,
                        bought: paid == nil ? 0 : 1, leftBehind: 1, place: .topStock, note: ""
                    )
                    model.tracker.add(outcome)
                    // `logdelete:` then removes it, as Delete in the results list would.
                    if action.hasPrefix("logdelete:") { model.tracker.removeOutcomes([outcome.id]) }
                }
            }
        }
        #endif
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            VerdictBadge(level: verdict.level, title: verdict.title)
            HStack(alignment: .top, spacing: 12) {
                Thumbnail(url: snapshot?.imageURL ?? lead?.imageURL, size: 84)
                VStack(alignment: .leading, spacing: 4) {
                    if let brand = snapshot?.brand ?? lead?.brand {
                        Text(brand)
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary)
                    }
                    Text(snapshot?.title ?? item.title)
                        .font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    // MARK: Store

    /// The store the site priced the item for, when that is a different store from the user's.
    private func otherStoreNumber(_ snapshot: ProductSnapshot) -> String? {
        guard let priced = snapshot.storeNumber, let asked = model.selected[snapshot.retailer]?.number,
              !StoreIdentity.same(priced, asked) else { return nil }
        return priced
    }

    private func storeBlock(_ snapshot: ProductSnapshot) -> some View {
        let asked = model.selected[snapshot.retailer]
        let mismatch = otherStoreNumber(snapshot) != nil
        return VStack(alignment: .leading, spacing: 8) {
            Label {
                Text(storeLine(snapshot))
            } icon: {
                Image(systemName: "building.2.fill").foregroundStyle(snapshot.retailer.tint)
            }
            .font(.subheadline.weight(.medium))

            if let stock = snapshot.stock, snapshot.isThirdPartyRecord {
                // A record's count is the record's, from when it was made: never the green
                // "in stock" of a page read just now.
                Label(stock > 0 ? "Record lists \(stock) on hand" : "Record lists none on hand", systemImage: "doc.text")
                    .foregroundStyle(.secondary)
            } else if let stock = snapshot.stock {
                Label(stock > 0 ? "\(stock) in stock" : "None on hand", systemImage: stock > 0 ? "shippingbox.fill" : "shippingbox")
                    .foregroundStyle(stock > 0 ? .green : .secondary)
            } else if let note = snapshot.stockNote {
                Label(note, systemImage: "shippingbox")
                    .foregroundStyle(.secondary)
            } else {
                Label("The page gave no stock count", systemImage: "questionmark.circle")
                    .foregroundStyle(.secondary)
            }
            if let place = snapshot.locationInStore {
                Label(place, systemImage: "signpost.right.fill")
            }
            if snapshot.isThirdPartyRecord {
                Text("Stock and location are from the \(snapshot.sourceLabel) record, \(DetailText.recordAge(snapshot)).")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else if let record = snapshot.matchedRecord, record.suppliedLocation == true, snapshot.locationInStore != nil {
                // The page gave no shelf location; the one shown is a third party's.
                Text("The shelf location is from the \(record.sourceName) record, \(record.ageText()). The store page gave none.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            if mismatch {
                Label("The site priced this for store #\(snapshot.storeNumber ?? "?"), not your store #\(asked?.number ?? "?").",
                      systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .font(.subheadline)
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 12))
    }

    private func storeLine(_ snapshot: ProductSnapshot) -> String {
        let asked = model.selected[snapshot.retailer]
        if let number = snapshot.storeNumber {
            if let asked, StoreIdentity.same(asked.number, number) { return asked.title }
            return "\(snapshot.retailer.shortName) \(snapshot.storeName ?? "") #\(number)"
                .replacing("  ", with: " ")
        }
        return snapshot.storeName ?? "\(snapshot.retailer.shortName) (store not confirmed by the site)"
    }

    @ViewBuilder
    private func notesBlock(_ snapshot: ProductSnapshot) -> some View {
        // The online-price note is spelled out in the price block already.
        let notes = snapshot.notes.filter { $0 != RetailerClient.hiddenClearancePriceNote }
        if !notes.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                ForEach(notes, id: \.self) { note in
                    Label(note, systemImage: "info.circle")
                }
            }
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
    }

    // MARK: Signals

    /// The stack words its own sources: a record's percentage is said to be the record's, and
    /// a page that shows only the online price is said to give no markdown.
    private var signals: [StackSignal] {
        SignalStack.build(snapshot: evidenceSnapshot, lead: lead, log: model.watched(for: current).map { model.pageLog(for: $0.id) })
    }

    /// Ticks a signal only the user can judge. An item that is not tracked yet is tracked
    /// first, because the ticks are kept with its history.
    private func toggle(_ signal: ManualSignal) {
        let starting = !model.isWatching(current)
        if starting { startTracking() }
        guard let id = model.watched(for: current)?.id else { return }
        model.tracker.toggle(signal, for: id)
        if starting { rowToReveal = "manual-\(signal.rawValue)" }
    }

    /// Starts tracking. The user is looking at the item now, so nothing in it is news to them.
    private func startTracking() {
        model.toggleWatch(current)
        if let id = model.watched(for: current)?.id { model.tracker.markViewed(id) }
    }

    // MARK: Why

    private var reasonsBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Why")
                .font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            ForEach(reasons, id: \.self) { reason in
                Label(reason, systemImage: "circle.fill")
                    .labelStyle(BulletLabelStyle())
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
            if let lead, let url = lead.sourceURL {
                DetailLink("See the report on \(lead.sourceName)", destination: url)
                    .font(.subheadline)
                // The list only stays useful if people who confirm a penny report it back.
                DetailLink("Rang up at 1¢? Report the find", destination: PennyListService.reportURL)
                    .font(.subheadline)
            }
        }
    }

    private var reasons: [String] {
        var reasons = verdict.reasons
        if snapshot?.clearancePriceHidden == true {
            reasons.insert("Listed as in-store clearance. The page shows only the online price, so the size of the markdown is not known until you read the shelf tag.", at: 0)
        }
        return reasons
    }

    // MARK: Item numbers

    @ViewBuilder
    private var identifiers: some View {
        let rows: [(String, String)] = [
            (item.retailer.skuLabel, (snapshot?.sku ?? lead?.sku).map { TrackerText.sku($0, retailer: item.retailer) }),
            (item.retailer.itemIDLabel, snapshot?.itemID ?? lead?.itemID),
            ("Model", snapshot?.model),
            ("UPC", snapshot?.upc),
        ].compactMap { label, value in value.map { (label, $0) } }
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                Text("Item numbers")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                ForEach(rows, id: \.0) { label, value in
                    LabeledContent(label) {
                        Text(value)
                            .monospacedDigit()
                            .textSelection(.enabled)
                    }
                    .font(.subheadline)
                }
            }
        }
    }

    // MARK: Confirm in the store

    /// In-store advice. Home Depot follows the PennyCentral guide; Lowe's follows what shoppers
    /// report about its 2¢ write-off price.
    private var confirmBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Confirm it in the store")
                .font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Group {
                switch item.retailer {
                case .homeDepot:
                    Label("Only the register scan is proof. Scan the UPC on the package at a register. If it does not ring up at 1¢, you can put it back.", systemImage: "barcode")
                    Label("Scan the package, not the shelf tag's barcode. The tag's barcode is not the package UPC.", systemImage: "tag.slash")
                    Label("A clearance tag is one with a date and a WAS price, whatever color it is. Price endings mean nothing.", systemImage: "calendar")
                    Label("A box can carry several barcodes, and one SKU can have more than one UPC. Match the UPC digits and check each box.", systemImage: "number")
                    Label("Look up: missed stock is often on the overhead shelves or one bay over. If it is out of reach, ask an employee.", systemImage: "arrow.up.to.line")
                    Label("A store may decline the sale. That is the store's call.", systemImage: "hand.raised")
                    Label("If one item rings up at 1¢, check the rest of its product line. Whole groups tend to go together.", systemImage: "square.grid.2x2")
                case .lowes:
                    Label("Only the register scan is proof. Scan the UPC on the package, never the shelf tag's barcode.", systemImage: "barcode")
                    Label("Shoppers report that an item Lowe's has written off rings up at exactly 2¢, the bottom price. A price that only ends in .02 is ordinary clearance.", systemImage: "centsign.circle")
                    Label("Shoppers report that self-checkout stops a 2¢ sale and asks for an employee. A store may decline the sale. That is the store's call.", systemImage: "hand.raised")
                    Label("Shoppers report that the shelf tag usually still shows the last clearance price and the site often shows the regular price, so the 2¢ only appears at the register.", systemImage: "tag")
                    Label("Lowe's publishes none of this. It comes from shoppers' reports and varies by store. Stock counts can be off by a unit or two.", systemImage: "info.circle")
                }
            }
            .labelStyle(AlignedIconLabelStyle())
            .font(.footnote)
            .foregroundStyle(.secondary)
        }
    }

    // MARK: Actions

    /// The words on the button that reads the store's page: the first reading, or another.
    static func recheckTitle(for snapshot: ProductSnapshot?) -> String {
        snapshot == nil || snapshot?.isThirdPartyRecord == true ? "Check at my store" : "Check again now"
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button {
                Task { await recheck() }
            } label: {
                HStack {
                    if rechecking { ProgressView() }
                    Text(Self.recheckTitle(for: snapshot))
                }
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.appFill)
            .disabled(rechecking || model.lookingUp != nil)

            let tracking = model.isWatching(current)
            Button(action: trackTapped) {
                Label(tracking ? "Tracking" : "Track this item", systemImage: tracking ? "checkmark.circle.fill" : "plus.circle")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
            .disabled(!canTrack)
            .accessibilityHint(tracking ? "Stops tracking this item" : "Keeps its price history, tag date, note and reminder")
            .confirmationDialog("Stop tracking this item?", isPresented: $confirmStop, titleVisibility: .visible) {
                Button("Stop tracking", role: .destructive, action: stopTracking)
            } message: {
                Text("Its price history, shelf tag readings, note, ticked signals and reminder are deleted from this phone. Register results are kept.")
            }
            Text(trackingCaption(tracking: tracking))
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if let url = snapshot?.url {
                Link(destination: url) {
                    Label("Open on \(item.retailer.host)", systemImage: "safari")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.bordered)
            }
            if let recheckError {
                Label(recheckError, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
    }

    private func trackingCaption(tracking: Bool) -> String {
        if !canTrack { return "This item has no number to track it by." }
        return tracking
            ? "Checked again at your store from time to time. Tap Tracking to stop."
            : "Tracking keeps this item's price history, tag date, note and a reminder on this phone."
    }

    private func trackTapped() {
        guard let entry = model.watched(for: current) else {
            startTracking()
            if model.isWatching(current) { sectionToReveal = .tracking }
            return
        }
        let log = model.tracker.log(for: entry.id)
        let hasHistory = log.observations.count > 1 || !log.tags.isEmpty || !log.note.isEmpty
            || !log.signals.isEmpty || log.remindAt != nil
        if hasHistory {
            confirmStop = true
        } else {
            stopTracking()
        }
    }

    private func stopTracking() {
        guard let entry = model.watched(for: current) else { return }
        ReminderService.shared.cancel(itemID: entry.id)
        model.toggleWatch(current)
        unseen = nil
        sectionToReveal = .actions
    }

    private func recheck() async {
        guard let code = snapshot?.sku ?? lead?.sku ?? snapshot?.upc ?? snapshot?.itemID else {
            recheckError = "This item has no number to look up."
            return
        }
        rechecking = true
        recheckError = nil
        defer { rechecking = false }
        let pageID = lead?.itemID ?? snapshot?.itemID
        guard let record = await model.lookup(code, retailer: item.retailer, pageID: pageID) else { return }
        if let fresh = record.snapshot {
            refreshed = fresh
            // The user watched this reading arrive; it is not a change "since the last visit".
            if let id = model.watched(for: current)?.id { model.tracker.markViewed(id) }
        } else {
            recheckError = record.failure
        }
    }

    // MARK: Register results

    private var registerSubject: RegisterSubject {
        let log = model.trackLog(for: current)
        let tag = log?.latestTag
        // Offered as the clearance price only when the page shows it as a markdown. The online
        // price of a hidden-price item and a plain regular price are not clearance prices.
        let pagePrice = snapshot.flatMap { snapshot in
            snapshot.clearancePriceHidden || (snapshot.percentOff == nil && !snapshot.clearanceFlag) ? nil : snapshot.priceCents
        }.flatMap { price in
            // Nothing, and the bottom price (its own result), are not a clearance price.
            price > PennyAnalyzer.pennyRangeCents(for: item.retailer) ? price : nil
        }
        // A shelf tag's price is offered only when it was read as text and is above the bottom
        // range. A price worked out from the tag's layout is not a price, and the bottom price
        // is its own result ("Rang up 1¢"), chosen by the user and never filled in from a tag.
        let tagPrice = tag.flatMap { tag in
            tag.priceIsInferred || (tag.priceCents ?? 0) <= TagRules.pennyRangeCents(for: tag.retailer) ? nil : tag.priceCents
        }
        return RegisterSubject(
            retailer: item.retailer,
            trackedID: model.watched(for: current)?.id,
            title: current.title,
            sku: snapshot?.sku ?? lead?.sku ?? tag?.sku,
            upc: snapshot?.upc ?? tag?.upc,
            pageID: snapshot?.itemID ?? lead?.itemID,
            clearanceCents: pagePrice ?? tagPrice,
            regularCents: snapshot?.wasCents ?? lead?.originalCents ?? tag?.wasCents ?? snapshot?.priceCents
        )
    }

    private var registerBlock: some View {
        let outcomes = model.registerOutcomes(for: current)
        return VStack(alignment: .leading, spacing: 10) {
            Text("Register results")
                .font(.subheadline.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            if outcomes.isEmpty {
                Text("Nothing logged for this item yet. After you scan the package UPC at a register, log what happened. Your own results show how often the signals hold at your store.")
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
    }

    // MARK: Other nearby stores

    @ViewBuilder
    private var nearbyBlock: some View {
        let key = AppModel.nearbyKey(current)
        let checks = model.nearbyChecks[key] ?? []
        let progress = model.nearbyProgress
        let others = (model.nearby[item.retailer] ?? []).filter { $0.id != model.selected[item.retailer]?.id }
        if !others.isEmpty, AppModel.lookupNumbers(for: current) != nil {
            VStack(alignment: .leading, spacing: 10) {
                Text("Other stores near you")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                ForEach(checks) { check in
                    HStack(alignment: .firstTextBaseline) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(check.store.title)
                                .font(.subheadline)
                            if let distance = model.distance(to: check.store) {
                                Text(DistanceText.miles(distance))
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        Spacer(minLength: 8)
                        if let found = check.snapshot {
                            VStack(alignment: .trailing, spacing: 2) {
                                Text(found.priceCents.map { DetailText.smallAmount($0) } ?? "No price shown")
                                    .font(.subheadline.weight(.semibold))
                                    .monospacedDigit()
                                if found.clearancePriceHidden {
                                    // Not that store's clearance price; see the price block.
                                    Text("Online price")
                                        .font(.caption2)
                                        .foregroundStyle(.secondary)
                                }
                                StockText(snapshot: found)
                                Text("Checked \(found.dataDate.agoText)")
                                    .font(.caption2)
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            Text(check.failure ?? "No answer")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .multilineTextAlignment(.trailing)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
                if let progress, progress.key == key {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text("Checking \(progress.store) (\(progress.done + 1) of \(progress.total))…")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                    }
                } else {
                    Button {
                        Task { await model.checkNearbyStores(for: current) }
                    } label: {
                        Label(Self.nearbyButtonTitle(stores: min(others.count, 4), checked: !checks.isEmpty),
                              systemImage: "mappin.and.ellipse")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.bordered)
                    .disabled(progress != nil || model.lookingUp != nil)
                }
                Text("Each store can take up to a minute. Clearance prices are set store by store, so another store's price says nothing about yours.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    /// "Check the next closest store", "Check the 3 next closest stores", "Check it again".
    static func nearbyButtonTitle(stores: Int, checked: Bool) -> String {
        if checked { return stores == 1 ? "Check it again" : "Check them again" }
        return stores == 1 ? "Check the next closest store" : "Check the \(stores) next closest stores"
    }

    // MARK: Resale math

    /// The latest register result for this item that charged something: what the user says
    /// they were charged for one.
    private var registerPaid: (cents: Int, date: Date)? {
        model.registerOutcomes(for: current)
            .filter { $0.result.wasScanned && $0.paidCents != nil }
            .max { $0.date < $1.date }
            .flatMap { outcome in outcome.paidCents.map { ($0, outcome.date) } }
    }

    /// The resale sums for what is typed. `paid` is what the user typed, else the price of
    /// their latest register result, else nothing: the sums never assume a price the user
    /// did not enter or log, and never "if it rings up 1¢". Every field is read the way the
    /// register sheet reads its price field (`DetailText.typedCents`), decimal comma included.
    static func resaleSums(sells: String, feePercent: Double, shipping: String, paid: String, registerPaid: Int?)
        -> (sale: Int, fee: Int, shipping: Int, paid: Int?, left: Int?)? {
        guard let sale = DetailText.typedCents(sells), sale > 0 else { return nil }
        let fee = Int((Double(sale) * feePercent / 100).rounded())
        let ship = DetailText.typedCents(shipping) ?? 0
        let cost = paid.trimmingCharacters(in: .whitespaces).isEmpty ? registerPaid : DetailText.typedCents(paid)
        return (sale, fee, ship, cost, cost.map { sale - fee - ship - $0 })
    }

    /// A field for a dollar amount. The sign is drawn beside the field, so a typed "24.99"
    /// still reads as money (the placeholder alone used to carry the "$").
    private func dollars(_ amount: Binding<String>) -> some View {
        HStack(spacing: 1) {
            Text("$")
                .foregroundStyle(amount.wrappedValue.isEmpty ? .tertiary : .primary)
                .accessibilityHidden(true)
            TextField("0.00", text: amount)
                .keyboardType(.decimalPad)
                .multilineTextAlignment(.trailing)
                .fixedSize()
        }
        .frame(maxWidth: 120, minHeight: 30, alignment: .trailing)
    }

    /// A neutral calculator: the user's own selling price, fee, shipping and what they paid.
    private var resaleBlock: some View {
        let logged = registerPaid
        return DisclosureGroup("Resale math", isExpanded: $resaleOpen) {
            VStack(alignment: .leading, spacing: 10) {
                LabeledContent("Sells for") { dollars($salePrice) }
                LabeledContent("Marketplace fee") {
                    Stepper("\(Int(feePercent))%", value: $feePercent, in: 0...40, step: 1)
                        .fixedSize()
                }
                LabeledContent("Shipping") { dollars($shipping) }
                LabeledContent("You paid") { dollars($paidPrice) }
                if let logged, paidPrice.trimmingCharacters(in: .whitespaces).isEmpty {
                    Text("Using \(DetailText.smallAmount(logged.cents)) from your register result of \(DetailText.day(logged.date)). Type a price to use another.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if let sums = Self.resaleSums(sells: salePrice, feePercent: feePercent, shipping: shipping,
                                              paid: paidPrice, registerPaid: logged?.cents) {
                    Divider()
                    if let left = sums.left {
                        LabeledContent("Left after fee, shipping and what you paid", value: Self.signed(left))
                    } else {
                        Text("Enter what you paid, or log a register result, to see what is left.")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                if let url = soldListingsURL {
                    DetailLink("Search sold listings on eBay", destination: url)
                    Text("Leaves CentSeeker and opens ebay.com in your browser, with this item's name in the search.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text("You enter every figure. A list price is not a resale value, and sales tax is not included.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .font(.subheadline)
            .padding(.top, 8)
        }
        .font(.subheadline.weight(.semibold))
    }

    private static func signed(_ cents: Int) -> String {
        cents < 0 ? "−\(DetailText.smallAmount(-cents))" : DetailText.smallAmount(cents)
    }

    /// A search of completed eBay sales for this item, opened only when the user taps it.
    private var soldListingsURL: URL? {
        let terms = [snapshot?.brand, snapshot?.model].compactMap { $0?.nilIfBlank }
        let query = terms.count == 2 ? terms.joined(separator: " ") : String(item.title.prefix(80))
        var parts = URLComponents(string: "https://www.ebay.com/sch/i.html")
        parts?.queryItems = [
            URLQueryItem(name: "_nkw", value: query),
            URLQueryItem(name: "LH_Sold", value: "1"),
            URLQueryItem(name: "LH_Complete", value: "1"),
        ]
        return parts?.url
    }
}

/// A label whose icon sits in a column of its own, so the text of a run of labels lines up.
private struct AlignedIconLabelStyle: LabelStyle {
    @ScaledMetric(relativeTo: .footnote) private var iconWidth = 22.0

    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            configuration.icon
                .frame(width: iconWidth)
                .accessibilityHidden(true)
            configuration.title
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}

/// A label whose icon is a small bullet, aligned with the first line of text.
private struct BulletLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            configuration.icon
                .imageScale(.small)
                .scaleEffect(0.45)
                .accessibilityHidden(true)
            configuration.title
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
