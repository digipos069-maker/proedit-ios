import Foundation
import Security

/// API keys live only in the iOS Keychain on this phone (never in the project files, never on a server).
enum AIKeychain {
    private static let service = "com.proedit.app.ai-keys"

    static func key(for provider: AIProviderKind) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data, let text = String(data: data, encoding: .utf8), !text.isEmpty else { return nil }
        return text
    }

    @discardableResult
    static func setKey(_ key: String?, for provider: AIProviderKind) -> Bool {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: provider.rawValue,
        ]
        SecItemDelete(base as CFDictionary)
        guard let key, !key.isEmpty, let data = key.data(using: .utf8) else { return true }
        var add = base
        add[kSecValueData as String] = data
        // Only readable on this device while it is unlocked; not copied to other devices or backups.
        add[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
        return SecItemAdd(add as CFDictionary, nil) == errSecSuccess
    }
}

/// Who plans the auto edit.
enum AIEngine: String, CaseIterable, Identifiable {
    /// ProEdit's own AI service: no key, nothing to set up for the user.
    case proedit
    /// Advanced: the user's own Gemini, OpenAI or Claude key.
    case ownKey

    var id: String { rawValue }
    var label: String { self == .proedit ? "ProEdit AI" : "My own AI key" }
}

/// Which AI the user chose and which model of it. Not secret, so it lives in UserDefaults.
enum AISettings {
    private static let engineKey = "ai.engine"

    static var engine: AIEngine {
        get { UserDefaults.standard.string(forKey: engineKey).flatMap(AIEngine.init(rawValue:)) ?? .proedit }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: engineKey) }
    }

    /// Turn speech in the clips into animated captions (needs the Speech permission).
    static var captionsFromSpeech: Bool {
        get { UserDefaults.standard.object(forKey: "ai.captions") as? Bool ?? true }
        set { UserDefaults.standard.set(newValue, forKey: "ai.captions") }
    }

    private static let providerKey = "ai.provider"
    private static func modelKey(_ p: AIProviderKind) -> String { "ai.model.\(p.rawValue)" }

    static var provider: AIProviderKind {
        get { UserDefaults.standard.string(forKey: providerKey).flatMap(AIProviderKind.init(rawValue:)) ?? .gemini }
        set { UserDefaults.standard.set(newValue.rawValue, forKey: providerKey) }
    }

    static func model(for p: AIProviderKind) -> String {
        let saved = UserDefaults.standard.string(forKey: modelKey(p)) ?? ""
        return saved.isEmpty ? p.defaultModel : saved
    }

    static func setModel(_ m: String, for p: AIProviderKind) {
        UserDefaults.standard.set(m.trimmingCharacters(in: .whitespacesAndNewlines), forKey: modelKey(p))
    }

    /// The client for the chosen AI, or nil when no key was added yet.
    static func currentClient() -> AIProvider? {
        let p = provider
        guard let key = AIKeychain.key(for: p) else { return nil }
        return p.makeClient(apiKey: key, model: model(for: p))
    }

    static var isReady: Bool { AIKeychain.key(for: provider) != nil }

    /// Ready to auto edit with the chosen engine.
    static var engineReady: Bool { engine == .proedit ? ProEditCloud.isConfigured : isReady }

    static var engineLine: String {
        engine == .proedit ? "ProEdit AI" : "\(provider.shortLabel) · \(model(for: provider))"
    }
}
