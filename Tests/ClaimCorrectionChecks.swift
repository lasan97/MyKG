import Foundation

@MainActor private final class CorrectionModel: ModelCalling {
    var autoInterpret = false
    let usesReviewer = false, usesLayaJudge = false
    var extract: ([String: Any]) throws -> String = { _ in #"{"nodes":[],"edges":[],"todos":[],"questions":[]}"# }
    var answer = #"{"points":[]}"#
    var answerSources: [SourceContext] = []
    var answerRequests = 0

    func isConfigured(_ role: ModelRole) -> Bool { true }
    func reviewWithLaya(_ points: [AnswerPoint]) async throws -> [AnswerPoint] { points }
    func request(_ role: ModelRole, system: String, user: String) async throws -> String {
        if role == .extraction {
            let input = try JSONSerialization.jsonObject(with: Data(user.utf8)) as! [String: Any]
            return try extract(input)
        }
        struct Payload: Decodable { let records: [SourceContext] }
        answerRequests += 1
        answerSources = try ModelJSON.decode(Payload.self, from: user).records
        return answer
    }
}

@main @MainActor private enum ClaimCorrectionChecks {
    static let old = "개관식은 본관에서 연다."
    static let new = "개관식은 별관에서 연다."
    static let independent = "접수는 오전 아홉 시에 시작한다."
    static let correction = "정정한다. " + new + " 지난 기록의 ‘" + old + "’는 오류다."
    static let rule = "리허설은 개관식과 같은 건물에서 연다."

    static func require(_ ok: Bool, _ message: String) throws {
        guard ok else { throw WorkspaceIssue(message) }
    }

