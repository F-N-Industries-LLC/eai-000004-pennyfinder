import SwiftUI

/// The item a register result is being logged for.
struct RegisterSubject: Hashable, Identifiable {
    var retailer: Retailer
    /// The watch-list ID when the item is tracked; the result then joins its price history.
    var trackedID: String?
    var title: String
    var sku: String?
    var upc: String?
    /// The number in the item's page address, kept with the result so a listing item (which
    /// has no SKU or UPC) can be matched back to it.
    var pageID: String?
    /// The clearance price last seen for the store (the page's marked-down price, else the
    /// shelf tag's), used to prefill "rang up at a clearance price". Nil when none is known.
    var clearanceCents: Int?
    /// The regular (WAS) price, used to prefill "rang up at full price".
    var regularCents: Int?

    var id: String { "\(retailer.rawValue)|\(trackedID ?? sku ?? upc ?? pageID ?? title)" }

    init(retailer: Retailer, trackedID: String? = nil, title: String, sku: String? = nil, upc: String? = nil,
         pageID: String? = nil, clearanceCents: Int? = nil, regularCents: Int? = nil) {
        self.retailer = retailer
        self.trackedID = trackedID
        self.title = title
        self.sku = sku
        self.upc = upc
        self.pageID = pageID
        self.clearanceCents = clearanceCents
        self.regularCents = regularCents
    }
}

