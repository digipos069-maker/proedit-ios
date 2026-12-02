import Foundation

// "Bring your own AI": the user pastes their own Gemini, OpenAI or Claude API key and ProEdit calls
// that company straight from the phone. Nothing goes through a ProEdit server.
// Every company has its own request format, so each one gets a small client behind one protocol.

enum AIProviderKind: String, CaseIterable, Identifiable, Codable {
    case gemini, openai, claude

    var id: String { rawValue }

    var label: String {
        switch self {
        case .gemini: return "Gemini"
        case .openai: return "ChatGPT (OpenAI)"
        case .claude: return "Claude"
        }
    }

    var shortLabel: String {
        switch self {
        case .gemini: return "Gemini"
        case .openai: return "OpenAI"
        case .claude: return "Claude"
        }
    }

    /// Where the user makes a key.
    var keyURL: URL {
        switch self {
        case .gemini: return URL(string: "https://aistudio.google.com/apikey")!
        case .openai: return URL(string: "https://platform.openai.com/api-keys")!
        case .claude: return URL(string: "https://console.anthropic.com/settings/keys")!
        }
    }

    var keyHint: String {
        switch self {
        case .gemini: return "Get a key in Google AI Studio"
        case .openai: return "Get a key at platform.openai.com"
        case .claude: return "Get a key at console.anthropic.com"
        }
    }

    /// Used until the user picks a model. "Test connection" loads the real list from the company,
    /// so a model that is renamed later can simply be picked again.
    var defaultModel: String {
        switch self {
        case .gemini: return "gemini-flash-latest"
        case .openai: return "gpt-6.2-sol"
        case .claude: return "claude-opus-5-5"
        }
    }

    /// Picks a sensible model from the company's list when the saved one is not offered.
    func bestModel(from list: [String]) -> String? {
        let prefs: [String]
        switch self {
        case .gemini: prefs = ["gemini-flash-latest", "flash", "pro"]
        case .openai: prefs = ["gpt-6.2-sol", "gpt-6", "gpt-5", "gpt-4o"]
        case .claude: prefs = ["claude-opus-5-5", "claude-opus", "claude-sonnet"]
        }
        for p in prefs {
            if let exact = list.first(where: { $0 == p }) { return exact }
        }
        for p in prefs {
            // Newest first: the lists are sorted so later names come first.
            if let hit = list.first(where: { $0.contains(p) }) { return hit }
        }
        return list.first
    }

    func makeClient(apiKey: String, model: String) -> AIProvider {
        switch self {
        case .gemini: return GeminiClient(apiKey: apiKey, model: model)
        case .openai: return OpenAIClient(apiKey: apiKey, model: model)
        case .claude: return ClaudeClient(apiKey: apiKey, model: model)
        }
    }
}

/// One picture sent to the AI, with a short label ("Clip 2 at 3.5s").
struct AIImage {
    let label: String
    let jpeg: Data
}

enum AIError: LocalizedError {
    case noKey
    case badKey
    case rateLimited
    case server(Int, String)
    case refused(String)
    case empty
    case network(String)
    case badPlan(String)
    /// A plain message for the user.
    case info(String)

    var errorDescription: String? {
        switch self {
        case .noKey: return "Add your AI key first in Me > AI Assistant."
        case .badKey: return "The AI company did not accept this key. Check it in Me > AI Assistant."
        case .rateLimited: return "The AI is busy or your account is out of credit. Try again in a minute."
        case .server(let code, let text): return "The AI answered with an error (\(code)). \(text)"
        case .refused(let text): return "The AI declined this request. \(text)"
        case .empty: return "The AI sent back an empty answer. Try again."
        case .network(let text): return "Could not reach the AI. \(text)"
        case .badPlan(let text): return "The AI's edit plan could not be used. \(text)"
        case .info(let text): return text
        }
    }
}

protocol AIProvider {
    var kind: AIProviderKind { get }
    /// Sends instructions, a request and pictures. Returns the AI's text answer (JSON for auto edit).
    func generate(system: String, prompt: String, images: [AIImage]) async throws -> String
    /// Model names this key can use. Also works as "Test connection".
    func listModels() async throws -> [String]
}