    static func wait(_ w: Workspace) async throws {
        let limit = Date().addingTimeInterval(25)
        while w.isProjecting || !w.extracting.isEmpty || w.answering {
            try require(Date() < limit, "저장·조회 대기 시간 초과")
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        if let error = w.errorMessage ?? w.wikiWarning ?? w.indexWarning { throw WorkspaceIssue(error) }
    }

    static func save(_ text: String, in w: Workspace) async throws -> String {
        w.draft = text
        guard let id = await w.saveDraft() else { throw WorkspaceIssue("저장 실패") }
        try await wait(w)
        return id
    }

    static func prior(_ input: [String: Any], object: String) throws -> (source: String, subject: String, object: String) {
        let context = input["context"] as! [String: Any]
        let nodes = context["existingNodes"] as! [[String: Any]]
        let sources = context["priorFacts"] as! [[String: Any]]
        guard let row = sources.first(where: {
            let source = $0["source"] as! [String: Any]
            return source["subject"] as? String == "개관식" && source["object"] as? String == object
        }), let id = row["id"] as? String,
              let subjectID = nodes.first(where: { $0["name"] as? String == "개관식" })?["id"] as? String,
              let objectID = nodes.first(where: { $0["name"] as? String == object })?["id"] as? String else {
            throw WorkspaceIssue("기대했던 이전 장소 근거가 없습니다 · " + object)
        }
        return (id, subjectID, objectID)
    }

    static func createHistory(_ w: Workspace, model: CorrectionModel) async throws -> (original: String, correction: String, dependent: String) {
        model.extract = { _ in
            """
            {"nodes":[{"id":"a","name":"개관식"},{"id":"b","name":"본관"},{"id":"r","name":"접수"},{"id":"t","name":"아홉 시"}],
             "edges":[{"id":"venue","from":"a","to":"b","predicate":"장소","evidence":"\(old)"},
                      {"id":"time","from":"r","to":"t","predicate":"시작","evidence":"\(independent)"}],
             "wikiEntries":[{"title":"개관식","concept":"a","summary":"행사 장소는 본관이다.","evidence":"\(old)","support":["venue"]}],
             "questions":[],"todos":[]}
            """
        }
        let original = try await save(old + " " + independent, in: w)
        model.extract = { input in
            let target = try prior(input, object: "본관")
            return """
            {"nodes":[{"id":"r","name":"리허설"}],"edges":[{"id":"e","from":"r","to":"\(target.object)","predicate":"장소",
              "basis":"inferred","support":["\(target.source)"],"evidence":"\(rule)"}],
             "wikiEntries":[{"title":"리허설","concept":"r","summary":"본관에서 리허설한다.","evidence":"\(rule)","support":["e"]}],"todos":[],"questions":[]}
            """
        }
        let dependent = try await save(rule, in: w)
        model.extract = { input in
            let target = try prior(input, object: "본관")
            return """
            {"nodes":[{"id":"b","name":"별관"}],
             "edges":[{"id":"new","from":"\(target.subject)","to":"b","predicate":"장소","evidence":"\(new)"}],
             "corrections":[{"target":"\(target.source)","replacement":"new","scope":"same","evidence":"\(correction)"}],"todos":[],"questions":[]}
            """
        }
        model.autoInterpret = true
        let changed = try await save(correction, in: w)
        let actual = Set((w.graphEdges ?? []).map(\.object))
        try require(actual == ["별관", "아홉 시"], "새 정정 기록을 정제한 뒤에도 옛 장소가 현재 그래프에 남았습니다")
        return (original, changed, dependent)
    }

    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let model = CorrectionModel()
        let ids = try await createHistory(Workspace(models: model, directory: root), model: model)
        let w = Workspace(models: model, directory: root)
        try await wait(w)
        model.extract = { input in
            let context = input["context"] as! [String: Any]
            let nodes = context["existingNodes"] as! [[String: Any]]
            let targets = input["previousCorrectionTargets"] as? [[String: Any]] ?? []
            guard let handle = targets.first?["id"] as? String,
                  let from = nodes.first(where: { $0["name"] as? String == "개관식" })?["id"] as? String,
                  let to = nodes.first(where: { $0["name"] as? String == "별관" })?["id"] as? String else {
                throw WorkspaceIssue("재정제할 때 기존 정정 대상을 찾지 못했습니다")
            }
            try require((try? prior(input, object: "본관")) == nil, "정정 대상이 일반 추론 근거로 노출됐습니다")
            return """
            {"nodes":[],"edges":[{"id":"e","from":"\(from)","to":"\(to)","predicate":"장소","evidence":"\(new)"}],
             "corrections":[{"target":"\(handle)","replacement":"e","scope":"same","evidence":"\(correction)"}],"questions":[],"todos":[]}
            """
        }
        w.extract(ids.correction)
        try await wait(w)
        let previous = w.notes.first { $0.id == ids.original }!
        try require(previous.text == old + " " + independent && previous.version == 1, "옛 기록의 원문과 버전을 보존해야 합니다")
        try require(w.notes.first { $0.id == ids.dependent }?.facts.first?.needsReview == true,
                    "옛 장소에 기대던 리허설은 새 기록으로 정정해도 확인이 필요해야 합니다")
        let pages = try FileManager.default.contentsOfDirectory(at: w.wikiDirectory.appendingPathComponent("pages"), includingPropertiesForKeys: nil)
        let markdown = try pages.map { try String(contentsOf: $0, encoding: .utf8) }.joined()
        try require(!markdown.contains("본관") && markdown.contains("별관") && markdown.contains("아홉 시"), "위키를 다시 열면 현재 주장과 독립적인 접수 정보가 남아야 합니다")
        model.answer = try ModelJSON.string(["points":[
            AnswerPoint(statement:"본관이다.", sourceID:ids.original, quote:old),
            AnswerPoint(statement:"본관이다.", sourceID:ids.correction, quote:old),
            AnswerPoint(statement:"별관이다.", sourceID:ids.correction, quote:new),
            AnswerPoint(statement:"접수는 아홉 시다.", sourceID:ids.original, quote:independent)]])
        w.select(ids.original)
        w.startMode(.question)
        w.question = "여기서 장소와 접수 시간은?"
        w.ask()
        try await wait(w)
        try require(Set(w.answer?.map(\.statement) ?? []) == ["별관이다.", "접수는 아홉 시다."], "정정된 옛 문장이 유효한 답으로 인용됐거나 독립 문장을 잃었습니다")
        try require(model.answerSources.allSatisfy { !$0.text.contains(old) } && model.answerSources.contains { $0.id == ids.correction },
                    "옛 원문을 선택해도 새 근거로 이어지고 지난 인용은 답변 자료에서 빠져야 합니다")
        let answered = w.answer, query = w.question, session = w.querySession!.id, requests = model.answerRequests
        let provenance = w.resolvedAnswer!
        try require(provenance.allSatisfy { $0.sources.allSatisfy { $0.version == 1 } }, "질문 시작 시점의 실제 버전이 필요합니다")
        for point in provenance {
            for source in point.sources { try require(w.openSource(source).status == .available, "정정 후 허용된 인용의 원문 위치가 맞지 않습니다") }
        }
        w.closeSource()
        try require(w.answer == answered && model.answerRequests == requests && w.querySession?.id == session, "정정 근거 왕복이 재질문을 시작했습니다")
        model.autoInterpret = false
        model.extract = { input in
            let target = try prior(input, object: "별관")
            try require((try? prior(input, object: "본관")) == nil, "새 추론에 옛 장소가 다시 들어왔습니다")
            return """
            {"nodes":[{"id":"team","name":"안내팀"}],"edges":[{"from":"team","to":"\(target.object)","predicate":"집합 장소",
              "basis":"inferred","support":["\(target.source)"],"evidence":"안내팀은 개관식 장소에 집합한다."}],"todos":[],"questions":[]}
            """
        }
        let team = try await save("안내팀은 개관식 장소에 집합한다.", in: w)
        try require(w.graphEdges?.first { $0.noteID == team }?.object == "별관", "다음 기록은 정정된 장소를 사용해야 합니다")
        let gathering = "안내팀 집합 장소만 정정한다. 안내팀은 광장에 집합한다."
        model.extract = { input in
            let offered = input["correctionCandidates"] as? [[String: Any]] ?? []
            let context = input["context"] as! [String: Any]
            let nodes = context["existingNodes"] as! [[String: Any]]
            guard let target = offered.first(where: { ($0["source"] as? [String: Any])?["noteID"] as? String == team })?["id"] as? String,
                  let from = nodes.first(where: { $0["name"] as? String == "안내팀" })?["id"] as? String else {
                throw WorkspaceIssue("이전 추론의 결론을 정정 대상으로 찾을 수 없습니다")
            }
            return """
            {"nodes":[{"id":"s","name":"광장"}],"edges":[{"id":"e","from":"\(from)","to":"s","predicate":"집합 장소","evidence":"안내팀은 광장에 집합한다."}],
             "corrections":[{"target":"\(target)","replacement":"e","scope":"same","evidence":"\(gathering)"}],"questions":[],"todos":[]}
            """
        }
        let meeting = try await save(gathering, in: w)
        try require(w.answer == answered && w.question == query && w.querySession?.id == session && w.queryNeedsRefresh,
                    "다른 메모의 연쇄 정정 뒤 기존 질문을 보존하고 갱신 필요로 표시해야 합니다")
        try require(model.answerRequests == requests, "연쇄 정정이 자동으로 질문을 다시 실행했습니다")
        _ = w.openSource(provenance[0].sources[0]); w.closeSource()
        try require(w.queryNeedsRefresh, "정정 뒤 출처 복귀가 옛 답을 최신으로 복원했습니다")
        try require(w.graphEdges?.first { $0.noteID == meeting }?.object == "광장" &&
                    w.graphEdges?.first { $0.noteID == ids.correction }?.object == "별관" &&
                    w.graphEdges?.contains { $0.noteID == team } == false,
                    "안내팀 추론만 정정하면 그 근거인 개관식 장소는 남아야 합니다")
        try await differentOccasion(in: root.appendingPathComponent("occasions"))
        print("새 기록 정정의 이력 보존·현재 위키/그래프·답변 인용·후속 추론 검증 통과")
    }

