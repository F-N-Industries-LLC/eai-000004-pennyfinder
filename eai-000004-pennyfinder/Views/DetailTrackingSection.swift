import SwiftUI
import UIKit

/// A price step that happened after the user last opened the item.
struct DetailUnseenChange: Hashable {
    var from: Int
    var to: Int
    var date: Date
}

/// What the app has kept for a tracked item: its price history, the shelf tag read for it, the
/// user's note and a reminder to check it again.
struct DetailTrackingSection: View {
    @Environment(AppModel.self) private var model
    @Environment(\.scenePhase) private var scenePhase
    var entry: WatchedItem
    /// Captured by the page before it records the visit.
    var unseen: DetailUnseenChange?
    /// The WAS price the page shows now, for when the history holds none.
    var pageWasCents: Int?

    @State private var note = ""
    @State private var noteLoaded = false
    @FocusState private var noteFocused: Bool
    @State private var showAllSteps = false
    @State private var pickingDate = false

    private static let stepsShown = 5

    private var log: TrackLog { model.pageLog(for: entry.id) }
    private var reminders: ReminderService { .shared }

    var body: some View {
        let log = log
        DetailCard(title: "Tracking", subtitle: subtitle(log)) {
            if let unseen {
                Label("Changed since your last visit: \(DetailText.smallAmount(unseen.from)) to \(DetailText.smallAmount(unseen.to)), \(unseen.date.agoText).",
                      systemImage: "bell.badge")
                    .font(.subheadline.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
            }
            history(log)
            Divider()
            shelfTag(log)
                .id(DetailSection.shelfTag)
            Divider()
            noteField
                .id(DetailSection.note)
            Divider()
            reminder(log)
                .id(DetailSection.reminder)
        }
        .onAppear {
            loadNote()
            #if DEBUG
            // `PF_DETAIL_SHEET=reminder` opens the date sheet once (see `DetailLaunchOptions`).
            if DetailLaunchOptions.current.sheet == .reminder, !DetailLaunch.sheetShown {
                DetailLaunch.sheetShown = true
                pickingDate = true
            }
            // `PF_DETAIL_ACTION=remind` picks the first quick choice, as a tap on it would.
            if DetailLaunchOptions.current.action == "remind", !DetailLaunch.remindDone,
               let choice = choices(log).first {
                DetailLaunch.remindDone = true
                setReminder(choice.date)
            }
            #endif
        }
        .onChange(of: entry.id) { _, _ in loadNote() }
        .onChange(of: log.note) { _, saved in
            if !noteFocused, saved != note { note = saved }
        }
        // Saved a moment after typing stops, and again when the field is left.
        .task(id: note) {
            try? await Task.sleep(for: .milliseconds(600))
            if !Task.isCancelled { saveNote() }
        }
        .onChange(of: noteFocused) { _, focused in
            if !focused { saveNote() }
        }
        .onDisappear(perform: saveNote)
        .task {
            await reminders.refreshAccess()
            await restoreReminder()
        }
        .onChange(of: scenePhase) { _, phase in
            // Coming back from Settings: the permission may have changed.
            guard phase == .active else { return }
            Task {
                await reminders.refreshAccess()
                await restoreReminder()
            }
        }
        .sheet(isPresented: $pickingDate) {
            DetailReminderDateSheet(initial: log.remindAt.flatMap { $0 > .now ? $0 : nil }) { date in
                setReminder(date)
            }
        }
    }

    private func subtitle(_ log: TrackLog) -> String {
        var parts = ["Since \(DetailText.day(entry.added))"]
        // Say where the lowest price was seen: a shelf tag or a register is not the store page.
        // `lowestReading` only looks at readings that count as a price: never a tag's
        // bottom-range or worked-out price, and never a page's online-only price.
        if let lowest = log.lowestReading, let cents = lowest.priceCents {
            let place = switch lowest.source {
            case .site: "on the store page"
            case .tag: "on a shelf tag"
            case .record: "in a PennyCentral record"
            case .register: "in your register results"
            }
            parts.append("lowest seen \(DetailText.smallAmount(cents)) \(place)")
        }
        return parts.joined(separator: " · ")
    }

    private func heading(_ text: String) -> some View {
        Text(text)
            .font(.subheadline.weight(.semibold))
            .accessibilityAddTraits(.isHeader)
    }

    // MARK: Price history

    @ViewBuilder
    private func history(_ log: TrackLog) -> some View {
        let steps = log.priceSteps
        VStack(alignment: .leading, spacing: 10) {
            heading("Price history")
            if steps.isEmpty {
                // A page that showed only the online price was read, but gave no store price.
                Text(log.onlineOnlyReading?.priceCents.map {
                    "The store page shows only the online price (\(DetailText.smallAmount($0))), which is not the store's clearance price, so there is no history to chart yet. Scan the shelf tag for the clearance price."
                } ?? "No price reading yet. Check at your store to start the history.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            } else {
                if steps.count >= 2 {
                    DetailPriceChart(
                        steps: steps,
                        // The line holds to the last reading that is not a register result.
                        lastSeen: log.countedReadings.last { $0.source != .register }?.date,
                        wasCents: log.observations.last { $0.wasCents != nil }?.wasCents ?? pageWasCents
                    )
                }
                let newestFirst = Array(steps.enumerated().reversed())
                let visible = showAllSteps ? newestFirst : Array(newestFirst.prefix(Self.stepsShown))
                VStack(alignment: .leading, spacing: 0) {
                    ForEach(visible, id: \.element.id) { _, step in
                        // Compared with the reading before it from the same source at the same
                        // store (`TrackLog.previous(of:)`): a shelf tag and the store page often
                        // disagree, and that is not a price change.
                        stepRow(step, previous: log.previous(of: step), log: log)
                        if step.id != visible.last?.element.id { Divider() }
                    }
                }
                if steps.count > Self.stepsShown {
                    Button(showAllSteps ? "Show fewer" : "Show all \(steps.count) price changes") {
                        showAllSteps.toggle()
                    }
                    .font(.subheadline)
                    .frame(minHeight: 44)
                }
                if steps.count == 1 {
                    Text("One reading so far. A chart appears once the price changes.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
                // The page was read too, but what it showed is not a price of the item at the
                // store, so it is said here instead of being listed as a step.
                if let online = log.onlineOnlyReading, let cents = online.priceCents {
                    Text("The store page, read \(DetailText.day(online.date)), showed only the online price (\(DetailText.smallAmount(cents))). That is not the store's clearance price, so it is not in this history.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private func stepRow(_ step: PriceObservation, previous: PriceObservation?, log: TrackLog) -> some View {
        let change: Int? = if let now = step.priceCents, let then = previous?.priceCents, now != then { now - then } else { nil }
        return HStack(alignment: .firstTextBaseline, spacing: 10) {
            Image(systemName: step.source.symbolName)
                .font(.caption)
                .foregroundStyle(step.source.chartColor)
                .frame(minWidth: 16)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(DetailText.day(step.date))
                    .font(.subheadline)
                Text(stepSource(step, log: log))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 8)
            VStack(alignment: .trailing, spacing: 2) {
                Text(step.priceCents.map { DetailText.smallAmount($0) } ?? "No price")
                    .font(.subheadline.weight(.semibold))
                    .monospacedDigit()
                if let change {
                    Label(DetailText.smallAmount(abs(change)), systemImage: change < 0 ? "arrow.down" : "arrow.up")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel(change < 0 ? "Down \(DetailText.smallAmount(-change))" : "Up \(DetailText.smallAmount(change))")
                }
            }
        }
        .padding(.vertical, 8)
        .accessibilityElement(children: .combine)
    }

    /// The reading came from a shelf tag whose price the reader worked out from the tag's
    /// layout instead of reading it as text. Such a reading is never a markdown step
    /// (`TrackLog.countsAsPrice`), so this only guards a row that should not be there.
    private func isWorkedOut(_ step: PriceObservation, in log: TrackLog) -> Bool {
        step.isInferred
    }

    private func stepSource(_ step: PriceObservation, log: TrackLog) -> String {
        var text = step.source.chartLabel
        if isWorkedOut(step, in: log) { text += " · worked out from the tag's layout" }
        if let stock = step.stock { text += stock > 0 ? " · \(stock) on hand" : " · none on hand" }
        return text
    }

    // MARK: Shelf tag

    @ViewBuilder
    private func shelfTag(_ log: TrackLog) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            heading("Shelf tag")
            if let tag = log.datedTag ?? log.latestTag {
                if let window = PennyWindow(tagDate: log.tagDate) {
                    LabeledContent("Tag date", value: DetailText.day(window.tagDate))
                        .font(.subheadline)
                    // A Lowe's tag gets how long it has been on clearance and no window: the 7
                    // to 13 weeks are Home Depot's pattern.
                    Label(window.summary(for: entry.retailer), systemImage: "calendar")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Text("No date was read on this tag. A clearance tag carries a date and a WAS price.")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                LabeledContent("Paper color") {
                    HStack(spacing: 6) {
                        if let rgb = tag.paperRGB, rgb.count == 3 {
                            RoundedRectangle(cornerRadius: 4)
                                .fill(Color(red: rgb[0], green: rgb[1], blue: rgb[2]))
                                .strokeBorder(.secondary.opacity(0.5), lineWidth: 1)
                                .frame(width: 18, height: 18)
                                .accessibilityHidden(true)
                        }
                        Text(tag.color.displayName)
                    }
                }
                .font(.subheadline)
                Text("Color alone does not make a tag clearance. The date and the WAS price do.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                if let price = tagPriceText(tag) {
                    LabeledContent("Tag price") {
                        Text(tag.wasCents.map { "\(price) · WAS \(Money.string($0))" } ?? price)
                            .monospacedDigit()
                            .multilineTextAlignment(.trailing)
                    }
                    .font(.subheadline)
                }
                Text(tagFootnote(tag, count: log.tags.count))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("No shelf tag read for this item yet. Scan its tag in the Scan tab to add the tag date, which says how long it has been on clearance.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    /// What the tag says its price is. A price worked out from the tag's layout was not read,
    /// so "Not read" stands where an amount would; a bottom price the tag prints is given in
    /// cents, as what the tag prints ("Tag prints 1¢"), the way the rest of the app writes it.
    private func tagPriceText(_ tag: TagReading) -> String? {
        if tag.priceIsInferred { return "Not read" }
        guard let price = tag.priceCents, price > 0 else { return nil }
        return TagRules.isBottomPrice(price, for: tag.retailer) ? "Tag prints \(price)¢" : PennyAnalyzer.amountText(price)
    }

    private func tagFootnote(_ tag: TagReading, count: Int) -> String {
        var text = "Tag read \(tag.capturedAt.agoText)"
        if tag.priceIsInferred {
            text += tag.retailer == .homeDepot
                ? " · looks like a penny tag; only the register can confirm the price"
                : " · only the register can confirm the price"
        } else if TagRules.isBottomPrice(tag.priceCents, for: tag.retailer) {
            text += " · only the register can confirm that price"
        }
        if count > 1 { text += " · \(count) readings kept" }
        return text + "."
    }

    // MARK: Note

    private var noteField: some View {
        VStack(alignment: .leading, spacing: 8) {
            heading("Note")
            TextField("Where it was, how many, what to check next time", text: $note, axis: .vertical)
                .lineLimit(2...6)
                .font(.subheadline)
                .focused($noteFocused)
                .submitLabel(.done)
                .onSubmit {
                    saveNote()
                    noteFocused = false
                }
                .padding(10)
                .background(.background, in: .rect(cornerRadius: 10))
                .accessibilityLabel("Note for this item")
        }
    }

    private func loadNote() {
        note = model.tracker.log(for: entry.id).note
        noteLoaded = true
    }

    private func saveNote() {
        // Once tracking has stopped there is no log to write to; writing would bring it back.
        guard noteLoaded, model.watchlist.contains(where: { $0.id == entry.id }) else { return }
        model.tracker.setNote(note, for: entry.id)
    }

    // MARK: Reminder

    struct Choice: Identifiable {
        var id: String
        var title: String
        var date: Date
    }

    private func choices(_ log: TrackLog) -> [Choice] {
        Self.reminderChoices(retailer: entry.retailer, tagDate: log.tagDate)
    }

    /// The reminder dates offered for an item. The 7 and 13 weeks are Home Depot's pattern,
    /// so a Lowe's item is offered only the plain "In 3 days".
    static func reminderChoices(retailer: Retailer, tagDate: Date?, now: Date = .now,
                                calendar: Calendar = .current) -> [Choice] {
        func morning(_ day: Date) -> Date {
            calendar.date(bySettingHour: 9, minute: 0, second: 0, of: day) ?? day
        }
        var list: [Choice] = []
        if let day = calendar.date(byAdding: .day, value: 3, to: now) {
            list.append(Choice(id: "3days", title: "In 3 days", date: morning(day)))
        }
        if retailer == .homeDepot, let window = PennyWindow(tagDate: tagDate) {
            if morning(window.opens) > now {
                list.append(Choice(id: "week7", title: "7 weeks after the tag date", date: morning(window.opens)))
            }
            if morning(window.closes) > now {
                list.append(Choice(id: "week13", title: "13 weeks after the tag date", date: morning(window.closes)))
            }
        }
        return list
    }

    @ViewBuilder
    private func reminder(_ log: TrackLog) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            heading("Reminder")
            if let date = log.remindAt {
                let due = date <= .now
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    Label {
                        Text(due ? "Was due \(DetailText.dayAndTime(date))" : DetailText.dayAndTime(date))
                    } icon: {
                        Image(systemName: due ? "bell" : "bell.fill")
                    }
                    .font(.subheadline.weight(.medium))
                    .fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 8)
                    Button("Clear", action: clearReminder)
                        .font(.subheadline)
                        .frame(minHeight: 44)
                        .accessibilityLabel("Clear reminder")
                }
                if !due, reminders.access == .denied {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("Notifications are off for CentSeeker, so no alert will be sent. The date stays on this page.",
                              systemImage: "bell.slash")
                            .font(.footnote)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                        if let url = URL(string: UIApplication.openNotificationSettingsURLString) {
                            DetailLink("Open notification settings", destination: url)
                                .font(.footnote.weight(.medium))
                        }
                    }
                }
            } else {
                Text("Get an alert on this phone when it is time to look at the item again.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Menu {
                ForEach(choices(log)) { choice in
                    Button {
                        setReminder(choice.date)
                    } label: {
                        Text(choice.title)
                        Text(DetailText.dayAndTime(choice.date))
                    }
                }
                Button("Pick a date", systemImage: "calendar") {
                    pickingDate = true
                }
            } label: {
                Label(log.remindAt == nil ? "Remind me" : "Change reminder", systemImage: "bell")
                    .frame(maxWidth: .infinity)
            }
            .buttonStyle(.bordered)
        }
    }

    private func setReminder(_ date: Date) {
        model.tracker.setReminder(date, for: entry.id)
        // Sample data never schedules a real alert (debug builds can ask it to, for testing).
        guard !model.isDemo || DetailLaunchOptions.current.liveReminders else { return }
        let id = entry.id
        Task {
            await reminders.schedule(itemID: id, title: entry.title, retailer: entry.retailer, at: date)
            // The permission prompt can take a while. If the reminder was cleared or the item
            // dropped in the meantime, the alert just added must not be left behind.
            let kept = model.watchlist.contains { $0.id == id } ? model.tracker.log(for: id).remindAt : nil
            if kept == nil {
                reminders.cancel(itemID: id)
            } else if let kept, kept != date {
                await reminders.schedule(itemID: id, title: entry.title, retailer: entry.retailer, at: kept)
            }
        }
    }

    private func clearReminder() {
        model.tracker.setReminder(nil, for: entry.id)
        reminders.cancel(itemID: entry.id)
    }

    private func restoreReminder() async {
        guard !model.isDemo, let date = model.tracker.log(for: entry.id).remindAt else { return }
        await reminders.restore(itemID: entry.id, title: entry.title, retailer: entry.retailer, at: date)
    }
}

/// Picks the day and time of a reminder.
struct DetailReminderDateSheet: View {
    @Environment(\.dismiss) private var dismiss
    var onSet: (Date) -> Void
    @State private var date: Date

    init(initial: Date? = nil, onSet: @escaping (Date) -> Void) {
        self.onSet = onSet
        let calendar = Calendar.current
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: .now) ?? .now
        _date = State(initialValue: initial ?? calendar.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow) ?? tomorrow)
    }

    var body: some View {
        NavigationStack {
            Form {
                DatePicker("Remind me on", selection: $date, in: Date.now..., displayedComponents: [.date, .hourAndMinute])
                    .datePickerStyle(.graphical)
            }
            .navigationTitle("Reminder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Set reminder") {
                        onSet(date)
                        dismiss()
                    }
                }
            }
        }
    }
}
