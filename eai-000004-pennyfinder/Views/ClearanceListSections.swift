import SwiftUI

/// The Clearance list for one retailer's store, as the sections of a `List`: the filters,
/// what is being read and what failed, the items (grouped by aisle when sorted that way), a
/// footer naming the sources and when each was last read successfully, and, apart from all
/// of that, the items Home Depot's listing shows only because a nearby store has them.
///
/// Every source stands on its own. A source that failed gets a row saying so, and the items
/// the other sources returned stay on show.
struct ClearanceListSections: View {
    @Environment(AppModel.self) private var model
    var retailer: Retailer
    @Binding var selection: DetailItem?
    /// Reads every source again (the same action as the toolbar button).
    var refresh: () async -> Void

    /// Row IDs the screen can scroll to.
    static let listAnchor = "clearance-list"
    static let nearbyAnchor = "clearance-nearby"

    var body: some View {
        let status = status
        let all = status.items
        let filter = model.clearance.filter(for: retailer)
        let shown = filter.apply(to: all, strength: { model.strength(of: $0).score })
        let nearby = filter.applyToNearby(status.nearby)
        // The sources line closes the whole list: under the nearby section when there is one.
        let footerOnList = nearby.isEmpty

        if !all.isEmpty || status.hasRows {
            Section {
                if !all.isEmpty {
                    ClearanceFilterBar(retailer: retailer, items: all, shownCount: shown.count)
                        .id(Self.listAnchor)
                }
                statusRows(status, haveItems: !all.isEmpty)
            } header: {
                Text("Clearance at your store")
            }
        }

        if all.isEmpty {
            if !status.loading {
                Section {
                    emptyState(status)
                } footer: {
                    if footerOnList { sourcesFooter(status) }
                }
            }
        } else if shown.isEmpty {
            Section {
                ContentUnavailableView {
                    Label("No items match", systemImage: "line.3.horizontal.decrease.circle")
                } description: {
                    Text(all.count == 1
                         ? "The filters hide the one item read for your store."
                         : "The filters hide all \(all.count) items read for your store.")
                        .font(.subheadline)
                } actions: {
                    Button("Reset filters") {
                        model.clearance.setFilter(ClearanceFilter(), for: retailer)
                    }
                    .buttonStyle(.bordered)
                }
            } footer: {
                if footerOnList { sourcesFooter(status) }
            }
        } else if filter.sort == .aisle {
            let groups = Self.aisleGroups(shown)
            ForEach(groups) { group in
                Section {
                    rows(group.items)
                } header: {
                    Text(group.title)
                } footer: {
                    if group.id == groups.last?.id, footerOnList { sourcesFooter(status) }
                }
                // A trip list is many short sections; keep them close together.
                .listSectionSpacing(.compact)
            }
        } else {
            Section {
                rows(shown)
            } footer: {
                if footerOnList { sourcesFooter(status) }
            }
        }

        nearbySection(nearby, status: status)
    }

    // MARK: At nearby stores

    /// Items on Home Depot's in-store clearance listing that nothing says are marked down at
    /// the user's store. They are never among the items above or in their count. Only the
    /// search and category filters apply: the rest are about this store's price and stock.
    @ViewBuilder
    private func nearbySection(_ items: [ProductSnapshot], status: Status) -> some View {
        if !items.isEmpty {
            Section {
                Label {
                    Text("\(retailer.shortName)'s in-store clearance listing also covers nearby stores. It does not mark \(items.count == 1 ? "this item" : "these \(items.count) items") as clearance at your store, so \(items.count == 1 ? "it is" : "they are") not counted above.")
                } icon: {
                    Image(systemName: "mappin.and.ellipse")
                        .foregroundStyle(.secondary)
                }
                .font(.footnote)
                .id(Self.nearbyAnchor)
                rows(items)
            } header: {
                Text("At nearby stores")
            } footer: {
                sourcesFooter(status)
            }
        }
    }

    // MARK: Rows

    private func rows(_ items: [ProductSnapshot]) -> some View {
        ForEach(items) { snapshot in
            Button {
                selection = DetailItem(lead: model.lead(matching: snapshot), snapshot: snapshot)
            } label: {
                ClearanceRow(snapshot: snapshot)
            }
            .buttonStyle(.plain)
            .listRowBackground(selection?.snapshot?.id == snapshot.id ? Color.appAccent.opacity(0.12) : nil)
        }
    }

