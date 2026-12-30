import Foundation
import Security

/// Common OpenAI-compatible services with the endpoint and model already
/// filled in. A person only needs to choose one and paste an API key.
public enum AIProviderPreset: String, CaseIterable, Sendable {
    case deepSeek = "deepseek"
    case openAI = "openai"
    case custom = "custom"

    public var title: String {
        switch self {
        case .deepSeek: return "DeepSeek（推荐）"
        case .openAI: return "OpenAI"
        case .custom: return "自定义（高级）"
        }
    }

    public var baseURL: String {
        switch self {
        case .deepSeek: return "https://api.deepseek.com/v1"
        case .openAI: return "https://api.openai.com/v1"
        case .custom: return ""
        }
    }

    public var model: String {
        switch self {
        case .deepSeek: return "deepseek-chat"
        case .openAI: return "gpt-4o-mini"
        case .custom: return ""
        }
    }

    public var shortTitle: String {
        switch self {
        case .deepSeek: return "DeepSeek"
        case .openAI: return "OpenAI"
        case .custom: return "自定义服务"
        }
    }

    public var keyPageURL: URL? {
        switch self {
        case .deepSeek: return URL(string: "https://platform.deepseek.com/api_keys")
        case .openAI: return URL(string: "https://platform.openai.com/api-keys")
        case .custom: return nil
        }
    }

    public static func detect(baseURL: String) -> AIProviderPreset {
        var value = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        while value.hasSuffix("/") { value.removeLast() }
        switch value {
        case AIProviderPreset.deepSeek.baseURL:
            return .deepSeek
        case AIProviderPreset.openAI.baseURL:
            return .openAI
        default:
            return .custom
        }
    }
}

public enum KeychainStoreError: Error, LocalizedError {
    case status(OSStatus)

    public var errorDescription: String? {
        switch self {
        case .status(let status):
            let message = SecCopyErrorMessageString(status, nil) as String? ?? "未知错误"
            return "钥匙串操作失败（\(status)）：\(message)"
        }
    }
}

enum KeychainStore {
    static func save(_ value: String, service: String, account: String) throws {
        let data = Data(value.utf8)
        let baseQuery: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [kSecValueData as String: data]

        // Update in place when possible. The old delete-then-add path could
        // leave an older item in place (for example when an ad-hoc rebuilt
        // app cannot delete an item created by the previous build) and then
        // SecItemAdd returned errSecDuplicateItem (-25299).
        let updateStatus = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess { return }
        if updateStatus == errSecItemNotFound {
            var addQuery = baseQuery
            addQuery[kSecValueData as String] = data
            let addStatus = SecItemAdd(addQuery as CFDictionary, nil)
            if addStatus == errSecSuccess { return }
            if addStatus == errSecDuplicateItem {
                // A racing writer created it between update and add; update
                // that item instead of deleting it.
                let retryStatus = SecItemUpdate(baseQuery as CFDictionary, attributes as CFDictionary)
                if retryStatus == errSecSuccess { return }
                throw KeychainStoreError.status(retryStatus)
            }
            throw KeychainStoreError.status(addStatus)
        }
        throw KeychainStoreError.status(updateStatus)
    }

    static func read(service: String, account: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &item)
        guard status == errSecSuccess,
              let data = item as? Data,
              let value = String(data: data, encoding: .utf8) else {
            return nil
        }
        return value
    }

    /// Checks for a saved item using attributes only. This never asks the
    /// security daemon to decrypt the secret, so showing settings does not
    /// trigger a keychain authorization prompt for an existing key.
    static func hasItem(service: String, account: String) -> Bool {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnAttributes as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]
        var item: CFTypeRef?
        return SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess
    }

    static func delete(service: String, account: String) {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        SecItemDelete(query as CFDictionary)
    }
}

/// OpenAI-compatible endpoint, model, and the API key kept in the macOS
/// Keychain. The API key is never written to UserDefaults or the state file.
public struct AIConfiguration {
    public var baseURL: String
    public var model: String
    public var apiKey: String

    public static let defaultKeychainService = "com.ethanzou.smartsticky"
    /// New saves use a fresh account name. Older builds created `ai.apiKey`;
    /// that item may still be present, and an ad-hoc re-signed build may not
    /// be allowed to update or delete it. Keeping it untouched preserves the
    /// user's previous key while the new account can be written reliably.
    public static let keychainAccount = "ai.apiKey.v2"
    public static let legacyKeychainAccount = "ai.apiKey"
    public static let baseURLDefaultsKey = "ai.baseURL"
    public static let modelDefaultsKey = "ai.model"
    public static let legacyMigrationNoticeDefaultsKey = "ai.legacyDeepSeekMigrated"
    public static let legacyKeyIgnoredDefaultsKey = "ai.legacyKeyIgnored"

    public init(baseURL: String = "", model: String = "", apiKey: String = "") {
        self.baseURL = baseURL
        self.model = model
        self.apiKey = apiKey
    }

    public var endpointURL: URL? {
        var base = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !base.isEmpty else { return nil }
        while base.hasSuffix("/") { base.removeLast() }
        if !base.lowercased().hasSuffix("/chat/completions") {
            base += "/chat/completions"
        }
        guard let components = URLComponents(string: base),
              let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              let host = components.host, !host.isEmpty,
              components.query == nil, components.fragment == nil else {
            return nil
        }
        let webChatHosts: Set<String> = [
            "chat.deepseek.com",
            "chatgpt.com",
            "chat.openai.com",
            "claude.ai",
            "gemini.google.com"
        ]
        guard !webChatHosts.contains(host.lowercased()) else { return nil }
        return components.url
    }

