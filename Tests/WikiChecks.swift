import Foundation

@main
enum WikiChecks {
    static func main() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? fm.removeItem(at: root) }
        let wiki = KnowledgeWiki(directory: root)
        try checkConceptArticles(wiki)
        let subject = "../입고 [A]"
        let object = "검수대"
        let raw = "민감한 원문 표식이 포함된 현장 구술."
        let refined = "입고 품목은 검수대로 보낸다."
        let direct = Fact(id: "f-a", subject: subject, relation: "이동", object: object, evidence: raw,
                          needsReview: false, evidenceVersion: 1, statement: refined)
        var first = note("note-a", raw, [direct])
        first.wikiEntries = [WikiEntry(title: "출고 준비", summary: "출고 전 담당자를 지정한다.", evidence: raw, sourceID: "wiki-s1")]
        let support = PriorFactEvidence(noteID: first.id, version: 1, factID: direct.id, subject: subject,
                                       relation: direct.relation, object: object, quote: raw)
        let secondQuote = "다른 담당자가 설명한 확인 절차."
        let corroboration = Fact(id: "f-b", subject: subject, relation: "이동", object: object,
                                 evidence: secondQuote, needsReview: false)
        let inferred = Fact(id: "f-c", subject: "출고 준비", relation: "장소", object: object, evidence: secondQuote,
                            needsReview: false, statement: "출고 준비도 검수대에서 진행한다.", priorEvidence: [support])
        let entryReference = PriorFactEvidence(noteID: first.id, version: 1, factID: "wiki-s1", subject: "출고 준비",
                                               relation: WikiEntry.predicate, object: "출고 전 담당자를 지정한다.", quote: raw)
        let fromEntry = Fact(id: "f-w", subject: object, relation: "인계", object: subject,
                             evidence: secondQuote, needsReview: false, priorEvidence: [entryReference])
        let tentative = Fact(id: "uncertain", subject: "폐기처", relation: "위치", object: "도크", evidence: "도크인 것 같다.",
                             needsReview: false, statement: "폐기처는 도크다.")
        let stale = Fact(id: "stale", subject: "구분소", relation: "역할", object: "이전 역할", evidence: secondQuote,
                         needsReview: false, evidenceVersion: 1)
        let review = Fact(id: "review", subject: "검토 중", relation: "역할", object: "옛 개념", evidence: secondQuote, needsReview: true)
        var second = note("note-b", secondQuote + " 도크인 것 같다.", [corroboration, inferred, fromEntry, tentative, stale, review], version: 2)
        second.wikiEntries = [
            WikiEntry(title: "출고 준비", summary: "출고 전 담당자를 지정한다.", evidence: secondQuote),
            WikiEntry(title: "대기 시간", summary: "정기 검토를 기다리는 절차다.", evidence: secondQuote),
            WikiEntry(title: "잠정 위치", summary: "폐기 장소로 도크가 거론됐다.", evidence: "도크인 것 같다.")
        ]
        let result = try wiki.synchronize([second, first])
        precondition(Set(result.map(\.name)) == [subject, object, "출고 준비", "대기 시간", "잠정 위치"])
        precondition(result.first { $0.name == "잠정 위치" }!.passages[0].text.contains("미확정"))
        let claim = result.first { $0.name == subject }!.claims[0]
        precondition(claim.statement == refined && claim.sources.map(\.noteID) == ["note-a", "note-b"])
        precondition(claim.sources.map(\.version) == [1, 2])
        precondition(result.first { $0.name == object }!.claims.contains { $0.relation == "인계" && $0.sources[0].supportingNoteIDs == ["note-a"] })
        let shipping = result.first { $0.name == "출고 준비" }!
        precondition(shipping.claims[0].sources[0].supportingNoteIDs == ["note-a"])
        precondition(shipping.passages == [WikiPassage(text: "출고 전 담당자를 지정한다.", noteIDs: ["note-a", "note-b"], versions: [1, 2])])
        precondition(result.first { $0.name == "대기 시간" }!.claims.isEmpty)
        let catalog = root.appendingPathComponent("catalog.json")
        let index = root.appendingPathComponent("index.md")
        let pages = root.appendingPathComponent("pages", isDirectory: true)
        let entries = try fm.contentsOfDirectory(at: pages, includingPropertiesForKeys: nil)
        let indexText = try String(contentsOf: index, encoding: .utf8)
        precondition(entries.count == result.count && entries.allSatisfy { indexText.contains("pages/" + $0.lastPathComponent) })
        let articles = try entries.map { try String(contentsOf: $0, encoding: .utf8) }
        let markdown = articles.joined(separator: "\n")
        precondition(markdown.contains("추론") && markdown.contains("note-a") && markdown.contains("f-c"))
        precondition(!markdown.contains(raw) && !markdown.contains(secondQuote))
        precondition(articles.contains { article in entries.filter { article.contains("(" + $0.lastPathComponent + ")") }.count >= 1 })
        let bytes = try Data(contentsOf: catalog)
        let stored = try JSONDecoder().decode([WikiPage].self, from: bytes)
        precondition(stored == result && !String(decoding: bytes, as: UTF8.self).contains(raw))
        let stamp = Date(timeIntervalSince1970: 1_100_000_000)
        for file in entries + [catalog, index] { try fm.setAttributes([.modificationDate: stamp], ofItemAtPath: file.path) }
        let reopened = KnowledgeWiki(directory: root)
        let again = try reopened.synchronize([first, second])
        precondition(again == result)
        let dates = try (entries + [catalog, index]).map { try fm.attributesOfItem(atPath: $0.path)[.modificationDate] as! Date }
        precondition(dates.allSatisfy { $0 == stamp })
        let removedFile = entries[0]
        try fm.removeItem(at: removedFile)
        _ = try reopened.synchronize([first, second])
        precondition(fm.fileExists(atPath: removedFile.path))
        let expectedArticle = try Data(contentsOf: removedFile)
        try (expectedArticle + Data("\n미게시 변경".utf8)).write(to: removedFile)
        let orphan = pages.appendingPathComponent(String(repeating: "0", count: 64) + ".md")
        try expectedArticle.write(to: orphan)
        _ = try reopened.synchronize([first, second])
        let repairedArticle = try Data(contentsOf: removedFile)
        precondition(repairedArticle == expectedArticle && !fm.fileExists(atPath: orphan.path))
        try Data("{interrupted".utf8).write(to: catalog)
        let recovered = try reopened.synchronize([first, second])
        precondition(recovered == result)
        let manual = pages.appendingPathComponent("사용자 메모.md")
        try Data("직접 작성한 문서".utf8).write(to: manual)
        let edited = note("note-a", "새 원문.", [Fact(id: "edited", subject: subject, relation: "담당", object: "현장 직원",
                         evidence: "새 원문.", needsReview: false, evidenceVersion: 2)], version: 2)
        let corrected = try reopened.synchronize([edited, second])
        let correctedSubject = corrected.first { $0.name == subject }!
        precondition(correctedSubject.claims.count == 2 && correctedSubject.claims.contains { $0.object == "현장 직원" })
        precondition(correctedSubject.claims.first { $0.relation == "이동" }?.sources.map(\.noteID) == ["note-b"])
        precondition(correctedSubject.claims.first { $0.relation == "이동" }?.statement == [subject, "이동", object].joined(separator: " → "))
        precondition(corrected.first { $0.name == "출고 준비" }!.claims.isEmpty)
        let empty = try reopened.synchronize([])
        let surviving = try fm.contentsOfDirectory(atPath: pages.path)
        precondition(empty.isEmpty && surviving == [manual.lastPathComponent])
        print("위키 문서·출처·추론·단독 주제·증분 저장·복구 검증 통과")
    }

    private static func checkConceptArticles(_ wiki: KnowledgeWiki) throws {
        func record(_ id: String, label: String, key: String, name: String, sense: String, aliases: [String] = []) -> Note {
            let text = "\(label)의 분류는 \(sense)이다."
            let concept = KnowledgeConcept(id: key, name: name, sense: sense, aliases: aliases)
            let fact = Fact(id: "fact-" + id, subject: label, relation: "분류", object: sense, evidence: text,
                            needsReview: false, subjectConcept: concept)
            var result = note(id, text, [fact])
            result.wikiEntries = [WikiEntry(title: label, summary: "\(sense) 관련 설명이다.", evidence: text, concept: concept)]
            return result
        }
        let input = [
            record("room-a", label: "고요방", key: "room-id", name: "고요방", sense: "방", aliases: ["쉼칸"]),
            record("room-b", label: "쉼칸", key: "room-id", name: "고요방", sense: "방", aliases: ["쉼칸"]),
            record("planet-note", label: "수성", key: "planet-id", name: "수성", sense: "행성"),
            record("club-note", label: "수성", key: "club-id", name: "수성", sense: "독서회")
        ]
        let pages = try wiki.synchronize(input)
        let room = pages.first { $0.id == "room-id" }
        precondition(room?.claims.count == 1 && room?.claims[0].sources.map(\.noteID) == ["room-a", "room-b"], "An alias and its canonical label share one article and claim")
        precondition(room?.passages.first?.noteIDs == ["room-a", "room-b"] && !pages.contains { $0.name == "쉼칸" })
        let planets = pages.filter { $0.name == "수성" }
        precondition(Set(planets.map(\.id)) == ["planet-id", "club-id"], "Homonyms have separate articles")
        for page in planets {
            let expected = page.id == "planet-id" ? "planet-note" : "club-note"
            precondition(page.claims.flatMap(\.sources).map(\.noteID) == [expected] && page.passages.flatMap(\.noteIDs) == [expected])
        }
        let index = try String(contentsOf: wiki.directory.appendingPathComponent("index.md"), encoding: .utf8)
        let rows = index.components(separatedBy: .newlines).filter { $0.contains("수성") }
        precondition(rows.count == 2 && rows.contains { $0.contains("독서회") } && rows.contains { $0.contains("행성") })
        let reopened = try wiki.synchronize(Array(input.reversed()))
        precondition(reopened == pages)
        let declaration = "명패에 고요방을 쉼칸이라고도 쓴다."
        var aliasOnly = note("alias-note", declaration, [])
        aliasOnly.aliases = [GroundedAlias(concept: KnowledgeConcept(id: "room-id", name: "고요방", aliases: ["쉼칸"]),
                                           name: "쉼칸", evidence: declaration)]
        let aliasPages = try wiki.synchronize([aliasOnly])
        precondition(aliasPages.count == 1 && aliasPages[0].id == "room-id" && aliasPages[0].claims.isEmpty)
        precondition(aliasPages[0].passages.contains { $0.noteIDs == ["alias-note"] && $0.versions == [1] && $0.text.contains("쉼칸") })

    }

    private static func note(_ id: String, _ text: String, _ facts: [Fact], version: Int = 1) -> Note {
        Note(id: id, text: text, version: version, created: Date(timeIntervalSince1970: 0), extracted: true, facts: facts, todos: [])
    }
}
