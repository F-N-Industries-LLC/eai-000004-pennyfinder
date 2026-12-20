import SwiftUI

/// Ask for a kind of item, or for the best things to check at a store, and get back a list
/// to walk the store with.
struct AssistantScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var text = ""
    @State private var grouping = AssistantScreen.launchGrouping
    /// Items ticked off the list in hand.
    @State private var ticked: Set<String> = []
    @State private var showingSettings = AssistantScreen.launchSettings
    @State private var hasKey = AssistantScreen.keyIsSaved()
    /// A store picked here while the phone is in another one, waiting on the user's answer.
    @State private var switching: StoresScreen.StoreSwitch?
    /// The item pages opened from the list, newest last.
    @State private var path: [DetailItem] = []
    @FocusState private var typing: Bool

    enum Grouping: String, CaseIterable, Identifiable {
        case best, aisle

        var id: String { rawValue }
        var label: String { self == .best ? "Best first" : "By aisle" }
    }

    static let standardRequest = "Best things to check here"
    static let suggestions = [standardRequest, "Tools", "Lighting", "Outdoor and garden", "Paint", "Holiday", "Storage"]

    /// What a list is and is not, under every one.
    static let honestNote = "A list is a place to start, built from what the app has read and what shoppers report. It is not a promise of a price. Only the register shows what an item rings up at, and a store may decline a penny sale."

    private static var launchGrouping: Grouping {
        #if DEBUG
        if AssistantDebug.listsByAisle { return .aisle }
        #endif
        return .best
    }

    private static var launchSettings: Bool {
        #if DEBUG
        AssistantDebug.opensSettings
        #else
        false
        #endif
    }

    private static func keyIsSaved() -> Bool {
        #if DEBUG
        if AssistantDebug.showsSavedKey { return true }
        #endif
        return APIKeyStore.hasKey
    }

    private var assistant: ShoppingAssistant { model.assistant }
    private var retailer: Retailer { model.activeRetailer }
    /// A Claude model does the choosing: there is a key, and this is not sample data.
    private var usesClaude: Bool { hasKey && !model.isDemo }

    var body: some View {
        NavigationStack(path: $path) {
            List {
                Section {
                    StoreBanner()
                    storeMenu
                }
                // Another store's lists are read when it is picked. Until they are in, a
                // list made here would be short of them.
                if model.activity.isRunning, !assistant.isWorking, assistant.checklist == nil {
                    Section {
                        RefreshProgressCard()
                    } footer: {
                        Text("A list asked for now is made from what has been read so far.")
                    }
                }
                if let list = assistant.checklist {
                    result(list)
                } else if assistant.isWorking {
                    working
                } else {
                    ask
                    if let failure = assistant.failure { failed(failure) }
                    if let reply = assistant.reply { replied(reply) }
                }
            }
            .listStyle(.insetGrouped)
            .scrollDismissesKeyboard(.interactively)
            .navigationTitle("Ask AI")
            .navigationBarTitleDisplayMode(.inline)
            .navigationDestination(for: DetailItem.self) { item in
                ProductDetailView(item: item)
            }
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Close") { dismiss() }
                }
                ToolbarItem(placement: .primaryAction) {
                    Button("Assistant settings", systemImage: "key") { showingSettings = true }
                }
            }
            .sheet(isPresented: $showingSettings, onDismiss: { hasKey = Self.keyIsSaved() }) {
                AssistantSettingsSheet()
            }
            // Another retailer's store is another set of items: the list in hand is for the
            // store it was made at, so it is put away.
            .onChange(of: model.activeStore?.id) {
                if !assistant.isWorking { assistant.clear() }
                ticked = []
            }
            .onChange(of: model.activeRetailer) {
                if !assistant.isWorking { assistant.clear() }
                ticked = []
            }
            .alert(
                switching.map { "You're at \($0.here.title)" } ?? "",
                isPresented: Binding(get: { switching != nil }, set: { if !$0 { switching = nil } }),
                presenting: switching
            ) { change in
                Button("Switch to \(change.to.title)") { model.choose(change.to) }
                Button("Stay with this store", role: .cancel) {}
            } message: { change in
                Text(StoresScreen.switchMessage(change))
            }
            #if DEBUG
            .task {
                await AssistantDebug.runLaunchHook(model: model)
                // `PF_ASSISTANT=detail` opens the first item of the list, standing in for a tap.
                if AssistantDebug.launchState == "detail", let first = assistant.checklist?.items.first {
                    path = [first.entry.detailItem]
                }
            }
            #endif
        }
    }

    // MARK: Which store

    /// The stores a list can be asked for: those found near the user, for the retailer on
    /// show. Picking one puts it in play for the whole app, as picking it in the Stores tab
    /// does, and its lists are read.
    private var stores: [Store] { Array((model.nearby[retailer] ?? []).prefix(6)) }

    @ViewBuilder
    private var storeMenu: some View {
        let stores = stores
        if stores.count > 1 {
            Menu {
                ForEach(stores) { store in
                    Button {
                        pick(store)
                    } label: {
                        if store.id == model.activeStore?.id {
                            Label(store.title, systemImage: "checkmark")
                        } else {
                            Text(store.title)
                        }
                    }
                }
            } label: {
                Label("Ask about another store", systemImage: "arrow.left.arrow.right")
            }
            // Sample data shows invented stores and lets none be chosen, as in the Stores tab.
            .disabled(assistant.isWorking || (model.isDemo && !StoresScreen.allowsSampleStoreChoice))
        }
    }

    /// The same question the Stores tab asks when the phone is in another store.
    private func pick(_ store: Store) {
        guard store.id != model.activeStore?.id else { return }
        if let here = model.storeToConfirmLeaving(for: store) {
            switching = StoresScreen.StoreSwitch(here: here, to: store)
        } else {
            model.choose(store)
        }
    }

    // MARK: Asking

    private var ask: some View {
        Section {
            // One line, so the keyboard's Return key sends the request.
            TextField("A kind of item or a brand", text: $text)
                .focused($typing)
                .submitLabel(.send)
                .onSubmit(send)
            ScrollView(.horizontal) {
                HStack(spacing: 8) {
                    ForEach(Self.suggestions, id: \.self) { suggestion in
                        Button(suggestion) {
                            text = suggestion
                            send()
                        }
                        .buttonStyle(.bordered)
                        .buttonBorderShape(.capsule)
                    }
                }
                .padding(.vertical, 2)
            }
            .scrollIndicators(.hidden)
            .listRowInsets(EdgeInsets(top: 6, leading: 16, bottom: 6, trailing: 0))
            Button(action: send) {
                // Not a `Label`: in a list row its icon takes the list's own column and the
                // tint, which left the words off centre and the icon green on the green fill.
                HStack(spacing: 7) {
                    Image(systemName: usesClaude ? "sparkles" : "list.bullet.clipboard")
                        .accessibilityHidden(true)
                    Text(usesClaude ? "Ask Claude" : "Make my list")
                }
                .font(.body.weight(.semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
            }
            .buttonStyle(.borderedProminent)
            .tint(.appFill)
            .listRowInsets(EdgeInsets(top: 10, leading: 16, bottom: 10, trailing: 16))
            if usesClaude {
                Button("Quick list without AI", systemImage: "list.bullet.clipboard") { rank() }
            } else if !model.isDemo {
                Button("Add my Anthropic key", systemImage: "key") { showingSettings = true }
            }
        } header: {
            Text("What are you looking for?")
        } footer: {
            Text(askFootnote)
        }
    }

    private var askFootnote: String {
        if model.isDemo {
            return "Sample data: the list is ranked on this phone and nothing is sent anywhere."
        }
        if usesClaude {
            return "\(AssistantModelChoice.current.name) searches what the app holds for this store and picks what to check. Your request and those item details go to Anthropic under your key."
        }
        return "Without an Anthropic key the app ranks this store's items itself, by signal strength. Add a key to have Claude search by what you mean and explain each pick."
    }

    private func send() {
        typing = false
        let wording = text.trimmingCharacters(in: .whitespacesAndNewlines)
        ticked = []
        if usesClaude || model.isDemo {
            assistant.ask(wording.isEmpty ? Self.standardRequest : wording, model: model, retailer: retailer)
        } else {
            assistant.rankOnDevice(wording.isEmpty ? Self.standardRequest : wording, model: model, retailer: retailer)
        }
    }

    private func rank() {
        typing = false
        let wording = text.trimmingCharacters(in: .whitespacesAndNewlines)
        ticked = []
        assistant.rankOnDevice(wording.isEmpty ? Self.standardRequest : wording, model: model, retailer: retailer)
    }

    // MARK: Working

    private var working: some View {
        Section {
            ForEach(assistant.steps) { step in
                AssistantStepRow(step: step)
            }
            Button("Stop", systemImage: "stop.circle", role: .cancel) { assistant.stop() }
        } header: {
            Text("Working on “\(assistant.request)”")
        } footer: {
            Text("Each step is a search of what is already on this phone, unless it says it is checking at the store.")
        }
    }

    // MARK: Answers without a list

    private func failed(_ message: String) -> some View {
        Section {
            Label(message, systemImage: "exclamationmark.triangle")
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
            if assistant.needsKey {
                Button("Open assistant settings", systemImage: "key") { showingSettings = true }
            }
            Button("Quick list without AI", systemImage: "list.bullet.clipboard") { rank() }
        } header: {
            Text("That didn't work")
        }
    }

    private func replied(_ message: String) -> some View {
        Section {
            Text(message)
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
        } header: {
            Text(assistant.request.isEmpty ? "Answer" : "“\(assistant.request)”")
        }
    }

    // MARK: The list

    @ViewBuilder
    private func result(_ list: AssistantChecklist) -> some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Text(list.title)
                    .font(.title3.weight(.bold))
                    .fixedSize(horizontal: false, vertical: true)
                if !list.summary.isEmpty {
                    Text(list.summary)
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(Self.credit(list))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .padding(.vertical, 2)
            Picker("Order", selection: $grouping) {
                ForEach(Grouping.allCases) { option in
                    Text(option.label).tag(option)
                }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
        }

        ForEach(grouping == .best ? list.byPriority : list.stops) { stop in
            Section(stop.heading) {
                ForEach(stop.items) { item in
                    AssistantItemRow(item: item, retailer: list.retailer, isTicked: ticked.contains(item.id)) {
                        if ticked.contains(item.id) { ticked.remove(item.id) } else { ticked.insert(item.id) }
                    }
                }
            }
        }

        if !list.tips.isEmpty {
            Section("For this trip") {
                ForEach(list.tips, id: \.self) { tip in
                    Label(tip, systemImage: "lightbulb")
                        .font(.subheadline)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }

        Section {
            Button("Ask something else", systemImage: "arrow.uturn.backward") {
                assistant.clear()
                ticked = []
            }
        } footer: {
            Text(Self.honestNote)
        }
    }

    /// Who made the list, how many are ticked, and what it used.
    private static func credit(_ list: AssistantChecklist) -> String {
        var parts = [list.maker.label]
        if let usage = list.usage, usage.total > 0 {
            parts.append("\(usage.total.formatted()) tokens on your Anthropic account")
        }
        return parts.joined(separator: " · ")
    }
}

/// One step of the assistant's work.
private struct AssistantStepRow: View {
    var step: ShoppingAssistant.Step

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Group {
                switch step.state {
                case .running: ProgressView().controlSize(.small)
                case .done: Image(systemName: step.symbol).foregroundStyle(.tint)
                case .failed: Image(systemName: "exclamationmark.circle").foregroundStyle(.secondary)
                }
            }
            .frame(width: 22)
            VStack(alignment: .leading, spacing: 2) {
                Text(step.text)
                    .font(.subheadline)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail = step.detail {
                    Text(detail)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .combine)
    }
}

/// One item on the list: the number to hold against the shelf tag, where it is, what the
/// app knows, and the assistant's sentence on it.
private struct AssistantItemRow: View {
    var item: AssistantChecklist.Item
    var retailer: Retailer
    var isTicked: Bool
    var toggle: () -> Void

    private var snapshot: ProductSnapshot? { item.entry.snapshot }

    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            Button(action: toggle) {
                Image(systemName: isTicked ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundStyle(isTicked ? AnyShapeStyle(.tint) : AnyShapeStyle(.secondary))
                    // The circle is drawn where it was; the area that takes the tap is 44 high.
                    .frame(width: 38, height: 44, alignment: .topLeading)
                    .contentShape(.rect)
            }
            // Its own tap, apart from the row's, which opens the item.
            .buttonStyle(.borderless)
            .accessibilityLabel(isTicked ? "Checked: \(item.entry.title)" : "Mark as checked: \(item.entry.title)")

            NavigationLink(value: item.entry.detailItem) {
                VStack(alignment: .leading, spacing: 5) {
                    Text(item.entry.title)
                        .font(.subheadline.weight(.semibold))
                        .strikethrough(isTicked)
                        .foregroundStyle(isTicked ? .secondary : .primary)
                        .fixedSize(horizontal: false, vertical: true)
                    if let number = ItemNumberChip.number(sku: item.sku, upc: snapshot?.upc, pageID: snapshot?.itemID ?? item.entry.lead?.itemID) {
                        ItemNumberChip(kind: number.kind, retailer: retailer, digits: number.digits)
                    }
                    Label(placeText, systemImage: item.place.isEstimate ? "questionmark.circle" : "mappin.and.ellipse")
                        .font(.caption.weight(item.place.spot == nil ? .regular : .semibold))
                        .foregroundStyle(item.place.spot == nil ? .secondary : .primary)
                        .labelStyle(CompactLabelStyle())
                    if let facts {
                        Text(facts)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if item.entry.strength.isWorthShowing {
                        SignalMeter(strength: item.entry.strength)
                    }
                    if !item.reason.isEmpty {
                        Text(item.reason)
                            .font(.footnote)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    if !item.action.isEmpty {
                        Label(item.action, systemImage: "arrow.turn.down.right")
                            .font(.footnote.weight(.medium))
                            .labelStyle(CompactLabelStyle())
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
            }
        }
        .padding(.vertical, 2)
    }

    private var placeText: String {
        if let text = item.place.text { return text }
        return "Place not known"
    }

    /// Price, markdown and stock in one line, from the app's own reading.
    private var facts: String? {
        guard let snapshot else {
            return item.entry.lead == nil ? nil : "Not checked at your store yet"
        }
        var parts: [String] = []
        if let price = snapshot.knownPriceCents {
            parts.append(Money.priceText(price, retailer: retailer))
            if let was = snapshot.markdownWasCents { parts.append("was \(Money.string(was))") }
            if let off = snapshot.percentOff { parts.append("\(off)% off") }
        }
        if let stock = snapshot.stock {
            parts.append(stock == 0 ? "0 on hand" : "\(stock) here")
        } else if let note = snapshot.stockNote?.nilIfBlank {
            parts.append(note)
        }
        if item.checkedLive {
            parts.append("checked just now")
        } else {
            parts.append("read \(snapshot.fetchedAt.agoText)")
        }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}
