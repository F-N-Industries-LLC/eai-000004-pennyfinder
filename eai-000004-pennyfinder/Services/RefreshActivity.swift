import Foundation
import Observation

/// What the app's browser is doing at this moment: opening a page, reading it, or pausing
/// before the next one.
///
/// One page is on the go at a time across all three sites (`SerialWork`), so one line says it
/// for the whole app. The page loader and the pauses report here; the progress card shows it.
@Observable
final class PageActivity {
    static let shared = PageActivity()

    enum Phase: Hashable, Sendable {
        case opening(Site)
        case reading(Site)
        /// Waiting between two pages, at a person's pace.
        case pausing(seconds: Int)
    }

    private(set) var phase: Phase?
    /// Pages opened since the app started, for the checks.
    @ObservationIgnored private(set) var pagesOpened = 0

    func opening(_ site: Site) {
        pagesOpened += 1
        phase = .opening(site)
    }

    func reading(_ site: Site) {
        phase = .reading(site)
    }

    func pausing(for pause: Duration) {
        let seconds = Int((Double(pause.components.seconds) + Double(pause.components.attoseconds) / 1e18).rounded())
        // A pause too short to read is not worth saying.
        if seconds >= 1 { phase = .pausing(seconds: seconds) }
    }

    /// The pause ended, or the page's work is done.
    func idle() {
        phase = nil
    }

    func pauseEnded() {
        if case .pausing = phase { phase = nil }
    }

    /// The line the progress card shows, or nil when no page is on the go.
    var line: String? {
        switch phase {
        case .opening(let site): "Opening a page on \(Self.host(site))…"
        case .reading(let site): "Reading the page from \(Self.host(site))…"
        case .pausing(let seconds): "Pausing \(seconds) second\(seconds == 1 ? "" : "s") before the next page, as a person would"
        case nil: nil
        }
    }

    static func host(_ site: Site) -> String {
        switch site {
        case .homeDepot: "homedepot.com"
        case .lowes: "lowes.com"
        case .pennyCentral: "pennycentral.com"
        }
    }
}

/// A refresh as the user sees it: the steps it is made of, which one is running, what each
/// found, and every item as it is checked at the store.
///
/// The model reports to it from the automatic pass, from the Refresh button, and from the two
/// item-by-item runs (tracked items, reported pennies). The Deals and Tracker tabs draw it.
/// It holds nothing the app decides by: clearing it changes no reading.
@Observable
final class RefreshActivity {
    enum StepKind: String, CaseIterable, Sendable {
        /// The retailer's markdown listing for the store.
        case deals
        /// The retailer's clearance pages and PennyCentral's records.
        case clearance
        /// PennyCentral's Penny List.
        case leads
        /// The user's tracked items, each read at the store.
        case tracked
        /// Reported pennies, each read at the store.
        case radar

        /// The step's name on the progress card.
        func title(for retailer: Retailer) -> String {
            switch self {
            case .deals: "\(retailer.shortName) markdowns"
            case .clearance: "Clearance list"
            case .leads: "Reported pennies"
            case .tracked: "Your tracked items"
            case .radar: "Reported pennies at your store"
            }
        }

        /// Whether the step goes item by item.
        var checksItems: Bool { self == .tracked || self == .radar }
    }

    enum StepState: Hashable, Sendable {
        case waiting, running, done, failed
        /// Left out this time: nothing was due, or its site is waiting for a human check.
        case skipped
    }

    struct Step: Identifiable, Hashable, Sendable {
        var kind: StepKind
        var title: String
        var state: StepState = .waiting
        /// What the step found, or why it did not run.
        var note: String?
        /// Items done and items in all, for a step that goes item by item.
        var done = 0
        var total = 0

        var id: String { kind.rawValue }
    }

    /// One item read at the store during the run.
    struct ItemCheck: Identifiable, Hashable, Sendable {
        enum Outcome: Hashable, Sendable {
            case checking
            /// The store's page was read: what it showed, in a few words.
            case read(String)
            /// The page could not be read, and why.
            case failed(String)
        }

        var kind: StepKind
        /// `WatchedItem.id` or `PennyLead.id`.
        var itemID: String
        var title: String
        var outcome: Outcome

        var id: String { kind.rawValue + "|" + itemID }
    }

