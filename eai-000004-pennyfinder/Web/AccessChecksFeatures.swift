#if DEBUG
import CoreLocation
import Foundation

/// Scripted checks of the rules behind the newer screens: choosing another store while
/// standing in one, the advert rules for PennyCentral's pages, when the barcode scanner
/// rests, how signals are ranked, where an item is likely to be, and what a refresh reports
/// as it runs. Run with the rest (`PF_ACCESS_CHECK=all`) or by group name:
/// `override,ads,scan,signals,area,progress`.
extension AccessChecks {
    // MARK: Another store, chosen while standing in one

    static func overrideChecks() async {
        reset()
        let model = makeModel("override1")
        func state() -> String {
            "in use \(model.selected[.homeDepot]?.number ?? "nil"), at \(model.atStore?.number ?? "nil"), own choice \(model.isOverridingAtStore)"
        }
        func asks(_ store: Store) -> String { model.storeToConfirmLeaving(for: store)?.number ?? "nothing to ask" }

        await model.locationMoved(to: point(32.9))
        await model.idleForCheck()
        check("standing in a store: that store is in use", state(), "in use 4102, at 4102, own choice false")
        check("picking another store there: the app asks first, naming the store the phone is in", asks(hdB), "4102")
        check("picking the other retailer's store there: asked the same way", asks(lowesA), "4102")
        check("picking the store the phone is in: nothing to ask", asks(hdA), "nothing to ask")
        check("\"Stay with this store\" changes nothing", state(), "in use 4102, at 4102, own choice false")

        model.choose(hdB)
        await model.idleForCheck()
        check("\"Switch\": the chosen store is in use although the phone has not moved", state(), "in use 4117, at 4102, own choice true")
        await model.locationMoved(to: point(32.9002))
        await model.idleForCheck()
        check("the next location fix inside the same store leaves the choice alone", state(), "in use 4117, at 4102, own choice true")
        check("asked once a visit: a further change is not asked about again", asks(lowesA), "nothing to ask")
        let reopened = makeModel("override1", wipe: false)
        check("app closed and opened again on the same visit: the choice is kept",
              "\(reopened.selected[.homeDepot]?.number ?? "nil") kept \(reopened.storeOverride != nil)", "4117 kept true")

        model.useStoreImIn()
        await model.idleForCheck()
        check("\"Use the store I'm in\": the store the phone is in is back in use", state(), "in use 4102, at 4102, own choice false")
        check("and a change is asked about again", asks(hdB), "4102")

        model.choose(hdB)
        await model.idleForCheck()
        await model.locationMoved(to: point(32.93))
        await model.idleForCheck()
        check("arriving at another store ends the choice made in the first", state(), "in use 4117, at 4117, own choice false")
        await model.locationMoved(to: point(32.9))
        await model.idleForCheck()
        check("walking into the first store on a new visit: it is picked automatically, as before", "\(state()), asks \(asks(hdB))",
              "in use 4102, at 4102, own choice false, asks 4102")

        let now = Date.now
        let choice = StoreOverride(atStoreID: hdA.id, chosen: now)
        let ahead = StoreOverride(atStoreID: hdA.id, chosen: now.addingTimeInterval(600))
        check("the choice lasts a visit, not a day, and never from a date ahead of the clock",
              "3 h \(choice.holds(now: now.addingTimeInterval(3 * 3600))), 5 h \(choice.holds(now: now.addingTimeInterval(5 * 3600))), ahead \(ahead.holds(now: now))",
              "3 h true, 5 h false, ahead false")
    }

    // MARK: Adverts on PennyCentral's pages

