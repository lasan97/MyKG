import Foundation

@main enum GraphExtractionChecks {
    static func main() throws {
        let custody = PriorFactEvidence(noteID: "policy", version: 2, factID: "custody",
                                        subject: "객석 습득물", relation: "보관 장소", object: "안내실",
                                        quote: "객석에서 발견된 분실물은 안내실에서 보관한다.")
        let context = ExtractionContext(existingNodes: [.init(id: "k1", name: "안내실"),
                                                        .init(id: "k2", name: "HALL-2")],
                                        priorFacts: [.init(id: "p1", source: custody)])
        let quote = "동쪽 좌석 아래에서 파란 우산을 주웠다."
        let local = #"[{"id":"n1","name":"파란 우산"},{"id":"n2","name":"동쪽 좌석"}]"#
        func resolve(_ edges: String, nodes: String = local, current: [String] = [quote],
                     using input: ExtractionContext = context, questions: [String] = [], answered: Set<String> = []) throws -> Extraction {
            let encodedQuestions = String(decoding: try JSONEncoder().encode(questions), as: UTF8.self)
            let json = #"{"nodes":\#(nodes),"edges":[\#(edges)],"todos":[],"questions":\#(encodedQuestions)}"#
            let graph = try JSONDecoder().decode(GraphExtraction.self, from: Data(json.utf8))
            return try graph.resolved(answeredQuestions: answered, context: input, currentEvidenceTexts: current)
        }
        let propertyReply = """
            {"nodes":[{"id":"n","name":"독서회"},{"id":"m","name":"민지"}],
             "edges":[{"id":"e","from":"m","predicate":"진행","to":"n","evidence":"민지가 3월부터 진행한다."}],
             "properties":[{"owner":"n","key":"정원","value":"12명","evidence":"독서회 정원은 12명이다."},
                           {"owner":"e","key":"시작","value":"3월","evidence":"민지가 3월부터 진행한다."}],
             "todos":[],"questions":[]}
            """
        let propertyGraph = try JSONDecoder().decode(GraphExtraction.self, from: Data(propertyReply.utf8))
        let attributes = try propertyGraph.resolved(answeredQuestions: [], context: context,
            currentEvidenceTexts: ["독서회 정원은 12명이다. 민지가 3월부터 진행한다."])
        precondition(attributes.wikiEntries?.count == 2 && attributes.facts.count == 1,
                     "개념과 관계의 속성을 별도 값으로 보관해야 합니다")
        let inferred = #"{"from":"n1","predicate":"보관 장소","to":"k1","basis":"inferred","support":["p1"],"evidence":"\#(quote)"}"#
        let direct = #"{"from":"n1","predicate":"발견 장소","to":"n2","evidence":"\#(quote)"}"#
        let result = try resolve(inferred + "," + direct)
        precondition(result.facts.map(\.object) == ["안내실", "동쪽 좌석"])
        precondition(result.facts[0].subject == "파란 우산" && result.facts[0].priorEvidence == [custody])
        precondition(result.facts[1].evidence == quote && result.facts[1].priorEvidence.isEmpty)
        let handover = PriorFactEvidence(noteID: "procedure", version: 1, factID: "collection",
                                         subject: "안내실 보관 물품", relation: "반환 전 확인", object: "소유자 확인",
                                         quote: "안내실 보관 물품을 돌려주기 전에는 소유자를 확인한다.")
        let returnProcess = ExtractionContext(existingNodes: context.existingNodes + [.init(id: "k3", name: "소유자 확인")],
                                              priorFacts: context.priorFacts + [.init(id: "p2", source: handover)])
        let procedure = #"{"from":"n1","predicate":"반환 전 확인","to":"k3","basis":"inferred","support":["p1","p2"],"evidence":"\#(quote)"}"#
        let linked = try resolve(procedure + "," + direct, using: returnProcess)
        precondition(linked.facts[0].object == "소유자 확인" && linked.facts[0].priorEvidence == [custody, handover])

        let weatherPolicy = PriorFactEvidence(noteID: "rain-plan", version: 1, factID: "custody",
                                              subject: "우천 운영 중 습득물", relation: "보관 장소", object: "무대 사무실",
                                              quote: "우천 운영 중 발견된 물건은 무대 사무실에서 보관한다.")
        let alternatives = ExtractionContext(existingNodes: context.existingNodes + [.init(id: "k3", name: "무대 사무실")],
                                             priorFacts: context.priorFacts + [.init(id: "p2", source: weatherPolicy)])
        let question = "우산을 발견했을 때 우천 운영 중이었나요?"
        let pending = try resolve(direct, using: alternatives, questions: [question, " \(question) "])
        precondition(pending.facts.map(\.relation) == ["발견 장소"] && pending.questions == [question],
                     "Keep the directly observed location and ask once which custody policy applies")
        let answer = "그때는 우천 운영 중이었고 안내소 대신 무대 사무실에 우산을 맡겼다."
        let confirmed = #"{"from":"n1","predicate":"보관 장소","to":"k3","basis":"direct","evidence":"\#(answer)"}"#
        let clarified = try resolve(direct + "," + confirmed, current: [quote, answer], using: alternatives,
                                    questions: [question], answered: [question])
        precondition(clarified.questions?.isEmpty == true && clarified.facts.last?.object == "무대 사무실")
        precondition(clarified.facts.last?.priorEvidence.isEmpty == true)

        let ordinary = "파란 우산은 방문객 안내소에 맡겼다."
        let reused = try resolve(#"{"from":"n1","predicate":"보관 장소","to":"k1","evidence":"\#(ordinary)"}"#,
                                 current: [ordinary])
        precondition(reused.facts[0].object == "안내실" && reused.facts[0].priorEvidence.isEmpty)
        let asset = #"{"from":"n1","predicate":"발견 장소","to":"k2","evidence":"HALL-2에서 발견"}"#
        let exact = try resolve(asset, current: ["HALL-2에서 발견"])
        precondition(exact.facts[0].object == "HALL-2")
        precondition((try? resolve(asset.replacingOccurrences(of: "HALL-2", with: "HALL-20"),
                                   current: ["HALL-20에서 발견"])) == nil)

        for invalid in [
            inferred.replacingOccurrences(of: "p1", with: "foreign"),
            inferred.replacingOccurrences(of: #"["p1"]"#, with: "[]"),
            inferred.replacingOccurrences(of: #"["p1"]"#, with: #"["p1","p1"]"#),
            inferred.replacingOccurrences(of: #""inferred""#, with: #""direct""#),
            direct.replacingOccurrences(of: #""n2""#, with: #""missing""#),
            direct.replacingOccurrences(of: #""n2""#, with: #""p1""#),
            direct.replacingOccurrences(of: quote, with: custody.quote)
        ] {
            precondition((try? resolve(invalid)) == nil, "Invalid edge accepted: \(invalid)")
        }
        for collision in ["n1", "k1", "p1"] {
            let invalid = local.replacingOccurrences(of: #""id":"n2""#, with: #""id":"\#(collision)""#)
            precondition((try? resolve(direct, nodes: invalid)) == nil)
        }
        let entry = #"{"title":"습득물","summary":"우산의 습득 장소는 동쪽 객석이다.","evidence":"\#(quote)"}"#
        func wiki(_ entry: String, edges: String = "") throws -> Extraction {
            let json = #"{"nodes":\#(local),"edges":[\#(edges)],"wikiEntries":[\#(entry)],"todos":[],"questions":[]}"#
            let graph = try JSONDecoder().decode(GraphExtraction.self, from: Data(json.utf8))
            return try graph.resolved(answeredQuestions: [], context: .init(existingNodes: [], priorFacts: []),
                                      currentEvidenceTexts: [quote])
        }
        precondition((try? wiki(entry)) == nil, "근거 목록이 빠진 설명을 독립적인 지식으로 승격하면 안 됩니다.")
        let identified = direct.replacingOccurrences(of: "{", with: #"{"id":"e1","#)
        for invalid in [#"["missing"]"#, #"["n1"]"#, #"["e1","e1"]"#] {
            let annotated = String(entry.dropLast()) + #","support":\#(invalid)}"#
            precondition((try? wiki(annotated, edges: identified)) == nil)
        }
        try checkCorrectionScopes()
        print("이전 근거 적용, 직접 사실 보존, 정정의 대상·범위·인용 검증 통과")
    }

    static func checkCorrectionScopes() throws {
        let event = KnowledgeConcept(id: "reading-group", name: "별빛 모임")
        let old = PriorFactEvidence(noteID: "minutes", version: 2, factID: "place", subject: event.name,
                                    relation: "장소", object: "작은방", quote: "7월 별빛 모임은 작은방에서 연다.",
                                    subjectConcept: event)
        let context = ExtractionContext(existingNodes: [.init(id: "k1", name: event.name, concept: event)],
                                        priorFacts: [.init(id: "p1", source: old)])
        let quote = "별빛 모임은 큰방에서 진행한다."
        let answer = "네, 지난 7월 모임의 장소를 바로잡습니다."
        let question = "앞서 기록한 7월 모임의 장소를 바로잡는 건가요?"
        let nodes = #"[{"id":"n1","name":"큰방"},{"id":"n2","name":"종이 지도"}]"#
        let venue = #"{"id":"e1","from":"k1","predicate":"장소","to":"n1","evidence":"\#(quote)"}"#
        let map = #"{"id":"e2","from":"k1","predicate":"준비물","to":"n2","evidence":"종이 지도를 쓴다."}"#
        let venueWiki = #"{"id":"w1","concept":"k1","title":"별빛 모임","summary":"큰방은 모임이 열리는 장소다.","evidence":"\#(quote)","support":["e1"]}"#
        let mapWiki = #"{"id":"w2","concept":"k1","title":"별빛 모임","summary":"모임 준비물에 종이 지도가 포함된다.","evidence":"종이 지도를 쓴다.","support":["e2"]}"#
        func correction(_ scope: String, target: String = "p1", replacement: String = "e1", evidence: String = quote) -> String {
            #"{"target":"\#(target)","replacement":"\#(replacement)","scope":"\#(scope)","evidence":"\#(evidence)","question":"\#(question)"}"#
        }
        func resolve(_ corrections: String, edges: String = venue + "," + map, wiki: String = venueWiki + "," + mapWiki,
                     current: [String] = [quote + " 종이 지도를 쓴다. 내가 열쇠를 챙기겠다."], answered: Set<String> = [],
                     previous: [ExtractionContext.PriorFact] = [], candidates: [ExtractionContext.PriorFact] = [],
                     localNodes: String = nodes) throws -> Extraction {
            let json = #"{"nodes":\#(localNodes),"edges":[\#(edges)],"wikiEntries":[\#(wiki)],"todos":[{"title":"열쇠 챙기기","evidence":"내가 열쇠를 챙기겠다."}],"questions":[],"corrections":[\#(corrections)]}"#
            let graph = try JSONDecoder().decode(GraphExtraction.self, from: Data(json.utf8))
            return try graph.resolved(answeredQuestions: answered, context: context, currentEvidenceTexts: current,
                                      previousCorrectionTargets: previous, correctionCandidates: candidates)
        }
        let pending = try resolve(correction("uncertain"))
        precondition(pending.questions == [question] && pending.facts.map(\.relation) == ["준비물"],
                     "범위가 불명확한 정정만 보류하고 질문해야 합니다.")
        precondition(pending.wikiEntries?.map(\.factIndices) == [[0]] && pending.todos.count == 1,
                     "보류한 관계를 따르는 위키 설명만 빼고 남은 위키의 근거 위치를 맞춰야 합니다.")
        precondition(pending.pendingCorrectionEvidence == [quote] && pending.corrections?.isEmpty == true)
        let tentative = "같은 회차를 가리키는지 기억이 흐리다."
        let unresolved = try resolve(correction("uncertain", evidence: tentative), edges: venue, wiki: "", current: [quote, tentative])
        precondition(unresolved.pendingCorrectionEvidence == [quote, tentative])
        for newFact in ["", correction("different")] {
            let separate = try resolve(newFact)
            precondition(separate.facts.map(\.relation) == ["장소", "준비물"] && separate.corrections?.isEmpty == true)
        }
        let nextVenue = venue.replacingOccurrences(of: "e1", with: "e3").replacingOccurrences(of: quote, with: "다음 회차도 큰방에서 연다.")
        let twoEvents = try resolve(correction("same", evidence: answer) + "," + correction("different", replacement: "e3", evidence: "다음 회차도 큰방에서 연다."),
                                    edges: venue + "," + nextVenue, wiki: "", current: [quote, answer, "다음 회차도 큰방에서 연다."])
        precondition(twoEvents.facts.count == 2 && twoEvents.corrections?.count == 1)
        for invalid in [correction("same", target: "k1"), correction("same", target: "e1"),
                        correction("same", replacement: "p1"), correction("same", replacement: "missing"),
                        correction("same", evidence: old.quote), correction("same", replacement: "e2"),
                        correction("same", replacement: "w1")] {
            precondition((try? resolve(invalid)) == nil, "잘못된 정정 참조나 인용을 허용했습니다. \(invalid)")
        }
        let independentWiki = venueWiki.replacingOccurrences(of: #"["e1"]"#, with: "[]")
        let standalone = try resolve(correction("same", replacement: "w1"), edges: map, wiki: mapWiki + "," + independentWiki)
        precondition(standalone.corrections?.count == 1 && standalone.corrections?.first?.target == old &&
                     standalone.corrections?.first?.replacementWikiIndex == 1 && standalone.corrections?.first?.replacementFactIndex == nil)
        let pendingWiki = try resolve(correction("uncertain", replacement: "w1"), edges: map, wiki: independentWiki + "," + mapWiki)
        precondition(pendingWiki.wikiEntries?.map(\.summary) == ["모임 준비물에 종이 지도가 포함된다."] && pendingWiki.questions == [question])
        let clarified = try resolve(correction("same", evidence: answer), current: [quote, "종이 지도를 쓴다.", answer], answered: [question])
        precondition(clarified.questions?.isEmpty == true && clarified.facts.map(\.relation) == ["장소", "준비물"])
        precondition(clarified.corrections?.first?.target == old && clarified.corrections?.first?.replacementFactIndex == 0 &&
                     clarified.corrections?.first?.evidence == answer)

        let homonym = String(nodes.dropLast()) + #",{"id":"other","name":"별빛 모임","sense":"연극팀"}]"#
        let otherVenue = venue.replacingOccurrences(of: #""k1""#, with: #""other""#)
        precondition((try? resolve(correction("same"), edges: otherVenue, wiki: "", localNodes: homonym)) == nil)
        let priorWiki = PriorFactEvidence(noteID: "minutes", version: 2, factID: "wiki-place", subject: event.name,
                                         relation: WikiEntry.predicate, object: "작은방에서 모인다.", quote: old.quote, subjectConcept: event)
        let retired = [ExtractionContext.PriorFact(id: "c1", source: priorWiki)]
        let renewed = try resolve(correction("same", target: "c1"), previous: retired)
        precondition(renewed.corrections?.first?.target == priorWiki)
        let omitted = try resolve("", previous: retired)
        precondition((omitted.withdrawnCorrections ?? []).isEmpty)
        for scope in ["different", "uncertain"] {
            let reconsidered = try resolve(correction(scope, target: "c1"), previous: retired)
            precondition(reconsidered.withdrawnCorrections == [priorWiki] && reconsidered.corrections?.isEmpty == true)
        }
        let inferred = String(venue.dropLast()) + #","basis":"inferred","support":["p1"]}"#
        let conclusion = PriorFactEvidence(noteID: "reasoning", version: 1, factID: "inferred-room", subject: event.name,
                                           relation: "장소", object: "작은방", quote: "별빛 모임은 지난 음악회와 같은 장소에서 열린다.",
                                           subjectConcept: event)
        let candidates = [ExtractionContext.PriorFact(id: "s1", source: conclusion)]
        let corrected = try resolve(correction("same", target: "s1"), candidates: candidates)
        precondition(corrected.corrections?.first?.target == conclusion && corrected.facts[0].priorEvidence.isEmpty)
        let separateEvent = try resolve(correction("different", target: "s1"), candidates: candidates)
        precondition(separateEvent.withdrawnCorrections?.isEmpty == true && separateEvent.corrections?.isEmpty == true)
        precondition((try? resolve("", edges: inferred.replacingOccurrences(of: "p1", with: "s1"), wiki: "", candidates: candidates)) == nil)
        precondition((try? resolve("", edges: "", wiki: venueWiki.replacingOccurrences(of: "e1", with: "s1"), candidates: candidates)) == nil)
        precondition((try? resolve(correction("same"), edges: inferred, wiki: "")) == nil)
        precondition((try? resolve("", edges: inferred.replacingOccurrences(of: "p1", with: "c1"), wiki: "", previous: retired)) == nil)
        precondition((try? resolve("", edges: "", wiki: venueWiki.replacingOccurrences(of: "e1", with: "c1"), previous: retired)) == nil)
        precondition((try? resolve("", wiki: venueWiki.replacingOccurrences(of: "w1", with: "e1"))) == nil)
    }
}