// MARK: - HTTP helper

enum AIHTTP {
    static let session: URLSession = {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 120
        c.timeoutIntervalForResource = 240
        return URLSession(configuration: c)
    }()

    static func send(_ req: URLRequest) async throws -> [String: Any] {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch {
            throw AIError.network(error.localizedDescription)
        }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        guard (200..<300).contains(code) else {
            let message = errorMessage(json) ?? String(data: data.prefix(300), encoding: .utf8) ?? ""
            switch code {
            case 401, 403: throw AIError.badKey
            case 400 where message.lowercased().contains("api key"): throw AIError.badKey
            case 429: throw AIError.rateLimited
            default: throw AIError.server(code, message)
            }
        }
        return json
    }

    private static func errorMessage(_ json: [String: Any]) -> String? {
        if let e = json["error"] as? [String: Any], let m = e["message"] as? String { return m }
        if let m = json["message"] as? String { return m }
        return nil
    }

    static func jsonRequest(_ url: URL, method: String = "POST", headers: [String: String], body: [String: Any]?) throws -> URLRequest {
        var req = URLRequest(url: url)
        req.httpMethod = method
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        return req
    }
}

// MARK: - Gemini (Google)

struct GeminiClient: AIProvider {
    let apiKey: String
    let model: String
    var kind: AIProviderKind { .gemini }
    private static let base = "https://generativelanguage.googleapis.com/v1beta"

    func generate(system: String, prompt: String, images: [AIImage]) async throws -> String {
        var parts: [[String: Any]] = []
        for img in images {
            parts.append(["text": img.label])
            parts.append(["inline_data": ["mime_type": "image/jpeg", "data": img.jpeg.base64EncodedString()]])
        }
        parts.append(["text": prompt])
        let body: [String: Any] = [
            "systemInstruction": ["parts": [["text": system]]],
            "contents": [["role": "user", "parts": parts]],
            "generationConfig": ["responseMimeType": "application/json"],
        ]
        let name = model.hasPrefix("models/") ? model : "models/\(model)"
        let url = URL(string: "\(Self.base)/\(name):generateContent")!
        let json = try await AIHTTP.send(try AIHTTP.jsonRequest(url, headers: ["x-goog-api-key": apiKey], body: body))
        if let feedback = json["promptFeedback"] as? [String: Any], let reason = feedback["blockReason"] as? String {
            throw AIError.refused(reason)
        }
        let candidates = json["candidates"] as? [[String: Any]] ?? []
        let content = candidates.first?["content"] as? [String: Any]
        let texts = (content?["parts"] as? [[String: Any]] ?? []).compactMap { part -> String? in
            if part["thought"] as? Bool == true { return nil }
            return part["text"] as? String
        }
        let text = texts.joined()
        if text.isEmpty { throw AIError.empty }
        return text
    }

    func listModels() async throws -> [String] {
        let url = URL(string: "\(Self.base)/models?pageSize=200")!
        let json = try await AIHTTP.send(try AIHTTP.jsonRequest(url, method: "GET", headers: ["x-goog-api-key": apiKey], body: nil))
        let models = json["models"] as? [[String: Any]] ?? []
        let names = models.compactMap { m -> String? in
            let methods = m["supportedGenerationMethods"] as? [String] ?? []
            guard methods.contains("generateContent"), let name = m["name"] as? String else { return nil }
            let id = name.replacingOccurrences(of: "models/", with: "")
            guard id.hasPrefix("gemini") else { return nil }
            return id
        }
        return names.sorted(by: >)
    }
}

// MARK: - OpenAI (Responses API)

struct OpenAIClient: AIProvider {
    let apiKey: String
    let model: String
    var kind: AIProviderKind { .openai }