    public var isConfigured: Bool {
        endpointURL != nil
            && !model.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && !apiKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    public static func load(
        userDefaults: UserDefaults = .standard,
        keychainService: String = defaultKeychainService
    ) -> AIConfiguration {
        let base = userDefaults.string(forKey: baseURLDefaultsKey) ?? ""
        let model = userDefaults.string(forKey: modelDefaultsKey) ?? ""
        let key = storedKey(userDefaults: userDefaults, keychainService: keychainService) ?? ""
        return AIConfiguration(baseURL: base, model: model, apiKey: key)
    }

    /// Metadata needed by the guided settings screen. It deliberately leaves
    /// `apiKey` empty and only checks whether a keychain item exists.
    public static func loadWithoutReadingKey(
        userDefaults: UserDefaults = .standard,
        keychainService: String = defaultKeychainService
    ) -> AIConfiguration {
        let base = userDefaults.string(forKey: baseURLDefaultsKey) ?? ""
        let model = userDefaults.string(forKey: modelDefaultsKey) ?? ""
        let hasKey = storedKeyExists(userDefaults: userDefaults, keychainService: keychainService)
        return AIConfiguration(
            baseURL: base,
            model: model,
            apiKey: hasKey ? "stored-in-keychain" : ""
        )
    }

    private static func storedKey(
        userDefaults: UserDefaults,
        keychainService: String
    ) -> String? {
        if let current = KeychainStore.read(service: keychainService, account: keychainAccount) {
            return current
        }
        guard !userDefaults.bool(forKey: legacyKeyIgnoredDefaultsKey) else { return nil }
        return KeychainStore.read(service: keychainService, account: legacyKeychainAccount)
    }

    private static func storedKeyExists(
        userDefaults: UserDefaults,
        keychainService: String
    ) -> Bool {
        if KeychainStore.hasItem(service: keychainService, account: keychainAccount) {
            return true
        }
        guard !userDefaults.bool(forKey: legacyKeyIgnoredDefaultsKey) else { return false }
        return KeychainStore.hasItem(service: keychainService, account: legacyKeychainAccount)
    }

    /// Earlier guidance asked for fields by hand. A common mistake was to
    /// paste the DeepSeek web-chat address and a display model name. Move only
    /// that recognizable case to the official API preset; keep the stored key
    /// untouched. Other custom endpoints are left alone.
    @discardableResult
    public static func migrateLegacyMisconfigurationIfNeeded(
        userDefaults: UserDefaults = .standard
    ) -> Bool {
        let rawBase = userDefaults.string(forKey: baseURLDefaultsKey) ?? ""
        let rawModel = userDefaults.string(forKey: modelDefaultsKey) ?? ""
        guard !rawBase.isEmpty || !rawModel.isEmpty else { return false }
        let host = URLComponents(string: rawBase.trimmingCharacters(in: .whitespacesAndNewlines))?.host?.lowercased()
        let looksLikeDeepSeekWebChat = host == "chat.deepseek.com"
            || host == "www.deepseek.com"
            || host == "deepseek.com"
            || rawBase.lowercased().contains("chat.deepseek.com")
        guard looksLikeDeepSeekWebChat else { return false }
        userDefaults.set(AIProviderPreset.deepSeek.baseURL, forKey: baseURLDefaultsKey)
        userDefaults.set(AIProviderPreset.deepSeek.model, forKey: modelDefaultsKey)
        userDefaults.set(true, forKey: legacyMigrationNoticeDefaultsKey)
        return true
    }

    /// Saves endpoint/model and, when a non-empty key is supplied, replaces the
    /// keychain item. With `preserveExistingKeyIfEmpty`, saving a corrected
    /// provider leaves an already stored key untouched.
    @discardableResult
    public func save(
        userDefaults: UserDefaults = .standard,
        keychainService: String = defaultKeychainService,
        preserveExistingKeyIfEmpty: Bool = false
    ) throws -> Bool {
        let trimmedBase = baseURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedModel = model.trimmingCharacters(in: .whitespacesAndNewlines)
        let trimmedKey = apiKey.trimmingCharacters(in: .whitespacesAndNewlines)
        userDefaults.set(trimmedBase, forKey: Self.baseURLDefaultsKey)
        userDefaults.set(trimmedModel, forKey: Self.modelDefaultsKey)
        if trimmedKey.isEmpty {
            if preserveExistingKeyIfEmpty {
                return Self.storedKeyExists(
                    userDefaults: userDefaults,
                    keychainService: keychainService
                )
            }
            KeychainStore.delete(service: keychainService, account: Self.keychainAccount)
            // Leave the legacy item untouched: it may have been created by a
            // different ad-hoc signature and deleting it can trigger a
            // blocking authorization prompt. Mark it ignored so the app no
            // longer presents or reads it as a configured key.
            userDefaults.set(true, forKey: Self.legacyKeyIgnoredDefaultsKey)
            return false
        }
        try KeychainStore.save(trimmedKey, service: keychainService, account: Self.keychainAccount)
        userDefaults.removeObject(forKey: Self.legacyKeyIgnoredDefaultsKey)
        return true
    }

}
