import SwiftUI
import UIKit

/// What the debug launch hooks ask of the item page. Release builds always get the defaults.
///
/// The hooks exist because a simulator cannot be scrolled or tapped from the command line.
/// They are environment variables, read in debug builds only:
///
/// - `PF_DETAIL=<sku>` opens the item page for that SKU over whatever tab is showing, once
///   the data is loaded (use with `PF_DEMO=1`).
/// - `PF_DETAIL_AS=auto|lead|record|hidden` picks the evidence the page opens with: `auto`
///   (the tracked entry, else the lead with its store check, else the store listing, else a
///   record, else a past scan), `lead` (the shopper report alone), `record` (the PennyCentral
///   record), `hidden` (the store page reading, marked as showing only the online price).
/// - `PF_DETAIL_LINK=1` gives the opened page reading an address on the store's site, which
///   sample items do not have, so "Open on homedepot.com" and the store-map link show.
/// - `PF_DETAIL_PRICE=<cents>` gives the opened page reading or record that price (for an
///   item that is not tracked), to show a store page or a record at the bottom price.
/// - `PF_REMINDER_TAP=<sku>` stands in for a tap on that tracked item's reminder alert (read
///   in `DetailReminderUpkeep`): the item's page opens over whatever tab is showing.
/// - `PF_DETAIL_SECTION=<price|store|tracking|tag|note|reminder|signals|why|numbers|confirm|actions|register|nearby|resale>`
///   starts the page scrolled to that section (`tag`, `note` and `reminder` are inside Tracking).
/// - `PF_DETAIL_SHEET=register|register-saved|reminder` opens that sheet when the page appears.
/// - `PF_DETAIL_REMINDER=<days>` gives the opened item a reminder that many days ahead (sample
///   data only), to show the page with one set.
/// - `PF_DETAIL_ACTION=tick:<outOfPlace|noHome|oldPackaging|familyPennied|dusty>|track|log:<result>`
///   does what a tap would, once, just after the page appears: ticks a manual signal, presses
///   the Track button (which asks before deleting history), or logs a register result for the
///   item as the register sheet would (sample data only).
/// - `PF_DETAIL_ACTION=logdelete:<result>` logs a result the same way and then deletes it, as
///   Delete in the results list would, to show the price history without its reading.
/// - `PF_DETAIL_ACTION=remind` sets the "In 3 days" reminder as a tap would. Sample data never
///   schedules a real alert unless `PF_REMINDER_LIVE=1` is also set, which lets the permission
///   request and the scheduling run.
/// - `PF_DETAIL_END=1` starts the page at its end with the resale math open.
/// - `PF_DETAIL_LANDSCAPE=1` turns the window to landscape at launch, which is wide enough for
///   the two-pane layout (`LayoutContext.twoPane`). With `PF_TAB=scan` and sample data the item
///   page then shows in the second pane, and the section, sheet and action hooks apply to it.
/// - `PF_REGISTER_RESULT=<penny|clearancePrice|fullPrice|stopSale|refused|notInSystem|notFound>`
///   opens the register sheet with that result chosen (read in `RegisterOutcomeSheet`). It is
///   applied once: with `PF_TAB=scan PF_DETAIL_SHEET=register PF_DETAIL_LANDSCAPE=1` the sheet
///   opens in one column, the turn rebuilds the page in the second pane, and the sheet coming
///   back with the result still chosen shows that what was entered was kept.
/// - `PF_REGISTER_PAID=<text>` with `PF_REGISTER_RESULT` puts that text in the sheet's price
///   field as if it had been typed, to show how a wrong or unreadable price is handled.
/// - `PF_REMINDER_DENIED=1` shows reminders as they are with notifications turned off (read in
///   `ReminderService`).
struct DetailLaunchOptions {
    enum Sheet: String {
        case register
        case registerSaved = "register-saved"
        case reminder
    }

    var launchSKU: String?
    var launchSource = "auto"
    var section: DetailSection?
    var sheet: Sheet?
    var reminderDays: Int?
    var action: String?
    var liveReminders = false
    var startsAtEnd = false
    var landscape = false

    static let current: DetailLaunchOptions = {
        var options = DetailLaunchOptions()
        #if DEBUG
        let environment = ProcessInfo.processInfo.environment
        options.launchSKU = environment["PF_DETAIL"].map { $0.filter(\.isNumber) }.flatMap { $0.isEmpty ? nil : $0 }
        options.launchSource = environment["PF_DETAIL_AS"] ?? "auto"
        options.section = environment["PF_DETAIL_SECTION"].flatMap(DetailSection.init(rawValue:))
        options.sheet = environment["PF_DETAIL_SHEET"].flatMap(Sheet.init(rawValue:))
        options.reminderDays = environment["PF_DETAIL_REMINDER"].flatMap(Int.init)
        options.action = environment["PF_DETAIL_ACTION"]
        options.liveReminders = environment["PF_REMINDER_LIVE"] != nil
        options.startsAtEnd = environment["PF_DETAIL_END"] != nil
        options.landscape = environment["PF_DETAIL_LANDSCAPE"] != nil
        #endif
        return options
    }()

