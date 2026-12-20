import Foundation

/// How promising an item looks, from "the page shows a penny price" down to "regular price".
struct PennyVerdict: Hashable, Sendable {
    enum Level: Int, Comparable, Sendable {
        case regular = 0
        case deal
        case clearance
        case finalMarkdown
        /// A third-party record flags it as possibly at the bottom price. An estimate.
        case possiblePenny
        case pennyLead
        case penny

        static func < (lhs: Level, rhs: Level) -> Bool { lhs.rawValue < rhs.rawValue }

        var label: String {
            switch self {
            case .penny: "PENNY PRICE"
            case .pennyLead: "REPORTED PENNY"
            case .possiblePenny: "POSSIBLE PENNY"
            case .finalMarkdown: "LATE MARKDOWN"
            case .clearance: "MARKDOWN"
            case .deal: "ON SALE"
            case .regular: "REGULAR PRICE"
            }
        }
    }

    var level: Level
    /// 0–100, used to rank lists.
    var score: Int
    /// Plain-language reasons, strongest first.
    var reasons: [String]
    /// Wording for the badge where the level's own label would say more than is known:
    /// "2¢ PRICE" at Lowe's (which has no penny program), "PENNY RECORD" for a third party's
    /// record of a bottom price (on its own, or matched to a page that shows another price),
    /// "IN-STORE CLEARANCE" when only the online price is shown,
    /// "NO PRICE SHOWN" when the page gave no price at all,
    /// "CLEARANCE NEARBY" for an item the site does not mark as clearance at this store.
    /// Nil means the level's label stands.
    var title: String? = nil

    /// What the badge should read.
    var badgeTitle: String { title ?? level.label }
}

/// Pure rules that turn a page snapshot (plus an optional community report) into a verdict.
///
/// The rules follow the PennyCentral guide (pennycentral.com/guide, as updated August 2026):
/// - A penny item is a "missed pull": stock the store meant to remove that is still out. It is
///   priced store by store and never advertised; the register scan is the only proof, and the
///   retailer's site usually keeps showing a normal price for it.
/// - Community lists are leads from other shoppers, not confirmations.
/// - Markdowns come in rough stages: a first cut of about 10 to 25% (too shallow to chase), a
///   middle one of about 30 to 50%, and a late one of about 60 to 90%, which is close to the pull.
///   The guide calls this a mental model, not a schedule.
/// - Price endings (.06, .03 and so on) are NOT used. The guide says the old ending "ladder"
///   no longer holds, and that a price ending in .01 is a later markdown, not a penny.
/// - A price is only called a penny when the store's own page actually showed one. A shopper's
///   report, a third party's "possible penny" flag and a third party's record of a bottom price
///   are kept apart from that and from each other: none of them reaches the `penny` level.
/// - A reported penny that the site shows as unavailable at the store, while still priced, is
///   a signal rather than a dead end: missed stock often sits on overhead shelves.
/// - What is not known is not guessed. Home Depot's online price for an in-store clearance
///   item is not its clearance price, so it gives no markdown depth. A WAS price equal to the
///   price is not a markdown. A bottom price is not worded as a percentage off. A record that
///   gives no age is said to give none.
enum PennyAnalyzer {
    /// A Home Depot penny is $0.01 in total. Lowe's has no published penny program; shoppers
    /// report written-off items ringing up at exactly $0.02 there. A price that merely ends in
    /// .02 (such as $1.02) is ordinary clearance.
    static func pennyRangeCents(for retailer: Retailer) -> Int {
        retailer == .homeDepot ? 1 : 2
    }

    /// Percent off at which a markdown counts as late-stage, and as middle-stage.
    static let lateMarkdownPercent = 60
    static let middleMarkdownPercent = 30

    /// "1¢" or "2¢" for a bottom price; "$8.74" for anything else. Every amount the Tracker
    /// and the item page show goes through this, so a bottom price is never written "$0.01".
    static func amountText(_ cents: Int) -> String {
        cents >= 0 && cents < 10 ? "\(cents)¢" : Money.string(cents)
    }

    /// The community list as a sentence names it: "PennyCentral's Penny List".
    static func listName(_ sourceName: String) -> String {
        sourceName.localizedCaseInsensitiveContains("Penny List") ? sourceName : "\(sourceName)'s Penny List"
    }

    /// True when the price is exactly the retailer's bottom price: 1¢ at Home Depot, 2¢ at
    /// Lowe's (1¢ at Lowe's is not its bottom price). A price of nothing is a page that failed
    /// to show one, not the bottom price, and Home Depot's online price for an in-store
    /// clearance item is not the store's price.
    static func isBottomPrice(_ snapshot: ProductSnapshot) -> Bool {
        isBottomPrice(snapshot.knownPriceCents, for: snapshot.retailer)
    }

