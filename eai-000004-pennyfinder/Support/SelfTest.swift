#if DEBUG
import CoreLocation
import Foundation
import UIKit

/// Developer harness: runs real lookups from the command line and writes the results to
/// Documents/selftest.jsonl, so the page readers can be checked against the live sites.
///
/// Launch with the environment variable PF_SELFTEST set to commands separated by ";":
///   layout
///   stores:<lat>,<lng>
///   resolve:<hd|lowes>:<lat>,<lng>
///   lookup:<hd|lowes>:<code>:<storeNumber>:<state>
///   deals:<hd|lowes>:<storeNumber>:<state>
///   leads
///   page:<hd|lowes>:<state|listing|store|directory>:<url>
enum SelfTest {
    static var isRequested: Bool {
        ProcessInfo.processInfo.environment["PF_SELFTEST"]?.isEmpty == false
    }

    static func runIfRequested(model: AppModel, layout: () -> LayoutContext) async {
        guard let script = ProcessInfo.processInfo.environment["PF_SELFTEST"], !script.isEmpty else { return }
        // Give the window a moment so the browser tabs can be placed in it.
        try? await Task.sleep(for: .seconds(1))
        try? FileManager.default.removeItem(at: logURL)
        log("begin", ["commands": script])
        for command in script.split(separator: ";").map(String.init) {
            let parts = command.split(separator: ":", maxSplits: 3).map(String.init)
            do {
                try await run(parts, model: model, layout: layout)
            } catch {
                log("error", ["command": command, "error": error.localizedDescription])
            }
        }
        log("end", ["ok": "true"])
    }

    static func retailer(_ key: String) -> Retailer {
        key == "lowes" ? .lowes : .homeDepot
    }

    static func store(_ retailer: Retailer, number: String, state: String) -> Store {
        Store(retailer: retailer, number: number, name: "\(retailer.shortName) #\(number)", street: "", city: "",
              state: state, postalCode: "", latitude: 0, longitude: 0, website: nil)
    }

    private static func location(_ text: String) -> CLLocation? {
        let numbers = text.split(separator: ",").compactMap { Double($0) }
        guard numbers.count == 2 else { return nil }
        return CLLocation(latitude: numbers[0], longitude: numbers[1])
    }

