import SwiftUI

/// The parts of the item page, in the order they appear. Used as scroll targets.
enum DetailSection: String, CaseIterable, Sendable {
    case price, store, location, tracking, signals, why, numbers, confirm, actions, register, nearby, resale
    // Parts of the tracking section.
    case shelfTag = "tag", note, reminder
}

/// Wording shared by the item page's sections, so a price is always said the same way.
enum DetailText {
    /// "1¢" or "2¢" for a bottom price, else "$8.74". Every amount on the item page goes
    /// through this, so a bottom price is never written "$0.01".
    static func smallAmount(_ cents: Int) -> String {
        PennyAnalyzer.amountText(cents)
    }

    /// Dollars and cents as typed into a price field, also where the keypad's decimal mark
    /// is a comma ("24,99"). The register sheet and the resale math both read their fields
    /// with this, so the same typing means the same amount in each. Nil for text that is not
    /// one amount ("1.2.3", "abc", nothing).
    static func typedCents(_ text: String) -> Int? {
        var text = text.trimmingCharacters(in: .whitespaces)
        // A comma is the decimal mark only when no point is typed: "1,234.56" keeps its point.
        if !text.contains(".") {
            guard text.count(where: { $0 == "," }) <= 1 else { return nil }
            text = text.replacing(",", with: ".")
        }
        guard text.count(where: { $0 == "." }) <= 1 else { return nil }
        return Money.cents(from: text)
    }

    /// The lowest price the retailer's registers charge: 1¢ at Home Depot, 2¢ at Lowe's.
    static func bottomPrice(for retailer: Retailer) -> String {
        "\(PennyAnalyzer.pennyRangeCents(for: retailer))¢"
    }

    /// Who showed the price and how old it is: "PennyCentral record · updated 2 days ago" or
    /// "homedepot.com · checked 5 minutes ago" (the site as the list rows write it).
    static func sourceLine(_ snapshot: ProductSnapshot) -> String {
        if snapshot.isThirdPartyRecord {
            return "\(snapshot.sourceLabel) record · \(recordAge(snapshot))"
        }
        return "\(siteName(snapshot.sourceLabel)) · checked \(snapshot.dataDate.agoText)"
    }

    /// "homedepot.com" for "www.homedepot.com".
    static func siteName(_ host: String) -> String {
        host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }

    /// How old a third-party record is, in the source's own words when it gives them:
    /// "updated 2 days ago". A record that gives no age reads "age not given"; it is never
    /// dated by when the app read it.
    static func recordAge(_ snapshot: ProductSnapshot) -> String {
        snapshot.recordAgeText()
    }

    /// "By 23 shoppers on PennyCentral's Penny List, last seen yesterday."
    static func reportLine(_ lead: PennyLead) -> String {
        let list = PennyAnalyzer.listName(lead.sourceName)
        var text = "On \(list)"
        if let reports = lead.reports, reports > 0 {
            text = "By \(reports) shopper\(reports == 1 ? "" : "s") on \(list)"
        }
        if let seen = lead.lastSeen?.nilIfBlank {
            text += ", last seen \(seen.lowercased())"
        } else if let date = lead.lastSeenDate {
            text += ", last seen \(date.agoText)"
        }
        return text + "."
    }

    static func day(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .omitted)
    }

    static func dayAndTime(_ date: Date) -> String {
        date.formatted(date: .abbreviated, time: .shortened)
    }
}

