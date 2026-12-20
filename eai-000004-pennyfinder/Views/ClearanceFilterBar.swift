import SwiftUI

/// The Clearance list's filters, in the same chip style as the penny-list filters.
///
/// Everything here narrows or reorders what was already read; nothing is asked of any site.
/// A chip only appears when the items give it something to do: no category chip when no item
/// has a category, no source chip when everything came from one source, and the
/// "Possible penny" chip only for Home Depot and only when something is flagged.
struct ClearanceFilterBar: View {
    @Environment(AppModel.self) private var model
    var retailer: Retailer
    /// Every item known for the store, before filtering.
    var items: [ProductSnapshot]
    /// How many of them pass the filters, for the count line.
    var shownCount: Int

    @State private var searchText = ""
    @FocusState private var searching: Bool

    private var filter: ClearanceFilter { model.clearance.filter(for: retailer) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    sortMenu
                    depthMenu
                    priceMenu
                    if showsCategory { categoryMenu }
                    toggleChip("In stock", symbol: "shippingbox", isOn: filter.inStockOnly,
                               hint: "Shows only items with stock at your store") {
                        update { $0.inStockOnly.toggle() }
                    }
                    if showsPossiblePenny {
                        toggleChip("Possible penny", symbol: "questionmark.circle", isOn: filter.possiblePennyOnly,
                                   hint: "Shows only items PennyCentral flags as a possible penny. That is their estimate.") {
                            update { $0.possiblePennyOnly.toggle() }
                        }
                    }
                    if showsSource { sourceMenu }
                    freshnessMenu
                }
            }
            .scrollIndicators(.hidden)
            #if DEBUG
            // `PF_CLEARANCE_CHIPS=end` starts the row at its far end, to check the last chips.
            .defaultScrollAnchor(DealsDebug.chipsAtEnd ? .trailing : .leading)
            #endif

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("Search clearance", text: $searchText, prompt: Text("SKU, UPC, brand or words"))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .focused($searching)
                    .onSubmit { searching = false }
                if !searchText.isEmpty {
                    Button("Clear search", systemImage: "xmark.circle.fill") {
                        searchText = ""
                    }
                    .labelStyle(.iconOnly)
                    .foregroundStyle(.secondary)
                    // A full-size tap area that does not make the field taller.
                    .padding(12)
                    .contentShape(.rect)
                    .padding(-12)
                }
            }
            .font(.subheadline)
            .padding(.horizontal, 10)
            .padding(.vertical, 8)
            .background(.quaternary.opacity(0.6), in: .rect(cornerRadius: 10))

            HStack(alignment: .firstTextBaseline) {
                Text(countLine)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .monospacedDigit()
                Spacer(minLength: 8)
                if !filter.isDefault {
                    Button("Reset filters") {
                        searchText = ""
                        model.clearance.setFilter(ClearanceFilter(), for: retailer)
                    }
                    .font(.footnote.weight(.semibold))
                    // A full-height tap area that does not make the line itself taller.
                    .padding(.vertical, 13)
                    .contentShape(.rect)
                    .padding(.vertical, -13)
                }
            }
            .padding(.top, 8)
        }
        // Each control in the row takes its own taps instead of the whole list row.
        .buttonStyle(.borderless)
        .onAppear { searchText = filter.search }
        // The search is applied as it is typed: it only filters what is already on the phone.
        .onChange(of: searchText) { _, text in
            if text != filter.search { update { $0.search = text } }
        }
        .onChange(of: filter.search) { _, text in
            if text != searchText { searchText = text }
        }
    }

    private func update(_ change: (inout ClearanceFilter) -> Void) {
        var next = filter
        change(&next)
        model.clearance.setFilter(next, for: retailer)
    }

    /// "37 items", or "14 of 37 items" when the filters hide some. When a markdown or price
    /// filter leaves out items only because Home Depot does not show their clearance price,
    /// the line says how many: they have no known markdown to filter on.
    private var countLine: String {
        let total = items.count
        let noun = "item\(total == 1 ? "" : "s")"
        var line = shownCount < total ? "\(shownCount) of \(total) \(noun)" : "\(total) \(noun)"
        let leftOut = filter.hiddenPriceLeftOut(of: items)
        if leftOut > 0 {
            line += ". \(leftOut) with no clearance price shown \(leftOut == 1 ? "is" : "are") left out."
        }
        return line
    }

    // MARK: What the items offer

    private var categories: [String] {
        var found = ClearanceStore.categories(in: items)
        // A category chosen earlier stays in the menu even if nothing carries it now.
        if let chosen = filter.category, !found.contains(chosen) { found.append(chosen) }
        return found
    }

    private var showsCategory: Bool { !categories.isEmpty }

    private var showsPossiblePenny: Bool {
        // A filter that is on always has its chip, so it can be seen and turned off.
        if filter.possiblePennyOnly { return true }
        return retailer == .homeDepot && items.contains { $0.possiblePenny == true }
    }

    private var showsSource: Bool {
        if filter.source != .all { return true }
        return items.contains(where: \.isThirdPartyRecord) && items.contains { !$0.isThirdPartyRecord }
    }

    // MARK: Chips

    private func toggleChip(_ title: String, symbol: String, isOn: Bool, hint: String,
                            action: @escaping () -> Void) -> some View {
        Button(action: action) {
            DealsFilterChip(title: title, symbol: symbol, active: isOn, isMenu: false)
        }
        .buttonStyle(.plain)
        .accessibilityLabel(title)
        .accessibilityValue(isOn ? "On" : "Off")
        .accessibilityHint(hint)
        .accessibilityAddTraits(isOn ? .isSelected : [])
    }

    private var sortMenu: some View {
        Menu {
            Picker("Sort", selection: Binding(
                get: { filter.sort },
                set: { sort in update { $0.sort = sort } }
            )) {
                ForEach(ClearanceFilter.Sort.allCases) { sort in
                    Text(sort.label).tag(sort)
                }
            }
        } label: {
            // The default order needs no words; any other is named on the chip.
            DealsFilterChip(title: filter.sort == .biggestMarkdown ? "Sort" : filter.sort.label,
                            symbol: "arrow.up.arrow.down", active: filter.sort != .biggestMarkdown)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Sort: \(filter.sort.label)")
    }

    private var depthMenu: some View {
        Menu {
            Picker("Markdown depth", selection: Binding(
                get: { filter.depth },
                set: { depth in update { $0.depth = depth } }
            )) {
                ForEach(ClearanceFilter.Depth.allCases) { depth in
                    Text(depth.label).tag(depth)
                }
            }
        } label: {
            DealsFilterChip(title: filter.depth.shortLabel, symbol: "percent", active: filter.depth != .any)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Markdown depth: \(filter.depth.label)")
    }

    private var priceMenu: some View {
        Menu {
            Picker("Price", selection: Binding(
                get: { filter.priceCap },
                set: { cap in update { $0.priceCap = cap } }
            )) {
                ForEach(ClearanceFilter.PriceCap.allCases) { cap in
                    Text(cap.label).tag(cap)
                }
            }
        } label: {
            DealsFilterChip(title: filter.priceCap.label, symbol: "dollarsign.circle", active: filter.priceCap != .any)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Price: \(filter.priceCap.label)")
    }

    private var categoryMenu: some View {
        Menu {
            Picker("Category", selection: Binding(
                get: { filter.category },
                set: { category in update { $0.category = category } }
            )) {
                Text("All categories").tag(String?.none)
                ForEach(categories, id: \.self) { category in
                    Text(category).tag(String?.some(category))
                }
            }
        } label: {
            DealsFilterChip(title: filter.category ?? "Category", symbol: "square.grid.2x2", active: filter.category != nil)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Category: \(filter.category ?? "All categories")")
    }

    private var sourceMenu: some View {
        Menu {
            Picker("Source", selection: Binding(
                get: { filter.source },
                set: { source in update { $0.source = source } }
            )) {
                ForEach(ClearanceFilter.Source.allCases) { source in
                    Text(source.label(for: retailer)).tag(source)
                }
            }
        } label: {
            DealsFilterChip(title: filter.source.label(for: retailer), symbol: "tray.2", active: filter.source != .all)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Source: \(filter.source.label(for: retailer))")
    }

    private var freshnessMenu: some View {
        Menu {
            Picker("Data age", selection: Binding(
                get: { filter.freshness },
                set: { freshness in update { $0.freshness = freshness } }
            )) {
                ForEach(ClearanceFilter.Freshness.allCases) { freshness in
                    Text(freshness.label).tag(freshness)
                }
            }
        } label: {
            DealsFilterChip(title: filter.freshness.shortLabel, symbol: "clock", active: filter.freshness != .any)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Data age: \(filter.freshness.label)")
    }
}
