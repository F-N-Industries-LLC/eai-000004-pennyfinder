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
                .init(symbol: "magnifyingglass", text: "Looking for light, lamp, bulb, led, fixture", detail: "14 items", state: .done),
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

        // The tools as sent.
        let tools = AssistantTools.definitions
        check("tools parse", tools.count == 4, "got \(tools.count)")
        check("tool names", AssistantTools.toolNames == [AssistantTools.search, AssistantTools.item, AssistantTools.liveCheck, AssistantTools.present],
              "\(AssistantTools.toolNames)")
        check("tools are strict", tools.allSatisfy { $0["strict"] as? Bool == true && ($0["input_schema"] as? [String: Any]).map(isStrict) == true })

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
        check("on-device list", (ranked.list?.items.count ?? 0) > 0, ranked.reply ?? "")
        if var plain = ranked.list {
            for at in plain.items.indices { plain.items[at].priority = .then }
            check("list: with nothing to check first, the group is not headed \"Then\"", plain.byPriority.map(\.heading) == ["Check these"])
        }
        check("on-device list: keywords", ShoppingAssistant.keywords(in: "Best lighting deals at my store, please") == ["lighting"])
        guard everything.items.count >= 2 else { return }
        let first = everything.items[0], second = everything.items[1]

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

        // The whole exchange. The first request carries the fallback setting and is turned
        // down, so it is sent again without; then the service is busy once; then three turns.
        let thinking: [String: Any] = ["type": "thinking", "thinking": "", "signature": "sig/one+two=="]
        let firstTurn: [[String: Any]] = [thinking, toolUse("toolu_1", AssistantTools.search, [
            "keywords": ["tools", "drill"], "source": "any", "min_signal": "any", "in_stock_only": false, "limit": 10, "offset": 0,
        ])]
        let secondTurn: [[String: Any]] = [
            toolUse("toolu_2", AssistantTools.item, ["id": first.id]),
            toolUse("toolu_3", AssistantTools.liveCheck, ["id": first.id]),
            toolUse("toolu_4", "no_such_tool", [:]),
        ]
        let thirdTurn: [[String: Any]] = [
            ["type": "text", "text": "Here is the list."],
            toolUse("toolu_5", AssistantTools.present, [
                "title": "Two to check", "summary": "A scripted list.",
                "items": [
                    ["id": first.id, "reason": "Strong signals.", "action": "Scan the shelf tag", "priority": "first"],
                    ["id": "HD-not-a-real-id", "reason": "x", "action": "x", "priority": "then"],
                    ["id": second.id.lowercased(), "reason": "Worth a look.", "action": "Ask an employee", "priority": "if_time"],
                    ["id": first.id, "reason": "Twice.", "action": "x", "priority": "then"],
                ],
                "tips": ["Go early.", " "],
            ]),
        ]
        let script = Script([
            failure(400, "invalid_request_error"),
            failure(529, "overloaded_error"),
            message(firstTurn, stop: "tool_use"),
            message(secondTurn, stop: "tool_use"),
            message(thirdTurn, stop: "tool_use"),
        ])
        assistant.transport = script.transport
        assistant.keyOverride = key
        assistant.ask("Tools", model: model, retailer: retailer)
        await settle(assistant)

        let list = assistant.checklist
        check("exchange: a list came back", list != nil, assistant.failure ?? assistant.reply ?? "nothing")
        check("exchange: unknown and repeated ids dropped", list?.items.map(\.id) == [first.id, second.id], "\(list?.items.map(\.id) ?? [])")
        check("exchange: priorities", list?.items.map(\.priority) == [.first, .ifTime])
        check("exchange: group headings", list?.byPriority.map(\.heading) == ["Check first", "If there's time"])
        check("exchange: blank tip dropped", list?.tips == ["Go early."])
        check("exchange: made by Claude", list?.maker == .claude(AssistantModelChoice.opus.name))
        check("exchange: usage added up", list?.usage?.total == 3 * 1350, "\(list?.usage?.total ?? -1)")
        check("exchange: live check marked", list?.items.first?.checkedLive == true)
        check("exchange: five requests", script.requests.count == 5, "\(script.requests.count)")

        let requests = script.requests, bodies = script.bodies
        check("request: goes to Anthropic only", requests.allSatisfy { $0.url == ClaudeClient.messagesURL && $0.httpMethod == "POST" })
        check("request: key and version headers", requests.allSatisfy {
            $0.value(forHTTPHeaderField: "x-api-key") == key && $0.value(forHTTPHeaderField: "anthropic-version") == "2026-10-21"
        })
        check("request: fallback beta only with the setting", requests.first?.value(forHTTPHeaderField: "anthropic-beta") == ClaudeClient.fallbackBeta
              && requests.dropFirst().allSatisfy { $0.value(forHTTPHeaderField: "anthropic-beta") == nil })
        check("request: fallbacks dropped after the 400", bodies.first?["fallbacks"] as? String == "default" && bodies.dropFirst().allSatisfy { $0["fallbacks"] == nil })
        check("request: system and tools never change", bodies.allSatisfy { same($0["system"], bodies[0]["system"]) && same($0["tools"], bodies[0]["tools"]) })
        if bodies.count == 5 {
            let third = bodies[3]["messages"] as? [[String: Any]] ?? []
            let last = bodies[4]["messages"] as? [[String: Any]] ?? []
            check("history: user, assistant, user", third.map { $0["role"] as? String } == ["user", "assistant", "user"])
            check("history: the answer goes back unchanged", same(third.dropFirst().first?["content"], firstTurn))
            check("history: only ever added to", same(Array(last.prefix(3)), third))
            let results = last.last?["content"] as? [[String: Any]] ?? []
            check("results: one message for the turn", results.map { $0["tool_use_id"] as? String } == ["toolu_2", "toolu_3", "toolu_4"])
            check("results: unknown tool is an error", results.last?["is_error"] as? Bool == true && results.first?["is_error"] == nil)
            let opening = (third.first?["content"] as? String) ?? ""
            check("opening: the request and the store", opening.contains("<request>\nTools\n</request>") && opening.contains("Store:"))
        }
        check("steps: the live check is shown", assistant.steps.contains { $0.text.hasPrefix("Checking ") && $0.state == .done })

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

        // The model answers in words: no list, its words shown.
        let wordy = Script([message([["type": "text", "text": "Nothing here matches."]], stop: "end_turn")])
        assistant.transport = wordy.transport
        assistant.clear()
        assistant.ask("Lighting", model: model, retailer: retailer)
        await settle(assistant)
        check("words in place of a list", assistant.reply == "Nothing here matches." && assistant.checklist == nil && assistant.failure == nil)

        // Sample data never sends anything.
        assistant.forcesClaude = false
        let silent = Script([])
        assistant.transport = silent.transport
        assistant.clear()
        assistant.ask("Tools", model: model, retailer: retailer)
        await settle(assistant)
        check("sample data: a list, and nothing sent", model.isDemo && assistant.checklist?.maker == .sample && silent.requests.isEmpty)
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
