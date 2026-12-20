#if DEBUG
import Foundation

/// Launch hooks and scripted checks for the assistant, for debug builds.
///
/// `PF_ASSISTANT=ask|list|detail|working|failed|settings|models` opens the assistant from the
/// Deals tab in that state, for screenshots (`detail` opens the first item of the list,
/// `models` the list of models in the settings). `PF_AI_CHECK=1` (with `PF_DEMO=1`) runs the whole exchange
/// with Claude against canned answers: no key, nothing sent, nothing spent. It prints one
/// `PF_AI ok` or `PF_AI FAIL` line per check and a `PF_AI total` line.
enum AssistantDebug {
    private static var environment: [String: String] { ProcessInfo.processInfo.environment }

    static var launchState: String? { environment["PF_ASSISTANT"] }
    static var opensAtLaunch: Bool { launchState != nil }
    static var opensSettings: Bool { launchState == "settings" || launchState == "models" }
    static var listsByAisle: Bool { environment["PF_ASSISTANT_ORDER"] == "aisle" }
    /// `PF_AI_KEY_SHOWN=1` draws the settings as they look with a key saved, without one.
    static var showsSavedKey: Bool { environment["PF_AI_KEY_SHOWN"] != nil }
    static var isScripted: Bool { environment["PF_AI_CHECK"] != nil }

    private static var hookRan = false

    static func runLaunchHook(model: AppModel) async {
        guard let state = launchState, !hookRan else { return }
        hookRan = true
        // Sample data is loaded by the root view's own task, a moment after launch.
        try? await Task.sleep(for: .seconds(1.5))
        let assistant = model.assistant
        switch state {
        case "list", "detail":
            assistant.ask(environment["PF_ASSISTANT_TEXT"] ?? "Tools", model: model, retailer: model.activeRetailer)
        case "working":
            assistant.showSample(steps: [
                .init(symbol: "sparkles", text: "Asking Claude Opus 5.5", state: .done),
                .init(symbol: "magnifyingglass", text: "Looking through the app's lists for light, lamp, bulb, led, fixture", detail: "14 items", state: .done),
                .init(symbol: "globe", text: "Searching Home Depot's clearance for “light”", detail: "9 results, 4 not on the app's lists", state: .done),
                .init(symbol: "antenna.radiowaves.left.and.right", text: "Checking 52 in. LED Ceiling Fan at the store", state: .running),
            ], request: "Lighting")
        case "failed":
            assistant.showSample(failure: ClaudeError.badKey.localizedDescription, needsKey: true, request: "Lighting")
        default:
            break
        }
    }

    // MARK: Scripted checks

    private static var passed = 0
    private static var failed = 0

    private static func check(_ name: String, _ ok: Bool, _ detail: @autoclosure () -> String = "") {
        if ok { passed += 1 } else { failed += 1 }
        let note = ok ? "" : " | \(detail())"
        print("PF_AI \(ok ? "ok  " : "FAIL") | \(name)\(note)")
    }

    /// One canned answer, and what the request that earns it must look like.
    private struct Canned {
        var status = 200
        var body: [String: Any]
    }

    /// Answers requests from a script, and keeps each request for the checks to read. It
    /// lives on the main actor, as the checks do; the transport hops there to answer.
    private final class Script {
        private var answers: [Canned]
        private(set) var requests: [URLRequest] = []

        init(_ answers: [Canned]) { self.answers = answers }

        func next(for request: URLRequest) -> (Data, HTTPURLResponse) {
            requests.append(request)
            let canned = answers.isEmpty ? Canned(status: 500, body: ["type": "error", "error": ["type": "api_error", "message": "script ran out"]]) : answers.removeFirst()
            let data = (try? JSONSerialization.data(withJSONObject: canned.body)) ?? Data()
            let response = HTTPURLResponse(url: request.url ?? ClaudeClient.messagesURL, statusCode: canned.status, httpVersion: "HTTP/1.1", headerFields: nil)!
            return (data, response)
        }

