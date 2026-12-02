import Foundation

/// ProEdit AI: the app owner's small server (a Cloudflare Worker, see server/proedit-ai) that holds
/// the Gemini key. Users need no key. The app sends the on-phone analysis and about 24 small frames,
/// and gets back the edit plan. The server limits how many auto edits each phone can do per day.
enum ProEditCloud {
    /// Set in Info.plist (ProEditAIURL, ProEditAIAppKey) after deploying the server.
    static var baseURL: URL? {
        guard let s = Bundle.main.object(forInfoDictionaryKey: "ProEditAIURL") as? String,
              s.hasPrefix("https://"), !s.contains("YOUR-") else { return nil }
        return URL(string: s)
    }

    static var appKey: String { Bundle.main.object(forInfoDictionaryKey: "ProEditAIAppKey") as? String ?? "" }

    static var isConfigured: Bool { baseURL != nil }

    /// A random id for this install, so the server can count auto edits per phone.
    static var installId: String {
        let k = "ai.installId"
        if let id = UserDefaults.standard.string(forKey: k) { return id }
        let id = UUID().uuidString
        UserDefaults.standard.set(id, forKey: k)
        return id
    }

    struct Result {
        let plan: AutoEditPlan
        /// Auto edits left today, when the server says.
        let remaining: Int?
    }

    static func autoEdit(request: String, summary: String, frames: [AIImage]) async throws -> Result {
        guard let base = baseURL else {
            throw AIError.info("ProEdit AI is not set up in this build yet. You can use your own AI key in Advanced.")
        }
        let body: [String: Any] = [
            "tier": "free",
            "request": request,
            "summary": summary,
            "frames": frames.map { ["label": $0.label, "jpeg": $0.jpeg.base64EncodedString()] },
            "appVersion": Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?",
        ]
        var req = URLRequest(url: base.appendingPathComponent("v1/auto-edit"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.setValue(installId, forHTTPHeaderField: "X-ProEdit-Install")
        req.setValue(appKey, forHTTPHeaderField: "X-ProEdit-Key")
        req.httpBody = try JSONSerialization.data(withJSONObject: body)

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await AIHTTP.session.data(for: req)
        } catch {
            throw AIError.network(error.localizedDescription)
        }
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        let message = json["message"] as? String ?? ""
        switch code {
        case 200..<300: break
        case 429: throw AIError.info(message.isEmpty ? "You've used today's free auto edits. Try again tomorrow." : message)
        default: throw AIError.info(message.isEmpty ? "ProEdit AI is not available right now (\(code)). Try again soon." : message)
        }
        guard let planJSON = json["plan"] as? [String: Any] else { throw AIError.empty }
        return Result(plan: try AutoEditPlan.parse(planJSON), remaining: json["remaining"] as? Int)
    }
}
