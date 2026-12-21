import Foundation

@MainActor
private final class FixtureAuth: ChatGPTAuthenticating {
    var current: ChatGPTProfile?
    var saved = [ChatGPTProfile]()
    func profiles() throws -> [ChatGPTProfile] { saved }
    func activeProfile() throws -> ChatGPTProfile? { current }
    func connect(profileID: String?, requestSharing: Bool) async throws {
        let id = profileID ?? UUID().uuidString
        let profile = ChatGPTProfile(id: id, label: id, signedIn: true, sharing: requestSharing)
        saved.removeAll { $0.id == id }
        saved.append(profile)
        current = profile
    }
    func selectProfile(_ id: String) throws { current = saved.first { $0.id == id } }
    func accessToken(for profileID: String) async throws -> String {
        guard current?.id == profileID else { throw ChatGPTAuthError.disconnected }
        return "fixture-" + profileID
    }
    func disconnect(profileID: String) async throws {
        guard current?.id == profileID else { throw ChatGPTAuthError.disconnected }
        current = nil
    }
}

private final class PlanServer: URLProtocol {
    static var handler: (URLRequest) -> (Int, String) = { _ in fatalError("Unexpected network request") }
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        precondition(request.url?.host == "api.openai.com")
        precondition((request.url?.path == "/v1/models" && request.httpMethod == "GET") ||
                     (request.url?.path == "/v1/responses" && request.httpMethod == "POST"))
        let (status, body) = Self.handler(request)
        let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: nil)!
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(body.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    override func stopLoading() {}
}

@main
enum ChatGPTPlanChecks {
    static let catalog = #"{"models":[{"slug":"a","display_name":"Model A","visibility":"list"},{"slug":"hidden","visibility":"hide"},{"slug":"b","display_name":"Model B","visibility":"list"},{"slug":"a","visibility":"list"}]}"#
    static let responseDone = "data: {\"type\":\"response.completed\"}\r\n\r\n"

    static func delta(_ text: String) -> String {
        let data = try! JSONEncoder().encode(["type": "response.output_text.delta", "delta": text])
        return "data: " + String(decoding: data, as: UTF8.self) + "\r\n\r\n"
    }

