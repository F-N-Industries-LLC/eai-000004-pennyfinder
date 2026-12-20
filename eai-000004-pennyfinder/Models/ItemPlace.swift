import Foundation

/// Where to look for one item at the user's store.
///
/// There is always an answer, and each is worded as what it is. From the firmest down:
/// the item's own aisle and bay, from any reading of it at this store, however old; the
/// aisle of items like it that the app has read here; the aisle of a similar item found on
/// the store's site for this one; the aisle the store's own map gives that kind of thing;
/// the aisles this store keeps the item's department in; the department by name; and, when
/// not even that can be told, who in the store can look the bay up. No number is ever made
/// up: an aisle shown is one a page gave for this store.
struct ItemPlace: Hashable, Sendable {
    enum Basis: Hashable, Sendable {
        /// The item's own aisle and bay, from a reading of this item at this store.
        case own(StoreAreaGuide.Spot)
        /// The aisle of similar items the app has read at this store.
        case similar(StoreAreaGuide.Estimate)
        /// The place of one similar item, looked up on the store's site for this one. The
        /// spot's source is that similar item.
        case lookedUp(StoreAreaGuide.Spot)
        /// Where the store's own map puts this kind of thing. `name` is the map's name for
        /// it ("Ceiling fans") or, when `byDepartment`, the item's department, whose kinds
        /// the map spreads over `aisles`.
        case mapped(name: String, aisles: [String], byDepartment: Bool)
        /// The item's department. `aisles` are where this store's readings put that
        /// department, in walking order, and may be empty; `count` is how many readings
        /// that rests on.
        case department(StoreDepartment, aisles: [String], count: Int)
        /// Nothing says which department it belongs to.
        case unplaced
    }

    var basis: Basis

    init(_ basis: Basis) { self.basis = basis }

    /// The item's own place, when a reading gave one.
    var spot: StoreAreaGuide.Spot? {
        if case .own(let spot) = basis { return spot }
        return nil
    }

    /// The aisle held items like it are in, when that is what the place rests on.
    var estimate: StoreAreaGuide.Estimate? {
        if case .similar(let estimate) = basis { return estimate }
        return nil
    }

    /// True for the item's own aisle and bay. Everything else is an estimate.
    var isOwn: Bool { spot != nil }
    var isEstimate: Bool { !isOwn }

    /// The aisle to walk to, when the place names one.
    var aisle: String? {
        switch basis {
        case .own(let spot), .lookedUp(let spot): spot.aisle
        case .similar(let estimate): estimate.aisle
        case .mapped(_, let aisles, _): aisles.first
        case .department(_, let aisles, _): aisles.first
        case .unplaced: nil
        }
    }

    /// Every aisle the place names, for marking on the store's map.
    var aisles: [String] {
        switch basis {
        case .own(let spot), .lookedUp(let spot): [spot.aisle]
        case .similar(let estimate): [estimate.aisle] + (estimate.otherAisle.map { [$0] } ?? [])
        case .mapped(_, let aisles, _): aisles
        case .department(_, let aisles, _): aisles
        case .unplaced: []
        }
    }

    /// How much a live look-up could still add: nothing to an item's own place.
    var isWorthLookingUp: Bool { !isOwn }

    /// True when the place already names an aisle or two firmly enough that searching the
    /// store's site for a similar item would add little.
    var isNarrow: Bool {
        switch basis {
        case .own, .lookedUp: true
        case .similar(let estimate): estimate.confidence == .likely
        case .mapped(_, let aisles, let byDepartment): !byDepartment && aisles.count <= 2
        case .department, .unplaced: false
        }
    }

    /// The place in a few words: "Aisle 51, Bay 11", "Near aisle 12", "Lighting & fans:
    /// aisles 18 and 19", "Tools department".
    var text: String {
        switch basis {
        case .own(let spot):
            return spot.text
        case .similar(let estimate):
            return estimate.confidence == .likely ? "Near aisle \(estimate.aisle)" : "Maybe near aisle \(estimate.aisle)"
        case .lookedUp(let spot):
            return "Near \(spot.text.prefix(1).lowercased() + spot.text.dropFirst())"
        case .mapped(let name, let aisles, _):
            return "\(name): \(Self.list(aisles))"
        case .department(let department, let aisles, _):
            guard !aisles.isEmpty else { return "\(department.label) department" }
            return "\(department.label): \(Self.list(aisles))"
        case .unplaced:
            return "Ask an associate for its bay"
        }
    }

