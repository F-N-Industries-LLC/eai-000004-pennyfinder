import SwiftUI

/// The filters for Reported pennies: the same ones the list's own page offers (how recent, sort order,
/// state and city, search), plus "near me" shortcuts that follow the user's store.
struct LeadFilterBar: View {
    @Environment(AppModel.self) private var model
    @State private var searchText = ""
    @FocusState private var searching: Bool

    private var filter: LeadFilter { model.leadFilter }
    private var home: Store? { model.selected[.homeDepot] }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    windowMenu
                    sortMenu
                    areaMenu
                    if !filter.isDefault {
                        Button("Reset") {
                            searchText = ""
                            model.setLeadFilter(LeadFilter())
                        }
                        .font(.subheadline)
                        .frame(minHeight: 44)
                    }
                }
            }
            .scrollIndicators(.hidden)

            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass")
                    .foregroundStyle(.secondary)
                    .accessibilityHidden(true)
                TextField("Search SKU, brand or item", text: $searchText)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                    .submitLabel(.search)
                    .focused($searching)
                    .onSubmit { applySearch() }
                if !searchText.isEmpty {
                    Button("Clear search", systemImage: "xmark.circle.fill") {
                        searchText = ""
                        applySearch()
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
        }
        // Each control in the row takes its own taps instead of the whole list row.
        .buttonStyle(.borderless)
        .onAppear { searchText = filter.search }
        .onChange(of: filter.search) { _, text in
            if !searching { searchText = text }
        }
    }

    private func update(_ change: (inout LeadFilter) -> Void) {
        var next = filter
        change(&next)
        model.setLeadFilter(next)
    }

    private func applySearch() {
        update { $0.search = searchText.trimmingCharacters(in: .whitespacesAndNewlines) }
    }

    private func chip(_ title: String, symbol: String, active: Bool) -> some View {
        DealsFilterChip(title: title, symbol: symbol, active: active)
    }

    // MARK: How recent

    private var windowMenu: some View {
        Menu {
            Picker("Reported within", selection: Binding(
                get: { filter.window },
                set: { window in update { $0.window = window } }
            )) {
                ForEach(LeadFilter.Window.allCases) { window in
                    Text(window.label).tag(window)
                }
            }
        } label: {
            chip(filter.window.label, symbol: "calendar", active: filter.window != .month)
        }
        .buttonStyle(.plain)
    }

    // MARK: Order

    private var sortMenu: some View {
        Menu {
            Picker("Sort", selection: Binding(
                get: { filter.sort },
                set: { sort in update { $0.sort = sort } }
            )) {
                ForEach(LeadFilter.Sort.allCases) { sort in
                    Text(sort.label).tag(sort)
                }
            }
        } label: {
            chip(filter.sort.label, symbol: "arrow.up.arrow.down", active: filter.sort != .newest)
        }
        .buttonStyle(.plain)
    }

    // MARK: Where

    private var areaTitle: String {
        let place = model.leadPlace
        switch filter.area {
        case .everywhere:
            return "Everywhere"
        case .myState:
            return place.state.map { "Near me: \($0)" } ?? "My state"
        case .myCity:
            if let city = place.city, let state = place.state { return "Near me: \(city), \(state)" }
            return "My city"
        case .chosen:
            guard let state = place.state else { return "Everywhere" }
            return place.city.map { "\($0), \(state)" } ?? (USStates.name(for: state) ?? state)
        }
    }

    private var areaMenu: some View {
        let place = model.leadPlace
        return Menu {
            choice("Everywhere", selected: filter.area == .everywhere) {
                update { $0.area = .everywhere }
            }
            if let home, !home.state.isEmpty {
                Section("Near me") {
                    choice("My state (\(USStates.name(for: home.state) ?? home.state))", selected: filter.area == .myState) {
                        update { $0.area = .myState }
                    }
                    if !home.city.isEmpty {
                        choice("My city (\(home.city), \(home.state))", selected: filter.area == .myCity) {
                            update { $0.area = .myCity }
                        }
                    }
                }
            }
            Menu("Another state") {
                ForEach(USStates.names.sorted { $0.value < $1.value }, id: \.key) { code, name in
                    choice(name, selected: filter.area == .chosen && filter.state == code) {
                        update {
                            $0.area = .chosen
                            $0.state = code
                            $0.city = nil
                        }
                    }
                }
            }
            // The list names the cities that have reports once a state is in force.
            if let state = place.state, !model.leadCities.isEmpty {
                Menu("City in \(state)") {
                    choice("All cities", selected: place.city == nil) {
                        update {
                            $0.area = .chosen
                            $0.state = state
                            $0.city = nil
                        }
                    }
                    ForEach(model.leadCities, id: \.self) { city in
                        choice(city, selected: place.city == city) {
                            update {
                                $0.area = .chosen
                                $0.state = state
                                $0.city = city
                            }
                        }
                    }
                }
            }
        } label: {
            chip(areaTitle, symbol: "mappin.and.ellipse", active: filter.area != .everywhere)
        }
        .buttonStyle(.plain)
    }

    @ViewBuilder
    private func choice(_ title: String, selected: Bool, action: @escaping () -> Void) -> some View {
        if selected {
            Button(title, systemImage: "checkmark", action: action)
        } else {
            Button(title, action: action)
        }
    }
}

/// The capsule a filter is drawn as, shared by the penny-list and clearance filter bars.
///
/// A menu chip carries a chevron; a toggle chip (`isMenu` false) shows a checkmark while on.
/// The capsule is drawn small, inside a 44-point-high tap area.
struct DealsFilterChip: View {
    var title: String
    var symbol: String
    /// The filter is narrowing the list (or, for a toggle, is on).
    var active: Bool
    var isMenu = true

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: !isMenu && active ? "checkmark" : symbol)
            Text(title)
            if isMenu {
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.semibold))
            }
        }
        .font(.subheadline.weight(active ? .semibold : .regular))
        .lineLimit(1)
        .padding(.horizontal, 10)
        .padding(.vertical, 6)
        // Quiet until it narrows the list; then it takes the tint, with heavier type so the
        // difference does not rest on color alone.
        .foregroundStyle(active ? AnyShapeStyle(.tint) : AnyShapeStyle(Color.primary))
        .background(active ? AnyShapeStyle(.tint.opacity(0.14)) : AnyShapeStyle(Color.primary.opacity(0.07)), in: .capsule)
        .frame(minHeight: 44)
        .contentShape(.rect)
    }
}
