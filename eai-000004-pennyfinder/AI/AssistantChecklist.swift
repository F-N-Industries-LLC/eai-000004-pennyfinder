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
        /// The department the assistant put the item in, when it said.
        var department: StoreDepartment?
        /// Words for the kind of item ("solar path light"), when the assistant gave them:
        /// what the app searches the store's site for to find where such things are shelved.
        var kind: String?
        /// The name on the store's map the assistant put the item under.
        var shelfLabel: String?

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

    /// The items by where to walk, in walking order: aisles lowest first, an aisle the item
    /// is known to be in ahead of one it is only near, then departments with no aisle read.
    /// Every item has a place to go to (`ItemPlace`), so there is no group of leftovers.
    var stops: [Stop] {
        var groups: [String: (heading: String, order: String, items: [Item])] = [:]
        for item in items {
            let stop = item.place.stop
            groups[stop.id, default: (stop.heading, stop.order, [])].items.append(item)
        }
        return groups
            .sorted { $0.value.order != $1.value.order ? $0.value.order < $1.value.order : $0.key < $1.key }
            .map { Stop(id: $0.key, heading: $0.value.heading, items: $0.value.items) }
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