    /// What the place rests on, in a line, for under it. Nil for an aisle the store's own
    /// page gave recently, which needs no explaining.
    func note(now: Date = .now) -> String? {
        switch basis {
        case .own(let spot):
            let source = spot.source
            if source.isThirdPartyRecord {
                return "From the \(source.sourceLabel) record, \(source.recordAgeText(now: now))"
            }
            guard now.timeIntervalSince(source.fetchedAt) > 86_400 else { return nil }
            return "Where the store's page put it \(AssistantText.ago(source.fetchedAt, now: now))"
        case .similar(let estimate):
            let like = estimate.basis.first.map { Self.short($0.title) } ?? "similar items"
            var text = estimate.basis.count > 1 ? "Where similar items are, such as \(like)" : "Where a similar item is: \(like)"
            if let other = estimate.otherAisle { text += ". Some are in aisle \(other)" }
            return text
        case .lookedUp(let spot):
            return "A similar item is shelved there: \(Self.short(spot.source.title))"
        case .mapped(let name, let aisles, let byDepartment):
            let where_ = aisles.count == 1 ? "that aisle" : "those aisles"
            return byDepartment
                ? "The store's own map puts \(name.lowercased()) in \(where_)"
                : "The store's own map marks \(where_) “\(name)”"
        case .department(let department, let aisles, let count):
            guard !aisles.isEmpty else { return "No aisle read for this department at this store yet. Follow the overhead signs" }
            return "Where this store keeps \(department.label.lowercased()), from \(count) item\(count == 1 ? "" : "s") read here"
        case .unplaced:
            return "No page gives its aisle. Staff can look the bay up from the SKU"
        }
    }

    /// A heading for a list grouped by where to walk, and the key that orders the groups:
    /// aisles in walking order, then departments by name, then the rest.
    var stop: (id: String, heading: String, order: String) {
        switch basis {
        case .own(let spot):
            ("a:\(spot.aisle)", "Aisle \(spot.aisle)", "0\(StoreAreaGuide.walkKey(spot.aisle))0")
        case .similar(let estimate):
            ("n:\(estimate.aisle)", "Near aisle \(estimate.aisle)", "0\(StoreAreaGuide.walkKey(estimate.aisle))1")
        case .lookedUp(let spot):
            ("n:\(spot.aisle)", "Near aisle \(spot.aisle)", "0\(StoreAreaGuide.walkKey(spot.aisle))1")
        case .mapped(let name, let aisles, _):
            ("m:\(name)", "\(name), \(Self.list(aisles))", "0\(StoreAreaGuide.walkKey(aisles.first ?? ""))2")
        case .department(let department, let aisles, _):
            if let first = aisles.first {
                ("d:\(department.rawValue)", "\(department.label), \(Self.list(aisles))", "0\(StoreAreaGuide.walkKey(first))2")
            } else {
                ("d:\(department.rawValue)", "\(department.label) department", "1\(department.label)")
            }
        case .unplaced:
            ("none", "Ask an associate for the bay", "2")
        }
    }

    /// "aisle 18", "aisles 18 and 19", "aisles 18, 19 and 23", and for a run of numbers
    /// "aisles 1 to 5" or "aisles 13 to 15, 52 and 53".
    static func list(_ aisles: [String]) -> String {
        // Runs of three or more numbered aisles in a row are given as a range.
        var parts: [String] = []
        var at = 0
        while at < aisles.count {
            var end = at
            while end + 1 < aisles.count, let here = Int(aisles[end]), let next = Int(aisles[end + 1]), next == here + 1 { end += 1 }
            if end - at >= 2 {
                parts.append("\(aisles[at]) to \(aisles[end])")
                at = end + 1
            } else {
                parts.append(aisles[at])
                at += 1
            }
        }
        switch parts.count {
        case 0: return ""
        case 1: return aisles.count == 1 ? "aisle \(parts[0])" : "aisles \(parts[0])"
        case 2: return "aisles \(parts[0]) and \(parts[1])"
        case 3, 4: return "aisles \(parts.dropLast().joined(separator: ", ")) and \(parts[parts.count - 1])"
        // A department spread over the store: the first few, and that there are more.
        default: return "aisles \(parts.prefix(4).joined(separator: ", ")) and more"
        }
    }

    /// A title cut to what fits beside a place.
    static func short(_ title: String) -> String {
        let words = title.split(separator: " ")
        guard words.count > 9 else { return title }
        return words.prefix(9).joined(separator: " ") + "…"
    }
}
