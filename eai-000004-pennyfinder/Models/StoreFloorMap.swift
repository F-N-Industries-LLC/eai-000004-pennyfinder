import Foundation

/// A store's own map of itself, as its site draws it: every aisle, and what the store keeps
/// in it ("3: Ceiling fans", "13 and 14: Portable power").
///
/// It answers where to look for an item that no page gives an aisle for: the aisle the store
/// itself says holds that kind of thing. That is where the store shelves the kind, which is
/// not the same as the item's own bay, and it is worded so (`ItemPlace`).
struct StoreFloorMap: Codable, Hashable, Sendable {
    struct Aisle: Codable, Hashable, Sendable {
        var number: String
        /// What the map says is in the aisle, as the map words it ("CEILING FANS").
        var names: [String]
    }

    /// The map's drawing, for showing it: its shapes as SVG, the box they fill, and how the
    /// site styles them.
    struct Drawing: Codable, Hashable, Sendable {
        var view: [Double]
        var spin: String
        var base: String
        var css: String
        var shapes: String
    }

    /// Aisles under one of the map's names.
    struct Match: Hashable, Sendable {
        /// The name, as shown: "Ceiling fans".
        var name: String
        /// In walking order.
        var aisles: [String]
    }

    var storeNumber: String
    var aisles: [Aisle]
    var readAt: Date
    var drawing: Drawing?

    /// A store moves things round now and then. A map this old is read again.
    static let keptFor: TimeInterval = 30 * 86_400

    init(storeNumber: String, aisles: [Aisle], readAt: Date = .now, drawing: Drawing? = nil) {
        self.storeNumber = storeNumber
        self.aisles = aisles
        self.readAt = readAt
        self.drawing = drawing
    }

    init(_ page: PageStoreMap, storeNumber: String) {
        self.storeNumber = storeNumber
        aisles = page.aisles.compactMap { aisle in
            let names = aisle.names.map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
            let number = aisle.number.trimmingCharacters(in: .whitespaces)
            return number.isEmpty || names.isEmpty ? nil : Aisle(number: number, names: names)
        }
        readAt = .now
        drawing = page.drawing.flatMap { drawing in
            drawing.view.count == 4 && drawing.view[2] > 0 && drawing.view[3] > 0
                ? Drawing(view: drawing.view, spin: drawing.spin, base: drawing.base, css: drawing.css, shapes: drawing.shapes) : nil
        }
    }

    func isFresh(now: Date = .now) -> Bool { now.timeIntervalSince(readAt) < Self.keptFor }

    /// Every name on the map, once each, in aisle order, as the map words them.
    var names: [String] {
        var seen: Set<String> = []
        return aisles.flatMap(\.names).filter { seen.insert($0).inserted }
    }

    /// The aisle numbers, in walking order, of the aisles a test picks.
    private func numbers(where matches: (String) -> Bool) -> [String] {
        var seen: Set<String> = []
        return aisles.filter { $0.names.contains(where: matches) }.map(\.number)
            .filter { seen.insert($0).inserted }
            .sorted { StoreAreaGuide.walkKey($0) < StoreAreaGuide.walkKey($1) }
    }

    // MARK: Wording

    /// Short words the map writes in capitals that are not ordinary words.
    private static let initials: Set<String> = ["bbq", "led", "hvac", "pvc", "tv", "rv", "atv", "usb"]

    /// "CEILING FANS" as "Ceiling fans"; "EXT CORD/WORKLIGHT/SURGE" as "Ext cord, worklight, surge".
    static func label(_ name: String) -> String {
        let words = name.lowercased().replacingOccurrences(of: "/", with: ", ")
            .split(separator: " ").map { word -> String in
                let bare = word.trimmingCharacters(in: .punctuationCharacters)
                return initials.contains(bare) ? word.uppercased() : String(word)
            }
        let text = words.joined(separator: " ")
        return text.prefix(1).uppercased() + text.dropFirst()
    }

    // MARK: Finding an item's aisle