    /// One stretch of the walk through the store.
    struct AisleGroup: Identifiable {
        var id: String
        var title: String
        var items: [ProductSnapshot]
    }

    /// Gathers items already in walk order under their aisles, in the order the aisles first
    /// appear. Items with no shelf location come last, under their own heading.
    ///
    /// The sources do not write aisles alike ("07" on one, "7" on another), and the walk order
    /// treats those as one aisle, so they are one group here too. Every group has its own ID
    /// however the items arrive: the list is keyed on it.
    static func aisleGroups(_ items: [ProductSnapshot]) -> [AisleGroup] {
        var groups: [AisleGroup] = []
        var position: [String: Int] = [:]
        var unplaced: [ProductSnapshot] = []
        for item in items {
            guard let aisle = item.aisle?.nilIfBlank else {
                unplaced.append(item)
                continue
            }
            let key = Int(aisle).map(String.init) ?? aisle.uppercased()
            if let at = position[key] {
                groups[at].items.append(item)
            } else {
                position[key] = groups.count
                groups.append(AisleGroup(id: "aisle-\(key)", title: "Aisle \(aisle)", items: [item]))
            }
        }
        if !unplaced.isEmpty {
            groups.append(AisleGroup(id: "no-aisle", title: "No aisle listed", items: unplaced))
        }
        return groups
    }

    // MARK: What is being read, and what failed

    /// Everything the list shows besides the filters, gathered in one place so a debug build
    /// can stand in states the sample data does not contain.
    struct Status {
        var items: [ProductSnapshot] = []
        /// Items only a nearby store has, kept apart from `items`.
        var nearby: [ProductSnapshot] = []
        var store: Store?
        var loading = false
        /// The retailer's markdown listing, its clearance listing, and PennyCentral's records.
        var listingError: String?
        var siteError: String?
        var recordsError: String?
        /// That failure was of the Finder's possible-penny view alone; its on-hand records
        /// were read in the same try.
        var recordsErrorIsPartial = false
        var notes: [String] = []
        /// When the markdown listing was last read successfully.
        var listingRead: Date?
        /// When the retailer's clearance listing, and PennyCentral's records, were last read
        /// successfully. A reading that fails leaves these, and the items held, as they were.
        var siteRead: Date?
        var recordsRead: Date?
        /// Items held from the retailer's clearance listing.
        var siteHeld = 0
        var recordsHeld = 0
        var recordsTotal: Int?

        var hasRows: Bool {
            loading || hasFailure || !notes.isEmpty
        }

        var hasFailure: Bool {
            listingError != nil || siteError != nil || recordsError != nil
        }

        /// No source has ever been read successfully for the store.
        var neverRead: Bool {
            listingRead == nil && siteRead == nil && recordsRead == nil
        }
    }