    func generate(system: String, prompt: String, images: [AIImage]) async throws -> String {
        var content: [[String: Any]] = []
        for img in images {
            content.append(["type": "input_text", "text": img.label])
            content.append(["type": "input_image", "image_url": "data:image/jpeg;base64,\(img.jpeg.base64EncodedString())", "detail": "low"])
        }
        content.append(["type": "input_text", "text": prompt])
        let body: [String: Any] = [
            "model": model,
            "instructions": system,
            "input": [["role": "user", "content": content]],
            "text": ["format": ["type": "json_object"]],
        ]
        let url = URL(string: "https://api.openai.com/v1/responses")!
        let json = try await AIHTTP.send(try AIHTTP.jsonRequest(url, headers: ["Authorization": "Bearer \(apiKey)"], body: body))
        var text = ""
        for item in json["output"] as? [[String: Any]] ?? [] where item["type"] as? String == "message" {
            for part in item["content"] as? [[String: Any]] ?? [] {
                if part["type"] as? String == "output_text", let t = part["text"] as? String { text += t }
                if part["type"] as? String == "refusal", let r = part["refusal"] as? String { throw AIError.refused(r) }
            }
        }
        if text.isEmpty { throw AIError.empty }
        return text
    }

    func listModels() async throws -> [String] {
        let url = URL(string: "https://api.openai.com/v1/models")!
        let json = try await AIHTTP.send(try AIHTTP.jsonRequest(url, method: "GET", headers: ["Authorization": "Bearer \(apiKey)"], body: nil))
        let ids = (json["data"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
        // Only chat models that can look at pictures; leave out audio, image-making, embeddings and so on.
        let skip = ["audio", "realtime", "tts", "transcribe", "whisper", "embedding", "dall-e", "image", "moderation", "search", "codex"]
        let usable = ids.filter { id in
            (id.hasPrefix("gpt-") || id.hasPrefix("o")) && !skip.contains { id.contains($0) }
        }
        return usable.sorted(by: >)
    }
}

// MARK: - Claude (Anthropic Messages API)

struct ClaudeClient: AIProvider {
    let apiKey: String
    let model: String
    var kind: AIProviderKind { .claude }

    private var headers: [String: String] {
        ["x-api-key": apiKey, "anthropic-version": "2026-10-21"]
    }

    /// Models that accept server-side fallbacks when a safety check declines the request.
    private static let fallbackModels: Set<String> = ["claude-fable-5-2", "claude-fable-5-1", "claude-opus-5-5", "claude-opus-5", "claude-sonnet-5-5"]

    func generate(system: String, prompt: String, images: [AIImage]) async throws -> String {
        var content: [[String: Any]] = []
        for img in images {
            content.append(["type": "text", "text": img.label])
            content.append(["type": "image", "source": ["type": "base64", "media_type": "image/jpeg", "data": img.jpeg.base64EncodedString()]])
        }
        content.append(["type": "text", "text": prompt])
        var body: [String: Any] = [
            "model": model,
            "max_tokens": 16000,
            "system": system,
            "messages": [["role": "user", "content": content]],
        ]
        var h = headers
        if Self.fallbackModels.contains(model) {
            h["anthropic-beta"] = "server-side-fallback-2026-07-01"
            body["fallbacks"] = "default"
        }
        let url = URL(string: "https://api.anthropic.com/v1/messages")!
        let json = try await AIHTTP.send(try AIHTTP.jsonRequest(url, headers: h, body: body))
        if json["stop_reason"] as? String == "refusal" {
            let details = json["stop_details"] as? [String: Any]
            throw AIError.refused(details?["explanation"] as? String ?? "")
        }
        let text = (json["content"] as? [[String: Any]] ?? [])
            .filter { $0["type"] as? String == "text" }
            .compactMap { $0["text"] as? String }
            .joined()
        if text.isEmpty { throw AIError.empty }
        return text
    }

    func listModels() async throws -> [String] {
        let url = URL(string: "https://api.anthropic.com/v1/models?limit=100")!
        let json = try await AIHTTP.send(try AIHTTP.jsonRequest(url, method: "GET", headers: headers, body: nil))
        // The API lists the newest models first.
        return (json["data"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }
    }
}
