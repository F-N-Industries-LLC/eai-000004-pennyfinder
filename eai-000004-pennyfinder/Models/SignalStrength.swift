import Foundation

/// How much points to an item, as one figure, so items can be set against each other.
///
/// The scorecard on an item's page lists its signals one by one. This adds them up, each
/// with a weight, so a list can show which items have more going for them and can be put in
/// that order. It is a way to choose what to look at first. It is not a chance of anything:
/// the strongest item on the list can still ring up at its clearance price, and only the
/// register shows a penny.
struct SignalStrength: Hashable, Sendable {
    enum Tier: Int, Comparable, CaseIterable, Sendable {
        /// Nothing the app counts as a signal.
        case none
        /// One signal on its own.
        case weak
        /// A couple of signals, or one well-supported one.
        case fair
        /// About three signals or more: what the guide calls worth a register test.
        case strong
        /// The store's own page shows the bottom price. Beyond signals; still not a sale.
        case shown

        static func < (lhs: Tier, rhs: Tier) -> Bool { lhs.rawValue < rhs.rawValue }

        var label: String {
            switch self {
            case .none: "No signals yet"
            case .weak: "Weak signals"
            case .fair: "Some signals"
            case .strong: "Strong signals"
            case .shown: "Bottom price on the store page"
            }
        }

        /// One word, for a row.
        var word: String {
            switch self {
            case .none: "None yet"
            case .weak: "Weak"
            case .fair: "Some"
            case .strong: "Strong"
            case .shown: "Shown"
            }
        }

        /// How many of the meter's four bars are lit.
        var bars: Int { rawValue }
    }

    /// 0 to 100. Only meaningful against another item's score.
    var score: Int
    var tier: Tier
    /// Scorecard signals met, of how many.
    var met: Int
    var total: Int
    /// What the score is made of, in a few words each, the heaviest first:
    /// "41 reports", "seen today", "none on hand, still priced".
    var highlights: [String]

    static let none = SignalStrength(score: 0, tier: .none, met: 0, total: 0, highlights: [])
}

/// Turns an item's scorecard into a `SignalStrength`.
///
/// The signals are `SignalStack`'s, unchanged: this only weighs them. The weights follow
/// what PennyCentral's guide says about each (the tag date is trusted most; "priced but not
/// available" counts only beside others), and a shopper report weighs more the more reports
/// there are, the more recent the latest is, and when some are from the user's own state.
enum SignalRanker {
    /// What each kind of signal is worth when met.
    enum Weight {
        static let tagDate = 24
        static let deepCut = 18
        /// Added to `deepCut` at 80% off or more.
        static let veryDeepCut = 4
        static let reported = 16
        static let recordedBottom = 30
        static let possiblePenny = 16
        static let unavailable = 12
        static let dropping = 12
        static let manual = 7
    }

    /// Score at which an item is called strong, and has some signals.
    static let strongScore = 55
    static let someScore = 30
    static let weakScore = 12

    /// The snapshot as evidence of a markdown. Home Depot's in-store clearance listing shows
    /// only the online price, so no depth is read from it (the item page does the same).
    static func evidence(_ snapshot: ProductSnapshot?) -> ProductSnapshot? {
        guard var snapshot else { return nil }
        if snapshot.clearancePriceHidden { snapshot.wasCents = nil }
        return snapshot
    }