        var bodies: [[String: Any]] {
            requests.compactMap { $0.httpBody.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] } }
        }

        var transport: ClaudeClient.Transport {
            { [self] request in await next(for: request) }
        }
    }

    private static func message(_ content: [[String: Any]], stop: String, input: Int = 1200, output: Int = 150) -> Canned {
        Canned(body: [
            "id": "msg_test", "type": "message", "role": "assistant", "model": "claude-opus-5-5",
            "content": content, "stop_reason": stop,
            "usage": ["input_tokens": input, "output_tokens": output, "cache_read_input_tokens": 0, "cache_creation_input_tokens": 0],
        ])
    }

    private static func failure(_ status: Int, _ type: String) -> Canned {
        Canned(status: status, body: ["type": "error", "error": ["type": type, "message": "scripted"]])
    }

    private static func toolUse(_ id: String, _ name: String, _ input: [String: Any]) -> [String: Any] {
        ["type": "tool_use", "id": id, "name": name, "input": input]
    }

    private static func same(_ a: Any?, _ b: Any?) -> Bool {
        guard let a, let b, JSONSerialization.isValidJSONObject(a), JSONSerialization.isValidJSONObject(b),
              let left = try? JSONSerialization.data(withJSONObject: a, options: .sortedKeys),
              let right = try? JSONSerialization.data(withJSONObject: b, options: .sortedKeys)
        else { return false }
        return left == right
    }

    private static func settle(_ assistant: ShoppingAssistant) async {
        var waited = 0
        while assistant.isWorking, waited < 400 {
            try? await Task.sleep(for: .milliseconds(25))
            waited += 1
        }
    }

    /// Every object in a strict schema must list all of its fields as required and allow no
    /// others, all the way down.
    private static func isStrict(_ schema: [String: Any]) -> Bool {
        if schema["type"] as? String == "object" {
            guard let properties = schema["properties"] as? [String: Any],
                  let required = schema["required"] as? [String],
                  schema["additionalProperties"] as? Bool == false,
                  Set(required) == Set(properties.keys)
            else { return false }
            return properties.values.allSatisfy { value in (value as? [String: Any]).map { isStrict($0) } ?? false }
        }
        if schema["type"] as? String == "array" {
            return (schema["items"] as? [String: Any]).map { isStrict($0) } ?? false
        }
        return schema["type"] is String
    }

    static func runChecksIfRequested(model: AppModel) async {
        guard isScripted else { return }
        let assistant = model.assistant
        let retailer = Retailer.homeDepot
        let key = "sk-ant-test-0000000000000000000000000000000000000000"
        let savedChoice = UserDefaults.standard.string(forKey: AssistantModelChoice.settingKey)
        UserDefaults.standard.set(AssistantModelChoice.opus.rawValue, forKey: AssistantModelChoice.settingKey)
        defer {
            UserDefaults.standard.set(savedChoice, forKey: AssistantModelChoice.settingKey)
            assistant.transport = ClaudeClient.network
            assistant.keyOverride = nil
            assistant.forcesClaude = false
            assistant.clear()
            print("PF_AI total | passed \(passed) | failed \(failed)")
        }

        assistant.forgetRefusals()

        // The tools as sent.
        let tools = AssistantTools.definitions
        check("tools parse", tools.count == 4, "got \(tools.count)")
        check("tool names", AssistantTools.toolNames == [AssistantTools.search, AssistantTools.siteSearch, AssistantTools.item, AssistantTools.liveCheck],
              "\(AssistantTools.toolNames)")
        check("tools are strict", tools.allSatisfy { $0["strict"] as? Bool == true && ($0["input_schema"] as? [String: Any]).map(isStrict) == true })
        check("answer schema is strict", isStrict(AssistantTools.answerSchema))
        check("answer schema uses only what the API takes", usesOnlySupported(AssistantTools.answerSchema))
        check("the instructions ask for JSON and name the store's site", AssistantTools.systemPrompt.contains("one JSON object")
              && AssistantTools.systemPrompt.contains(AssistantTools.siteSearch) && !AssistantTools.systemPrompt.contains("present_checklist"))

        // Formatting marks never reach the screen.
        check("plain: bold, underline, code", AssistantText.plain("**Bold** and __this__ and `code`") == "Bold and this and code")
        check("plain: heading and bullets", AssistantText.plain("# Heading\n- one\n* two") == "Heading one two", AssistantText.plain("# Heading\n- one\n* two"))
        check("plain: link keeps its words", AssistantText.plain("See [the page](https://example.com/a) now") == "See the page now")
        check("plain: emphasis, not an underscore in a word", AssistantText.plain("an _emphasis_ here, snake_case kept") == "an emphasis here, snake_case kept",
              AssistantText.plain("an _emphasis_ here, snake_case kept"))
        check("plain: nothing", AssistantText.plain(nil) == "" && AssistantText.plain("  \n ") == "")
        let fenced = "Here you go:\n```json\n{\"title\": \"## Lights\", \"summary\": \"**Two** found.\", \"items\": [{\"id\": \" HD-1 \", \"reason\": \"*Deep* cut.\", \"action\": \"Scan it\", \"priority\": \"First\", \"department\": \"LIGHTING_FANS\", \"kind\": \"shop light\"}], \"tips\": [\"- Go early\", \" \"]}\n```"
        let parsed = AssistantAnswer.parse(fenced)
        check("answer: read through a code fence and stray words", parsed?.title == "Lights" && parsed?.summary == "Two found.", "\(String(describing: parsed))")
        check("answer: item fields cleaned", parsed?.picks.first == AssistantAnswer.Pick(id: "HD-1", reason: "Deep cut.", action: "Scan it", priority: .first, department: .lighting, kind: "shop light"),
              "\(String(describing: parsed?.picks))")
        check("answer: blank tip dropped", parsed?.tips == ["Go early"])
        check("answer: words are not an answer", AssistantAnswer.parse("Nothing here matches.") == nil && AssistantAnswer.parse("{\"other\": 1}") == nil)

        // Departments, for the place of last resort.
        check("department: from the title", StoreDepartment.guess(title: "4 ft. LED Linkable Shop Light, 5000 Lumens") == .lighting
              && StoreDepartment.guess(title: "18V Cordless Drill/Driver Kit with 2 Batteries") == .tools
              && StoreDepartment.guess(title: "Single-Handle Bathroom Faucet, Matte Black") == .bath
              && StoreDepartment.guess(title: "21 in. Self-Propelled Lawn Mower") == .outdoorPower,
              "\(String(describing: StoreDepartment.guess(title: "21 in. Self-Propelled Lawn Mower")))")
        check("department: the source's own name first", StoreDepartment.guess(title: "Trimmer Line", category: "Outdoor Power Equipment") == .outdoorPower
              && StoreDepartment.named("Window Treatments") == .decor && StoreDepartment.named("Lumber & Composites") == .lumber)
        check("department: the brand when the title says nothing", StoreDepartment.guess(title: "Zzqq 4000", brand: "Ryobi") == .tools
              && StoreDepartment.guess(title: "Behr Zzqq 4000") == .paint && StoreDepartment.guess(title: "Zzqq 4000") == nil)
        check("kind words: the noun at the end of the name", AppModel.kindWords(title: "Hampton Bay Parkwood 14 Lumen Bronze 2-Tone Finish LED Weather Resistant Outdoor Solar Path Light with Glass Lens (4-Pack)", brand: "Hampton Bay") == "Outdoor Solar Path Light"
              && AppModel.kindWords(title: "Makita 3 lbs. 0.080 in. x 1,200 ft. Round Trimmer Line in Green T-03377", brand: "Makita") == "Round Trimmer Line",
              AppModel.kindWords(title: "Makita 3 lbs. 0.080 in. x 1,200 ft. Round Trimmer Line in Green T-03377", brand: "Makita"))

        // A place for every item, whatever is known.
        var shelved = ProductSnapshot(retailer: .homeDepot, title: "6 in. Canless Recessed Light (4-Pack)")
        shelved.storeNumber = "9001"
        shelved.itemID = "900100001"
        shelved.aisle = "18"
        shelved.bay = "004"
        shelved.fetchedAt = Date.now.addingTimeInterval(-20 * 86_400)
        var soldOut = shelved
        soldOut.aisle = nil
        soldOut.bay = nil
        soldOut.stockNote = "Pickup: Unavailable"
        soldOut.fetchedAt = .now
        let memory = ShelfMemory(fileName: nil)
        memory.absorb([shelved], retailer: .homeDepot, store: "9001")
        let recalling = StoreAreaGuide(readings: [soldOut], remembered: memory.readings(retailer: .homeDepot, store: "09001"))
        let remembered = recalling.place(title: soldOut.title, brand: nil, category: nil, snapshot: soldOut)
        check("place: a sold-out item keeps the shelf it was read on", remembered.isOwn && remembered.text == "Aisle 18, Bay 004", remembered.text)
        check("place: and says how old that is", remembered.note()?.contains("weeks ago") == true, remembered.note() ?? "nil")
        check("place: remembered shelves are not listed as marked-down neighbours", recalling.aisles.isEmpty && recalling.placed.isEmpty)
        check("place: the memory keeps no price or count", memory.readings(retailer: .homeDepot, store: "9001").allSatisfy { $0.priceCents == nil && $0.stock == nil && $0.stockNote == nil })
        var stranger = ProductSnapshot(retailer: .homeDepot, title: "4 ft. LED Shop Light")
        stranger.itemID = "900100002"
        let byDepartment = recalling.place(title: stranger.title, brand: nil, category: nil, snapshot: stranger)
        check("place: nothing alike on record gives the department's aisle", byDepartment.text == "Lighting & fans: aisle 18" || byDepartment.estimate?.aisle == "18", byDepartment.text)
        let bare = StoreAreaGuide(readings: [])
        check("place: no readings at all gives the department", bare.place(title: stranger.title, brand: nil, category: nil, snapshot: stranger).text == "Lighting & fans department")
        check("place: the assistant's department is used", bare.place(title: "Zzqq 4000", brand: nil, category: nil, snapshot: nil, department: .paint).text == "Paint department")
        let unplaced = bare.place(title: "Zzqq 4000", brand: nil, category: nil, snapshot: nil)
        check("place: even an unknown item is sent somewhere", !unplaced.text.isEmpty && unplaced.note() != nil && unplaced.aisle == nil, unplaced.text)
        // The store's own map of its aisles.
        let floor = StoreFloorMap(storeNumber: "9001", aisles: [
            .init(number: "3", names: ["CEILING FANS"]), .init(number: "1", names: ["INTERIOR LIGHTING"]), .init(number: "2", names: ["INTERIOR LIGHTING"]),
            .init(number: "5", names: ["LIGHT BULBS"]), .init(number: "8", names: ["EXT CORD/WORKLIGHT/SURGE"]), .init(number: "13", names: ["PORTABLE POWER"]),
            .init(number: "14", names: ["PORTABLE POWER"]), .init(number: "15", names: ["HAND TOOLS"]), .init(number: "36", names: ["FIXTURES"]),
            .init(number: "38", names: ["FAUCETS"]), .init(number: "53", names: ["TOOLS"]), .init(number: "9", names: ["AIR CIRCULATION/ACCES."]),
            .init(number: "43", names: ["FLOORING TOOLS & MATERIA"]), .init(number: "33", names: ["INTERIOR DOORS"]),
        ])
        check("map: a name that is the item's kind", floor.match(kind: "ceiling fan", title: "52 in. Ceiling Fan with Light")?.aisles == ["3"]
              && floor.match(kind: "kitchen faucet", title: "Pull-Down Kitchen Faucet")?.aisles == ["38"]
              && floor.match(kind: nil, title: "Interior Door Slab, 30 in.")?.aisles == ["33"])
        check("map: words that only stand apart are not a match", floor.match(kind: "outdoor string lights", title: "48 ft. Outdoor String Lights, 24 Bulbs") == nil)
        check("map: a loose word is not a match", floor.match(kind: "shop light fixture", title: "LED Shop Light Fixture") == nil
              && floor.match(kind: "impact driver", title: "20V Impact Driver (Tool Only)") == nil)
        check("map: two words the map writes as one", floor.match(kind: "work light", title: "LED Work Light")?.name == "Ext cord, worklight, surge",
              floor.match(kind: "work light", title: "LED Work Light")?.name ?? "nil")
        check("map: a department's aisles", floor.aisles(of: .lighting)?.aisles == ["1", "2", "3", "5"] && floor.aisles(of: .tools)?.aisles == ["13", "14", "15"]
              && floor.aisles(of: .heatingCooling)?.aisles == ["9"] && floor.aisles(of: .flooring)?.aisles == ["43"] && floor.aisles(of: .appliances) == nil,
              "\(floor.aisles(of: .lighting)?.aisles ?? []) \(floor.aisles(of: .tools)?.aisles ?? []) \(floor.aisles(of: .heatingCooling)?.aisles ?? [])")
        check("map: a name copied from it, however it is spaced", floor.aisles(named: " portable  power ")?.aisles == ["13", "14"] && floor.aisles(named: "NOT ON THE MAP") == nil)
        check("map: names in plain words", StoreFloorMap.label("EXT CORD/WORKLIGHT/SURGE") == "Ext cord, worklight, surge" && StoreFloorMap.label("BBQ GRILL") == "BBQ grill")
        check("aisle lists", ItemPlace.list(["1", "2", "3", "5"]) == "aisles 1 to 3 and 5" && ItemPlace.list(["13", "14"]) == "aisles 13 and 14" && ItemPlace.list(["7"]) == "aisle 7"
              && ItemPlace.list(["1", "2", "3"]) == "aisles 1 to 3" && ItemPlace.list(["1", "3", "5", "7", "9", "11"]) == "aisles 1, 3, 5, 7 and more", ItemPlace.list(["1", "2", "3", "5"]))
        let withMap = StoreAreaGuide(readings: [soldOut], remembered: memory.readings(retailer: .homeDepot, store: "9001"), map: floor)
        let fan = withMap.place(title: "52 in. Ceiling Fan with Light", brand: nil, category: nil, snapshot: nil, kind: "ceiling fan")
        check("place: the store's own map names the aisle", fan.text == "Ceiling fans: aisle 3" && !fan.isOwn && fan.isNarrow && fan.note()?.contains("own map") == true, fan.text)
        let light = StoreAreaGuide(readings: [], map: floor).place(title: stranger.title, brand: nil, category: nil, snapshot: stranger, kind: "shop light")
        check("place: the map by department when no name is the item's kind", light.text == "Lighting & fans: aisles 1 to 3 and 5" && !light.isNarrow, light.text)
        check("place: the name the assistant picked from the map", StoreAreaGuide(readings: [], map: floor)
            .place(title: "Zzqq 4000", brand: nil, category: nil, snapshot: nil, shelfLabel: "hand tools").text == "Hand tools: aisle 15")
        check("place: the item's own shelf comes before the map", withMap.place(title: soldOut.title, brand: nil, category: nil, snapshot: soldOut, kind: "ceiling fan").text == "Aisle 18, Bay 004")
        let drawing = StoreFloorMap.Drawing(view: [0, 0, 100, 200], spin: "", base: "fill: none;", css: "", shapes: "<g class=\"aisle aisle-3\"><rect class=\"rack\" clip-path=\"url(#a)\"></rect><text class=\"aisle-number\">3</text></g>")
        let page = StoreMapSheet.page(drawing, marked: ["3"])
        check("map drawing: the page colours the marked aisle and can load nothing", page.contains(".aisle-3 rect {") && page.contains("default-src 'none'") && page.contains("viewBox=\"0.00 0.00 100.00 200.00\""))
        check("map drawing: shapes only", StoreMapSheet.isPlainDrawing(drawing.shapes) && !StoreMapSheet.isPlainDrawing("<g><script>x()</script></g>")
              && !StoreMapSheet.isPlainDrawing("<g onclick=\"x()\"></g>") && !StoreMapSheet.isPlainDrawing("<image href=\"https://example.com/a.png\"></image>")
              && !StoreMapSheet.isPlainDrawing("<foreignObject></foreignObject>"))
        var unsafe = drawing
        unsafe.shapes = "<g><script>x()</script></g>"
        check("map drawing: anything else is not drawn", !StoreMapSheet.page(unsafe, marked: ["3"]).contains("<script>x()"))
        check("map: kept by store, and read again when old", memory.wantsMap(retailer: .homeDepot, store: "9001"))
        memory.keep(floor, retailer: .homeDepot)
        check("map: kept", !memory.wantsMap(retailer: .homeDepot, store: "09001") && memory.map(retailer: .homeDepot, store: "9001")?.aisles.count == floor.aisles.count
              && memory.wantsMap(retailer: .homeDepot, store: "9001", now: Date.now.addingTimeInterval(31 * 86_400)) && memory.wantsMap(retailer: .homeDepot, store: "9002"))

        memory.link(["i:900100002"], to: shelved, retailer: .homeDepot, store: "9001")
        let near = bare.place(title: stranger.title, brand: nil, category: nil, snapshot: stranger, linked: memory.linked(["i:900100002"], retailer: .homeDepot, store: "9001"))
        check("place: a similar item looked up on the site is worded as near", near.text == "Near aisle 18, Bay 004" && !near.isOwn, near.text)

        // The key, before anything is sent.
        check("key: empty", APIKeyStore.problem(with: "  ") != nil)
        check("key: wrong prefix", APIKeyStore.problem(with: String(repeating: "a", count: 60)) != nil)
        check("key: admin", APIKeyStore.problem(with: "sk-ant-admin" + String(repeating: "a", count: 60)) != nil)
        check("key: space inside", APIKeyStore.problem(with: "sk-ant-api03-abc def" + String(repeating: "a", count: 40)) != nil)
        check("key: good", APIKeyStore.problem(with: " \(key)\n") == nil)
        check("key: masked", !APIKeyStore.masked(key).contains("test"))

        // Errors by status and type, never by message.
        func mapped(_ status: Int, _ type: String, code: String? = nil) -> ClaudeError {
            var error: [String: Any] = ["type": type, "message": "m"]
            if let code { error["details"] = ["error_code": code] }
            let data = (try? JSONSerialization.data(withJSONObject: ["type": "error", "error": error])) ?? Data()
            return ClaudeError(status: status, data: data)
        }
        check("error 401", mapped(401, "authentication_error") == .badKey)
        check("error 402", mapped(402, "billing_error") == .billing("m"))
        check("error 404", mapped(404, "not_found_error") == .modelUnavailable)
        check("error 429", mapped(429, "rate_limit_error") == .rateLimited)
        check("error 429 spend cap", mapped(429, "rate_limit_error", code: "enforced_spend_limit_reached") == .spendLimit)
        check("error 529", mapped(529, "overloaded_error") == .overloaded)
        check("error 500", mapped(500, "api_error") == .server(500))
        check("error 400", mapped(400, "invalid_request_error") == .invalidRequest("m"))
        check("error with no body", ClaudeError(status: 503, data: Data()) == .server(503))
        check("retry only what can pass", ClaudeError.rateLimited.isRetryable && ClaudeError.overloaded.isRetryable && !ClaudeError.badKey.isRetryable && !ClaudeError.invalidRequest(nil).isRetryable)

        // The request body.
        let sample = ShoppingAssistant.body(choice: .opus, messages: [["role": "user", "content": "x"]], fallbacks: true)
        check("body: model and limit", sample["model"] as? String == "claude-opus-5-5" && sample["max_tokens"] as? Int == 16_000)
        check("body: no sampling settings", sample["temperature"] == nil && sample["top_p"] == nil && sample["top_k"] == nil)
        check("body: no thinking override", sample["thinking"] == nil)
        check("body: effort", (sample["output_config"] as? [String: Any])?["effort"] as? String == "medium")
        let format = (sample["output_config"] as? [String: Any])?["format"] as? [String: Any]
        check("body: the answer is held to a JSON schema", format?["type"] as? String == "json_schema" && same(format?["schema"], AssistantTools.answerSchema))
        let loose = ShoppingAssistant.body(choice: .opus, messages: [], fallbacks: false, format: false)
        check("body: without the schema and the fallback", (loose["output_config"] as? [String: Any])?["format"] == nil && loose["fallbacks"] == nil)
        check("body: system is cached", ((sample["system"] as? [[String: Any]])?.first?["cache_control"] as? [String: Any])?["type"] as? String == "ephemeral")
        check("body: fallbacks on", sample["fallbacks"] as? String == "default")
        check("body: haiku has no fallbacks", !AssistantModelChoice.haiku.supportsFallbacks)
        let once = try? ClaudeClient.encode(sample), twice = try? ClaudeClient.encode(sample)
        check("body: same bytes each time", once != nil && once == twice)

        // What the app holds, as the tools see it.
        let catalog = AssistantCatalog(model: model, retailer: retailer)
        check("catalog has items", catalog.entries.count >= 3, "\(catalog.entries.count)")
        check("catalog ids are unique", Set(catalog.entries.map(\.id)).count == catalog.entries.count)
        check("stem", AssistantCatalog.stem("Lights ") == "light" && AssistantCatalog.stem("glass") == "glass" && AssistantCatalog.stem("LED") == "led")
        let everything = catalog.search(.init(limit: 40))
        check("search: all, strongest first", everything.total == catalog.entries.count
              && zip(everything.items, everything.items.dropFirst()).allSatisfy { $0.strength.score >= $1.strength.score })
        check("search: no match", catalog.search(.init(keywords: ["zzzzqq"])).total == 0)
        check("search: paging", catalog.search(.init(limit: 1, offset: 1)).items.first?.id == everything.items.dropFirst().first?.id)
        let ranked = ShoppingAssistant.rank(request: "Best things to check here", catalog: catalog, maker: .sample)
        check("on-device list", (ranked.list?.items.count ?? 0) > 0, ranked.reply?.text ?? "")
        if var plain = ranked.list {
            for at in plain.items.indices { plain.items[at].priority = .then }
            check("list: with nothing to check first, the group is not headed \"Then\"", plain.byPriority.map(\.heading) == ["Check these"])
        }
        check("on-device list: keywords", ShoppingAssistant.keywords(in: "Best lighting deals at my store, please") == ["lighting"])
        check("every item has somewhere to look", catalog.entries.allSatisfy { !catalog.place(of: $0).text.isEmpty })
        check("an item with its own aisle shows that aisle", catalog.entries.contains { catalog.place(of: $0).isOwn })
        let whole = AssistantChecklist(
            title: "All", summary: "", request: "", retailer: retailer, store: catalog.store,
            items: catalog.entries.map { ShoppingAssistant.item($0, catalog: catalog, reason: "", action: "", priority: .then) }, tips: [], maker: .sample
        )
        check("by aisle: every item is in one group", whole.stops.reduce(0) { $0 + $1.items.count } == catalog.entries.count)
        check("by aisle: no group of items with nowhere to go", whole.stops.allSatisfy { !$0.heading.lowercased().contains("not known") && !$0.heading.isEmpty },
              "\(whole.stops.map(\.heading))")
        guard everything.items.count >= 2, let store = catalog.store else { return }
        let first = everything.items[0], second = everything.items[1]
        let cards = DemoData.siteFinds(matching: "light", at: store)
        check("sample site search finds items on no list", cards.count >= 2 && cards.allSatisfy { card in !catalog.entries.contains { $0.snapshot?.itemID == card.itemID } })
        check("sample site search: nothing for nonsense", DemoData.siteFinds(matching: "zzzzqq", at: store).isEmpty)
        let siteID = "HD-\(cards.first?.itemID ?? "")"

        // No key: nothing is sent.
        let untouched = Script([])
        assistant.transport = untouched.transport
        assistant.keyOverride = nil
        assistant.forcesClaude = true
        if !APIKeyStore.hasKey {
            assistant.ask("Lighting", model: model, retailer: retailer)
            await settle(assistant)
            check("no key: says so", assistant.needsKey && assistant.failure != nil)
            check("no key: nothing sent", untouched.requests.isEmpty)
        }

        func json(_ object: [String: Any]) -> [[String: Any]] {
            let data = (try? JSONSerialization.data(withJSONObject: object, options: .sortedKeys)) ?? Data()
            return [["type": "text", "text": String(data: data, encoding: .utf8) ?? "{}"]]
        }
        func pick(_ id: String, _ reason: String, _ priority: String, _ department: String = "tools", label: String = "") -> [String: Any] {
            ["id": id, "reason": reason, "action": "Scan the shelf tag", "priority": priority, "department": department, "kind": "shop light", "shelf_label": label]
        }

        // The whole exchange. The first request carries the fallback setting and is turned
        // down, so it is sent again without; then the service is busy once; then two turns
        // of tool calls and the answer, which is JSON.
        let thinking: [String: Any] = ["type": "thinking", "thinking": "", "signature": "sig/one+two=="]
        let firstTurn: [[String: Any]] = [thinking, toolUse("toolu_1", AssistantTools.search, [
            "keywords": ["tools", "drill"], "source": "any", "min_signal": "any", "in_stock_only": false, "limit": 10, "offset": 0,
        ])]
        let secondTurn: [[String: Any]] = [
            ["type": "text", "text": "Now the **site**."],
            toolUse("toolu_2", AssistantTools.item, ["id": first.id]),
            toolUse("toolu_3", AssistantTools.liveCheck, ["id": first.id]),
            toolUse("toolu_4", AssistantTools.siteSearch, ["query": "light", "scope": "clearance"]),
            toolUse("toolu_5", "no_such_tool", [:]),
        ]
        let thirdTurn = json([
            "title": "## Three to check", "summary": "A **scripted** list.",
            "items": [
                pick(first.id, "**Strong** signals.", "first"),
                pick("HD-not-a-real-id", "x", "then"),
                pick(second.id.lowercased(), "Worth a look.", "if_time"),
                pick(first.id, "Twice.", "then"),
                pick(siteID, "On the site's clearance listing, unavailable here.", "then", "lighting_fans", label: " outdoor lighting "),
            ],
            "tips": ["- Go early.", " "],
        ])
        let script = Script([
            failure(400, "invalid_request_error"),
            failure(529, "overloaded_error"),
            message(firstTurn, stop: "tool_use"),
            message(secondTurn, stop: "tool_use"),
            message(thirdTurn, stop: "end_turn"),
        ])
        assistant.transport = script.transport
        assistant.keyOverride = key
        assistant.ask("Tools", model: model, retailer: retailer)
        await settle(assistant)

        let list = assistant.checklist
        check("exchange: a list came back", list != nil, assistant.failure ?? assistant.reply ?? "nothing")
        check("exchange: unknown and repeated ids dropped, the site's find kept", list?.items.map(\.id) == [first.id, second.id, siteID], "\(list?.items.map(\.id) ?? []) want \(siteID)")
        check("exchange: priorities", list?.items.map(\.priority) == [.first, .ifTime, .then])
        check("exchange: group headings", list?.byPriority.map(\.heading) == ["Check first", "Then", "If there's time"], "\(list?.byPriority.map(\.heading) ?? [])")
        check("exchange: no formatting marks in the title, summary, reasons or tips",
              list?.title == "Three to check" && list?.summary == "A scripted list." && list?.items.first?.reason == "Strong signals." && list?.tips == ["Go early."],
              "\(list?.title ?? "") | \(list?.summary ?? "") | \(list?.items.first?.reason ?? "") | \(list?.tips ?? [])")
        check("exchange: made by Claude", list?.maker == .claude(AssistantModelChoice.opus.name))
        check("exchange: usage added up", list?.usage?.total == 3 * 1350, "\(list?.usage?.total ?? -1)")
        check("exchange: live check marked", list?.items.first?.checkedLive == true)
        check("exchange: the site's find is an item of its own", list?.items.last?.entry.sources == [.storeSite] && list?.items.last?.entry.snapshot?.inStock == false)
        check("exchange: department and kind kept", list?.items.last?.department == .lighting && list?.items.last?.kind == "shop light")
        check("exchange: every row says where to look", list?.items.allSatisfy { !$0.place.text.isEmpty && !$0.place.text.lowercased().contains("not known") } == true,
              "\(list?.items.map(\.place.text) ?? [])")
        check("exchange: an item no page places is still sent to an aisle or a department", list?.items.last.map { !$0.place.isOwn && ($0.place.aisle != nil || $0.place.text.contains("department")) } == true,
              list?.items.last?.place.text ?? "nil")
        check("exchange: the name picked from the store's map becomes the aisle", list?.items.last?.place.text == "Outdoor lighting: aisle 51" && list?.items.last?.shelfLabel == "outdoor lighting",
              list?.items.last?.place.text ?? "nil")
        check("exchange: five requests", script.requests.count == 5, "\(script.requests.count)")

        let requests = script.requests, bodies = script.bodies
        check("request: goes to Anthropic only", requests.allSatisfy { $0.url == ClaudeClient.messagesURL && $0.httpMethod == "POST" })
        check("request: key and version headers", requests.allSatisfy {
            $0.value(forHTTPHeaderField: "x-api-key") == key && $0.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21"
        })
        check("request: fallback beta only with the setting", requests.first?.value(forHTTPHeaderField: "anthropic-beta") == ClaudeClient.fallbackBeta
              && requests.dropFirst().allSatisfy { $0.value(forHTTPHeaderField: "anthropic-beta") == nil })
        check("request: fallbacks dropped after the 400", bodies.first?["fallbacks"] as? String == "default" && bodies.dropFirst().allSatisfy { $0["fallbacks"] == nil })
        check("request: the schema stays when dropping the fallback was enough", bodies.allSatisfy { (($0["output_config"] as? [String: Any])?["format"]) != nil })
        check("request: system and tools never change", bodies.allSatisfy { same($0["system"], bodies[0]["system"]) && same($0["tools"], bodies[0]["tools"]) })
        if bodies.count == 5 {
            let third = bodies[3]["messages"] as? [[String: Any]] ?? []
            let last = bodies[4]["messages"] as? [[String: Any]] ?? []
            check("history: user, assistant, user", third.map { $0["role"] as? String } == ["user", "assistant", "user"])
            check("history: the answer goes back unchanged", same(third.dropFirst().first?["content"], firstTurn))
            check("history: only ever added to", same(Array(last.prefix(3)), third))
            let results = last.last?["content"] as? [[String: Any]] ?? []
            check("results: one message for the turn", results.map { $0["tool_use_id"] as? String } == ["toolu_2", "toolu_3", "toolu_4", "toolu_5"])
            check("results: unknown tool is an error", results.last?["is_error"] as? Bool == true && results.first?["is_error"] == nil)
            let found = (results.count > 2 ? results[2]["content"] as? String : nil).flatMap { try? JSONSerialization.jsonObject(with: Data($0.utf8)) as? [String: Any] }
            let rows = found?["items"] as? [[String: Any]] ?? []
            check("site search: results handed back with ids and pages left", rows.first?["id"] as? String == siteID && found?["pages_left"] as? Int == ShoppingAssistant.pageLimit - 2
                  && found?["new_to_the_app"] as? Int == cards.count, "\(found ?? [:])")
            check("site search: each result says where to look and what the card showed", rows.allSatisfy { ($0["place"] as? String)?.isEmpty == false && $0["in"] as? [String] == ["store_site"] }
                  && rows.first?["note"] as? String == RetailerClient.clearanceNearbyNote, "\(rows.first ?? [:])")
            let opening = (third.first?["content"] as? String) ?? ""
            check("opening: the request and the store", opening.contains("<request>\nTools\n</request>") && opening.contains("Store:"))
            check("opening: lists the names on the store's map", opening.contains("Names on the store's own map of its aisles, for shelf_label: FASTENERS; HAND TOOLS;"))
            check("opening: says the site can be searched, and how many pages", opening.contains("site can be searched") && opening.hasSuffix(": \(ShoppingAssistant.pageLimit)"), String(opening.suffix(80)))
        }
        check("steps: the live check is shown", assistant.steps.contains { $0.text.hasPrefix("Checking ") && $0.state == .done })
        check("steps: the site search is shown", assistant.steps.contains { $0.text.hasPrefix("Searching ") && $0.state == .done && $0.detail?.contains("not on the app's lists") == true })

        // Anthropic turns the schema down as well: the request goes without it, the answer
        // is still read as JSON, and the next request does not try the schema again.
        assistant.forgetRefusals()
        let nothing = json(["title": "Nothing fits", "summary": "No **lighting** here.", "items": [Any](), "tips": ["Refresh the lists in Deals."]])
        let refused = Script([failure(400, "invalid_request_error"), failure(400, "invalid_request_error"), message(nothing, stop: "end_turn"), message(nothing, stop: "end_turn")])
        assistant.transport = refused.transport
        assistant.clear()
        assistant.ask("Lighting", model: model, retailer: retailer)
        await settle(assistant)
        let tries = refused.bodies.map { (($0["output_config"] as? [String: Any])?["format"] != nil, $0["fallbacks"] != nil) }
        check("schema turned down: fallback dropped first, then the schema", tries.map(\.0) == [true, true, false] && tries.map(\.1) == [true, false, false], "\(tries)")
        check("an empty list is a message the app lays out", assistant.message == ShoppingAssistant.Message(title: "Nothing fits", text: "No lighting here.", suggestions: ["Refresh the lists in Deals."])
              && assistant.checklist == nil && assistant.failure == nil, "\(String(describing: assistant.message))")
        assistant.clear()
        assistant.ask("Lighting", model: model, retailer: retailer)
        await settle(assistant)
        check("schema turned down: not tried again", refused.bodies.count == 4 && (refused.bodies.last?["output_config"] as? [String: Any])?["format"] == nil
              && refused.bodies.last?["fallbacks"] == nil, "\(refused.bodies.count)")
        assistant.forgetRefusals()

        // The answer names only items the app does not hold: the model is told, once.
        let wrong = json(["title": "x", "summary": "x", "items": [pick("HD-nope", "x", "first")], "tips": [String]()])
        let right = json(["title": "One", "summary": "Fixed.", "items": [pick(first.id, "Good.", "first")], "tips": [String]()])
        let correcting = Script([message(wrong, stop: "end_turn"), message(right, stop: "end_turn")])
        assistant.transport = correcting.transport
        assistant.clear()
        assistant.ask("Tools", model: model, retailer: retailer)
        await settle(assistant)
        let told = ((correcting.bodies.last?["messages"] as? [[String: Any]])?.last?["content"] as? String) ?? ""
        check("unknown ids: the model is told and answers again", assistant.checklist?.items.map(\.id) == [first.id] && correcting.requests.count == 2 && told.contains("HD-nope"), told)
        let stubborn = Script([message(wrong, stop: "end_turn"), message(wrong, stop: "end_turn")])
        assistant.transport = stubborn.transport
        assistant.clear()
        assistant.ask("Tools", model: model, retailer: retailer)
        await settle(assistant)
        check("unknown ids: asked once, not for ever", stubborn.requests.count == 2 && assistant.checklist == nil && assistant.message != nil)

        // A declined request, a cut-off one, and a rejected key.
        for (name, answers, expect) in [
            ("refusal", [message([], stop: "refusal")], ClaudeError.refused(nil)),
            ("cut short", [message([toolUse("toolu_9", AssistantTools.search, [:])], stop: "max_tokens")], ClaudeError.cutShort),
            ("bad key", [failure(401, "authentication_error")], ClaudeError.badKey),
        ] as [(String, [Canned], ClaudeError)] {
            let script = Script(answers)
            assistant.transport = script.transport
            assistant.clear()
            assistant.ask("Lighting", model: model, retailer: retailer)
            await settle(assistant)
            check("\(name): told plainly", assistant.failure == expect.localizedDescription && assistant.checklist == nil, assistant.failure ?? "no failure")
            if expect == .badKey { check("bad key: offers settings", assistant.needsKey) }
        }

        // The model answers in words after all: they are shown as plain words.
        let wordy = Script([message([["type": "text", "text": "**Nothing** here matches.\n\n- Try *another* store"]], stop: "end_turn")])
        assistant.transport = wordy.transport
        assistant.clear()
        assistant.ask("Lighting", model: model, retailer: retailer)
        await settle(assistant)
        check("words in place of JSON are shown without their marks", assistant.reply == "Nothing here matches.\n\nTry another store" && assistant.checklist == nil && assistant.failure == nil,
              assistant.reply ?? "nil")

        // Sample data never sends anything.
        assistant.forcesClaude = false
        let silent = Script([])
        assistant.transport = silent.transport
        assistant.clear()
        assistant.ask("Tools", model: model, retailer: retailer)
        await settle(assistant)
        check("sample data: a list, and nothing sent", model.isDemo && assistant.checklist?.maker == .sample && silent.requests.isEmpty)
        check("sample data: every row says where to look, and no shelf is looked up", assistant.checklist?.items.allSatisfy { !$0.place.text.isEmpty } == true && assistant.locating.isEmpty)
    }

    /// The structured-output schema may use only the keywords the API takes.
    private static func usesOnlySupported(_ schema: [String: Any]) -> Bool {
        let allowed: Set<String> = ["type", "properties", "required", "additionalProperties", "items", "enum", "description"]
        guard Set(schema.keys).isSubset(of: allowed) else { return false }
        let inner = (schema["properties"] as? [String: Any])?.values.compactMap { $0 as? [String: Any] } ?? []
        let element = (schema["items"] as? [String: Any]).map { [$0] } ?? []
        return (inner + element).allSatisfy { usesOnlySupported($0) }
    }
}