    /// Reduces a word to the form names and titles are compared in: "fans" and "fan",
    /// "lighting" and "light", "vanities" and "vanity".
    static func stem(_ word: String) -> String {
        var word = word.lowercased()
        if word.count > 4, word.hasSuffix("ies") { word = String(word.dropLast(3)) + "y" }
        else if word.count > 3, word.hasSuffix("s"), !word.hasSuffix("ss") { word = String(word.dropLast()) }
        if word.count > 6, word.hasSuffix("ing") { word = String(word.dropLast(3)) }
        return word
    }

    static func stems(_ text: String) -> [String] {
        text.lowercased().split { !$0.isLetter }.map { stem(String($0)) }.filter { $0.count >= 3 }
    }

    /// Words in the map's names that say nothing about what is shelved.
    private static let filler: Set<String> = ["and", "the", "for", "acces", "accessory", "stock", "general", "device", "materia", "material", "rem"]

    /// Names of one word that are too loose to match an item's name on their own: a "light
    /// fixture" is not among the bath FIXTURES, and "tool only" is not a kind of TOOLS.
    private static let loose: Set<String> = ["fixture", "tool", "portable", "board", "window", "surge", "cook", "clean", "landscape", "organization", "chemical", "applicator"]

    /// The parts of a name: "EXT CORD/WORKLIGHT/SURGE" is three things, "PIPE AND FITTINGS" two.
    private static func parts(of name: String) -> [[String]] {
        name.lowercased()
            .replacingOccurrences(of: " and ", with: "/").replacingOccurrences(of: "&", with: "/")
            .split(separator: "/")
            .map { stems(String($0)).filter { !filler.contains($0) } }
            .filter { !$0.isEmpty }
    }

    /// The aisles under a name copied from the map, however it is capitalised or spaced.
    func aisles(named name: String) -> Match? {
        func plain(_ text: String) -> String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
        let wanted = plain(name)
        guard !wanted.isEmpty, let exact = names.first(where: { plain($0) == wanted }) else { return nil }
        let found = numbers { $0 == exact }
        return found.isEmpty ? nil : Match(name: Self.label(exact), aisles: found)
    }

    /// The map's name for what an item is, when one of its names is plainly the item's kind:
    /// a "52 in. ceiling fan" is under CEILING FANS, a "kitchen faucet" under FAUCETS.
    ///
    /// A name of several words matches when the item's name has all of them. A name of one
    /// word matches only as the last word of the item's kind ("kitchen faucet", not "faucet
    /// supply line"), and not at all when the word is a loose one.
    func match(kind: String?, title: String) -> Match? {
        let kindWords = kind.map { Self.stems($0) } ?? []
        let titleWords = Self.stems(title)
        // "work light" is also "worklight", as the map may write it.
        func joined(_ words: [String]) -> Set<String> {
            Set(words).union(zip(words, words.dropFirst()).map { $0 + $1 })
        }
        let inKind = joined(kindWords)
        // In the full name the words have to stand together: "String Lights, 24 Bulbs" is
        // not a light bulb.
        let runs = title.split { ",;()[]|".contains($0) }.map { Self.stems(String($0)) }
        func standsTogether(_ part: [String]) -> Bool {
            runs.contains { run in
                run.count >= part.count && (0...(run.count - part.count)).contains { Array(run[$0..<($0 + part.count)]) == part }
            }
        }
        let head = kindWords.last ?? titleWords.last
        var best: (name: String, score: Int)?
        for name in names {
            var score = 0
            for part in Self.parts(of: name) {
                if part.count >= 2 {
                    if part.allSatisfy({ inKind.contains($0) }) { score = max(score, part.count * 3) }
                    else if standsTogether(part) { score = max(score, part.count * 2) }
                } else if let word = part.first, !Self.loose.contains(word) {
                    if word == head || (kindWords.count >= 2 && word == kindWords.suffix(2).joined()) { score = max(score, 2) }
                }
            }
            if score > (best?.score ?? 0) { best = (name, score) }
        }
        guard let best else { return nil }
        let found = numbers { $0 == best.name }
        return found.isEmpty ? nil : Match(name: Self.label(best.name), aisles: found)
    }