    static func strength(
        snapshot: ProductSnapshot?, lead: PennyLead?, log: TrackLog?, homeState: String? = nil, now: Date = .now
    ) -> SignalStrength {
        let evidence = evidence(snapshot)
        let signals = SignalStack.build(snapshot: evidence, lead: lead, log: log, now: now)
        var parts: [(weight: Int, text: String)] = []
        var manualTicks = 0

        for signal in signals where signal.state == .met {
            switch signal.id {
            case "tagDate":
                let weeks = PennyWindow(tagDate: log?.tagDate).map { $0.daysIn(now: now) / 7 } ?? 0
                parts.append((Weight.tagDate, "tag \(weeks) week\(weeks == 1 ? "" : "s") old"))
            case "deepCut":
                let percent = deepestCut(snapshot: evidence, log: log)
                let extra = (percent ?? 0) >= 80 ? Weight.veryDeepCut : 0
                parts.append((Weight.deepCut + extra, percent.map { "\(min($0, 99))% off" } ?? "deep markdown"))
            case "reported":
                if let lead {
                    parts += reportParts(lead, homeState: homeState, now: now)
                } else if let evidence, evidence.isThirdPartyRecord, PennyAnalyzer.isBottomPrice(evidence), let price = evidence.priceCents {
                    parts.append((Weight.recordedBottom, "recorded at \(PennyAnalyzer.amountText(price))"))
                } else {
                    parts.append((Weight.possiblePenny, "possible penny flag"))
                }
            case "unavailable":
                parts.append((Weight.unavailable, "none on hand, still priced"))
            case "dropping":
                parts.append((Weight.dropping, "price dropped"))
            default:
                if signal.manual != nil { manualTicks += 1 }
            }
        }
        if manualTicks > 0 {
            parts.append((Weight.manual * manualTicks, "\(manualTicks) seen in the aisle"))
        }

        let met = SignalStack.metCount(signals)
        // The store page itself shows the bottom price: the signals are beside the point.
        if signals.contains(where: \.pageShowsBottomPrice) {
            let bottom = (evidence?.priceCents).map { PennyAnalyzer.amountText($0) } ?? "the bottom price"
            let rest = parts.sorted { $0.weight > $1.weight }.map(\.text)
            return SignalStrength(score: 100, tier: .shown, met: met, total: signals.count, highlights: ["store page shows \(bottom)"] + rest)
        }

        let score = min(parts.reduce(0) { $0 + $1.weight }, 99)
        let tier: SignalStrength.Tier = switch score {
        case strongScore...: .strong
        case someScore..<strongScore: .fair
        case weakScore..<someScore: .weak
        default: .none
        }
        // A stable order: heaviest first, and as built where two weigh the same.
        let ordered = parts.enumerated().sorted { lhs, rhs in
            lhs.element.weight != rhs.element.weight ? lhs.element.weight > rhs.element.weight : lhs.offset < rhs.offset
        }.map(\.element.text)
        return SignalStrength(score: score, tier: tier, met: met, total: signals.count, highlights: ordered)
    }

    /// A shopper report, in parts: the report itself, then how many, how recent, how local.
    private static func reportParts(_ lead: PennyLead, homeState: String?, now: Date) -> [(weight: Int, text: String)] {
        var parts: [(weight: Int, text: String)] = []
        if let reports = lead.reports, reports > 0 {
            // The report and its count are one thing to read: "41 reports".
            parts.append((Weight.reported + min(reports, 20) / 2, "\(reports) report\(reports == 1 ? "" : "s")"))
        } else {
            parts.append((Weight.reported, "reported penny"))
        }
        if let date = lead.lastSeenDate, date <= now {
            let days = now.timeIntervalSince(date) / 86_400
            let weight = days <= 2 ? 8 : days <= 7 ? 6 : days <= 14 ? 4 : days <= 30 ? 2 : 0
            let text = days < 1 ? "seen today" : days < 2 ? "seen yesterday" : "seen \(Int(days)) days ago"
            // An old report is still said, at no weight, so the age is never hidden.
            parts.append((weight, text))
        }
        if let homeState, let here = lead.stateReports?[homeState], here > 0 {
            parts.append((here >= 3 ? 6 : 4, "\(here) in \(homeState)"))
        }
        return parts
    }

    /// The deepest markdown the scorecard could have used: the shelf tag's or the page's.
    private static func deepestCut(snapshot: ProductSnapshot?, log: TrackLog?) -> Int? {
        let tag = log?.datedTag ?? log?.latestTag
        let tagAtBottom = tag.map { TagRules.isBottomPrice($0.priceCents, for: $0.retailer) } ?? false
        let tagPercent = tag?.priceIsInferred == true || tagAtBottom ? nil : tag?.percentOff
        let pagePercent: Int? = if let snapshot, !PennyAnalyzer.isBottomPrice(snapshot), (snapshot.priceCents ?? 0) > 0 {
            snapshot.percentOff
        } else {
            nil
        }
        return [tagPercent, pagePercent].compactMap { $0 }.max()
    }

    /// How much one scorecard row counts, for ordering the rows and labelling them.
    static func weight(of signal: StackSignal) -> Int {
        switch signal.id {
        case "tagDate": Weight.tagDate
        case "deepCut": Weight.deepCut
        case "reported": Weight.reported
        case "unavailable": Weight.unavailable
        case "dropping": Weight.dropping
        default: Weight.manual
        }
    }

    /// "Counts most", "Counts", "Counts a little": how a row's weight is said beside it.
    static func weightLabel(for signal: StackSignal) -> String {
        switch weight(of: signal) {
        case 20...: "Counts most"
        case 12..<20: "Counts"
        default: "Counts a little"
        }
    }
}
