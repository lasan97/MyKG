import Foundation

@MainActor
private final class ScriptedModels: ModelCalling {
    var configured = false
    var autoInterpret = false
    var usesReviewer = true
    var usesLayaJudge = false
    var layaDrafts: [[AnswerPoint]] = []
    func reviewWithLaya(_ points: [AnswerPoint]) async throws -> [AnswerPoint] {
        layaDrafts.append(points)
        return []
    }
    var calls: [ModelRole] = []
    var extraction = ""
    var extractionResponse: ((String) async throws -> String)?
    var extractionInput = ""
    var reply = ""
    var answerInput = ""
    var fail = false
    func isConfigured(_ role: ModelRole) -> Bool { configured }
    func request(_ role: ModelRole, system: String, user: String) async throws -> String {
        calls.append(role)
        if fail { throw WorkspaceIssue("테스트 연결 오류") }
        switch role {
        case .extraction:
            extractionInput = user
            return try await extractionResponse?(user) ?? extraction
        case .answer: answerInput = user; return reply
        case .review: return reply
        }
    }
}

@main
enum WorkspaceChecks {
    @MainActor
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mykg-test-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try await checkArchiveSearch(in: root.appendingPathComponent("archive-search"))
        try await checkArchiveTopics(in: root.appendingPathComponent("archive-topics"))
        let models = ScriptedModels()
        let workspace = Workspace(models: models, directory: root)
        let a = "월말 정산은 출고일을 쓴다. 금요일까지 점검표를 보낸다."
        let b = "감사보고서는 월말 정산을 인용한다."
        workspace.draft = a
        let first = await workspace.saveDraft()!
        precondition(workspace.notes.count == 1 && !workspace.selected!.extracted && models.calls.isEmpty)
        models.configured = true
        models.extraction = """
            {"nodes":[{"id":"a","name":"월말 정산"},{"id":"b","name":"출고일"}],
             "edges":[{"from":"a","predicate":"기준","to":"b","evidence":"월말 정산은 출고일을 쓴다."}],
             "todos":[{"title":"점검표 보내기","evidence":"금요일까지 점검표를 보낸다.","due":"금요일까지"}],"questions":[]}
            """
        workspace.resumePendingExtractions()
        try await wait { workspace.extracting.isEmpty }
        precondition(workspace.selected?.facts.first?.subject == "월말 정산", workspace.errorMessage ?? "노드 참조를 해석해야 합니다")
        let todo = workspace.selected!.todos[0]
        workspace.toggle(todo, noteID: first)
        models.extractionResponse = { input in
            let request = try JSONSerialization.jsonObject(with: Data(input.utf8)) as! [String: Any]
            let context = request["context"] as! [String: Any]
            let existing = context["existingNodes"] as! [[String: Any]]
            guard let close = existing.first(where: { $0["name"] as? String == "월말 정산" })?["id"] as? String else {
                throw WorkspaceIssue("기존 정산 개념을 찾지 못했습니다.")
            }
            return """
                {"nodes":[{"id":"report","name":"감사보고서"}],
                 "edges":[{"from":"report","predicate":"인용","to":"\(close)","evidence":"감사보고서는 월말 정산을 인용한다."}],"todos":[],"questions":[]}
                """
        }
        workspace.draft = b
        let second = await workspace.saveDraft()!
        try await wait { workspace.extracting.isEmpty }
        models.extractionResponse = nil
        struct Reply: Encodable { let points: [AnswerPoint] }
        models.reply = try ModelJSON.string(Reply(points: [
            AnswerPoint(statement: "감사보고서의 인용을 확인하세요.", sourceID: second, quote: b),
            AnswerPoint(statement: "원문에 없는 내용", sourceID: second, quote: "팀장이 승인했다.")
        ]))
        workspace.select(first)
        workspace.startMode(.impact)
        workspace.question = "바꾸면?"
        workspace.ask()
        try await wait { !workspace.answering }
        precondition(workspace.errorMessage == nil, workspace.errorMessage ?? "")
        precondition(models.answerInput.contains(second), "공통 개념으로 이웃한 기록이 답변 컨텍스트에 필요합니다")
        precondition(workspace.answer?.count == 1 && workspace.answer?.first?.sourceID == second)
        precondition(models.calls.suffix(2) == [.answer, .review])
        precondition(workspace.notes.count == 2 && workspace.selected?.version == 1)
        models.usesLayaJudge = true
        workspace.ask()
        try await wait { !workspace.answering }
        precondition(models.layaDrafts.count == 1 && models.layaDrafts[0].map(\.sourceID) == [second])
        precondition(workspace.answer?.isEmpty == true && workspace.layaReviewSummary != nil)
        precondition(models.calls.last == .answer)
        workspace.startMode(.question)
        workspace.ask()
        try await wait { !workspace.answering }
        precondition(models.layaDrafts.count == 2 && workspace.answer?.isEmpty == true)
        models.usesReviewer = false
        workspace.ask()
        try await wait { !workspace.answering }
        precondition(models.layaDrafts.count == 2 && workspace.answer?.first?.sourceID == second)
        precondition(workspace.layaReviewSummary == nil)
        models.usesReviewer = true
        models.usesLayaJudge = false
        workspace.select(second)
        precondition(workspace.selected?.text == b)
        let reopened = try Library(path: root.appendingPathComponent("library.sqlite3").path)
        let stored = try reopened.all()
        precondition(stored.first(where: { $0.id == first })?.todos.first?.done == true)
        models.fail = true
        workspace.draft = "연결 오류 중에 보관할 기록"
        let failed = await workspace.saveDraft()!
        try await wait { workspace.extracting.isEmpty }
        precondition(workspace.errorMessage != nil && workspace.selected?.extracted == false)
        workspace.errorMessage = nil
        models.fail = false
        models.extraction = #"{"nodes":[],"edges":[],"todos":[],"questions":[]}"#
        workspace.extract(failed)
        try await wait { workspace.extracting.isEmpty }
        precondition(workspace.selected?.extracted == true && workspace.errorMessage == nil)
        workspace.select(first)
        workspace.excludeTodo(noteID: first, id: todo.id)
        precondition(workspace.selected?.todos.isEmpty == true)
        workspace.undoExclusion()
        precondition(workspace.selected?.todos.first?.done == true)
        let broken = root.appendingPathComponent("broken-index")
        try FileManager.default.createDirectory(at: broken, withIntermediateDirectories: true)
        try Data("invalid database".utf8).write(to: broken.appendingPathComponent("relations.lbug"))
        models.configured = false
        let fallback = Workspace(models: models, directory: broken)
        fallback.draft = a
        let fallbackID = await fallback.saveDraft()!
        models.configured = true
        models.reply = try ModelJSON.string(Reply(points: [AnswerPoint(statement: "출고일을 확인하세요.", sourceID: fallbackID, quote: "출고일")]))
        fallback.startMode(.question)
        fallback.question = "기준은?"
        fallback.ask()
        try await wait { !fallback.answering }
        precondition(fallback.indexWarning != nil && fallback.answer?.first?.sourceID == fallbackID)
        try await checkAttachments(in: root.appendingPathComponent("attachments-test"))
        try await checkInterpretationModes(in: root.appendingPathComponent("manual"))
        try await checkGraphProperties(in: root.appendingPathComponent("properties"))
        try await checkExistingKnowledge(in: root.appendingPathComponent("existing-knowledge"))
        try await checkPriorMeaning(in: root.appendingPathComponent("prior-meaning"))
        try await checkSequentialSaves(in: root.appendingPathComponent("consecutive"))
        try await checkWiki(in: root.appendingPathComponent("wiki-workspace"))
        print("키 없는 저장 → 정제 → 그래프 기반 변경 검토 → 검토 모델 → 원문 조회, 실패 후 재시도 통과")
    }

    @MainActor
    private static func checkAttachments(in root: URL) async throws {
        let models = ScriptedModels()
        models.configured = true
        let workspace = Workspace(models: models, directory: root)
        let originals = root.appendingPathComponent("originals")
        let a = originals.appendingPathComponent("a/자료.bin")
        let b = originals.appendingPathComponent("b/자료.bin")
        for url in [a, b] {
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        }
        try Data([0, 255]).write(to: a)
        workspace.addDraftFiles([a, b, a])
        workspace.draft = "보존할 초안"
        let failed = await workspace.saveDraft()
        precondition(failed == nil && workspace.notes.isEmpty && workspace.errorMessage != nil)
        precondition(workspace.draft == "보존할 초안" && workspace.draftAttachments.map(\.id) == [a.absoluteString, b.absoluteString])
        let partialCopies = try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("attachments").path)
        precondition(partialCopies.isEmpty)
        workspace.errorMessage = nil
        workspace.removeDraftAttachment(.file(b))
        precondition(workspace.draftAttachments.map(\.id) == [a.absoluteString])
        try Data().write(to: b)
        workspace.addDraftFiles([b])
        workspace.draft = "  "
        let saved = await workspace.saveDraft()
        guard let id = saved, let note = workspace.selected else { throw WorkspaceIssue("첨부만 있는 기록 저장 실패") }
        precondition(note.text.isEmpty && note.displayTitle == "자료.bin")
        precondition(workspace.draftAttachments.isEmpty && workspace.draft.isEmpty && workspace.extracting.isEmpty)
        workspace.draft = "작성 중인 메모"
        workspace.showArchive()
        precondition(workspace.page == .archive && workspace.draft == "작성 중인 메모")
        precondition(workspace.notes(matching: " 자료.BIN ").map(\.id) == [id])
        precondition(workspace.notes(matching: "없는 파일").isEmpty)
        workspace.select(id)
        workspace.startMode(.question)
        precondition(workspace.selection == id)
        workspace.showQuestions()
        precondition(workspace.mode == .question && workspace.page == .notebook && workspace.selection == nil)
        precondition(workspace.draft == "작성 중인 메모")
        let textFile = originals.appendingPathComponent("원본.txt")
        try Data("첨부에만 있는 문장".utf8).write(to: textFile)
        workspace.addDraftFiles([textFile])
        workspace.draft = "회의 자료를 보관한다.\n금요일에 회계팀으로 보낸다."
        models.extraction = #"{"nodes":[],"edges":[],"todos":[],"questions":[]}"#
        let second = await workspace.saveDraft()
        try await wait { workspace.extracting.isEmpty && !workspace.isProjecting }
        precondition(second != nil && workspace.selected?.attachments.map(\.name) == ["원본.txt"])
        precondition(workspace.selected?.displayTitle == "회의 자료를 보관한다.")
        precondition(workspace.notes(matching: "회계팀").map(\.id) == [second!])
        precondition(models.calls == [.extraction] && models.extractionInput.contains("회의 자료를 보관한다."))
        precondition(!models.extractionInput.contains("첨부에만 있는 문장") && !models.extractionInput.contains("원본.txt"))
        try FileManager.default.removeItem(at: originals)
        workspace.edit(note, text: "첨부한 자료 설명")
        try await wait { workspace.extracting.isEmpty && !workspace.isProjecting }
        let reopened = Workspace(models: models, directory: root)
        reopened.select(id)
        let attachments = reopened.selected!.attachments
        precondition(attachments.map(\.name) == ["자료.bin", "자료.bin"])
        let contents = try attachments.map { try Data(contentsOf: reopened.fileURL(for: $0, noteID: id)) }
        precondition(contents == [Data([0, 255]), Data()])
        precondition(reopened.selected?.displayTitle == "첨부한 자료 설명")
    }

    @MainActor
    private static func checkInterpretationModes(in root: URL) async throws {
        let models = ScriptedModels()
        models.configured = true
        models.autoInterpret = true
        models.usesReviewer = false
        let workspace = Workspace(models: models, directory: root)
        let source = "LEDGER는 거래 헤더야. KIND로 구분해."
        let partial = """
            {"nodes":[{"id":"t","name":"LEDGER"},{"id":"r","name":"거래 헤더"}],
             "edges":[{"from":"t","predicate":"역할","to":"r","evidence":"LEDGER는 거래 헤더야."}],
             "todos":[],"questions":["KIND가 구분하는 대상은 무엇인가요?"]}
            """
        models.extraction = partial
        workspace.draft = source
        let id = await workspace.saveDraft()!
        try await wait { workspace.extracting.isEmpty && !workspace.isProjecting }
        precondition(workspace.selected?.extracted == true && workspace.selected?.facts.count == 1 &&
                     workspace.selected?.clarifications.isEmpty == true && models.calls == [.extraction])
        models.extraction = #"{"nodes":[{"id":"k","name":"KIND"}],"edges":[],"todos":[],"questions":[]}"#
        workspace.extract(id)
        try await wait { workspace.extracting.isEmpty }
        precondition(workspace.selected?.clarifications.isEmpty == true, "자동 해석에서는 앱이 만드는 질문도 생략합니다")
        models.autoInterpret = false
        models.extraction = partial
        workspace.edit(workspace.selected!, text: source + " 오늘 기록.")
        try await wait { workspace.extracting.isEmpty && !workspace.isProjecting }
        precondition(workspace.selected?.clarifications.first?.question.contains("KIND") == true)
        let saved = workspace.selected!.facts[0]
        let edge = GraphEdge(subject: "LEDGER", relation: "역할", object: "거래 헤더", noteID: id,
                             subjectID: saved.subjectConcept!.id, objectID: saved.objectConcept!.id)
        precondition(workspace.graphEdges == [edge])
        let note = workspace.selected!
        let answer = "KIND는 매입과 매출을 구분해."
        models.extraction = """
            {"nodes":[{"id":"t","name":"LEDGER"},{"id":"r","name":"거래 헤더"},
                      {"id":"k","name":"KIND"},{"id":"s","name":"거래 유형"}],
             "edges":[{"from":"t","predicate":"역할","to":"r","evidence":"LEDGER는 거래 헤더야."},
                      {"from":"k","predicate":"구분 대상","to":"s","evidence":"KIND는 매입과 매출을 구분해."}],
             "todos":[],"questions":[]}
            """
        workspace.answerClarification(note.clarifications[0], in: note, answer: answer)
        try await wait { workspace.extracting.isEmpty && !workspace.isProjecting }
        precondition(workspace.graphEdges?.count == 2 && workspace.selected?.clarifications.first?.answer == answer)
        precondition(models.extractionInput.contains(answer) && models.extractionInput.contains("KIND가 구분하는 대상"))
        let field = workspace.selected!.facts.first { $0.subject == "KIND" }!
        workspace.excludeFact(noteID: id, id: field.id)
        try await wait { !workspace.isProjecting }
        precondition(workspace.graphEdges == [edge])
        workspace.undoExclusion()
        try await wait { !workspace.isProjecting }
        precondition(workspace.graphEdges?.count == 2)
        models.extraction = partial.replacingOccurrences(of: #""to":"r""#, with: #""to":"missing""#)
        workspace.extract(id)
        try await wait { workspace.extracting.isEmpty }
        precondition(workspace.errorMessage != nil && workspace.graphEdges?.count == 2 && workspace.selected?.facts.count == 2)
        workspace.errorMessage = nil
        workspace.showGraph()
        precondition(workspace.page == .graph)

        models.extraction = partial
        workspace.edit(workspace.selected!, text: source + " 다시 확인.")
        try await wait { workspace.extracting.isEmpty }
        let edited = workspace.selected!
        precondition(edited.extracted && edited.clarifications.first?.answer == nil)
        let calls = models.calls.count
        workspace.answerClarification(edited.clarifications[0], in: edited, answer: answer)
        try await wait { workspace.extracting.isEmpty }
        precondition(models.calls.count == calls + 1 && workspace.selected?.extracted == true)
    }

    @MainActor
    private static func checkGraphProperties(in root: URL) async throws {
        let models = ScriptedModels()
        models.configured = true
        let workspace = Workspace(models: models, directory: root)
        workspace.draft = "독서회 정원은 12명이다. 민지가 3월부터 진행한다. 전시회 입장료는 무료다."
        models.extraction = """
            {"nodes":[{"id":"club","name":"독서회"},{"id":"host","name":"민지"},{"id":"show","name":"전시회"}],
             "edges":[{"id":"hosts","from":"host","predicate":"진행","to":"club","evidence":"민지가 3월부터 진행한다."}],
             "properties":[{"owner":"club","key":"정원","value":"12명","evidence":"독서회 정원은 12명이다."},
                           {"owner":"hosts","key":"시작 시점","value":"3월","evidence":"민지가 3월부터 진행한다."},
                           {"owner":"show","key":"입장료","value":"무료","evidence":"전시회 입장료는 무료다."}],
             "todos":[],"questions":[]}
            """
        let id = await workspace.saveDraft()!
        try await wait { workspace.extracting.isEmpty && !workspace.isProjecting }
        precondition(workspace.errorMessage == nil && workspace.indexWarning == nil, workspace.errorMessage ?? workspace.indexWarning ?? "")
        let properties = workspace.graphProperties
        precondition(properties.count == 3 && workspace.graphIDs?.count == 3 && workspace.graphEdges?.count == 1)
        precondition(properties.contains { $0.subject == "전시회" && $0.relation == nil && $0.value == "무료" })
        precondition(properties.contains { $0.subject == "민지" && $0.relation == "진행" && $0.value == "3월" && $0.noteID == id })
        let stored = try Library(path: root.appendingPathComponent("library.sqlite3").path).all()[0]
        let edge = stored.facts[0]
        precondition(stored.wikiEntries.first { $0.property?.value == "3월" }?.property?.edgeID == edge.id)
        precondition(workspace.wikiPages.first { $0.name == "전시회" }?.passages.contains { $0.text.contains("무료") } == true)
        workspace.excludeFact(noteID: id, id: edge.id)
        try await wait { !workspace.isProjecting }
        precondition(workspace.graphEdges == [] && Set(workspace.graphProperties.map(\.value)) == ["12명", "무료"])
        workspace.undoExclusion()
        try await wait { !workspace.isProjecting }
        precondition(Set(workspace.graphProperties) == Set(properties))
        models.extraction = #"{"nodes":[],"edges":[],"properties":[],"todos":[],"questions":[]}"#
        workspace.edit(workspace.selected!, text: "모임 계획을 다시 세운다.")
        try await wait { workspace.extracting.isEmpty && !workspace.isProjecting }
        precondition(workspace.graphProperties.isEmpty && workspace.wikiPages.isEmpty)
    }

    @MainActor
    private static func checkExistingKnowledge(in root: URL) async throws {
        let models = ScriptedModels()
        models.configured = true
        models.autoInterpret = true
        let workspace = Workspace(models: models, directory: root)
        workspace.draft = """
            시스템의 DB구조를 기본 EX_T_DEMOX 같은 형식으로 가져간다.
            EX_M_DEMOX도 있다 M은 마스터를 뜻하는것 같다
            EX_M_DEMOX040은 제품이다.
            EX_M_DEMOX060은 사용자 정보이다.
            """
        models.extraction = """
            {"nodes":[{"id":"p","name":"EX_T_DEMOX"},{"id":"t","name":"DB 테이블"},
                      {"id":"m40","name":"EX_M_DEMOX040"},{"id":"p40","name":"제품"},
                      {"id":"m60","name":"EX_M_DEMOX060"},{"id":"p60","name":"사용자 정보"}],
             "edges":[{"from":"t","predicate":"명명 방식","to":"p","evidence":"시스템의 DB구조를 기본 EX_T_DEMOX 같은 형식으로 가져간다."},
                      {"from":"m40","predicate":"저장 대상","to":"p40","evidence":"EX_M_DEMOX040은 제품이다."},
                      {"from":"m60","predicate":"저장 대상","to":"p60","evidence":"EX_M_DEMOX060은 사용자 정보이다."}],
             "todos":[],"questions":["M이 마스터라는 뜻인가요?"]}
            """
        let first = await workspace.saveDraft()!
        try await wait { workspace.extracting.isEmpty && !workspace.isProjecting }
        precondition(workspace.selected?.facts.count == 3)

        workspace.draft = "EX_T_DEMOX120은 매출 아이템이고 EX_T_DEMOX130은 매입/매출 헤더다."
        struct Request: Decodable {
            struct Context: Decodable {
                struct Node: Decodable { let id, name: String }
                struct Prior: Decodable {
                    struct Source: Decodable { let noteID, subject, relation, object, quote: String }
                    let id: String
                    let source: Source
                }
                let existingNodes: [Node]
                let priorFacts: [Prior]
            }
            let context: Context
        }
        models.extractionResponse = { input in
            guard let data = try? JSONDecoder().decode(Request.self, from: Data(input.utf8)),
                  let kind = data.context.existingNodes.first(where: { $0.name == "DB 테이블" }),
                  let rule = data.context.priorFacts.first(where: { $0.source.noteID == first && $0.source.object == "EX_T_DEMOX" })
            else { throw WorkspaceIssue("새 식별자의 명명 규칙과 기존 분류 노드가 정제 요청에 없습니다.") }
            return """
                {"nodes":[{"id":"s","name":"EX_T_DEMOX120"},{"id":"h","name":"EX_T_DEMOX130"},
                          {"id":"i","name":"매출 아이템"},{"id":"r","name":"매입/매출 헤더"}],
                 "edges":[{"from":"s","predicate":"종류","to":"\(kind.id)","basis":"inferred","support":["\(rule.id)"],"evidence":"EX_T_DEMOX120은 매출 아이템이고"},
                          {"from":"h","predicate":"종류","to":"\(kind.id)","basis":"inferred","support":["\(rule.id)"],"evidence":"EX_T_DEMOX130은 매입/매출 헤더다."},
                          {"from":"s","predicate":"역할","to":"i","evidence":"매출 아이템이고"},
                          {"from":"h","predicate":"역할","to":"r","evidence":"매입/매출 헤더다."}],
                 "todos":[],"questions":[]}
                """
        }
        let second = await workspace.saveDraft()!
        try await wait { workspace.extracting.isEmpty && !workspace.isProjecting }
        precondition(workspace.errorMessage == nil, workspace.errorMessage ?? "")
        let links = workspace.graphEdges!.filter { $0.noteID == second }
        precondition(links.count == 4 && Set(links.filter { $0.object == "DB 테이블" }.map(\.subject)) == ["EX_T_DEMOX120", "EX_T_DEMOX130"])
        precondition(links.allSatisfy { !$0.subject.hasPrefix("EX_M") })
        let reopened = try Library(path: root.appendingPathComponent("library.sqlite3").path).all()
        let stored = reopened.first { $0.id == second }!.facts
        precondition(stored.filter { $0.relation == "종류" }.allSatisfy { $0.priorEvidence.map(\.noteID) == [first] })
        precondition(stored.filter { $0.relation == "역할" }.allSatisfy { $0.priorEvidence.isEmpty })
        let rule = reopened.first { $0.id == first }!.facts.first { $0.object == "EX_T_DEMOX" }!
        workspace.excludeFact(noteID: first, id: rule.id)
        try await wait { !workspace.isProjecting }
        precondition(workspace.graphEdges!.filter { $0.noteID == second }.allSatisfy { $0.relation == "역할" })
        precondition(workspace.selected!.facts.filter(\.needsReview).count == 2)
        workspace.undoExclusion()
        try await wait { !workspace.isProjecting }
        precondition(Set(workspace.graphEdges!.filter { $0.noteID == second }) == Set(links))
    }

    @MainActor
    private static func checkPriorMeaning(in root: URL) async throws {
        let models = ScriptedModels()
        models.configured = true
        models.autoInterpret = true
        let workspace = Workspace(models: models, directory: root)
        workspace.draft = "환불 요청은 재무팀에서 승인한다."
        models.extraction = """
            {"nodes":[{"id":"a","name":"환불 요청"},{"id":"b","name":"재무팀"}],
             "edges":[{"from":"a","predicate":"승인 담당","to":"b","evidence":"환불 요청은 재무팀에서 승인한다."}],
             "questions":[],"todos":[]}
            """
        let policy = await workspace.saveDraft()!
        try await wait { workspace.extracting.isEmpty }
        workspace.draft = "민지 건은 결제한 돈을 돌려받고 싶다는 내용이야."
        struct Envelope: Decodable {
            struct Entry: Decodable { let id, subject, relation, object: String }
            struct Context: Decodable {
                struct Node: Decodable { let id, name: String }
                struct Fact: Decodable { let id: String; let source: PriorFactEvidence }
                let existingNodes: [Node]
                let priorFacts: [Fact]
            }
            let catalog: [Entry]?
            let context: Context
        }
        var calls = 0
        models.extractionResponse = { input in
            calls += 1
            let envelope = try JSONDecoder().decode(Envelope.self, from: Data(input.utf8))
            if calls == 1 {
                guard let entry = envelope.catalog?.first(where: { $0.subject == "환불 요청" && $0.object == "재무팀" }),
                      envelope.context.priorFacts.isEmpty, !input.contains("환불 요청은 재무팀에서 승인한다.") else {
                    throw WorkspaceIssue("표현이 다른 기존 지식을 찾을 수 있는 관계 목록이 없습니다.")
                }
                return #"{"lookup":{"ids":["\#(entry.id)"],"terms":[]}}"#
            }
            guard let fact = envelope.context.priorFacts.first(where: { $0.source.noteID == policy }),
                  let team = envelope.context.existingNodes.first(where: { $0.name == "재무팀" }),
                  let refund = envelope.context.existingNodes.first(where: { $0.name == "환불 요청" }) else {
                throw WorkspaceIssue("선택한 이전 근거와 노드를 다시 읽지 못했습니다.")
            }
            return """
                {"nodes":[{"id":"n","name":"민지 건"}],
                 "edges":[{"from":"n","predicate":"요청 유형","to":"\(refund.id)","basis":"direct","evidence":"결제한 돈을 돌려받고 싶다는 내용이야."},
                          {"from":"n","predicate":"승인 담당","to":"\(team.id)","basis":"inferred","support":["\(fact.id)"],"evidence":"민지 건은 결제한 돈을 돌려받고 싶다는 내용이야."}],
                 "questions":[],"todos":[]}
                """
        }
        let caseID = await workspace.saveDraft()!
        try await wait { workspace.extracting.isEmpty && !workspace.isProjecting }
        precondition(workspace.errorMessage == nil, workspace.errorMessage ?? "")
        precondition(calls == 2 && workspace.selected?.facts.count == 2)
        let approver = workspace.selected!.facts.first { $0.object == "재무팀" }!
        precondition(approver.priorEvidence.map(\.noteID) == [policy])
        let refundID = workspace.wikiPages.first { $0.name == "환불 요청" }!.id
        precondition(workspace.graphEdges!.contains { $0.subject == "민지 건" && $0.relation == "요청 유형" && $0.objectID == refundID && $0.noteID == caseID })
    }

    @MainActor
    private static func checkSequentialSaves(in root: URL) async throws {
        let models = ScriptedModels()
        models.configured = true
        let workspace = Workspace(models: models, directory: root)
        var firstRequest: CheckedContinuation<Void, Never>?
        var requestCount = 0
        models.extractionResponse = { _ in
            requestCount += 1
            if requestCount == 1 {
                await withCheckedContinuation { firstRequest = $0 }
                return """
                    {"nodes":[{"id":"t","name":"문서"},{"id":"p","name":"DOC_FORM"}],
                     "edges":[{"from":"t","predicate":"식별자 접두어","to":"p","evidence":"문서의 접두어는 DOC_FORM이다."}],
                     "questions":[],"todos":[]}
                    """
            }
            return #"{"nodes":[],"edges":[],"questions":[],"todos":[]}"#
        }
        workspace.draft = "문서의 접두어는 DOC_FORM이다."
        let first = await workspace.saveDraft()!
        try await wait { firstRequest != nil }
        workspace.draft = "DOC_FORM120은 입고 명세다."
        _ = await workspace.saveDraft()
        await Task.yield()
        firstRequest?.resume()
        try await wait { workspace.extracting.isEmpty }
        precondition(models.calls.count == 2 && models.extractionInput.contains(first),
                     "연속 저장 시 뒤의 정제 요청에 앞서 저장한 명명 규칙이 필요합니다.")
    }

    @MainActor
    private static func checkWiki(in root: URL) async throws {
        let models = ScriptedModels()
        models.configured = true
        models.usesReviewer = false
        let workspace = Workspace(models: models, directory: root)
        models.extraction = """
            {"nodes":[],"edges":[],"todos":[],"questions":[],"wikiEntries":[{"title":"반려동물 쉼터","summary":"행사 중 동물이 휴식하는 공간을 뜻한다.","evidence":"행사 중에 동물들이 쉬는 곳이야","support":[]}]}
            """
        workspace.draft = "우리끼리 쓰는 말인데, 행사 중에 동물들이 쉬는 곳이야."
        let origin = await workspace.saveDraft()!
        try await wait { workspace.extracting.isEmpty && !workspace.isProjecting }
        precondition(workspace.wikiPages.map(\.name) == ["반려동물 쉼터"] && workspace.graphEdges == [])
        let indexFile = workspace.wikiDirectory.appendingPathComponent("index.md")
        let markdown = try String(contentsOf: indexFile, encoding: .utf8)
        precondition(markdown.contains("반려동물 쉼터"))
        workspace.select(nil)
        workspace.startMode(.question)
        workspace.question = "반려동물 쉼터?"
        models.reply = #"{"points":[]}"#
        workspace.ask()
        try await wait { !workspace.answering }
        precondition(models.answerInput.contains("행사 중 동물이 휴식하는 공간을 뜻한다.") && models.answerInput.contains(origin))
        models.extractionResponse = { input in
            let json = try JSONSerialization.jsonObject(with: Data(input.utf8)) as? [String: Any]
            let context = json?["context"] as? [String: Any]
            let nodes = context?["existingNodes"] as? [[String: Any]]
            let facts = context?["priorFacts"] as? [[String: Any]]
            guard let page = nodes?.first(where: { $0["name"] as? String == "반려동물 쉼터" }),
                  page["inGraph"] as? Bool == false, let ref = page["id"] as? String,
                  let fact = facts?.first(where: { ($0["source"] as? [String: Any])?["noteID"] as? String == origin }),
                  let support = fact["id"] as? String else { throw WorkspaceIssue("위키 문서와 그 원문 근거가 필요합니다.") }
            return """
                {"nodes":[{"id":"n1","name":"별관"}],"edges":[{"from":"n1","predicate":"예정 용도","to":"\(ref)","basis":"inferred","support":["\(support)"],"evidence":"별관에서 동물들이 쉬게 할 거래"}],"todos":[],"questions":[]}
                """
        }
        workspace.draft = "반려동물 쉼터 얘기야. 이번에는 별관에서 동물들이 쉬게 할 거래."
        let second = await workspace.saveDraft()!
        try await wait { workspace.extracting.isEmpty && !workspace.isProjecting }
        precondition(workspace.errorMessage == nil, workspace.errorMessage ?? "")
        let shelter = workspace.wikiPages.first { $0.name == "반려동물 쉼터" }!.id
        precondition(workspace.graphEdges?.count == 1 && workspace.graphEdges!.contains { $0.subject == "별관" && $0.relation == "예정 용도" && $0.objectID == shelter && $0.noteID == second })
        precondition(workspace.wikiPages.first { $0.name == "반려동물 쉼터" }?.claims.count == 1)
        models.extractionResponse = { input in
            let json = try JSONSerialization.jsonObject(with: Data(input.utf8)) as? [String: Any]
            let nodes = (json?["context"] as? [String: Any])?["existingNodes"] as? [[String: Any]]
            guard let existing = nodes?.first(where: { $0["name"] as? String == "반려동물 쉼터" }),
                  existing["inGraph"] as? Bool == true, let ref = existing["id"] as? String else {
                throw WorkspaceIssue("이미 연결한 위키 개념은 실제 그래프 노드로 조회되어야 합니다.")
            }
            return """
                {"nodes":[{"id":"n","name":"중앙 공원"}],"edges":[{"from":"\(ref)","to":"n","predicate":"위치","basis":"direct","evidence":"반려동물 쉼터는 중앙 공원에도 있어"}],"todos":[],"questions":[]}
                """
        }
        workspace.draft = "반려동물 쉼터는 중앙 공원에도 있어."
        let third = await workspace.saveDraft()!
        try await wait { workspace.extracting.isEmpty && !workspace.isProjecting }
        precondition(workspace.errorMessage == nil && workspace.graphEdges?.count == 2)
        models.extractionResponse = nil
        models.extraction = #"{"nodes":[],"edges":[],"todos":[],"questions":[]}"#
        workspace.edit(workspace.notes.first { $0.id == origin }!, text: "행사 계획을 새로 정한다.")
        try await wait { workspace.extracting.isEmpty && !workspace.isProjecting }
        precondition(workspace.wikiPages.first { $0.name == "반려동물 쉼터" }?.passages.isEmpty == true)
        precondition(workspace.graphEdges?.count == 1 && workspace.graphEdges!.contains { $0.subjectID == shelter && $0.relation == "위치" && $0.object == "중앙 공원" && $0.noteID == third })
        precondition(workspace.notes.first { $0.id == second }?.facts.first?.needsReview == true)
    }

    @MainActor
    private static func checkArchiveSearch(in root: URL) async throws {
        let model = ScriptedModels()
        let workspace = Workspace(models: model, directory: root)
        workspace.draft = "한글 본문 끝 비용정산"
        let first = await workspace.saveDraft()!
        workspace.draft = "한글".decomposedStringWithCanonicalMapping + " 두 번째"
        let second = await workspace.saveDraft()!
        let file = root.appendingPathComponent("견적서.PDF")
        try Data([1, 2, 3]).write(to: file)
        workspace.addDraftFiles([file])
        let attached = await workspace.saveDraft()!
        let cases: [(String, [String])] = [
            ("", [attached, second, first]), (" \n ", [attached, second, first]),
            ("한글", [second, first]), ("한글".decomposedStringWithCanonicalMapping, [second, first]),
            ("비용정산", [first]), (" 견적서.pdf ", [attached]), ("없는내용", [])
        ]
        for (query, expected) in cases {
            workspace.searchArchive(query)
            try await wait { !workspace.archiveSearch.isSearching }
            precondition(workspace.archiveSearch.matches.map(\.id) == expected, "Search must preserve literal ordered IDs for \(query)")
        }
        workspace.searchArchive("바뀐내용")
        try await wait { !workspace.archiveSearch.isSearching }
        precondition(workspace.archiveSearch.matches.isEmpty)
        _ = workspace.editResult(workspace.notes.first { $0.id == first }!, text: "바뀐내용")
        try await wait { !workspace.archiveSearch.isSearching }
        precondition(workspace.archiveSearch.matches.map(\.id) == [first], "The same query must refresh after an edit")

        _ = workspace.editResult(workspace.notes.first { $0.id == first }!, text: "바뀐내용 추가")
        precondition(workspace.archiveSearch.isSearching && workspace.archiveSearch.matches.map(\.id) == [first], "Same-query refresh must retain visible rows until replacement is ready")
        try await wait { !workspace.archiveSearch.isSearching }

        let gate = ArchiveSearchGate()
        let controlled = Workspace(models: model, directory: root, archiveMatcher: { notes, query, _ in
            MemoSearch(query: "", notes: await gate.match(notes, query: query), pages: [])
        })
        controlled.searchArchive("바뀐내용")
        try await gate.waitFor(1)
        controlled.searchArchive("견적서")
        try await gate.waitFor(2)
        await gate.finish(1)
        try await wait { !controlled.archiveSearch.isSearching }
        precondition(controlled.archiveSearch.matches.map(\.id) == [attached])
        await gate.finish(0)
        // The injected matcher ignores cancellation: completion must still be rejected.
        try await Task.sleep(for: .milliseconds(30))
        precondition(controlled.archiveSearch.query == "견적서" && controlled.archiveSearch.matches.map(\.id) == [attached], "An older result must not overwrite the last input")
        controlled.searchArchive(" 견적서 ")
        try await Task.sleep(for: .milliseconds(30))
        let count = await gate.count
        precondition(count == 2, "The same normalized query and snapshot must not be searched again")

        controlled.searchArchive("바뀐내용")
        try await gate.waitFor(3)
        _ = controlled.editResult(controlled.notes.first { $0.id == first }!, text: "이제 다른 내용")
        try await gate.waitFor(4)
        await gate.finish(3)
        try await wait { !controlled.archiveSearch.isSearching }
        await gate.finish(2)
        try await Task.sleep(for: .milliseconds(30))
        precondition(controlled.archiveSearch.matches.isEmpty, "An old snapshot must not restore an edited memo")
        controlled.searchArchive("한글")
        try await gate.waitFor(5)
        controlled.searchArchive(" \n ")
        precondition(!controlled.archiveSearch.isSearching && controlled.archiveSearch.matches.map(\.id) == [attached, second, first], "Clearing search must immediately restore all current notes")
        await gate.finish(4)
        try await Task.sleep(for: .milliseconds(30))
        precondition(controlled.archiveSearch.query.isEmpty && controlled.archiveSearch.matches.map(\.id) == [attached, second, first])
    }

    @MainActor
    private static func checkArchiveTopics(in root: URL) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let db = try Library(path: root.appendingPathComponent("library.sqlite3").path)
        try TopicSearchFixture.seed(db)
        let model = ScriptedModels()
        let work = Workspace(models: model, directory: root)
        work.searchArchive("명세표")
        try await wait { !work.archiveSearch.isSearching }
        precondition(work.archiveSearch.matches.map(\.id) == ["file", "raw", "new", "old", "alias"], "An alias finds topic evidence plus literal body and file matches")
        precondition(work.archiveSearch.memos.first { $0.id == "old" }?.excerpt == "영업팀이 수정을 접수한다.")
        precondition(work.archiveSearch.topics.map(\.id) == ["invoice"] && work.archiveSearch.choices.isEmpty)
        work.searchArchive("거래명세서")
        try await wait { !work.archiveSearch.isSearching }
        precondition(Set(work.archiveSearch.choices.map(\.id)) == ["invoice", "template"])
        work.selectArchiveTopic("template")
        try await wait { !work.archiveSearch.isSearching }
        precondition(work.archiveSearch.matches.map(\.id) == ["other"] && work.archiveSearch.selectedTopic == "template")
        work.showWiki(); work.searchArchive("거래명세서"); work.showArchive()
        precondition(work.archiveSearch.matches.map(\.id) == ["other"] && work.archiveSearch.selectedTopic == "template", "Changing surfaces preserves the chosen meaning")
        work.searchArchive("명세표")
        try await wait { !work.archiveSearch.isSearching }
        precondition(work.archiveSearch.selectedTopic == nil && work.archiveSearch.matches.count == 5)
        _ = work.editResult(work.notes.first { $0.id == "old" }!, text: "첫 회의 내용이 변경됐다.")
        try await wait { !work.archiveSearch.isSearching }
        precondition(work.archiveSearch.matches.map(\.id) == ["file", "raw", "new", "alias"], "A new snapshot cannot keep the previous version's topic evidence")

        let gate = TopicSearchGate()
        let controlled = Workspace(models: model, directory: root, archiveMatcher: { notes, query, topic in
            await gate.match(notes, query: query, topic: topic)
        })
        controlled.searchArchive("거래명세서")
        try await gate.waitFor(1); await gate.finish(0)
        try await wait { !controlled.archiveSearch.isSearching }
        controlled.selectArchiveTopic("invoice"); try await gate.waitFor(2)
        controlled.selectArchiveTopic("template"); try await gate.waitFor(3)
        await gate.finish(2)
        try await wait { !controlled.archiveSearch.isSearching }
        await gate.finish(1)
        try await Task.sleep(for: .milliseconds(30))
        precondition(controlled.archiveSearch.selectedTopic == "template" && controlled.archiveSearch.matches.map(\.id) == ["other"], "A late result for another meaning must not replace the chosen topic")
        controlled.selectArchiveTopic(nil); try await gate.waitFor(4)
        controlled.searchArchive("")
        await gate.finish(3)
        try await Task.sleep(for: .milliseconds(30))
        precondition(controlled.archiveSearch.query.isEmpty && controlled.archiveSearch.selectedTopic == nil && controlled.archiveSearch.matches.count == 6)
        precondition(model.calls.isEmpty)
        try await wait { !work.isProjecting && !controlled.isProjecting }
        print("주제·별칭·공유 선택·수정 세대·동명 역순 응답 검사 통과")
    }

    @MainActor
    private static func wait(_ condition: () -> Bool) async throws {
        let deadline = Date().addingTimeInterval(25)
        while !condition() && Date() < deadline { try await Task.sleep(nanoseconds: 15_000_000) }
        precondition(condition(), "작업 제한 시간 초과")
    }
}