extension AppModel {
    /// Register results logged for an item: by its tracking ID when it is tracked, and by its
    /// item numbers either way, so a result logged before tracking started, or kept after
    /// tracking stopped, still shows.
    func registerOutcomes(for item: DetailItem) -> [RegisterOutcome] {
        let skus = Set([item.snapshot?.sku, item.lead?.sku].compactMap { $0?.nilIfBlank })
        let upc = item.snapshot?.upc?.nilIfBlank
        let pageIDs = Set([item.snapshot?.itemID, item.lead?.itemID].compactMap { $0?.nilIfBlank })
        // A watch-list ID is the retailer and the number the item was saved under, so the IDs
        // this item has or had can be worked out from its numbers.
        let numbers = [item.snapshot?.sku, item.lead?.sku, item.snapshot?.upc, item.snapshot?.itemID, item.lead?.itemID]
            .compactMap { $0?.nilIfBlank }
        var trackedIDs = Set(numbers.map { "\(item.retailer.rawValue)|\($0)" })
        if let id = watched(for: item)?.id { trackedIDs.insert(id) }
        return tracker.outcomes.filter { outcome in
            if let id = outcome.itemID, trackedIDs.contains(id) { return true }
            guard outcome.retailer == item.retailer else { return false }
            if let sku = outcome.sku, skus.contains(sku) { return true }
            if let upc, outcome.upc == upc { return true }
            // A listing gives an item no SKU or UPC, only its page number.
            if let pageID = outcome.pageID, pageIDs.contains(pageID) { return true }
            // A result saved before results kept the page number, logged while untracked,
            // can only be matched by its title.
            if outcome.itemID == nil, outcome.sku == nil, outcome.upc == nil, outcome.pageID == nil {
                return outcome.title == item.title
            }
            return false
        }
    }
}

extension AppModel {
    /// A tracked item's log as the page shows it. The tracker keeps the readings in date
    /// order and takes a register reading out when its result is deleted, so this is the log
    /// as kept.
    func pageLog(for id: String) -> TrackLog {
        tracker.log(for: id)
    }
}

extension RegisterOutcome {
    /// What the result teaches. The core's sentence, except for a 2¢ ring-up at Lowe's, which
    /// has no community list to report to. Every screen that shows a result uses this.
    var lessonText: String {
        if result == .penny, retailer == .lowes {
            return "Confirmed at the register. Shoppers report that 2¢ at Lowe's marks an item as written off, and that many stores will not sell it."
        }
        return result.lesson
    }