    /// Whether a page should follow the section and sheet hooks. With `PF_DETAIL` set only the
    /// page that hook opened does; otherwise any item page does.
    func applies(toLaunchTarget isTarget: Bool) -> Bool {
        launchSKU == nil || isTarget
    }
}

extension EnvironmentValues {
    /// True inside the item page opened by `PF_DETAIL`.
    @Entry var isDetailLaunchTarget = false
}

extension View {
    /// Put on the root view. Keeps reminder alerts in step with the watch list (all builds),
    /// and in debug builds opens the item page named by `PF_DETAIL` over this view.
    func detailLaunchHook() -> some View {
        #if DEBUG
        modifier(DetailReminderUpkeep()).modifier(DetailLaunchHook())
        #else
        modifier(DetailReminderUpkeep())
        #endif
    }
}

#if DEBUG
enum DetailLaunch {
    /// One launch opens one page, however many views carry the hook.
    static var claimed = false
    /// The sheet hook fires once, so closing the sheet does not bring it back.
    static var sheetShown = false
    /// The action hook fires once too.
    static var actionDone = false
    static var remindDone = false
    static var turned = false
    /// `PF_REGISTER_RESULT` is applied once, so a sheet put back later shows what it kept.
    static var presetDone = false

    /// Finds the sample item for a SKU in whatever the model holds.
    static func resolve(sku: String, source: String, model: AppModel) -> DetailItem? {
        guard var item = found(sku: sku, source: source, model: model) else { return nil }
        if let cents = ProcessInfo.processInfo.environment["PF_DETAIL_PRICE"].flatMap(Int.init) {
            item.snapshot?.priceCents = cents
        }
        // Sample items have no page on the store's site. `PF_DETAIL_LINK=1` gives the opened
        // one an address, so the links that need one can be seen.
        if ProcessInfo.processInfo.environment["PF_DETAIL_LINK"] != nil, let retailer = item.snapshot?.retailer {
            item.snapshot?.url = URL(string: "https://www.\(retailer.host)/")
        }
        return item
    }

    private static func found(sku: String, source: String, model: AppModel) -> DetailItem? {
        let lead = model.leads.first { $0.sku == sku }
        let watched = model.watchlist.first { $0.code == sku || $0.snapshot?.sku == sku }
        let listed = Retailer.allCases.flatMap { model.deals[$0]?.items ?? [] }.first { $0.sku == sku }
        let record = model.clearance.states.values.flatMap(\.records).first { $0.sku == sku }
        let scanned = model.history.compactMap(\.snapshot).first { $0.sku == sku }
        let page = watched?.snapshot.flatMap { $0.isThirdPartyRecord ? nil : $0 }
            ?? lead.flatMap { model.check(for: $0) } ?? listed ?? scanned

        switch source {
        case "lead":
            return lead.map { DetailItem(lead: $0, snapshot: nil) }
        case "record":
            return record.map { DetailItem(lead: model.lead(matching: $0), snapshot: $0) }
        case "hidden":
            guard var snapshot = page else { return nil }
            snapshot.clearanceFlag = true
            if !snapshot.clearancePriceHidden { snapshot.notes.append(RetailerClient.hiddenClearancePriceNote) }
            return DetailItem(lead: model.lead(matching: snapshot), snapshot: snapshot)
        default:
            if let snapshot = page ?? record {
                return DetailItem(lead: model.lead(matching: snapshot) ?? lead, snapshot: snapshot)
            }
            return lead.map { DetailItem(lead: $0, snapshot: nil) }
        }
    }
}

/// Opens the item page named by `PF_DETAIL` as a full-screen cover, in its own navigation stack.
struct DetailLaunchHook: ViewModifier {
    @Environment(AppModel.self) private var model
    @Environment(\.isDetailLaunchTarget) private var isTarget
    @State private var item: DetailItem?

    func body(content: Content) -> some View {
        content
            .task {
                let options = DetailLaunchOptions.current
                if options.landscape, !isTarget, !DetailLaunch.turned {
                    DetailLaunch.turned = true
                    let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
                    scene?.requestGeometryUpdate(.iOS(interfaceOrientations: .landscapeRight))
                }
                guard let sku = options.launchSKU, !isTarget else { return }
                // Sample data arrives a moment after launch; wait for it.
                for _ in 0..<80 {
                    if DetailLaunch.claimed { return }
                    if let found = DetailLaunch.resolve(sku: sku, source: options.launchSource, model: model) {
                        DetailLaunch.claimed = true
                        if let days = options.reminderDays, model.isDemo, let entry = model.watched(for: found),
                           let date = Calendar.current.date(byAdding: .day, value: days, to: .now) {
                            model.tracker.setReminder(Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: date), for: entry.id)
                        }
                        var transaction = Transaction()
                        transaction.disablesAnimations = true
                        withTransaction(transaction) { item = found }
                        return
                    }
                    try? await Task.sleep(for: .milliseconds(150))
                }
            }
            .fullScreenCover(item: $item) { opened in
                NavigationStack {
                    ProductDetailView(item: opened)
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button("Close", systemImage: "chevron.backward") { item = nil }
                            }
                        }
                }
                .environment(\.isDetailLaunchTarget, true)
                // The tab view's tint does not reach a cover; match what a pushed page has.
                .tint(model.activeRetailer.tint)
            }
    }
}
#endif
