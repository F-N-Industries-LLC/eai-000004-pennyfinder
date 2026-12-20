import Foundation

/// The Claude models the assistant can run on. The user picks one beside their key.
enum AssistantModelChoice: String, CaseIterable, Identifiable, Sendable {
    case opus = "claude-opus-5-5"
    case sonnet = "claude-sonnet-5-5"
    case haiku = "claude-haiku-5-5"
    case fable = "claude-fable-5-2"

    static let settingKey = "assistantModel"
    static let standard = AssistantModelChoice.opus

    /// The saved choice, or the standard one.
    static var current: AssistantModelChoice {
        UserDefaults.standard.string(forKey: settingKey).flatMap(AssistantModelChoice.init(rawValue:)) ?? standard
    }

    var id: String { rawValue }

    var name: String {
        switch self {
        case .opus: "Claude Opus 5.5"
        case .sonnet: "Claude Sonnet 5.5"
        case .haiku: "Claude Haiku 5.5"
        case .fable: "Claude Fable 5.2"
        }
    }

    /// What the choice costs against the others, in a few words. Prices are Anthropic's and
    /// change, so none is quoted here.
    var note: String {
        switch self {
        case .opus: "Recommended"
        case .sonnet: "Faster, about half the cost"
        case .haiku: "Fastest, lowest cost"
        case .fable: "Most capable, highest cost"
        }
    }

    /// How hard the model works on a request. Building a short list from a handful of
    /// searches is routine work, and someone is waiting in an aisle for it.
    var effort: String { "medium" }

    /// Whether Anthropic can re-run a declined request on another model. Haiku has no such
    /// fallback, and sending the setting to it is an error.
    var supportsFallbacks: Bool { self != .haiku }
}

/// What a request used, in tokens. Anthropic bills the user's account for these.
struct AssistantUsage: Hashable, Sendable {
    var input = 0
    var output = 0
    var cacheRead = 0
    var cacheWrite = 0

    var total: Int { input + output + cacheRead + cacheWrite }

    static func + (lhs: AssistantUsage, rhs: AssistantUsage) -> AssistantUsage {
        AssistantUsage(
            input: lhs.input + rhs.input, output: lhs.output + rhs.output,
            cacheRead: lhs.cacheRead + rhs.cacheRead, cacheWrite: lhs.cacheWrite + rhs.cacheWrite
        )
    }
}

/// One answer from the Messages API.
struct ClaudeReply {
    struct ToolUse {
        var id: String
        var name: String
        /// Nil when the model's arguments were not a JSON object.
        var input: [String: Any]?
    }

    var model: String?
    var stopReason: String
    /// The answer's blocks exactly as they came. They go back to the API unchanged on the
    /// next request: the model's own thinking blocks are only valid in the conversation that
    /// produced them, so nothing here is edited, reordered or dropped.
    var content: [[String: Any]]
    var usage: AssistantUsage
    /// Why the model declined, when it did and Anthropic said why.
    var refusalCategory: String?

    init(data: Data) throws {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let content = object["content"] as? [[String: Any]]
        else { throw ClaudeError.unreadable }
        self.content = content
        model = object["model"] as? String
        stopReason = object["stop_reason"] as? String ?? ""
        let counts = object["usage"] as? [String: Any] ?? [:]
        usage = AssistantUsage(
            input: counts["input_tokens"] as? Int ?? 0,
            output: counts["output_tokens"] as? Int ?? 0,
            cacheRead: counts["cache_read_input_tokens"] as? Int ?? 0,
            cacheWrite: counts["cache_creation_input_tokens"] as? Int ?? 0
        )
        refusalCategory = (object["stop_details"] as? [String: Any])?["category"] as? String
    }

    var toolUses: [ToolUse] {
        content.compactMap { block in
            guard block["type"] as? String == "tool_use",
                  let id = block["id"] as? String, let name = block["name"] as? String
            else { return nil }
            return ToolUse(id: id, name: name, input: block["input"] as? [String: Any])
        }
    }

    /// What the model wrote for the reader, apart from tool calls.
    var text: String {
        content
            .filter { $0["type"] as? String == "text" }
            .compactMap { $0["text"] as? String }
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: "\n\n")
    }
}

/// What went wrong with a request, worded for the person holding the phone.
enum ClaudeError: LocalizedError, Equatable {
    case noKey
    case badKey
    case billing(String?)
    case notAllowed(String?)
    case modelUnavailable
    case tooLarge
    case rateLimited
    case spendLimit
    case overloaded
    case server(Int)
    case invalidRequest(String?)
    case refused(String?)
    case cutShort
    case offline(String)
    case unreadable
    case tooManySteps