extension AssistantDebug {
    /// `PF_AI_LIVE=1` (with `PF_DEMO=1`) sends the assistant's real requests to Anthropic over
    /// the network, with a key that is not one. It shows that the app reaches the API and
    /// reads what comes back. The only data sent is the invented sample data, and with no
    /// working key nothing can be spent. It prints `PF_AI_LIVE` lines, ending in `done`.
    ///
    /// It cannot show a whole exchange: that takes a real key, which only the app's owner
    /// has, entered in the app.
    static func runLiveCheckIfRequested(model: AppModel) async {
        guard environment["PF_AI_LIVE"] != nil, model.isDemo else { return }
        let assistant = model.assistant
        let placeholder = "sk-ant-not-a-key-" + String(repeating: "0", count: 40)
        let wire: ClaudeClient.Transport = { request in
            let (data, response) = try await ClaudeClient.network(request)
            let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let type = (object?["error"] as? [String: Any])?["type"] as? String
            let headers = (request.allHTTPHeaderFields ?? [:]).keys.sorted().joined(separator: ",")
            print("PF_AI_LIVE wire | \(request.httpMethod ?? "") \(request.url?.host ?? "")\(request.url?.path ?? "")"
                + " | headers \(headers) | sent \(request.httpBody?.count ?? 0) bytes"
                + " | status \(response.statusCode) | error \(type ?? "none")")
            return (data, response)
        }

        // The key check the settings run when a key is saved.
        let found = await ClaudeClient(apiKey: placeholder, transport: wire).check(model: .opus)
        print("PF_AI_LIVE key check | \(found)")

        // A request, through the assistant's own code.
        assistant.clear()
        assistant.keyOverride = placeholder
        assistant.forcesClaude = true
        assistant.transport = wire
        assistant.ask("Tools", model: model, retailer: .homeDepot)
        var waited = 0
        while assistant.isWorking, waited < 1200 {
            try? await Task.sleep(for: .milliseconds(25))
            waited += 1
        }
        print("PF_AI_LIVE ask | working \(assistant.isWorking) | needsKey \(assistant.needsKey) | failure \(assistant.failure ?? "none")")
        assistant.transport = ClaudeClient.network
        assistant.keyOverride = nil
        assistant.forcesClaude = false
        assistant.clear()
        print("PF_AI_LIVE done")
    }
}

extension ShoppingAssistant {
    /// Puts the assistant in a state for a screenshot.
    func showSample(steps: [Step] = [], failure: String? = nil, needsKey: Bool = false, request: String) {
        showSampleState(steps: steps, failure: failure, needsKey: needsKey, request: request)
    }
}
#endif
