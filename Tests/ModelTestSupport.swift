import Foundation

// These doubles have test-only names and implement the production injection points.
// No keychain, auth file, browser, installed CLI or shared URLSession is used.
final class ModelTestKeys: ProviderKeyStore {
    var values: [String: String] = [:]
    var writes = 0
    func present(_ account: String) -> Bool { values[account] != nil }
    func read(_ account: String) throws -> String {
        guard let value = values[account] else { throw ModelServiceError.key }
        return value
    }
    func store(_ key: String, for account: String) throws { writes += 1; values[account] = key }
    func delete(_ account: String) throws { values[account] = nil }
}

@MainActor
final class ModelTestAuth: ChatGPTAuthenticating {
    func profiles() throws -> [ChatGPTProfile] { [] }
    func activeProfile() throws -> ChatGPTProfile? { nil }
    func connect(profileID: String?, requestSharing: Bool) async throws { throw ChatGPTAuthError.disconnected }
    func selectProfile(_ id: String) throws { throw ChatGPTAuthError.disconnected }
    func accessToken(for profileID: String) async throws -> String { throw ChatGPTAuthError.disconnected }
    func disconnect(profileID: String) async throws { throw ChatGPTAuthError.disconnected }
}

final class ModelTestDenyRequests: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() { fatalError("Unexpected model HTTP request: \(request.url?.absoluteString ?? "nil")") }
    override func stopLoading() {}
}

// Read-only lifecycle inspection: no production API or test-only product hooks.
@MainActor
enum ModelTestCatalogWaiters {
    static func count(_ settings: ModelSettings) -> Int {
        let value = Mirror(reflecting: settings).children.first { $0.label == "catalogWaiters" }?.value
        let waiters = value as? [String: [UUID: CheckedContinuation<Void, Error>]]
        return waiters?.values.reduce(0) { $0 + $1.count } ?? 0
    }

    static func observe(_ settings: ModelSettings, count: Int, completed: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while Self.count(settings) < count && !completed() {
            guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

@MainActor
final class ModelTestEnvironment {
    let root: URL
    let suite: String
    let defaults: UserDefaults
    let keys = ModelTestKeys()
    let auth = ModelTestAuth()
    let configuration: URLSessionConfiguration
    let codex: CodexCLI

    init(_ name: String, protocolClass: URLProtocol.Type = ModelTestDenyRequests.self) throws {
        precondition(!CommandLine.arguments.contains("--live") && !CommandLine.arguments.contains("--keychain"),
                     "Model checks only support synthetic dependencies")
        let id = UUID().uuidString
        root = FileManager.default.temporaryDirectory.appendingPathComponent("mykg-\(name)-\(id)", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        suite = "mykg.tests.\(name).\(id)"
        defaults = UserDefaults(suiteName: suite)!
        configuration = URLSessionConfiguration.ephemeral
        configuration.protocolClasses = [protocolClass]
        configuration.urlCache = nil
        configuration.urlCredentialStorage = nil
        configuration.httpCookieStorage = nil
        // A non-nil explicit path makes installedExecutable() consider only this URL.
        // Its absent parent also prevents an accidental executable appearing here.
        let missing = root.appendingPathComponent("disabled/codex")
        precondition(!FileManager.default.fileExists(atPath: missing.path))
        codex = CodexCLI(executable: missing)
        print("Isolated model fixture: \(root.path); defaults: \(suite); disabled Codex: \(missing.path)")
    }

    func cleanUp() {
        defaults.removePersistentDomain(forName: suite)
        try? FileManager.default.removeItem(at: root)
    }
}

// Responses are released explicitly, not by delays. Superseded requests remain
// alive so a delivered late response must be rejected by ModelSettings itself.
final class ModelTestCatalogGate: URLProtocol {
    private static let lock = NSLock()
    private static var pending: [ModelTestCatalogGate] = []
    private static var deliveredIDs: [Int] = []
    private var stopped = false
    private var finished = false

    static func reset() {
        lock.lock(); defer { lock.unlock() }
        precondition(pending.allSatisfy { $0.finished || $0.stopped }, "Unsettled synthetic requests")
        pending = []; deliveredIDs = []
    }
    static var delivered: [Int] { lock.lock(); defer { lock.unlock() }; return deliveredIDs }
    static var requestCount: Int { lock.lock(); defer { lock.unlock() }; return pending.count }
    static func waitForRequest(_ index: Int) async throws -> URLRequest {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while true {
            if let request = request(at: index) { return request }
            guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(5))
        }
    }
    private static func request(at index: Int) -> URLRequest? {
        lock.lock(); defer { lock.unlock() }
        return pending.indices.contains(index) ? pending[index].request : nil
    }
    static func finish(_ index: Int, body: String, status: Int = 200, offline: Bool = false) {
        lock.lock()
        precondition(pending.indices.contains(index), "Response without a synthetic request")
        let instance = pending[index]
        precondition(!instance.finished, "Synthetic response completed twice")
        instance.finished = true
        let stopped = instance.stopped
        if !stopped { deliveredIDs.append(index) }
        lock.unlock()
        // URLSession may detach the client of an explicitly cancelled task.
        // Old requests superseded by a new load are never cancelled by this gate.
        guard !stopped else { return }
        if offline { instance.client?.urlProtocol(instance, didFailWithError: URLError(.notConnectedToInternet)); return }
        let response = HTTPURLResponse(url: instance.request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        instance.client?.urlProtocol(instance, didReceive: response, cacheStoragePolicy: .notAllowed)
        instance.client?.urlProtocol(instance, didLoad: Data(body.utf8))
        instance.client?.urlProtocolDidFinishLoading(instance)
    }
    static func catalog(_ id: String) -> String { #"{"data":[{"id":""# + id + #""}]}"# }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let paths: [String: Set<String>] = [
            "catalog.fixture.invalid": ["/one/v1/models", "/two/v1/models", "/one/v1/chat/completions", "/two/v1/chat/completions"],
            "localhost": ["/v1/models", "/v1/chat/completions"],
            "api.laya.studio": ["/v1/models"],
            "api.openai.com": ["/v1/models", "/v1/responses"]
        ]
        guard let url = request.url, let host = url.host, paths[host]?.contains(url.path) == true,
              request.httpMethod == (url.path.hasSuffix("/models") ? "GET" : "POST") else {
            fatalError("Unexpected gated model endpoint: \(request)")
        }
        Self.lock.lock(); Self.pending.append(self); Self.lock.unlock()
    }
    override func stopLoading() { Self.lock.lock(); stopped = true; Self.lock.unlock() }
}