/// Logs what happened when an item was taken to a register, then says what the result teaches.
struct RegisterOutcomeSheet: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var subject: RegisterSubject
    /// The page's key in `DetailPageMemory`, so what is typed survives a change of layout.
    var memoryKey: String?

    /// Nothing is chosen to begin with, so a result is never logged by accident.
    @State private var result: RegisterOutcome.Result?
    @State private var paid = ""
    /// The user typed a price, so changing the result no longer replaces it.
    @State private var paidEdited = false
    @State private var bought = 1
    /// The user set the count, so changing the result no longer replaces it.
    @State private var boughtEdited = false
    @State private var leftBehind: Int?
    @State private var place: FoundPlace?
    @State private var note = ""
    @State private var date = Date.now
    @State private var saved: RegisterOutcome?
    @FocusState private var focus: Field?

    private enum Field { case paid, note }

    init(subject: RegisterSubject, memoryKey: String? = nil) {
        self.subject = subject
        self.memoryKey = memoryKey
        #if DEBUG
        // `PF_REGISTER_RESULT=<result>` opens the form with that result chosen (for screenshots).
        // Once only: a sheet put back after a change of layout must show what it kept instead.
        if !DetailLaunch.presetDone, let name = ProcessInfo.processInfo.environment["PF_REGISTER_RESULT"],
           let preset = RegisterOutcome.Result(rawValue: name) {
            DetailLaunch.presetDone = true
            _result = State(initialValue: preset)
            _paid = State(initialValue: Self.prefill(for: preset, subject: subject))
            _bought = State(initialValue: Self.usualCount(for: preset))
            // `PF_REGISTER_PAID=<text>` puts that text in the price field as if it had been typed.
            if let typed = ProcessInfo.processInfo.environment["PF_REGISTER_PAID"] {
                _paid = State(initialValue: typed)
                _paidEdited = State(initialValue: true)
            }
        }
        // `PF_DETAIL_SHEET=register-saved` opens the sheet on its "saved" page. Nothing is logged.
        if DetailLaunchOptions.current.sheet == .registerSaved {
            _saved = State(initialValue: RegisterOutcome(
                retailer: subject.retailer, itemID: subject.trackedID, title: subject.title, sku: subject.sku,
                upc: subject.upc, result: .penny, paidCents: PennyAnalyzer.pennyRangeCents(for: subject.retailer), bought: 2
            ))
        }
        #endif
        // A sheet put back after a change of layout carries on with what was typed.
        if let draft = DetailPageMemory.shared.draft(for: memoryKey) {
            _result = State(initialValue: draft.result)
            _paid = State(initialValue: draft.paid)
            _paidEdited = State(initialValue: draft.paidEdited)
            _bought = State(initialValue: draft.bought)
            _boughtEdited = State(initialValue: draft.boughtEdited)
            _leftBehind = State(initialValue: draft.leftBehind)
            _place = State(initialValue: draft.place)
            _note = State(initialValue: draft.note)
            _date = State(initialValue: draft.date)
        }
    }

    private var draft: RegisterDraft {
        RegisterDraft(result: result, paid: paid, paidEdited: paidEdited, bought: bought, boughtEdited: boughtEdited,
                      leftBehind: leftBehind, place: place, note: note, date: date)
    }

    private var store: Store? { model.selected[subject.retailer] }

    /// The register charged something, so a price and a count make sense.
    private var charges: Bool {
        switch result {
        case .penny, .clearancePrice, .fullPrice: true
        case .stopSale, .refused, .notInSystem, .notFound, nil: false
        }
    }

    var body: some View {
        NavigationStack {
            Group {
                if let saved {
                    savedPage(saved)
                } else {
                    form
                }
            }
            .navigationTitle(saved == nil ? "Register result" : "Saved")
            .navigationBarTitleDisplayMode(.inline)
            .onChange(of: draft, initial: true) { _, draft in
                if let memoryKey, saved == nil { DetailPageMemory.shared.keep(draft, for: memoryKey) }
            }
            .onDisappear {
                if let memoryKey { DetailPageMemory.shared.sheetLeftScreen(for: memoryKey) }
            }
            .toolbar {
                if saved == nil {
                    ToolbarItem(placement: .cancellationAction) {
                        Button("Cancel") { dismiss() }
                    }
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Save", action: save)
                            .disabled(result == nil || paidProblem != nil)
                    }
                } else {
                    ToolbarItem(placement: .confirmationAction) {
                        Button("Done") { dismiss() }
                    }
                }
            }
        }
    }

    // MARK: The form

    private var form: some View {
        Form {
            Section {
                Picker("Result", selection: $result) {
                    ForEach(RegisterOutcome.Result.allCases) { option in
                        Label(option.label(for: subject.retailer), systemImage: option.symbol)
                            .tag(RegisterOutcome.Result?.some(option))
                    }
                }
                .pickerStyle(.inline)
                .labelsHidden()
            } header: {
                Text("What happened")
            } footer: {
                Text(result == nil ? "Choose what happened with \(subject.title)." : subject.title)
            }

            if charges {
                Section {
                    if result == .penny {
                        // The bottom price is one price. It is shown in cents, as the rest of
                        // the app writes it, and there is nothing to type.
                        LabeledContent("What one cost", value: DetailText.smallAmount(PennyAnalyzer.pennyRangeCents(for: subject.retailer)))
                    } else {
                    LabeledContent("What one cost") {
                        HStack(spacing: 2) {
                            Text("$")
                                .foregroundStyle(.secondary)
                            TextField("0.00", text: $paid)
                                .keyboardType(.decimalPad)
                                .multilineTextAlignment(.trailing)
                                .monospacedDigit()
                                .focused($focus, equals: .paid)
                                .frame(minWidth: 60, maxWidth: 110)
                                .accessibilityLabel("What one cost, in dollars")
                        }
                    }
                    }
                    Stepper(value: Binding(get: { bought }, set: { bought = $0; boughtEdited = true }), in: 0...99) {
                        LabeledContent("Bought", value: "\(bought)")
                    }
                } header: {
                    Text("At the register")
                } footer: {
                    if let paidProblem {
                        Label(paidProblem, systemImage: "exclamationmark.triangle")
                            .foregroundStyle(.red)
                    } else {
                        Text(paidFootnote)
                    }
                }
            }

            if result != .notFound {
                Section("In the store") {
                    Stepper {
                        LabeledContent("Left behind", value: leftBehind.map(String.init) ?? "Not counted")
                    } onIncrement: {
                        leftBehind = min((leftBehind ?? -1) + 1, 99)
                    } onDecrement: {
                        if let count = leftBehind { leftBehind = count > 0 ? count - 1 : nil }
                    }
                    Picker("Where it was found", selection: $place) {
                        Text("Not noted").tag(FoundPlace?.none)
                        ForEach(FoundPlace.allCases) { option in
                            Text(option.label).tag(FoundPlace?.some(option))
                        }
                    }
                }
            }

            Section {
                DatePicker("When", selection: $date, in: ...Date.now, displayedComponents: [.date])
                TextField("Note", text: $note, axis: .vertical)
                    .lineLimit(2...5)
                    .focused($focus, equals: .note)
            } footer: {
                Text(storeFootnote)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .onChange(of: result) { _, next in
            // The bottom price is one price: an amount typed for another result does not carry
            // over to it.
            if !paidEdited || next == .penny {
                paid = Self.prefill(for: next, subject: subject)
                paidEdited = false
            }
            if !boughtEdited, let next { bought = Self.usualCount(for: next) }
        }
        .onChange(of: paid) { _, text in
            if focus == .paid, text != Self.prefill(for: result, subject: subject) { paidEdited = true }
        }
        .toolbar {
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { focus = nil }
            }
        }
    }

    private var paidFootnote: String {
        switch result {
        case .penny:
            "The bottom price, for one. For any other price choose another result. Set Bought to 0 if you scanned it and left it."
        case .clearancePrice:
            subject.clearanceCents == nil
                ? "Enter the price the register showed for one. Bought stays at 0 if you put it back."
                : "Filled in from the last clearance price seen for your store. Change it to what the register showed."
        default:
            "The price for one, as the register showed it. Bought stays at 0 if you put it back."
        }
    }

    /// Why the price cannot be saved as typed, if it cannot.
    private var paidProblem: String? {
        // The bottom price is fixed, so there is nothing typed to be wrong.
        guard charges, result != .penny, !paid.trimmingCharacters(in: .whitespaces).isEmpty else { return nil }
        return Self.cents(from: paid) == nil ? "Enter the price in dollars and cents, like 8.74." : nil
    }

    /// Dollars and cents as typed, also where the keypad's decimal mark is a comma. The one
    /// parser every price field on the item page uses (`DetailText.typedCents`).
    private static func cents(from text: String) -> Int? {
        DetailText.typedCents(text)
    }

    /// The price a result is saved with: the retailer's bottom price for a bottom-price result
    /// whatever is in the field, the typed price for the other results that charge, none for
    /// a result where nothing was charged.
    static func paidCents(for result: RegisterOutcome.Result, typed: String, retailer: Retailer) -> Int? {
        switch result {
        case .penny: PennyAnalyzer.pennyRangeCents(for: retailer)
        case .clearancePrice, .fullPrice: DetailText.typedCents(typed)
        case .stopSale, .refused, .notInSystem, .notFound: nil
        }
    }

    /// How many are usually bought: a bottom-price find is bought, anything else is usually put back.
    private static func usualCount(for result: RegisterOutcome.Result) -> Int {
        result == .penny ? 1 : 0
    }

    private var storeFootnote: String {
        if let store { return "Logged for \(store.title). Kept on this phone only." }
        return "No store is chosen, so the result is logged without one. Kept on this phone only."
    }

    /// The price to start with: the bottom price for a penny result, the clearance price last
    /// seen for a clearance result, the regular price for a full-price result.
    private static func prefill(for result: RegisterOutcome.Result?, subject: RegisterSubject) -> String {
        let cents: Int? = switch result {
        case .penny: PennyAnalyzer.pennyRangeCents(for: subject.retailer)
        case .clearancePrice: subject.clearanceCents
        case .fullPrice: subject.regularCents
        default: nil
        }
        return cents.map { String(format: "%d.%02d", $0 / 100, $0 % 100) } ?? ""
    }

    private func save() {
        guard let result else { return }
        let outcome = Self.outcome(
            for: subject, store: store, result: result,
            paidCents: Self.paidCents(for: result, typed: paid, retailer: subject.retailer),
            bought: charges ? bought : 0,
            leftBehind: leftBehind, place: place, note: note,
            date: Calendar.current.isDateInToday(date) ? .now : date
        )
        model.tracker.add(outcome)
        focus = nil
        saved = outcome
        // Saved: nothing is left to carry over, and it must not be offered for saving twice.
        if let memoryKey { DetailPageMemory.shared.registerClosed(for: memoryKey) }
    }

    /// Builds the log entry for a subject: the tracked ID when there is one, the item's numbers,
    /// and the store in play. A result where nothing was found carries no count or place.
    static func outcome(
        for subject: RegisterSubject, store: Store?, result: RegisterOutcome.Result, paidCents: Int?,
        bought: Int, leftBehind: Int?, place: FoundPlace?, note: String, date: Date = .now
    ) -> RegisterOutcome {
        RegisterOutcome(
            date: date,
            retailer: subject.retailer,
            itemID: subject.trackedID,
            title: subject.title,
            sku: subject.sku,
            upc: subject.upc,
            pageID: subject.pageID,
            result: result,
            paidCents: paidCents,
            bought: bought,
            leftBehind: result == .notFound ? nil : leftBehind,
            place: result == .notFound ? nil : place,
            note: note.trimmingCharacters(in: .whitespacesAndNewlines),
            storeNumber: store?.number,
            storeName: store?.shortLocality
        )
    }

    // MARK: After saving

    private func savedPage(_ outcome: RegisterOutcome) -> some View {
        ScrollView {
            VStack(spacing: 16) {
                Image(systemName: outcome.result.symbol)
                    .font(.largeTitle)
                    .foregroundStyle(.tint)
                    .accessibilityHidden(true)
                Text(outcome.result.label(for: outcome.retailer))
                    .font(.title3.weight(.semibold))
                    .multilineTextAlignment(.center)
                if let counts = outcome.countsText {
                    Text(counts)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                Text(outcome.lessonText)
                    .font(.body)
                    .multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true)
                if outcome.itemID != nil, outcome.paidCents != nil {
                    Text("Added to this item's price history as your register result.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }
                if outcome.result == .penny, outcome.retailer == .homeDepot {
                    VStack(spacing: 6) {
                        Link(destination: PennyListService.reportURL) {
                            Label("Report the find on PennyCentral", systemImage: "square.and.arrow.up")
                                .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.bordered)
                        Text("Opens pennycentral.com in your browser. CentSeeker sends nothing itself.")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .multilineTextAlignment(.center)
                    }
                    .padding(.top, 4)
                }
            }
            .padding(24)
            .frame(maxWidth: 520)
            .frame(maxWidth: .infinity)
        }
    }
}

/// The register results already logged for an item, each with what it teaches.
struct RegisterOutcomeList: View {
    @Environment(AppModel.self) private var model
    var outcomes: [RegisterOutcome]
    @State private var deleting: RegisterOutcome?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ForEach(outcomes) { outcome in
                row(outcome)
                if outcome.id != outcomes.last?.id { Divider() }
            }
        }
        .confirmationDialog(
            "Delete this register result?",
            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
            titleVisibility: .visible
        ) {
            Button("Delete result", role: .destructive) {
                if let deleting { model.tracker.removeOutcomes([deleting.id]) }
                deleting = nil
            }
        } message: {
            Text("The price it added to the item's history is removed with it.")
        }
    }

    private func row(_ outcome: RegisterOutcome) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: outcome.result.symbol)
                .font(.body.weight(.semibold))
                .foregroundStyle(outcome.result == .penny ? PennyVerdict.Level.penny.color : .secondary)
                .frame(minWidth: 24)
                .padding(.top, 2)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(outcome.result.label(for: outcome.retailer))
                    .font(.subheadline.weight(.medium))
                Text(whenAndWhere(outcome))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let counts = outcome.countsText {
                    Text(counts)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if let place = outcome.place {
                    Text("Found: \(place.label.lowercased())")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                if !outcome.note.isEmpty {
                    Text(outcome.note)
                        .font(.footnote)
                }
                Text(outcome.lessonText)
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                if outcome.result == .penny, outcome.retailer == .homeDepot {
                    DetailLink("Report the find on PennyCentral", destination: PennyListService.reportURL)
                        .font(.footnote.weight(.medium))
                }
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            Menu {
                Button("Delete result", systemImage: "trash", role: .destructive) {
                    deleting = outcome
                }
            } label: {
                Image(systemName: "ellipsis.circle")
                    .font(.body)
                    .frame(width: 44, height: 44)
                    .contentShape(.rect)
            }
            .accessibilityLabel("More for the result from \(DetailText.day(outcome.date))")
        }
        .padding(.vertical, 6)
        .contextMenu {
            Button("Delete result", systemImage: "trash", role: .destructive) {
                deleting = outcome
            }
        }
    }

    private func whenAndWhere(_ outcome: RegisterOutcome) -> String {
        var parts = [DetailText.day(outcome.date)]
        if let number = outcome.storeNumber {
            parts.append("\(outcome.retailer.shortName) \(outcome.storeName ?? "") #\(number)".replacing("  ", with: " "))
        }
        return parts.joined(separator: " · ")
    }
}