    /// What the map's names say, by the department they fall under. A name falls under a
    /// department when one of its words is one of these, or starts with one, compared as
    /// `stem` leaves them.
    private static let departmentWords: [StoreDepartment: [String]] = [
        .appliances: ["appliance", "refrigerator", "laundry", "washer", "dryer"],
        .automotive: ["automotive", "auto"],
        .bath: ["vanity", "bath", "toilet", "shower", "tub", "faucet", "fixture"],
        .buildingMaterials: ["gypsum", "drywall", "roof", "insulation", "concrete", "ladder", "masonry", "gutter", "fenc"],
        .cleaning: ["clean", "trash", "janitorial"],
        .decor: ["cover", "blind", "rug", "decor", "curtain", "mirror", "frame"],
        .doorsWindows: ["door", "window"],
        .electrical: ["conduit", "wir", "cord", "electrical", "breaker", "surge", "switch"],
        .flooring: ["floor", "tile", "carpet", "laminate", "vinyl", "hardwood"],
        .garden: ["landscape", "soil", "hardscape", "garden", "lawn", "plant", "nursery", "fertilizer", "mulch", "seed", "pest", "irrigation", "watering", "chemical"],
        .hardware: ["hardware", "fastener", "lock", "chain", "rope", "mailbox"],
        .heatingCooling: ["air", "heat", "hvac", "filter", "cool", "vent", "fireplace"],
        .kitchen: ["kitchen", "cook", "cabinet", "countertop", "sink", "faucet"],
        .lighting: ["light", "fan", "bulb", "lamp", "decorative"],
        .lumber: ["lumber", "board", "mould", "mold", "plywood", "deck", "treated", "panel", "stud"],
        .outdoorLiving: ["bbq", "grill", "patio", "outdoor"],
        .outdoorPower: ["mower", "trimmer", "blower", "chainsaw", "generator", "equipment"],
        .paint: ["paint", "applicator", "stain", "sheet", "caulk", "spray", "sundry", "adhesive"],
        .plumbing: ["pipe", "plumb", "faucet", "valve", "pump", "fixture"],
        .seasonal: ["seasonal", "holiday", "christmas", "halloween"],
        .smartHome: ["smart", "security", "doorbell", "camera"],
        .storage: ["storage", "organiz", "shelv", "garage", "closet"],
        .tools: ["tool", "power", "portable", "workwear", "safety"],
    ]

    /// Words that put a name outside a department its other words would put it in: CEILING
    /// FANS are not air circulation, and FLOORING TOOLS are not in the tool aisles.
    private static let departmentNot: [StoreDepartment: [String]] = [
        .lighting: ["air", "exhaust", "bath"],
        .heatingCooling: ["ceil", "water"],
        .doorsWindows: ["cover", "bell"],
        .decor: ["exterior"],
        .tools: ["floor", "garden", "outdoor"],
        .outdoorLiving: ["power", "light"],
        .plumbing: ["light"],
        .bath: ["light"],
        .lumber: ["floor"],
    ]

    /// Names that are one bare word which could be several departments' ("TOOLS" in the
    /// garden centre is not the tool aisle). They are left to an exact match.
    private static let bare: Set<String> = ["tool", "portable"]

    /// The aisles the map gives to a department's kinds of thing.
    func aisles(of department: StoreDepartment) -> Match? {
        let wanted = Self.departmentWords[department] ?? []
        let unwanted = Self.departmentNot[department] ?? []
        guard !wanted.isEmpty else { return nil }
        let found = numbers { name in
            let words = Self.stems(name)
            if words.count == 1, Self.bare.contains(words[0]) { return false }
            return words.contains { word in wanted.contains { word.hasPrefix($0) } }
                && !words.contains { word in unwanted.contains { word.hasPrefix($0) } }
        }
        return found.isEmpty ? nil : Match(name: department.label, aisles: found)
    }
}
