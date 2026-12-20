import Foundation
import Observation

/// The assistant: takes a request in the user's words ("lighting", "best things to check
/// here") and comes back with a list of items to check at their store.
///
/// With the user's Anthropic key, a Claude model does the choosing. It is given tools that
/// search what the app already holds on the phone, and it calls them, a few at a time, until
/// it has a list. The app runs each call itself and sends the result back: the conversation
/// goes straight from this phone to Anthropic, and nothing else sees it. Without a key (and
/// in sample mode) the app ranks the items itself by signal strength.
@Observable
final class ShoppingAssistant {
    /// One thing the assistant did on the way to a list, for the progress view.
    struct Step: Identifiable, Hashable {
        enum State: Hashable { case running, done, failed }

        let id = UUID()
        var symbol: String
        var text: String
        var detail: String?
        var state = State.running
    }

    /// The most turns one request may take. A list takes four or five.
    static let maxTurns = 12
    /// Pages the assistant may read at the store for one request.
    static let liveCheckLimit = 4
    static let liveChecksKey = "assistantLiveChecks"

    private(set) var isWorking = false
    private(set) var steps: [Step] = []
    private(set) var checklist: AssistantChecklist?
    /// What the assistant said in place of a list: nothing fitted, or the data is empty.
    private(set) var reply: String?
    private(set) var failure: String?
    /// The failure is a missing key, so the screen can offer to add one.
    private(set) var needsKey = false
    /// The request in hand, or the last one made.
    private(set) var request = ""

    private var task: Task<Void, Never>?
    /// Set once Anthropic has turned down the fallback setting, so it is not sent again.
    private var fallbacksRefused = false

    /// The transport the client uses. The scripted checks put canned answers here.
    @ObservationIgnored var transport: ClaudeClient.Transport = ClaudeClient.network
    /// Stands in for the saved key in the scripted checks, which have none.
    @ObservationIgnored var keyOverride: String?
    #if DEBUG
    /// The scripted checks run the exchange with Claude over sample data, against canned
    /// answers. Everywhere else sample data answers from the phone alone.
    @ObservationIgnored var forcesClaude = false

    func showSampleState(steps: [Step], failure: String?, needsKey: Bool, request: String) {
        self.request = request
        self.steps = steps
        self.failure = failure
        self.needsKey = needsKey
        checklist = nil
        reply = nil
        isWorking = failure == nil
    }
    #endif

    /// Sample data reads nothing from the network, and that goes for the assistant too.
    private func answersFromSample(_ model: AppModel) -> Bool {
        #if DEBUG
        if forcesClaude { return false }
        #endif
        return model.isDemo
    }

    var hasResult: Bool { checklist != nil || reply != nil || failure != nil }

    static var liveChecksAllowed: Bool {
        UserDefaults.standard.object(forKey: liveChecksKey) as? Bool ?? true
    }

    // MARK: Asking

    /// Starts a request. The answer arrives in `checklist`, `reply` or `failure`.
    func ask(_ text: String, model: AppModel, retailer: Retailer) {
        let wording = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isWorking, !wording.isEmpty else { return }
        begin(wording)
        if answersFromSample(model) {
            finish(with: Self.rank(request: wording, catalog: AssistantCatalog(model: model, retailer: retailer), maker: .sample))
            return
        }
        guard let key = keyOverride ?? APIKeyStore.read() else {
            needsKey = true
            fail(ClaudeError.noKey.localizedDescription)
            return
        }
        let catalog = AssistantCatalog(model: model, retailer: retailer)
        guard !catalog.entries.isEmpty else {
            // Nothing to choose from, so nothing is sent and nothing is spent.
            isWorking = false
            reply = Self.emptyDataReply(retailer: retailer, store: catalog.store)
            return
        }
        let send: ClaudeClient.Transport = transport
        let client = ClaudeClient(apiKey: key, transport: send)
        let choice = AssistantModelChoice.current
        task = Task { [weak self] in
            guard let self else { return }
            do {
                try await converse(wording, catalog: catalog, client: client, choice: choice, model: model)
            } catch is CancellationError {
                stopped()
            } catch let error as ClaudeError {
                needsKey = error == .badKey
                fail(error.localizedDescription)
            } catch {
                fail(error.localizedDescription)
            }
            task = nil
        }
    }

    /// The app's own list, by signal strength. Nothing is sent anywhere.
    func rankOnDevice(_ text: String, model: AppModel, retailer: Retailer) {
        guard !isWorking else { return }
        let wording = text.trimmingCharacters(in: .whitespacesAndNewlines)
        begin(wording)
        let catalog = AssistantCatalog(model: model, retailer: retailer)
        finish(with: Self.rank(request: wording, catalog: catalog, maker: model.isDemo ? .sample : .onDevice))
    }

