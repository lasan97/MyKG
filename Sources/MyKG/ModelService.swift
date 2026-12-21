import Foundation
import Security
import SwiftUI
import LocalAuthentication

enum ModelRole: String, CaseIterable {
    case extraction, answer, review

    var title: String {
        switch self {
        case .extraction: return "지식 추출"
        case .answer: return "답변 작성"
        case .review: return "판단 모델"
        }
    }
}

enum ModelProvider: String, Codable, CaseIterable {
    case openAI = "OpenAI"
    case chatGPT = "ChatGPT"
    case codex = "Codex (ChatGPT 로그인)"
    case anthropic = "Anthropic"
    case gemini = "Gemini"
    case custom = "OpenAI 호환"
    case local = "로컬 LLM"
    case laya = "Laya Studio"

    var usesServerAddress: Bool { self == .custom || self == .local }
    var usesAPIKey: Bool { self != .local && self != .codex && self != .chatGPT }

    var openAIConnectionMethod: String? {
        switch self {
        case .openAI: return "API 키"
        case .chatGPT: return "ChatGPT 로그인"
        case .codex: return "Codex CLI"
        default: return nil
        }
    }

    static func available(for role: ModelRole) -> [Self] {
        allCases.filter { role == .review || $0 != .laya }
    }

    var modelChoices: [String] {
        switch self {
        case .codex, .chatGPT: return []
        case .openAI:
            return ["gpt-4.1-mini", "gpt-6-astra", "gpt-6.1-sol", "gpt-5.6-sol", "gpt-5.6-terra",
                    "gpt-5.6-luna", "gpt-5.5", "gpt-5.4", "gpt-5.4-mini", "gpt-4.1"]
        case .anthropic:
            return ["claude-haiku-4-5", "claude-haiku-5-5", "claude-sonnet-5-5", "claude-opus-5-5",
                    "claude-sonnet-5", "claude-opus-5", "claude-sonnet-4-6", "claude-opus-4-8"]
        case .gemini:
            return ["gemini-3.8-flash", "gemini-4-carbon", "gemini-4-neon", "gemini-4-hydrogen", "gemini-4-argon",
                    "gemini-3.6-flash", "gemini-3.5-flash-lite", "gemini-3.1-flash-lite"]
        case .laya: return ["multilingual", "english", "typed-decisions"]
        case .custom, .local: return []
        }
    }

    var initialModel: String { modelChoices.first ?? "" }
}

enum ModelServiceError: LocalizedError {
    case configuration, key, invalidKey, keychain, network, response, noModels, noCodexModels, localConnection, http(Int)

    var errorDescription: String? {
        switch self {
        case .configuration: return "설정에서 모델 ID와 공급자 주소를 확인해 주세요."
        case .key: return "설정에서 이 공급자의 API 키를 저장해 주세요."
        case .invalidKey: return "유효한 API 키를 입력하세요. 키 안에 줄바꿈이 있는지도 확인해 주세요."
        case .keychain: return "macOS 키체인에 접근할 수 없습니다. 키체인의 잠금과 접근 권한을 확인해 주세요."
        case .network: return "공급자에 연결할 수 없습니다. 네트워크와 API 주소를 확인해 주세요."
        case .localConnection: return "모델 설정에서 로컬 서버를 연결해 주세요."
        case .response: return "공급자가 요청한 형식의 응답을 반환하지 않았습니다."
        case .noModels: return "모델 목록을 받을 수 없습니다. 공급자가 /models 목록을 제공하는지 확인해 주세요."
        case .noCodexModels: return "현재 Codex 로그인으로 선택할 수 있는 모델이 없습니다. 계정과 모델 목록을 다시 확인하세요."
        case .http(400): return "공급자가 요청을 처리할 수 없습니다. 모델 ID와 요청 주소를 확인해 주세요."
        case .http(401): return "API 키 인증에 실패했습니다. 발급받은 키를 다시 확인해 주세요."
        case .http(402): return "계정의 결제 상태나 사용 가능한 크레딧을 확인해 주세요."
        case .http(403): return "접근이 거부되었습니다. 키의 권한과 선택한 모델의 사용 권한을 확인해 주세요."
        case .http(404): return "모델 또는 요청 주소를 찾을 수 없습니다. 모델 ID와 요청 주소를 확인해 주세요."
        case .http(429): return "공급자의 사용량 또는 요청 한도에 도달했습니다."
        case .http(500...599): return "공급자 서버 오류입니다. 잠시 후 다시 확인해 주세요."
        case let .http(code): return "공급자 요청이 실패했습니다 (HTTP \(code))."
        }
    }
}

