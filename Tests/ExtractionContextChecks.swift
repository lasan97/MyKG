import Foundation

@main
enum ExtractionContextChecks {
    static func main() throws {
        let pattern = "시스템의 DB구조를 기본 EX_T_DEMOX 같은 형식으로 가져간다."
        let uncertain = "M은 마스터를 뜻하는것 같다"
        let product = "EX_M_DEMOX040은 제품이다."
        let users = "EX_M_DEMOX060은 사용자 정보이다."
        let first = note("first", [pattern, "EX_M_DEMOX도 있다", uncertain, product, users].joined(separator: " "), [
            fact("family", "DB 구조", "기본 형식", "EX_T_DEMOX", pattern),
            fact("legacy", "DB 테이블", "사용 규칙", "이름 형식", pattern),
            fact("adjacent", "DB 구조", "구성 요소", "DB 테이블", "시스템의 DB구조"),
            fact("uncertain", "M", "뜻", "마스터", uncertain),
            fact("product", "EX_M_DEMOX040", "종류", "제품", product),
            fact("users", "EX_M_DEMOX060", "종류", "사용자 정보", users)
        ])
        let second = note("second", "EX_T_DEMOX120은 매출 아이템이고 EX_T_DEMOX130은 매입/매출 헤더다.", [])
        let noise = note("noise", "EX_T_ORDERS120은 주문이다.", [
            fact("noise", "EX_T_ORDERS120", "종류", "주문", "EX_T_ORDERS120은 주문이다.")
        ])
        let result = ExtractionContext.build(for: second, from: [second, first, noise])
        let cited = Set(result.priorFacts.map(\.source.factID))
        precondition(cited.isSuperset(of: ["family", "legacy", "adjacent"]))
        precondition(cited.isDisjoint(with: ["product", "users", "uncertain", "noise"]))
        let names = Set(result.existingNodes.map(\.name))
        precondition(names.isSuperset(of: ["EX_T_DEMOX", "DB 테이블"]))
        precondition(!names.contains("EX_T_ORDERS120") && !names.contains("마스터"))
        let source = result.priorFacts.first { $0.source.factID == "family" }!.source
        precondition(source.noteID == "first" && source.version == 1 && source.quote == pattern)
        precondition(result.existingNodes.allSatisfy { $0.id.hasPrefix("k") } && result.priorFacts.allSatisfy { $0.id.hasPrefix("p") })
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let reversed = ExtractionContext.build(for: second, from: [noise, first, second])
        let encoded = try encoder.encode(result)
        let encodedAgain = try encoder.encode(reversed)
        precondition(encoded == encodedAgain)
        for text in ["EX", "EX_T", "DEMO", "거", "EX_T_DEMO120"] {
            let empty = ExtractionContext.build(for: note("other", text, []), from: [first, noise])
            precondition(empty.priorFacts.isEmpty && empty.existingNodes.isEmpty, text)
        }
        let master = ExtractionContext.build(for: note("other", "마스터를 정의한다.", []), from: [first])
        precondition(!master.priorFacts.contains { $0.source.factID == "uncertain" })

        let supplier = "납품처에서 냉장창고를 확인한다."
        let warehouses = note("warehouse", supplier, [fact("cold", "냉장창고", "확인 주체", "납품처", supplier)])
        var new = note("check", "담당 부서를 확인하자.", [])
        new.clarifications = [Clarification(id: "q", question: "EX_T_ORDERS120도 관련이 있나요?", answer: "냉장창고에서 확인한다.")]
        let feedback = ExtractionContext.build(for: new, from: [warehouses, noise])
        precondition(feedback.priorFacts.map(\.source.factID) == ["cold"])
        let provenance = PriorFactEvidence(noteID: "warehouse", version: 1, factID: "cold", subject: "냉장창고", relation: "확인 주체", object: "납품처", quote: supplier)
        var inferred = fact("inferred", "보냉박스", "종류", "냉장 용기", "보냉박스")
        inferred.priorEvidence = [provenance]
        var stale = fact("stale", "냉장창고", "절차", "폐기한 절차", "냉장창고")
        stale.evidenceVersion = 1
        let pendingReview = fact("pendingReview", "냉장창고", "절차", "검토 중인 절차", "냉장창고", needsReview: true)
        let invalid = fact("invalid", "냉장창고", "절차", "미확인 절차", "원문에 없는 근거")
        let old = note("old", "보냉박스 냉장창고", [inferred, stale, pendingReview, invalid], version: 2)
        var own = note("own", "보냉박스는 냉장창고에서 쓴다.", [fact("own", "보냉박스", "보관", "자체 분류명", "보냉박스")])
        own.clarifications = [Clarification(id: "qa", question: "보관 단위?", answer: "보냉박스")]
        let valid = ExtractionContext.build(for: own, from: [own, old, warehouses])
        let validNames = Set(valid.existingNodes.map(\.name))
        precondition(valid.priorFacts.map(\.source.factID) == ["cold"])
        precondition(validNames.isSuperset(of: ["보냉박스", "자체 분류명"]))
        precondition(validNames.isDisjoint(with: ["폐기한 절차", "검토 중인 절차", "미확인 절차"]))
        let onlyDerived = ExtractionContext.build(for: note("reader", "보냉박스의 담당자는?", []), from: [old])
        precondition(onlyDerived.existingNodes.map(\.name) == ["보냉박스"] && onlyDerived.priorFacts.isEmpty)
        let reviewText = "누군가 소식을 전하면 운영팀이 대응한다."
        let responseFact = fact("respond", "운영팀", "업무", "상황 대응", reviewText)
        var response = note("response", "업무 설명을 추가할 예정", [responseFact])
        response.clarifications = [Clarification(id: "answer", question: "어떤 업무인가요?", answer: reviewText)]
        let corpus = [own, old, first, response, noise, warehouses, response]
        let all = ExtractionContext.availablePriorFacts(for: own, from: corpus)
        precondition(Set(all.map(\.factID)) == ["family", "legacy", "adjacent", "product", "users", "noise", "cold", "respond"])
        precondition(Set(all).count == all.count)
        precondition(all == ExtractionContext.availablePriorFacts(for: own, from: [warehouses, noise, first, own, response, old]))
        precondition(!ExtractionContext.build(for: own, from: corpus).priorFacts.contains { $0.source.factID == "respond" })
        let suggested = ExtractionContext.build(for: own, from: [response, old], searchTerms: ["운영팀", "원문에 없는 근거"])
        precondition(suggested.priorFacts.map(\.source.factID) == ["respond"] && suggested.priorFacts[0].source.quote == reviewText)
        let authors = note("book", "이 책은 김하늘이 썼다.", [fact("credit", "도서", "저술자", "김하늘", "김하늘이 썼다.")])
        let byRelation = ExtractionContext.build(for: own, from: [authors], searchTerms: ["저술자"])
        precondition(byRelation.priorFacts.map(\.source.factID) == ["credit"])
        let reextraction = ExtractionContext.build(for: own, from: [])
        precondition(Set(reextraction.existingNodes.map(\.name)) == ["보냉박스", "자체 분류명"] && reextraction.priorFacts.isEmpty)

        let chain = note("chain", "창고 관리. 포장 순서. 인계 순서.", [
            fact("origin", "냉장창고", "연결", "포장실", "창고 관리."),
            fact("near", "포장실", "연결", "인계실", "포장 순서."),
            fact("far", "인계실", "연결", "운송실", "인계 순서.")
        ])
        let shortQuery = note("query", "냉장창고", [])
        let neighborhood = ExtractionContext.build(for: shortQuery, from: [chain])
        precondition(Set(neighborhood.priorFacts.map(\.source.factID)) == ["origin", "near"])
        let external = note("external", "포장 절차와 인계 절차", [
            fact("cross", "포장실", "담당 팀", "냉매 관리팀", "포장 절차"),
            fact("two-hops", "인계실", "담당 팀", "재무팀", "인계 절차")
        ])
        let connected = ExtractionContext.build(for: shortQuery, from: [external, chain])
        precondition(Set(connected.priorFacts.map(\.source.factID)) == ["origin", "near", "cross"])
        let unrelatedClass = note("unrelated", "별도의 재무 기록", [
            fact("class-hub", "정산 원장", "종류", "DB 테이블", "별도의 재무 기록")
        ])
        let sibling = note("sibling", "EX_T_DEMOX170은 정산 테이블이다.", [
            fact("same-family", "EX_T_DEMOX170", "종류", "정산 테이블", "EX_T_DEMOX170은 정산 테이블이다.")
        ])
        let extended = ExtractionContext.build(for: second, from: [first, unrelatedClass, sibling])
        let extendedIDs = extended.priorFacts.map(\.source.factID)
        precondition(extendedIDs.contains("same-family") && !extendedIDs.contains("class-hub"))
        precondition(extendedIDs.firstIndex(of: "family")! < extendedIDs.firstIndex(of: "same-family")!)
        let many = (0..<35).map { fact("f\($0)", "냉장창고", "연결", "구역\($0)", "냉장창고") }
        let bounded = ExtractionContext.build(for: shortQuery, from: [note("many", "냉장창고", many)])
        precondition(bounded.priorFacts.count == 12 && bounded.existingNodes.count <= 24)
        precondition(ExtractionContext.availablePriorFacts(for: shortQuery, from: [note("many", "냉장창고", many)]).count == many.count)
        let longQuote = String(repeating: "냉장창고 출고 절차. ", count: 70)
        let oversized = note("large", longQuote, [fact("large", "냉장창고", "담당", "출고팀", longQuote)])
        let nameOnly = ExtractionContext.build(for: shortQuery, from: [oversized])
        precondition(nameOnly.existingNodes.map(\.name) == ["냉장창고"] && nameOnly.priorFacts.isEmpty)
        precondition(ExtractionContext.availablePriorFacts(for: shortQuery, from: [oversized]).first?.quote == longQuote)
        let convention = note("separate-system", "INV- 뒤에 번호를 붙여 재고표를 식별한다. 문서는 DOC, 배송 경로는 SHIP_R 뒤에 번호를 붙인다.", [
            fact("prefix", "재고표", "관리 기호", "INV-", "INV- 뒤에 번호를 붙여 재고표를 식별한다."),
            fact("letters", "문서", "표기", "DOC", "문서는 DOC"),
            fact("short-segment", "배송 경로", "코드", "SHIP_R", "배송 경로는 SHIP_R 뒤에 번호를 붙인다.")
        ])
        let explicit = ExtractionContext.build(for: note("invoice", "INV-308을 점검한다.", []), from: [convention])
        precondition(explicit.priorFacts.map(\.source.factID) == ["prefix"])
        let instance = note("instance", "DOC120을 발송했다.", [fact("instance", "DOC120", "상태", "발송", "DOC120을 발송했다.")])
        let shortPrefixes = ExtractionContext.build(for: note("pick", "DOC120과 SHIP_R21을 점검한다.", []), from: [instance, convention])
        precondition(Set(shortPrefixes.priorFacts.map(\.source.factID)) == ["letters", "short-segment", "instance"])
        let partial = ExtractionContext.build(for: note("pick", "INV-SHIP308을 점검한다.", []), from: [convention])
        precondition(partial.priorFacts.isEmpty)

        // The library exposes active, non-excluded facts to the retriever.
        let library = try Library(path: ":memory:")
        let id = try library.add(supplier)
        let extracted = ExtractedFact(subject: "냉장창고", relation: "확인 주체", object: "납품처", evidence: supplier)
        try library.apply(id: id, version: 1, extraction: Extraction(facts: [extracted], todos: []))
        let stored = try library.all()[0].facts[0]
        try library.excludeFact(noteID: id, id: stored.id)
        let excluded = ExtractionContext.build(for: new, from: try library.all())
        precondition(excluded.existingNodes.isEmpty && excluded.priorFacts.isEmpty)
        let availableAfterExclusion = ExtractionContext.availablePriorFacts(for: new, from: try library.all())
        precondition(availableAfterExclusion.isEmpty)
        print("기존 개념·인접 관계 검색과 의미 검색용 전체 직접 근거 검증 통과")
    }

    private static func note(_ id: String, _ text: String, _ facts: [Fact], version: Int = 1) -> Note {
        Note(id: id, text: text, version: version, created: Date(timeIntervalSince1970: 0), extracted: true, facts: facts, todos: [])
    }

    private static func fact(_ id: String, _ subject: String, _ relation: String, _ object: String, _ quote: String, needsReview: Bool = false) -> Fact {
        Fact(id: id, subject: subject, relation: relation, object: object, evidence: quote, needsReview: needsReview)
    }
}
