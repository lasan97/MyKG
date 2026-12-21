import Foundation

private struct NoProviderKeys: ProviderKeyStore {
    func present(_ account: String) -> Bool { false }
    func read(_ account: String) throws -> String { fatalError("Unexpected API key read") }
    func store(_ key: String, for account: String) throws { fatalError("Unexpected API key write") }
    func delete(_ account: String) throws { fatalError("Unexpected API key deletion") }
}

@main
enum CodexChecks {
    @MainActor static func main() async throws {
        try await checkCatalogErrorConsumption()
        try await checkPendingCatalog()
        try await checkLazyCatalogOwnership()
        try await checkCatalogOwnership()
        let fm = FileManager.default
        let fixture = try ModelTestEnvironment("codex")
        defer { fixture.cleanUp() }
        let root = fixture.root
        let defaults = fixture.defaults
        let binary = root.appendingPathComponent("codex")
        let login = root.appendingPathComponent("login")
        let cli = CodexCLI(executable: binary)
        print("Synthetic Codex executable: \(binary.path)")
        let route = ModelRoute(provider: .codex, model: ModelProvider.codex.initialModel)
        func settings(_ client: CodexCLI) -> ModelSettings {
            ModelSettings(defaults: defaults, keys: NoProviderKeys(), configuration: fixture.configuration,
                          codex: client, chatGPTAuth: fixture.auth)
        }
        let models = settings(cli)
        do { try await models.connectCodex(); fatalError("Missing CLI accepted") }
        catch CodexError.missingCLI {}
        let script = #"""
        #!/bin/sh
        set -eu
        # Resolve helpers only from the OS; never from inherited user/CLI directories.
        PATH=/usr/bin:/bin
        export PATH
        root=$(dirname "$0")
        if [ "$1" = login ]; then
          if [ "$#" = 1 ]; then echo 'Logged in using ChatGPT' > "$root/login"; fi
          cat "$root/login" >&2; exit 0
        fi
        if [ "$1" = app-server ]; then
          read -r init
          echo '{"id":1,"result":{}}'
          read -r ready; read -r query
          case "$query" in
            *model/list*)
              if [ -e "$root/no-models" ]; then
                echo '{"id":2,"result":{"data":[],"nextCursor":null}}'
              else
                echo '{"id":2,"result":{"data":[{"id":"catalog-a","model":"fixture-a","displayName":"A","isDefault":false,"hidden":false},{"id":"hidden","model":"hidden","displayName":"Hidden","isDefault":false,"hidden":true}],"nextCursor":"more"}}'
                read -r query
                case "$query" in *more*) ;; *) exit 7 ;; esac
                echo '{"id":3,"result":{"data":[{"id":"catalog-b","model":"fixture-b","displayName":"B","isDefault":true,"hidden":false},{"id":"catalog-a","model":"fixture-a","displayName":"A","isDefault":false,"hidden":false}],"nextCursor":null}}'
              fi ;;
            *config/read*) echo '{"id":2,"result":{"config":{"cli_auth_credentials_store":"keyring"}}}' ;;
            *) exit 6 ;;
          esac
          cat >/dev/null
          exit 0
        fi
        test "$1" = exec
        printf '%s\n' "$PWD" > "$root/cwd"
        test -z "$(printenv OPENAI_API_KEY)" && test -z "$(printenv CODEX_API_KEY)" || exit 3
        printf '%s\n' "$@" > "$root/args"
        while [ "$1" != --output-last-message ]; do shift; done
        test "$3" = -
        cat > "$root/received"
        if [ -e "$root/echo-json" ]; then cat "$root/received" > "$2"; exit 0; fi
        case "$(cat "$root/received")" in
          sleep) sleep 10 & echo $! > "$root/worker"; wait ;;
          limit) echo 'usage_limit_reached' >&2; exit 1 ;;
          expired) echo 'refresh_token_invalidated' >&2; exit 1 ;;
          unavailable) echo 'model_not_found' >&2; exit 1 ;;
          empty) exit 0 ;;
        esac
        echo unrelated-stdout
        printf '{"points":[]}\n' > "$2"
        """#
        try script.write(to: binary, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
        try "Logged in using an API key".write(to: login, atomically: true, encoding: .utf8)
        do { try await models.connectCodex(); fatalError("API key login accepted") }
        catch CodexError.loginRequired {}
        precondition(!models.isConnected(route))
        models.configure(.answer, route: ModelRoute(provider: .codex, model: "Codex 기본 모델"))
        try await models.connectCodex(allowSignIn: true)
        precondition(models.modelChoices(for: route) == ["fixture-b", "fixture-a"])
        precondition(models.route(.answer).model == "fixture-b")
        precondition(!fm.fileExists(atPath: root.appendingPathComponent("received").path))
        let echoFile = root.appendingPathComponent("echo-json")
        try Data().write(to: echoFile)
        try await models.testCodex(model: "fixture-a")
        try fm.removeItem(at: echoFile)
        do { try await models.testCodex(model: "fixture-a"); fatalError("Wrong reply reported as verified") }
        catch ModelServiceError.response {}
        let input = String(repeating: #"한글 "$HOME" {'foo': 'bar'}"# + "\n", count: 4000)
        for role in ModelRole.allCases {
            precondition(models.connectedRoutes(for: role).contains(route))
            let selected = role == .answer ? "fixture-b" : "fixture-a"
            models.configure(role, route: ModelRoute(provider: .codex, model: selected))
            let reply = try await models.request(role, system: "fixture rule", user: input)
            let args = try String(contentsOf: root.appendingPathComponent("args"), encoding: .utf8)
            precondition(args.contains("--model\n\(selected)\n"))
            precondition(reply == #"{"points":[]}"#)
        }
        let received = try String(contentsOf: root.appendingPathComponent("received"), encoding: .utf8)
        let args = try String(contentsOf: root.appendingPathComponent("args"), encoding: .utf8)
        precondition(received == input && !args.contains("한글"))
        precondition(args.contains("forced_login_method=\"chatgpt\"") && args.contains("read-only"))
        precondition(args.contains("cli_auth_credentials_store=keyring"))
        let reopened = settings(cli)
        precondition(reopened.isConfigured(.answer) && reopened.route(.answer).model == "fixture-b")
        precondition(reopened.modelChoices(for: route) == ["fixture-b", "fixture-a"])
        do { _ = try await reopened.request(.answer, system: "fixture rule", user: "unavailable"); fatalError() }
        catch CodexError.modelUnavailable {}
        do { _ = try await reopened.request(.answer, system: "fixture rule", user: "limit"); fatalError() }
        catch CodexError.usageLimit {}
        do { _ = try await reopened.request(.answer, system: "fixture rule", user: "empty"); fatalError() }
        catch ModelServiceError.response {}
        let task = Task { try await reopened.request(.answer, system: "fixture rule", user: "sleep") }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        let workerURL = root.appendingPathComponent("worker")
        while !fm.fileExists(atPath: workerURL.path) {
            precondition(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(25))
        }
        task.cancel()
        do { _ = try await task.value; fatalError("Cancelled run returned an answer") }
        catch is CancellationError {}
        let workerID = try String(contentsOf: workerURL, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines)
        let pid = pid_t(workerID)!
        let cleanupDeadline = ContinuousClock.now.advanced(by: .seconds(2))
        while kill(pid, 0) == 0 {
            precondition(ContinuousClock.now < cleanupDeadline, "The CLI launcher's child outlived cancellation")
            try await Task.sleep(for: .milliseconds(25))
        }
        let cwd = try String(contentsOf: root.appendingPathComponent("cwd"), encoding: .utf8)
        precondition(!fm.fileExists(atPath: cwd.trimmingCharacters(in: .whitespacesAndNewlines)))
        do { _ = try await reopened.request(.answer, system: "fixture rule", user: "expired"); fatalError() }
        catch CodexError.loginRequired {}
        precondition(!reopened.isConnected(route))
        try await reopened.connectCodex()
        let noModelsFile = root.appendingPathComponent("no-models")
        try Data().write(to: noModelsFile)
        do { try await reopened.connectCodex(); fatalError("Connected with an empty model catalog") }
        catch ModelServiceError.noCodexModels {}
        precondition(!reopened.isConnected(route) && reopened.modelChoices(for: route).isEmpty)
        try fm.removeItem(at: noModelsFile)
        try await reopened.connectCodex()
        try "Not logged in".write(to: login, atomically: true, encoding: .utf8)
        do { _ = try await reopened.request(.answer, system: "fixture rule", user: input); fatalError() }
        catch CodexError.loginRequired {}
        precondition(!settings(cli).isConfigured(.answer))
        do { _ = try await reopened.request(.answer, system: "", user: ""); fatalError() }
        catch CodexError.disconnected {}
        print("Codex 로그인, 모델 목록·역할별 ID 전달·실제 응답 검증, 취소·사용 한도·이전 설정 복원 통과")
    }

    @MainActor private static func checkCatalogOwnership() async throws {
        let fixture = try ModelTestEnvironment("codex-catalog-order")
        defer { fixture.cleanUp() }
        let fm = FileManager.default
        let root = fixture.root
        let cli = try makeCatalogCLI(root)
        func make() -> ModelSettings {
            ModelSettings(defaults: fixture.defaults, keys: NoProviderKeys(), configuration: fixture.configuration,
                          codex: cli, chatGPTAuth: fixture.auth)
        }
        let settings = make()
        let route = ModelRoute(provider: .codex, model: "new")
        settings.configure(.answer, route: route)
        var failures: [String] = []
        func expect(_ value: Bool, _ label: String) {
            FileHandle.standardOutput.write(Data("Codex catalog: \(label) = \(value)\n".utf8))
            if !value { failures.append(label) }
        }
        func result<T>(_ task: Task<T, Error>) async -> String {
            do { _ = try await task.value; return "success" }
            catch is CancellationError { return "cancelled" }
            catch { return "failed" }
        }
        func wait(_ path: String) async throws {
            let deadline = ContinuousClock.now.advanced(by: .seconds(5))
            while !fm.fileExists(atPath: root.appendingPathComponent(path).path) {
                guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
                try await Task.sleep(for: .milliseconds(5))
            }
        }
        func list(_ name: String) -> String {
            #"{"id":2,"result":{"data":[{"model":""# + name + #"","hidden":false}],"nextCursor":null}}"# + "\n"
        }
        func release(_ index: Int, _ response: String) async throws {
            try await releaseCatalogReply(root, index: index, data: Data(response.utf8))
        }
        let a = Task { try await settings.connectCodex() }
        try await wait("request-0/arrived")
        let b = Task { try await settings.connectCodex() }
        try await wait("request-1/arrived")
        try await release(1, list("new"))
        expect(await result(b) == "success", "new list succeeds")
        try await release(0, list("old"))
        expect(await result(a) == "cancelled" && !a.isCancelled, "emitted old list discarded without task cancellation")
        expect(settings.modelChoices(for: route) == ["new"] && make().modelChoices(for: route) == ["new"],
               "latest catalog persists across reopening")
        expect(settings.isConnected(route) && settings.hasFetchedCatalog(for: route) && settings.route(.answer) == route,
               "catalog publication preserves connection and role")

        let old = Task { try await settings.loadModels(for: route, candidate: nil) }
        try await wait("request-2/arrived")
        let empty = Task { try await settings.loadModels(for: route, candidate: nil) }
        try await wait("request-3/arrived")
        try await release(3, #"{"id":2,"result":{"data":[],"nextCursor":null}}"# + "\n")
        do { _ = try await empty.value; expect(false, "latest empty catalog fails") }
        catch ModelServiceError.noCodexModels { expect(true, "latest empty catalog fails") }
        try await release(2, list("after-empty"))
        expect(await result(old) == "cancelled" && !settings.isConnected(route) && !settings.hasFetchedCatalog(for: route),
               "empty latest catalog cannot be resurrected")

        let reconnect = Task { try await settings.connectCodex() }
        try await wait("request-4/arrived"); try await release(4, list("new"))
        expect(await result(reconnect) == "success", "explicit reconnect succeeds")
        let disconnected = Task { try await settings.loadModels(for: route, candidate: nil) }
        try await wait("request-5/arrived")
        settings.disconnectCodex()
        try await release(5, list("after-disconnect"))
        expect(await result(disconnected) == "cancelled" && !disconnected.isCancelled &&
               !settings.isConnected(route) && !make().hasFetchedCatalog(for: route), "disconnect cannot republish")
        let reconnectAgain = Task { try await settings.connectCodex() }
        try await wait("request-6/arrived"); try await release(6, list("new"))
        expect(await result(reconnectAgain) == "success", "reconnect after discarded response succeeds")

        let preservedRoutes = ModelRole.allCases.map(settings.route)
        let failure = Task { try await settings.loadModels(for: route, candidate: nil) }
        try await wait("request-7/arrived")
        let latest = Task { try await settings.loadModels(for: route, candidate: nil) }
        try await wait("request-8/arrived"); try await release(8, list("new"))
        expect(await result(latest) == "success", "newest before late login failure succeeds")
        try await release(7, loginRequiredFrame)
        let lateOutcome = await result(failure)
        expect(lateOutcome == "cancelled" && settings.isConnected(route) &&
               settings.modelChoices(for: route) == ["new"], "late login failure cannot disconnect latest success")
        expect(!failure.isCancelled && !latest.isCancelled, "late login result is not a forced Task cancellation")
        let reopenedAfterFailure = make()
        expect(reopenedAfterFailure.isConnected(route) && reopenedAfterFailure.hasFetchedCatalog(for: route) &&
               reopenedAfterFailure.catalogModels(for: route) == ["new"] &&
               ModelRole.allCases.map(settings.route) == preservedRoutes &&
               ModelRole.allCases.map(reopenedAfterFailure.route) == preservedRoutes,
               "late login preserves connection, catalog, all roles and reopening")
        expect(try fm.contentsOfDirectory(atPath: root.path).allSatisfy { !$0.hasPrefix("generate-") },
               "late login catalog evidence generates zero answers")
        FileHandle.standardOutput.write(Data("Codex error evidence: late index=7 product=\(lateOutcome), Task.isCancelled=\(failure.isCancelled), same calibrated loginRequired frame, latest catalog=new\n".utf8))

        // Seed again even on the red implementation so the independent answer assertion still runs.
        let seed = Task { try await settings.connectCodex() }
        try await wait("request-9/arrived"); try await release(9, list("new"))
        try await seed.value
        let answer = Task { try await settings.request(.answer, system: "fixture", user: "held answer") }
        try await wait("answer-arrived")
        let refresh = Task { try await settings.loadModels(for: route, candidate: nil) }
        try await wait("request-10/arrived"); try await release(10, list("new"))
        expect(await result(refresh) == "success", "refresh while answer pending succeeds")
        try "held answer".write(to: root.appendingPathComponent("answer-reply"), atomically: true, encoding: .utf8)
        expect(try await answer.value == "held answer", "catalog refresh does not cancel ordinary answer")
        let oldBeforeCancel = Task { try await settings.loadModels(for: route, candidate: nil) }
        try await wait("request-11/arrived")
        let cancelled = Task { try await settings.loadModels(for: route, candidate: nil) }
        try await wait("request-12/arrived")
        cancelled.cancel()
        expect(await result(cancelled) == "cancelled", "latest cancellation is reported")
        try await release(11, list("after-cancel"))
        expect(await result(oldBeforeCancel) == "cancelled" && !oldBeforeCancel.isCancelled &&
               settings.isConnected(route) && settings.modelChoices(for: route) == ["new"],
               "latest cancellation still rejects emitted older success")
        expect(make().isConnected(route) && make().modelChoices(for: route) == ["new"] && settings.route(.answer) == route,
               "reopened catalog and role remain current")
        precondition(failures.isEmpty, failures.joined(separator: "; "))
    }
    private static func makeCatalogCLI(_ root: URL) throws -> CodexCLI {
        let fm = FileManager.default
        let binary = root.appendingPathComponent("codex")
        let script = #"""
        #!/bin/sh
        set -eu
        PATH=/usr/bin:/bin
        export PATH
        root=$(dirname "$0")
        if [ "$1" = login ]; then echo 'Logged in using ChatGPT' >&2; exit 0; fi
        if [ "$1" = app-server ]; then
          read -r init
          echo '{"id":1,"result":{}}'
          read -r ready; read -r query
          case "$query" in
            *model/list*)
              n=0
              while ! mkdir "$root/request-$n" 2>/dev/null; do n=$((n + 1)); done
              gate="$root/request-$n"
              echo $$ > "$gate/pid"
              printf '%s\n' "$query" > "$gate/arrived"
              while [ ! -e "$gate/reply" ]; do sleep 0.01; done
              # Negative controls deliberately terminate without sending the prepared frame.
              if [ -e "$gate/no-frame" ]; then exit 0; fi
              if [ -e "$gate/exit-seven" ]; then exit 7; fi
              cat "$gate/reply"
              # The product must consume the error and clean up this child. It cannot
              # rely on a marker which this stopped child has not had a chance to write.
              if [ -e "$gate/hold-marker" ]; then kill -STOP $$; fi
              touch "$gate/emitted" ;;
            *config/read*) echo '{"id":2,"result":{"config":{"cli_auth_credentials_store":"keyring"}}}' ;;
            *) exit 6 ;;
          esac
          cat >/dev/null
          exit 0
        fi
        test "$1" = exec
        while [ "$1" != --output-last-message ]; do shift; done
        n=0
        while ! mkdir "$root/generate-$n" 2>/dev/null; do n=$((n + 1)); done
        cat > "$root/generate-$n/user"
        case "$(cat "$root/generate-$n/user")" in
          ordinary-A) echo reply-A > "$2" ;;
          ordinary-B) echo reply-B > "$2" ;;
          'held answer')
            cp "$root/generate-$n/user" "$root/answer-arrived"
            while [ ! -e "$root/answer-reply" ]; do sleep 0.01; done
            cat "$root/answer-reply" > "$2" ;;
          *) exit 7 ;;
        esac
        """#
        try script.write(to: binary, atomically: true, encoding: .utf8)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
        print("Controlled synthetic Codex executable: \(binary.path)")
        return CodexCLI(executable: binary)
    }

    @MainActor private static func checkLazyCatalogOwnership() async throws {
        var failures: [String] = []
        func expect(_ value: Bool, _ label: String) {
            FileHandle.standardOutput.write(Data("Codex lazy: \(label) = \(value)\n".utf8))
            if !value { failures.append(label) }
        }
        func result(_ task: Task<String, Error>) async -> String {
            do { return try await task.value }
            catch is CancellationError { return "cancelled" }
            catch CodexError.modelUnavailable { return "unavailable" }
            catch { return "error" }
        }
        for scenario in ["two-jobs", "cancel", "disconnect", "reconnect", "removed", "latest-error", "latest-cancel"] {
            let f = try ModelTestEnvironment("codex-lazy-" + scenario)
            defer { f.cleanUp() }
            let root = f.root, fm = FileManager.default
            let cli = try makeCatalogCLI(root)
            f.defaults.set(true, forKey: "mykg.codexConnected")
            func make() -> ModelSettings {
                ModelSettings(defaults: f.defaults, keys: NoProviderKeys(), configuration: f.configuration, codex: cli, chatGPTAuth: f.auth)
            }
            func wait(_ path: String) async throws {
                let deadline = ContinuousClock.now.advanced(by: .seconds(5))
                while !fm.fileExists(atPath: root.appendingPathComponent(path).path) {
                    guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
                    try await Task.sleep(for: .milliseconds(5))
                }
            }
            func release(_ index: Int, _ ids: [String], failed: Bool = false) async throws {
                let value: [String: Any] = failed ? ["id": 2, "error": ["code": -32000, "message": "fixture failure"]] :
                    ["id": 2, "result": ["data": ids.map { ["model": $0, "hidden": false] as [String: Any] }, "nextCursor": NSNull()]]
                var data = try JSONSerialization.data(withJSONObject: value); data.append(10)
                try await releaseCatalogReply(root, index: index, data: data)
            }
            func generations() throws -> [String] {
                try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
                    .filter { $0.lastPathComponent.hasPrefix("generate-") }.sorted { $0.path < $1.path }
                    .map { try String(contentsOf: $0.appendingPathComponent("user"), encoding: .utf8) }
            }
            let route = ModelRoute(provider: .codex, model: "seed")
            let setup = make(); setup.configure(.extraction, route: route); setup.configure(.answer, route: route)
            let m = make(), routes = ModelRole.allCases.map(make().route)
            expect(m.isConnected(route) && !m.hasFetchedCatalog(for: route), "\(scenario) connected without catalog")
            let a = Task { try await m.request(.extraction, system: "fixture", user: "ordinary-A") }
            try await wait("request-0/arrived")
            if scenario == "two-jobs" {
                let b = Task { try await m.request(.answer, system: "fixture", user: "ordinary-B") }
                try await wait("request-1/arrived")
                try await release(1, ["seed", "new"])
                expect(await result(b) == "reply-B" && !b.isCancelled, "B independent reply")
                try await release(0, ["seed", "old"])
                expect(await result(a) == "reply-A" && !a.isCancelled, "A independent reply")
                expect(try generations() == ["ordinary-B", "ordinary-A"], "exactly two generations B then A")
                expect(m.catalogModels(for: route) == ["seed", "new"] && make().catalogModels(for: route) == ["seed", "new"], "late A emitted; B catalog persisted")
            } else {
                if scenario == "disconnect" { m.disconnectCodex() }
                else {
                    if scenario == "reconnect" { m.disconnectCodex() }
                    let latest = Task { try await m.connectCodex() }
                    try await wait("request-1/arrived")
                    if scenario == "latest-cancel" { latest.cancel() }
                    else { try await release(1, scenario == "removed" ? ["new"] : ["seed", "new"], failed: scenario == "latest-error") }
                    do { try await latest.value; expect(!["latest-error", "latest-cancel"].contains(scenario), "\(scenario) latest outcome") }
                    catch is CancellationError { expect(scenario == "latest-cancel", "latest cancellation remains explicit") }
                    catch { expect(scenario == "latest-error", "latest error remains explicit") }
                }
                if scenario == "cancel" { a.cancel() }
                else { try await release(0, ["seed", "old"]) }
                let outcome = await result(a)
                let expected = ["removed", "latest-error", "latest-cancel"].contains(scenario) ? "unavailable" : "cancelled"
                expect(outcome == expected && a.isCancelled == (scenario == "cancel"), "\(scenario) distinguishes task/generation/model boundary (\(outcome))")
                expect(try generations().isEmpty, "\(scenario) generates zero replies")
                if ["latest-error", "latest-cancel", "disconnect"].contains(scenario) {
                    expect(!m.hasFetchedCatalog(for: route) && !make().hasFetchedCatalog(for: route), "\(scenario) cannot persist old catalog")
                } else {
                    expect(m.catalogModels(for: route) == (scenario == "removed" ? ["new"] : ["seed", "new"]), "\(scenario) retains current catalog")
                }
            }
            expect(ModelRole.allCases.map(m.route) == routes && ModelRole.allCases.map(make().route) == routes &&
                   make().isConnected(route) == m.isConnected(route), "\(scenario) preserves roles and persisted connection")
        }
        precondition(failures.isEmpty, failures.joined(separator: "; "))
    }


    @MainActor private static func checkPendingCatalog() async throws {
        var failures: [String] = []
        func expect(_ value: Bool, _ label: String) {
            FileHandle.standardOutput.write(Data("Codex pending: \(label) = \(value)\n".utf8))
            if !value { failures.append(label) }
        }
        func result(_ task: Task<String, Error>) async -> String {
            do { return try await task.value }
            catch is CancellationError { return "cancelled" }
            catch CodexError.modelUnavailable { return "unavailable" }
            catch ModelServiceError.noCodexModels { return "empty" }
            catch CodexError.failed { return "failed" }
            catch { return "unexpected" }
        }
        for scenario in ["early", "replace", "replace-cancel", "cancel", "finish-cancel", "disconnect", "reconnect", "removed", "empty", "error", "cancel-latest"] {
            let f = try ModelTestEnvironment("codex-pending-" + scenario)
            defer { f.cleanUp() }
            let root = f.root, fm = FileManager.default
            let cli = try makeCatalogCLI(root)
            f.defaults.set(true, forKey: "mykg.codexConnected")
            func make() -> ModelSettings {
                ModelSettings(defaults: f.defaults, keys: NoProviderKeys(), configuration: f.configuration, codex: cli, chatGPTAuth: f.auth)
            }
            func wait(_ path: String) async throws {
                let deadline = ContinuousClock.now.advanced(by: .seconds(5))
                while !fm.fileExists(atPath: root.appendingPathComponent(path).path) {
                    guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
                    try await Task.sleep(for: .milliseconds(5))
                }
            }
            func arrived(_ index: Int) async throws { try await wait("request-\(index)/arrived") }
            func release(_ index: Int, _ ids: [String], _ failed: Bool) async throws {
                let value: [String: Any] = failed ? ["id": 2, "error": ["code": -32000, "message": "fixture failure"]] :
                    ["id": 2, "result": ["data": ids.map { ["model": $0, "hidden": false] as [String: Any] }, "nextCursor": NSNull()]]
                var data = try JSONSerialization.data(withJSONObject: value); data.append(10)
                try await releaseCatalogReply(root, index: index, data: data)
            }
            func generatedUsers() throws -> [String] {
                try fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)
                    .filter { $0.lastPathComponent.hasPrefix("generate-") }
                    .map { try String(contentsOf: $0.appendingPathComponent("user"), encoding: .utf8) }
            }
            func serve(_ completed: () -> Bool) async throws {
                let deadline = ContinuousClock.now.advanced(by: .seconds(5))
                while !completed() {
                    guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
                    try await Task.sleep(for: .milliseconds(5))
                }
            }
            let route = ModelRoute(provider: .codex, model: "seed")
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
                if scenario == "reconnect" { m.disconnectCodex() }
                let c = Task { try await m.connectCodex() }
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
                m.disconnectCodex()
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
                scenario == "empty" ? "cancelled" : "cancelled"
            let expectedB = independentB ? "reply-B" :
                ["disconnect", "reconnect", "profile", "cancel-latest"].contains(scenario) ? "cancelled" :
                scenario == "empty" ? "empty" : scenario == "error" ? "failed" : "list"
            expect(ar == expectedA && br == expectedB, "\(scenario) results A=\(ar), B=\(br)")
            let users = try generatedUsers().sorted()
            let expectedUsers = ["early", "replace"].contains(scenario) ? ["ordinary-A", "ordinary-B"] : independentB ? ["ordinary-B"] : []
            expect(users == expectedUsers, "\(scenario) generated \(users.count) independent jobs")
            expect(ModelTestCatalogWaiters.count(m) == 0, "\(scenario) all continuations removed")
            expect(a.isCancelled == ["cancel", "finish-cancel", "replace-cancel"].contains(scenario) &&
                   b.isCancelled == (scenario == "cancel-latest"), "\(scenario) exact Task cancellation flags")
            let expectedCatalog = ["replace", "replace-cancel", "reconnect", "profile"].contains(scenario) ? ["seed", "newest"] :
                scenario == "removed" ? ["new"] : ["empty", "error", "cancel-latest", "disconnect"].contains(scenario) ? [] : ["seed", "new"]
            expect(m.catalogModels(for: route) == expectedCatalog, "\(scenario) latest terminal catalog")
            expect(m.isConnected(route) == !["empty", "disconnect"].contains(scenario) &&
                   m.hasFetchedCatalog(for: route) == !["empty", "error", "cancel-latest", "disconnect"].contains(scenario),
                   "\(scenario) distinguishes empty, failed, cancelled and disconnected states")
            expect(ModelRole.allCases.map(make().route) == routes && ModelRole.allCases.map(m.route) == routes, "\(scenario) roles preserved")
            expect(make().catalogModels(for: route) == expectedCatalog && make().isConnected(route) == m.isConnected(route), "persisted catalog and connection preserved")
        }
        precondition(failures.isEmpty, failures.joined(separator: "; "))
    }


    private static let loginRequiredFrame = #"{"id":2,"error":{"code":-32000,"message":"refresh_token_invalidated"}}"# + "\n"

    private static func waitForCatalogFile(_ root: URL, _ path: String) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        while !FileManager.default.fileExists(atPath: root.appendingPathComponent(path).path) {
            guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
            try await Task.sleep(for: .milliseconds(5))
        }
    }

    private static func releaseCatalogReply(_ root: URL, index: Int, data: Data) async throws {
        let gate = root.appendingPathComponent("request-\(index)")
        let event = try JSONSerialization.jsonObject(with: data) as! [String: Any]
        let isError = event["error"] != nil
        if isError { try Data().write(to: gate.appendingPathComponent("hold-marker")) }
        try data.write(to: gate.appendingPathComponent("reply"), options: .atomic)
        if isError {
            // Readiness is not consumption. Typed product outcomes are checked by
            // the caller; here the actual product cleanup must reap its own child.
            let pid = pid_t(try String(contentsOf: gate.appendingPathComponent("pid"), encoding: .utf8)
                .trimmingCharacters(in: .whitespacesAndNewlines))!
            FileHandle.standardOutput.write(Data("Codex error evidence: prepared index=\(index), pid=\(pid), frame=\(String(decoding: data, as: UTF8.self))".utf8))
            let deadline = ContinuousClock.now.advanced(by: .seconds(5))
            while kill(pid, 0) == 0 {
                guard ContinuousClock.now < deadline else { throw URLError(.timedOut) }
                try await Task.sleep(for: .milliseconds(5))
            }
            precondition(errno == ESRCH, "Child exit must be observed, not a permission failure")
            let marker = FileManager.default.fileExists(atPath: gate.appendingPathComponent("emitted").path)
            precondition(!marker, "Controlled error child must not reach its post-output marker")
            FileHandle.standardOutput.write(Data("Codex error evidence: index=\(index), pid=\(pid), childGone=true, postOutputMarker=\(marker)\n".utf8))
        } else {
            try await waitForCatalogFile(root, "request-\(index)/emitted")
        }
    }

    @MainActor private static func checkCatalogErrorConsumption() async throws {
        let fixture = try ModelTestEnvironment("codex-error-consumption")
        defer { fixture.cleanUp() }
        let root = fixture.root, fm = FileManager.default
        let cli = try makeCatalogCLI(root)
        let settings = ModelSettings(defaults: fixture.defaults, keys: NoProviderKeys(), configuration: fixture.configuration,
                                     codex: cli, chatGPTAuth: fixture.auth)
        // Only the latest request exposes the underlying CLI error. A superseded
        // CancellationError alone cannot tell loginRequired from another failure.
        for (index, mode) in ["login", "no-frame", "other-error", "exit-seven"].enumerated() {
            let task = Task { try await settings.connectCodex() }
            try await waitForCatalogFile(root, "request-\(index)/arrived")
            let gate = root.appendingPathComponent("request-\(index)")
            if mode == "no-frame" || mode == "exit-seven" { try Data().write(to: gate.appendingPathComponent(mode)) }
            let frame = mode == "other-error" ? #"{"id":2,"error":{"code":-32000,"message":"fixture failure"}}"# + "\n" : loginRequiredFrame
            try await releaseCatalogReply(root, index: index, data: Data(frame.utf8))
            let outcome: String
            do { try await task.value; outcome = "success" }
            catch CodexError.loginRequired { outcome = "loginRequired" }
            catch CodexError.incompatibleCLI { outcome = "incompatibleCLI" }
            catch CodexError.failed { outcome = "failed" }
            catch is CancellationError { outcome = "cancelled" }
            let expected = mode == "login" ? "loginRequired" : mode == "other-error" ? "failed" : "incompatibleCLI"
            precondition(outcome == expected && !task.isCancelled)
            // The negative controls prepare a reply and terminate too, but must
            // fail this exact consumption predicate rather than pass by cleanup alone.
            let loginConsumed = outcome == "loginRequired"
            precondition(loginConsumed == (mode == "login"))
            FileHandle.standardOutput.write(Data("Codex error control: mode=\(mode), actual=\(outcome), Task.isCancelled=\(task.isCancelled), loginConsumptionAccepted=\(loginConsumed)\n".utf8))
        }
        let files = try fm.contentsOfDirectory(atPath: root.path)
        precondition(files.allSatisfy { !$0.hasPrefix("generate-") })
        print("Codex 오류 프레임의 typed 소비·무전달/다른 오류/종료 배제·post-output 이전 자식 정리 검증 통과")
    }

}