struct ModelRoute: Codable, Hashable {
    var provider: ModelProvider = .openAI
    var model = ModelProvider.openAI.initialModel
    var endpoint = ""

    var customURL: URL? {
        guard var parts = URLComponents(string: endpoint.trimmingCharacters(in: .whitespacesAndNewlines)),
              let host = parts.host, !host.isEmpty,
              parts.user == nil, parts.password == nil, parts.query == nil,
              parts.fragment == nil else { return nil }
        if provider == .local {
            guard ["http", "https"].contains(parts.scheme?.lowercased()),
                  ["localhost", "127.0.0.1", "::1", "[::1]"].contains(host.lowercased()) else { return nil }
            var path = parts.percentEncodedPath
            while path.hasSuffix("/") { path.removeLast() }
            if path.isEmpty { path = "/v1" }
            if !path.hasSuffix("/chat/completions") { path += "/chat/completions" }
            parts.percentEncodedPath = path
        } else if parts.scheme?.lowercased() != "https" {
            return nil
        }
        return parts.url
    }

    var account: String? {
        guard provider.usesServerAddress else { return provider.rawValue }
        return customURL.map { (provider == .local ? "local/" : "custom/") + $0.absoluteString }
    }

    var modelID: String { model.trimmingCharacters(in: .whitespacesAndNewlines) }

    var valid: Bool {
        guard !modelID.isEmpty, account != nil else { return false }
        if provider == .gemini {
            return modelID.range(of: #"^[A-Za-z0-9][A-Za-z0-9._-]*$"#, options: .regularExpression) != nil
        }
        return true
    }

    func makeRequest(key: String?, system: String, user: String) throws -> URLRequest {
        guard valid else { throw ModelServiceError.configuration }
        guard provider == .local || key != nil else { throw ModelServiceError.key }
        let url: URL
        var headers = ["Content-Type": "application/json"]
        let body: [String: Any]
        switch provider {
        case .laya, .codex, .chatGPT: throw ModelServiceError.configuration
        case .openAI, .custom, .local:
            if provider.usesServerAddress {
                guard let customURL else { throw ModelServiceError.configuration }
                url = customURL
            } else {
                url = URL(string: "https://api.openai.com/v1/chat/completions")!
            }
            if provider != .local, let key { headers["Authorization"] = "Bearer " + key }
            body = ["model": modelID, "messages": [["role": "system", "content": system], ["role": "user", "content": user]]]
        case .anthropic:
            url = URL(string: "https://api.anthropic.com/v1/messages")!
            headers["x-api-key"] = key
            headers["anthropic-version"] = "2023-06-01"
            body = ["model": modelID, "max_tokens": 4096, "system": system, "messages": [["role": "user", "content": user]]]
        case .gemini:
            guard let geminiURL = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(modelID):generateContent") else {
                throw ModelServiceError.configuration
            }
            url = geminiURL
            headers["x-goog-api-key"] = key
            body = ["systemInstruction": ["parts": [["text": system]]], "contents": [["role": "user", "parts": [["text": user]]]]]
        }
        var request = URLRequest(url: url, timeoutInterval: provider == .local ? 300 : 90)
        request.httpMethod = "POST"
        request.allHTTPHeaderFields = headers
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return request
    }

    func decode(_ data: Data, status: Int) throws -> String {
        guard (200..<300).contains(status) else { throw ModelServiceError.http(status) }
        guard let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { throw ModelServiceError.response }
        let output: String?
        switch provider {
        case .laya, .codex, .chatGPT: throw ModelServiceError.configuration
        case .openAI, .custom, .local:
            let choice = (json["choices"] as? [[String: Any]])?.first
            if let finish = choice?["finish_reason"] as? String, finish != "stop" { throw ModelServiceError.response }
            output = (choice?["message"] as? [String: Any])?["content"] as? String
        case .anthropic:
            if let stop = json["stop_reason"] as? String, !["end_turn", "stop_sequence"].contains(stop) { throw ModelServiceError.response }
            output = (json["content"] as? [[String: Any]])?.filter { $0["type"] as? String == "text" }.compactMap { $0["text"] as? String }.joined()
        case .gemini:
            let candidate = (json["candidates"] as? [[String: Any]])?.first
            if let finish = candidate?["finishReason"] as? String, finish != "STOP" { throw ModelServiceError.response }
            let content = candidate?["content"] as? [String: Any]
            output = (content?["parts"] as? [[String: Any]])?.filter { $0["thought"] as? Bool != true }.compactMap { $0["text"] as? String }.joined()
        }
        guard let text = output?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { throw ModelServiceError.response }
        return text
    }
}