    static func adChecks() async {
        let named = AdBlocker.neverBlocked.filter { AdBlocker.isAdHost($0) || AdBlocker.isAdHost("www." + $0) }
        check("no site the app reads, and no human check, is on the advert list", named.isEmpty ? "none" : named.joined(separator: ","), "none")
        check("an advert host matches, with its subdomains",
              "\(AdBlocker.isAdHost("securepubads.g.doubleclick.net")) \(AdBlocker.isAdHost("scripts.mediavine.com")) \(AdBlocker.isAdHost("MEDIAVINE.com"))", "true true true")
        check("a host that only ends the same way does not",
              "\(AdBlocker.isAdHost("notmediavine.com")) \(AdBlocker.isAdHost("www.pennycentral.com")) \(AdBlocker.isAdHost("images.thdstatic.com"))", "false false false")

        let rules = ((try? JSONSerialization.jsonObject(with: Data(AdBlocker.rulesJSON().utf8))) as? [[String: Any]]) ?? []
        func trigger(_ rule: [String: Any]) -> [String: Any] { rule["trigger"] as? [String: Any] ?? [:] }
        func action(_ rule: [String: Any]) -> String { (rule["action"] as? [String: Any])?["type"] as? String ?? "" }
        let scoped = rules.allSatisfy { trigger($0)["if-domain"] as? [String] == [AdBlocker.pageDomain] }
        check("every rule applies on PennyCentral's pages and nowhere else", "\(rules.count) rules, all scoped \(scoped)",
              "\(AdBlocker.adHosts.count + 1) rules, all scoped true")
        let blocks = rules.filter { action($0) == "block" }
        let thirdParty = blocks.allSatisfy { trigger($0)["load-type"] as? [String] == ["third-party"] }
        check("requests are blocked to other sites' advert hosts only, never PennyCentral's own files",
              "\(blocks.count) blocking rules, all third-party \(thirdParty)", "\(AdBlocker.adHosts.count) blocking rules, all third-party true")
        check("the other rule only hides advert boxes", rules.filter { action($0) != "block" }.map(action).joined(separator: ","), "css-display-none")

        // The filters themselves, run against the addresses that must load.
        var wrong: [String] = []
        var matched = 0
        let mustLoad = AdBlocker.neverBlocked.flatMap { ["https://\($0)/x", "https://www.\($0)/x"] }
            + ["https://www.pennycentral.com/penny-list", "https://images.thdstatic.com/productImages/a.jpg", "https://example.com/?u=doubleclick.net/"]
        for rule in blocks {
            guard let filter = trigger(rule)["url-filter"] as? String, let regex = try? NSRegularExpression(pattern: filter) else {
                wrong.append("unreadable filter")
                continue
            }
            for address in mustLoad where regex.firstMatch(in: address, range: NSRange(address.startIndex..., in: address)) != nil {
                wrong.append(address)
            }
            for address in ["https://securepubads.g.doubleclick.net/tag/js/gpt.js", "https://scripts.mediavine.com/tags/x.js"]
            where regex.firstMatch(in: address, range: NSRange(address.startIndex..., in: address)) != nil {
                matched += 1
            }
        }
        check("no blocking filter matches a page the app reads, a product photo or a human check", wrong.isEmpty ? "none" : wrong.joined(separator: ","), "none")
        check("the filters do match advert scripts", "\(matched)", "2")
        let compiled = await AdBlocker.ruleList() != nil
        check("WebKit compiles the rules", "\(compiled)", "true")

        let was = UserDefaults.standard.object(forKey: AdBlocker.settingKey)
        UserDefaults.standard.removeObject(forKey: AdBlocker.settingKey)
        let standard = AdBlocker.isOn
        UserDefaults.standard.set(false, forKey: AdBlocker.settingKey)
        let off = AdBlocker.isOn
        if let was { UserDefaults.standard.set(was, forKey: AdBlocker.settingKey) } else { UserDefaults.standard.removeObject(forKey: AdBlocker.settingKey) }
        check("on unless the Stores tab's switch turns it off", "standard \(standard), switched off \(off)", "standard true, switched off false")
    }

    // MARK: When the barcode scanner rests

