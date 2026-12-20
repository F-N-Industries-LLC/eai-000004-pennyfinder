import Foundation
import Observation

/// The assistant: takes a request in the user's words ("lighting", "best things to check
/// here") and comes back with a list of items to check at their store.
///
/// With the user's Anthropic key, a Claude model does the choosing. It is given tools that
/// search what the app already holds on the phone and tools that look at the store's own
/// site, and it calls them, a few at a time, until it has a list. The app runs each call
/// itself and sends the result back: the conversation goes straight from this phone to
/// Anthropic, and nothing else sees it. The model answers in JSON, which the app lays out
/// itself. Without a key (and in sample mode) the app ranks the items itself by signal
/// strength.
///
/// Whoever made the list, the app then finds where each item on it is (`locateItems`), so
/// every row says where to walk to.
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

    /// An answer that is not a list: nothing fitted, or there is nothing to choose from.
    /// The app lays its parts out, as it does a list's.
    struct Message: Equatable {
        var title = ""
        var text: String
        /// What would help, each a short line.
        var suggestions: [String] = []
    }

    /// The most turns one request may take. A list takes five or six.
    static let maxTurns = 12
    /// Pages of the store's site the model may load for one request, searches and item
    /// pages together.
    static let pageLimit = 6
    /// Pages the app may load after a list is made, finding where its items are, and how
    /// many items it looks for.
    static let placePageLimit = 14
    static let placeItemLimit = 10
    static let liveChecksKey = "assistantLiveChecks"

    private(set) var isWorking = false
    private(set) var steps: [Step] = []
    private(set) var checklist: AssistantChecklist?
    /// What the assistant said in place of a list.
    private(set) var message: Message?
    private(set) var failure: String?
    /// The failure is a missing key, so the screen can offer to add one.
    private(set) var needsKey = false
    /// The request in hand, or the last one made.
    private(set) var request = ""
    /// The list items whose shelf is being looked up, after the list is on show.
    private(set) var locating: Set<String> = []
    /// Why looking for shelves stopped early, when it did.
    private(set) var locatingNote: String?

    /// The words of an answer that is not a list.
    var reply: String? { message?.text }

    private var task: Task<Void, Never>?
    private var placeTask: Task<Void, Never>?
    /// Set once Anthropic has turned down the fallback setting, so it is not sent again.
    private var fallbacksRefused = false
    /// Set once Anthropic has turned down the answer's schema, so it is not sent again. The
    /// instructions ask for the same JSON either way.
    private var formatRefused = false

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
        message = nil
        isWorking = failure == nil
    }

    /// Forgets what Anthropic has turned down, so a scripted check starts as a new install does.
    func forgetRefusals() {
        fallbacksRefused = false
        formatRefused = false
    }
    #endif

    /// Sample data reads nothing from the network, and that goes for the assistant too.
    private func answersFromSample(_ model: AppModel) -> Bool {
        #if DEBUG
        if forcesClaude { return false }
        #endif
        return model.isDemo
    }

    var hasResult: Bool { checklist != nil || message != nil || failure != nil }

    static var liveChecksAllowed: Bool {
        UserDefaults.standard.object(forKey: liveChecksKey) as? Bool ?? true
    }

    // MARK: Asking

    /// Whether the store's site may be read for a request, and if not, why, in words the
    /// model can be told.
    static func siteProblem(model: AppModel, retailer: Retailer) -> String? {
        guard let store = model.selected[retailer], store.number != nil else { return "no store is chosen" }
        if !liveChecksAllowed { return "the user has turned off reading the store's site for the assistant" }
        if !model.isDemo, model.gate.isBlocked(Site(retailer)) { return "the site is waiting for a human check, which only the user can clear" }
        return nil
    }

    /// Starts a request. The answer arrives in `checklist`, `message` or `failure`.
    func ask(_ text: String, model: AppModel, retailer: Retailer) {
        let wording = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !isWorking, !wording.isEmpty else { return }
        begin(wording)
        if answersFromSample(model) {
            let catalog = AssistantCatalog(model: model, retailer: retailer)
            finish(with: Self.rank(request: wording, catalog: catalog, maker: .sample))
            locateItems(model: model, catalog: catalog)
            return
        }
        guard let key = keyOverride ?? APIKeyStore.read() else {
            needsKey = true
            fail(ClaudeError.noKey.localizedDescription)
            return
        }
        let catalog = AssistantCatalog(model: model, retailer: retailer)
        // With no store there is nowhere to look, and with nothing held and the store's site
        // not to be read there is nothing to choose from. Nothing is sent, nothing spent.
        guard catalog.store != nil, !(catalog.entries.isEmpty && Self.siteProblem(model: model, retailer: retailer) != nil) else {
            isWorking = false
            message = Self.emptyDataReply(retailer: retailer, store: catalog.store)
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

    /// The app's own list, by signal strength. Nothing is sent to Anthropic.
    func rankOnDevice(_ text: String, model: AppModel, retailer: Retailer) {
        guard !isWorking else { return }
        let wording = text.trimmingCharacters(in: .whitespacesAndNewlines)
        begin(wording)
        let catalog = AssistantCatalog(model: model, retailer: retailer)
        finish(with: Self.rank(request: wording, catalog: catalog, maker: model.isDemo ? .sample : .onDevice))
        locateItems(model: model, catalog: catalog)
    }

    /// Stops the request under way, or the look-up of shelves that follows a list.
    func stop() {
        task?.cancel()
        placeTask?.cancel()
    }

    /// Clears the answer on show, ready for another request.
    func clear() {
        guard !isWorking else { return }
        placeTask?.cancel()
        steps = []
        checklist = nil
        message = nil
        failure = nil
        needsKey = false
        locating = []
        locatingNote = nil
    }

    private func begin(_ wording: String) {
        placeTask?.cancel()
        request = wording
        steps = []
        checklist = nil
        message = nil
        failure = nil
        needsKey = false
        locating = []
        locatingNote = nil
        isWorking = true
    }

    private func finish(with outcome: (list: AssistantChecklist?, reply: Message?)) {
        closeSteps(as: .done)
        checklist = outcome.list
        message = outcome.reply
        isWorking = false
    }

    private func fail(_ message: String) {
        closeSteps(as: .failed)
        failure = message
        isWorking = false
    }

    private func stopped() {
        closeSteps(as: .failed)
        message = Message(text: "Stopped.")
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

    /// What goes with every request: the model, the fixed system prompt and tools, how hard
    /// to work, and the shape the final answer must have. The system prompt ends at a cache
    /// point, and the top-level one moves with the conversation, so each turn pays in full
    /// only for what is new.
    static func body(choice: AssistantModelChoice, messages: [[String: Any]], fallbacks: Bool, format: Bool = true) -> [String: Any] {
        var config: [String: Any] = ["effort": choice.effort]
        // Holds the answer to JSON the app can draw. Tool calls are not affected by it.
        if format { config["format"] = ["type": "json_schema", "schema": AssistantTools.answerSchema] as [String: Any] }
        var body: [String: Any] = [
            "model": choice.rawValue,
            "max_tokens": 16_000,
            "system": [[
                "type": "text",
                "text": AssistantTools.systemPrompt,
                "cache_control": ["type": "ephemeral"],
            ] as [String: Any]],
            "tools": AssistantTools.definitions,
            "output_config": config,
            "cache_control": ["type": "ephemeral"],
            "messages": messages,
        ]
        // Lets Anthropic re-run a request its safety checks declined on another model.
        if fallbacks { body["fallbacks"] = "default" }
        return body
    }

    /// The opening message: the request, then what the app holds and what may be read, so
    /// the model does not spend a turn asking.
    static func opening(_ request: String, catalog: AssistantCatalog, pages: Int, siteProblem: String? = nil, now: Date = .now) -> String {
        var lines = ["<request>", request, "</request>", ""]
        if let store = catalog.store {
            let number = store.number.map { " #\($0)" } ?? ""
            lines.append("Store: \(store.retailer.displayName)\(number), \(store.city), \(store.state)")
        } else {
            lines.append("Store: none chosen (\(catalog.retailer.displayName))")
        }
        lines.append("Today: \(now.formatted(date: .complete, time: .omitted))")
        lines.append("What the app holds for this store:")
        for source in AssistantCatalog.Source.allCases where source != .storeSite {
            lines.append("- \(source.rawValue): \(catalog.count(of: source)) items")
        }
        let categories = catalog.categories()
        if !categories.named.isEmpty {
            let named = categories.named.prefix(24).map { "\($0.name) (\($0.count))" }.joined(separator: ", ")
            lines.append("Departments named in the data: \(named). \(categories.unnamed) items name none.")
        } else {
            lines.append("No item names a department, so search by title keywords.")
        }
        if let map = catalog.storeMap, !map.names.isEmpty {
            lines.append("Names on the store's own map of its aisles, for shelf_label: \(map.names.joined(separator: "; "))")
        } else {
            lines.append("The app has no map of this store's aisles yet, so leave shelf_label empty.")
        }
        if let siteProblem {
            lines.append("The store's site cannot be read for this request: \(siteProblem). Work from what the app holds, and say in the summary that the site was not searched.")
        } else {
            lines.append("The store's site can be searched. Pages you may load from it for this request, searches and live checks together: \(pages)")
        }
        return lines.joined(separator: "\n")
    }

    private func converse(
        _ request: String, catalog: AssistantCatalog, client: ClaudeClient, choice: AssistantModelChoice, model: AppModel
    ) async throws {
        let siteProblem = Self.siteProblem(model: model, retailer: catalog.retailer)
        var session = Session(catalog: catalog, pagesLeft: siteProblem == nil ? Self.pageLimit : 0)
        var messages: [[String: Any]] = [[
            "role": "user",
            "content": Self.opening(request, catalog: catalog, pages: session.pagesLeft, siteProblem: siteProblem),
        ]]
        var usage = AssistantUsage()
        var corrected = false

        for turn in 1...Self.maxTurns {
            let waiting = note("sparkles", turn == 1 ? "Asking \(choice.name)" : "Thinking it over")
            let answer = try await send(messages, client: client, choice: choice)
            close(waiting)
            usage = usage + answer.usage

            // A refusal or a cut-off answer may hold half a tool call or half an answer.
            // Neither is acted on.
            switch answer.stopReason {
            case "refusal": throw ClaudeError.refused(answer.refusalCategory)
            case "max_tokens": throw ClaudeError.cutShort
            default: break
            }

            let calls = answer.toolUses
            if calls.isEmpty {
                // The model has finished: its text is the answer.
                switch read(answer.text, session: session) {
                case .list(var list):
                    list.request = request
                    list.maker = .claude(choice.name)
                    list.usage = usage
                    let step = note("checklist", "Putting the list together")
                    close(step, detail: "\(list.items.count) item\(list.items.count == 1 ? "" : "s")")
                    finish(with: (list, nil))
                    locateItems(model: model, catalog: session.catalog)
                case .message(let reply):
                    finish(with: (nil, reply))
                case .unknownItems(let ids):
                    // Ids the app does not hold cannot be shown. The model is told, once.
                    guard !corrected, turn < Self.maxTurns else {
                        finish(with: (nil, Message(text: "The assistant's list named items the app could not match. Try asking another way.")))
                        return
                    }
                    corrected = true
                    messages.append(["role": "assistant", "content": answer.content])
                    messages.append(["role": "user", "content": "None of those ids are items a tool returned: \(ids.prefix(5).joined(separator: ", ")). Give the answer again, with ids exactly as the tools returned them."])
                    continue
                }
                return
            }
            // The answer goes back exactly as it came, tool calls and reasoning included.
            messages.append(["role": "assistant", "content": answer.content])

            var results: [[String: Any]] = []
            for call in calls {
                try Task.checkCancellation()
                let outcome = await run(call, session: &session, model: model)
                var result: [String: Any] = ["type": "tool_result", "tool_use_id": call.id, "content": outcome.text]
                if outcome.isError { result["is_error"] = true }
                results.append(result)
            }
            try Task.checkCancellation()
            // The turn before the last is told so, after its results, so the last is an answer.
            if turn == Self.maxTurns - 1 {
                results.append(["type": "text", "text": "That was the last round of tool calls. Give your answer now, from what you have."])
            }
            // Every result of the turn goes back together, in one message.
            messages.append(["role": "user", "content": results])
        }
        throw ClaudeError.tooManySteps
    }

    /// Sends one turn. Two things in the request are newer than the rest: the fallback
    /// setting, which is a beta, and the answer's schema. If Anthropic turns the request
    /// down, it is sent again without the fallback, and if it is turned down again, without
    /// the schema too. Whatever had to be left out stays out. The answer is asked for as the
    /// same JSON either way.
    private func send(_ messages: [[String: Any]], client: ClaudeClient, choice: AssistantModelChoice) async throws -> ClaudeReply {
        let wantsFallbacks = choice.supportsFallbacks && !fallbacksRefused
        let wantsFormat = !formatRefused
        var attempts: [(fallbacks: Bool, format: Bool)] = [(wantsFallbacks, wantsFormat)]
        if wantsFallbacks { attempts.append((false, wantsFormat)) }
        if wantsFormat { attempts.append((false, false)) }
        for (at, attempt) in attempts.enumerated() {
            do {
                let answer = try await client.send(
                    Self.body(choice: choice, messages: messages, fallbacks: attempt.fallbacks, format: attempt.format),
                    betas: attempt.fallbacks ? [ClaudeClient.fallbackBeta] : []
                )
                if wantsFallbacks, !attempt.fallbacks { fallbacksRefused = true }
                if wantsFormat, !attempt.format { formatRefused = true }
                return answer
            } catch ClaudeError.invalidRequest where at + 1 < attempts.count {
                continue
            }
        }
        throw ClaudeError.invalidRequest(nil)
    }

    // MARK: Reading the model's answer

    enum Answer {
        case list(AssistantChecklist)
        case message(Message)
        /// The answer listed items, and none of their ids is one the app holds.
        case unknownItems([String])
    }

    /// Turns the model's final text into a list or a message. The text is JSON; if it is
    /// not, its words are shown as plain paragraphs, cleaned of formatting marks.
    func read(_ text: String, session: Session) -> Answer {
        guard let answer = AssistantAnswer.parse(text) else {
            let words = AssistantText.paragraphs(text)
            return .message(Message(text: words.isEmpty ? "The assistant finished without a list. Try asking another way." : words))
        }
        var items: [AssistantChecklist.Item] = []
        var unknown: [String] = []
        var seen: Set<String> = []
        for pick in answer.picks {
            guard let entry = session.catalog.entry(pick.id) else {
                unknown.append(pick.id)
                continue
            }
            guard seen.insert(entry.id).inserted else { continue }
            session.catalog.setDepartment(pick.department, for: entry.id)
            session.catalog.setKind(pick.kind, shelfLabel: pick.shelfLabel, for: entry.id)
            var item = Self.item(
                entry, catalog: session.catalog, reason: pick.reason, action: pick.action,
                priority: pick.priority, checkedLive: session.checkedLive.contains(entry.id)
            )
            item.department = pick.department
            item.kind = pick.kind.nilIfBlank
            item.shelfLabel = pick.shelfLabel.nilIfBlank
            items.append(item)
        }
        if items.isEmpty, !unknown.isEmpty { return .unknownItems(unknown) }
        guard !items.isEmpty else {
            // An empty list is the model saying nothing fitted.
            return .message(Message(
                title: answer.title,
                text: answer.summary.isEmpty ? "Nothing the app found fits that request." : answer.summary,
                suggestions: answer.tips
            ))
        }
        return .list(AssistantChecklist(
            title: answer.title.isEmpty ? "Items to check" : answer.title,
            summary: answer.summary,
            request: request,
            retailer: session.catalog.retailer,
            store: session.catalog.store,
            items: items,
            tips: answer.tips,
            maker: .onDevice
        ))
    }

    // MARK: Running the model's tool calls

    /// What one request has used up and learned so far.
    struct Session {
        var catalog: AssistantCatalog
        /// Pages of the store's site the model may still load.
        var pagesLeft: Int
        var pagesLoaded = 0
        var checkedLive: Set<String> = []
    }

    struct ToolOutcome {
        var text: String
        var isError = false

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
        case AssistantTools.siteSearch:
            return await siteSearch(input, session: &session, model: model)
        case AssistantTools.item:
            guard let entry = (input["id"] as? String).flatMap({ session.catalog.entry($0) }) else {
                return .error("No item has that id. Ids come from search results.")
            }
            let step = note("doc.text.magnifyingglass", "Reading up on \(entry.title)")
            defer { close(step) }
            return ToolOutcome(text: AssistantTools.text(session.catalog.detail(entry)))
        case AssistantTools.liveCheck:
            return await liveCheck(input, session: &session, model: model)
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
        let step = note("magnifyingglass", "Looking through the app's lists for \(shown)")
        let found = session.catalog.search(query)
        close(step, detail: found.total == 0 ? "Nothing matched" : "\(found.total) item\(found.total == 1 ? "" : "s")")
        return ToolOutcome(text: AssistantTools.text([
            "total": found.total,
            "returned": found.items.count,
            "items": found.items.map { session.catalog.row($0) },
        ] as [String: Any]))
    }

    /// The most results of one site search handed to the model. A results page has 24 cards.
    private static let siteResultLimit = 24

    /// Searches the store's own site, as a shopper would, and takes what it shows into the
    /// items the model can list.
    private func siteSearch(_ input: [String: Any], session: inout Session, model: AppModel) async -> ToolOutcome {
        let query = AssistantText.plain(input["query"] as? String)
        guard !query.isEmpty else { return .error("Give the words to search for in query.") }
        guard session.pagesLeft > 0 else {
            return .error("No pages are left for this request. Work from what you have found.")
        }
        let scope: RetailerClient.SearchScope = input["scope"] as? String == "all" ? .everything : .clearance
        let shop = session.catalog.retailer.shortName
        let step = note("globe", scope == .clearance ? "Searching \(shop)'s clearance for “\(query)”" : "Searching \(shop)'s site for “\(query)”")
        session.pagesLeft -= 1
        session.pagesLoaded += 1
        switch await model.assistantSiteSearch(query, scope: scope, retailer: session.catalog.retailer) {
        case .found(let results):
            let added = session.catalog.add(site: results.items)
            let count = added.entries.count
            close(step, detail: "\(count) result\(count == 1 ? "" : "s"), \(added.new) not on the app's lists")
            var result: [String: Any] = [
                "returned": min(count, Self.siteResultLimit),
                "new_to_the_app": added.new,
                // Lowe's has no search inside its clearance listing: the model is told what it got.
                "scope": results.scope == .clearance ? "clearance" : "all",
                "items": added.entries.prefix(Self.siteResultLimit).map { session.catalog.row($0) },
                "pages_left": session.pagesLeft,
            ]
            if let total = results.total { result["total_on_site"] = total }
            if !results.complete { result["note"] = "The page had not finished loading, so some results or their stock may be missing." }
            return ToolOutcome(text: AssistantTools.text(result))
        case .nothing:
            close(step, detail: "Nothing found")
            return ToolOutcome(text: AssistantTools.text([
                "returned": 0, "items": [Any](), "pages_left": session.pagesLeft,
                "note": "The site showed no results for those words in that scope. Other words, or the other scope, may find some.",
            ] as [String: Any]))
        case .blocked:
            // The site wants a person. Nothing more is asked of it for this request.
            session.pagesLeft = 0
            close(step, as: .failed, detail: "The site asked for a human check")
            return .error("The store's site is asking for a human check, so no more of its pages can be read for this request. Work from what you have found.")
        case .unavailable(let why):
            close(step, as: .failed, detail: why)
            return .error("\(why) Pages left: \(session.pagesLeft).")
        }
    }

    private func liveCheck(_ input: [String: Any], session: inout Session, model: AppModel) async -> ToolOutcome {
        guard let entry = (input["id"] as? String).flatMap({ session.catalog.entry($0) }) else {
            return .error("No item has that id. Ids come from search results.")
        }
        guard session.pagesLeft > 0 else {
            return .error("No pages are left for this request. Work from what you have found.")
        }
        let step = note("antenna.radiowaves.left.and.right", "Checking \(entry.title) at the store")
        // One page at a time, with the same pause the app keeps between its own checks.
        try? await model.assistantPause(Pace.betweenAutomaticLookups)
        if Task.isCancelled {
            close(step, as: .failed, detail: "Stopped")
            return .error("The user stopped the request.")
        }
        session.pagesLeft -= 1
        session.pagesLoaded += 1
        let outcome = await model.assistantCheck(entry.detailItem)
        model.lastAssistantPage = .now
        switch outcome {
        case .read(let snapshot):
            session.catalog.update(entry.id, snapshot: snapshot)
            session.checkedLive.insert(entry.id)
            close(step, detail: AppModel.checkSummary(snapshot))
            var result = session.catalog.entry(entry.id).map { session.catalog.row($0) } ?? [:]
            result["pages_left"] = session.pagesLeft
            return ToolOutcome(text: AssistantTools.text(result))
        case .blocked:
            // The site wants a person. Nothing more is asked of it for this request.
            session.pagesLeft = 0
            close(step, as: .failed, detail: "The site asked for a human check")
            return .error("The store's site is asking for a human check, so no more of its pages can be read for this request. Work from what you have found.")
        case .notFound:
            close(step, as: .failed, detail: "No page found")
            return .error("The store's site showed no page for this item. It may be delisted. Pages left: \(session.pagesLeft).")
        case .unavailable(let why):
            close(step, as: .failed, detail: why)
            return .error("\(why) Pages left: \(session.pagesLeft).")
        }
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

    // MARK: Where each item is

    /// Finds where the list's items are, once the list is on show. Every row already says
    /// where to look from what the app holds; this replaces an estimate with the item's own
    /// aisle and bay where a page gives one, and a department with the aisle of a similar
    /// item where none does (`AppModel.lookUpPlace`). Rows update as each answer comes.
    ///
    /// Sample data reads nothing, and neither does a user who has turned the assistant's
    /// reading of the store's site off: their rows keep what the app holds.
    private func locateItems(model: AppModel, catalog: AssistantCatalog) {
        guard let list = checklist, !model.isDemo, Self.liveChecksAllowed else { return }
        let pending = list.items.filter { $0.place.isWorthLookingUp }.prefix(Self.placeItemLimit).map(\.id)
        guard !pending.isEmpty else { return }
        locating = Set(pending)
        placeTask = Task { [weak self] in
            var pagesLeft = Self.placePageLimit
            for id in pending {
                guard let self, !Task.isCancelled, self.checklist?.id == list.id else { return }
                guard pagesLeft > 0 else {
                    self.locatingNote = "The rest show the app's best estimate. Open an item to look its shelf up."
                    break
                }
                guard let item = self.checklist?.items.first(where: { $0.id == id }) else { continue }
                // An earlier look-up may have settled this one too.
                let held = catalog.place(of: item.entry)
                if held.isOwn {
                    self.locating.remove(id)
                    continue
                }
                let found = await model.lookUpPlace(
                    snapshot: item.entry.snapshot, lead: item.entry.lead, title: item.entry.title, brand: item.entry.brand,
                    category: item.entry.category, retailer: catalog.retailer, kind: item.kind, department: item.department,
                    shelfLabel: item.shelfLabel, pages: min(3, pagesLeft), readsOwnPage: !item.checkedLive
                )
                guard !Task.isCancelled, self.checklist?.id == list.id else { return }
                pagesLeft -= found.pages
                if let reading = found.reading { catalog.update(id, snapshot: reading) }
                catalog.relearnPlaces()
                self.refreshPlaces(from: catalog, read: found.reading == nil ? nil : id)
                self.locating.remove(id)
                if found.blocked {
                    self.locatingNote = "\(catalog.retailer.shortName)'s site asked for a human check, so the rest show the app's best estimate. Clear it in Stores, under Browser."
                    break
                }
            }
            guard let self, self.checklist?.id == list.id else { return }
            self.locating = []
        }
    }

    /// Takes each row's place again from the catalog, and a row's fresh reading with it.
    private func refreshPlaces(from catalog: AssistantCatalog, read id: String?) {
        guard var list = checklist else { return }
        for at in list.items.indices {
            guard let entry = catalog.entry(list.items[at].id) else { continue }
            list.items[at].entry = entry
            list.items[at].place = catalog.place(of: entry)
            list.items[at].sku = entry.snapshot?.sku?.nilIfBlank ?? entry.lead?.sku.nilIfBlank ?? list.items[at].sku
            if list.items[at].id == id { list.items[at].checkedLive = true }
        }
        checklist = list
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
    static func rank(request: String, catalog: AssistantCatalog, maker: AssistantChecklist.Maker, limit: Int = 10) -> (list: AssistantChecklist?, reply: Message?) {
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
            return (nil, Message(
                title: "Nothing with a signal yet",
                text: "Nothing the app holds for this store has a signal yet.",
                suggestions: ["Refresh the lists in the Deals tab.", "Track an item and scan its shelf tag."]
            ))
        }
        let items = found.map { entry in
            // What to do there. Where "there" is, is the row's own place line, which the app
            // goes on improving after the list is shown.
            let action: String = if entry.inStock == false {
                "The page shows none on hand. Check its shelf and the top stock anyway"
            } else if entry.inStock == true {
                "Find it and scan the shelf tag"
            } else {
                "Look for it and scan the shelf tag"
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

    static func emptyDataReply(retailer: Retailer, store: Store?) -> Message {
        guard store != nil else {
            return Message(
                title: "No store chosen",
                text: "No \(retailer.shortName) store is chosen yet.",
                suggestions: ["Pick a store in the Stores tab.", "Then refresh the lists in the Deals tab."]
            )
        }
        return Message(
            title: "Nothing to go on yet",
            text: "The app holds no items for this store yet.",
            suggestions: ["Open the Deals tab and tap Refresh, then ask again."]
        )
    }
}
