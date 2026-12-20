#if DEBUG
import Foundation

/// Self-test commands for the clearance listings (see `SelfTest`).
extension SelfTest {
    /// The Clearance Finder reader used by these commands. `AppModel` is not started in
    /// self-test mode, so the harness keeps its own.
    static let finder = ClearanceFinderService()

    /// Returns true when `parts` was one of this file's commands.
    static func runClearance(_ parts: [String], model: AppModel) async throws -> Bool {
        switch parts.first {
        case "finder" where parts.count >= 3, "finderpenny" where parts.count >= 3:
            // finder:<storeNumber>:<state>[:<city>:<zip>]   clearance on hand at the store
            // finderpenny:<storeNumber>:<state>[:<1d|7d|14d|all>]   its possible penny items
            // One page load each. The page is read as it arrives and nothing on it is pressed.
            let extra = parts.count > 3 ? parts[3].split(separator: ":").map(String.init) : []
            var target = store(.homeDepot, number: parts[1], state: parts[2])
            var listing = ClearanceFinderService.Listing.inStock
            if parts[0] == "finderpenny" {
                listing = .possiblePennies(within: ClearanceFinderService.PennyAge(rawValue: extra.first ?? "14d"))
            } else {
                target.city = extra.first?.replacing("-", with: " ") ?? ""
                target.postalCode = extra.count > 1 ? extra[1] : ""
            }
            let started = Date.now
            let result = try await finder.fetch(store: target, listing: listing)
            logClearance(parts[0], items: result.items, summary: [
                "count": "\(result.items.count)", "total": "\(result.total ?? -1)",
                "storeHasData": "\(result.storeHasData)", "storeName": result.storeName ?? "nil",
                "note": result.note ?? "nil",
                "categories": "\(result.categories.count): \(result.categories.joined(separator: ", "))",
                "possiblePenny": "\(result.items.count { $0.possiblePenny == true })",
                "url": ClearanceFinderService.url(storeNumber: parts[1], listing: listing).absoluteString,
                "seconds": String(format: "%.1f", Date.now.timeIntervalSince(started)),
            ])
            return true
        case "clearance" where parts.count >= 4:
            // clearance:<hd|lowes>:<storeNumber>:<state>[:<maxPages>]   the retailer's own clearance listing
            let chain = retailer(parts[1])
            let rest = parts[3].split(separator: ":").map(String.init)
            let target = store(chain, number: parts[2], state: rest.first ?? "")
            let started = Date.now
            let listing = try await model.client(for: chain).clearanceListing(at: target, maxPages: rest.count > 1 ? Int(rest[1]) : nil)
            let items = listing.items
            logClearance("clearance.\(chain.scriptKey)", items: items, summary: [
                "count": "\(items.count)", "total": "\(listing.total ?? -1)", "note": listing.note ?? "nil",
                "nearbyOnly": "\(items.count { $0.nearbyOnly })",
                "flagged": "\(items.count { $0.clearanceFlag })",
                "withWas": "\(items.count { $0.wasCents != nil })",
                "withStock": "\(items.count { $0.stock != nil })",
                "priceHidden": "\(items.count { $0.clearancePriceHidden })",
                "withBrand": "\(items.count { $0.brand != nil })",
                "categories": Dictionary(grouping: items, by: { $0.category ?? "-" })
                    .map { "\($0.key) \($0.value.count)" }.sorted().joined(separator: ", "),
                "seconds": String(format: "%.1f", Date.now.timeIntervalSince(started)),
            ])
            return true
        case "finderitem" where parts.count >= 4:
            // finderitem:<storeNumber>:<state>:<item number>   one item's sheet, opened at its own address
            let target = store(.homeDepot, number: parts[1], state: parts[2])
            var bare = ProductSnapshot(retailer: .homeDepot, storeNumber: parts[1], title: "Item \(parts[3])", itemID: parts[3])
            bare.sourceName = ClearanceFinderService.sourceName
            let started = Date.now
            let detailed = try await finder.detail(for: bare, store: target)
            logClearance("finderitem", items: [detailed], summary: ["seconds": String(format: "%.1f", Date.now.timeIntervalSince(started))])
            return true
        case "clearancepage" where parts.count >= 4:
            // clearancepage:<hd|lowes>:<storeNumber>:<state>:<index>   one page of the retailer's listing
            let chain = retailer(parts[1])
            let rest = parts[3].split(separator: ":").map(String.init)
            let target = store(chain, number: parts[2], state: rest.first ?? "")
            let started = Date.now
            let page = try await model.client(for: chain).clearancePage(at: target, index: rest.count > 1 ? Int(rest[1]) ?? 0 : 0)
            logClearance("clearancepage.\(chain.scriptKey)", items: page.items, summary: [
                "count": "\(page.items.count)", "total": "\(page.total ?? -1)", "next": "\(page.next ?? -1)",
                "complete": "\(page.complete)", "seconds": String(format: "%.1f", Date.now.timeIntervalSince(started)),
            ])
            return true
        case "watch" where parts.count >= 4:
            // watch:<hd|lowes>:<base64 script>:<url>   loads the page, then runs the script once a
            // second for 24 seconds, to see how a page fills in.
            let session = model.client(for: retailer(parts[1])).session
            guard let data = Data(base64Encoded: parts[2]), let script = String(data: data, encoding: .utf8),
                  let url = URL(string: parts[3]) else { return true }
            let started = Date.now
            try await session.load(url)
            for _ in 0..<24 {
                let raw = (try? await session.evaluate(script)) ?? "script failed"
                log("watch", ["t": String(format: "%.1f", Date.now.timeIntervalSince(started)), "raw": String(raw.prefix(8000))])
                try await Task.sleep(for: .seconds(1))
            }
            return true
        case "pc" where parts.count >= 2:
            // pc:load:<url> | pc:js:<base64 script> | pc:text
            // Developer probes on the PennyCentral tab. There is no command that presses
            // anything on PennyCentral's pages.
            let session = WebSession.pennyCentral
            let rest = parts.dropFirst(2).joined(separator: ":")
            switch parts[1] {
            case "load":
                guard let url = URL(string: rest) else { return true }
                try await session.load(url)
                try await Task.sleep(for: .seconds(6))
                log("pc.load", ["url": session.currentURL?.absoluteString ?? ""])
            case "js":
                guard let data = Data(base64Encoded: rest), let script = String(data: data, encoding: .utf8) else {
                    log("pc.js", ["error": "bad base64"])
                    return true
                }
                let raw = try await session.evaluate(script)
                log("pc.js", ["url": session.currentURL?.absoluteString ?? "", "raw": String(raw.prefix(60000))])
            default:
                let raw = try await session.evaluate("JSON.stringify({title: document.title, url: location.href, text: (document.body ? document.body.innerText : '').slice(0, 6000)})")
                log("pc.text", ["raw": raw])
            }
            return true
        case "gate":
            // gate | gate:set:<homeDepot|lowes|pennyCentral> | gate:clear:<site>
            // Shows, sets or clears the human-check flags (`SiteGate`).
            if parts.count >= 3, let site = Site(rawValue: parts[2]) {
                if parts[1] == "set" { SiteGate.shared.report(site) } else { SiteGate.shared.clear(site) }
            }
            log("gate", Dictionary(uniqueKeysWithValues: Site.allCases.map { site in
                (site.rawValue, SiteGate.shared.blockedSince[site]?.formatted(.iso8601) ?? "reading")
            }))
            return true
        default:
            return false
        }
    }

