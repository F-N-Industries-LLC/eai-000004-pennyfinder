import Foundation
import Observation

/// The three sites the app reads. Each has one web view, one button in the Stores tab's
/// Browser section and one human-check flag.
enum Site: String, CaseIterable, Codable, Hashable, Identifiable, Sendable {
    case homeDepot, lowes, pennyCentral

    var id: String { rawValue }

    init(_ retailer: Retailer) {
        switch retailer {
        case .homeDepot: self = .homeDepot
        case .lowes: self = .lowes
        }
    }

    /// The site's name, exactly as the Browser section's button ("Open Home Depot") and the
    /// human-check message give it.
    var title: String {
        switch self {
        case .homeDepot: Retailer.homeDepot.shortName
        case .lowes: Retailer.lowes.shortName
        case .pennyCentral: "PennyCentral"
        }
    }

    /// The page the Browser sheet opens when the site's web view has nothing in it.
    var homeURL: URL {
        switch self {
        case .homeDepot: URL(string: "https://www.homedepot.com/")!
        case .lowes: URL(string: "https://www.lowes.com/")!
        case .pennyCentral: PennyListService.pageURL
        }
    }
}

/// Remembers which sites have shown a human check, and stops the app reading them.
///
/// The rule: a human check is for a person. Once any page of a site shows one, the app loads
/// no further page of that site, from any code path, until the user does one of two things:
/// taps Refresh in the Deals tab, or opens that site in the Stores tab's Browser section and
/// closes it again. The flag is kept between launches, so quitting the app does not turn
/// into another try.
///
/// The stop is enforced where pages are loaded (`WebSession.load`), not only where the
/// automatic work is planned, so a loop that forgets to ask cannot load into a check.
@Observable
final class SiteGate {
    static let shared = SiteGate()

    private static let storageKey = "sitesAskingForHumanCheck"
    private static let pagesKey = "pagesAskingForHumanCheck"

    /// When each stopped site showed its human check.
    private(set) var blockedSince: [Site: Date] = [:]
    /// The page that showed it, so the Browser sheet can open that page again after the app
    /// has been closed in between.
    @ObservationIgnored private(set) var blockedPage: [Site: URL] = [:]

    private init() {
        let stored = UserDefaults.standard.dictionary(forKey: Self.storageKey) as? [String: Double] ?? [:]
        for (key, time) in stored {
            if let site = Site(rawValue: key) { blockedSince[site] = Date(timeIntervalSince1970: time) }
        }
        let pages = UserDefaults.standard.dictionary(forKey: Self.pagesKey) as? [String: String] ?? [:]
        for (key, address) in pages {
            if let site = Site(rawValue: key), blockedSince[site] != nil, let url = URL(string: address) { blockedPage[site] = url }
        }
    }

    func isBlocked(_ site: Site) -> Bool {
        blockedSince[site] != nil
    }

    /// True while sample data is showing. No site's page is loaded for the app's own reading
    /// then (`WebSession.load` throws `CancellationError`), so a pass that was already under
    /// way when the switch went on stops at its next page instead of finishing. The Browser
    /// sheet, which the user drives, is not affected.
    @ObservationIgnored var readingPaused = false

    /// The one message shown wherever a stopped site's data would be.
    func message(for site: Site) -> String {
        ScrapeError.blocked(site.title).localizedDescription
    }

    /// A page of the site showed a human check.
    func report(_ site: Site, page: URL? = nil) {
        guard blockedSince[site] == nil else { return }
        blockedSince[site] = .now
        if let page, page.scheme == "https" { blockedPage[site] = page }
        store()
        #if DEBUG
        print("PF_GATE blocked site=\(site.rawValue)")
        #endif
    }

    /// The user tapped Refresh, or closed the site's Browser sheet.
    func clear(_ site: Site) {
        guard blockedSince[site] != nil else { return }
        blockedSince[site] = nil
        blockedPage[site] = nil
        store()
        #if DEBUG
        print("PF_GATE cleared site=\(site.rawValue)")
        #endif
    }

    private func store() {
        let stored = Dictionary(uniqueKeysWithValues: blockedSince.map { ($0.key.rawValue, $0.value.timeIntervalSince1970) })
        UserDefaults.standard.set(stored, forKey: Self.storageKey)
        let pages = Dictionary(uniqueKeysWithValues: blockedPage.map { ($0.key.rawValue, $0.value.absoluteString) })
        UserDefaults.standard.set(pages, forKey: Self.pagesKey)
    }

    #if DEBUG
    // MARK: Counting page loads (debug builds)

    /// Every page load the app has started in this run, in order.
    @ObservationIgnored private(set) var loads: [(site: Site, url: URL, at: Date)] = []
    @ObservationIgnored private let launched = Date.now

    /// Called by `WebSession.load` for each page it is about to load. Prints one `PF_NAV`
    /// line per load, which is what the pace checks count.
    func noteLoad(_ site: Site, _ url: URL) {
        loads.append((site, url, .now))
        let count = loads.count { $0.site == site }
        print("PF_NAV total=\(loads.count) site=\(site.rawValue) count=\(count) t=\(String(format: "%.1f", Date.now.timeIntervalSince(launched))) url=\(url.absoluteString)")
    }

    func loadCount(_ site: Site) -> Int {
        loads.count { $0.site == site }
    }

    func resetLoads() {
        loads = []
    }
    #endif
}

/// The pauses between pages the app opens.
enum Pace {
    /// Between two pages of one listing, as a reader moving to the next page.
    static let betweenListingPages = Duration.seconds(3)
    /// Between two items the app looks up without being asked (reported pennies, tracked
    /// items), and between the steps of an automatic refresh.
    static let betweenAutomaticLookups = Duration.seconds(5)

    #if DEBUG
    /// Shrinks every pause for the scripted checks, which run against canned pages.
    static var scale = 1.0
    #endif

    static func wait(_ pause: Duration) async throws {
        #if DEBUG
        let pause = pause * scale
        #endif
        // The wait is said on the progress card, so a pause never looks like a stall.
        PageActivity.shared.pausing(for: pause)
        defer { PageActivity.shared.pauseEnded() }
        try await Task.sleep(for: pause)
    }
}
