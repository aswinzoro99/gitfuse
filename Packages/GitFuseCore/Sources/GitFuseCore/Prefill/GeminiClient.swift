import Foundation

/// Google's Gemini API (generateContent over REST, `URLSession`; no SDK). The key goes in the `x-goog-api-key` header,
/// never in the URL. Gemini 3 ignores temperature (and will reject it), so none is sent; thinking is kept "low"
/// because a commit message doesn't need more.
public struct GeminiClient: Sendable {
    public static let defaultModel = "gemini-3.8-flash"
    public static let host = "generativelanguage.googleapis.com"

    public var apiKey: String
    public var model: String
    public var session: URLSession
    public var timeout: TimeInterval

    public init(apiKey: String, model: String = GeminiClient.defaultModel, session: URLSession = .shared, timeout: TimeInterval = 45) {
        self.apiKey = apiKey
        self.model = model
        self.session = session
        self.timeout = timeout
    }

    /// The endpoint for `model`, as shown to the owner (no key in it).
    public static func endpoint(model: String) -> URL {
        URL(string: "https://\(host)/v1beta/models/\(model):generateContent")!
    }

    /// The text the model wrote.
    public func generate(system: String, user: String) async throws(GeminiError) -> String {
        do {
            return try await send(Self.requestBody(system: system, user: user, thinkingLevel: "low"))
        } catch .http(let status, let message) where status == 400 && message.localizedCaseInsensitiveContains("thinking") {
            // An older model that doesn't take thinkingLevel: ask again without it.
            return try await send(Self.requestBody(system: system, user: user, thinkingLevel: nil))
        }
    }

    private func send(_ body: Data) async throws(GeminiError) -> String {
        var request = URLRequest(url: Self.endpoint(model: model), timeoutInterval: timeout)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
        request.httpBody = body
        let (data, status) = try await perform(request)
        guard (200..<300).contains(status) else { throw Self.error(from: data, status: status) }
        return try Self.text(from: data)
    }

    /// Model ids this key can use for generateContent (e.g. `gemini-3.8-flash`), for Settings.
    public func models() async throws(GeminiError) -> [String] {
        var names: [String] = []
        var pageToken: String?
        repeat {
            var components = URLComponents(string: "https://\(Self.host)/v1beta/models")!
            components.queryItems = [URLQueryItem(name: "pageSize", value: "200")] + (pageToken.map { [URLQueryItem(name: "pageToken", value: $0)] } ?? [])
            var request = URLRequest(url: components.url!, timeoutInterval: timeout)
            request.setValue(apiKey, forHTTPHeaderField: "x-goog-api-key")
            let (data, status) = try await perform(request)
            guard (200..<300).contains(status) else { throw Self.error(from: data, status: status) }
            let page = try Self.modelNames(from: data)
            names += page.names
            pageToken = page.next
        } while pageToken != nil
        return names
    }

    private func perform(_ request: URLRequest) async throws(GeminiError) -> (Data, Int) {
        do {
            let (data, response) = try await session.data(for: request)
            return (data, (response as? HTTPURLResponse)?.statusCode ?? 0)
        } catch is CancellationError {
            throw .cancelled
        } catch let error as URLError where error.code == .cancelled {
            throw .cancelled
        } catch {
            throw .network(error.localizedDescription)
        }
    }

    // MARK: - JSON

    static func requestBody(system: String, user: String, thinkingLevel: String?) -> Data {
        var body: [String: Any] = [
            "systemInstruction": ["parts": [["text": system]]],
            "contents": [["role": "user", "parts": [["text": user]]]],
        ]
        if let thinkingLevel { body["generationConfig"] = ["thinkingConfig": ["thinkingLevel": thinkingLevel]] }
        return (try? JSONSerialization.data(withJSONObject: body, options: [.sortedKeys])) ?? Data()
    }

    /// The reply's text parts (thought parts left out), or why there's none (e.g. blocked for safety).
    static func text(from data: Data) throws(GeminiError) -> String {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw .invalidResponse }
        let candidates = json["candidates"] as? [[String: Any]] ?? []
        let candidate = candidates.first
        let parts = (candidate?["content"] as? [String: Any])?["parts"] as? [[String: Any]] ?? []
        let text = parts.filter { ($0["thought"] as? Bool) != true }.compactMap { $0["text"] as? String }.joined()
        if !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { return text }
        let reason = candidate?["finishReason"] as? String
            ?? ((json["promptFeedback"] as? [String: Any])?["blockReason"] as? String)
        throw .emptyResponse(reason: reason)
    }

    static func error(from data: Data, status: Int) -> GeminiError {
        let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        let message = (json?["error"] as? [String: Any])?["message"] as? String
            ?? String(decoding: data.prefix(300), as: UTF8.self)
        return .http(status: status, message: message.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func modelNames(from data: Data) throws(GeminiError) -> (names: [String], next: String?) {
        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw .invalidResponse }
        let models = json["models"] as? [[String: Any]] ?? []
        let names = models.filter { (($0["supportedGenerationMethods"] as? [String]) ?? []).contains("generateContent") }
            .compactMap { ($0["name"] as? String).map { $0.hasPrefix("models/") ? String($0.dropFirst(7)) : $0 } }
        let next = (json["nextPageToken"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        return (names, next)
    }
}

public enum GeminiError: Error, Equatable, Sendable {
    case http(status: Int, message: String)
    case network(String)
    case emptyResponse(reason: String?)
    case invalidResponse
    case cancelled

    /// For the commit box.
    public var explanation: String {
        switch self {
        case .http(400, let message) where message.localizedCaseInsensitiveContains("api key"),
             .http(401, let message), .http(403, let message):
            "Gemini didn't accept the API key (\(message)). Check it in Settings › Prefill."
        case .http(404, _):
            "Gemini doesn't know that model. Pick another one in Settings › Prefill."
        case .http(429, _):
            "Gemini's limit for this key was reached. Try again in a minute."
        case .http(let status, let message):
            "Gemini answered with an error (\(status)): \(message)"
        case .network(let message):
            "Couldn't reach Gemini: \(message)"
        case .emptyResponse(let reason):
            "Gemini didn't write a message\(reason.map { " (\($0))" } ?? "")."
        case .invalidResponse:
            "Gemini's reply couldn't be read."
        case .cancelled:
            "Stopped."
        }
    }
}