    /// "1¢ each · bought 3 · left 1 behind", or "$39.97 at the register" when none was bought.
    var countsText: String? {
        var parts: [String] = []
        if let paidCents {
            parts.append("\(DetailText.smallAmount(paidCents)) \(bought > 0 ? "each" : "at the register")")
        }
        if bought > 0 { parts.append("bought \(bought)") }
        if let leftBehind { parts.append(leftBehind == 0 ? "none left behind" : "left \(leftBehind) behind") }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// What is typed into the register sheet so far.
struct RegisterDraft: Equatable {
    var result: RegisterOutcome.Result?
    var paid = ""
    var paidEdited = false
    var bought = 1
    var boughtEdited = false
    var leftBehind: Int?
    var place: FoundPlace?
    var note = ""
    var date = Date.now
}

/// Keeps an open register sheet across a change of layout. Turning the phone or opening an
/// iPhone Duo moves the item page between one column and the second pane; the screens build
/// a new page for that, and a sheet the old page was showing goes away with it. The new page
/// looks here and puts the sheet back with what was typed.
final class DetailPageMemory {
    static let shared = DetailPageMemory()
    private init() {}

    /// The item (`DetailItem.id`) whose register sheet is open.
    private(set) var registerItem: String?
    private(set) var draft: RegisterDraft?
    /// When the sheet last left the screen without being closed by the user.
    private var sheetGoneAt: Date?

    func registerOpened(for item: String) {
        if registerItem != item { draft = nil }
        registerItem = item
        sheetGoneAt = nil
    }

    /// The user closed the sheet, or its result was saved.
    func registerClosed(for item: String) {
        guard registerItem == item else { return }
        registerItem = nil
        draft = nil
        sheetGoneAt = nil
    }

    func keep(_ draft: RegisterDraft, for item: String) {
        if registerItem == item { self.draft = draft }
    }

    func sheetLeftScreen(for item: String) {
        if registerItem == item { sheetGoneAt = .now }
    }

    /// True when a page for this item was showing the sheet a moment ago and lost it. Anything
    /// older is dropped, so a sheet never comes back long after the fact.
    func shouldReopenRegister(for item: String) -> Bool {
        guard registerItem == item else { return false }
        if let gone = sheetGoneAt, Date.now.timeIntervalSince(gone) > 5 {
            registerClosed(for: item)
            return false
        }
        return true
    }

    func draft(for item: String?) -> RegisterDraft? {
        guard let item, registerItem == item else { return nil }
        return draft
    }
}

/// A text link in the page: tall enough to tap, and wrapping to the leading edge at large text
/// sizes (a link's own label centres its lines).
struct DetailLink: View {
    var title: String
    var destination: URL

    init(_ title: String, destination: URL) {
        self.title = title
        self.destination = destination
    }

    var body: some View {
        Link(destination: destination) {
            Text(title)
                .multilineTextAlignment(.leading)
                .frame(minHeight: 44, alignment: .leading)
                .contentShape(.rect)
        }
    }
}

/// A titled block with the page's rounded grey background, used for the larger sections.
struct DetailCard<Content: View>: View {
    var title: String
    var subtitle: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            VStack(alignment: .leading, spacing: 3) {
                Text(title)
                    .font(.headline)
                    .accessibilityAddTraits(.isHeader)
                if let subtitle {
                    Text(subtitle)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            content
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: .rect(cornerRadius: 12))
    }
}

/// Keeps reminder alerts in step with the watch list, wherever in the app tracking is stopped,
/// and opens the item a reminder was for when the user taps its alert.
/// Attached once to the root view (through `detailLaunchHook()`).
struct DetailReminderUpkeep: ViewModifier {
    @Environment(AppModel.self) private var model
    /// The tracked item a tapped reminder was for, while its page is open.
    @State private var opened: Opened?

    private struct Opened: Identifiable {
        var id: String
    }

    func body(content: Content) -> some View {
        content
            .task {
                ReminderService.shared.activate()
                #if DEBUG
                // `PF_REMINDER_TAP=<sku>` stands in for a tap on that item's reminder alert: it
                // goes through the same call the notification delegate makes.
                if let code = ProcessInfo.processInfo.environment["PF_REMINDER_TAP"] {
                    for _ in 0..<60 where model.watchlist.isEmpty { try? await Task.sleep(for: .milliseconds(100)) }
                    try? await Task.sleep(for: .milliseconds(600))
                    let watched = model.watchlist.first { [$0.code, $0.pageID, $0.snapshot?.sku].contains(code) }
                    ReminderService.shared.noteTap(onNotification: ReminderService.identifier(for: watched?.id ?? "homeDepot|\(code)"))
                }
                #endif
                guard !model.isDemo else { return }
                // Alerts left over for items that are no longer tracked.
                await ReminderService.shared.removeAll(except: Set(model.watchlist.map(\.id)))
            }
            .onChange(of: model.watchlist.map(\.id)) { old, new in
                guard !model.isDemo else { return }
                for id in Set(old).subtracting(new) { ReminderService.shared.cancel(itemID: id) }
            }
            // A tap on a reminder alert, also the one that opened the app.
            .onChange(of: ReminderService.shared.tappedItemID, initial: true) { _, itemID in
                guard let itemID else { return }
                ReminderService.shared.clearTap()
                // Only an item that is still tracked has anything to open.
                if model.watchlist.contains(where: { $0.id == itemID }) { opened = Opened(id: itemID) }
            }
            .sheet(item: $opened) { opened in
                NavigationStack {
                    DetailReminderTarget(watchedID: opened.id)
                        .toolbar {
                            ToolbarItem(placement: .cancellationAction) {
                                Button("Close") { self.opened = nil }
                            }
                        }
                }
                // A sheet does not take the tint of the screen under it.
                .tint(model.activeRetailer.tint)
            }
    }
}

/// The page a tapped reminder opens: the tracked item's own page, or, for an item whose store
/// page has not been read yet, the Tracker's page for it.
private struct DetailReminderTarget: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    var watchedID: String

    var body: some View {
        if let watched = model.watchlist.first(where: { $0.id == watchedID }),
           case let .item(item, _) = TrackerTrackingList.selection(for: watched, in: model) {
            ProductDetailView(item: item)
        } else {
            TrackerUncheckedItemView(watchedID: watchedID) { dismiss() }
        }
    }
}

extension EnvironmentValues {
    /// The scroll view of a page that holds an embedded item page (`ProductDetailView.embedded`),
    /// so the item page can still bring one of its sections into view.
    @Entry var hostScrollProxy: ScrollViewProxy?
}