    /// Reads Anthropic's error body. The status and the error's type and code decide what it
    /// is; the message is only ever shown, never matched, because its wording can change.
    init(status: Int, data: Data) {
        let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
        let error = object?["error"] as? [String: Any]
        let type = error?["type"] as? String
        let message = (error?["message"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let code = (error?["details"] as? [String: Any])?["error_code"] as? String
        switch (status, type) {
        case (401, _), (_, "authentication_error"?): self = .badKey
        case (402, _), (_, "billing_error"?): self = .billing(message)
        case (403, _), (_, "permission_error"?): self = .notAllowed(message)
        case (404, _), (_, "not_found_error"?): self = .modelUnavailable
        case (413, _), (_, "request_too_large"?): self = .tooLarge
        case (429, _), (_, "rate_limit_error"?):
            self = code == "enforced_spend_limit_reached" ? .spendLimit : .rateLimited
        case (529, _), (_, "overloaded_error"?): self = .overloaded
        case (500..., _): self = .server(status)
        default: self = .invalidRequest(message)
        }
    }

    /// Worth trying again after a pause, without the user doing anything.
    var isRetryable: Bool {
        switch self {
        case .rateLimited, .overloaded, .server: true
        default: false
        }
    }

    var errorDescription: String? {
        switch self {
        case .noKey:
            "Add your Anthropic API key in the Stores tab first."
        case .badKey:
            "Anthropic did not accept the API key. Check it in the Stores tab, or create a new one in the Claude Console."
        case .billing(let detail):
            Self.with("Anthropic reports a billing problem on your account.", detail)
        case .notAllowed(let detail):
            Self.with("Your Anthropic account is not allowed to do this.", detail)
        case .modelUnavailable:
            "That model is not available to your Anthropic account. Pick another model in the Stores tab."
        case .tooLarge:
            "The request was too large to send. Ask about a narrower set of items."
        case .rateLimited:
            "Your Anthropic account is being rate limited. Wait a minute and ask again."
        case .spendLimit:
            "Your Anthropic account has reached its monthly spend limit. Requests work again when the limit resets or is raised."
        case .overloaded:
            "Anthropic's service is busy right now. Try again in a moment, or pick another model."
        case .server(let status):
            "Anthropic's service had a problem (error \(status)). Try again in a moment."
        case .invalidRequest(let detail):
            Self.with("Anthropic did not accept the request.", detail)
        case .refused:
            "The model declined to answer that. Try wording the request another way."
        case .cutShort:
            "The answer was cut short before the list was finished. Ask for fewer items."
        case .offline(let detail):
            "Could not reach Anthropic. \(detail)"
        case .unreadable:
            "Anthropic's answer could not be read. Try again."
        case .tooManySteps:
            "The assistant took too many steps without finishing a list. Try a narrower request."
        }
    }

    private static func with(_ lead: String, _ detail: String?) -> String {
        guard let detail else { return lead }
        return "\(lead) They say: “\(detail)”"
    }
}

/// The app's one way to Anthropic: plain HTTPS to the Messages API with the user's own key.
///
/// There is no Anthropic SDK for Swift, so the requests are built here by hand, to the
/// shapes the API documents.
struct ClaudeClient {
    /// Sends one request and returns the body and the response. The app's own is the network;
    /// the scripted checks pass one that answers from canned replies, so the whole exchange
    /// can be exercised with no key and nothing sent.
    typealias Transport = @Sendable (URLRequest) async throws -> (Data, HTTPURLResponse)

    static let host = "api.anthropic.com"
    static let messagesURL = URL(string: "https://api.anthropic.com/v1/messages")!
    static let modelsURL = URL(string: "https://api.anthropic.com/v1/models")!
    static let apiVersion = "2026-10-21"
    /// Lets Anthropic re-run a request its safety checks declined on another model.
    static let fallbackBeta = "server-side-fallback-2026-07-01"
    static let maxRetries = 2

    var apiKey: String
    var transport: Transport = ClaudeClient.network

    // MARK: Transport

    /// Stops a redirect being followed. A redirect would carry the key's header along to
    /// wherever it pointed, and the API never needs one.
    private final class NoRedirects: NSObject, URLSessionTaskDelegate, Sendable {
        func urlSession(
            _ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
            newRequest request: URLRequest, completionHandler: @escaping @Sendable (URLRequest?) -> Void
        ) {
            completionHandler(nil)
        }
    }

    /// Its own session, apart from the web views: no cookies, no cache, nothing on disk.
    private static let session: URLSession = {
        let configuration = URLSessionConfiguration.ephemeral
        configuration.httpCookieStorage = nil
        configuration.httpShouldSetCookies = false
        configuration.urlCache = nil
        // An answer arrives whole, so nothing comes back until the model has finished.
        configuration.timeoutIntervalForRequest = 240
        configuration.timeoutIntervalForResource = 300
        return URLSession(configuration: configuration, delegate: NoRedirects(), delegateQueue: nil)
    }()

    static let network: Transport = { request in
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw URLError(.badServerResponse) }
        return (data, http)
    }

    func request(_ url: URL, method: String = "POST", body: Data? = nil, betas: [String] = []) -> URLRequest {
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        request.setValue(Self.apiVersion, forHTTPHeaderField: "anthropic-version")
        if body != nil { request.setValue("application/json", forHTTPHeaderField: "content-type") }
        if !betas.isEmpty { request.setValue(betas.joined(separator: ","), forHTTPHeaderField: "anthropic-beta") }
        request.httpBody = body
        return request
    }

    /// The request body as bytes. Keys are written in a fixed order so that two requests with
    /// the same beginning are the same bytes, which is what lets Anthropic's prompt cache
    /// recognise the part already sent.
    static func encode(_ body: [String: Any]) throws -> Data {
        guard JSONSerialization.isValidJSONObject(body) else { throw ClaudeError.unreadable }
        return try JSONSerialization.data(withJSONObject: body, options: [.sortedKeys, .withoutEscapingSlashes])
    }

    // MARK: Messages

    /// Sends one Messages request. A rate limit, an overload or a server error is tried again
    /// after a pause, twice at most; anything else is thrown as it is.
    func send(_ body: [String: Any], betas: [String] = []) async throws -> ClaudeReply {
        let data = try Self.encode(body)
        var tries = 0
        var reconnected = false
        while true {
            try Task.checkCancellation()
            do {
                let (payload, response) = try await transport(request(Self.messagesURL, body: data, betas: betas))
                if response.statusCode == 200 { return try ClaudeReply(data: payload) }
                let failure = ClaudeError(status: response.statusCode, data: payload)
                guard failure.isRetryable, tries < Self.maxRetries else { throw failure }
                tries += 1
                try await Task.sleep(for: .seconds(Self.pause(before: tries, retryAfter: response.value(forHTTPHeaderField: "retry-after"))))
            } catch let error as URLError {
                if error.code == .cancelled { throw CancellationError() }
                // A dropped connection is tried once more; anything else is told as it is.
                guard error.code == .networkConnectionLost, !reconnected else {
                    throw ClaudeError.offline(error.localizedDescription)
                }
                reconnected = true
            }
        }
    }

    /// How long to wait before a retry: what the server asks for when it says, within reason,
    /// and otherwise a little longer each time.
    static func pause(before attempt: Int, retryAfter: String?) -> Double {
        #if DEBUG
        if AssistantDebug.isScripted { return 0 }
        #endif
        if let asked = retryAfter.flatMap(Double.init), asked > 0 { return min(asked, 20) }
        return attempt == 1 ? 2 : 6
    }

    // MARK: Key check

    /// What a key check found. It asks Anthropic about one model, which costs nothing.
    enum KeyCheck: Equatable {
        case works(String)
        case modelUnavailable
        case failed(String)
    }

    /// Asks Anthropic whether the key works and the chosen model is open to the account.
    func check(model: AssistantModelChoice) async -> KeyCheck {
        do {
            let url = Self.modelsURL.appendingPathComponent(model.rawValue)
            let (payload, response) = try await transport(request(url, method: "GET"))
            if response.statusCode == 200 {
                let object = (try? JSONSerialization.jsonObject(with: payload)) as? [String: Any]
                return .works(object?["display_name"] as? String ?? model.name)
            }
            let failure = ClaudeError(status: response.statusCode, data: payload)
            return failure == .modelUnavailable ? .modelUnavailable : .failed(failure.localizedDescription)
        } catch let error as URLError {
            return .failed(ClaudeError.offline(error.localizedDescription).localizedDescription)
        } catch {
            return .failed(error.localizedDescription)
        }
    }
}