    static func scanChecks() async {
        func rests(live: Bool = true, lookingUp: Bool = false, typing: Bool = false, onScreen: Bool = true) -> Bool {
            ScanScreen.barcodeScannerRests(isLive: live, lookingUp: lookingUp, typing: typing, cameraOnScreen: onScreen)
        }
        check("camera on screen and nothing else going on: scanning", "resting \(rests())", "resting false")
        check("camera scrolled off the screen: the scanner rests", "resting \(rests(onScreen: false))", "resting true")
        check("it also rests while a code is looked up, a number is typed, or the tab is hidden",
              "\(rests(lookingUp: true)) \(rests(typing: true)) \(rests(live: false))", "true true true")
        check("the camera takes about a third of the window, within limits that keep the result on the page",
              "\(Int(ScanScreen.cameraHeight(viewport: 300))) \(Int(ScanScreen.cameraHeight(viewport: 600))) \(Int(ScanScreen.cameraHeight(viewport: 1200)))", "150 204 260")
    }

    // MARK: Which signals are stronger

    static func signalChecks() async {
        let now = Date.now
        func reading(_ n: Int, price: Int, was: Int, stock: Int) -> ProductSnapshot {
            var snapshot = page(n, store: hdA, priceCents: price)
            snapshot.wasCents = was
            snapshot.stock = stock
            return snapshot
        }
        func reported(_ n: Int, reports: Int, daysAgo: Double, inTexas: Int) -> PennyLead {
            var lead = lead(n)
            lead.reports = reports
            lead.lastSeenDate = now.addingTimeInterval(-daysAgo * 86_400)
            lead.stateReports = inTexas > 0 ? ["TX": inTexas] : [:]
            return lead
        }
        let shallow = SignalRanker.strength(snapshot: reading(1, price: 3000, was: 4000, stock: 3), lead: nil, log: nil, homeState: "TX", now: now)
        let deep = SignalRanker.strength(snapshot: reading(2, price: 500, was: 5000, stock: 3), lead: nil, log: nil, homeState: "TX", now: now)
        let deepAndGone = SignalRanker.strength(snapshot: reading(3, price: 500, was: 5000, stock: 0), lead: nil, log: nil, homeState: "TX", now: now)
        let deepAndReported = SignalRanker.strength(snapshot: reading(4, price: 500, was: 5000, stock: 3), lead: reported(4, reports: 12, daysAgo: 1, inTexas: 3),
                                                    log: nil, homeState: "TX", now: now)
        let shown = SignalRanker.strength(snapshot: reading(5, price: 1, was: 1298, stock: 2), lead: nil, log: nil, homeState: "TX", now: now)
        let all = [shallow, deep, deepAndGone, deepAndReported, shown]
        check("more signals, and heavier ones, rank higher", "\(zip(all, all.dropFirst()).allSatisfy { $0.score < $1.score })", "true")
        check("the words for each level", all.map(\.tier.word).joined(separator: ", "), "None yet, Weak, Some, Strong, Shown")
        check("a markdown of 80% or more is named first on its row", deep.highlights.first ?? "nothing", "90% off")
        check("the store page showing the bottom price outranks every signal", "\(shown.score) \(shown.highlights.first ?? "nothing")", "100 store page shows 1¢")

        let fresh = SignalRanker.strength(snapshot: nil, lead: reported(6, reports: 12, daysAgo: 1, inTexas: 3), log: nil, homeState: "TX", now: now)
        let stale = SignalRanker.strength(snapshot: nil, lead: reported(7, reports: 12, daysAgo: 45, inTexas: 0), log: nil, homeState: "TX", now: now)
        let lone = SignalRanker.strength(snapshot: nil, lead: reported(8, reports: 1, daysAgo: 45, inTexas: 0), log: nil, homeState: "TX", now: now)
        check("a report counts for more when it is recent and from the user's state, and for less alone",
              "\(fresh.score > stale.score) \(stale.score > lone.score)", "true true")
        check("an old report still says its age", "\(stale.highlights.contains("seen 45 days ago"))", "true")

        // Home Depot's clearance listing shows only the online price: no depth is read from it.
        var hidden = reading(9, price: 500, was: 5000, stock: 3)
        hidden.notes.append(RetailerClient.hiddenClearancePriceNote)
        check("a page that hides the clearance price is not ranked on its online price",
              SignalRanker.strength(snapshot: hidden, lead: nil, log: nil, now: now).tier.word, "None yet")

        // Lists put the strongest first and leave the rest in the order they came.
        reset()
        let model = makeModel("signals1")
        let leads = [reported(11, reports: 1, daysAgo: 45, inTexas: 0), reported(12, reports: 12, daysAgo: 1, inTexas: 0), reported(13, reports: 1, daysAgo: 45, inTexas: 0)]
        check("the list's \"strongest signals\" order", model.byStrength(leads).map(\.sku).joined(separator: ","),
              [leads[1], leads[0], leads[2]].map(\.sku).joined(separator: ","))

        // The number a shopper holds against the shelf tag.
        var noSKU = reading(14, price: 500, was: 5000, stock: 3)
        noSKU.sku = nil
        check("row number: the store SKU when a source gave one", model.storeSKU(snapshot: reading(15, price: 500, was: 5000, stock: 3)) ?? "nil", CannedWeb.sku(15))
        check("row number: the reported penny's SKU when the page gave none", model.storeSKU(snapshot: noSKU, lead: lead(14)) ?? "nil", CannedWeb.sku(14))
        check("row number: a tracked UPC is not passed off as a SKU", model.storeSKU(snapshot: noSKU, trackedCode: "012345678905") ?? "nil", "nil")
        let shownNumber = ItemNumberChip.number(sku: nil, upc: "012345678905", pageID: "300000014")
        check("row number: with no SKU the row says which number it is showing", "\(shownNumber.map { "\($0.kind) \($0.digits)" } ?? "nil")", "upc 012345678905")

        var gone = reading(16, price: 500, was: 5000, stock: 0)
        gone.aisle = "32"
        gone.bay = "001"
        check("none on hand keeps its place on the row", StockText.text(for: gone) ?? "nil", "0 on hand · Aisle 32, Bay 001")
    }