    func stop() {
        task?.cancel()
    }

    /// Clears the answer on show, ready for another request.
    func clear() {
        guard !isWorking else { return }
        steps = []
        checklist = nil
        reply = nil
        failure = nil
        needsKey = false
    }

    private func begin(_ wording: String) {
        request = wording
        steps = []
        checklist = nil
        reply = nil
        failure = nil
        needsKey = false
        isWorking = true
    }

    private func finish(with outcome: (list: AssistantChecklist?, reply: String?)) {
        closeSteps(as: .done)
        checklist = outcome.list
        reply = outcome.reply
        isWorking = false
    }

    private func fail(_ message: String) {
        closeSteps(as: .failed)
        failure = message
        isWorking = false
    }

    private func stopped() {
        closeSteps(as: .failed)
        reply = "Stopped."
        isWorking = false
    }

    // MARK: Progress

    @discardableResult
    private func note(_ symbol: String, _ text: String, detail: String? = nil) -> UUID {
        let step = Step(symbol: symbol, text: text, detail: detail)
        steps.append(step)
        return step.id
    }

    private func close(_ id: UUID, as state: Step.State = .done, detail: String? = nil) {
        guard let at = steps.firstIndex(where: { $0.id == id }) else { return }
        steps[at].state = state
        if let detail { steps[at].detail = detail }
    }

    private func closeSteps(as state: Step.State) {
        for at in steps.indices where steps[at].state == .running { steps[at].state = state }
    }

    // MARK: The conversation

    /// What goes with every request: the model, the fixed system prompt and tools, and how
    /// hard to work. The system prompt ends at a cache point, and the top-level one moves
    /// with the conversation, so each turn pays in full only for what is new.
    static func body(choice: AssistantModelChoice, messages: [[String: Any]], fallbacks: Bool) -> [String: Any] {
        var body: [String: Any] = [
            "model": choice.rawValue,
            "max_tokens": 16_000,
            "system": [[
                "type": "text",
                "text": AssistantTools.systemPrompt,
                "cache_control": ["type": "ephemeral"],
            ] as [String: Any]],
            "tools": AssistantTools.definitions,
            "output_config": ["effort": choice.effort],
            "cache_control": ["type": "ephemeral"],
            "messages": messages,
        ]
        // Lets Anthropic re-run a request its safety checks declined on another model.
        if fallbacks { body["fallbacks"] = "default" }
        return body
    }

    /// The opening message: the request, then what the app holds, so the model does not
    /// spend a turn asking.
    static func opening(_ request: String, catalog: AssistantCatalog, liveChecks: Int, now: Date = .now) -> String {
        var lines = ["<request>", request, "</request>", ""]
        if let store = catalog.store {
            let number = store.number.map { " #\($0)" } ?? ""
            lines.append("Store: \(store.retailer.displayName)\(number), \(store.city), \(store.state)")
        } else {
            lines.append("Store: none chosen (\(catalog.retailer.displayName))")
        }
        lines.append("Today: \(now.formatted(date: .complete, time: .omitted))")
        lines.append("What the app holds for this store:")
        for source in AssistantCatalog.Source.allCases {
            lines.append("- \(source.rawValue): \(catalog.count(of: source)) items")
        }
        let categories = catalog.categories()
        if !categories.named.isEmpty {
            let named = categories.named.prefix(24).map { "\($0.name) (\($0.count))" }.joined(separator: ", ")
            lines.append("Departments named in the data: \(named). \(categories.unnamed) items name none.")
        } else {
            lines.append("No item names a department, so search by title keywords.")
        }
        lines.append("Live checks allowed for this request: \(liveChecks)")
        return lines.joined(separator: "\n")
    }

