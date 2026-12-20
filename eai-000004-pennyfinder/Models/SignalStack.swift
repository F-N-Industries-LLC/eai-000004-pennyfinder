import Foundation

/// One line of the signal scorecard for an item.
struct StackSignal: Hashable, Identifiable, Sendable {
    enum State: Sendable {
        /// The app saw it, or the user ticked it.
        case met
        /// The app looked and it is not there.
        case notMet
        /// Nothing to go on yet.
        case unknown
    }

    var id: String
    var title: String
    var detail: String
    var state: State
    /// Set for signals only the user can judge; tapping the row toggles it.
    var manual: ManualSignal?
    /// Set on the markdown row when the store's own page shows the bottom price, so the
    /// summary above the rows does not say that nothing points to it.
    var pageShowsBottomPrice = false
}

/// The guide's "signal stack": no single clue means much, two or three together are worth a
/// register test, and none of them is proof.
enum SignalStack {
    /// Percent off at which the cut counts as deep.
    static let deepCutPercent = 60

    static func build(snapshot: ProductSnapshot?, lead: PennyLead?, log: TrackLog?, now: Date = .now) -> [StackSignal] {
        var signals: [StackSignal] = []
        let tag = log?.datedTag ?? log?.latestTag
        // With no page and no report, the item's own history says whose it is.
        let retailer = snapshot?.retailer ?? lead?.retailer ?? log?.retailer ?? tag?.retailer ?? .homeDepot

        // 1. The tag date, which the guide trusts most. The 7 weeks are Home Depot's pattern,
        // so only a Home Depot tag can meet it. A Lowe's tag says how long the item has been
        // on clearance and is never ticked: Lowe's publishes no schedule to hold it against.
        let homeDepot = retailer == .homeDepot
        let dateTitle = homeDepot ? "Tag dated 7 weeks ago or more" : "Time on clearance"
        if let window = PennyWindow(tagDate: log?.tagDate) {
            let days = window.daysIn(now: now)
            let dated = "Tag dated \(window.tagDate.formatted(date: .abbreviated, time: .omitted))"
            if window.isAhead(now: now) {
                // A date still ahead is a tag printed before its markdown, or a misread.
                signals.append(StackSignal(
                    id: "tagDate", title: dateTitle,
                    detail: "\(dated), which has not come yet. Check the date against the tag.",
                    state: .unknown
                ))
            } else if homeDepot {
                let ago = days == 0 ? "today" : "\(days) day\(days == 1 ? "" : "s") ago"
                signals.append(StackSignal(
                    id: "tagDate", title: dateTitle,
                    detail: "\(dated), \(ago). \(window.onClearanceText(now: now)).",
                    state: days >= PennyWindow.earlyDays ? .met : .notMet
                ))
            } else {
                signals.append(StackSignal(
                    id: "tagDate", title: dateTitle,
                    detail: "\(dated). \(window.onClearanceText(now: now)). Lowe's publishes no markdown schedule, so this is how long and nothing more.",
                    state: .unknown
                ))
            }
        } else {
            signals.append(StackSignal(
                id: "tagDate", title: dateTitle,
                detail: "Scan the shelf tag in the Scan tab to read its date.",
                state: .unknown
            ))
        }

        // 2. The gap to the WAS price. Each percentage is only as good as the price under it:
        // a page that shows only the online price says nothing about the store's markdown,
        // and a tag whose price was worked out from its layout has no printed price at all.
        // A bottom price is not a stage of markdown either. It is never said as a percentage
        // and it does not tick this signal on its own, wherever it was seen: the row says
        // what the source shows, and stays open.
        let tagPrice = tag?.priceCents
        let tagAtBottom = tag.flatMap { tag in TagRules.isBottomPrice(tagPrice, for: tag.retailer) } ?? false
        let tagPercent = tag?.priceIsInferred == true || tagAtBottom ? nil : tag?.percentOff
        let pageHidden = snapshot?.clearancePriceHidden == true
        let pageAtBottom = snapshot.map { PennyAnalyzer.isBottomPrice($0) } ?? false
        let pagePercent = pageHidden || pageAtBottom || (snapshot?.priceCents ?? 0) <= 0 ? nil : snapshot?.percentOff
        let cutTitle = "Marked down \(deepCutPercent)% or more"
        if let percent = [tagPercent, pagePercent].compactMap({ $0 }).max() {
            signals.append(StackSignal(
                id: "deepCut", title: cutTitle,
                // A few cents against a large WAS price rounds to 100, which nothing sold is.
                detail: "\(percent >= 100 ? "Over 99%" : "\(percent)%") off the WAS price \(tagPercent == percent ? "on the shelf tag" : pageSource(snapshot)).",
                state: percent >= deepCutPercent ? .met : .notMet
            ))
        } else if let snapshot, pageAtBottom, let price = snapshot.priceCents {
            let amount = PennyAnalyzer.amountText(price)
            let was = snapshot.wasCents.map { " against a WAS price of \(Money.string($0))" } ?? ""
            signals.append(StackSignal(
                id: "deepCut", title: cutTitle,
                detail: snapshot.isThirdPartyRecord
                    ? "The \(snapshot.sourceLabel) record lists \(amount)\(was). That is the bottom price, not a markdown stage."
                    : "The store page shows \(amount)\(was). That is the bottom price, not a markdown stage.",
                state: .unknown, manual: nil, pageShowsBottomPrice: !snapshot.isThirdPartyRecord
            ))
        } else if let tag, let tagPrice, tagAtBottom, !tag.priceIsInferred {
            // What the tag prints, said as that. The register decides what it rings up at.
            let was = tag.wasCents.map { " against a WAS price of \(Money.string($0))" } ?? ""
            signals.append(StackSignal(
                id: "deepCut", title: cutTitle,
                detail: "Tag prints \(tagPrice)¢\(was). That is the bottom price, not a markdown stage. Only the register can confirm it.",
                state: .unknown
            ))
        } else if tag?.priceIsInferred == true {
            signals.append(StackSignal(
                id: "deepCut", title: cutTitle,
                detail: "Looks like a penny tag, but its price was not read. Only the register can confirm it.",
                state: .unknown
            ))
        } else if pageHidden {
            signals.append(StackSignal(
                id: "deepCut", title: cutTitle,
                detail: "The page shows only the online price. Read the shelf tag for the clearance price.",
                state: .unknown
            ))
        } else {
            signals.append(StackSignal(
                id: "deepCut", title: cutTitle,
                detail: "No WAS price seen yet on the tag or the store page.",
                state: .unknown
            ))
        }

        // 3. What other shoppers and records say. A report is a report: it is worded as what
        // shoppers said, with no claim about which stores they were in.
        if let lead {
            let cents = lead.pennyCents ?? PennyAnalyzer.pennyRangeCents(for: lead.retailer)
            var detail = "Reported at \(PennyAnalyzer.amountText(cents)) on \(PennyAnalyzer.listName(lead.sourceName))"
            if let reports = lead.reports, reports > 0 { detail += " by \(reports) shopper\(reports == 1 ? "" : "s")" }
            signals.append(StackSignal(
                id: "reported", title: "Reported by other shoppers",
                detail: detail + ". Reports from other shoppers, not a reading at your store.", state: .met
            ))
        } else if let snapshot, snapshot.isThirdPartyRecord, pageAtBottom, let price = snapshot.priceCents {
            // A record of the bottom price is a lead, like a report: a reason to test.
            signals.append(StackSignal(
                id: "reported", title: "Recorded at \(PennyAnalyzer.amountText(price))",
                detail: "\(snapshot.sourceLabel) recorded \(PennyAnalyzer.amountText(price)) at this store, \(snapshot.recordAgeText(now: now)). A record from earlier, not a live price and not a register scan.",
                state: .met
            ))
        } else if snapshot?.possiblePenny == true {
            signals.append(StackSignal(
                id: "reported", title: "Flagged as a possible penny",
                detail: "\(snapshot?.matchedRecord?.sourceName ?? snapshot?.sourceName ?? ClearanceFinderService.sourceName) flags it. That is their estimate, not a report from a register.",
                state: .met
            ))
        } else if retailer == .homeDepot {
            signals.append(StackSignal(
                id: "reported", title: "Reported by other shoppers",
                detail: "Not among the reported pennies loaded from \(PennyAnalyzer.listName(PennyListService.sourceName)).", state: .notMet
            ))
        }

        // 4. Priced, but the store says it has none.
        if let snapshot, !snapshot.isThirdPartyRecord {
            let priced = snapshot.priceCents != nil
            switch snapshot.inStock {
            case false? where priced:
                signals.append(StackSignal(
                    id: "unavailable", title: "Priced but shown as not available here",
                    detail: "\(snapshot.stockNote ?? "0 on hand") on \(siteName(snapshot.retailer)). Common on ordinary clearance too, so it only counts alongside other signals.",
                    state: .met
                ))
            case true?:
                signals.append(StackSignal(
                    id: "unavailable", title: "Priced but shown as not available here",
                    detail: "The site shows it in stock at your store.", state: .notMet
                ))
            default:
                signals.append(StackSignal(
                    id: "unavailable", title: "Priced but shown as not available here",
                    detail: "The page gave no clear stock status.", state: .unknown
                ))
            }
        } else {
            signals.append(StackSignal(
                id: "unavailable", title: "Priced but shown as not available here",
                detail: "Not checked on the store's page yet.", state: .unknown
            ))
        }

        // 5. Still dropping, from the user's own history. A drop is only read off one source's
        // own readings (`TrackLog.series(from:)`): a shelf tag below the page price, or a
        // record that disagrees with the page, is not the price dropping.
        if let log, let trend = droppingTrend(in: log) {
            let changes = trend.steps - 1
            signals.append(StackSignal(
                id: "dropping", title: "Price has dropped since you started tracking",
                detail: trend.last < trend.first
                    ? "From \(PennyAnalyzer.amountText(trend.first)) to \(PennyAnalyzer.amountText(trend.last)) \(place(trend.source)), over \(changes) change\(changes == 1 ? "" : "s")."
                    : "No drop \(place(trend.source)) since you started tracking it.",
                state: trend.last < trend.first ? .met : .notMet
            ))
        }

        // The rest only someone in the aisle can see.
        for manual in ManualSignal.allCases {
            signals.append(StackSignal(
                id: "manual-\(manual.rawValue)", title: manual.title(for: retailer), detail: manual.detail,
                state: log?.signals.contains(manual) == true ? .met : .unknown, manual: manual
            ))
        }
        return signals
    }