    private var status: Status {
        var status = Status()
        let store = model.selected[retailer]
        status.store = store
        status.items = model.clearanceItems(for: retailer)
        status.loading = model.clearanceLoading(for: retailer)
        status.listingError = model.dealsError[retailer]
        status.siteError = model.clearance.siteError(for: retailer, storeNumber: store?.number)
        status.recordsError = retailer == .homeDepot ? model.clearance.recordsError(storeNumber: store?.number) : nil
        status.recordsErrorIsPartial = retailer == .homeDepot && model.clearance.recordsErrorIsPartial(storeNumber: store?.number)
        var listing: [ProductSnapshot] = []
        if let deals = model.deals[retailer], StoreIdentity.same(deals.storeNumber, store?.number) {
            status.listingRead = deals.updated
            listing = deals.items
        }
        status.nearby = model.clearance.nearbyItems(for: retailer, storeNumber: store?.number, listing: listing)
        if let state = model.clearance.states[retailer], StoreIdentity.same(state.storeNumber, store?.number) {
            status.notes = state.notes
            status.siteRead = state.siteRead
            status.recordsRead = state.recordsRead
            status.siteHeld = state.siteItems.count
            status.recordsHeld = state.records.count
            status.recordsTotal = state.recordsTotal
        }
        #if DEBUG
        switch DealsDebug.state {
        case "loading":
            status.loading = true
        case "errors":
            status.listingError = DealsDebug.sampleError
            status.siteError = DealsDebug.sampleError
            if retailer == .homeDepot {
                status.recordsError = DealsDebug.sampleError
                status.notes = [DealsDebug.sampleNote]
            }
        case "partial":
            // The Finder's possible-penny view met a human check; its on-hand records were read.
            if retailer == .homeDepot {
                status.recordsError = ClearanceStore.possiblePennyViewFailed(keptFromBefore: true) + " "
                    + (ScrapeError.blocked("PennyCentral").errorDescription ?? "")
                status.recordsErrorIsPartial = true
            }
        case "failed":
            // Every source failed and nothing is held, as on a first launch with no signal.
            status.items = []
            status.nearby = []
            status.listingError = DealsDebug.sampleError
            status.siteError = DealsDebug.sampleError
            if retailer == .homeDepot { status.recordsError = DealsDebug.sampleError }
            status.listingRead = nil
            status.siteRead = nil
            status.recordsRead = nil
            status.siteHeld = 0
            status.recordsHeld = 0
        case "unread":
            status.items = []
            status.nearby = []
            status.listingRead = nil
            status.siteRead = nil
            status.recordsRead = nil
            status.siteHeld = 0
            status.recordsHeld = 0
        case "nostore":
            status.items = []
            status.nearby = []
            status.store?.number = nil
            status.listingRead = nil
            status.siteRead = nil
            status.recordsRead = nil
            status.siteHeld = 0
            status.recordsHeld = 0
        case "legacy":
            // A file saved before reading times were kept for each source: items, no times.
            status.siteRead = nil
            status.recordsRead = nil
        default:
            break
        }
        #endif
        return status
    }