    static func differentOccasion(in root: URL) async throws {
        let model = CorrectionModel(), w = Workspace(models: model, directory: root)
        let first = "1회 개관식은 본관에서 연다.", proposal = "이번 개관식은 정원에서 연다."
        let question = "1회 장소를 정정한 것인가요, 다른 회차인가요?"
        model.extract = { _ in
            """
            {"nodes":[{"id":"a","name":"개관식"},{"id":"b","name":"본관"}],"edges":[{"id":"e","from":"a","to":"b","predicate":"장소","evidence":"\(first)"}],"todos":[],"questions":[]}
            """
        }
        let original = try await save(first, in: w)
        model.extract = { input in
            let target = try prior(input, object: "본관")
            let feedback = input["feedback"] as? [[String: String]]
            let confirmed = feedback?.first?["answer"]
            let scope = confirmed == nil ? "uncertain" : "different"
            return """
            {"nodes":[{"id":"g","name":"정원"}],
             "edges":[{"id":"e","from":"\(target.subject)","to":"g","predicate":"장소","evidence":"\(proposal)"}],
             "corrections":[{"target":"\(target.source)","replacement":"e","scope":"\(scope)","evidence":"\(confirmed ?? proposal)","question":"\(question)"}],
             "todos":[],"questions":[]}
            """
        }
        let candidate = try await save(proposal, in: w)
        let pending = w.notes.first { $0.id == candidate }!
        try require(w.graphEdges?.map(\.object) == ["본관"] && pending.clarifications.count == 1,
                    "어느 회차인지 확인하기 전에는 이전 장소를 유지하고 한 번 물어야 합니다")
        model.answer = try ModelJSON.string(["points": [AnswerPoint(statement: "정원이다.", sourceID: candidate, quote: proposal)]])
        w.startMode(.question)
        w.question = "개관식 장소는?"
        w.ask()
        try await wait(w)
        try require(w.answer?.isEmpty == true && model.answerSources.allSatisfy { !$0.text.contains(proposal) },
                    "회차 확인을 기다리는 동안에는 원문 검색으로 새 장소를 확정해서는 안 됩니다")
        w.answerClarification(pending.clarifications[0], in: pending, answer: "2회 개관식이다. 1회 장소는 그대로다.")
        try await wait(w)
        try require(Set((w.graphEdges ?? []).map(\.object)) == ["본관", "정원"] &&
                    w.notes.first { $0.id == original }?.facts.first?.needsReview == false,
                    "회차가 다른 것으로 확인되면 두 기록을 독립적으로 보존해야 합니다")
    }
}
