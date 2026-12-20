import SwiftUI

/// The automatic feed for the store in play. Home Depot has two lists, switched under the
/// store banner: "Reported pennies" (the items being tracked, then PennyCentral's Penny List
/// checked against the store, then the items PennyCentral flags as possible pennies there)
/// and "Clearance" (everything marked down at the store, with filters). Lowe's has clearance
/// alone, so it shows no switch.
///
/// The names are fixed across the app: a tracked item is "Tracking" here and lives in the
/// Tracker tab; the community list is "Reported pennies" and one entry is a "reported
/// penny"; PennyCentral's estimate is a "possible penny"; a Clearance Finder entry is a
/// "record".
struct DealsScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.layoutContext) private var windowLayout
    @State private var selection: DetailItem?
    @State private var showingAssistant = DealsScreen.assistantOpensAtLaunch
    /// The list last chosen for each retailer.
    @AppStorage("dealsMode.homeDepot") private var homeDepotMode = DealsMode.penny
    @AppStorage("dealsMode.lowes") private var lowesMode = DealsMode.clearance
    #if DEBUG
    /// `PF_DEALS` opens the screen in one mode without touching the saved choice.
    @State private var launchMode = DealsDebug.mode
    /// The launch hooks run once, not each time the tab comes back.
    @State private var debugApplied = false
    #endif

    /// The window's shape. Debug builds launched with `PF_DEALS_PANES=1` are told the window
    /// is the unfolded Duo's, so the two-pane arrangement can be checked on any simulator.
    private var layout: LayoutContext {
        #if DEBUG
        if DealsDebug.forcePanes, windowLayout.isMeasured, !windowLayout.twoPane { return DealsDebug.stackedPanes }
        #endif
        return windowLayout
    }

    var body: some View {
        AdaptivePanes {
            NavigationStack {
                list
                    .reportsPaneInsets()
                    .navigationTitle("Deals")
                    // Beside a second pane the list has half the screen, or less. A large
                    // title there left about three rows on show.
                    .navigationBarTitleDisplayMode(layout.twoPane ? .inline : .automatic)
                    .navigationDestination(item: pushedSelection) { item in
                        ProductDetailView(item: item)
                    }
                    // Refresh reads the lists again, so it stays in the list's own bar in
                    // both layouts. In the item pane's bar it read as "refresh this item".
                    .toolbar {
                        if layout.isMeasured {
                            assistantItem
                            refreshItem
                        }
                    }
                    .sheet(isPresented: $showingAssistant) {
                        AssistantScreen()
                    }
            }
        } secondary: {
            NavigationStack {
                if let selection {
                    ProductDetailView(item: selection)
                        .id(selection.id)
                } else {
                    PanePlaceholder(
                        title: "Pick an item",
                        message: "Details, stock and aisle for your store show here.",
                        symbol: "tag"
                    )
                }
            }
        }
        #if DEBUG
        .environment(\.layoutContext, layout)
        #endif
        // The second pane stays on screen beside the list, so an item from the other retailer
        // would be left standing there after the switch. A pushed detail screen is left alone:
        // location can change the retailer while the user is reading it.
        .onChange(of: model.activeRetailer) {
            if layout.twoPane { selection = nil }
        }
    }

    private static var assistantOpensAtLaunch: Bool {
        #if DEBUG
        AssistantDebug.opensAtLaunch
        #else
        false
        #endif
    }

    private var assistantItem: some ToolbarContent {
        ToolbarItem(placement: .topBarLeading) {
            Button("Ask AI", systemImage: "sparkles") { showingAssistant = true }
        }
    }

    private var refreshItem: some ToolbarContent {
        ToolbarItem(placement: .topBarTrailing) {
            Button("Refresh", systemImage: "arrow.clockwise") {
                Task { await refreshAll() }
            }
            .disabled(isBusy)
        }
    }

    /// In one-column layouts a selection pushes the detail screen; with two panes it doesn't.
    private var pushedSelection: Binding<DetailItem?> {
        Binding(
            get: { layout.twoPane ? nil : selection },
            set: { selection = $0 }
        )
    }

    private var retailer: Retailer { model.activeRetailer }

    private var isBusy: Bool {
        model.clearanceLoading(for: retailer) || (retailer == .homeDepot && model.leadsLoading)
            || (model.activity.isRunning && model.activity.userAsked)
    }

    // MARK: Mode

    private var modes: [DealsMode] { DealsMode.available(for: retailer) }

    private var mode: DealsMode {
        #if DEBUG
        if let launchMode, modes.contains(launchMode) { return launchMode }
        #endif
        let saved = retailer == .homeDepot ? homeDepotMode : lowesMode
        return modes.contains(saved) ? saved : modes[0]
    }

    private var modeBinding: Binding<DealsMode> {
        Binding(
            get: { mode },
            set: { chosen in
                #if DEBUG
                launchMode = nil
                #endif
                switch retailer {
                case .homeDepot: homeDepotMode = chosen
                case .lowes: lowesMode = chosen
                }
            }
        )
    }

    /// How many items a mode holds, shown beside its name: reported pennies loaded, and every
    /// marked-down item known for the store (before filtering).
    private func count(for mode: DealsMode) -> Int {
        switch mode {
        case .penny: model.leads.count
        case .clearance: model.clearanceItems(for: retailer).count
        }
    }

    private var modeSwitch: some View {
        Picker("List", selection: modeBinding) {
            ForEach(modes) { mode in
                let count = count(for: mode)
                Text(count > 0 ? "\(mode.label) (\(count))" : mode.label)
                    .accessibilityLabel(count > 0 ? "\(mode.label), \(count) item\(count == 1 ? "" : "s")" : mode.label)
                    .tag(mode)
            }
        }
        .pickerStyle(.segmented)
        .labelsHidden()
    }

    // MARK: List

    private var list: some View {
        ScrollViewReader { proxy in
            List {
                Section {
                    StoreBanner()
                    // Only where there is more than one list to choose from.
                    if modes.count > 1 { modeSwitch }
                    // One line in this card, not a card of its own: on a small screen (the
                    // iPhone Duo's cover) a second card pushed the first item off the page.
                    Button {
                        showingAssistant = true
                    } label: {
                        AssistantEntryRow(list: model.assistant.checklist)
                    }
                    .buttonStyle(.plain)
                }

                // What a refresh is doing, step by step, and each item as it is checked.
                if model.activity.isRunning || model.activity.summary != nil {
                    Section {
                        RefreshProgressCard()
                    }
                }

                // A site asking for a human check stops this list's reading. Its message
                // (the same one the list's own sections carry) is on the first screen, above
                // Tracking, so it is never below the fold.
                let checks = humanCheckMessages
                if !checks.isEmpty {
                    Section {
                        ForEach(checks, id: \.self) { message in
                            Label(message, systemImage: "hand.raised")
                                .font(.subheadline)
                                .fixedSize(horizontal: false, vertical: true)
                        }
                    }
                }

                switch mode {
                case .penny:
                    if shows("tracking") { trackingSection }
                    if shows("leads") { leadsSection }
                    if shows("possible") { possiblePenniesSection }
                case .clearance:
                    // A retailer without a penny list keeps its tracked items on this list.
                    if !modes.contains(.penny) { trackingSection }
                    ClearanceListSections(retailer: retailer, selection: $selection, refresh: refreshAll)
                }

                Section {
                    // The not-affiliated sentence is its own paragraph, so it is not lost at
                    // the end of the note.
                    VStack(alignment: .leading, spacing: 8) {
                        Text(Self.footnoteBody(retailer: retailer, mode: mode))
                        Text(Self.notAffiliated)
                    }
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .id(Anchor.footnote)
                }
            }
            .listStyle(.insetGrouped)
            .refreshable { await refreshAll() }
            #if DEBUG
            .task {
                guard !debugApplied else { return }
                debugApplied = true
                await DealsDebug.apply(to: model)
                if let item = DealsDebug.selection(in: model) { selection = item }
                await scrollForDebug(proxy)
            }
            #endif
        }
    }

    /// The human-check message of each site this list reads that has stopped: the
    /// retailer's own site, and PennyCentral where the list shows its records or reports.
    private var humanCheckMessages: [String] {
        var sites = [Site(retailer)]
        if retailer == .homeDepot || modes.contains(.penny) { sites.append(.pennyCentral) }
        #if DEBUG
        if DealsDebug.state == "blocked" { return sites.map { model.gate.message(for: $0) } }
        #endif
        return sites.filter { model.gate.isBlocked($0) }.map { model.gate.message(for: $0) }
    }

    /// Row IDs the list can be scrolled to.
    private enum Anchor {
        static let leads = "deals-leads"
        static let possible = "deals-possible"
        static let footnote = "deals-footnote"
    }

    /// Whether a section of Reported pennies is on show. Always, except in debug builds
    /// launched with `PF_DEALS_ONLY`, which leave one section standing so it can be seen above
    /// the fold.
    private func shows(_ section: String) -> Bool {
        #if DEBUG
        if let only = DealsDebug.only { return only == section }
        #endif
        return true
    }

    #if DEBUG
    /// `PF_DEALS_SCROLL` starts the list scrolled to one part, for a simulator that can't be
    /// scrolled by hand. Run twice: the list's height settles a moment after the data lands.
    private func scrollForDebug(_ proxy: ScrollViewProxy) async {
        guard let name = DealsDebug.scrollAnchor else { return }
        let target: (id: String, anchor: UnitPoint)? = switch name {
        // The rows keep their own IDs (a row whose ID changed when the one above it was
        // removed would be rebuilt), so this scrolls to the first tracked item's.
        case "tracking", "watching": model.watchlist.first { $0.retailer == retailer }.map { ($0.id, .top) }
        case "leads": (Anchor.leads, .top)
        case "possible": (Anchor.possible, .top)
        case "list": (ClearanceListSections.listAnchor, .top)
        case "nearby": (ClearanceListSections.nearbyAnchor, .top)
        // The sources line is a section footer, which a list cannot scroll to by ID. It sits
        // directly above the footnote, so the end of the list shows both.
        case "sources", "footnote": (Anchor.footnote, .bottom)
        default: nil
        }
        guard let target else { return }
        for _ in 0..<2 {
            try? await Task.sleep(for: .milliseconds(900))
            proxy.scrollTo(target.id, anchor: target.anchor)
        }
    }
    #endif

    // MARK: Tracking

    /// What a tracked item's row opens: its latest reading, with the reported penny that
    /// matches it. The match is within the item's own retailer: the community list is Home
    /// Depot's, and a Lowe's item number can equal a Home Depot SKU. Nil for an item with no
    /// reading and no report, which has no page to open yet.
    static func detailItem(for entry: WatchedItem, in model: AppModel) -> DetailItem? {
        let lead = entry.snapshot.flatMap { model.lead(matching: $0) }
            ?? model.leads.first { $0.retailer == entry.retailer && $0.sku == entry.code }
        guard entry.snapshot != nil || lead != nil else { return nil }
        return DetailItem(lead: lead, snapshot: entry.snapshot)
    }

    @ViewBuilder
    private var trackingSection: some View {
        let tracked = model.watchlist.filter { $0.retailer == retailer }
        if !tracked.isEmpty {
            Section {
                ForEach(tracked) { entry in
                    let item = Self.detailItem(for: entry, in: model)
                    Button {
                        if let item { selection = item }
                    } label: {
                        WatchRow(entry: entry)
                    }
                    .buttonStyle(.plain)
                    .disabled(item == nil)
                }
                .onDelete { offsets in
                    model.removeWatched(Set(offsets.map { tracked[$0].id }))
                }
            } header: {
                Text("Tracking")
            } footer: {
                Text("Checked again at your store a few at a time, at most every few hours, and when you tap Refresh. Swipe left on an item to stop tracking it. Its full history is in the Tracker tab.")
            }
        }
    }

    // MARK: Reported pennies

    private var sortedLeads: [(lead: PennyLead, check: ProductSnapshot?, strength: SignalStrength)] {
        model.rankedLeads.map { (lead: $0, check: model.check(for: $0), strength: model.strength(of: $0)) }
    }

    @ViewBuilder
    private var leadsSection: some View {
        Section {
            if let radar = model.radar {
                HStack(spacing: 10) {
                    ProgressView(value: Double(radar.done), total: Double(max(radar.total, 1)))
                        .frame(width: 60)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Checking reported penny \(radar.done + 1) of \(radar.total) at your store")
                            .font(.caption.weight(.semibold))
                        Text(radar.current)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 0)
                    Button("Stop") { model.stopRadar() }
                        .font(.caption)
                        .buttonStyle(.borderless)
                        .frame(minWidth: 44, minHeight: 44)
                        .accessibilityLabel("Stop checking reported pennies")
                }
            }
            LeadFilterBar()
                .id(Anchor.leads)
            if model.leadsLoading {
                HStack(spacing: 10) {
                    ProgressView()
                    Text(model.leads.isEmpty ? "Loading PennyCentral's Penny List…" : "Updating the list for these filters…")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            if let error = model.leadsError {
                Label(error, systemImage: "exclamationmark.triangle")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
            if model.leads.isEmpty {
                if !model.leadsLoading, model.leadsError == nil {
                    Text(model.leadsUpdated == nil
                         ? "No reported pennies loaded yet. Pull down to refresh."
                         : "No reported pennies match these filters. Try a longer period or a wider area.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            } else {
                ForEach(sortedLeads, id: \.lead.id) { pair in
                    Button {
                        selection = DetailItem(lead: pair.lead, snapshot: pair.check)
                    } label: {
                        LeadRow(lead: pair.lead, check: pair.check, homeState: model.selected[.homeDepot]?.state,
                                strength: pair.strength, isChecking: model.activity.isChecking(lead: pair.lead.id))
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(isSelected(lead: pair.lead) ? Color.appAccent.opacity(0.12) : nil)
                }
                if !model.isRadarRunning, model.activeStore?.number != nil {
                    Button("Check more reported pennies at my store", systemImage: "dot.radiowaves.left.and.right") {
                        model.startRadar(limit: 15, userAsked: true)
                    }
                }
            }
        } header: {
            Text("Reported pennies")
        } footer: {
            if let updated = model.leadsUpdated {
                Text(leadsFooter(updated: updated))
            }
        }
    }

    private func leadsFooter(updated: Date) -> String {
        Self.leadsFooter(shown: model.leads.count, total: model.leadsTotal, updated: updated)
    }

    /// "41 reported pennies from PennyCentral's Penny List, read 1 hour ago. ..."
    static func leadsFooter(shown: Int, total: Int?, updated: Date) -> String {
        var text: String
        if let total, total > shown {
            text = "The first \(shown) of \(total) reported pennies"
        } else {
            text = "\(shown) reported \(shown == 1 ? "penny" : "pennies")"
        }
        text += " from PennyCentral's Penny List, read \(updated.agoText). Each is an item other shoppers reported ringing up at 1¢ at a Home Depot somewhere. A reported penny is not the price at your store."
        return text
    }

    private func isSelected(lead: PennyLead) -> Bool {
        selection?.lead?.id == lead.id
    }

    // MARK: Possible pennies

    /// Items at the user's Home Depot that PennyCentral flags as possibly ringing up at 1¢.
    /// That flag is their estimate from the item's markdown history. It is kept apart from the
    /// shopper reports above and is never worded as a report, a price or a register result.
    @ViewBuilder
    private var possiblePenniesSection: some View {
        // Strongest signals first: an estimate backed by a report, a deep cut or an empty
        // shelf comes before one that stands alone.
        let flagged = model.byStrength(model.clearanceItems(for: .homeDepot).filter { $0.possiblePenny == true })
        if retailer == .homeDepot, !flagged.isEmpty {
            Section {
                Label {
                    Text("PennyCentral's estimate from each item's markdown history. Not a shopper's report and not a register scan. Strongest signals first.")
                } icon: {
                    Image(systemName: PennyVerdict.Level.possiblePenny.symbol)
                        .foregroundStyle(PennyVerdict.Level.possiblePenny.color)
                }
                .font(.footnote)
                .id(Anchor.possible)
                ForEach(flagged) { snapshot in
                    Button {
                        selection = DetailItem(lead: model.lead(matching: snapshot), snapshot: snapshot)
                    } label: {
                        ClearanceRow(snapshot: snapshot)
                    }
                    .buttonStyle(.plain)
                    .listRowBackground(selection?.snapshot?.id == snapshot.id ? Color.appAccent.opacity(0.12) : nil)
                }
            } header: {
                Text("Possible pennies at your store")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Prices marked “recorded” are PennyCentral's earlier records, not live prices. Expect some of these items to ring up at the clearance price. Only the register can show a penny, when the package UPC is scanned.")
                    if let number = model.selected[.homeDepot]?.number {
                        Link("See all possible pennies on PennyCentral",
                             destination: ClearanceFinderService.url(storeNumber: number, listing: .possiblePennies(within: nil)))
                            .font(.footnote.weight(.semibold))
                            .frame(minHeight: 44, alignment: .center)
                            .accessibilityHint("Opens pennycentral.com in your browser")
                    }
                }
            }
        }
    }

    // MARK: Footnote

    /// The one sentence that says whose app this is. Always these exact words.
    static let notAffiliated = "CentSeeker is not affiliated with, endorsed by or sponsored by The Home Depot, Lowe's or PennyCentral."

    /// The closing note for a list. What a retailer does inside its stores is said as
    /// PennyCentral's guide or shoppers say it, never as the app's own knowledge. A store may
    /// decline a sale, and the note says so. Lowe's has a bottom price, never a "penny", and
    /// no markdown schedule is given for it.
    static func footnote(retailer: Retailer, mode: DealsMode) -> String {
        footnoteBody(retailer: retailer, mode: mode) + " " + notAffiliated
    }

    /// The note without its closing not-affiliated sentence, which the list sets as a
    /// paragraph of its own.
    static func footnoteBody(retailer: Retailer, mode: DealsMode) -> String {
        switch (retailer, mode) {
        case (.homeDepot, .penny):
            "PennyCentral's guide describes a penny item as stock a store meant to remove from the floor and missed. Shoppers report that it is priced store by store and never advertised, and that the site keeps showing a normal price. A reported penny and a possible penny are signals. Neither is proof. Only the register can show a penny, when the package UPC is scanned. The barcode on a shelf tag is not the product's UPC. A store may decline to sell an item at 1¢. That is the store's call."
        case (.homeDepot, .clearance):
            "A clearance tag is known by what is printed on it, a WAS price and usually a date, not by being yellow. PennyCentral's guide says price endings no longer mean anything. The markdown stages are a rough guide to depth, not a schedule. Where Home Depot's in-store clearance listing shows only the online price, the row says so. The store's clearance price is on the shelf tag. That listing also covers nearby stores. Items it does not mark as clearance at your store are listed apart, under “At nearby stores”, and are not counted. No signal is proof. Only the register can show a penny, when the package UPC is scanned."
        case (.lowes, _):
            "Shoppers report written-off Lowe's items ringing up at exactly 2¢, the bottom price, and report that many stores will not sell them. That is the store's call. A price that only ends in .02 is ordinary clearance. Yellow tags at Lowe's can also read “New Lower Price”, which is not clearance. The register has the final say."
        }
    }

    // MARK: Refresh

    /// Reads every list for the store again and then checks the tracked items and reported
    /// pennies at it, one by one. The progress card at the top says what is being read.
    private func refreshAll() async {
        await model.refreshEverything(for: retailer)
    }
}


/// The way into the assistant from the Deals list: what it does, or the list it last made.
private struct AssistantEntryRow: View {
    var list: AssistantChecklist?

    var body: some View {
        HStack(spacing: 10) {
            Image(systemName: "sparkles")
                .font(.body)
                .foregroundStyle(.tint)
                .frame(width: 24)
                .accessibilityHidden(true)
            Text(list.map { "Your list: \($0.title)" } ?? "Ask AI what to check")
                .font(.subheadline.weight(.semibold))
                .foregroundStyle(.primary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 4)
            if let list {
                Text("\(list.items.count) item\(list.items.count == 1 ? "" : "s")")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize()
            }
            Image(systemName: "chevron.right")
                .font(.footnote.weight(.semibold))
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
        }
        .contentShape(.rect)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isButton)
        .accessibilityHint(list == nil ? "Name a kind of item and get a list to walk the store with." : "Opens your list.")
    }
}