    @ViewBuilder
    private func statusRows(_ status: Status, haveItems: Bool) -> some View {
        if status.loading {
            HStack(spacing: 10) {
                ProgressView()
                Text("Reading clearance for your \(retailer.shortName)…")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            }
        }
        if let error = status.listingError {
            failureRow("Couldn't read \(retailerPossessive) markdown listing", detail: error)
        }
        if let error = status.siteError {
            failureRow("Couldn't read \(retailerPossessive) clearance listing", detail: error)
        }
        if let error = status.recordsError {
            failureRow(status.recordsErrorIsPartial ? "Couldn't read PennyCentral's possible pennies" : "Couldn't read PennyCentral's records", detail: error)
        }
        // Keyed by position: two readings can leave the same note.
        ForEach(Array(status.notes.enumerated()), id: \.offset) { entry in
            Label(entry.element, systemImage: "info.circle")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    /// "Home Depot's", and "Lowe's" rather than "Lowe's's".
    private var retailerPossessive: String {
        let name = retailer.shortName
        return name.hasSuffix("'s") ? name : name + "'s"
    }

    private func failureRow(_ title: String, detail: String) -> some View {
        Label {
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .font(.footnote.weight(.semibold))
                Text(detail)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: "exclamationmark.triangle")
                .foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    // MARK: Nothing to list

    @ViewBuilder
    private func emptyState(_ status: Status) -> some View {
        if let store = status.store {
            if store.number == nil {
                ContentUnavailableView {
                    Label("Store not matched yet", systemImage: "mappin.slash")
                } description: {
                    Text("Clearance shows here once \(store.title) is matched to its store number. You can also pick a store in the Stores tab.")
                        .font(.subheadline)
                }
            } else if status.hasFailure {
                // The last reading failed (the rows above say how). That is not the same as
                // the store having nothing marked down, so it is not worded that way.
                ContentUnavailableView {
                    Label("Couldn't read clearance", systemImage: "exclamationmark.triangle")
                } description: {
                    Text("Clearance for \(store.title) could not be read just now, so there is nothing to list.")
                        .font(.subheadline)
                } actions: {
                    Button("Try again") { Task { await refresh() } }
                        .buttonStyle(.bordered)
                }
            } else if status.neverRead {
                ContentUnavailableView {
                    Label("Nothing read yet", systemImage: "tag")
                } description: {
                    Text("Clearance for \(store.title) has not been read yet.")
                        .font(.subheadline)
                } actions: {
                    Button("Read clearance now") { Task { await refresh() } }
                        .buttonStyle(.bordered)
                }
            } else {
                ContentUnavailableView {
                    Label("No clearance found", systemImage: "tag")
                } description: {
                    Text("The last reading listed nothing marked down at \(store.title).")
                        .font(.subheadline)
                } actions: {
                    Button("Read again") { Task { await refresh() } }
                        .buttonStyle(.bordered)
                }
            }
        } else {
            ContentUnavailableView {
                Label("No store yet", systemImage: "mappin.slash")
            } description: {
                Text("Clearance is listed store by store. Turn on location or pick a store in the Stores tab.")
                        .font(.subheadline)
            }
        }
    }

    // MARK: Sources

    @ViewBuilder
    private func sourcesFooter(_ status: Status) -> some View {
        let lines = sourceLines(status)
        if !lines.isEmpty {
            VStack(alignment: .leading, spacing: 6) {
                ForEach(lines, id: \.self) { line in
                    Text(line)
                }
                if retailer == .homeDepot, status.recordsHeld > 0, let number = status.store?.number {
                    Text("PennyCentral records are someone else's earlier readings, not live prices. CentSeeker reads only the first page of each view.")
                    Link("See the full list on PennyCentral", destination: ClearanceFinderService.url(storeNumber: number))
                        .font(.footnote.weight(.semibold))
                        .frame(minHeight: 44, alignment: .center)
                        .accessibilityHint("Opens pennycentral.com in your browser")
                }
            }
        }
    }

    /// Which sources the list draws on and when each was last read.
    ///
    /// Every time given is that of a reading that worked (`ClearanceState.siteRead` and
    /// `recordsRead`), so it is the true age of what is listed. When a later try failed, the
    /// line says so and still gives the time of the reading the items came from. A source
    /// with items and no time (a file saved before the times were kept) is called an earlier
    /// reading, not dated.
    private func sourceLines(_ status: Status) -> [String] {
        var lines: [String] = []
        let host = retailer.host.hasPrefix("www.") ? String(retailer.host.dropFirst(4)) : retailer.host
        switch (status.listingRead, status.siteRead) {
        case let (listing?, clearance?):
            if listing.agoText == clearance.agoText {
                lines.append("Markdown and clearance listings from \(host), read \(listing.agoText).")
            } else {
                lines.append("From \(host): markdown listing read \(listing.agoText), clearance listing read \(clearance.agoText).")
            }
        case let (listing?, nil):
            lines.append("Markdown listing from \(host), read \(listing.agoText).")
        case let (nil, clearance?):
            lines.append("Clearance listing from \(host), read \(clearance.agoText).")
        case (nil, nil):
            break
        }
        if status.listingError != nil, let read = status.listingRead {
            lines.append("The latest try to read the markdown listing failed, so its items are from the reading \(read.agoText).")
        }
        let held = "\(status.siteHeld) item\(status.siteHeld == 1 ? "" : "s")"
        if status.siteError != nil {
            if let read = status.siteRead {
                lines.append("The latest try to read the clearance listing failed, so its items are from the reading \(read.agoText).")
            } else if status.siteHeld > 0 {
                lines.append("Clearance listing from \(host): the latest try failed, and its \(held) \(status.siteHeld == 1 ? "is" : "are") from an earlier reading.")
            }
        } else if status.siteRead == nil, status.siteHeld > 0 {
            lines.append("Clearance listing from \(host): \(held) from an earlier reading.")
        }
        guard retailer == .homeDepot else { return lines }
        if !model.clearance.usesRecords {
            lines.append("PennyCentral records are turned off.")
        } else if status.recordsHeld > 0 {
            var line = "PennyCentral Clearance Finder: "
            if let total = status.recordsTotal, total > status.recordsHeld {
                line += "the first \(status.recordsHeld) of \(total) records for your store"
            } else {
                line += "\(status.recordsHeld) record\(status.recordsHeld == 1 ? "" : "s") for your store"
            }
            if let read = status.recordsRead {
                line += ", read \(read.agoText)"
                // A reading whose possible-penny view failed still read the records, so it
                // is not called a failed try.
                if status.recordsError != nil {
                    line += status.recordsErrorIsPartial ? " (the possible-penny view was not read then)" : " (the latest try failed)"
                }
            } else {
                line += status.recordsError != nil ? ", from an earlier reading (the latest try failed)" : ", from an earlier reading"
            }
            lines.append(line + ".")
        } else if status.recordsRead != nil, status.recordsError == nil {
            lines.append("PennyCentral has no records for this store.")
        }
        return lines
    }
}
