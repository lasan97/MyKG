import AppKit
import CryptoKit
import Foundation
import Network
import Security

struct ChatGPTProfile: Identifiable, Equatable {
    let id: String
    let label: String
    let signedIn: Bool
    let sharing: Bool
}

@MainActor protocol ChatGPTAuthenticating {
    func profiles() throws -> [ChatGPTProfile]
    func activeProfile() throws -> ChatGPTProfile?
    func connect(profileID: String?, requestSharing: Bool) async throws
    func selectProfile(_ id: String) throws
    func accessToken(for profileID: String) async throws -> String
    func disconnect(profileID: String) async throws
}

protocol ChatGPTAuthVault {
    func read() throws -> Data?
    func write(_ data: Data) throws
}

typealias ChatGPTBrowser = @MainActor (@escaping (URL) -> URL) async throws -> (redirect: URL, callback: URL)

enum ChatGPTAuthError: LocalizedError {
    case storage, busy, browser, callback, timeout, denied, identity, disconnected, sharing, revocation
    case service(Int), network
    var errorDescription: String? {
        switch self {
        case .storage: return "ChatGPT 연결 정보를 저장하거나 읽을 수 없습니다. macOS 키체인을 확인하세요."
        case .busy: return "다른 ChatGPT 계정 작업이 진행 중입니다. 잠시 후 다시 시도하세요."
        case .browser: return "ChatGPT 로그인 페이지를 열 수 없습니다. 기본 브라우저를 확인하세요."
        case .callback: return "ChatGPT 로그인 응답을 확인할 수 없습니다. 로그인을 다시 시작하세요."
        case .timeout: return "ChatGPT 로그인 시간이 만료되었습니다. 다시 시도하세요."
        case .denied: return "ChatGPT 로그인이 승인되지 않았습니다."
        case .identity: return "OpenAI에서 받은 계정 정보를 확인할 수 없습니다. 다시 로그인하세요."
        case .disconnected: return "모델 설정에서 ChatGPT 계정으로 다시 로그인하세요."
        case .sharing: return "모델 설정에서 이 계정의 ChatGPT 요금제 사용을 허용하세요."
        case .revocation: return "이 Mac에서 로그아웃했습니다. 원격 세션 해제를 확인하지 못했습니다. ChatGPT 설정에서 앱 연결을 관리할 수 있습니다."
        case let .service(status): return "OpenAI 인증 요청이 실패했습니다 (HTTP \(status))."
        case .network: return "OpenAI 인증 서버에 연결할 수 없습니다. 네트워크 연결을 확인하세요."
        }
    }
}

private struct ChatGPTKeychain: ChatGPTAuthVault {
    private let item: [String: Any] = [
        kSecClass as String: kSecClassGenericPassword,
        kSecAttrService as String: "MyKG.ChatGPT",
        kSecAttrAccount as String: "OAuth registrations",
    ]
    func read() throws -> Data? {
        let query = item.merging([kSecReturnData as String: true]) { _, new in new }
        var value: CFTypeRef?
        let status = SecItemCopyMatching(query as CFDictionary, &value)
        if status == errSecItemNotFound { return nil }
        guard status == errSecSuccess, let data = value as? Data else { throw ChatGPTAuthError.storage }
        return data
    }
    func write(_ data: Data) throws {
        let value = [kSecValueData as String: data]
        var status = SecItemUpdate(item as CFDictionary, value as CFDictionary)
        if status == errSecItemNotFound {
            var new = item.merging(value) { _, new in new }
            new[kSecAttrAccessible as String] = kSecAttrAccessibleWhenUnlockedThisDeviceOnly
            status = SecItemAdd(new as CFDictionary, nil)
        }
        guard status == errSecSuccess else { throw ChatGPTAuthError.storage }
    }
}