    @MainActor static func main() async throws {
        try await checkPendingCatalog()
        try await checkLazyCatalogOwnership()
        try await checkCatalogOwnership()
        let fixture = try ModelTestEnvironment("chatgpt-plan", protocolClass: PlanServer.self)
        defer { fixture.cleanUp() }
        let defaults = fixture.defaults
        let auth = FixtureAuth()
        let settings = ModelSettings(defaults: defaults, keys: fixture.keys, configuration: fixture.configuration,
                                     codex: fixture.codex, chatGPTAuth: auth)
        let route = ModelRoute(provider: .chatGPT, model: "b")
        let previous = ModelRole.allCases.map(settings.route)

        try await settings.connectChatGPT()
        let first = settings.chatGPTProfile!.id
        precondition(settings.chatGPTProfile?.sharing == false && !settings.isConnected(route))
        do { try await settings.testChatGPT(model: "b"); fatalError("Unapproved plan used") }
        catch ChatGPTPlanError.permission {}
        PlanServer.handler = { request in
            precondition(request.url?.path == "/v1/models" && request.httpMethod == "GET")
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-" + first)
            return (200, catalog)
        }
        try await settings.connectChatGPT(profileID: first, requestSharing: true)
        precondition(settings.modelChoices(for: route) == ["a", "b"])
        precondition(settings.modelDisplayName("b", for: route) == "Model B")
        precondition(ModelRole.allCases.map(settings.route) == previous)
        for role in ModelRole.allCases { settings.configure(role, route: route) }
        PlanServer.handler = { request in
            precondition(request.url?.path == "/v1/responses" && request.httpMethod == "POST")
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-" + first)
            let body: [String: Any]
            if let data = request.httpBody {
                body = try! JSONSerialization.jsonObject(with: data) as! [String: Any]
            } else {
                let stream = request.httpBodyStream!
                stream.open()
                defer { stream.close() }
                body = try! JSONSerialization.jsonObject(with: stream) as! [String: Any]
            }
            precondition(body["store"] as? Bool == false && body["stream"] as? Bool == true)
            precondition(body["model"] as? String == "b" && body["instructions"] is String)
            let input = (body["input"] as! [[String: String]])[0]
            precondition(input["role"] == "user")
            return (200, ": keepalive\r\n\r\n" + delta(input["content"]!) + responseDone)
        }
        try await settings.testChatGPT(model: "b")
        for role in ModelRole.allCases {
            let answer = try await settings.request(role, system: "Instructions", user: "한글 응답")
            precondition(answer == "한글 응답")
        }
        do { try await settings.testChatGPT(model: "hidden"); fatalError("Used hidden model") }
        catch ChatGPTPlanError.unavailableModel {}

        for (response, expected) in [
            (delta("partial"), "끊겼습니다"),
            (delta("partial") + "data: {\"type\":\"response.incomplete\"}\n\n", "끝까지"),
            (delta("partial") + "data: {\"type\":\"response.failed\",\"response\":{\"error\":{\"code\":\"subscription_sharing_usage_limit_exceeded\"}}}\n\n", "한도"),
            (delta("incorrect nonce") + responseDone, "형식")
        ] {
            PlanServer.handler = { _ in (200, response) }
            do { try await settings.testChatGPT(model: "b"); fatalError("Invalid response accepted") }
            catch { precondition(error.localizedDescription.contains(expected)) }
        }
        PlanServer.handler = { _ in (403, #"{"error":{"code":"subscription_sharing_user_not_eligible","message":"private"}}"#) }
        do { _ = try await settings.request(.answer, system: "", user: ""); fatalError("Ineligible request succeeded") }
        catch { precondition(error.localizedDescription.contains("작업공간") && !error.localizedDescription.contains("private")) }
        PlanServer.handler = { _ in (200, #"{"models":[{"slug":"c","visibility":"list"}]}"#) }
        try await settings.connectChatGPT(requestSharing: true)
        precondition(settings.modelChoices(for: route) == ["c"] && !settings.isConfigured(.answer))
        PlanServer.handler = { _ in (503, "{}") }
        do { try await settings.selectChatGPTProfile(first); fatalError("Catalog failure ignored") }
        catch { precondition(settings.modelChoices(for: route).isEmpty && settings.chatGPTProfile?.id == first) }
        PlanServer.handler = { _ in (200, catalog) }
        let restored = ModelSettings(defaults: defaults, keys: fixture.keys, configuration: fixture.configuration,
                                     codex: fixture.codex, chatGPTAuth: auth)
        try await restored.loadModels(for: route, candidate: nil)
        precondition(restored.route(.answer) == route && restored.isConfigured(.answer))
        try await restored.disconnectChatGPT()
        precondition(!restored.isConnected(route) && restored.modelChoices(for: route).isEmpty)
        print("ChatGPT 플랜 권한·계정 전환·모델 선택·세 용도 요청·완료 및 실패 스트림 검증 통과")
    }

    @MainActor private static func checkCatalogOwnership() async throws {
        let f = try ModelTestEnvironment("plan-catalog-order", protocolClass: ModelTestCatalogGate.self)
        defer { f.cleanUp() }
        ModelTestCatalogGate.reset()
        let auth = FixtureAuth()
        let first = ChatGPTProfile(id: "first", label: "First", signedIn: true, sharing: true)
        let second = ChatGPTProfile(id: "second", label: "Second", signedIn: true, sharing: true)
        auth.current = first; auth.saved = [first, second]
        let m = ModelSettings(defaults: f.defaults, keys: f.keys, configuration: f.configuration, codex: f.codex, chatGPTAuth: auth)
        let route = ModelRoute(provider: .chatGPT, model: "seed")
        m.configure(.answer, route: route)
        var failures: [String] = []
        func expect(_ value: Bool, _ message: String) {
            FileHandle.standardOutput.write(Data("ChatGPT catalog: \(message) = \(value)\n".utf8))
            if !value { failures.append(message) }
        }
        func list(_ name: String) -> String { #"{"models":[{"slug":"seed","visibility":"list"},{"slug":""# + name + #"","visibility":"list"}]}"# }
        func result<T>(_ task: Task<T, Error>) async -> String {
            do { _ = try await task.value; return "success" }
            catch is CancellationError { return "cancelled" }
            catch { return "failed" }
        }
        let seed = Task { try await m.loadModels(for: route, candidate: nil) }
        _ = try await ModelTestCatalogGate.waitForRequest(0)
        ModelTestCatalogGate.finish(0, body: list("initial")); _ = try await seed.value
        let answer = Task { try await m.request(.answer, system: "fixture", user: "held answer") }
        _ = try await ModelTestCatalogGate.waitForRequest(1)
        let a = Task { try await m.loadModels(for: route, candidate: nil) }
        _ = try await ModelTestCatalogGate.waitForRequest(2)
        let b = Task { try await m.loadModels(for: route, candidate: nil) }
        _ = try await ModelTestCatalogGate.waitForRequest(3)
        ModelTestCatalogGate.finish(3, body: list("new"))
        expect(await result(b) == "success", "new list succeeds")
        ModelTestCatalogGate.finish(2, body: list("old"))
        expect(await result(a) == "cancelled" && ModelTestCatalogGate.delivered.contains(2) && !a.isCancelled, "delivered old list discarded")
        expect(m.catalogModels(for: route) == ["seed", "new"] && m.isConnected(route), "latest same-profile list retained")
        ModelTestCatalogGate.finish(1, body: delta("held answer") + responseDone)
        expect(try await answer.value == "held answer", "catalog refresh does not cancel an ordinary answer")
        let oldFailure = Task { try await m.loadModels(for: route, candidate: nil) }
        _ = try await ModelTestCatalogGate.waitForRequest(4)
        let newest = Task { try await m.loadModels(for: route, candidate: nil) }
        _ = try await ModelTestCatalogGate.waitForRequest(5)
        ModelTestCatalogGate.finish(5, body: list("newest")); _ = try await newest.value
        ModelTestCatalogGate.finish(4, body: "{}", status: 503)
        expect(await result(oldFailure) == "cancelled" && m.catalogModels(for: route) == ["seed", "newest"], "late failure cannot replace latest success")
        let oldProfile = Task { try await m.loadModels(for: route, candidate: nil) }
        _ = try await ModelTestCatalogGate.waitForRequest(6)
        let select = Task { try await m.selectChatGPTProfile("second") }
        let request = try await ModelTestCatalogGate.waitForRequest(7)
        expect(request.value(forHTTPHeaderField: "Authorization") == "Bearer fixture-second", "profile selection uses its own token")
        ModelTestCatalogGate.finish(7, body: list("second")); try await select.value
        ModelTestCatalogGate.finish(6, body: list("first-late"))
        expect(await result(oldProfile) == "cancelled" && m.chatGPTProfile?.id == "second" && m.catalogModels(for: route) == ["seed", "second"], "old profile cannot republish")
        let disconnected = Task { try await m.loadModels(for: route, candidate: nil) }
        _ = try await ModelTestCatalogGate.waitForRequest(8)
        try await m.disconnectChatGPT()
        ModelTestCatalogGate.finish(8, body: list("disconnected"))
        expect(await result(disconnected) == "cancelled" && !m.isConnected(route) && !m.hasFetchedCatalog(for: route), "disconnect invalidates pending catalog")
        let reconnect = Task { try await m.connectChatGPT(profileID: "second", requestSharing: true) }
        _ = try await ModelTestCatalogGate.waitForRequest(9)
        ModelTestCatalogGate.finish(9, body: list("reconnected")); try await reconnect.value
        expect(m.isConnected(route) && m.catalogModels(for: route) == ["seed", "reconnected"], "explicit reconnect remains available")
        let stale = Task { try await m.loadModels(for: route, candidate: nil) }
        _ = try await ModelTestCatalogGate.waitForRequest(10)
        let failed = Task { try await m.loadModels(for: route, candidate: nil) }
        _ = try await ModelTestCatalogGate.waitForRequest(11)
        ModelTestCatalogGate.finish(11, body: "{}", status: 401)
        expect(await result(failed) == "failed", "latest failure is reported")
        ModelTestCatalogGate.finish(10, body: list("superseded"))
        expect(await result(stale) == "cancelled" && m.catalogModels(for: route) == ["seed", "reconnected"], "latest failure prevents older success")
        let oldBeforeCancel = Task { try await m.loadModels(for: route, candidate: nil) }
        _ = try await ModelTestCatalogGate.waitForRequest(12)
        let cancelled = Task { try await m.loadModels(for: route, candidate: nil) }
        _ = try await ModelTestCatalogGate.waitForRequest(13)
        cancelled.cancel()
        expect(await result(cancelled) == "cancelled", "latest cancellation is reported")
        ModelTestCatalogGate.finish(12, body: list("after-cancel"))
        expect(await result(oldBeforeCancel) == "cancelled" && ModelTestCatalogGate.delivered.contains(12) &&
               !oldBeforeCancel.isCancelled && m.catalogModels(for: route) == ["seed", "reconnected"],
               "latest cancellation still rejects delivered older success")
        let reopened = ModelSettings(defaults: f.defaults, keys: f.keys, configuration: f.configuration, codex: f.codex, chatGPTAuth: auth)
        expect(reopened.route(.answer) == route && reopened.isConnected(route) && !reopened.hasFetchedCatalog(for: route), "reopen retains route and auth, not transient plan catalog")
        expect(f.keys.writes == 0 && f.defaults.dictionary(forKey: "mykg.providerCatalogs") == nil, "plan lists do not persist API catalog or keys")
        precondition(failures.isEmpty, "ChatGPT catalog ownership: " + failures.joined(separator: "; "))
    }


    @MainActor private static func checkLazyCatalogOwnership() async throws {
        var failures: [String] = []
        func expect(_ value: Bool, _ label: String) {
            FileHandle.standardOutput.write(Data("ChatGPT lazy: \(label) = \(value)\n".utf8))
            if !value { failures.append(label) }
        }
        func result(_ task: Task<String, Error>) async -> String {
            do { return try await task.value }
            catch is CancellationError { return "cancelled" }
            catch ChatGPTPlanError.unavailableModel { return "unavailable" }
            catch { return "error" }
        }
        func list(_ ids: [String]) -> String {
            let data = try! JSONSerialization.data(withJSONObject: ["models": ids.map { ["slug": $0, "visibility": "list"] }])
            return String(decoding: data, as: UTF8.self)
        }
        for scenario in ["two-jobs", "cancel", "disconnect", "reconnect", "profile", "removed", "latest-error", "latest-cancel"] {
            let f = try ModelTestEnvironment("plan-lazy-" + scenario, protocolClass: ModelTestCatalogGate.self)
            defer { f.cleanUp() }
            ModelTestCatalogGate.reset()
            let auth = FixtureAuth()
            let first = ChatGPTProfile(id: "first", label: "First", signedIn: true, sharing: true)
            auth.current = first
            auth.saved = [first, ChatGPTProfile(id: "second", label: "Second", signedIn: true, sharing: true)]
            func make() -> ModelSettings {
                ModelSettings(defaults: f.defaults, keys: f.keys, configuration: f.configuration, codex: f.codex, chatGPTAuth: auth)
            }
            let route = ModelRoute(provider: .chatGPT, model: "seed")
            let setup = make(); setup.configure(.extraction, route: route); setup.configure(.answer, route: route)
            let m = make(), routes = ModelRole.allCases.map(make().route)
            expect(m.isConnected(route) && !m.hasFetchedCatalog(for: route), "\(scenario) connected without catalog")
            var aDone = false
            let a = Task { defer { aDone = true }; return try await m.request(.extraction, system: "fixture", user: "ordinary-A") }
            _ = try await ModelTestCatalogGate.waitForRequest(0)
            var generated = 0
            if scenario == "two-jobs" {
                let b = Task { try await m.request(.answer, system: "fixture", user: "ordinary-B") }
                _ = try await ModelTestCatalogGate.waitForRequest(1)
                ModelTestCatalogGate.finish(1, body: list(["seed", "new"]))
                let requestB = try await ModelTestCatalogGate.waitForRequest(2)
                expect(requestB.url?.path == "/v1/responses", "B reaches generation")
                generated += 1
                ModelTestCatalogGate.finish(2, body: delta("reply-B") + responseDone)
                expect(await result(b) == "reply-B" && !b.isCancelled, "B independent reply")
                ModelTestCatalogGate.finish(0, body: list(["seed", "old"]))
                let deadline = ContinuousClock.now.advanced(by: .seconds(5))
                while !aDone && ModelTestCatalogGate.requestCount == 3 {
                    guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
                    try await Task.sleep(for: .milliseconds(5))
                }
                if ModelTestCatalogGate.requestCount == 4 {
                    let requestA = try await ModelTestCatalogGate.waitForRequest(3)
                    expect(requestA.url?.path == "/v1/responses", "A reaches generation")
                    generated += 1
                    ModelTestCatalogGate.finish(3, body: delta("reply-A") + responseDone)
                }
                expect(await result(a) == "reply-A" && !a.isCancelled && generated == 2, "A independent reply and exactly two generations")
                expect(ModelTestCatalogGate.delivered.contains(0) && m.catalogModels(for: route) == ["seed", "new"], "late A delivered; B catalog retained")
            } else {
                if scenario == "disconnect" { try await m.disconnectChatGPT() }
                else {
                    if scenario == "reconnect" { try await m.disconnectChatGPT() }
                    let latest = Task {
                        if scenario == "profile" { try await m.selectChatGPTProfile("second") }
                        else if scenario == "reconnect" { try await m.connectChatGPT(profileID: "first", requestSharing: true) }
                        else { _ = try await m.loadModels(for: route, candidate: nil) }
                    }
                    _ = try await ModelTestCatalogGate.waitForRequest(1)
                    if scenario == "latest-cancel" { latest.cancel() }
                    else { ModelTestCatalogGate.finish(1, body: list(scenario == "removed" ? ["new"] : ["seed", "new"]), status: scenario == "latest-error" ? 503 : 200) }
                    do { try await latest.value; expect(!["latest-error", "latest-cancel"].contains(scenario), "\(scenario) latest outcome") }
                    catch is CancellationError { expect(scenario == "latest-cancel", "latest cancellation remains explicit") }
                    catch { expect(scenario == "latest-error", "latest error remains explicit") }
                }
                if scenario == "cancel" { a.cancel() }
                ModelTestCatalogGate.finish(0, body: list(["seed", "old"]))
                let outcome = await result(a)
                let expected = ["removed", "latest-error", "latest-cancel"].contains(scenario) ? "unavailable" : "cancelled"
                expect(outcome == expected && a.isCancelled == (scenario == "cancel"), "\(scenario) distinguishes task/generation/model boundary (\(outcome))")
                expect(ModelTestCatalogGate.requestCount == (scenario == "disconnect" ? 1 : 2), "\(scenario) generates zero replies")
                if ["latest-error", "latest-cancel", "disconnect"].contains(scenario) {
                    expect(!m.hasFetchedCatalog(for: route), "\(scenario) cannot publish old catalog")
                } else {
                    expect(m.catalogModels(for: route) == (scenario == "removed" ? ["new"] : ["seed", "new"]), "\(scenario) retains current catalog")
                }
                if scenario == "profile" { expect(m.chatGPTProfile?.id == "second", "profile remains second") }
            }
            expect(ModelRole.allCases.map(m.route) == routes && ModelRole.allCases.map(make().route) == routes &&
                   f.keys.writes == 0 && !make().hasFetchedCatalog(for: route), "\(scenario) preserves roles, keys and transient catalog semantics")
        }
        precondition(failures.isEmpty, failures.joined(separator: "; "))
    }


    @MainActor private static func checkPendingCatalog() async throws {
        var failures: [String] = []
        func expect(_ value: Bool, _ label: String) {
            FileHandle.standardOutput.write(Data("ChatGPT pending: \(label) = \(value)\n".utf8))
            if !value { failures.append(label) }
        }
        func result(_ task: Task<String, Error>) async -> String {
            do { return try await task.value }
            catch is CancellationError { return "cancelled" }
            catch ChatGPTPlanError.unavailableModel { return "unavailable" }
            catch ChatGPTPlanError.noModels { return "empty" }
            catch ChatGPTPlanError.request(503, _) { return "failed" }
            catch { return "unexpected" }
        }
        for scenario in ["early", "replace", "replace-cancel", "cancel", "finish-cancel", "disconnect", "reconnect", "removed", "empty", "error", "cancel-latest", "profile"] {
            let f = try ModelTestEnvironment("plan-pending-" + scenario, protocolClass: ModelTestCatalogGate.self)
            defer { f.cleanUp() }
            ModelTestCatalogGate.reset()
            let auth = FixtureAuth()
            auth.current = ChatGPTProfile(id: "first", label: "First", signedIn: true, sharing: true)
            auth.saved = [auth.current!, ChatGPTProfile(id: "second", label: "Second", signedIn: true, sharing: true)]
            func make() -> ModelSettings {
                ModelSettings(defaults: f.defaults, keys: f.keys, configuration: f.configuration, codex: f.codex, chatGPTAuth: auth)
            }
            func arrived(_ index: Int) async throws { _ = try await ModelTestCatalogGate.waitForRequest(index) }
            func release(_ index: Int, _ ids: [String], _ failed: Bool) async throws {
                let data = try JSONSerialization.data(withJSONObject: ["models": ids.map { ["slug": $0, "visibility": "list"] }])
                ModelTestCatalogGate.finish(index, body: String(decoding: data, as: UTF8.self), status: failed ? 503 : 200)
            }
            var users: [String] = []
            func generatedUsers() throws -> [String] { users }
            func serve(_ completed: () -> Bool) async throws {
                var next = ["replace", "replace-cancel", "reconnect", "profile"].contains(scenario) ? 3 : 2
                let deadline = ContinuousClock.now.advanced(by: .seconds(5))
                while !completed() {
                    if ModelTestCatalogGate.requestCount > next {
                        let request = try await ModelTestCatalogGate.waitForRequest(next)
                        precondition(request.url?.path == "/v1/responses")
                        let body: [String: Any]
                        if let data = request.httpBody { body = try JSONSerialization.jsonObject(with: data) as! [String: Any] }
                        else {
                            let stream = request.httpBodyStream!; stream.open(); defer { stream.close() }
                            body = try JSONSerialization.jsonObject(with: stream) as! [String: Any]
                        }
                        let user = (body["input"] as! [[String: String]])[0]["content"]!
                        precondition(["ordinary-A", "ordinary-B"].contains(user) && body["model"] as? String == "seed")
                        users.append(user)
                        ModelTestCatalogGate.finish(next, body: delta(user == "ordinary-A" ? "reply-A" : "reply-B") + responseDone)
                        next += 1
                    } else {
                        guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
                        try await Task.sleep(for: .milliseconds(5))
                    }
                }
            }
            let route = ModelRoute(provider: .chatGPT, model: "seed")
            let setup = make(); setup.configure(.extraction, route: route); setup.configure(.answer, route: route)
            let m = make(), routes = ModelRole.allCases.map(make().route)
            var aDone = false, bDone = false
            let a = Task { defer { aDone = true }; return try await m.request(.extraction, system: "fixture", user: "ordinary-A") }
            try await arrived(0)
            let independentB = ["early", "replace", "replace-cancel", "cancel", "finish-cancel"].contains(scenario)
            let b = Task {
                defer { bDone = true }
                if independentB { return try await m.request(.answer, system: "fixture", user: "ordinary-B") }
                _ = try await m.loadModels(for: route, candidate: nil); return "list"
            }
            try await arrived(1)
            try await release(0, ["seed", "old"], false)
            try await ModelTestCatalogWaiters.observe(m, count: 1, completed: { aDone })
            expect(!aDone && ModelTestCatalogWaiters.count(m) == 1, "\(scenario) A waits for pending B")
            expect(m.catalogModels(for: route).isEmpty && !m.hasFetchedCatalog(for: route), "\(scenario) never publishes A")
            if ["replace", "replace-cancel", "reconnect", "profile"].contains(scenario) {
                if scenario == "reconnect" { try await m.disconnectChatGPT() }
                let c = Task { if scenario == "profile" { try await m.selectChatGPTProfile("second") }
                    else if scenario == "reconnect" { try await m.connectChatGPT(profileID: "first", requestSharing: true) }
                    else { _ = try await m.loadModels(for: route, candidate: nil) } }
                try await arrived(2)
                try await release(1, ["seed", "intermediate"], false)
                if scenario.hasPrefix("replace") {
                    try await ModelTestCatalogWaiters.observe(m, count: 2, completed: { aDone || bDone })
                    expect(!aDone && !bDone && ModelTestCatalogWaiters.count(m) == 2, "\(scenario) A and B follow C; B cannot wake them")
                    if scenario == "replace-cancel" {
                        a.cancel()
                        expect(await result(a) == "cancelled" && ModelTestCatalogWaiters.count(m) == 1, "one waiter cancellation keeps B waiting for C")
                    }
                }
                try await release(2, ["seed", "newest"], false)
                try await c.value
            } else if scenario == "disconnect" {
                try await m.disconnectChatGPT()
                expect(ModelTestCatalogWaiters.count(m) == 0, "disconnect drains waiters before old transport completes")
                try await release(1, ["seed", "after-disconnect"], false)
            } else if scenario == "cancel-latest" {
                b.cancel()
            } else {
                if scenario == "cancel" { a.cancel() }
                try await release(1, scenario == "removed" ? ["new"] : scenario == "empty" ? [] : ["seed", "new"], scenario == "error")
                if scenario == "finish-cancel" { a.cancel() }
            }
            try await serve { aDone && bDone }
            let ar = await result(a), br = await result(b)
            let expectedA = ["early", "replace"].contains(scenario) ? "reply-A" :
                ["removed", "error", "cancel-latest"].contains(scenario) ? "unavailable" :
                scenario == "empty" ? "unavailable" : "cancelled"
            let expectedB = independentB ? "reply-B" :
                ["disconnect", "reconnect", "profile", "cancel-latest"].contains(scenario) ? "cancelled" :
                scenario == "empty" ? "empty" : scenario == "error" ? "failed" : "list"
            expect(ar == expectedA && br == expectedB, "\(scenario) results A=\(ar), B=\(br)")
            let actualUsers = try generatedUsers().sorted()
            let expectedUsers = ["early", "replace"].contains(scenario) ? ["ordinary-A", "ordinary-B"] : independentB ? ["ordinary-B"] : []
            expect(actualUsers == expectedUsers, "\(scenario) generated \(actualUsers.count) independent jobs")
            expect(ModelTestCatalogWaiters.count(m) == 0, "\(scenario) all continuations removed")
            expect(a.isCancelled == ["cancel", "finish-cancel", "replace-cancel"].contains(scenario) &&
                   b.isCancelled == (scenario == "cancel-latest"), "\(scenario) exact Task cancellation flags")
            let expectedCatalog = ["replace", "replace-cancel", "reconnect", "profile"].contains(scenario) ? ["seed", "newest"] :
                scenario == "removed" ? ["new"] : ["empty", "error", "cancel-latest", "disconnect"].contains(scenario) ? [] : ["seed", "new"]
            expect(m.catalogModels(for: route) == expectedCatalog, "\(scenario) latest terminal catalog")
            expect(m.isConnected(route) == (scenario != "disconnect") &&
                   m.hasFetchedCatalog(for: route) == !["error", "cancel-latest", "disconnect"].contains(scenario),
                   "\(scenario) distinguishes empty, failed, cancelled and disconnected states")
            expect(ModelRole.allCases.map(make().route) == routes && ModelRole.allCases.map(m.route) == routes, "\(scenario) roles preserved")
            expect(!make().hasFetchedCatalog(for: route) && f.keys.writes == 0, "transient catalog and no key writes")
        }
        precondition(failures.isEmpty, failures.joined(separator: "; "))
    }

}