    private(set) var steps: [Step] = []
    private(set) var checks: [ItemCheck] = []
    private(set) var isRunning = false
    /// The store being refreshed, by name.
    private(set) var storeTitle: String?
    /// The user asked for this run (Refresh, pull down, "Check more").
    private(set) var userAsked = false
    private(set) var started: Date?
    private(set) var finished: Date?
    /// Each `begin` takes the next number, so the end of a run that was replaced by a newer
    /// one does not end the newer one.
    @ObservationIgnored private var run = 0
    /// The run was started by an item check with no refresh behind it.
    @ObservationIgnored private var standsAlone = false
    @ObservationIgnored private var retailer = Retailer.homeDepot

    // MARK: Reporting

    /// Starts a run with the steps it expects to take. A run already on show is replaced.
    @discardableResult
    func begin(store: Store?, retailer: Retailer, userAsked: Bool, plan: [StepKind]) -> Int {
        run += 1
        self.retailer = retailer
        steps = plan.map { Step(kind: $0, title: $0.title(for: retailer)) }
        checks = []
        storeTitle = store?.title
        self.userAsked = userAsked
        started = .now
        finished = nil
        isRunning = true
        standsAlone = false
        return run
    }

    /// Ends the run `begin` returned the number of. Steps that never ran are marked left out.
    func end(_ token: Int) {
        guard token == run, isRunning else { return }
        for index in steps.indices where steps[index].state == .waiting || steps[index].state == .running {
            steps[index].state = steps[index].state == .running ? .done : .skipped
        }
        for index in checks.indices where checks[index].outcome == .checking {
            checks[index].outcome = .failed("Stopped before the page was read")
        }
        isRunning = false
        finished = .now
    }

    private func index(of kind: StepKind) -> Int {
        if let index = steps.firstIndex(where: { $0.kind == kind }) { return index }
        // A step the plan did not expect is added where it happens.
        steps.append(Step(kind: kind, title: kind.title(for: retailer)))
        return steps.count - 1
    }

    func start(_ kind: StepKind, total: Int = 0) {
        guard isRunning else { return }
        let index = index(of: kind)
        steps[index].state = .running
        steps[index].note = nil
        steps[index].total = total
        steps[index].done = 0
    }

    func finish(_ kind: StepKind, note: String?, failed: Bool = false) {
        guard isRunning, let index = steps.firstIndex(where: { $0.kind == kind }) else { return }
        steps[index].state = failed ? .failed : .done
        steps[index].note = note
    }

    func skip(_ kind: StepKind, note: String) {
        guard isRunning, let index = steps.firstIndex(where: { $0.kind == kind }) else { return }
        steps[index].state = .skipped
        steps[index].note = note
    }

    /// An item's page is about to be read. With no run on show, one is started for it, so a
    /// single check (an item just tracked, "Check more") reports the same way.
    /// - Returns: The number to hand to `endIfStandingAlone` when the item run is over.
    @discardableResult
    func itemStarted(_ kind: StepKind, itemID: String, title: String, done: Int, total: Int, store: Store?, userAsked: Bool) -> Int? {
        var token: Int?
        if !isRunning {
            token = begin(store: store, retailer: store?.retailer ?? retailer, userAsked: userAsked, plan: [kind])
            standsAlone = true
        }
        let index = index(of: kind)
        steps[index].state = .running
        steps[index].done = done
        steps[index].total = max(total, done + 1)
        let check = ItemCheck(kind: kind, itemID: itemID, title: title, outcome: .checking)
        checks.removeAll { $0.id == check.id }
        checks.append(check)
        return token
    }

    func itemFinished(_ kind: StepKind, itemID: String, outcome: ItemCheck.Outcome) {
        guard let at = checks.firstIndex(where: { $0.kind == kind && $0.itemID == itemID }) else { return }
        checks[at].outcome = outcome
        if let index = steps.firstIndex(where: { $0.kind == kind }) {
            steps[index].done = checks.count { $0.kind == kind && $0.outcome != .checking }
        }
    }

    /// The item run is over. Ends the run only when the item run started it.
    func itemsEnded(_ kind: StepKind, token: Int?) {
        if let index = steps.firstIndex(where: { $0.kind == kind }), steps[index].state == .running {
            let read = checks.count { check in
                if check.kind == kind, case .read = check.outcome { return true }
                return false
            }
            let tried = checks.count { $0.kind == kind && $0.outcome != .checking }
            steps[index].state = .done
            steps[index].note = Self.itemsNote(read: read, tried: tried)
        }
        if let token, standsAlone { end(token) }
    }

