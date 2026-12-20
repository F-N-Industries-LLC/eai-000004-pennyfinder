#if DEBUG
import Foundation

/// Self-test commands for what the assistant reads from a store's site (see `SelfTest`).
/// Each loads public pages in the app's own web view, at the app's own pace.
extension SelfTest {
    /// Returns true when `parts` was one of this file's commands.
    static func runAssistant(_ parts: [String], model: AppModel) async throws -> Bool {
        switch parts.first {
        case "sitesearch" where parts.count >= 4:
            // sitesearch:<hd|lowes>:<storeNumber>:<state>:<clearance|all>:<words>
            // The store's own search, for the store, as the assistant's search tool makes it.
            let chain = retailer(parts[1])
            let rest = parts[3].split(separator: ":", maxSplits: 2).map(String.init)
            guard rest.count == 3 else { return false }
            let target = store(chain, number: parts[2], state: rest[0])
            let scope: RetailerClient.SearchScope = rest[1] == "all" ? .everything : .clearance
            let started = Date.now
            let found = try await model.client(for: chain).search(rest[2], scope: scope, at: target)
            log("sitesearch.count", [
                "words": rest[2], "scope": "\(found.scope)", "count": "\(found.items.count)", "total": "\(found.total ?? -1)",
                "complete": "\(found.complete)", "onHand": "\(found.items.count { ($0.stock ?? 0) > 0 })",
                "unavailable": "\(found.items.count { $0.inStock == false })", "clearanceHere": "\(found.items.count { $0.clearanceFlag })",
                "seconds": String(format: "%.1f", Date.now.timeIntervalSince(started)),
            ])
            log("sitesearch.all", found.items.map { item in
                "\(Money.string(item.priceCents)) was \(Money.string(item.wasCents)) | stock \(item.stock.map(String.init) ?? item.stockNote ?? "-") | clr \(item.clearanceFlag) | id \(item.itemID ?? "-") | \(item.brand ?? "-") | \(item.title.prefix(70)) | \(item.notes.first?.prefix(40) ?? "")"
            })
            return true
        case "findplace" where parts.count >= 4:
            // findplace:<hd|lowes>:<storeNumber>:<state>:<item number or ->:<title>[|<kind words>]
            // Where the app says to look for an item no reading in hand places, and what it
            // loaded to find out (`AppModel.lookUpPlace`).
            let chain = retailer(parts[1])
            let rest = parts[3].split(separator: ":", maxSplits: 2).map(String.init)
            guard rest.count == 3 else { return false }
            let target = store(chain, number: parts[2], state: rest[0])
            model.selfTestSelect(target)
            let words = rest[2].split(separator: "|", maxSplits: 1).map(String.init)
            var snapshot = ProductSnapshot(retailer: chain, title: words[0])
            snapshot.storeNumber = parts[2]
            snapshot.itemID = rest[1] == "-" ? nil : rest[1]
            // As a results card that shows the store has none, so the item's own page is not read.
            if words[0].hasPrefix("!") {
                snapshot.title = String(words[0].dropFirst())
                snapshot.stockNote = "Pickup: Unavailable"
            }
            let before = model.place(snapshot: snapshot, title: snapshot.title, retailer: chain)
            let started = Date.now
            let found = await model.lookUpPlace(
                snapshot: snapshot, title: snapshot.title, retailer: chain, kind: words.count > 1 ? words[1] : nil, pages: 3
            )
            log("findplace", [
                "title": snapshot.title, "kind": words.count > 1 ? words[1] : AppModel.kindWords(title: snapshot.title),
                "before": before.text, "place": found.place.text, "note": found.place.note() ?? "nil",
                "own": "\(found.place.isOwn)", "pages": "\(found.pages)", "blocked": "\(found.blocked)",
                "read": found.reading.map { AppModel.checkSummary($0) } ?? "nil",
                "seconds": String(format: "%.1f", Date.now.timeIntervalSince(started)),
            ])
            return true
        case "storemap" where parts.count >= 4:
            // storemap:hd:<item number>:<store>:<state>[:<title to place>|<title>…]
            // Reads an item's page, opens the store's own map from it and reads that. One
            // page load. Then says where the map puts each title given.
            let chain = retailer(parts[1])
            let rest = parts[3].split(separator: ":", maxSplits: 2).map(String.init)
            guard rest.count >= 2, let code = BarcodeNormalizer.normalize(parts[2]) else { return false }
            let target = store(chain, number: rest[0], state: rest[1])
            model.selfTestSelect(target)
            let client = model.client(for: chain)
            let wants = client.wantsStoreMap, keeps = client.onStoreMap
            var read: StoreFloorMap?
            client.wantsStoreMap = { _ in true }
            client.onStoreMap = { map in
                read = map
                keeps?(map)
            }
            defer {
                client.wantsStoreMap = wants
                client.onStoreMap = keeps
            }
            let started = Date.now
            let reading = try await client.lookup(code, at: target)
            guard let map = read else {
                log("storemap", ["read": "false", "aisle": reading.aisle ?? "nil", "stock": reading.stock.map(String.init) ?? "nil"])
                return true
            }
            log("storemap", [
                "read": "true", "store": map.storeNumber, "aisles": "\(map.aisles.count)", "names": "\(map.names.count)",
                "itemAisle": reading.aisle ?? "nil", "itemBay": reading.bay ?? "nil",
                "drawing": map.drawing.map { "view \($0.view) spin \($0.spin) shapes \($0.shapes.count) css \($0.css.count) base \($0.base)" } ?? "none",
                "seconds": String(format: "%.1f", Date.now.timeIntervalSince(started)),
            ])
            log("storemap.aisles", map.aisles.map { "\($0.number): \($0.names.joined(separator: " | "))" })
            log("storemap.departments", StoreDepartment.allCases.map { "\($0.label): \(map.aisles(of: $0).map { ItemPlace.list($0.aisles) } ?? "-")" })
            if rest.count > 2 {
                let guide = model.areaGuide(for: chain)
                log("storemap.places", rest[2].split(separator: "|").map(String.init).map { title in
                    let place = guide.place(title: title, brand: nil, category: nil, snapshot: nil, kind: AppModel.kindWords(title: title))
                    return "\(title) -> \(place.text) [\(AppModel.kindWords(title: title))]"
                })
            }
            if let css = map.drawing?.css { log("storemap.css", String(css.prefix(2500))) }
            if let shapes = map.drawing?.shapes { log("storemap.shapes", String(shapes.prefix(2600))) }
            return true
        default:
            return false
        }
    }
}
#endif