    // MARK: Where an item is

    static func areaChecks() async {
        func placed(_ n: Int, _ title: String, brand: String?, category: String?, aisle: String?, bay: String? = nil, hoursAgo: Double = 0) -> ProductSnapshot {
            var snapshot = page(n, store: hdA, hoursAgo: hoursAgo)
            snapshot.title = title
            snapshot.brand = brand
            snapshot.category = category
            snapshot.aisle = aisle
            snapshot.bay = bay
            return snapshot
        }
        let drill = placed(1, "18V Cordless Drill Kit", brand: "Ryobi", category: "Power Tools", aisle: "12", bay: "004")
        let driver = placed(2, "18V Cordless Impact Driver", brand: "Ryobi", category: "Power Tools", aisle: "12", bay: "010")
        let saw = placed(3, "18V Cordless Circular Saw", brand: "Ryobi", category: "Power Tools", aisle: "12", bay: "006")
        let light = placed(4, "4 ft. LED Shop Light", brand: "Commercial Electric", category: "Lighting", aisle: "27", bay: "002")
        let hose = placed(5, "50 ft. Garden Hose", brand: "Flexon", category: "Outdoors", aisle: nil)
        let note = placed(6, "Patio Chair", brand: nil, category: "Outdoors", aisle: "See an associate")
        let garden = placed(7, "Ceramic Planter", brand: nil, category: "Outdoors", aisle: "GC", bay: "003")
        let older = placed(1, "18V Cordless Drill Kit", brand: "Ryobi", category: "Power Tools", aisle: "14", bay: "001", hoursAgo: 48)
        let guide = StoreAreaGuide(readings: [older, drill, driver, saw, light, hose, note, garden])

        check("one place per product, the newest reading's; a note in the aisle field is not a place",
              "\(guide.placed.count) placed, the drill in aisle \(guide.spot(for: nil, lead: lead(1))?.aisle ?? "nil")", "5 placed, the drill in aisle 12")
        check("an item's own aisle and bay", guide.spot(for: drill)?.text ?? "nil", "Aisle 12, Bay 004")
        check("a reported penny with no page of its own takes its place from a matching reading", guide.spot(for: nil, lead: lead(4))?.text ?? "nil", "Aisle 27, Bay 002")
        check("no place known", guide.spot(for: hose)?.text ?? "nil", "nil")
        if let spot = guide.spot(for: drill) {
            check("others in the same aisle, nearest bay first, without the item itself",
                  guide.neighbors(of: spot, excluding: drill).map { $0.bay ?? "?" }.joined(separator: ","), "006,010")
        }
        let guess = guide.estimate(title: "18V Cordless Reciprocating Saw", brand: "Ryobi", category: "Power Tools")
        check("an item with no place: the aisle its nearest likenesses share, and what they have in common",
              guess.map { "aisle \($0.aisle), \($0.confidence), shared \($0.shared ?? "nothing"), from \($0.basis.count)" } ?? "no guess",
              "aisle 12, likely, shared Ryobi, from 3")
        let single = guide.estimate(title: "2 ft. LED Shop Light", brand: "Commercial Electric", category: "Lighting")
        check("one likeness is a possibility, not a likelihood", single.map { "aisle \($0.aisle), \($0.confidence)" } ?? "no guess", "aisle 27, possible")
        check("nothing alike: no guess", guide.estimate(title: "Kitchen Faucet", brand: "Delta", category: "Plumbing").map(\.aisle) ?? "no guess", "no guess")
        check("aisles in walking order: numbers low to high, then lettered areas", guide.aisles.map { "\($0.name) (\($0.count))" }.joined(separator: ", "), "12 (3), 27 (1), GC (1)")
        check("aisle 2 comes before aisle 10", "\(StoreAreaGuide.walkKey("2") < StoreAreaGuide.walkKey("10")) \(StoreAreaGuide.walkKey("10") < StoreAreaGuide.walkKey("GC"))", "true true")
    }