    /// The first and last price of one source's own series, and how many steps it has: the
    /// first source whose price fell, else the first with two or more steps to compare. Nil
    /// when no source has been read at two different prices.
    private static func droppingTrend(in log: TrackLog) -> (source: PriceObservation.Source, first: Int, last: Int, steps: Int)? {
        let trends = [PriceObservation.Source.site, .tag, .record, .register].compactMap { source in
            let steps = log.series(from: source)
            if steps.count >= 2, let first = steps.first?.priceCents, let last = steps.last?.priceCents {
                return (source: source, first: first, last: last, steps: steps.count)
            }
            return nil
        }
        return trends.first { $0.last < $0.first } ?? trends.first
    }

    /// Whose page a page percentage came from: the store's own, or a third party's record,
    /// which has an age ("in the PennyCentral record, updated 2 days ago").
    private static func pageSource(_ snapshot: ProductSnapshot?) -> String {
        guard let snapshot, snapshot.isThirdPartyRecord else { return "on the store page" }
        let age = (snapshot.checkedText?.nilIfBlank ?? "Updated \(snapshot.dataDate.agoText)").lowercased()
        return "in the \(snapshot.sourceLabel) record, \(age)"
    }

    /// "homedepot.com", as the rows write it.
    private static func siteName(_ retailer: Retailer) -> String {
        retailer.host.hasPrefix("www.") ? String(retailer.host.dropFirst(4)) : retailer.host
    }

    private static func place(_ source: PriceObservation.Source) -> String {
        switch source {
        case .site: "on the store page"
        case .tag: "on its shelf tags"
        case .record: "in the PennyCentral record"
        case .register: "in your register results"
        }
    }

    static func metCount(_ signals: [StackSignal]) -> Int {
        signals.count { $0.state == .met }
    }

    /// What the count means, in the guide's terms.
    static func verdict(_ signals: [StackSignal], retailer: Retailer) -> String {
        let bottom = retailer == .lowes ? "2¢" : "1¢"
        // The page itself shows the bottom price: the signals are beside the point.
        if signals.contains(where: \.pageShowsBottomPrice) {
            return "The store page already shows \(bottom). Only the register can confirm it."
        }
        switch metCount(signals) {
        case 0: return "Nothing points to \(bottom) yet."
        case 1: return "One signal on its own means little. Look for a second."
        case 2: return "Two signals. Worth a look next time you're in the store."
        default: return "Three or more signals. Worth a register test; still not proof."
        }
    }
}
