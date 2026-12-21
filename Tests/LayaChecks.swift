import Foundation

@main
enum LayaChecks {
    @MainActor
    static func main() async throws {
        let fixture = try ModelTestEnvironment("laya")
        defer { fixture.cleanUp() }
        let defaults = fixture.defaults
        let settings = ModelSettings(defaults: defaults, keys: fixture.keys, configuration: fixture.configuration,
                                     codex: fixture.codex, chatGPTAuth: fixture.auth)
        precondition(settings.route(.review).provider == .laya && !settings.usesReviewer)
        precondition(!ModelProvider.available(for: .extraction).contains(.laya))
        precondition(!ModelProvider.available(for: .answer).contains(.laya))
        precondition(ModelProvider.available(for: .review).contains(.laya))
        settings.usesReviewer = true
        precondition(ModelSettings(defaults: defaults, keys: fixture.keys, configuration: fixture.configuration,
                                   codex: fixture.codex, chatGPTAuth: fixture.auth).route(.review).provider == .laya)
        settings.configure(.review, route: ModelRoute(provider: .anthropic, model: "selected"))
        precondition(ModelSettings(defaults: defaults, keys: fixture.keys, configuration: fixture.configuration,
                                   codex: fixture.codex, chatGPTAuth: fixture.auth).route(.review).provider == .anthropic)
        defaults.removeObject(forKey: "mykg.modelRoutes")
        precondition(ModelSettings(defaults: defaults, keys: fixture.keys, configuration: fixture.configuration,
                                   codex: fixture.codex, chatGPTAuth: fixture.auth).route(.review).provider == .openAI)

        let points = ["가", "나", "다"].map { AnswerPoint(statement: "주장 " + $0, sourceID: "local-id", quote: "원문 " + $0) }
        var calls = 0
        let result = try await LayaJudge.review(points, key: "synthetic", model: "multilingual") { request in
            let point = points[calls]
            calls += 1
            precondition(request.url?.absoluteString == "https://api.laya.studio/v1/systemone" && request.httpMethod == "POST")
            precondition(request.value(forHTTPHeaderField: "Authorization") == "Bearer synthetic")
            let body = try JSONSerialization.jsonObject(with: request.httpBody!) as! [String: Any]
            precondition(body["state"] as? [String:String] == ["claim": point.statement, "evidence": point.quote])
            let question = (body["questions"] as! [String:[String:Any]])["support"]!
            precondition(body["model"] as? String == "multilingual" && question["type"] as? String == "choice")
            let choice = ["supported", "unsupported", "uncertain"][calls - 1]
            return (Data(#"{"answers":{"support":{"type":"choice","choice":"\#(choice)"}}}"#.utf8), 200)
        }
        precondition(calls == 3 && result == [points[0]])
        let truncated = try await LayaJudge.review(points, key: "synthetic", model: "multilingual") { _ in
            (Data(#"{"answers":{"support":{"type":"choice","choice":"supported"}},"usage":{"truncated":true}}"#.utf8), 200)
        }
        precondition(truncated.isEmpty)
        for invalid in [#"{"answers":{}}"#, #"{"answers":{"support":{"type":"score","choice":"supported"}}}"#, #"{"answers":{"support":{"type":"choice","choice":"unexpected"}}}"#] {
            do {
                _ = try await LayaJudge.review(points, key: "synthetic", model: "multilingual") { _ in (Data(invalid.utf8), 200) }
                fatalError("invalid decision accepted")
            } catch ModelServiceError.response {}
        }
        print("Laya 판단 역할·기존 설정 보존·System One 요청·항목별 판정 검증 통과")
    }
}
