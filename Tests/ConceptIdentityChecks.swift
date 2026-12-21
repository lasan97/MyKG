import Foundation

@MainActor private final class IdentityModel: ModelCalling {
    let autoInterpret = false, usesReviewer = false, usesLayaJudge = false
    var answerInput: [String: Any]?
    var answerRequests = 0
    var response: ([String: Any]) throws -> String = { _ in "" }

    func isConfigured(_ role: ModelRole) -> Bool { true }
    func reviewWithLaya(_ points: [AnswerPoint]) async throws -> [AnswerPoint] { points }
    func request(_ role: ModelRole, system: String, user: String) async throws -> String {
        let input = try JSONSerialization.jsonObject(with: Data(user.utf8)) as! [String: Any]
        if role == .extraction { return try response(input) }
        answerRequests += 1
        answerInput = input
        return #"{"points":[]}"#
    }
}

@main @MainActor private enum ConceptIdentityChecks {
    static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let development = root.appendingPathComponent("project/wiki", isDirectory: true)
        try FileManager.default.createDirectory(at: development, withIntermediateDirectories: true)
        let developmentIndex = development.appendingPathComponent("index.md")
        let developerNote = Data("# 개발 위키의 설계 기록".utf8)
        try developerNote.write(to: developmentIndex)
        var failures: [String] = []
        do { try await aliases(in: root.appendingPathComponent("alias-library")) } catch { failures.append(error.localizedDescription) }
        do { try await homonyms(in: root.appendingPathComponent("homonym-library")) } catch { failures.append(error.localizedDescription) }
        try require(try Data(contentsOf: developmentIndex) == developerNote, "사용자 위키 작업이 개발 문서를 수정했습니다")
        guard failures.isEmpty else { throw WorkspaceIssue(failures.joined(separator: "\n")) }
        print("사용자 저장소의 개념 ID, 양방향 별칭 검색과 동명 개념의 근거 분리 검증 통과")
    }
    static func require(_ condition: Bool, _ message: String) throws {
        if !condition { throw WorkspaceIssue(message) }
    }
    static func settle(_ w: Workspace) async throws {
        let deadline = Date().addingTimeInterval(25)
        while w.isProjecting || !w.extracting.isEmpty || w.answering {
            guard Date() < deadline else { throw WorkspaceIssue("조회 시간 초과") }
            try await Task.sleep(nanoseconds: 5_000_000)
        }
        if let error = w.errorMessage ?? w.wikiWarning ?? w.indexWarning { throw WorkspaceIssue(error) }
    }
    @discardableResult static func save(_ text: String, to w: Workspace, model: IdentityModel,
                                       response: @escaping ([String: Any]) throws -> String) async throws -> String {
        model.response = response
        w.draft = text
        guard let id = await w.saveDraft() else { throw WorkspaceIssue("저장 실패") }
        try await settle(w)
        return id
    }
    static func ask(_ query: String, in w: Workspace, model: IdentityModel, selected: String? = nil) async throws -> Set<String> {
        model.answerInput = nil
        w.select(selected)
        w.startMode(.question)
        w.question = query
        w.ask()
        try await settle(w)
        return Set((model.answerInput?["records"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String })
    }
    static func nodes(_ input: [String: Any]) -> [[String: Any]] {
        (input["context"] as? [String: Any])?["existingNodes"] as? [[String: Any]] ?? []
    }
    static func aliases(in root: URL) async throws {
        let model = IdentityModel()
        let (definition, location, conceptID) = try await saveRoom(in: Workspace(models: model, directory: root), model: model)
        let w = Workspace(models: model, directory: root)
        try await settle(w)
        try require(w.wikiDirectory == root.appendingPathComponent("wiki", isDirectory: true) && !w.wikiPages.contains { $0.name == "개발 위키의 설계 기록" },
                    "사용자 위키는 주어진 사용자 데이터 폴더의 기록만 사용해야 합니다")
        for name in ["고요방", "쉼칸"] {
            let ids = try await ask(name, in: w, model: model)
            try require(ids.contains(definition) && ids.contains(location), "두 표기 모두 같은 정의와 위치를 찾아야 합니다")
            let wiki = model.answerInput?["wiki"] as? [[String: Any]] ?? []
            try require(wiki.contains { ($0["concept"] as? [String: Any])?["id"] as? String == conceptID }, "별칭으로 질의해도 원래 개념 ID가 필요합니다")
        }
        let later = "쉼칸에는 의자가 있다."
        _ = try await save(later, to: w, model: model) { input in
            let matches = nodes(input).filter { $0["name"] as? String == "고요방" }
            guard matches.count == 1, let handle = matches[0]["id"] as? String else { throw WorkspaceIssue("별칭만 있는 기록에서 기존 개념을 찾지 못했습니다") }
            return """
                {"nodes":[{"id":"c","name":"의자"}],"edges":[{"from":"\(handle)","to":"c","predicate":"비품","evidence":"\(later)"}],"questions":[],"todos":[]}
                """
        }
        try require(w.wikiPages.first { $0.id == conceptID }?.claims.count == 2, "별칭으로 추가한 관계도 같은 위키 문서에 있어야 합니다")
    }
    static func saveRoom(in w: Workspace, model: IdentityModel) async throws -> (String,String,String) {
        let raw = "고요방은 행사 중 조용히 쉬는 방이다."
        let definition = try await save(raw, to: w, model: model) { _ in
            """
            {"nodes":[{"id":"room","name":"고요방"}],"edges":[],"questions":[],"todos":[],
             "wikiEntries":[{"concept":"room","title":"고요방","summary":"행사 참가자를 위한 휴식 공간이다.","evidence":"\(raw)","support":[]}]}
            """
        }
        try require(w.graphEdges == [] && w.wikiPages.count == 1, "첫 정의는 위키에만 저장해야 합니다")
        let id = w.wikiPages[0].id
        let second = "고요방은 현장에서 쉼칸이라고 부른다. 쉼칸은 별관에 있다."
        let location = try await save(second, to: w, model: model) { input in
            guard let handle = nodes(input).first(where: { $0["name"] as? String == "고요방" })?["id"] as? String else { throw WorkspaceIssue("최초 위키 개념을 찾을 수 없습니다") }
            return """
                {"nodes":[{"id":"v","name":"별관"}],"aliases":[{"concept":"\(handle)","name":"쉼칸","evidence":"고요방은 현장에서 쉼칸이라고 부른다."}],
                 "edges":[{"id":"loc","from":"\(handle)","predicate":"위치","to":"v","evidence":"쉼칸은 별관에 있다."}],
                 "wikiEntries":[{"concept":"\(handle)","title":"쉼칸","summary":"별관에 마련된 공간이다.","evidence":"쉼칸은 별관에 있다.","support":["loc"]}],"questions":[],"todos":[]}
                """
        }
        try require(w.wikiPages.count == 2 && w.wikiPages.first { $0.id == id }?.passages.contains { $0.text == "별관에 마련된 공간이다." } == true && w.graphEdges?.first?.subjectID == id && id != "고요방",
                    "기존 개념에 별칭 설명을 더할 때 같은 영속 ID로 문서 하나를 유지해야 합니다")
        return (definition, location, id)
    }
    static func homonyms(in root: URL) async throws {
        let model = IdentityModel()
        let w = Workspace(models: model, directory: root)
        let a = "행성 수성은 태양을 공전한다."
        let planet = try await save(a, to: w, model: model) { _ in
            """
            {"nodes":[{"id":"m","name":"수성","sense":"행성"},{"id":"s","name":"태양"}],
             "edges":[{"from":"m","predicate":"공전 대상","to":"s","evidence":"\(a)"}],"questions":[],"todos":[]}
            """
        }
        _ = try await ask("행성 수성의 공전 대상은?", in: w, model: model, selected: planet)
        let earlierSession = w.querySession!.id, earlierAnswer = w.answer, answerRequests = model.answerRequests
        let b = "독서회 수성은 도서관에서 모인다."
        let club = try await save(b, to: w, model: model) { _ in
            """
            {"nodes":[{"id":"m","name":"수성","sense":"독서회"},{"id":"l","name":"도서관"}],
             "edges":[{"from":"m","predicate":"모임 장소","to":"l","evidence":"\(b)"}],"questions":[],"todos":[]}
            """
        }
        let pages = w.wikiPages.filter { $0.name == "수성" }
        try require(w.queryNeedsRefresh && w.querySession?.id == earlierSession && w.answer == earlierAnswer,
                    "새 동명 개념으로 검색 범위가 바뀌면 기존 질문을 보존하고 갱신 필요로 표시해야 합니다")
        try require(model.answerRequests == answerRequests, "동명 개념 추가가 자동 재질문을 실행했습니다")
        try require(Set(pages.map(\.id)).count == 2 && pages.allSatisfy { $0.claims.count == 1 },
                    "행성 수성과 독서회 수성이 이름 하나로 합쳐졌습니다")
        for (noteID, sense) in [(planet, "행성"), (club, "독서회")] {
            let pageID = pages.first { $0.concept?.sense == sense }?.id
            try require(pageID != nil && w.graphEdges?.first { $0.noteID == noteID }?.subjectID == pageID, "그래프와 위키가 같은 뜻의 ID를 공유해야 합니다")
        }
        let vague = "수성에서 일정이 바뀌었다."
        let unassigned = try await save(vague, to: w, model: model) { _ in
            """
            {"nodes":[],"edges":[],"questions":[],"todos":[],
             "wikiEntries":[{"title":"일정","summary":"수성 일정에 변경 사항이 있다.","evidence":"\(vague)","support":[]}]}
            """
        }
        try require(w.wikiPages.contains { $0.name == "일정" }, "다른 주제에 남은 설명도 조회 범위 검증에 필요합니다")
        let stable = Set(pages.map(\.id))
        model.response = { _ in
            """
            {"nodes":[{"id":"m","name":"수성","sense":"독서회"},{"id":"l","name":"도서관"}],
             "edges":[{"from":"m","predicate":"모임 장소","to":"l","evidence":"\(b)"}],"questions":[],"todos":[]}
            """
        }
        w.extract(club)
        try await settle(w)
        try require(Set(w.wikiPages.filter { $0.name == "수성" }.map(\.id)) == stable, "재정제 후 개념 ID가 바뀌었습니다")
        for (question, expected) in [("행성 수성의 공전 대상은?", planet), ("독서회 수성은 어디서 모이나?", club), ("수성의 공전 대상은?", planet)] {
            try require(try await ask(question, in: w, model: model) == [expected], "동명 개념의 답변 근거가 섞였습니다 · " + question)
            let wiki = model.answerInput?["wiki"] as? [[String: Any]] ?? []
            let passages = wiki.flatMap { $0["passages"] as? [[String: Any]] ?? [] }
            try require(!passages.contains { ($0["noteIDs"] as? [String] ?? []).contains(unassigned) },
                        "대상이 불명확한 원문이 다른 위키 문서의 설명을 통해 전달됐습니다 · " + question)
        }
        try require(try await ask("수성", in: w, model: model, selected: club) == [club], "선택한 기록의 개념 범위가 섞였습니다")
        _ = try await ask("수성", in: w, model: model)
        try require(model.answerInput == nil && Set(w.conceptChoices.map(\.id)) == stable, "구별 단서가 없으면 사용자에게 두 개념의 선택지를 제시해야 합니다")
        let choice = w.conceptChoices.first { $0.concept?.sense == "행성" }!
        w.ask(about: choice.id)
        try await settle(w)
        let chosen = model.answerInput?["records"] as? [[String: Any]] ?? []
        try require(chosen.compactMap { $0["id"] as? String } == [planet], "사용자가 선택한 개념의 기록만 전달해야 합니다")
        let ambiguous = "수성의 진행자는 민지다. 점심은 식당에서 먹는다."
        _ = try await save(ambiguous, to: w, model: model) { input in
            let choices = nodes(input).filter { $0["name"] as? String == "수성" }
            try require(choices.count == 2, "정제 시 동명 후보를 구분해야 합니다")
            let context = input["context"] as! [String: Any]
            let prior = context["priorFacts"] as! [[String: Any]]
            try require(prior.isEmpty, "불명확한 개념에 행성 또는 독서회의 사실을 임의로 제공했습니다")
            let guessed = choices[0]["id"] as! String
            return """
                {"nodes":[{"id":"p","name":"민지"},{"id":"m","name":"점심"},{"id":"r","name":"식당"}],
                 "edges":[{"from":"\(guessed)","predicate":"진행자","to":"p","evidence":"수성의 진행자는 민지다."},
                          {"from":"m","predicate":"장소","to":"r","evidence":"점심은 식당에서 먹는다."}],"questions":[],"todos":[]}
                """
        }
        try require(w.selected?.facts.map(\.subject) == ["점심"] && w.selected?.clarifications.count == 1,
                    "불확실한 동명 관계만 보류하고 필요한 질문을 남겨야 합니다")
        let unclear = w.selected!
        model.response = { input in
            let options = nodes(input).filter { $0["name"] as? String == "수성" }
            guard options.count == 1, let chosen = options.first, let handle = chosen["id"] as? String,
                  (chosen["concept"] as? [String: Any])?["sense"] as? String == "독서회" else {
                throw WorkspaceIssue("보충 답변 후에도 다른 뜻의 개념이 정제 후보에 섞였습니다")
            }
            return """
                {"nodes":[{"id":"p","name":"민지"},{"id":"m","name":"점심"},{"id":"r","name":"식당"}],
                 "edges":[{"from":"\(handle)","predicate":"진행자","to":"p","evidence":"수성의 진행자는 민지다."},
                          {"from":"m","predicate":"장소","to":"r","evidence":"점심은 식당에서 먹는다."}],"questions":[],"todos":[]}
                """
        }
        w.answerClarification(unclear.clarifications[0], in: unclear, answer: "독서회 수성을 뜻한다.")
        try await settle(w)
        let clubID = pages.first { $0.concept?.sense == "독서회" }!.id
        try require(w.selected?.facts.first { $0.relation == "진행자" }?.subjectConcept?.id == clubID &&
                    w.wikiPages.first { $0.id == choice.id }?.claims.count == 1, "확인 답변은 독서회에만 반영되어야 합니다")

        for sense in ["모임", "공방"] {
            let raw = "\(sense) 해솔이 신설됐다."
            _ = try await save(raw, to: w, model: model) { _ in
                """
                {"nodes":[{"id":"h","name":"해솔","sense":"\(sense)"}],"edges":[],"questions":[],"todos":[],
                 "wikiEntries":[{"concept":"h","title":"해솔","summary":"새로 생긴 \(sense)이다.","evidence":"\(raw)","support":[]}]}
                """
            }
        }
        _ = try await ask("수성과 해솔은?", in: w, model: model)
        w.ask(about: choice.id)
        try await settle(w)
        guard let workshop = w.conceptChoices.first(where: { $0.concept?.sense == "공방" }) else {
            throw WorkspaceIssue("같이 물어본 두 번째 동명 개념을 확인할 수 없습니다")
        }
        w.ask(about: workshop.id)
        try await settle(w)
        let records = model.answerInput?["records"] as? [[String: Any]] ?? []
        try require(records.contains { $0["id"] as? String == planet } && !records.contains { $0["id"] as? String == club },
                    "동명 개념을 차례로 고르면 첫 번째 선택도 유지해야 합니다")
    }
}