    private static func run(_ parts: [String], model: AppModel, layout: () -> LayoutContext) async throws {
        switch parts.first {
        case "layout":
            let current = layout()
            let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
            let traits = scene?.traitCollection
            log("layout", [
                "width": "\(current.size.width)", "height": "\(current.size.height)",
                "fold": "\(current.fold)", "twoPane": "\(current.twoPane)", "axis": "\(current.paneAxis)",
                "hSizeClass": "\(traits?.horizontalSizeClass.rawValue ?? -1)",
                "vSizeClass": "\(traits?.verticalSizeClass.rawValue ?? -1)",
                "screen": "\(scene?.screen.bounds.size ?? .zero)", "scale": "\(scene?.screen.scale ?? 0)",
                "idiom": "\(traits?.userInterfaceIdiom.rawValue ?? -1)",
            ])
        case "stores" where parts.count >= 2:
            guard let fix = location(parts[1]) else { return }
            for retailer in Retailer.allCases {
                let stores = try await StoreLocator.stores(for: retailer, near: fix)
                log("stores.\(retailer.scriptKey)", stores.prefix(4).map {
                    ["name": $0.name, "street": $0.street, "city": $0.city, "state": $0.state, "zip": $0.postalCode,
                     "number": $0.number ?? "nil", "website": $0.website?.absoluteString ?? "nil",
                     "meters": "\(Int($0.location.distance(from: fix)))"]
                })
            }
        case "resolve" where parts.count >= 3:
            guard let fix = location(parts[2]) else { return }
            let chain = retailer(parts[1])
            guard let nearest = try await StoreLocator.stores(for: chain, near: fix).first else {
                log("resolve", ["error": "no store found"])
                return
            }
            var unknown = nearest
            unknown.website = nil
            unknown.number = nil
            unknown.pagePath = nil
            let identity = try await model.client(for: chain).resolveStore(for: unknown)
            log("resolve.\(chain.scriptKey)", ["store": nearest.name, "city": nearest.city, "zip": nearest.postalCode,
                                                "number": identity.number, "pagePath": identity.pagePath ?? "nil",
                                                "mapsNumber": nearest.number ?? "nil"])
        case "lookup" where parts.count >= 4:
            let chain = retailer(parts[1])
            let rest = parts[3].split(separator: ":").map(String.init)
            guard let code = BarcodeNormalizer.normalize(parts[2]) else { return }
            let target = store(chain, number: rest.first ?? "", state: rest.count > 1 ? rest[1] : "")
            let started = Date.now
            // lookup:<retailer>:<code>:<store>:<state>[:<page id>]
            let snapshot = try await model.client(for: chain).lookup(code, pageID: rest.count > 2 ? rest[2] : nil, at: target)
            let verdict = PennyAnalyzer.evaluate(snapshot)
            log("lookup.\(chain.scriptKey)", snapshot)
            log("verdict", ["level": verdict.level.label, "score": "\(verdict.score)",
                            "reasons": verdict.reasons.joined(separator: " | "),
                            "seconds": String(format: "%.1f", Date.now.timeIntervalSince(started))])
        case "deals" where parts.count >= 4:
            let chain = retailer(parts[1])
            let target = store(chain, number: parts[2], state: parts[3])
            let started = Date.now
            let items = try await model.client(for: chain).deals(at: target)
            log("deals.\(chain.scriptKey).count", ["count": "\(items.count)",
                                                    "seconds": String(format: "%.1f", Date.now.timeIntervalSince(started))])
            log("deals.\(chain.scriptKey).top", Array(items.prefix(3)))
            log("deals.\(chain.scriptKey).all", items.map { item in
                let verdict = PennyAnalyzer.evaluate(item)
                return "\(Money.string(item.priceCents)) was \(Money.string(item.wasCents)) | \(verdict.level.label) \(verdict.score) | stock \(item.stock.map(String.init) ?? item.stockNote ?? "-") | clr \(item.clearanceFlag) | img \(item.imageURL?.lastPathComponent.suffix(18) ?? "-") | \(item.title.prefix(70))"
            })
        case "leads":
            // leads | leads:<days>:<state>:<city>:<sort>  (use - to skip a field)
            let fields = parts.dropFirst().joined(separator: ":").split(separator: ":", omittingEmptySubsequences: false).map(String.init)
            func field(_ index: Int) -> String? {
                fields.indices.contains(index) && fields[index] != "-" && !fields[index].isEmpty ? fields[index] : nil
            }
            var filter = LeadFilter()
            if let days = field(0), let window = LeadFilter.Window(rawValue: days) { filter.window = window }
            if let sort = field(3), let order = LeadFilter.Sort(rawValue: sort) { filter.sort = order }
            let started = Date.now
            let result = try await model.pennyList.fetchLeads(filter: filter, state: field(1), city: field(2))
            log("leads.count", ["count": "\(result.leads.count)", "total": "\(result.total ?? -1)",
                                "cities": "\(result.cities.count): \(result.cities.prefix(6).joined(separator: ", "))",
                                "seconds": String(format: "%.1f", Date.now.timeIntervalSince(started))])
            log("leads.rows", result.leads.prefix(8).map { lead in
                "\(lead.lastSeenDate.map { $0.formatted(.iso8601) } ?? "?") (\(lead.lastSeen ?? "?")) | \(lead.reports ?? 0) reports | \(lead.stateCount ?? 0) states \(lead.stateReports ?? [:]) | \(lead.brand ?? "-") | \(lead.title.prefix(40)) | img \(lead.imageURL?.host() ?? "-")"
            })
        case "page" where parts.count >= 4:
            let chain = retailer(parts[1])
            let kind = parts[2]
            guard let url = URL(string: parts[3]) else { return }
            let script = switch kind {
            case "listing": PageScripts.listing(chain)
            case "store": PageScripts.storePage(chain)
            case "directory": PageScripts.storeDirectory(chain)
            case "text": "JSON.stringify({title: document.title, ua: navigator.userAgent, text: (document.body ? document.body.innerText : '').slice(0, 1800)})"
            default: PageScripts.state(chain)
            }
            let session = model.client(for: chain).session
            try await session.load(url)
            try await Task.sleep(for: .seconds(8))
            let raw = try await session.evaluate(script)
            log("page.\(chain.scriptKey).\(kind)", ["url": session.currentURL?.absoluteString ?? "", "raw": String(raw.prefix(6000))])
        case "press" where parts.count >= 3:
            let session = model.client(for: retailer(parts[1])).session
            let pattern = parts.dropFirst(2).joined(separator: ":")
            let raw = try await session.evaluate(PageScripts.press(labelPattern: pattern))
            log("press", ["pattern": pattern, "raw": raw])
            try await Task.sleep(for: .seconds(6))
        case "js" where parts.count >= 3:
            // js:<retailer>:<base64 script> runs a one-off read-only script in the retailer's tab.
            let chain = retailer(parts[1])
            let session = model.client(for: chain).session
            guard let data = Data(base64Encoded: parts[2]), let script = String(data: data, encoding: .utf8) else {
                log("js", ["error": "bad base64"])
                return
            }
            let raw = try await session.evaluate(script)
            log("js", ["url": session.currentURL?.absoluteString ?? "", "raw": String(raw.prefix(20000))])
        case "wait" where parts.count >= 2:
            try await Task.sleep(for: .seconds(Double(parts[1]) ?? 3))
        case "dump" where parts.count >= 3:
            let chain = retailer(parts[1])
            let script = switch parts[2] {
            case "listing": PageScripts.listing(chain)
            case "store": PageScripts.storePage(chain)
            case "text": "JSON.stringify({title: document.title, text: (document.body ? document.body.innerText : '').slice(0, 1800)})"
            case "links": "JSON.stringify({links: (function () { var seen = {}, out = []; [].slice.call(document.querySelectorAll('a[href*=\"/pl/\"], a[href*=\"/l/\"], a[href*=\"/c/\"]')).forEach(function (a) { var h = (a.pathname || ''); var t = (a.innerText || a.getAttribute('aria-label') || '').replace(/\\s+/g, ' ').trim().slice(0, 50); if (!seen[h] && /clearance|aisle|deal|sav|sale|markdown|closeout/i.test(h + ' ' + t)) { seen[h] = 1; out.push(t + ' -> ' + h); } }); return out.slice(0, 60); })(), count: document.querySelectorAll('a[href*=\"/pd/\"]').length})"
            case "buttons": "JSON.stringify({buttons: [].slice.call(document.querySelectorAll('button, [role=button]')).map(function (e) { return (e.innerText || e.getAttribute('aria-label') || '').trim().slice(0, 40); }).filter(function (t) { return t; }).slice(0, 80)})"
            default: PageScripts.state(chain)
            }
            let session = model.client(for: chain).session
            let raw = try await session.evaluate(script)
            log("dump.\(chain.scriptKey).\(parts[2])", ["url": session.currentURL?.absoluteString ?? "", "raw": String(raw.prefix(6000))])
        default:
            // Feature areas add their own commands in their own files (SelfTestTag.swift,
            // SelfTestClearance.swift, SelfTestAssistant.swift); each returns true when it
            // handled the command.
            if try await runTag(parts, model: model) { return }
            if try await runClearance(parts, model: model) { return }
            if try await runAssistant(parts, model: model) { return }
            log("skipped", ["command": parts.joined(separator: ":")])
        }
    }

    static var logURL: URL {
        URL.documentsDirectory.appending(path: "selftest.jsonl")
    }

    static func log(_ name: String, _ value: some Encodable) {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        encoder.dateEncodingStrategy = .iso8601
        let payload = (try? encoder.encode(value)).flatMap { String(data: $0, encoding: .utf8) } ?? "null"
        let line = "{\"name\":\"\(name)\",\"value\":\(payload)}\n"
        print("PF_SELFTEST \(line)", terminator: "")
        if let handle = try? FileHandle(forWritingTo: logURL) {
            handle.seekToEndOfFile()
            handle.write(Data(line.utf8))
            try? handle.close()
        } else {
            try? Data(line.utf8).write(to: logURL)
        }
    }
}
#endif