    static func itemsNote(read: Int, tried: Int) -> String {
        if tried == 0 { return "None checked" }
        if read == tried { return "\(read) checked" }
        return "\(read) of \(tried) read, \(tried - read) page\(tried - read == 1 ? "" : "s") not found"
    }

    /// Takes the finished run off the screen.
    func dismiss() {
        guard !isRunning else { return }
        steps = []
        checks = []
        finished = nil
        started = nil
    }

    // MARK: Reading it

    var current: Step? { steps.first { $0.state == .running } }

    /// The tracked item or reported penny whose page is being read now.
    private func checking(_ kind: StepKind) -> String? {
        guard isRunning else { return nil }
        return checks.last { $0.kind == kind && $0.outcome == .checking }?.itemID
    }

    func isChecking(tracked id: String) -> Bool { checking(.tracked) == id }
    func isChecking(lead id: String) -> Bool { checking(.radar) == id }

    /// The item being read now, whichever kind.
    var checkingNow: ItemCheck? {
        guard isRunning else { return nil }
        return checks.last { $0.outcome == .checking }
    }

    /// The items already read in this run, newest first.
    var finishedChecks: [ItemCheck] {
        checks.filter { $0.outcome != .checking }.reversed()
    }

    /// How far along the run is, 0 to 1. A step that goes item by item counts its items; any
    /// other running step counts as half done, since a page gives no percentage.
    var fraction: Double {
        guard !steps.isEmpty else { return 0 }
        let progress = steps.reduce(0.0) { sum, step in
            switch step.state {
            case .done, .failed, .skipped: sum + 1
            case .running: sum + (step.total > 0 ? Double(step.done) / Double(step.total) : 0.5)
            case .waiting: sum
            }
        }
        return min(1, progress / Double(steps.count))
    }

    /// "Step 2 of 5", counting the running step, or the last one when between two.
    var stepText: String? {
        guard isRunning, steps.count > 1 else { return nil }
        let reached = steps.count { $0.state != .waiting }
        return "Step \(max(reached, 1)) of \(steps.count)"
    }

    /// What the finished run did, in one line: "4 steps done" or "3 of 4 steps done · 1 failed".
    var summary: String? {
        guard !isRunning, finished != nil, !steps.isEmpty else { return nil }
        let done = steps.count { $0.state == .done }
        let failed = steps.count { $0.state == .failed }
        let ran = steps.count { $0.state != .skipped }
        var text = failed == 0 ? "\(done) step\(done == 1 ? "" : "s") done" : "\(done) of \(ran) steps done · \(failed) could not be read"
        let read = checks.count { check in
            if case .read = check.outcome { return true }
            return false
        }
        if read > 0 { text += " · \(read) item\(read == 1 ? "" : "s") checked at the store" }
        return text
    }

    #if DEBUG
    /// A run part-way through, for screenshots (`PF_REFRESH_SAMPLE`). Nothing is read.
    func showSample(store: Store?, retailer: Retailer, finished done: Bool, items: [(id: String, title: String)]) {
        let token = begin(store: store, retailer: retailer, userAsked: true, plan: [.deals, .clearance, .leads, .tracked, .radar])
        start(.deals)
        finish(.deals, note: "48 items")
        start(.clearance)
        finish(.clearance, note: "126 items · 86 PennyCentral records")
        start(.leads)
        finish(.leads, note: "41 reported pennies")
        start(.tracked, total: max(items.count, 1))
        for (offset, item) in items.enumerated() {
            itemStarted(.tracked, itemID: item.id, title: item.title, done: offset, total: items.count, store: store, userAsked: true)
            if offset < items.count - 1 || done {
                itemFinished(.tracked, itemID: item.id, outcome: offset == 1 ? .failed("Page not found") : .read("$8.74 · 3 here · Aisle 32, Bay 004"))
            }
        }
        if done {
            itemsEnded(.tracked, token: nil)
            start(.radar)
            finish(.radar, note: "6 checked")
            end(token)
        } else {
            PageActivity.shared.reading(Site(retailer))
        }
    }
    #endif
}