    /// Logs a reading: its counts, the first rows in full and a one-line summary of every row.
    private static func logClearance(_ name: String, items: [ProductSnapshot], summary: [String: String]) {
        log("\(name).count", summary)
        log("\(name).top", Array(items.prefix(3)))
        log("\(name).all", items.map { item in
            let stock = item.stock.map(String.init) ?? item.stockNote ?? "-"
            let checked = item.checkedText.map { "\($0) = \(item.checkedAt?.formatted(.iso8601) ?? "?")" } ?? "-"
            return [
                "\(Money.string(item.priceCents)) was \(Money.string(item.wasCents)) (\(item.percentOff.map { "\($0)%" } ?? "-"))",
                "stock \(stock)", "loc \(item.locationInStore ?? "-")", "clr \(item.clearanceFlag)",
                "penny \(item.possiblePenny.map { "\($0)" } ?? "-")", "cat \(item.category ?? "-")",
                "id \(item.itemID ?? "-") sku \(item.sku ?? "-") upc \(item.upc ?? "-") model \(item.model ?? "-")",
                checked, "notes \(item.notes.joined(separator: " / "))",
                "img \(item.imageURL?.lastPathComponent.suffix(22) ?? "-")",
                "\(item.brand ?? "-") | \(item.title.prefix(60))", "inStock \(item.inStock.map { "\($0)" } ?? "?")",
            ].joined(separator: " | ")
        })
    }
}
#endif