    private func converse(
        _ request: String, catalog: AssistantCatalog, client: ClaudeClient, choice: AssistantModelChoice, model: AppModel
    ) async throws {
        var session = Session(catalog: catalog, liveChecksLeft: Self.liveChecksAllowed ? Self.liveCheckLimit : 0)
        var messages: [[String: Any]] = [[
            "role": "user",
            "content": Self.opening(request, catalog: catalog, liveChecks: session.liveChecksLeft),
        ]]
        var usage = AssistantUsage()

        for turn in 1...Self.maxTurns {
            let waiting = note("sparkles", turn == 1 ? "Asking \(choice.name)" : "Thinking it over")
            let answer = try await send(messages, client: client, choice: choice)
            close(waiting)
            usage = usage + answer.usage

            // A refusal or a cut-off answer may hold half a tool call. Neither is acted on.
            switch answer.stopReason {
            case "refusal": throw ClaudeError.refused(answer.refusalCategory)
            case "max_tokens": throw ClaudeError.cutShort
            default: break
            }

            let calls = answer.toolUses
            if calls.isEmpty {
                // The model answered in words: nothing fitted, or the data is empty.
                let text = answer.text
                finish(with: (nil, text.isEmpty ? "The assistant finished without a list. Try asking another way." : text))
                return
            }
            // The answer goes back exactly as it came, tool calls and reasoning included.
            messages.append(["role": "assistant", "content": answer.content])

            var results: [[String: Any]] = []
            var finished: AssistantChecklist?
            for call in calls {
                try Task.checkCancellation()
                let outcome = await run(call, session: &session, model: model)
                var result: [String: Any] = ["type": "tool_result", "tool_use_id": call.id, "content": outcome.text]
                if outcome.isError { result["is_error"] = true }
                results.append(result)
                if let list = outcome.checklist { finished = list }
            }
            if var finished {
                // A list with nothing on it is the model saying nothing fitted.
                if finished.items.isEmpty {
                    finish(with: (nil, finished.summary))
                    return
                }
                finished.request = request
                finished.maker = .claude(choice.name)
                finished.usage = usage
                finish(with: (finished, nil))
                return
            }
            // Every result of the turn goes back together, in one message.
            messages.append(["role": "user", "content": results])
        }
        throw ClaudeError.tooManySteps
    }

    /// Sends one turn. The fallback setting is a beta: if Anthropic turns the request down
    /// with it on, the same request is sent once more without it, and it stays off.
    private func send(_ messages: [[String: Any]], client: ClaudeClient, choice: AssistantModelChoice) async throws -> ClaudeReply {
        let fallbacks = choice.supportsFallbacks && !fallbacksRefused
        do {
            return try await client.send(
                Self.body(choice: choice, messages: messages, fallbacks: fallbacks),
                betas: fallbacks ? [ClaudeClient.fallbackBeta] : []
            )
        } catch ClaudeError.invalidRequest where fallbacks {
            let answer = try await client.send(Self.body(choice: choice, messages: messages, fallbacks: false))
            fallbacksRefused = true
            return answer
        }
    }

    // MARK: Running the model's tool calls

    /// What one request has used up and learned so far.
    struct Session {
        var catalog: AssistantCatalog
        var liveChecksLeft: Int
        var liveChecksMade = 0
        var checkedLive: Set<String> = []
    }

    struct ToolOutcome {
        var text: String
        var isError = false
        var checklist: AssistantChecklist?

        static func error(_ message: String) -> ToolOutcome {
            ToolOutcome(text: AssistantTools.text(["error": message]), isError: true)
        }
    }

    /// Runs one call on the phone and returns what to tell the model. A call the app cannot
    /// make sense of is answered with an error the model can read and correct.
    func run(_ call: ClaudeReply.ToolUse, session: inout Session, model: AppModel) async -> ToolOutcome {
        guard let input = call.input else {
            return .error("The arguments were not a JSON object. Call the tool again with valid arguments.")
        }
        switch call.name {
        case AssistantTools.search:
            return search(input, session: session)
        case AssistantTools.item:
            guard let entry = (input["id"] as? String).flatMap({ session.catalog.entry($0) }) else {
                return .error("No item has that id. Ids come from search_items results.")
            }
            let step = note("doc.text.magnifyingglass", "Reading up on \(entry.title)")
            defer { close(step) }
            return ToolOutcome(text: AssistantTools.text(session.catalog.detail(entry)))
        case AssistantTools.liveCheck:
            return await liveCheck(input, session: &session, model: model)
        case AssistantTools.present:
            return present(input, session: session)
        default:
            return .error("There is no tool named \(call.name).")
        }
    }

    private func search(_ input: [String: Any], session: Session) -> ToolOutcome {
        let keywords = AssistantTools.strings(input["keywords"])
        let query = AssistantCatalog.Query(
            keywords: keywords,
            source: AssistantTools.source(input["source"]),
            minimum: AssistantTools.tier(input["min_signal"]),
            inStockOnly: input["in_stock_only"] as? Bool ?? false,
            limit: AssistantTools.int(input["limit"], default: 20, in: 1...40),
            offset: AssistantTools.int(input["offset"], default: 0, in: 0...5000)
        )
        let shown = keywords.isEmpty ? "the strongest items" : keywords.prefix(5).joined(separator: ", ")
        let step = note("magnifyingglass", "Looking for \(shown)")
        let found = session.catalog.search(query)
        close(step, detail: found.total == 0 ? "Nothing matched" : "\(found.total) item\(found.total == 1 ? "" : "s")")
        return ToolOutcome(text: AssistantTools.text([
            "total": found.total,
            "returned": found.items.count,
            "items": found.items.map { session.catalog.row($0) },
        ] as [String: Any]))
    }