    // MARK: What a refresh reports as it runs

    static func progressChecks() async {
        reset()
        let model = makeModel("progress1")
        let activity = model.activity
        let items = ["a": "First item", "b": "Second item", "c": "Third item"].sorted { $0.key < $1.key }
            .map { (id: $0.key, title: $0.value, summary: "$8.74 · 3 here · Aisle 32, Bay 004") }
        check("nothing running: no card", "running \(activity.isRunning), summary \(activity.summary ?? "none")", "running false, summary none")
        activity.showSample(store: hdA, retailer: .homeDepot, finished: false, items: items)
        check("part-way through: the item being checked is named, and the ones before it are listed with what they showed",
              "running \(activity.isRunning), now \(activity.checkingNow?.title ?? "none"), done \(activity.finishedChecks.count), row marked \(activity.isChecking(tracked: "c")), earlier row marked \(activity.isChecking(tracked: "a"))",
              "running true, now Third item, done 2, row marked true, earlier row marked false")
        check("progress moves forward and says which step it is on", "\(activity.fraction > 0 && activity.fraction < 1), step \(activity.stepText ?? "none")", "true, step Step 4 of 5")
        check("an item that could not be read says why", activity.finishedChecks.contains { if case .failed = $0.outcome { true } else { false } } ? "said" : "not said", "said")
        activity.dismiss()
        activity.showSample(store: hdA, retailer: .homeDepot, finished: true, items: items)
        check("finished: a summary stays, with every item checked, and no row is marked",
              "running \(activity.isRunning), summary \(activity.summary != nil), done \(activity.finishedChecks.count), row marked \(activity.isChecking(tracked: "c"))",
              "running false, summary true, done 3, row marked false")
        PageActivity.shared.idle()
    }
}
#endif
