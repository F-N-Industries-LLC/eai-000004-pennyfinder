import Foundation

/// Reads the public, community-reported Home Depot penny list at pennycentral.com.
///
/// These are leads from other shoppers, not confirmations: the list says an item rang up at a
/// penny somewhere, recently. The app pairs each lead with what the user's own store shows.
final class PennyListService {
    static let sourceName = "PennyCentral"
    static let pageURL = URL(string: "https://www.pennycentral.com/penny-list")!
    static let guideURL = URL(string: "https://www.pennycentral.com/guide")!
    static let reportURL = URL(string: "https://www.pennycentral.com/report-find")!

    /// The most pages of the list read in one go (about 50 entries each). "All time" runs to
    /// thousands of entries; the first pages in the chosen order are what gets shown.
    private static let maxPages = 6

    /// PennyCentral's one tab, shared with the Clearance Finder.
    let session = WebSession.pennyCentral
    private let work = SerialWork.shared

    /// What one reading of the list returned.
    struct Result: Sendable {
        var leads: [PennyLead]
        /// How many entries match on the site; more than `leads.count` when the reading stopped
        /// at the page limit.
        var total: Int?
        /// Cities with reports in the state asked for.
        var cities: [String]
    }

    /// The list page for a set of filters. The site keeps its filters in the page address.
    static func url(filter: LeadFilter, state: String?, city: String?, page: Int) -> URL {
        var items: [URLQueryItem] = []
        if filter.window != .month { items.append(URLQueryItem(name: "days", value: filter.window.rawValue)) }
        if let state { items.append(URLQueryItem(name: "state", value: state)) }
        if filter.sort.siteValue != LeadFilter.Sort.newest.rawValue {
            items.append(URLQueryItem(name: "sort", value: filter.sort.siteValue))
        }
        if let state, let city, !state.isEmpty { items.append(URLQueryItem(name: "city", value: city)) }
        let search = filter.search.trimmingCharacters(in: .whitespacesAndNewlines)
        if !search.isEmpty { items.append(URLQueryItem(name: "q", value: search)) }
        if page > 1 { items.append(URLQueryItem(name: "page", value: "\(page)")) }
        return items.isEmpty ? pageURL : pageURL.appending(queryItems: items)
    }

    /// Reads the list for a set of filters, a page at a time, as a reader pressing Next.
    ///
    /// Each page is its own turn on the shared queue, so a lookup the user asks for meanwhile
    /// is answered between two pages. The first page failing is a failure. A later page that
    /// fails ends the list with what was read. A human check on any page sets PennyCentral's
    /// flag (`SiteGate`): on the first page it is thrown, on a later one the pages read so
    /// far are returned and the flag carries the message.
    func fetchLeads(filter: LeadFilter, state: String?, city: String?) async throws -> Result {
        var items: [PagePennyList.Item] = []
        var seen: Set<String> = []
        var total: Int?
        var cities: [String] = []
        // The list shows about 50 entries a page; its Next button leads to page=2 and so on.
        for number in 1...Self.maxPages {
            if number > 1 { try await Pace.wait(Pace.betweenListingPages) }
            let known = seen
            do {
                let page = try await work.run { [self] in
                    try await readPage(Self.url(filter: filter, state: state, city: city, page: number), first: number == 1, known: known)
                }
                if number == 1 {
                    total = page.total.flatMap { Int($0) }
                    cities = page.cities ?? []
                }
                let fresh = page.items.filter { seen.insert($0.sku).inserted }
                items += fresh
                if fresh.count < 10 { break }
                if let total, items.count >= total { break }
            } catch {
                if number == 1 || error is CancellationError { throw error }
                break
            }
        }
        // The list page is not left open behind the app: it would go on running its adverts
        // and timers for nobody. A page showing a human check stays, for the user to clear.
        if !SiteGate.shared.isBlocked(session.site), let blank = URL(string: "about:blank") {
            _ = try? await work.run { [self] in try await session.load(blank, timeout: 5) }
        }
        return Result(leads: items.compactMap { Self.lead(from: $0) }, total: total, cities: cities)
    }

    private func readPage(_ url: URL, first: Bool, known: Set<String>) async throws -> PagePennyList {
        try await session.load(url)
        return try await session.poll(
            PageScripts.pennyList, as: PagePennyList.self,
            timeout: first ? 30 : 12, what: "loading the PennyCentral list"
        ) { page in
            if page.kind == "blocked" { throw self.session.reportBlocked() }
            return page.kind == "empty" || (page.kind == "list" && page.items.contains { !known.contains($0.sku) })
        }
    }

    static func lead(from item: PagePennyList.Item) -> PennyLead? {
        let sku = item.sku.filter(\.isNumber)
        guard sku.count >= 4, !item.title.isEmpty else { return nil }
        let prices = item.prices.compactMap { Money.cents(from: $0) }
        let penny = prices.min()
        let original = prices.max().flatMap { $0 > (penny ?? 0) ? $0 : nil }
        var stateReports: [String: Int] = [:]
        for (index, state) in item.states.enumerated() {
            if let text = item.stateReports?[safe: index], let count = Int(text) { stateReports[state] = count }
        }
        var stateCount = item.stateCount.flatMap { Int($0) }
        // "TX + 29 states" counts the others; "17 states" counts them all.
        if item.plusStates == true, let others = stateCount { stateCount = others + 1 }
        return PennyLead(
            retailer: .homeDepot,
            sku: sku,
            itemID: item.itemID,
            title: item.title,
            pennyCents: penny,
            originalCents: original,
            brand: item.brand?.nilIfBlank,
            reports: item.reports.flatMap { Int($0) },
            states: item.states,
            stateReports: stateReports.isEmpty ? nil : stateReports,
            stateCount: stateCount ?? (item.states.isEmpty ? nil : item.states.count),
            lastSeen: item.lastSeen?.nilIfBlank,
            lastSeenDate: item.lastSeenAt.flatMap { Self.date(from: $0) },
            imageURL: item.image.flatMap(URL.init(string:)),
            sourceName: sourceName,
            sourceURL: URL(string: "https://www.pennycentral.com/sku/\(sku)")
        )
    }

    private static func date(from text: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let date = formatter.date(from: text) { return date }
        formatter.formatOptions = [.withInternetDateTime]
        return formatter.date(from: text)
    }
}

private extension Array {
    subscript(safe index: Int) -> Element? {
        indices.contains(index) ? self[index] : nil
    }
}