    private func liveCheck(_ input: [String: Any], session: inout Session, model: AppModel) async -> ToolOutcome {
        guard let entry = (input["id"] as? String).flatMap({ session.catalog.entry($0) }) else {
            return .error("No item has that id. Ids come from search_items results.")
        }
        guard session.liveChecksLeft > 0 else {
            return .error("No live checks are left for this request. Work from what the app already holds.")
        }
        let step = note("antenna.radiowaves.left.and.right", "Checking \(entry.title) at the store")
        // One page at a time, with the same pause the app keeps between its own checks.
        if session.liveChecksMade > 0 {
            try? await Pace.wait(Pace.betweenAutomaticLookups)
            if Task.isCancelled {
                close(step, as: .failed, detail: "Stopped")
                return .error("The user stopped the request.")
            }
        }
        session.liveChecksLeft -= 1
        session.liveChecksMade += 1
        switch await model.assistantCheck(entry.detailItem) {
        case .read(let snapshot):
            session.catalog.update(entry.id, snapshot: snapshot)
            session.checkedLive.insert(entry.id)
            close(step, detail: AppModel.checkSummary(snapshot))
            var result = session.catalog.entry(entry.id).map { session.catalog.row($0) } ?? [:]
            result["live_checks_left"] = session.liveChecksLeft
            return ToolOutcome(text: AssistantTools.text(result))
        case .blocked:
            // The site wants a person. Nothing more is asked of it for this request.
            session.liveChecksLeft = 0
            close(step, as: .failed, detail: "The site asked for a human check")
            return .error("The store's site is asking for a human check, so no more pages can be read for this request. Work from what the app already holds.")
        case .notFound:
            close(step, as: .failed, detail: "No page found")
            return .error("The store's site showed no page for this item. It may be delisted. Live checks left: \(session.liveChecksLeft).")
        case .unavailable(let why):
            close(step, as: .failed, detail: why)
            return .error("\(why) Live checks left: \(session.liveChecksLeft).")
        }
    }

