import Foundation

/// A list of items to check in one store: what the assistant hands back.
///
/// The assistant chooses the items, their order, and a sentence on each. Everything else on
/// a row (the SKU, the price, the aisle, the stock, the signal meter) is the app's own
/// record of the item, read from `entry`.
struct AssistantChecklist: Identifiable {
    enum Priority: String, CaseIterable, Sendable {
        case first
        case then
        case ifTime = "if_time"

        var label: String {
            switch self {
            case .first: "Check first"
            case .then: "Then"
            case .ifTime: "If there's time"
            }
        }
    }

    /// Who put the list together.
    enum Maker: Equatable {
        /// A Claude model, by its display name.
        case claude(String)
        /// The app itself, by signal strength, with nothing sent anywhere.
        case onDevice
        /// Sample data: the app itself, over invented items.
        case sample

        var label: String {
            switch self {
            case .claude(let name): "Chosen by \(name)"
            case .onDevice: "Ranked on this phone by signal strength"
            case .sample: "Sample list, ranked on this phone"
            }
        }
    }

    struct Item: Identifiable {
        var entry: AssistantCatalog.Entry
        var place: AssistantCatalog.Place
        /// The store SKU, when any source knows it: the number to hold against the shelf tag.
        var sku: String?
        var reason: String
        var action: String
        var priority: Priority
        /// The assistant read the item's page at the store while making this list.
        var checkedLive = false

        var id: String { entry.id }
    }

    /// The items in one aisle, for walking the store.
    struct Stop: Identifiable {
        var id: String
        var heading: String
        var items: [Item]
    }

    let id = UUID()
    var title: String
    var summary: String
    /// What the user asked for, in their words.
    var request: String
    var retailer: Retailer
    var store: Store?
    var items: [Item]
    var tips: [String]
    var maker: Maker
    var usage: AssistantUsage?
    var made = Date.now

    /// The items by aisle, in walking order: numbered aisles lowest first, then lettered
    /// ones, then guesses, then those with no place known.
    var stops: [Stop] {
        var known: [String: [Item]] = [:]
        var guessed: [String: [Item]] = [:]
        var unknown: [Item] = []
        for item in items {
            if let spot = item.place.spot {
                known[spot.aisle, default: []].append(item)
            } else if let estimate = item.place.estimate {
                guessed[estimate.aisle, default: []].append(item)
            } else {
                unknown.append(item)
            }
        }
        func ordered(_ groups: [String: [Item]]) -> [(aisle: String, items: [Item])] {
            groups.map { (aisle: $0.key, items: $0.value) }
                .sorted { StoreAreaGuide.walkKey($0.aisle) < StoreAreaGuide.walkKey($1.aisle) }
        }
        var stops = ordered(known).map { Stop(id: "a:\($0.aisle)", heading: "Aisle \($0.aisle)", items: $0.items) }
        stops += ordered(guessed).map { Stop(id: "g:\($0.aisle)", heading: "Maybe aisle \($0.aisle)", items: $0.items) }
        if !unknown.isEmpty { stops.append(Stop(id: "none", heading: "Place not known", items: unknown)) }
        return stops
    }

    /// The items under their priority, in the order given.
    var byPriority: [Stop] {
        let groups = Priority.allCases.filter { priority in items.contains { $0.priority == priority } }
        return groups.map { priority in
            // "Then" and "If there's time" follow something. With nothing marked to check
            // first, the group that leads is simply the list.
            let leadsUnranked = priority == groups.first && priority != .first
            return Stop(
                id: "p:\(priority.rawValue)", heading: leadsUnranked ? "Check these" : priority.label,
                items: items.filter { $0.priority == priority }
            )
        }
    }
}