protocol ProviderKeyStore {
    func present(_ account: String) -> Bool
    func read(_ account: String) throws -> String
    func store(_ key: String, for account: String) throws
    func delete(_ account: String) throws
}

struct ProviderKeys: ProviderKeyStore {
    let keychain: SecKeychain?
    init(keychain: SecKeychain? = nil) { self.keychain = keychain }

    private func item(_ account: String, adding: Bool = false) -> [String: Any] {
        var values: [String: Any] = [kSecClass as String: kSecClassGenericPassword,
                                     kSecAttrService as String: "MyKG.ModelProvider",
                                     kSecAttrAccount as String: account]
        if let keychain {
            if adding {
                values[kSecUseKeychain as String] = keychain
            } else {
                values[kSecMatchSearchList as String] = [keychain]
            }
        }
        return values
    }

    func present(_ account: String) -> Bool {
        var query = item(account)
        let context = LAContext()
        context.interactionNotAllowed = true
        query[kSecUseAuthenticationContext as String] = context
        let status = SecItemCopyMatching(query as CFDictionary, nil)
        return status == errSecSuccess
    }

    func read(_ account: String) throws -> String {
        var query = item(account)
        query[kSecReturnData as String] = true
        var result: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &result)
        guard status != errSecItemNotFound else { throw ModelServiceError.key }
        guard status == errSecSuccess, let data = result as? Data, let key = String(data: data, encoding: .utf8) else {
            throw ModelServiceError.keychain
        }
        return key
    }

    func store(_ key: String, for account: String) throws {
        let query = item(account)
        let value = [kSecValueData as String: Data(key.utf8)]
        var status = SecItemUpdate(query as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            var attributes = item(account, adding: true).merging(value) { _, new in new }
            attributes[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(attributes as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw ModelServiceError.keychain }
    }

    func delete(_ account: String) throws {
        let status = SecItemDelete(item(account) as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw ModelServiceError.keychain }
    }
}

private final class DeclineRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor
final class ModelSettings: ObservableObject {
    @Published private var routes: [String: ModelRoute]
    @Published private var savedModelChoices: [String: [String]] {
        didSet { defaults.set(savedModelChoices, forKey: "mykg.modelChoices") }
    }
    @Published private var providerCatalogs: [String: [String]] {
        didSet { defaults.set(providerCatalogs, forKey: "mykg.providerCatalogs") }
    }
    @Published private var localTestModels: [String: String] {
        didSet { defaults.set(localTestModels, forKey: "mykg.localServers") }
    }
    // A replacement key may belong to another account. Its preview stays in memory until verified.
    @Published private var previewCatalogs: [String: (key: String, models: [String])] = [:]
    // Catalog ownership is separate from connection versions used by model requests.
    private enum CatalogPhase { case pending, ready, empty, failed, cancelled }
    private struct CatalogRequest {
        let id: UUID
        var phase: CatalogPhase
    }
    private var catalogRequests: [String: CatalogRequest] = [:]
    private var catalogWaiters: [String: [UUID: CheckedContinuation<Void, Error>]] = [:]
    private let defaults: UserDefaults
    @Published var autoInterpret: Bool { didSet { defaults.set(autoInterpret, forKey: "mykg.autoInterpret") } }
    @Published var usesReviewer: Bool { didSet { defaults.set(usesReviewer, forKey: "mykg.usesReviewer") } }
    private let keys: any ProviderKeyStore
    private let session: URLSession
    private let codex: CodexCLI
    private let chatGPTAuth: any ChatGPTAuthenticating
    @Published private(set) var chatGPTProfiles = [ChatGPTProfile]()
    @Published private(set) var chatGPTProfile: ChatGPTProfile?
    @Published private var chatGPTModels: [ChatGPTPlanModel]?
    private var chatGPTConnectionVersion = 0
    private static let legacyCodexModel = "Codex 기본 모델"
    private var codexConnectionVersion = 0
    @Published private var codexConnected: Bool {
        didSet { defaults.set(codexConnected, forKey: "mykg.codexConnected") }
    }

    init(defaults: UserDefaults = .standard, keys: any ProviderKeyStore = ProviderKeys(),
         configuration: URLSessionConfiguration = .ephemeral, codex: CodexCLI = CodexCLI(),
         chatGPTAuth: (any ChatGPTAuthenticating)? = nil) {
        self.defaults = defaults
        self.keys = keys
        self.codex = codex
        self.chatGPTAuth = chatGPTAuth ?? ChatGPTAuth()
        codexConnected = defaults.bool(forKey: "mykg.codexConnected")
        localTestModels = defaults.dictionary(forKey: "mykg.localServers") as? [String: String] ?? [:]
        providerCatalogs = defaults.dictionary(forKey: "mykg.providerCatalogs") as? [String: [String]] ?? [:]
        savedModelChoices = defaults.dictionary(forKey: "mykg.modelChoices") as? [String: [String]] ?? [:]
        routes = defaults.data(forKey: "mykg.modelRoutes").flatMap { try? JSONDecoder().decode([String: ModelRoute].self, from: $0) } ?? [:]
        autoInterpret = defaults.bool(forKey: "mykg.autoInterpret")
        usesReviewer = defaults.bool(forKey: "mykg.usesReviewer")
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        session = URLSession(configuration: configuration, delegate: DeclineRedirects(), delegateQueue: nil)
        syncChatGPTProfiles()
        if routes[ModelRole.review.rawValue] == nil {
            // Before Laya was available, an enabled reviewer implicitly used the OpenAI default.
            let reviewRoute = usesReviewer ? ModelRoute() : ModelRoute(provider: .laya, model: ModelProvider.laya.initialModel)
            configure(.review, route: reviewRoute)
        }
    }

    func route(_ role: ModelRole) -> ModelRoute { routes[role.rawValue] ?? ModelRoute() }

    var connectionRoutes: [ModelRoute] {
        let builtIn = ModelProvider.allCases.filter { !$0.usesServerAddress }.map {
            ModelRoute(provider: $0, model: $0.initialModel)
        }
        var endpoints = Set(routes.values.filter { $0.provider == .custom }.compactMap { $0.customURL?.absoluteString })
        // Previous versions also used the full endpoint as the keychain and catalog identity.
        for account in Set(savedModelChoices.keys).union(providerCatalogs.keys)
            where account.hasPrefix("custom/") && keys.present(account) {
            endpoints.insert(String(account.dropFirst("custom/".count)))
        }
        let custom = endpoints.sorted().map { ModelRoute(provider: .custom, model: "", endpoint: $0) }
        let assignedLocal = routes.values.filter { $0.provider == .local }.compactMap { $0.customURL?.absoluteString }
        let local = Set(localTestModels.keys).union(assignedLocal).sorted().map {
            ModelRoute(provider: .local, model: localTestModels[$0] ?? "", endpoint: $0)
        }
        return builtIn + custom + local
    }

    func connectedRoutes(for role: ModelRole) -> [ModelRoute] {
        connectionRoutes.filter { ModelProvider.available(for: role).contains($0.provider) && isConnected($0) }
    }

    func activeRoles(for connection: ModelRoute) -> [ModelRole] {
        ModelRole.allCases.filter {
            ($0 != .review || usesReviewer) && route($0).account == connection.account
        }
    }

    func catalogModels(for selected: ModelRoute) -> [String] {
        if selected.provider == .chatGPT { return chatGPTModels?.map(\.slug) ?? [] }
        guard let account = selected.account else { return [] }
        return previewCatalogs[account]?.models ?? providerCatalogs[account] ?? selected.provider.modelChoices
    }

    func hasFetchedCatalog(for selected: ModelRoute) -> Bool {
        if selected.provider == .chatGPT { return chatGPTModels != nil }
        guard let account = selected.account else { return false }
        return previewCatalogs[account] != nil || providerCatalogs[account] != nil
    }

    func modelChoices(for selected: ModelRoute) -> [String] {
        if selected.provider == .codex || selected.provider == .chatGPT { return catalogModels(for: selected) }
        guard let account = selected.account else { return [] }
        let saved = ModelRole.allCases.map(route).filter { $0.account == account }.map(\.modelID)
        var choices = catalogModels(for: selected) + (savedModelChoices[account] ?? []) + saved
        if selected.provider == .local, let url = selected.customURL, let verified = localTestModels[url.absoluteString] {
            choices.append(verified)
        }
        var seen = Set<String>()
        return choices.filter { !$0.isEmpty && seen.insert($0).inserted }
    }

    @discardableResult
    func loadModels(for selected: ModelRoute, candidate: String?) async throws -> Int {
        if selected.provider == .chatGPT { return try await loadChatGPTModels() }
        if selected.provider == .codex {
            guard codexConnected else { throw CodexError.disconnected }
            try await connectCodex()
            return catalogModels(for: selected).count
        }
        guard let account = selected.account else { throw ModelServiceError.configuration }
        let request = beginCatalogRequest(for: account)
        var phase: CatalogPhase = .failed
        defer { finishCatalogRequest(request, for: account, phase: phase) }
        try Task.checkCancellation()
        var key: String?
        if selected.provider != .laya && selected.provider != .local {
            if let candidate { key = try validatedKey(candidate) }
            else if selected.provider != .custom || keys.present(account) { key = try validatedKey(keys.read(account)) }
        }
        let ids: [String]
        do { ids = try await ModelCatalog.fetch(for: selected, key: key, send: send) }
        catch { try checkCatalogRequest(request, for: account); throw error }
        try checkCatalogRequest(request, for: account)
        if candidate != nil, let key {
            previewCatalogs[account] = (key, ids)
        } else {
            providerCatalogs[account] = ids
            discardCatalogPreview(for: account)
        }
        phase = .ready
        return ids.count
    }

    func discardCatalogPreview(for account: String) {
        invalidateCatalogRequest(for: account)
        if previewCatalogs[account] != nil { previewCatalogs.removeValue(forKey: account) }
    }

    private func beginCatalogRequest(for account: String) -> UUID {
        let request = UUID()
        // Replacing B with C keeps account waiters attached to the latest request.
        catalogRequests[account] = CatalogRequest(id: request, phase: .pending)
        return request
    }

    private func finishCatalogRequest(_ request: UUID, for account: String, phase: CatalogPhase) {
        guard catalogRequests[account]?.id == request,
              catalogRequests[account]?.phase == .pending else { return }
        catalogRequests[account]?.phase = phase == .failed && Task.isCancelled ? .cancelled : phase
        let waiters = catalogWaiters.removeValue(forKey: account) ?? [:]
        for waiter in waiters.values { waiter.resume() }
    }

    private func invalidateCatalogRequest(for account: String) {
        catalogRequests.removeValue(forKey: account)
        let waiters = catalogWaiters.removeValue(forKey: account) ?? [:]
        for waiter in waiters.values { waiter.resume(throwing: CancellationError()) }
    }

    private func cancelCatalogWaiter(_ id: UUID, for account: String) {
        let waiter = catalogWaiters[account]?.removeValue(forKey: id)
        if catalogWaiters[account]?.isEmpty == true { catalogWaiters.removeValue(forKey: account) }
        waiter?.resume(throwing: CancellationError())
    }

    private func waitForLatestCatalog(for account: String) async throws {
        try Task.checkCancellation()
        // Event-driven: if C starts before a woken job resumes, wait for C instead.
        while catalogRequests[account]?.phase == .pending {
            let id = UUID()
            try await withTaskCancellationHandler {
                try await withCheckedThrowingContinuation { (waiter: CheckedContinuation<Void, Error>) in
                    if Task.isCancelled { waiter.resume(throwing: CancellationError()) }
                    else if catalogRequests[account]?.phase == .pending {
                        catalogWaiters[account, default: [:]][id] = waiter
                    } else { waiter.resume() }
                }
            } onCancel: {
                Task { @MainActor [weak self] in self?.cancelCatalogWaiter(id, for: account) }
            }
            try Task.checkCancellation()
        }
    }

    private struct SupersededCatalog: Error {}

    private func checkCatalogPublication(_ request: UUID, for account: String) throws {
        try Task.checkCancellation()
        guard catalogRequests[account]?.id == request else { throw SupersededCatalog() }
    }

    private func checkCatalogRequest(_ request: UUID, for account: String) throws {
        do { try checkCatalogPublication(request, for: account) }
        catch is SupersededCatalog { throw CancellationError() }
    }

    func configure(_ role: ModelRole, route: ModelRoute) {
        guard ModelProvider.available(for: role).contains(route.provider) else { return }
        // Keep previously selected IDs even if the provider later removes them from its list.
        if let old = routes[role.rawValue], old != route, old.provider != .codex, old.provider != .chatGPT,
           let account = old.account, !old.modelID.isEmpty,
           savedModelChoices[account]?.contains(old.modelID) != true {
            savedModelChoices[account, default: []].append(old.modelID)
        }
        routes[role.rawValue] = route
        if let data = try? JSONEncoder().encode(routes) { defaults.set(data, forKey: "mykg.modelRoutes") }
    }

    func hasKey(_ selected: ModelRoute) -> Bool { selected.provider.usesAPIKey && (selected.account.map(keys.present) ?? false) }

    func hasKey(_ role: ModelRole) -> Bool { hasKey(route(role)) }

    func isConnected(_ selected: ModelRoute) -> Bool {
        if selected.provider == .chatGPT { return chatGPTProfile?.signedIn == true && chatGPTProfile?.sharing == true }
        if selected.provider == .codex { return codexConnected }
        if selected.provider == .local {
            guard let url = selected.customURL else { return false }
            return localTestModels[url.absoluteString] != nil
        }
        return hasKey(selected)
    }

    func isConfigured(_ role: ModelRole) -> Bool {
        let selected = route(role)
        guard selected.valid, isConnected(selected) else { return false }
        if selected.provider == .codex || selected.provider == .chatGPT, hasFetchedCatalog(for: selected) {
            return catalogModels(for: selected).contains(selected.modelID)
        }
        return true
    }

    func modelDisplayName(_ id: String, for route: ModelRoute) -> String {
        guard route.provider == .chatGPT,
              let name = chatGPTModels?.first(where: { $0.slug == id })?.display_name,
              !name.isEmpty else { return id }
        return name
    }

    private func syncChatGPTProfiles() {
        chatGPTProfiles = (try? chatGPTAuth.profiles()) ?? []
        let active = try? chatGPTAuth.activeProfile()
        if active?.id != chatGPTProfile?.id || active?.sharing != chatGPTProfile?.sharing ||
            active?.signedIn != chatGPTProfile?.signedIn { chatGPTModels = nil }
        chatGPTProfile = active
    }

    func connectChatGPT(profileID: String? = nil, requestSharing: Bool = false) async throws {
        chatGPTConnectionVersion += 1
        invalidateCatalogRequest(for: ModelProvider.chatGPT.rawValue)
        let version = chatGPTConnectionVersion
        do {
            try await chatGPTAuth.connect(profileID: profileID, requestSharing: requestSharing)
        } catch {
            syncChatGPTProfiles()
            throw error
        }
        try checkChatGPTVersion(version)
        syncChatGPTProfiles()
        chatGPTModels = nil
        if chatGPTProfile?.sharing == true { _ = try await loadChatGPTModels() }
    }

    func selectChatGPTProfile(_ id: String) async throws {
        try chatGPTAuth.selectProfile(id)
        chatGPTConnectionVersion += 1
        invalidateCatalogRequest(for: ModelProvider.chatGPT.rawValue)
        syncChatGPTProfiles()
        if chatGPTProfile?.sharing == true { _ = try await loadChatGPTModels() }
    }

    func disconnectChatGPT() async throws {
        guard let id = chatGPTProfile?.id else { return }
        chatGPTConnectionVersion += 1
        invalidateCatalogRequest(for: ModelProvider.chatGPT.rawValue)
        defer { syncChatGPTProfiles() }
        try await chatGPTAuth.disconnect(profileID: id)
    }

    private func checkChatGPTVersion(_ version: Int) throws {
        try Task.checkCancellation()
        guard version == chatGPTConnectionVersion else { throw CancellationError() }
    }

    private func chatGPTToken(version: Int) async throws -> String {
        guard let profile = chatGPTProfile, profile.signedIn else { throw ChatGPTPlanError.signIn }
        guard profile.sharing else { throw ChatGPTPlanError.permission }
        do {
            let token = try await chatGPTAuth.accessToken(for: profile.id)
            try checkChatGPTVersion(version)
            return token
        } catch {
            syncChatGPTProfiles()
            throw error
        }
    }

    private func loadChatGPTModels() async throws -> Int {
        do { return try await refreshChatGPTCatalog() }
        catch is SupersededCatalog { throw CancellationError() }
    }

    private func refreshChatGPTCatalog() async throws -> Int {
        let version = chatGPTConnectionVersion
        let account = ModelProvider.chatGPT.rawValue
        let request = beginCatalogRequest(for: account)
        var phase: CatalogPhase = .failed
        defer { finishCatalogRequest(request, for: account, phase: phase) }
        let models: [ChatGPTPlanModel]
        do {
            let token = try await chatGPTToken(version: version)
            models = try await ChatGPTPlan(session: session).models(token: token)
        } catch {
            try checkChatGPTVersion(version)
            try checkCatalogPublication(request, for: account)
            throw error
        }
        try checkChatGPTVersion(version)
        try checkCatalogPublication(request, for: account)
        chatGPTModels = models
        phase = models.isEmpty ? .empty : .ready
        guard !models.isEmpty else { throw ChatGPTPlanError.noModels }
        return models.count
    }

    func testChatGPT(model: String) async throws {
        try await testEcho { try await self.chatGPTReply(model: model, system: $0, user: $1) }
    }

    private func chatGPTReply(model: String, system: String, user: String) async throws -> String {
        let version = chatGPTConnectionVersion
        if chatGPTModels == nil {
            do { _ = try await refreshChatGPTCatalog() }
            catch is SupersededCatalog {
                try checkChatGPTVersion(version)
                try await waitForLatestCatalog(for: ModelProvider.chatGPT.rawValue)
            }
        }
        try checkChatGPTVersion(version)
        guard chatGPTModels?.contains(where: { $0.slug == model }) == true else { throw ChatGPTPlanError.unavailableModel }
        let token = try await chatGPTToken(version: version)
        let reply = try await ChatGPTPlan(session: session).reply(model: model, token: token, system: system, user: user)
        try checkChatGPTVersion(version)
        return reply
    }

    func connectCodex(allowSignIn: Bool = false) async throws {
        do { try await refreshCodexCatalog(allowSignIn: allowSignIn) }
        catch is SupersededCatalog { throw CancellationError() }
    }

    private func refreshCodexCatalog(allowSignIn: Bool = false) async throws {
        if allowSignIn {
            codexConnectionVersion += 1
            invalidateCatalogRequest(for: ModelProvider.codex.rawValue)
        }
        let version = codexConnectionVersion
        let account = ModelProvider.codex.rawValue
        let request = beginCatalogRequest(for: account)
        var phase: CatalogPhase = .failed
        defer { finishCatalogRequest(request, for: account, phase: phase) }
        let models: [String]
        do {
            models = try await codex.availableModels(allowSignIn: allowSignIn)
        } catch {
            try checkCatalogPublication(request, for: account)
            guard version == codexConnectionVersion else { throw CancellationError() }
            if let failure = error as? CodexError, failure == .loginRequired || failure == .missingCLI {
                disconnectCodex()
            }
            throw error
        }
        try checkCatalogPublication(request, for: account)
        guard version == codexConnectionVersion else { throw CancellationError() }
        guard let defaultModel = models.first else {
            finishCatalogRequest(request, for: account, phase: .empty)
            disconnectCodex()
            throw ModelServiceError.noCodexModels
        }
        providerCatalogs[account] = models
        codexConnected = true
        phase = .ready
        // The previous release delegated these roles to the CLI default.
        for role in ModelRole.allCases {
            let selected = route(role)
            if selected.provider == .codex && selected.modelID == Self.legacyCodexModel {
                configure(role, route: ModelRoute(provider: .codex, model: defaultModel))
            }
        }
    }

    func disconnectCodex() {
        codexConnectionVersion += 1
        invalidateCatalogRequest(for: ModelProvider.codex.rawValue)
        codexConnected = false
        providerCatalogs.removeValue(forKey: ModelProvider.codex.rawValue)
    }

    func testCodex(model: String) async throws {
        try await testEcho { try await self.codexReply(model: model, system: $0, user: $1) }
    }

    private func testEcho(_ replyTo: (String, String) async throws -> String) async throws {
        let expected = ["value": UUID().uuidString]
        let input = String(decoding: try JSONEncoder().encode(expected), as: UTF8.self)
        let reply = try await replyTo("Return the input JSON object exactly, with the same value.", input)
        guard (try? ModelJSON.decode([String: String].self, from: reply)) == expected else { throw ModelServiceError.response }
    }

    private func codexReply(model: String, system: String, user: String) async throws -> String {
        guard codexConnected else { throw CodexError.disconnected }
        let version = codexConnectionVersion
        if providerCatalogs[ModelProvider.codex.rawValue] == nil {
            do { try await refreshCodexCatalog() }
            catch is SupersededCatalog {
                try Task.checkCancellation()
                guard version == codexConnectionVersion, codexConnected else { throw CancellationError() }
                try await waitForLatestCatalog(for: ModelProvider.codex.rawValue)
            }
        }
        try Task.checkCancellation()
        guard version == codexConnectionVersion, codexConnected else { throw CancellationError() }
        let catalog = providerCatalogs[ModelProvider.codex.rawValue] ?? []
        let id = model == Self.legacyCodexModel ? catalog.first : model
        guard let id, catalog.contains(id) else { throw CodexError.modelUnavailable }
        do {
            let reply = try await codex.generate(model: id, system: system, user: user)
            guard version == codexConnectionVersion else { throw CancellationError() }
            return reply
        } catch let error as CodexError {
            if version == codexConnectionVersion, error == .loginRequired || error == .missingCLI { disconnectCodex() }
            throw error
        }
    }

    func connectLocal(_ selected: ModelRoute) async throws {
        guard selected.provider == .local, let url = selected.customURL else { throw ModelServiceError.configuration }
        try Task.checkCancellation()
        _ = try await generate(selected, key: nil, system: "Reply with OK.", user: "Connection test.")
        try Task.checkCancellation()
        localTestModels[url.absoluteString] = selected.modelID
    }

    func disconnectLocal(_ selected: ModelRoute) {
        guard selected.provider == .local, let url = selected.customURL, let account = selected.account else { return }
        discardCatalogPreview(for: account)
        localTestModels.removeValue(forKey: url.absoluteString)
        providerCatalogs.removeValue(forKey: account)
    }

    private func validatedKey(_ value: String) throws -> String {
        let key = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !key.isEmpty, key.rangeOfCharacter(from: .controlCharacters) == nil else { throw ModelServiceError.invalidKey }
        return key
    }

    /// A nil candidate checks the stored key without rewriting it.
    func verifyKey(_ candidate: String?, for role: ModelRole) async throws {
        try await verifyKey(candidate, for: route(role), assignedTo: role)
    }

    func verifyKey(_ candidate: String?, for selected: ModelRoute, assignedTo role: ModelRole? = nil) async throws {
        guard selected.provider.usesAPIKey, selected.provider == .laya || selected.valid,
              let account = selected.account else { throw ModelServiceError.configuration }
        let key = try validatedKey(candidate ?? keys.read(account))
        try Task.checkCancellation()
        if selected.provider == .laya {
            try await LayaJudge.verifyKey(key, send: send)
        } else {
            _ = try await generate(selected, key: key, system: "Reply with OK.", user: "Connection test.")
        }
        try Task.checkCancellation()
        if let role, route(role) != selected { throw ModelServiceError.configuration }
        if candidate != nil {
            try keys.store(key, for: account)
            if selected.provider != .laya {
                if savedModelChoices[account]?.contains(selected.modelID) != true {
                    savedModelChoices[account, default: []].append(selected.modelID)
                }
                let preview = previewCatalogs[account]
                providerCatalogs[account] = preview?.key == key ? preview?.models : nil
            }
            discardCatalogPreview(for: account)
            objectWillChange.send()
        }
    }

    func deleteKey(for role: ModelRole) throws {
        try deleteKey(for: route(role))
    }

    func deleteKey(for selected: ModelRoute) throws {
        guard selected.provider.usesAPIKey, let account = selected.account else { throw ModelServiceError.configuration }
        try keys.delete(account)
        if selected.provider != .laya { providerCatalogs[account] = nil }
        discardCatalogPreview(for: account)
        objectWillChange.send()
    }

    func request(_ role: ModelRole, system: String, user: String) async throws -> String {
        let selected = route(role)
        guard selected.valid, let account = selected.account else { throw ModelServiceError.configuration }
        if selected.provider == .chatGPT {
            return try await chatGPTReply(model: selected.modelID, system: system, user: user)
        }
        if selected.provider == .codex {
            return try await codexReply(model: selected.modelID, system: system, user: user)
        }
        if selected.provider == .local {
            guard isConnected(selected) else { throw ModelServiceError.localConnection }
            return try await generate(selected, key: nil, system: system, user: user)
        }
        return try await generate(selected, key: keys.read(account), system: system, user: user)
    }

    private func generate(_ selected: ModelRoute, key: String?, system: String, user: String) async throws -> String {
        let request = try selected.makeRequest(key: key, system: system, user: user)
        let (data, status) = try await send(request)
        return try selected.decode(data, status: status)
    }

    var usesLayaJudge: Bool { route(.review).provider == .laya }

    func testLayaModel(_ selected: ModelRoute) async throws {
        guard selected.provider == .laya, selected.valid, let account = selected.account else { throw ModelServiceError.configuration }
        let sample = AnswerPoint(statement: "하늘은 파랗다.", sourceID: "connection-test", quote: "하늘은 파랗다.")
        _ = try await LayaJudge.review([sample], key: keys.read(account), model: selected.modelID, send: send)
        try Task.checkCancellation()
        if savedModelChoices[account]?.contains(selected.modelID) != true {
            savedModelChoices[account, default: []].append(selected.modelID)
        }
    }

    func reviewWithLaya(_ points: [AnswerPoint]) async throws -> [AnswerPoint] {
        let selected = route(.review)
        guard selected.provider == .laya, let account = selected.account else { throw ModelServiceError.configuration }
        return try await LayaJudge.review(points, key: keys.read(account), model: selected.modelID, send: send)
    }

    private func send(_ request: URLRequest) async throws -> (Data, Int) {
        let data: Data
        let response: URLResponse
        do { (data, response) = try await session.data(for: request) }
        catch { try Task.checkCancellation(); throw ModelServiceError.network }
        guard let http = response as? HTTPURLResponse else { throw ModelServiceError.response }
        if http.statusCode == 400, request.url?.host == "generativelanguage.googleapis.com",
           let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
           let error = json["error"] as? [String: Any], let details = error["details"] as? [[String: Any]],
           details.contains(where: { $0["reason"] as? String == "API_KEY_INVALID" }) {
            throw ModelServiceError.http(401)
        }
        return (data, http.statusCode)
    }
}
