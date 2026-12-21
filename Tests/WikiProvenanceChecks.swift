import Foundation

@MainActor private final class ProvenanceModel: ModelCalling {
    var autoInterpret = false
    let usesReviewer = false, usesLayaJudge = false
    var reply = ""
    var extractionInput = "", answerInput = ""
    func isConfigured(_ role: ModelRole) -> Bool { true }
    func reviewWithLaya(_ points: [AnswerPoint]) async throws -> [AnswerPoint] { points }
    func request(_ role: ModelRole, system: String, user: String) async throws -> String {
        if role == .extraction { extractionInput = user; return reply }
        answerInput = user
        return #"{"points":[]}"#
    }
}

@main @MainActor private enum WikiProvenanceChecks {
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        var failures: [String] = []
        do { try await correctedVenue(root.appendingPathComponent("venue")) }
        catch { failures.append(error.localizedDescription) }
        do { try await independentClosingDay(root.appendingPathComponent("archive")) }
        catch { failures.append(error.localizedDescription) }
        guard failures.isEmpty else { throw WorkspaceIssue(failures.joined(separator: "\n")) }
        print("장소 정정의 연쇄 반영과 독립적인 휴관 설명 보존 검증 통과")
    }

    private static func require(_ value: Bool, _ message: String) throws {
        guard value else { throw WorkspaceIssue(message) }
    }

    private static func settle(_ work: Workspace) async throws {
        let deadline = Date().addingTimeInterval(20)
        while work.isProjecting || work.answering || !work.extracting.isEmpty {
            guard Date() < deadline else { throw WorkspaceIssue("작업 시간 초과") }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        if let error = work.errorMessage ?? work.wikiWarning ?? work.indexWarning { throw WorkspaceIssue(error) }
    }

    @discardableResult private static func save(_ text: String, reply: String, in work: Workspace,
                                                model: ProvenanceModel) async throws -> Note {
        model.reply = reply
        work.draft = text
        guard let id = await work.saveDraft() else { throw WorkspaceIssue("기록 저장 실패") }
        try await settle(work)
        return work.notes.first { $0.id == id }!
    }

    private static func saveAndCorrectVenue(in work: Workspace, model: ProvenanceModel) async throws
        -> (original: Note, rehearsal: Note, team: Note, stale: PriorFactEvidence) {
        let original = try await save("개관식은 본관에서 연다.", reply: """
            {"nodes":[{"id":"a","name":"개관식"},{"id":"b","name":"본관"}],"todos":[],"questions":[],
             "edges":[{"from":"a","to":"b","predicate":"장소","evidence":"개관식은 본관에서 연다."}]}
            """, in: work, model: model)
        // The one prior fact has handle p1. Later, resolve the wiki source by its actual persisted identity.
        let rehearsal = try await save("리허설은 개관식과 같은 건물에서 진행한다.", reply: """
            {"nodes":[{"id":"r","name":"리허설"},{"id":"b","name":"본관"}],"todos":[],"questions":[],
             "edges":[{"id":"venue","from":"r","to":"b","predicate":"장소","basis":"inferred","support":["p1"],
                       "evidence":"개관식과 같은 건물에서 진행한다."}],
             "wikiEntries":[{"title":"리허설","summary":"리허설 장소는 본관이다.","evidence":"리허설은 개관식과 같은 건물에서 진행한다.","support":["venue"]}]}
            """, in: work, model: model)
        try require(rehearsal.wikiEntries.count == 1 && rehearsal.facts.first?.needsReview == false, "정정 전 리허설 설명이 유효해야 합니다")
        let team = try await save("안내팀은 리허설 장소에 모인다.", reply: #"{"nodes":[],"edges":[],"todos":[],"questions":[]}"#, in: work, model: model)
        struct Input: Decodable {
            struct Context: Decodable {
                struct Candidate: Decodable { let id: String; let source: PriorFactEvidence }
                let priorFacts: [Candidate]
            }
            let context: Context
        }
        let input = try ModelJSON.decode(Input.self, from: model.extractionInput)
        guard let support = input.context.priorFacts.first(where: { $0.source.factID == rehearsal.wikiEntries[0].sourceID }) else {
            throw WorkspaceIssue("유효한 리허설 위키 설명이 다음 정제의 근거 후보에 없습니다")
        }
        model.reply = """
            {"nodes":[{"id":"t","name":"안내팀"},{"id":"m","name":"본관"}],"todos":[],"questions":[],
             "edges":[{"from":"t","to":"m","predicate":"집합 장소","basis":"inferred","support":["\(support.id)"],"evidence":"리허설 장소에 모인다."}],
             "wikiEntries":[{"title":"안내팀","summary":"안내팀은 본관에 집합한다.","evidence":"안내팀은 리허설 장소에 모인다.","support":["\(support.id)"]}]}
            """
        work.extract(team.id)
        try await settle(work)
        try require(work.graphEdges?.count == 3 && work.notes.first { $0.id == team.id }?.wikiEntries.count == 1, "정정 전 안내팀까지 근거가 이어져야 합니다")
        let passage = work.wikiPages.first { $0.name == "안내팀" }!.passages[0]
        let excerpt = WikiExcerpt(name: "안내팀", claims: [], passages: [passage])
        try require(Set(excerpt.sourceNoteIDs) == [original.id, rehearsal.id, team.id],
                    "위키 설명만 읽어도 최초 장소 기록까지 추적할 수 있어야 합니다")
        let selfDependent = WikiRetrieval.select(query: "안내팀", preferredNames: [], pages: work.wikiPages, excludingNoteIDs: [original.id])
        try require(!selfDependent.flatMap(\.passages).contains { $0.text == passage.text },
                    "원문 재정제에 자신으로부터 파생한 설명을 돌려주면 안 됩니다")
        model.reply = """
            {"nodes":[{"id":"a","name":"개관식"},{"id":"b","name":"별관"}],"todos":[],"questions":[],
             "edges":[{"from":"a","to":"b","predicate":"장소","evidence":"개관식은 별관에서 연다."}]}
            """
        work.edit(original, text: "개관식은 별관에서 연다.")
        try await settle(work)
        return (original, rehearsal, team, support.source)
    }

    private static func correctedVenue(_ root: URL) async throws {
        let model = ProvenanceModel()
        let (original, rehearsal, team, stale) = try await saveAndCorrectVenue(in: Workspace(models: model, directory: root), model: model)
        let reopened = Workspace(models: model, directory: root)
        try await settle(reopened)
        for id in [rehearsal.id, team.id] {
            let note = reopened.notes.first { $0.id == id }!
            try require(note.wikiEntries.isEmpty && note.facts.first?.needsReview == true,
                        "장소 정정 후 리허설·안내팀의 옛 설명과 추론은 보류되어야 합니다")
        }
        try require(reopened.graphEdges == [GraphEdge(subject: "개관식", relation: "장소", object: "별관", noteID: original.id,
                                                      subjectID: original.facts[0].subjectConcept!.id,
                                                      objectID: reopened.wikiPages.first { $0.name == "별관" }!.id)], "재실행 후 그래프에 옛 장소가 남았습니다")
        let pages = try FileManager.default.contentsOfDirectory(at: reopened.wikiDirectory.appendingPathComponent("pages"), includingPropertiesForKeys: nil)
        let markdown = try pages.map { try String(contentsOf: $0, encoding: .utf8) }.joined()
        try require(!markdown.contains("본관") && markdown.contains("별관"), "위키 파일에 정정이 반영되지 않았습니다")
        reopened.select(team.id)
        reopened.startMode(.question)
        reopened.question = "안내팀과 리허설 장소는?"
        reopened.ask()
        try await settle(reopened)
        try require(!model.answerInput.contains("본관"), "답변 작성 자료에 옛 장소가 남았습니다")
        _ = try await save("안내팀과 리허설 장소를 확인한다.", reply: #"{"nodes":[],"edges":[],"todos":[],"questions":[]}"#, in: reopened, model: model)
        try require(!model.extractionInput.contains("본관"), "다음 정제에 옛 장소가 근거로 제공됐습니다")
        let library = try Library(path: root.appendingPathComponent("library.sqlite3").path)
        let late = WikiEntry(title: "안내팀", summary: "안내팀은 본관에 집합한다.", evidence: team.text, priorEvidence: [stale])
        try require((try? library.apply(id: team.id, version: 1, extraction: Extraction(facts: [], todos: [], wikiEntries: [late]))) == nil,
                    "정정 전에 받은 응답도 저장 시점에 재검증해야 합니다")
    }

    private static func independentClosingDay(_ root: URL) async throws {
        let model = ProvenanceModel(), raw = "기록관은 동문에 있고 화요일은 휴관한다."
        let work = Workspace(models: model, directory: root)
        let batch = """
            {"nodes":[{"id":"a","name":"기록관"},{"id":"b","name":"동문"}],"questions":[],"todos":[],
             "edges":[{"id":"location","from":"a","to":"b","predicate":"위치","evidence":"\(raw)"}],
             "wikiEntries":[{"title":"기록관","summary":"기록관의 정기 휴관일은 화요일이다.","evidence":"화요일은 휴관한다.","support":[]},
                            {"title":"기록관","summary":"기록관의 위치는 동문이다.","evidence":"기록관은 동문에 있고","support":["location"]}]}
            """
        let archive = try await save(raw, reply: batch, in: work, model: model)
        try require(archive.wikiEntries.count == 2, "제외 전 두 설명이 모두 필요합니다")
        work.excludeFact(noteID: archive.id, id: archive.facts[0].id)
        try await settle(work)
        try require(work.selected?.wikiEntries.map(\.summary) == ["기록관의 정기 휴관일은 화요일이다."],
                    "위치 관계를 제외하는 즉시 휴관 설명만 남아야 합니다")
        model.reply = batch
        work.extract(archive.id)
        try await settle(work)
        let kept = work.wikiPages.first { $0.name == "기록관" }?.passages.map(\.text)
        try require(kept == ["기록관의 정기 휴관일은 화요일이다."] && work.graphEdges == [],
                    "위치만 제외한 뒤 재정제해도 화요일 휴관 설명은 남아야 합니다")
        work.select(nil)
        work.startMode(.question)
        work.question = "기록관 휴관일"
        work.ask()
        try await settle(work)
        try require(model.answerInput.contains("기록관의 정기 휴관일은 화요일이다.") && !model.answerInput.contains("기록관의 위치는 동문이다."),
                    "질문의 위키 자료에는 독립적인 휴관 설명만 남아야 합니다")
        work.undoExclusion()
        try await settle(work)
        try require(work.wikiPages.first { $0.name == "기록관" }?.passages.count == 2, "제외 취소 후 위치 설명이 복원되어야 합니다")
    }
}