    /// The rule for any amount: exactly the retailer's bottom price.
    static func isBottomPrice(_ cents: Int?, for retailer: Retailer) -> Bool {
        guard let cents else { return false }
        return cents == pennyRangeCents(for: retailer)
    }

    static func evaluate(_ snapshot: ProductSnapshot, lead: PennyLead? = nil, now: Date = .now) -> PennyVerdict {
        var reasons: [String] = []
        var level = PennyVerdict.Level.regular
        var score = 0
        var title: String?

        func raise(_ candidate: PennyVerdict.Level) {
            if candidate > level { level = candidate }
        }

        // A price of zero or less is a page that failed to show one: it gives no depth.
        let percent = (snapshot.priceCents ?? 0) > 0 ? snapshot.percentOff : nil
        let pennyRangeCents = pennyRangeCents(for: snapshot.retailer)
        let isRecord = snapshot.isThirdPartyRecord
        let isBottom = isBottomPrice(snapshot)
        let recordAge = snapshot.recordAgeText(now: now)

        if isBottom, let price = snapshot.priceCents {
            if isRecord {
                // Someone else's earlier record of a bottom price is a strong lead. It is not
                // the price at this store now, so it never reaches the penny level.
                raise(.possiblePenny)
                score = 80
                title = "\(snapshot.retailer == .lowes ? amountText(price) : "PENNY") RECORD"
                reasons.append("\(snapshot.sourceLabel) recorded \(amountText(price)) at this store, \(recordAge). A record from earlier, not a live price and not a register scan.")
            } else {
                raise(.penny)
                score = 100
                if snapshot.retailer == .lowes {
                    title = "\(amountText(price)) PRICE"
                    reasons.append("The store page shows \(amountText(price)). Shoppers report that 2¢ at Lowe's marks an item as written off, and that many stores will not sell it.")
                } else {
                    reasons.append("The store page shows \(amountText(price)).")
                }
            }
        } else if let shown = snapshot.priceCents, shown <= 0 {
            title = "NO PRICE SHOWN"
            reasons.append("\(isRecord ? "The \(snapshot.sourceLabel) record" : "The store page") shows no usable price (zero or less). That is a price that failed to show, not the bottom price.")
        } else if isRecord, let price = snapshot.priceCents {
            reasons.append("\(snapshot.sourceLabel) recorded \(amountText(price)) at this store, \(recordAge). A record from earlier, not a live price.")
        }

        // What a matched third-party record said, beside what the page says.
        reasons += snapshot.matchedRecordLines(now: now)
        if !isRecord, !isBottom, snapshot.matchedRecord?.isBottomPrice(for: snapshot.retailer) == true {
            // The record of a bottom price is as strong a lead with the page read as without
            // it: the site usually keeps showing a normal price for a penny item. It is still
            // a record, so it stops at the level a record alone gets, worded as a record.
            raise(.possiblePenny)
            score = max(score, 75)
            title = "\(snapshot.retailer == .lowes ? amountText(snapshot.matchedRecord?.priceCents ?? pennyRangeCents) : "PENNY") RECORD"
        }

        if snapshot.possiblePenny == true, level < .penny {
            raise(.possiblePenny)
            score = max(score, 66)
            // The flag is the record's, whichever snapshot carries it; say whose and how old.
            let who = snapshot.matchedRecord?.sourceName ?? snapshot.sourceName ?? ClearanceFinderService.sourceName
            let age = isRecord ? recordAge : snapshot.matchedRecord?.ageText(now: now)
            reasons.append("\(who) flags it as a possible penny\(age.map { " (their record: \($0))" } ?? ""). That is their estimate from its markdown history, not a register scan; expect some of these to ring at the clearance price.")
        }

        if let lead {
            raise(.pennyLead)
            var text = "Reported at \(amountText(lead.pennyCents ?? pennyRangeCents)) on \(listName(lead.sourceName))"
            if let reports = lead.reports, reports > 0 {
                text += " by \(reports) shopper\(reports == 1 ? "" : "s")"
            }
            if let lastSeen = lead.lastSeen?.nilIfBlank {
                // The list writes "Yesterday"; inside a sentence it is "yesterday".
                text += ", last seen \(lastSeen.lowercased())"
            }
            reasons.append(text + ". Shopper reports are leads, not the price at your store.")
            if !lead.states.isEmpty, let state = snapshot.storeState, lead.states.contains(state) {
                reasons.append("Includes reports from \(state).")
                score += 5
            }
            score = max(score, 70 + min(lead.reports ?? 0, 15))
            if !isRecord, let price = snapshot.knownPriceCents, !isBottomPrice(price, for: snapshot.retailer) {
                reasons.append("The site still lists \(amountText(price)). PennyCentral's guide says a penny price is set store by store and only shows when the package is scanned at the register.")
            }
        }

        if snapshot.clearanceElsewhere {
            // On the listing because a nearby store has it on clearance: nothing here says
            // this store has marked it down, so no markdown stage is read into its price.
            reasons.append(snapshot.inStock == true
                ? "On Home Depot's in-store clearance listing, which also covers nearby stores. The card does not mark it as clearance at this store, so it is most likely on clearance at a store nearby."
                : "On Home Depot's in-store clearance listing, which also covers nearby stores. The site shows none on hand at this store, so the clearance is most likely at a store nearby.")
        } else if isBottom {
            // A bottom price is not a stage of markdown, and is not worded as a percentage.
        } else if let percent {
            let whose = isRecord ? " in the \(snapshot.sourceLabel) record" : ""
            // The stages, and what they say about a pull or a penny, are the PennyCentral
            // guide's model of Home Depot. A Lowe's markdown is given its depth and no more.
            let isHomeDepot = snapshot.retailer == .homeDepot
            if percent >= lateMarkdownPercent {
                raise(.finalMarkdown)
                score = max(score, 60 + percent / 5)
                reasons.append("\(percent)% off\(whose). " + (isHomeDepot
                    ? "PennyCentral's guide calls 60 to 90% off a late markdown. Worth checking often."
                    : "A deep markdown."))
            } else if percent >= middleMarkdownPercent {
                raise(.clearance)
                score = max(score, 35 + percent / 3)
                // Stage names are the guide's, for Home Depot only: a Lowe's markdown gets its depth.
                reasons.append("\(percent)% off\(whose)." + (isHomeDepot
                    ? " PennyCentral's guide calls 30 to 50% off a middle markdown. Look for the next cut."
                    : ""))
            } else if percent > 0 {
                raise(snapshot.clearanceFlag ? .clearance : .deal)
                score = max(score, snapshot.clearanceFlag ? 35 + percent / 3 : percent)
                reasons.append("\(percent)% off\(whose)." + (isHomeDepot
                    ? " PennyCentral's guide calls 10 to 25% off an early markdown, usually too shallow to chase."
                    : ""))
            }
        } else if snapshot.clearanceFlag {
            raise(.clearance)
            score = max(score, 40)
        }

        if snapshot.clearanceFlag {
            reasons.append(isRecord
                ? "\(snapshot.sourceLabel) lists it as clearance at this store."
                : "The page marks this item as clearance.")
        }

        switch snapshot.inStock {
        case true?:
            if level >= .clearance { score += 8 }
            if let stock = snapshot.stock, level >= .possiblePenny {
                if isRecord {
                    reasons.append("\(snapshot.sourceLabel)'s record lists \(stock) on hand at this store\(snapshot.locationInStore.map { ", \($0)" } ?? ""), \(recordAge). Not a live count.")
                } else {
                    // A shelf location borrowed from a record is named as that in the lines above.
                    let place = snapshot.matchedRecord?.suppliedLocation == true ? nil : snapshot.locationInStore
                    reasons.append("\(stock) on hand at this store\(place.map { ", \($0)" } ?? ""). Shoppers report that site counts often run a unit low.")
                }
            }
        case false?:
            if level >= .possiblePenny {
                // The guide counts "priced but not available in store" as a signal to stack.
                score += 5
                reasons.append(isRecord
                    ? "\(snapshot.sourceLabel)'s record shows none on hand here, \(recordAge). That can be a signal, not a dead end: missed stock often sits on the overhead shelves or a nearby bay."
                    : "Shown as not available here while still priced. That can be a signal, not a dead end: missed stock often sits on the overhead shelves or a nearby bay.")
            } else {
                score -= 10
            }
        case nil:
            break
        }

        if level == .regular, reasons.isEmpty {
            reasons.append("No markdown or penny report found for this item.")
        }

        // Badge wording where the level's own label would say more than is known.
        if title == nil {
            if snapshot.clearanceElsewhere, level == .regular {
                title = "CLEARANCE NEARBY"
            } else if level == .regular, snapshot.priceCents == nil {
                // No price was read: "regular price" would say more than is known.
                title = "NO PRICE SHOWN"
            } else if snapshot.clearancePriceHidden, level == .clearance {
                // Marked clearance, but the depth of the cut is not shown.
                title = "IN-STORE CLEARANCE"
            } else if snapshot.retailer == .lowes, level == .finalMarkdown {
                // "Late" is a stage of Home Depot's markdown run. Lowe's publishes none.
                title = "DEEP MARKDOWN"
            }
        }

        return PennyVerdict(level: level, score: min(max(score, 0), 100), reasons: reasons, title: title)
    }
}