private actor TopicSearchGate {
    private var count = 0
    private var pending: [Int: (CheckedContinuation<MemoSearch, Never>, MemoSearch)] = [:]
    func match(_ notes: [Note], query: String, topic: String?) async -> MemoSearch {
        let index = count
        count += 1
        let result = MemoSearch(query: query, notes: notes, pages: KnowledgeWiki.compile(notes), selectedTopic: topic)
        return await withCheckedContinuation { pending[index] = ($0, result) }
    }
    func waitFor(_ expected: Int) async throws {
        let deadline = Date().addingTimeInterval(5)
        while count < expected {
            guard Date() < deadline else { throw WorkspaceIssue("Topic search request did not start") }
            try await Task.sleep(for: .milliseconds(1))
        }
    }
    func finish(_ index: Int) {
        let (continuation, result) = pending.removeValue(forKey: index)!
        continuation.resume(returning: result)
    }
}

private actor ArchiveSearchGate {
    var count = 0
    private var pending: [Int: (CheckedContinuation<[Note], Never>, [Note])] = [:]
    func match(_ notes: [Note], query: String) async -> [Note] {
        let index = count
        count += 1
        return await withCheckedContinuation { continuation in
            pending[index] = (continuation, notes.filter { note in
                note.text.localizedStandardContains(query) || note.attachments.contains { $0.name.localizedStandardContains(query) }
            })
        }
    }
    func waitFor(_ expected: Int) async throws {
        let deadline = Date().addingTimeInterval(5)
        while count < expected {
            guard Date() < deadline else { throw WorkspaceIssue("Archive search request did not start") }
            try await Task.sleep(for: .milliseconds(1))
        }
    }
    func finish(_ index: Int) {
        let (continuation, notes) = pending.removeValue(forKey: index)!
        continuation.resume(returning: notes)
    }
}
