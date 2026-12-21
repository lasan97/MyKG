import Foundation

private final class TestServer: URLProtocol {
    static var status = 200
    static var reply: String?
    static var pages: [String: String] = [:]
    static var requests = [URLRequest]()
    static var offline = false
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let endpoints: [String: Set<String>] = [
            "api.openai.com": ["/v1/models", "/v1/chat/completions"],
            "api.anthropic.com": ["/v1/models", "/v1/messages"],
            "generativelanguage.googleapis.com": ["/v1beta/models", "/v1beta/models/test-model:generateContent"],
            "api.laya.studio": ["/v1/models", "/v1/usage", "/v1/systemone"],
            "fixture.invalid": ["/completions", "/team-a/v1/models"],
            "example.invalid": ["/v1/chat/completions"],
            "localhost": ["/v1/models", "/v1/chat/completions"],
            "127.0.0.1": ["/v1/chat/completions"]
        ]
        guard let url = request.url, let host = url.host,
              endpoints[host]?.contains(url.path) == true,
              request.httpMethod == (url.path.hasSuffix("/models") || url.path == "/v1/usage" ? "GET" : "POST")
        else { fatalError("Unexpected synthetic endpoint: \(request)") }
        Self.requests.append(request)
        if Self.offline {
            client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
            return
        }
        guard let body = Self.reply else { fatalError("No synthetic response configured") }
        let response = HTTPURLResponse(url: request.url!, statusCode: Self.status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        let cursor = query.first { ["pageToken", "after_id"].contains($0.name) }?.value ?? ""
        client?.urlProtocol(self, didLoad: Data((Self.pages[cursor] ?? body).utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@main
enum ConnectionChecks {
    @MainActor static func main() async throws {
        let fixture = try ModelTestEnvironment("connection", protocolClass: TestServer.self)
        defer { fixture.cleanUp() }
        let defaults = fixture.defaults
        let keys = fixture.keys
        let settings = ModelSettings(defaults: defaults, keys: keys, configuration: fixture.configuration,
                                     codex: fixture.codex, chatGPTAuth: fixture.auth)
        try await checkCatalogOwnership()
        try await checkProviderFirstSetup()
        try await checkLocalModels()
        precondition(!settings.autoInterpret, "New installations should ask when interpretation is ambiguous")
        settings.autoInterpret = true
        let reopened = ModelSettings(defaults: defaults, keys: keys, configuration: fixture.configuration,
                                     codex: fixture.codex, chatGPTAuth: fixture.auth)
        precondition(reopened.autoInterpret, "Automatic interpretation should survive reopening the app")
        reopened.autoInterpret = false
        precondition(!ModelSettings(defaults: defaults, keys: keys, configuration: fixture.configuration,
                                     codex: fixture.codex, chatGPTAuth: fixture.auth).autoInterpret)
        try await checkSharedSettings(settings, defaults: defaults, keys: keys, fixture: fixture)
        try await checkCatalogs(settings, defaults: defaults, keys: keys, fixture: fixture)
        for provider in ModelProvider.allCases where provider.usesAPIKey {
            let role: ModelRole = provider == .laya ? .review : .answer
            let route = ModelRoute(provider: provider, model: "test-model", endpoint: "https://fixture.invalid/completions")
            settings.configure(role, route: route)
            let account = route.account!
            let before = keys.writes
            switch provider {
            case .local, .codex, .chatGPT: fatalError("This provider does not use API keys")
            case .openAI, .custom: TestServer.reply = #"{"choices":[{"message":{"content":"OK"}}]}"#
            case .anthropic: TestServer.reply = #"{"content":[{"type":"text","text":"OK"}]}"#
            case .gemini: TestServer.reply = #"{"candidates":[{"content":{"parts":[{"text":"OK"}]}}]}"#
            case .laya: TestServer.reply = #"{"balance":0}"#
            }
            TestServer.status = 200
            try await settings.verifyKey("  synthetic  ", for: role)
            precondition(keys.values[account] == "synthetic" && keys.writes == before + 1)
            let request = TestServer.requests.last!
            let header = provider == .anthropic ? "x-api-key" : provider == .gemini ? "x-goog-api-key" : "Authorization"
            precondition(request.value(forHTTPHeaderField: header)?.contains("synthetic") == true)
            try await settings.verifyKey(nil, for: role)
            precondition(keys.writes == before + 1)
            for status in [400, 401, 402, 403, 404, 409, 429, 503, 200] {
                TestServer.status = status
                TestServer.reply = #"{"error":"candidate-key"}"#
                do {
                    try await settings.verifyKey("candidate-key", for: role)
                    fatalError("Failed validation overwrote a stored key")
                } catch {
                    precondition(!error.localizedDescription.contains("candidate-key"))
                    precondition(keys.values[account] == "synthetic" && keys.writes == before + 1)
                }
            }
        }
        let before = TestServer.requests.count
        do { try await settings.verifyKey(" \n ", for: .review); fatalError("Empty key accepted") }
        catch { precondition(TestServer.requests.count == before) }
        let cancelled = Task { try await settings.verifyKey("replacement", for: .review) }
        cancelled.cancel()
        do { try await cancelled.value; fatalError("Cancelled verification succeeded") }
        catch is CancellationError { precondition(TestServer.requests.count == before) }
        settings.configure(.answer, route: ModelRoute(provider: .gemini, model: "test-model"))
        TestServer.status = 400
        TestServer.reply = #"{"error":{"details":[{"reason":"API_KEY_INVALID"}]}}"#
        do { try await settings.verifyKey("replacement", for: .answer); fatalError("Invalid Gemini key accepted") }
        catch ModelServiceError.http(401) { precondition(keys.values["Gemini"] == "synthetic") }
        TestServer.offline = true
        do { try await settings.verifyKey("replacement", for: .review); fatalError("Offline validation succeeded") }
        catch ModelServiceError.network { precondition(keys.values["Laya Studio"] == "synthetic") }
        print("공급자 5종의 새 키 검증·저장된 키 재확인·실패 시 기존 키 보존 통과")
    }

    @MainActor private static func checkCatalogOwnership() async throws {
        var failures: [String] = []
        func expect(_ value: Bool, _ label: String) {
            FileHandle.standardOutput.write(Data("Catalog ownership: \(label) = \(value)\n".utf8))
            if !value { failures.append(label) }
        }
        func outcome(_ task: Task<Int, Error>) async -> String {
            do { _ = try await task.value; return "success" }
            catch is CancellationError { return "cancelled" }
            catch { return "failed" }
        }
        func make(_ fixture: ModelTestEnvironment) -> ModelSettings {
            ModelSettings(defaults: fixture.defaults, keys: fixture.keys, configuration: fixture.configuration,
                          codex: fixture.codex, chatGPTAuth: fixture.auth)
        }
        let one = ModelRoute(provider: .custom, model: "selected-one", endpoint: "https://catalog.fixture.invalid/one/v1/chat/completions")
        let two = ModelRoute(provider: .custom, model: "selected-two", endpoint: "https://catalog.fixture.invalid/two/v1/chat/completions")
        do {
            let f = try ModelTestEnvironment("catalog-order", protocolClass: ModelTestCatalogGate.self)
            defer { f.cleanUp() }
            ModelTestCatalogGate.reset()
            try f.keys.store("one-key", for: one.account!); try f.keys.store("two-key", for: two.account!)
            let m = make(f)
            m.configure(.answer, route: one); m.configure(.extraction, route: two)
            let a = Task { try await m.loadModels(for: one, candidate: nil) }
            _ = try await ModelTestCatalogGate.waitForRequest(0)
            let b = Task { try await m.loadModels(for: one, candidate: nil) }
            _ = try await ModelTestCatalogGate.waitForRequest(1)
            let independent = Task { try await m.loadModels(for: two, candidate: nil) }
            _ = try await ModelTestCatalogGate.waitForRequest(2)
            m.configure(.answer, route: two)
            ModelTestCatalogGate.finish(1, body: ModelTestCatalogGate.catalog("new-list"))
            expect(await outcome(b) == "success", "B completes successfully")
            ModelTestCatalogGate.finish(2, body: ModelTestCatalogGate.catalog("independent-list"))
            expect(await outcome(independent) == "success", "different account is independent")
            ModelTestCatalogGate.finish(0, body: ModelTestCatalogGate.catalog("old-list"))
            expect(await outcome(a) == "cancelled", "late A explicitly discarded")
            expect(!a.isCancelled && ModelTestCatalogGate.delivered == [1, 2, 0], "late A actually delivered without task cancellation")
            for settings in [m, make(f)] {
                expect(settings.catalogModels(for: one) == ["new-list"] && settings.hasFetchedCatalog(for: one), "latest published and reopened catalog")
                expect(settings.catalogModels(for: two) == ["independent-list"] && settings.isConnected(two), "independent catalog and connection preserved")
                expect(settings.route(.answer) == two && settings.route(.extraction) == two, "role switch is not overwritten by catalog")
            }
            expect(f.keys.writes == 2, "catalog never writes credentials")
        }
        for route in [one, ModelRoute(provider: .local, model: "local", endpoint: "http://localhost:11434/v1"),
                      ModelRoute(provider: .laya, model: "multilingual")] {
            let f = try ModelTestEnvironment("catalog-disconnect", protocolClass: ModelTestCatalogGate.self)
            defer { f.cleanUp() }
            ModelTestCatalogGate.reset()
            if route.provider.usesAPIKey { try f.keys.store("stored", for: route.account!) }
            let m = make(f)
            let a = Task { try await m.loadModels(for: route, candidate: nil) }
            _ = try await ModelTestCatalogGate.waitForRequest(0)
            if route.provider == .local { m.disconnectLocal(route) } else { try m.deleteKey(for: route) }
            let disconnected = m.catalogModels(for: route)
            ModelTestCatalogGate.finish(0, body: ModelTestCatalogGate.catalog("after-disconnect"))
            expect(await outcome(a) == "cancelled", "\(route.provider) disconnect discards pending load")
            expect(ModelTestCatalogGate.delivered == [0] && !a.isCancelled, "\(route.provider) late disconnect response delivered")
            for settings in [m, make(f)] {
                expect(!settings.isConnected(route) && !settings.hasFetchedCatalog(for: route) && settings.catalogModels(for: route) == disconnected,
                       "\(route.provider) disconnect not resurrected in memory/defaults")
            }
            let retry = Task { try await m.loadModels(for: route, candidate: nil) }
            _ = try await ModelTestCatalogGate.waitForRequest(1)
            ModelTestCatalogGate.finish(1, body: ModelTestCatalogGate.catalog("explicit-retry"))
            expect(await outcome(retry) == "success" && m.catalogModels(for: route) == ["explicit-retry"] && !m.isConnected(route),
                   "\(route.provider) explicit unconnected lookup remains supported")
        }
        // The latest failure/cancellation is still an ownership boundary.
        for ending in ["401", "offline", "empty", "cancel", "invalid-key", "late-failure"] {
            let f = try ModelTestEnvironment("catalog-failure", protocolClass: ModelTestCatalogGate.self)
            defer { f.cleanUp() }
            ModelTestCatalogGate.reset()
            try f.keys.store("preserved", for: one.account!)
            f.defaults.set([one.account!: ["stable"]], forKey: "mykg.providerCatalogs")
            let m = make(f), routes = ModelRole.allCases.map(make(f).route)
            let a = Task { try await m.loadModels(for: one, candidate: nil) }
            _ = try await ModelTestCatalogGate.waitForRequest(0)
            let b = Task { try await m.loadModels(for: one, candidate: ending == "invalid-key" ? " " : nil) }
            if ending != "invalid-key" {
                _ = try await ModelTestCatalogGate.waitForRequest(1)
                if ending == "cancel" { b.cancel() }
                else {
                    ModelTestCatalogGate.finish(1, body: ending == "empty" ? #"{"data":[]}"# : ModelTestCatalogGate.catalog("latest"),
                                                status: ending == "401" ? 401 : 200, offline: ending == "offline")
                }
            }
            let latest = await outcome(b)
            expect(latest == (ending == "late-failure" ? "success" : ending == "cancel" ? "cancelled" : "failed"), "latest \(ending) outcome")
            ModelTestCatalogGate.finish(0, body: ModelTestCatalogGate.catalog("obsolete"), status: ending == "late-failure" ? 503 : 200)
            expect(await outcome(a) == "cancelled" && ModelTestCatalogGate.delivered.contains(0), "old result discarded after \(ending), actually delivered")
            for settings in [m, make(f)] {
                expect(settings.catalogModels(for: one) == [ending == "late-failure" ? "latest" : "stable"] && settings.isConnected(one),
                       "\(ending) preserves intended catalog and connection")
                expect(ModelRole.allCases.map(settings.route) == routes, "\(ending) preserves role routes")
            }
            expect(f.keys.values[one.account!] == "preserved" && f.keys.writes == 1, "\(ending) preserves stored key")
        }
        do {
            let f = try ModelTestEnvironment("catalog-preview", protocolClass: ModelTestCatalogGate.self)
            defer { f.cleanUp() }
            ModelTestCatalogGate.reset()
            try f.keys.store("stored", for: one.account!)
            f.defaults.set([one.account!: ["stored-list"]], forKey: "mykg.providerCatalogs")
            let m = make(f)
            let a = Task { try await m.loadModels(for: one, candidate: "candidate-a") }
            _ = try await ModelTestCatalogGate.waitForRequest(0)
            let b = Task { try await m.loadModels(for: one, candidate: "candidate-b") }
            let request = try await ModelTestCatalogGate.waitForRequest(1)
            expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer candidate-b", "preview uses candidate key")
            ModelTestCatalogGate.finish(1, body: ModelTestCatalogGate.catalog("preview-b"))
            expect(await outcome(b) == "success", "latest preview succeeds")
            ModelTestCatalogGate.finish(0, body: ModelTestCatalogGate.catalog("preview-a"))
            expect(await outcome(a) == "cancelled" && m.catalogModels(for: one) == ["preview-b"], "old preview cannot replace new preview")
            expect(make(f).catalogModels(for: one) == ["stored-list"] && f.keys.values[one.account!] == "stored", "preview is not persisted or stored as a key")
            let verify = Task { try await m.verifyKey("candidate-b", for: one) }
            _ = try await ModelTestCatalogGate.waitForRequest(2)
            ModelTestCatalogGate.finish(2, body: #"{"choices":[{"message":{"content":"OK"}}]}"#)
            try await verify.value
            expect(make(f).catalogModels(for: one) == ["preview-b"] && f.keys.values[one.account!] == "candidate-b", "matching verified preview is committed")
            let pending = Task { try await m.loadModels(for: one, candidate: "discarded") }
            _ = try await ModelTestCatalogGate.waitForRequest(3)
            m.discardCatalogPreview(for: one.account!)
            ModelTestCatalogGate.finish(3, body: ModelTestCatalogGate.catalog("discarded-preview"))
            expect(await outcome(pending) == "cancelled" && m.catalogModels(for: one) == ["preview-b"], "discard invalidates even a not-yet-published preview")
            let oldKey = Task { try await m.loadModels(for: one, candidate: nil) }
            _ = try await ModelTestCatalogGate.waitForRequest(4)
            let replacement = Task { try await m.verifyKey("replacement", for: one) }
            _ = try await ModelTestCatalogGate.waitForRequest(5)
            ModelTestCatalogGate.finish(5, body: #"{"choices":[{"message":{"content":"OK"}}]}"#)
            try await replacement.value
            ModelTestCatalogGate.finish(4, body: ModelTestCatalogGate.catalog("old-account-list"))
            expect(await outcome(oldKey) == "cancelled" && !m.hasFetchedCatalog(for: one), "key replacement invalidates old catalog load")
            expect(!make(f).hasFetchedCatalog(for: one) && f.keys.values[one.account!] == "replacement", "old account catalog is not persisted under new key")
        }
        precondition(failures.isEmpty, "Catalog ownership failures: " + failures.joined(separator: "; "))
    }

    @MainActor private static func checkLocalModels() async throws {
        let fixture = try ModelTestEnvironment("local-models", protocolClass: TestServer.self)
        defer { fixture.cleanUp() }
        let defaults = fixture.defaults
        let keys = fixture.keys
        let settings = ModelSettings(defaults: defaults, keys: keys, configuration: fixture.configuration,
                                     codex: fixture.codex, chatGPTAuth: fixture.auth)
        var local = ModelRoute(provider: .local, model: "fixture:latest", endpoint: "http://localhost:11434/v1/")
        let second = ModelRoute(provider: .local, model: "second", endpoint: "http://127.0.0.1:1234")
        precondition(local.customURL?.absoluteString == "http://localhost:11434/v1/chat/completions")
        precondition(second.customURL?.absoluteString == "http://127.0.0.1:1234/v1/chat/completions")
        precondition(ModelRoute(provider: .local, model: "v6", endpoint: "http://[::1]:1234/v1").valid)
        for address in ["http://remote.example/v1", "http://localhost.example/v1", "http://localhost@remote.example/v1", "http://localhost/v1?key=secret"] {
            precondition(!ModelRoute(provider: .local, model: "fixture", endpoint: address).valid)
        }
        TestServer.reply = #"{"data":[{"id":"fixture:latest"}]}"#
        try await settings.loadModels(for: local, candidate: nil)
        precondition(TestServer.requests.last?.url?.absoluteString == "http://localhost:11434/v1/models")
        precondition(!settings.isConnected(local) && settings.modelChoices(for: second).isEmpty)
        TestServer.reply = #"{"choices":[{"message":{"content":"OK"}}]}"#
        try await settings.connectLocal(local)
        try await settings.connectLocal(second)
        for role in ModelRole.allCases {
            precondition(settings.connectedRoutes(for: role).contains { $0.account == local.account })
            settings.configure(role, route: local)
            precondition(settings.isConfigured(role))
            let text = try await settings.request(role, system: "setup", user: "hello")
            precondition(text == "OK")
            let request = TestServer.requests.last!
            precondition(request.httpMethod == "POST" && request.url == local.customURL)
            precondition(request.value(forHTTPHeaderField: "Authorization") == nil)
        }
        let reopened = ModelSettings(defaults: defaults, keys: keys, configuration: fixture.configuration,
                                     codex: fixture.codex, chatGPTAuth: fixture.auth)
        precondition(reopened.isConfigured(.answer) && keys.values.isEmpty && keys.writes == 0)
        TestServer.status = 404
        local.model = "unavailable"
        do { try await reopened.connectLocal(local); fatalError("Unavailable model registered") }
        catch ModelServiceError.http(404) {}
        TestServer.status = 200
        precondition(!reopened.modelChoices(for: local).contains("unavailable"))
        reopened.disconnectLocal(local)
        precondition(!reopened.isConfigured(.answer) && reopened.isConnected(second))
        let before = TestServer.requests.count
        do { _ = try await reopened.request(.answer, system: "", user: ""); fatalError("Disconnected server called") }
        catch { precondition(TestServer.requests.count == before) }
        print("로컬 서버의 키 없는 목록·연결·세 용도 생성·재시작과 연결 해제 검증 통과")
    }

    @MainActor private static func checkProviderFirstSetup() async throws {
        let fixture = try ModelTestEnvironment("provider-first", protocolClass: TestServer.self)
        defer { fixture.cleanUp() }
        let defaults = fixture.defaults
        let keys = fixture.keys
        let settings = ModelSettings(defaults: defaults, keys: keys, configuration: fixture.configuration,
                                     codex: fixture.codex, chatGPTAuth: fixture.auth)
        let original = ModelRole.allCases.map(settings.route)
        precondition(Set(settings.connectionRoutes.map(\.provider)) == [.openAI, .chatGPT, .codex, .anthropic, .gemini, .laya])
        let openAI = settings.connectionRoutes.filter { $0.provider.openAIConnectionMethod != nil }
        precondition(openAI.map(\.provider) == [.openAI, .chatGPT, .codex])
        precondition(openAI.compactMap { $0.provider.openAIConnectionMethod } == ["API 키", "ChatGPT 로그인", "Codex CLI"])
        precondition(settings.connectedRoutes(for: .answer).isEmpty)

        let laya = settings.connectionRoutes.first { $0.provider == .laya }!
        TestServer.reply = #"{"data":[{"id":"multilingual"}]}"#
        try await settings.loadModels(for: laya, candidate: nil)
        precondition(settings.catalogModels(for: laya) == ["multilingual"] && !settings.hasKey(laya))
        TestServer.reply = #"{"balance":0}"#
        let beforeVerify = TestServer.requests.count
        try await settings.verifyKey("judge", for: laya)
        let checks = TestServer.requests.dropFirst(beforeVerify)
        precondition(checks.count == 1 && checks.first?.url?.path == "/v1/usage" && checks.first?.httpMethod == "GET")
        precondition(checks.first?.value(forHTTPHeaderField: "Authorization") == "Bearer judge" && checks.first?.httpBody == nil)
        precondition(settings.connectedRoutes(for: .review).map(\.provider) == [.laya])
        precondition(settings.connectedRoutes(for: .answer).isEmpty && settings.connectedRoutes(for: .extraction).isEmpty)

        TestServer.status = 409
        TestServer.reply = #"{"error":{"code":"fixture_conflict","message":"private note and judge"}}"#
        let point = AnswerPoint(statement: "claim", sourceID: "fixture", quote: "evidence")
        do { _ = try await settings.reviewWithLaya([point]); fatalError("409 accepted as a decision") }
        catch {
            let message = error.localizedDescription
            precondition(message.contains("409") && message.contains("fixture_conflict") && message.contains("판단"))
            precondition(!message.contains("judge") && !message.contains("private note"))
            precondition(TestServer.requests.last?.url?.path == "/v1/systemone" && settings.isConnected(laya))
        }
        do { try await settings.verifyKey("replacement", for: laya); fatalError("409 accepted as a verified key") }
        catch {
            precondition(error.localizedDescription.contains("키 확인") && error.localizedDescription.contains("fixture_conflict"))
            precondition(keys.values[laya.account!] == "judge")
        }
        for reply in ["<html>Conflict</html>", #"{"error":{"code":"lsk_live_private"}}"#, #"{"error":{"code":"replacement"}}"#] {
            TestServer.reply = reply
            do { try await settings.verifyKey("replacement", for: laya); fatalError("Conflict accepted") }
            catch {
                let message = error.localizedDescription
                precondition(message.contains("409") && !message.contains("replacement") && !message.contains("lsk_live") && !message.contains("<html>"))
            }
        }
        TestServer.status = 200
        TestServer.reply = #"{"answers":{"support":{"type":"choice","choice":"supported"}}}"#
        let beforeTest = TestServer.requests.count
        try await settings.testLayaModel(laya)
        let decisions = TestServer.requests.dropFirst(beforeTest)
        precondition(decisions.count == 1 && decisions.first?.url?.path == "/v1/systemone" && decisions.first?.httpMethod == "POST")
        precondition(decisions.first?.value(forHTTPHeaderField: "Authorization") == "Bearer judge")

        let server = ModelRoute(provider: .custom, model: "private-model", endpoint: "https://example.invalid/v1/chat/completions")
        TestServer.reply = #"{"choices":[{"message":{"content":"OK"}}]}"#
        try await settings.verifyKey("server-key", for: server)
        let reopened = ModelSettings(defaults: defaults, keys: keys, configuration: fixture.configuration,
                                     codex: fixture.codex, chatGPTAuth: fixture.auth)
        precondition(ModelRole.allCases.map(reopened.route) == original)
        precondition(reopened.connectedRoutes(for: .answer).map(\.account) == [server.account])
        precondition(reopened.modelChoices(for: server).contains("private-model"))
        try reopened.deleteKey(for: server)
        precondition(!reopened.connectionRoutes.contains { $0.account == server.account })
        precondition(reopened.hasKey(laya))

        // Existing role-based configurations predate independent provider connections.
        let legacy = ModelRoute(provider: .custom, model: "legacy", endpoint: "https://legacy.invalid/chat/completions")
        defaults.set(try JSONEncoder().encode([ModelRole.extraction.rawValue: legacy]), forKey: "mykg.modelRoutes")
        try keys.store("legacy-key", for: legacy.account!)
        let migrated = ModelSettings(defaults: defaults, keys: keys, configuration: fixture.configuration,
                                     codex: fixture.codex, chatGPTAuth: fixture.auth)
        precondition(migrated.route(.extraction) == legacy)
        migrated.configure(.extraction, route: ModelRoute())
        precondition(ModelSettings(defaults: defaults, keys: keys, configuration: fixture.configuration,
                                     codex: fixture.codex, chatGPTAuth: fixture.auth).connectedRoutes(for: .answer).contains { $0.account == legacy.account })

        // Both OpenAI methods can serve different roles in the same library.
        try keys.store("api-key", for: openAI[0].account!)
        defaults.set(true, forKey: "mykg.codexConnected")
        let codex = ModelRoute(provider: .codex, model: "fixture-codex")
        defaults.set([ModelProvider.codex.rawValue: [codex.model]], forKey: "mykg.providerCatalogs")
        let both = ModelSettings(defaults: defaults, keys: keys, configuration: fixture.configuration,
                                     codex: fixture.codex, chatGPTAuth: fixture.auth)
        both.configure(.extraction, route: codex)
        both.configure(.answer, route: openAI[0])
        let restored = ModelSettings(defaults: defaults, keys: keys, configuration: fixture.configuration,
                                     codex: fixture.codex, chatGPTAuth: fixture.auth)
        precondition(restored.isConfigured(.extraction) && restored.route(.extraction) == codex)
        precondition(restored.isConfigured(.answer) && restored.route(.answer) == openAI[0])
        restored.disconnectCodex()
        precondition(!restored.isConfigured(.extraction) && restored.isConfigured(.answer))
    }

    @MainActor private static func checkSharedSettings(_ settings: ModelSettings, defaults: UserDefaults, keys: ModelTestKeys, fixture: ModelTestEnvironment) async throws {
        precondition(settings.activeRoles(for: ModelRoute()) == [.extraction, .answer])
        settings.configure(.answer, route: ModelRoute(provider: .openAI, model: "previous-deployment"))
        precondition(settings.modelChoices(for: settings.route(.extraction)).contains("previous-deployment"))
        settings.usesReviewer = true
        precondition(settings.activeRoles(for: settings.route(.review)) == [.review])
        settings.configure(.review, route: ModelRoute())
        precondition(settings.activeRoles(for: ModelRoute()) == [.extraction, .answer, .review])
        TestServer.reply = #"{"choices":[{"message":{"content":"OK"}}]}"#
        try await settings.verifyKey("shared", for: .answer)
        precondition(ModelRole.allCases.allSatisfy(settings.isConfigured))
        try settings.deleteKey(for: .extraction)
        precondition(ModelRole.allCases.allSatisfy { !settings.hasKey($0) })
        settings.configure(.answer, route: ModelRoute())
        let reopened = ModelSettings(defaults: defaults, keys: keys, configuration: fixture.configuration,
                                     codex: fixture.codex, chatGPTAuth: fixture.auth)
        precondition(reopened.modelChoices(for: reopened.route(.answer)).contains("previous-deployment"),
                     "A previously entered model must stay selectable after switching models and reopening settings")

        let first = ModelRoute(provider: .custom, model: "old-model", endpoint: "https://fixture.invalid/team-a/v1/chat/completions")
        let second = ModelRoute(provider: .custom, model: "", endpoint: "https://fixture.invalid/team-b/v1/chat/completions")
        settings.configure(.answer, route: first)
        settings.configure(.review, route: first)
        settings.configure(.extraction, route: second)
        precondition(settings.activeRoles(for: first) == [.answer, .review] && settings.activeRoles(for: second) == [.extraction])
        TestServer.reply = #"{"data":[{"id":"new-model"},{"id":"old-model"},{"id":"new-model"}]}"#
        try await settings.loadModels(for: first, candidate: " test-key ")
        let request = TestServer.requests.last!
        precondition(request.url?.absoluteString == "https://fixture.invalid/team-a/v1/models")
        precondition(request.httpMethod == "GET" && request.value(forHTTPHeaderField: "Authorization") == "Bearer test-key")
        precondition(!settings.hasKey(.answer))
        precondition(Set(settings.modelChoices(for: first)) == ["old-model", "new-model"])
        precondition(settings.modelChoices(for: first).count == 2)
        precondition(settings.modelChoices(for: second).isEmpty)
        TestServer.reply = #"{"data":[]}"#
        do {
            try await settings.loadModels(for: first, candidate: nil)
            fatalError("Empty model list accepted")
        } catch ModelServiceError.noModels {}
        precondition(settings.modelChoices(for: first).contains("new-model"))
        settings.configure(.extraction, route: ModelRoute())
    }

    @MainActor private static func checkCatalogs(_ settings: ModelSettings, defaults: UserDefaults, keys: ModelTestKeys, fixture: ModelTestEnvironment) async throws {
        let openAI = settings.route(.extraction)
        let before = TestServer.requests.count
        do {
            try await settings.loadModels(for: openAI, candidate: nil)
            fatalError("An authenticated provider requires a key")
        } catch ModelServiceError.key { precondition(TestServer.requests.count == before) }
        let fineTune = "ft:gpt-4.1:team:image-caption:v1"
        TestServer.reply = #"{"data":[{"id":"gpt-new-chat"},{"id":"text-embedding-3-small"},{"id":"gpt-image-1"},{"id":"ft:gpt-4.1:team:image-caption:v1"}]}"#
        try keys.store("existing-key", for: "OpenAI")
        try await settings.loadModels(for: openAI, candidate: nil)
        let request = TestServer.requests.last!
        precondition(request.url?.absoluteString == "https://api.openai.com/v1/models")
        precondition(request.httpMethod == "GET" && request.value(forHTTPHeaderField: "Authorization") == "Bearer existing-key")
        let choices = settings.modelChoices(for: openAI)
        precondition(choices.contains("gpt-new-chat") && choices.contains(fineTune) && choices.contains("previous-deployment"))
        precondition(!choices.contains("gpt-image-1") && !choices.contains("text-embedding-3-small"))
        TestServer.reply = #"{"data":[{"id":"other-account-model"}]}"#
        try await settings.loadModels(for: openAI, candidate: "replacement")
        precondition(settings.modelChoices(for: openAI).contains("other-account-model"))
        settings.discardCatalogPreview(for: "OpenAI")
        precondition(settings.modelChoices(for: openAI) == choices)
        try settings.deleteKey(for: .extraction)
        precondition(!settings.modelChoices(for: openAI).contains(fineTune))

        let claude = ModelRoute(provider: .anthropic, model: "claude-first")
        TestServer.reply = #"{"data":[{"id":"claude-first"}],"has_more":true,"last_id":"cursor/+"}"#
        TestServer.pages = ["cursor/+": #"{"data":[{"id":"claude-next"}],"has_more":false}"#]
        try await settings.loadModels(for: claude, candidate: "preview")
        let anthropic = TestServer.requests.last!
        precondition(anthropic.url?.host == "api.anthropic.com" && anthropic.url?.path == "/v1/models")
        precondition(anthropic.value(forHTTPHeaderField: "x-api-key") == "preview" && anthropic.value(forHTTPHeaderField: "anthropic-version") != nil)
        precondition(settings.modelChoices(for: claude).contains("claude-next") && !settings.modelChoices(for: openAI).contains("claude-next"))
        precondition(keys.values["Anthropic"] == nil)

        let gemini = ModelRoute(provider: .gemini, model: "gemini-test")
        TestServer.reply = #"{"models":[{"name":"models/embed","supportedGenerationMethods":["embedContent"]}],"nextPageToken":"more/+=="}"#
        TestServer.pages = ["more/+==": #"{"models":[{"name":"models/gemini-test","supportedGenerationMethods":["generateContent"]},{"name":"models/gemini-tts","supportedGenerationMethods":["generateContent"]}]}"#]
        try keys.store("google", for: "Gemini")
        try await settings.loadModels(for: gemini, candidate: nil)
        let google = TestServer.requests.last!
        precondition(google.url?.host == "generativelanguage.googleapis.com" && google.url?.path == "/v1beta/models")
        precondition(google.value(forHTTPHeaderField: "x-goog-api-key") == "google")
        precondition(settings.modelChoices(for: gemini) == ["gemini-test"])
        TestServer.pages = [:]
        do {
            try await settings.loadModels(for: gemini, candidate: "google")
            fatalError("Repeated page token accepted")
        } catch ModelServiceError.noModels {}
        let reopened = ModelSettings(defaults: defaults, keys: keys, configuration: fixture.configuration,
                                     codex: fixture.codex, chatGPTAuth: fixture.auth)
        precondition(reopened.modelChoices(for: gemini) == ["gemini-test"])
        precondition(settings.modelChoices(for: gemini) == ["gemini-test"])

        let laya = ModelRoute(provider: .laya, model: "multilingual")
        TestServer.reply = #"{"object":"list","data":[{"id":"english"},{"id":"typed-decisions"},{"id":"new-checkpoint"}]}"#
        try await settings.loadModels(for: laya, candidate: "unnecessary-key")
        let publicList = TestServer.requests.last!
        precondition(publicList.url?.absoluteString == "https://api.laya.studio/v1/models")
        precondition(publicList.value(forHTTPHeaderField: "Authorization") == nil)
        precondition(settings.modelChoices(for: laya).contains("new-checkpoint"))
        print("계정별 모델 목록·페이지 이동·키 공유·오프라인 복원 통과")
    }
}