// The advisory lock contains no credentials. It also serializes rotating-token grants
// if a second copy of MyKG is running. The kernel releases it on process termination.
private final class AuthLease {
    private let fd: Int32
    init() throws {
        let dir = try FileManager.default.url(for: .applicationSupportDirectory, in: .userDomainMask,
                                               appropriateFor: nil, create: true).appendingPathComponent("MyKG", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let opened = open(dir.appendingPathComponent("chatgpt-session.lock").path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard opened >= 0 else { throw ChatGPTAuthError.storage }
        guard flock(opened, LOCK_EX | LOCK_NB) == 0 else {
            let busy = errno == EWOULDBLOCK
            close(opened)
            throw busy ? ChatGPTAuthError.busy : ChatGPTAuthError.storage
        }
        fd = opened
    }
    deinit { close(fd) }
}

private final class AuthRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

private struct OIDCMetadata: Decodable {
    let issuer: String
    let authorization_endpoint, token_endpoint, jwks_uri, revocation_endpoint: URL

    func validate() throws {
        guard issuer == "https://auth.openai.com" else { throw ChatGPTAuthError.identity }
        for url in [authorization_endpoint, token_endpoint, jwks_uri, revocation_endpoint] {
            guard url.scheme == "https", url.host == "auth.openai.com", url.port == nil || url.port == 443,
                  url.user == nil, url.password == nil, url.query == nil, url.fragment == nil else {
                throw ChatGPTAuthError.identity
            }
        }
    }
}

private struct OAuthTokens: Decodable {
    let access_token, token_type, scope, refresh_token, id_token: String?
    let expires_in: Double?
}

private struct OAuthFailure: Error {
    let status: Int
    let code: String?
    var invalidRefresh: Bool {
        status >= 400 && status < 500 && ["invalid_grant", "invalid_refresh_token", "token_expired",
          "refresh_token_expired", "refresh_token_invalidated", "refresh_token_reused"].contains(code ?? "")
    }
}

private struct ChatGPTGrant: Codable {
    var access: String?
    var refresh: String?
    var idToken: String
    var scopes: Set<String>
    var expires: Date
}

private struct ChatGPTRegistration: Codable {
    var id: String
    var subject: String?
    var email: String?
    var grant: ChatGPTGrant?
    var version = UUID()

    var profile: ChatGPTProfile {
        ChatGPTProfile(id: id, label: (email ?? "ChatGPT 계정") + " · " + id.suffix(8),
                       signedIn: grant != nil,
                       sharing: grant?.access != nil && grant?.scopes.contains("chatgpt.tokens.use.direct") == true)
    }
}

private struct ChatGPTState: Codable {
    var host = "urn:uuid:" + UUID().uuidString.lowercased()
    var registrations: [String: ChatGPTRegistration] = [:]
    var active: String?
    // Changes only on account-management actions, so an in-flight refresh can finish safely.
    var selectionVersion = UUID()
}

private extension Data {
    var base64URL: String {
        base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
    init?(base64URL text: String) {
        let standard = text.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/")
        self.init(base64Encoded: standard + String(repeating: "=", count: (4 - standard.utf8.count % 4) % 4))
    }
}

@MainActor final class ChatGPTAuth: ChatGPTAuthenticating {
    private static let resource = "https://api.openai.com/v1"
    private static let scopes = "openid profile email offline_access resource.invoke chatgpt.tokens.use.direct"
    private let vault: any ChatGPTAuthVault
    private let send: (URLRequest) async throws -> (Data, HTTPURLResponse)
    private let authorize: ChatGPTBrowser
    private var metadata: OIDCMetadata?
    private var signingOut: Set<String> = []
    private var loginAttempt: UUID?
    private var refreshes: [String: Task<Void, Error>] = [:]

    convenience init() {
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.httpCookieStorage = nil
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 30
        let session = URLSession(configuration: config, delegate: AuthRedirectPolicy(), delegateQueue: nil)
        self.init(vault: ChatGPTKeychain(), send: { request in
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else { throw ChatGPTAuthError.network }
            return (data, http)
        }, authorize: { builder in try await ChatGPTLoopback().authorize(builder) })
    }

    init(vault: any ChatGPTAuthVault, send: @escaping (URLRequest) async throws -> (Data, HTTPURLResponse),
         authorize: @escaping ChatGPTBrowser) {
        self.vault = vault
        self.send = send
        self.authorize = authorize
    }

    private func state() throws -> ChatGPTState {
        guard let data = try vault.read() else { return ChatGPTState() }
        guard let saved = try? JSONDecoder().decode(ChatGPTState.self, from: data) else { throw ChatGPTAuthError.storage }
        return saved
    }

    private func save(_ state: ChatGPTState) throws { try vault.write(JSONEncoder().encode(state)) }

    private func lease() throws -> AuthLease? { try vault is ChatGPTKeychain ? AuthLease() : nil }

    private func acquireLease() async throws -> AuthLease? {
        while true {
            try Task.checkCancellation()
            do { return try lease() } catch ChatGPTAuthError.busy { try await Task.sleep(for: .milliseconds(80)) }
        }
    }

    private func update<T>(_ transform: (inout ChatGPTState) throws -> T) throws -> T {
        let lock = try lease()
        defer { withExtendedLifetime(lock) {} }
        var saved = try state()
        let result = try transform(&saved)
        try save(saved)
        return result
    }

    func profiles() throws -> [ChatGPTProfile] {
        try state().registrations.values.map(\.profile).sorted { $0.label < $1.label }
    }

    func activeProfile() throws -> ChatGPTProfile? {
        let saved = try state()
        return saved.active.flatMap { saved.registrations[$0]?.profile }
    }

    func selectProfile(_ id: String) throws {
        try update { saved in
            guard saved.registrations[id]?.grant != nil, !signingOut.contains(id) else { throw ChatGPTAuthError.disconnected }
            saved.active = id
            saved.selectionVersion = UUID()
        }
        loginAttempt = nil
    }

    func connect(profileID: String?, requestSharing: Bool) async throws {
        let attempt = UUID()
        loginAttempt = attempt
        defer { if loginAttempt == attempt { loginAttempt = nil } }
        // Persist the installation ID before opening the browser, even if consent is cancelled.
        let initial = try update { $0 }
        let previous = profileID.flatMap { initial.registrations[$0] }
        guard profileID == nil || previous != nil else { throw ChatGPTAuthError.disconnected }
        let discovery = try await discover()
        let verifier = try Self.random()
        let stateValue = try Self.random()
        let nonce = try Self.random()
        let challenge = Data(SHA256.hash(data: Data(verifier.utf8))).base64URL
        try Task.checkCancellation()
        guard loginAttempt == attempt else { throw CancellationError() }
        let result = try await authorize { redirect in
            var fields = ["client_id": previous?.id ?? "dynamic_agent_client", "ext_agent_host_id": initial.host,
                          "redirect_uri": redirect.absoluteString, "response_type": "code", "scope": Self.scopes,
                          "resource": Self.resource, "state": stateValue, "nonce": nonce, "code_challenge_method": "S256",
                          "code_challenge": challenge]
            if let previous {
                fields["id_token_hint"] = previous.grant?.idToken
                fields["login_hint"] = previous.email
                if requestSharing { fields["prompt"] = "consent" }
            } else { fields["agent_name_hint"] = "MyKG" }
            var url = URLComponents(url: discovery.authorization_endpoint, resolvingAgainstBaseURL: false)!
            url.percentEncodedQuery = Self.form(fields)
            return url.url!
        }
        try Task.checkCancellation()
        guard loginAttempt == attempt else { throw CancellationError() }
        let fields = try Self.callback(result.callback, redirect: result.redirect, state: stateValue)
        guard let code = fields["code"], !code.isEmpty,
              let id = fields["client_id"] ?? previous?.id, !id.isEmpty, id != "dynamic_agent_client",
              previous == nil || previous?.id == id else { throw ChatGPTAuthError.callback }
        // A code can expire after registration. Retain the issued ID to permit recovery,
        // keeping the new registration inactive until its identity has been verified.
        if previous == nil {
            try update { saved in
                guard saved.selectionVersion == initial.selectionVersion else { throw CancellationError() }
                if saved.registrations[id] == nil {
                    saved.registrations[id] = ChatGPTRegistration(id: id)
                }
            }
        }
        let tokens: OAuthTokens
        do {
            tokens = try await exchange(discovery, fields: ["grant_type": "authorization_code", "code": code,
                "client_id": id, "redirect_uri": result.redirect.absoluteString, "resource": Self.resource, "code_verifier": verifier])
        } catch let e as OAuthFailure { throw e.code == "invalid_grant" ? ChatGPTAuthError.callback : .service(e.status) }
        guard let idToken = tokens.id_token, !idToken.isEmpty else { throw ChatGPTAuthError.identity }
        let claims = try await identity(idToken, client: id, nonce: nonce, metadata: discovery, access: tokens.access_token)
        let grant = try Self.grant(from: tokens, idToken: idToken, prior: nil)
        try Task.checkCancellation()
        guard loginAttempt == attempt, !signingOut.contains(id) else { throw CancellationError() }
        try update { saved in
            guard saved.selectionVersion == initial.selectionVersion else { throw CancellationError() }
            guard var record = saved.registrations[id],
                  previous == nil || previous?.version == record.version,
                  record.subject == nil || record.subject == claims.sub else { throw ChatGPTAuthError.identity }
            record.subject = claims.sub
            record.email = claims.email_verified == true ? claims.email : nil
            record.grant = grant
            record.version = UUID()
            saved.registrations[id] = record
            saved.active = id
            saved.selectionVersion = UUID()
        }
    }

    private static func form(_ fields: [String: String]) -> String {
        let allowed = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")
        return fields.sorted { $0.key < $1.key }.map { key, value in
            key + "=" + value.addingPercentEncoding(withAllowedCharacters: allowed)!
        }.joined(separator: "&")
    }

    private static func callback(_ url: URL, redirect: URL, state: String) throws -> [String: String] {
        guard redirect.scheme == "http", redirect.host == "127.0.0.1", redirect.port != nil,
              redirect.path == "/auth/callback", let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              parts.scheme == "http", parts.host == redirect.host, parts.port == redirect.port,
              parts.percentEncodedPath == "/auth/callback", parts.user == nil, parts.password == nil,
              parts.fragment == nil else { throw ChatGPTAuthError.callback }
        var fields: [String: String] = [:]
        for item in parts.queryItems ?? [] {
            guard fields[item.name] == nil, let value = item.value else { throw ChatGPTAuthError.callback }
            fields[item.name] = value
        }
        guard fields["state"] == state else { throw ChatGPTAuthError.callback }
        if let error = fields["error"] { throw error == "access_denied" ? ChatGPTAuthError.denied : .callback }
        return fields
    }

    private static func random() throws -> String {
        var bytes = [UInt8](repeating: 0, count: 32)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else { throw ChatGPTAuthError.identity }
        return Data(bytes).base64URL
    }

    private func discover() async throws -> OIDCMetadata {
        if let metadata { return metadata }
        let url = URL(string: "https://auth.openai.com/.well-known/openid-configuration")!
        let discovered: OIDCMetadata = try await get(url)
        try discovered.validate()
        metadata = discovered
        return discovered
    }

    private func get<T: Decodable>(_ url: URL) async throws -> T {
        var req = URLRequest(url: url)
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, response) = try await send(req)
        guard response.statusCode == 200 else { throw ChatGPTAuthError.service(response.statusCode) }
        guard let value = try? JSONDecoder().decode(T.self, from: data) else { throw ChatGPTAuthError.identity }
        return value
    }

    private func post(_ url: URL, _ fields: [String: String]) async throws -> (Data, HTTPURLResponse) {
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.httpBody = Data(Self.form(fields).utf8)
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        return try await send(req)
    }

    private func exchange(_ metadata: OIDCMetadata, fields: [String: String]) async throws -> OAuthTokens {
        let (data, response) = try await post(metadata.token_endpoint, fields)
        guard response.statusCode == 200 else {
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let code = json?["error"] as? String ?? (json?["error"] as? [String: Any])?["code"] as? String
            throw OAuthFailure(status: response.statusCode, code: code)
        }
        guard let value = try? JSONDecoder().decode(OAuthTokens.self, from: data) else { throw ChatGPTAuthError.identity }
        return value
    }

    private static func grant(from tokens: OAuthTokens, idToken: String, prior: ChatGPTGrant?) throws -> ChatGPTGrant {
        let scopes = tokens.scope.map { Set($0.split(whereSeparator: \.isWhitespace).map(String.init)) } ?? prior?.scopes ?? []
        let access = tokens.access_token.flatMap { $0.isEmpty ? nil : $0 }
        if access != nil {
            guard tokens.token_type?.lowercased() == "bearer", let life = tokens.expires_in,
                  life.isFinite && life > 0 else { throw ChatGPTAuthError.identity }
        } else if scopes.contains("chatgpt.tokens.use.direct") { throw ChatGPTAuthError.identity }
        return ChatGPTGrant(access: access, refresh: tokens.refresh_token ?? prior?.refresh,
                            idToken: idToken, scopes: scopes, expires: Date().addingTimeInterval(tokens.expires_in ?? 0))
    }

    func accessToken(for id: String) async throws -> String {
        try Task.checkCancellation()
        let saved = try state()
        guard saved.active == id, let record = saved.registrations[id], let grant = record.grant,
              !signingOut.contains(id) else { throw ChatGPTAuthError.disconnected }
        guard record.profile.sharing, let access = grant.access else { throw ChatGPTAuthError.sharing }
        if grant.expires.timeIntervalSinceNow > 60 { return access }
        let task: Task<Void, Error>
        if let existing = refreshes[id] { task = existing }
        else {
            task = Task {
                defer { refreshes.removeValue(forKey: id) }
                try await refresh(id, version: record.version)
            }
            refreshes[id] = task
        }
        try await task.value
        try Task.checkCancellation()
        let renewed = try state()
        guard renewed.active == id, renewed.selectionVersion == saved.selectionVersion, !signingOut.contains(id),
              let current = renewed.registrations[id], current.version == record.version,
              let currentGrant = current.grant else { throw ChatGPTAuthError.disconnected }
        guard current.profile.sharing, let token = currentGrant.access else { throw ChatGPTAuthError.sharing }
        return token
    }

    private func refresh(_ id: String, version: UUID) async throws {
        let lock = try await acquireLease()
        defer { withExtendedLifetime(lock) {} }
        let saved = try state()
        guard let record = saved.registrations[id], record.version == version, let old = record.grant else {
            throw ChatGPTAuthError.disconnected
        }
        if old.expires.timeIntervalSinceNow > 60 { return }
        let tokens: OAuthTokens
        do {
            guard let renewable = old.refresh, !renewable.isEmpty else { throw OAuthFailure(status: 400, code: "invalid_grant") }
            let metadata = try await discover()
            tokens = try await exchange(metadata, fields: ["grant_type": "refresh_token", "client_id": id,
                "refresh_token": renewable, "resource": Self.resource])
        } catch let e as OAuthFailure {
            guard e.invalidRefresh else { throw ChatGPTAuthError.service(e.status) }
            var current = try state()
            if current.registrations[id]?.version == version {
                current.registrations[id]?.grant = nil
                current.registrations[id]?.version = UUID()
                try save(current)
            }
            throw ChatGPTAuthError.disconnected
        }
        // Keep the already validated ID token as a future login hint. Refresh only rotates the API credentials.
        let grant = try Self.grant(from: tokens, idToken: old.idToken, prior: old)
        var current = try state()
        guard current.registrations[id]?.version == version else { throw ChatGPTAuthError.disconnected }
        current.registrations[id]?.grant = grant
        try save(current)
    }

    func disconnect(profileID id: String) async throws {
        guard try state().active == id else { throw ChatGPTAuthError.disconnected }
        loginAttempt = nil
        guard signingOut.insert(id).inserted else { throw ChatGPTAuthError.busy }
        defer { signingOut.remove(id) }
        if let pending = refreshes[id] { _ = await pending.result }
        let lock = try await acquireLease()
        defer { withExtendedLifetime(lock) {} }
        let saved = try state()
        guard saved.active == id, let record = saved.registrations[id] else { throw ChatGPTAuthError.disconnected }
        var revoked = true
        if let token = record.grant?.refresh {
            revoked = false
            for attempt in 0..<2 {
                do {
                    let metadata = try await discover()
                    let (_, response) = try await post(metadata.revocation_endpoint,
                        ["token": token, "token_type_hint": "refresh_token", "client_id": id])
                    if response.statusCode == 200 { revoked = true; break }
                    if response.statusCode < 500 { break }
                } catch {}
                if attempt == 0 { try? await Task.sleep(for: .milliseconds(300)) }
            }
        }
        var current = try state()
        if current.registrations[id]?.version == record.version {
            current.registrations[id]?.grant = nil
            current.registrations[id]?.version = UUID()
            current.selectionVersion = UUID()
            try save(current)
        }
        if !revoked { throw ChatGPTAuthError.revocation }
    }
}

private struct JWTClaims: Decodable {
    let iss: String
    let sub: String
    let aud: [String]
    let azp, nonce, email, sid, at_hash: String?
    let email_verified: Bool?
    let exp, iat: Double
    let nbf: Double?

    enum CodingKeys: String, CodingKey { case iss, sub, aud, azp, nonce, email, sid, at_hash, email_verified, exp, iat, nbf }
    init(from decoder: Decoder) throws {
        let fields = try decoder.container(keyedBy: CodingKeys.self)
        iss = try fields.decode(String.self, forKey: .iss)
        sub = try fields.decode(String.self, forKey: .sub)
        aud = try (try? fields.decode([String].self, forKey: .aud)) ?? [fields.decode(String.self, forKey: .aud)]
        azp = try fields.decodeIfPresent(String.self, forKey: .azp)
        nonce = try fields.decodeIfPresent(String.self, forKey: .nonce)
        sid = try fields.decodeIfPresent(String.self, forKey: .sid)
        email = try fields.decodeIfPresent(String.self, forKey: .email)
        email_verified = try fields.decodeIfPresent(Bool.self, forKey: .email_verified)
        at_hash = try fields.decodeIfPresent(String.self, forKey: .at_hash)
        exp = try fields.decode(Double.self, forKey: .exp)
        iat = try fields.decode(Double.self, forKey: .iat)
        nbf = try fields.decodeIfPresent(Double.self, forKey: .nbf)
    }
}

private struct VerificationKeys: Decodable {
    struct RSAKey: Decodable {
        let kid, kty: String?
        let alg, use, n, e: String?
        let key_ops: [String]?

        // Security.framework imports RSA public keys in DER-encoded PKCS#1 format.
        func secKey() throws -> SecKey {
            guard kty == "RSA", let modulus = n.flatMap(Data.init(base64URL:)), (256...1024).contains(modulus.count),
                  let exponent = e.flatMap(Data.init(base64URL:)), (1...8).contains(exponent.count) else {
                throw ChatGPTAuthError.identity
            }
            func encoded(tag: UInt8, value: Data) -> Data {
                var length = value.count
                var bytes: [UInt8] = []
                if length < 128 { bytes = [UInt8(length)] }
                else {
                    while length > 0 { bytes.insert(UInt8(length & 255), at: 0); length >>= 8 }
                    bytes.insert(0x80 | UInt8(bytes.count), at: 0)
                }
                return Data([tag] + bytes) + value
            }
            func integer(_ bytes: Data) -> Data {
                let positive = bytes.drop(while: { $0 == 0 })
                let prefix = (positive.first ?? 0) >= 0x80 ? Data([0]) : Data()
                return encoded(tag: 0x02, value: prefix + positive)
            }
            let der = encoded(tag: 0x30, value: integer(modulus) + integer(exponent))
            let attrs = [kSecAttrKeyType: kSecAttrKeyTypeRSA, kSecAttrKeyClass: kSecAttrKeyClassPublic]
            guard let key = SecKeyCreateWithData(der as CFData, attrs as CFDictionary, nil),
                  SecKeyGetBlockSize(key) >= 256 else { throw ChatGPTAuthError.identity }
            return key
        }
    }
    let keys: [RSAKey]
}

private extension ChatGPTAuth {
    func identity(_ jwt: String, client: String, nonce: String, metadata: OIDCMetadata,
                  access: String?) async throws -> JWTClaims {
        struct Header: Decodable { let kid, alg: String; let crit: [String]?; let b64: Bool? }
        let fields = jwt.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        guard fields.count == 3, let headerData = Data(base64URL: fields[0]),
              let header = try? JSONDecoder().decode(Header.self, from: headerData),
              header.alg == "RS256", !header.kid.isEmpty, header.crit?.isEmpty != false, header.b64 != false,
              let signature = Data(base64URL: fields[2]), let payload = Data(base64URL: fields[1]) else {
            throw ChatGPTAuthError.identity
        }
        let keys: VerificationKeys = try await get(metadata.jwks_uri)
        let matches = keys.keys.filter { $0.kid == header.kid && $0.kty == "RSA" && ($0.alg == nil || $0.alg == "RS256") &&
            ($0.use == nil || $0.use == "sig") && ($0.key_ops?.contains("verify") != false) }
        guard matches.count == 1, let jwk = matches.first else { throw ChatGPTAuthError.identity }
        let key = try jwk.secKey()
        let input = Data((fields[0] + "." + fields[1]).utf8)
        guard SecKeyVerifySignature(key, .rsaSignatureMessagePKCS1v15SHA256, input as CFData, signature as CFData, nil),
              let claims = try? JSONDecoder().decode(JWTClaims.self, from: payload) else { throw ChatGPTAuthError.identity }
        let now = Date().timeIntervalSince1970
        guard claims.iss == metadata.issuer, claims.aud.contains(client),
              (claims.aud.count == 1 && claims.azp == nil) || claims.azp == client,
              claims.exp > now - 5, claims.iat <= now + 5, (claims.nbf ?? 0) <= now + 5,
              claims.sid?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != true,
              !claims.sub.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty, claims.nonce == nonce else {
            throw ChatGPTAuthError.identity
        }
        if let hash = claims.at_hash, let access {
            let digest = Data(SHA256.hash(data: Data(access.utf8)).prefix(16)).base64URL
            guard digest == hash else { throw ChatGPTAuthError.identity }
        }
        return claims
    }
}

// The browser returns only to an IPv4 loopback listener on an OS-assigned port.
// All listener state is confined to the main queue. The authorization code never appears in the response page.
@MainActor final class ChatGPTLoopback {
    private let openBrowser: (URL) -> Bool
    init(openBrowser: @escaping (URL) -> Bool = { NSWorkspace.shared.open($0) }) { self.openBrowser = openBrowser }

    private var listener: NWListener?
    private var connections: [ObjectIdentifier: NWConnection] = [:]
    private var completion: CheckedContinuation<(redirect: URL, callback: URL), Error>?
    private var timer: Task<Void, Never>?
    private var redirect: URL?
    private var expectedState: String?

    func authorize(_ builder: @escaping (URL) -> URL) async throws -> (redirect: URL, callback: URL) {
        let parameters = NWParameters.tcp
        parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
        let listener = try NWListener(using: parameters)
        self.listener = listener
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                completion = continuation
                guard !Task.isCancelled else { finish(.failure(CancellationError())); return }
                timer = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(300)) } catch { return }
                    self?.finish(.failure(ChatGPTAuthError.timeout))
                }
                listener.stateUpdateHandler = { [weak self, weak listener] state in
                    MainActor.assumeIsolated { [weak self] in
                        guard let self, completion != nil else { return }
                        switch state {
                        case .ready:
                            guard redirect == nil, let port = listener?.port,
                                  let url = URL(string: "http://127.0.0.1:\(port.rawValue)/auth/callback") else {
                                finish(.failure(ChatGPTAuthError.browser)); return
                            }
                            redirect = url
                            let login = builder(url)
                            expectedState = URLComponents(url: login, resolvingAgainstBaseURL: false)?
                                .queryItems?.first(where: { $0.name == "state" })?.value
                            if !openBrowser(login) { finish(.failure(ChatGPTAuthError.browser)) }
                        case .failed: finish(.failure(ChatGPTAuthError.browser))
                        default: break
                        }
                    }
                }
                listener.newConnectionHandler = { [weak self] connection in
                    MainActor.assumeIsolated { [weak self] in
                        guard let self, completion != nil, connections.count < 8 else { connection.cancel(); return }
                        connections[ObjectIdentifier(connection)] = connection
                        connection.start(queue: .main)
                        read(connection, previous: Data())
                    }
                }
                listener.start(queue: .main)
            }
        } onCancel: {
            Task { @MainActor in self.finish(.failure(CancellationError())) }
        }
    }

    private func finish(_ result: Result<(redirect: URL, callback: URL), Error>) {
        guard let continuation = completion else { return }
        completion = nil
        timer?.cancel()
        timer = nil
        listener?.cancel()
        listener = nil
        for connection in connections.values { connection.cancel() }
        connections.removeAll()
        continuation.resume(with: result)
    }

    private func read(_ connection: NWConnection, previous: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 8192) { [weak self] chunk, _, complete, error in
            MainActor.assumeIsolated { [weak self] in
                guard let self else { connection.cancel(); return }
                let data = previous + (chunk ?? Data())
                if data.count <= 16384, data.range(of: Data([13, 10, 13, 10])) == nil, !complete, error == nil {
                    read(connection, previous: data)
                    return
                }
                connections.removeValue(forKey: ObjectIdentifier(connection))
                guard completion != nil, let redirect, data.count <= 16384, let raw = String(data: data, encoding: .utf8),
                      let url = callbackURL(raw, redirect: redirect) else {
                    respond(connection, valid: false)
                    return
                }
                respond(connection, valid: true)
                finish(.success((redirect, url)))
            }
        }
    }

    private func callbackURL(_ request: String, redirect: URL) -> URL? {
        let lines = request.components(separatedBy: "\r\n")
        let requestLine = lines[0].split(separator: " ")
        let hosts = lines.dropFirst().prefix(while: { !$0.isEmpty }).compactMap { field -> String? in
            let pair = field.split(separator: ":", maxSplits: 1)
            return pair.count == 2 && pair[0].lowercased() == "host" ?
                pair[1].trimmingCharacters(in: .whitespaces) : nil
        }
        guard requestLine.count == 3, requestLine[0] == "GET", requestLine[1].hasPrefix("/auth/callback?"),
              hosts == ["127.0.0.1:\(redirect.port!)"], let url = URL(string: String(requestLine[1]), relativeTo: redirect)?.absoluteURL,
              let state = expectedState, let items = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems,
              items.filter({ $0.name == "state" }).count == 1, items.first(where: { $0.name == "state" })?.value == state else {
            return nil
        }
        return url
    }

    private func respond(_ connection: NWConnection, valid: Bool) {
        let body = valid ? "MyKG에서 로그인 결과를 확인하세요. 이 창을 닫아도 됩니다." : "이 로그인 요청을 확인할 수 없습니다."
        let status = valid ? "200 OK" : "400 Bad Request"
        let response = "HTTP/1.1 \(status)\r\nContent-Type: text/plain; charset=utf-8\r\nCache-Control: no-store\r\n" +
            "Referrer-Policy: no-referrer\r\nConnection: close\r\nContent-Length: \(body.utf8.count)\r\n\r\n" + body
        connection.send(content: Data(response.utf8), completion: .contentProcessed { _ in connection.cancel() })
    }
}