    private func present(_ input: [String: Any], session: Session) -> ToolOutcome {
        let rows = input["items"] as? [[String: Any]] ?? []
        var items: [AssistantChecklist.Item] = []
        var unknown: [String] = []
        var seen: Set<String> = []
        for row in rows {
            guard let id = row["id"] as? String else { continue }
            guard let entry = session.catalog.entry(id) else {
                unknown.append(id)
                continue
            }
            guard seen.insert(entry.id).inserted else { continue }
            items.append(Self.item(
                entry, catalog: session.catalog,
                reason: Self.sentence(row["reason"]), action: Self.sentence(row["action"]),
                priority: (row["priority"] as? String).flatMap(AssistantChecklist.Priority.init(rawValue:)) ?? .then,
                checkedLive: session.checkedLive.contains(entry.id)
            ))
        }
        // Ids the app does not hold cannot be shown. With nothing left, the model is told.
        if items.isEmpty, !unknown.isEmpty {
            return .error("None of those ids are items the app holds: \(unknown.prefix(5).joined(separator: ", ")). Use ids exactly as search_items returned them.")
        }
        let summary = Self.sentence(input["summary"])
        guard !items.isEmpty else {
            // An empty list is the model saying nothing fitted.
            return ToolOutcome(text: "{}", checklist: nil).with(reply: summary)
        }
        let step = note("checklist", "Putting the list together")
        close(step, detail: "\(items.count) item\(items.count == 1 ? "" : "s")")
        let title = Self.sentence(input["title"])
        let list = AssistantChecklist(
            title: title.isEmpty ? "Items to check" : title,
            summary: summary,
            request: request,
            retailer: session.catalog.retailer,
            store: session.catalog.store,
            items: items,
            tips: AssistantTools.strings(input["tips"]).map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }.prefix(3).map { $0 },
            maker: .onDevice
        )
        return ToolOutcome(text: AssistantTools.text(["shown": items.count]), checklist: list)
    }

    private static func sentence(_ value: Any?) -> String {
        (value as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func item(
        _ entry: AssistantCatalog.Entry, catalog: AssistantCatalog, reason: String, action: String,
        priority: AssistantChecklist.Priority, checkedLive: Bool = false
    ) -> AssistantChecklist.Item {
        AssistantChecklist.Item(
            entry: entry,
            place: catalog.place(of: entry),
            sku: entry.snapshot?.sku?.nilIfBlank ?? entry.lead?.sku.nilIfBlank,
            reason: reason, action: action, priority: priority, checkedLive: checkedLive
        )
    }

    // MARK: The app's own list

    /// Words in a request that say nothing about which items are meant.
    private static let fillerWords: Set<String> = [
        "a", "an", "and", "any", "anything", "are", "at", "best", "can", "check", "clearance", "deal", "deals", "find",
        "for", "from", "give", "good", "have", "here", "i", "in", "is", "item", "items", "list", "look", "me", "my",
        "of", "on", "or", "penny", "pennies", "please", "should", "show", "some", "store", "stuff", "that", "the",
        "there", "thing", "things", "this", "to", "today", "top", "want", "what", "which", "with", "worth",
    ]

    static func keywords(in request: String) -> [String] {
        request.lowercased()
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count > 1 && !fillerWords.contains($0) }
    }

    /// The strongest items for a request, chosen by the app: those matching the request's
    /// words when it has any, ranked by signal strength. Items with no signals are left out.
    static func rank(request: String, catalog: AssistantCatalog, maker: AssistantChecklist.Maker, limit: Int = 10) -> (list: AssistantChecklist?, reply: String?) {
        guard !catalog.entries.isEmpty else {
            return (nil, emptyDataReply(retailer: catalog.retailer, store: catalog.store))
        }
        let words = keywords(in: request)
        var found = catalog.search(AssistantCatalog.Query(keywords: words, minimum: .weak, limit: limit)).items
        var widened = false
        if found.isEmpty, !words.isEmpty {
            // Nothing with a signal matched the words: say so, and show the store's best.
            found = catalog.search(AssistantCatalog.Query(minimum: .weak, limit: limit)).items
            widened = true
        }
        guard !found.isEmpty else {
            return (nil, "Nothing the app holds for this store has a signal yet. Refresh the lists in the Deals tab, or track an item and scan its shelf tag.")
        }
        let items = found.map { entry in
            let place = catalog.place(of: entry)
            let action: String = if entry.inStock == false {
                "The store's page shows none on hand. Look anyway"
            } else if let spot = place.spot {
                "Go to \(spot.text) and check the tag"
            } else if let estimate = place.estimate {
                "Look around aisle \(estimate.aisle), or ask an employee"
            } else {
                "Ask an employee where it is"
            }
            // By the item's own strength, so an item is in the same group whatever was asked.
            let priority: AssistantChecklist.Priority = entry.strength.tier >= .strong ? .first : (entry.strength.tier >= .fair ? .then : .ifTime)
            // The row's own signal meter says why. There is no sentence to add to it.
            return item(entry, catalog: catalog, reason: "", action: action, priority: priority)
        }
        let place = catalog.store.map { $0.title } ?? catalog.retailer.displayName
        let subject = words.isEmpty || widened ? "Top items to check" : request
        let matching = words.isEmpty ? "" : " matching “\(request)”"
        let summary: String = if widened {
            "Nothing matching “\(request)” has a signal at this store, so \(items.count == 1 ? "this is its one item with a signal" : "these are its strongest items overall")."
        } else if items.count == 1 {
            "The one item with a signal\(matching) at \(place)."
        } else {
            "The \(items.count) items with the strongest signals\(matching) at \(place)."
        }
        return (AssistantChecklist(
            title: subject.prefix(1).uppercased() + subject.dropFirst(),
            summary: summary, request: request, retailer: catalog.retailer, store: catalog.store,
            items: items, tips: [], maker: maker
        ), nil)
    }

    static func emptyDataReply(retailer: Retailer, store: Store?) -> String {
        guard store != nil else {
            return "No \(retailer.shortName) store is chosen yet. Pick one in the Stores tab, then refresh Deals."
        }
        return "The app holds no items for this store yet. Open the Deals tab and tap Refresh, then ask again."
    }
}

private extension ShoppingAssistant.ToolOutcome {
    /// An empty list with a summary is the model saying nothing fitted: its words become
    /// the reply, carried as a list with no items.
    func with(reply: String) -> ShoppingAssistant.ToolOutcome {
        var outcome = self
        outcome.checklist = AssistantChecklist(
            title: "", summary: reply.isEmpty ? "Nothing in the app's data fits that request." : reply,
            request: "", retailer: .homeDepot, store: nil, items: [], tips: [], maker: .onDevice
        )
        return outcome
    }
}
