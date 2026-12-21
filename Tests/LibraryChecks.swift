import Foundation
import SQLite3

@main
struct LibraryChecks {
    static func main() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("library.sqlite").path
        let db = try Library(path: path)
        let raw = "배송일로 정산한다. 내일까지 회계팀에 알린다. 서류 보관."
        let id = try db.add(raw)
        let initial = try Library(path: path).all()[0]
        precondition(initial.text == raw && !initial.extracted && initial.version == 1)
        let fact = ExtractedFact(subject: "정산", relation: "기준", object: "배송일", evidence: "배송일로 정산한다.")
        let other = ExtractedFact(subject: "서류", relation: "처리", object: "보관", evidence: "서류 보관.")
        let invalid = ExtractedFact(subject: "서류", relation: "처리", object: "파기", evidence: "서류 파기.")
        let todo = ExtractedTodo(title: "회계 알림", evidence: "내일까지 회계팀에 알린다.", due: "내일까지")
        let skip = ExtractedTodo(title: "서류 보관", evidence: "서류 보관.")
        let batch = Extraction(facts: [fact, fact, other, invalid], todos: [todo, skip, skip])
        try db.apply(id: id, version: 1, extraction: batch)
        let first = try db.all()[0]
        precondition(first.extracted && first.facts.count == 2 && first.todos.count == 2)
        let kept = first.facts.first { $0.subject == "정산" }!
        let task = first.todos.first { $0.title == todo.title }!
        try db.correctFact(noteID: id, id: kept.id, subject: "월말 정산", relation: "기준", object: "배송일")
        try db.correctTodo(noteID: id, id: task.id, title: "회계팀 알림")
        try db.toggle(noteID: id, todoID: task.id)
        try db.excludeFact(noteID: id, id: first.facts.first { $0.subject == "서류" }!.id)
        try db.excludeTodo(noteID: id, id: first.todos.first { $0.title == skip.title }!.id)
        try db.apply(id: id, version: 1, extraction: batch)
        let retried = try Library(path: path).all()[0]
        precondition(retried.facts.count == 1 && retried.facts[0].subject == "월말 정산")
        precondition(retried.todos.count == 1 && retried.todos[0].done && retried.todos[0].title == "회계팀 알림")
        try db.edit(id: id, text: "주문일로 정산한다. 내일까지 회계팀에 알린다. 서류 보관.")
        try db.apply(id: id, version: 1, extraction: batch)
        let original = try Library(path: path).revisionText(id: id, version: 1)
        precondition(original == raw)
        let edited = try db.all()[0]
        precondition(edited.version == 2 && !edited.extracted && edited.facts[0].needsReview)
        try db.apply(id: id, version: 2, extraction: batch)
        let current = try Library(path: path).all()[0]
        precondition(current.extracted && current.facts.count == 1 && current.facts[0].evidence == fact.evidence)
        precondition(current.todos.count == 1 && current.todos[0].done && current.todos[0].due == "내일까지")
        try db.correctFact(noteID: id, id: kept.id, subject: "월말 정산", relation: "기준", object: "주문일", evidence: "주문일로 정산한다.")
        try db.apply(id: id, version: 2, extraction: batch)
        let resolved = try db.all()[0].facts[0]
        precondition(!resolved.needsReview && resolved.object == "주문일" && resolved.evidenceVersion == 2)
        try db.edit(id: id, text: "주문일로 정산한다. 내일까지 회계팀에 알린다. 서류 보관. 끝.")
        let reworded = ExtractedTodo(title: "회계팀에 통지", evidence: todo.evidence, due: "2099년")
        let hidden = ExtractedTodo(title: "문서 보관하기", evidence: skip.evidence)
        try db.apply(id: id, version: 3, extraction: Extraction(facts: [], todos: [reworded, hidden]))
        let refreshed = try db.all()[0].todos
        precondition(refreshed.count == 1 && refreshed[0].id == task.id && refreshed[0].done)
        precondition(refreshed[0].due == nil && refreshed[0].title == "회계팀 알림")
        let newest = try db.add("메모\u{0}보존")
        let notes = try db.all()
        precondition(notes.map(\.id) == [newest, id] && notes[0].text == "메모\u{0}보존")
        try checkConceptMigration(directory.appendingPathComponent("version-two.sqlite").path)
        try checkConceptIdentity(directory.appendingPathComponent("concepts.sqlite").path)
        try checkOccurrences(db)
        try checkLegacyOccurrence(directory.appendingPathComponent("legacy.sqlite").path)
        try checkRefinedStatements(directory.appendingPathComponent("statements.sqlite").path)
        try checkClarifications(directory.appendingPathComponent("answers.sqlite").path)
        try checkPriorEvidence(directory.appendingPathComponent("sources.sqlite").path)
        try checkClaimCorrections(directory.appendingPathComponent("corrections.sqlite").path)
        try checkWikiEntries(directory.appendingPathComponent("wiki-entries.sqlite").path)
        try checkWikiSourceReadback(directory.appendingPathComponent("wiki-sources.sqlite").path)
        try checkLegacyWikiGrounding(directory.appendingPathComponent("legacy-wiki.sqlite").path)
        print("SQLite persistence, extraction, edits, retries, evidence and user decisions passed.")
    }

    static func checkClaimCorrections(_ path: String) throws {
        let db = try Library(path: path)
        let original = ExtractedFact(subject: "독서회", relation: "모임 장소", object: "마루", evidence: "독서회는 마루에서 만난다.")
        let hours = ExtractedFact(subject: "독서회", relation: "모임 시간", object: "저녁", evidence: "저녁에 모인다.")
        let a = try db.add([original.evidence, hours.evidence].joined(separator: " "))
        try db.apply(id: a, version: 1, extraction: Extraction(facts: [original, hours], todos: []))
        func note(_ id: String) throws -> Note { try Library(path: path).all().first { $0.id == id }! }
        func citation(_ id: String) throws -> PriorFactEvidence {
            let f = try note(id).facts[0]
            return PriorFactEvidence(noteID: id, version: 1, factID: f.id, subject: f.subject, relation: f.relation,
                                     object: f.object, quote: f.evidence, subjectConcept: f.subjectConcept, objectConcept: f.objectConcept)
        }
        let target = try citation(a)
        let derived = try db.add("안내문에 모임 장소를 적었다.")
        let summary = WikiEntry(title: "안내문", summary: "참석자에게 마루로 오도록 안내한다.", evidence: "안내문에 모임 장소를 적었다.", priorEvidence: [target])
        try db.apply(id: derived, version: 1, extraction: Extraction(facts: [], todos: [], wikiEntries: [summary]))
        try checkWikiSources(try note(derived).wikiEntries[0].priorEvidence, [target], "direct fact before correction")
        let change = ExtractedFact(subject: "독서회", relation: "모임 장소", object: "정원", evidence: "정정한다. 모임 장소는 정원이다.")
        let b = try db.add(change.evidence)
        func batch(_ fact: ExtractedFact, target: PriorFactEvidence) throws -> Extraction {
            // Exercise the persisted/model boundary with the exact source snapshot.
            let encoder = JSONEncoder()
            var json = try JSONSerialization.jsonObject(with: encoder.encode(Extraction(facts: [fact], todos: []))) as! [String: Any]
            json["corrections"] = [["target": try JSONSerialization.jsonObject(with: encoder.encode(target)),
                                    "replacementFactIndex": 0, "evidence": fact.evidence]]
            return try JSONDecoder().decode(Extraction.self, from: JSONSerialization.data(withJSONObject: json))
        }
        let corrected = try batch(change, target: target)
        try db.apply(id: b, version: 1, extraction: corrected)
        let first = try note(a)
        precondition(first.facts[0].needsReview, "새 기록에서 명시적으로 정정한 장소가 계속 유효합니다")
        precondition(!first.facts[1].needsReview && first.text.contains(original.evidence))
        precondition(first.supersededClaims.count == 1 && first.retiredEvidence == [original.evidence])
        let link = first.supersededClaims[0]
        precondition(link.target.subjectConcept?.id == target.subjectConcept?.id && link.target.objectConcept?.id == target.objectConcept?.id)
        precondition(link.replacementNoteID == b && link.replacementVersion == 1 && link.evidence == change.evidence)
        let derivedNote = try note(derived)
        precondition(derivedNote.wikiEntries.isEmpty && derivedNote.retiredEvidence == [summary.evidence])
        try db.apply(id: b, version: 1, extraction: corrected)
        try db.apply(id: b, version: 1, extraction: Extraction(facts: [change], todos: []))
        let repeated = try note(a)
        precondition(repeated.facts[0].needsReview)
        let bTarget = try citation(b)
        let next = ExtractedFact(subject: "독서회", relation: "모임 장소", object: "도서관", evidence: "정정한다. 독서회는 도서관에서 모인다.")
        let c = try db.add(next.evidence)
        try db.apply(id: c, version: 1, extraction: batch(next, target: bTarget))
        let afterChain = try [note(a), note(b), note(c)]
        precondition(afterChain.map { $0.facts[0].needsReview } == [true, true, false])
        try db.edit(id: c, text: "마지막 정정을 철회했다.")
        let restoredB = try note(b)
        precondition(!restoredB.facts[0].needsReview)
        try db.excludeFact(noteID: b, id: bTarget.factID)
        let restoredA = try note(a), restoredDerived = try note(derived)
        precondition(!restoredA.facts[0].needsReview && restoredDerived.wikiEntries.count == 1)
        try checkWikiSources(restoredDerived.wikiEntries[0].priorEvidence, [target], "restored after correction exclusion")
        try db.restore(noteID: b, id: bTarget.factID)
        let hiddenAgain = try note(a)
        precondition(hiddenAgain.facts[0].needsReview)
        try db.apply(id: b, version: 1, extraction: Extraction(facts: [], todos: []))
        let retracted = try note(a)
        precondition(!retracted.facts[0].needsReview)
        try checkCorrectionValidation(db, note: b, target: target, change: change)
        try checkWikiOnlyCorrections(db)
        let interpretation = try db.add("참가자는 모임 장소에서 기다린다.")
        let derivedFact = ExtractedFact(subject: "참가자", relation: "대기 장소", object: original.object,
                                        evidence: "참가자는 모임 장소에서 기다린다.", priorEvidence: [target])
        try db.apply(id: interpretation, version: 1, extraction: Extraction(facts: [derivedFact], todos: []))
        let inferredTarget = try citation(interpretation)
        let actual = ExtractedFact(subject: derivedFact.subject, relation: derivedFact.relation, object: "입구", evidence: "대기 장소를 정정한다. 입구에서 기다린다.")
        let last = try db.add(actual.evidence)
        try db.apply(id: last, version: 1, extraction: batch(actual, target: inferredTarget))
        let inferred = try note(interpretation), premise = try note(a)
        precondition(inferred.facts[0].needsReview && !premise.facts[0].needsReview)
    }

    static func checkCorrectionValidation(_ db: Library, note id: String, target: PriorFactEvidence, change: ExtractedFact) throws {
        var forged = target
        forged.objectConcept = KnowledgeConcept(id: "other", name: target.object)
        let stale = PriorFactEvidence(noteID: target.noteID, version: 2, factID: target.factID, subject: target.subject,
                                      relation: target.relation, object: target.object, quote: target.quote,
                                      subjectConcept: target.subjectConcept, objectConcept: target.objectConcept)
        let valid = ClaimCorrection(target: target, replacementFactIndex: 0, evidence: change.evidence)
        for invalid in [ClaimCorrection(target: forged, replacementFactIndex: 0, evidence: change.evidence),
                        ClaimCorrection(target: stale, replacementFactIndex: 0, evidence: change.evidence),
                        ClaimCorrection(target: target, replacementFactIndex: 1, evidence: change.evidence),
                        ClaimCorrection(target: target, replacementFactIndex: 0, replacementWikiIndex: 0, evidence: change.evidence),
                        ClaimCorrection(target: target, replacementFactIndex: 0, evidence: "그런 말은 없었다.")] {
            let extraction = Extraction(facts: [change], todos: [], corrections: [invalid])
            precondition((try? db.apply(id: id, version: 1, extraction: extraction)) == nil)
            let rolledBack = try db.all().first { $0.id == id }!
            precondition(rolledBack.facts.isEmpty)
        }
        // A record may quote its prior subject, but a correction cannot be inferred from another assertion.
        let old = try db.all().first { $0.id == target.noteID }!.facts[1]
        var inferred = change
        inferred.priorEvidence = [PriorFactEvidence(noteID: target.noteID, version: 1, factID: old.id, subject: old.subject,
            relation: old.relation, object: old.object, quote: old.evidence, subjectConcept: old.subjectConcept, objectConcept: old.objectConcept)]
        let bad = Extraction(facts: [inferred], todos: [], corrections: [valid])
        precondition((try? db.apply(id: id, version: 1, extraction: bad)) == nil, "추론이 독립 기록을 정정해서는 안 됩니다")
        let other = ExtractedFact(subject: change.subject, relation: "별도 행사", object: change.object, evidence: change.evidence)
        precondition((try? db.apply(id: id, version: 1, extraction: Extraction(facts: [other], todos: [], corrections: [valid]))) == nil)
        var otherSense = change
        otherSense.subjectConcept = KnowledgeConcept(id: "other-club", name: change.subject, sense: "다른 독서회")
        precondition((try? db.apply(id: id, version: 1, extraction: Extraction(facts: [otherSense], todos: [], corrections: [valid]))) == nil)
    }

    static func checkWikiOnlyCorrections(_ db: Library) throws {
        let old = WikiEntry(title: "그루", summary: "점심을 제공하는 모임이다.", evidence: "그루에서는 점심을 준다.")
        let a = try db.add(old.evidence)
        try db.apply(id: a, version: 1, extraction: Extraction(facts: [], todos: [], wikiEntries: [old]))
        let saved = try db.all().first { $0.id == a }!.wikiEntries[0]
        try checkWikiSources(saved.priorEvidence, [], "independent wiki before wiki-only correction")
        let target = PriorFactEvidence(noteID: a, version: 1, factID: saved.sourceID!, subject: old.title, relation: WikiEntry.predicate,
                                       object: old.summary, quote: old.evidence, subjectConcept: saved.concept)
        let entry = WikiEntry(title: old.title, summary: "모임에서 음료만 제공한다.", evidence: "그루는 차만 낸다.")
        let raw = "종전 안내를 정정한다. " + entry.evidence
        let b = try db.add(raw)
        let question = "같은 모임인가요?"
        let waiting = Extraction(facts: [], todos: [], questions: [question], pendingCorrectionEvidence: [entry.evidence])
        try db.apply(id: b, version: 1, extraction: waiting)
        let forgedPending = Extraction(facts: [], todos: [], pendingCorrectionEvidence: ["없는 문장"])
        precondition((try? db.apply(id: b, version: 1, extraction: forgedPending)) == nil)
        let pending = try db.all().first { $0.id == b }!
        precondition(pending.retiredEvidence == [entry.evidence])
        try db.answerClarification(noteID: b, version: 1, id: pending.clarifications[0].id, answer: "그렇다.")
        let stillPending = try db.all().first { $0.id == b }!
        precondition(stillPending.retiredEvidence == pending.retiredEvidence)
        let ungrounded = WikiEntry(title: old.title, summary: "거짓 설명이다.", evidence: "원문에 없는 표현")
        let correction = ClaimCorrection(target: target, replacementWikiIndex: 1, evidence: raw)
        try db.apply(id: b, version: 1, extraction: Extraction(facts: [], todos: [], wikiEntries: [ungrounded, entry], corrections: [correction]))
        let notes = try db.all()
        precondition(notes.first { $0.id == a }!.wikiEntries.isEmpty)
        precondition(notes.first { $0.id == a }!.supersededClaims.first?.target.factID == saved.sourceID)
        let replacement = notes.first { $0.id == b }!
        precondition(replacement.retiredEvidence.isEmpty && replacement.wikiEntries.map(\.summary) == [entry.summary])
        let replacementSource = PriorFactEvidence(noteID: b, version: 1, factID: replacement.wikiEntries[0].sourceID!, subject: entry.title,
            relation: WikiEntry.predicate, object: entry.summary, quote: entry.evidence, subjectConcept: replacement.wikiEntries[0].concept)
        let backward = ClaimCorrection(target: replacementSource, replacementWikiIndex: 0, evidence: old.evidence)
        precondition((try? db.apply(id: a, version: 1, extraction: Extraction(facts: [], todos: [], wikiEntries: [old], corrections: [backward]))) == nil)
        let staleConsumer = try db.add("다음 모임을 소개한다.")
        let derived = WikiEntry(title: old.title, summary: "새 모임에도 점심을 준다.", evidence: "다음 모임을 소개한다.", priorEvidence: [target])
        precondition((try? db.apply(id: staleConsumer, version: 1, extraction: Extraction(facts: [], todos: [], wikiEntries: [derived]))) == nil)
        try db.edit(id: b, text: "정정 공지를 철회한다.")
        let restored = try db.all().first { $0.id == a }!
        precondition(restored.wikiEntries.map(\.sourceID) == [saved.sourceID] && restored.supersededClaims.isEmpty)
        // On a new revision, an explicit reevaluation removes only the link owned by this correction.
        try db.edit(id: b, text: raw)
        let simple = ClaimCorrection(target: target, replacementWikiIndex: 0, evidence: raw)
        try db.apply(id: b, version: 3, extraction: Extraction(facts: [], todos: [], wikiEntries: [entry], corrections: [simple]))
        let withdraw = Extraction(facts: [], todos: [], wikiEntries: [entry], withdrawnCorrections: [target])
        precondition((try? db.apply(id: staleConsumer, version: 1, extraction: withdraw)) == nil)
        try db.apply(id: b, version: 3, extraction: withdraw)
        try db.apply(id: b, version: 3, extraction: Extraction(facts: [], todos: [], wikiEntries: [entry]))
        let coexisting = try db.all()
        precondition(coexisting.first { $0.id == a }!.wikiEntries.count == 1 && coexisting.first { $0.id == b }!.wikiEntries.count == 1)
        try db.apply(id: b, version: 3, extraction: Extraction(facts: [], todos: [], wikiEntries: [entry], corrections: [simple]))
        try db.apply(id: a, version: 1, extraction: Extraction(facts: [], todos: []))
        let omitted = try db.all().first { $0.id == a }!
        precondition(omitted.supersededClaims.count == 1 && omitted.retiredEvidence == [old.evidence])
        try db.apply(id: b, version: 3, extraction: Extraction(facts: [], todos: [], wikiEntries: [entry], corrections: [simple]))
        let different = WikiEntry(title: entry.title, summary: "그루는 점심을 따로 준비하지 않는다.", evidence: entry.evidence)
        precondition((try? db.apply(id: b, version: 3, extraction: Extraction(facts: [], todos: [], wikiEntries: [different], corrections: [simple]))) == nil)
        let c = try db.add("그루의 제공 메뉴를 바로잡는다. 물만 준다.")
        let latest = ExtractedFact(subject: entry.title, relation: "제공 메뉴", object: "물", evidence: "물만 준다.")
        let currentSource = PriorFactEvidence(noteID: b, version: 3, factID: replacementSource.factID, subject: entry.title,
            relation: WikiEntry.predicate, object: entry.summary, quote: entry.evidence, subjectConcept: saved.concept)
        let factForWiki = ClaimCorrection(target: currentSource, replacementFactIndex: 0, evidence: latest.evidence)
        try db.apply(id: c, version: 1, extraction: Extraction(facts: [latest], todos: [], corrections: [factForWiki]))
        let latestNotes = try db.all()
        precondition(latestNotes.first { $0.id == b }!.wikiEntries.isEmpty && latestNotes.first { $0.id == c }!.facts.count == 1)
    }

    static func checkConceptIdentity(_ path: String) throws {
        let db = try Library(path: path)
        let raw = "행성 수성과 독서회 수성을 관찰 대상으로 기록한다."
        let id = try db.add(raw)
        // Use the extraction JSON contract so this check exercises older stores that ignore identity.
        let data = """
            {"facts":[
              {"subject":"수성","relation":"분류","object":"관찰 대상","evidence":"행성 수성","subjectConcept":{"id":"planet","name":"수성","sense":"행성","aliases":[]}},
              {"subject":"수성","relation":"분류","object":"관찰 대상","evidence":"독서회 수성","subjectConcept":{"id":"club","name":"수성","sense":"독서회","aliases":[]}}
            ],"todos":[]}
            """
        let extraction = try JSONDecoder().decode(Extraction.self, from: Data(data.utf8))
        try db.apply(id: id, version: 1, extraction: extraction)
        let reopened = try Library(path: path).all()[0]
        precondition(reopened.facts.count == 2, "동명이름의 두 개념이 같은 관계를 가져도 각각 저장해야 합니다")
        let ids = Set(reopened.facts.map(\.id))
        try db.apply(id: id, version: 1, extraction: extraction)
        let retried = try db.all()[0]
        precondition(Set(retried.facts.map(\.id)) == ids)

        let planet = retried.facts.first { $0.evidence == "행성 수성" }!
        let club = retried.facts.first { $0.evidence == "독서회 수성" }!
        precondition(planet.subjectConcept?.sense == "행성" && club.subjectConcept?.sense == "독서회")
        var mislabeled = extraction.facts[0]
        mislabeled.subjectConcept = KnowledgeConcept(id: "planet", name: "수성", sense: "독서회")
        precondition((try? db.apply(id: id, version: 1, extraction: Extraction(facts: [mislabeled], todos: []))) == nil)
        let target = try db.add("관찰 대상을 선정했다.")
        var citation = PriorFactEvidence(noteID: id, version: 1, factID: planet.id, subject: planet.subject,
                                         relation: planet.relation, object: planet.object, quote: planet.evidence,
                                         subjectConcept: club.subjectConcept)
        let dependent = ExtractedFact(subject: "조사", relation: "대상", object: "수성", evidence: "관찰 대상을 선정했다.",
                                      objectConcept: planet.subjectConcept)
        func infer(_ source: PriorFactEvidence) throws {
            var fact = dependent
            fact.priorEvidence = [source]
            try db.apply(id: target, version: 1, extraction: Extraction(facts: [fact], todos: []))
        }
        precondition((try? infer(citation)) == nil)
        citation.subjectConcept = planet.subjectConcept
        citation.objectConcept = planet.objectConcept
        try infer(citation)
        let wiki = WikiEntry(title: "조사", summary: "행성인 수성을 관찰한다.", evidence: "관찰 대상을 선정했다.", priorEvidence: [citation])
        var valid = dependent
        valid.priorEvidence = [citation]
        try db.apply(id: target, version: 1, extraction: Extraction(facts: [valid], todos: [], wikiEntries: [wiki]))
        try checkWikiSources(try db.all().first { $0.id == target }!.wikiEntries[0].priorEvidence, [citation], "homonymous planet ID, not club ID")
        let saved = try db.all().first { $0.id == target }!.facts[0]
        precondition(saved.priorEvidence.first?.subjectConcept?.id == "planet")
        try db.correctFact(noteID: target, id: saved.id, subject: saved.subject, relation: "관찰", object: "수성")
        precondition((try? db.correctFact(noteID: target, id: saved.id, subject: "수성", relation: "관찰", object: "수성")) == nil)
        try db.excludeFact(noteID: id, id: planet.id)
        try db.apply(id: id, version: 1, extraction: extraction)
        let visibleIDs = try db.all().first { $0.id == id }!.facts.map(\.id)
        precondition(visibleIDs == [club.id])

        let correctedNote = try db.add(raw)
        try db.apply(id: correctedNote, version: 1, extraction: Extraction(facts: [extraction.facts[0]], todos: []))
        let beforeRename = try db.all().first { $0.id == correctedNote }!.facts[0]
        try db.correctFact(noteID: correctedNote, id: beforeRename.id, subject: "행성 수성", relation: "분류", object: "관찰 대상")
        let historical = try db.concepts(for: correctedNote)
        precondition(historical.contains { $0.id == planet.subjectConcept?.id }, "정정 전 모델 선언도 재정제에서 같은 ID를 찾아야 합니다")
        var otherMeaning = extraction.facts[0]
        otherMeaning.subjectConcept = club.subjectConcept
        try db.apply(id: correctedNote, version: 1, extraction: Extraction(facts: [otherMeaning], todos: []))
        let afterRename = try db.all().first { $0.id == correctedNote }!.facts
        precondition(afterRename.count == 2 && afterRename.contains { $0.subjectConcept?.id == club.subjectConcept?.id })
        let roomRaw = "고요방은 2층 휴게실이다."
        let roomID = try db.add(roomRaw)
        let entry = WikiEntry(title: "고요방", summary: "휴게 공간은 건물 2층에 위치한다.", evidence: roomRaw)
        try db.apply(id: roomID, version: 1, extraction: Extraction(facts: [], todos: [], wikiEntries: [entry]))
        func room() throws -> KnowledgeConcept { try Library(path: path).all().first { $0.id == roomID }!.wikiEntries[0].concept! }
        let original = try room()
        let quote = "고요방을 쉼칸이라고도 부른다."
        let alias = ConceptAlias(conceptID: original.id, name: "쉼칸", evidence: quote)
        let aliasNote = try db.add(quote)
        let aliasBatch = Extraction(facts: [], todos: [], aliases: [alias])
        try db.apply(id: aliasNote, version: 1, extraction: aliasBatch)
        let aliasOnly = try Library(path: path).all().first { $0.id == aliasNote }!
        precondition(aliasOnly.wikiEntries.isEmpty && aliasOnly.facts.isEmpty && aliasOnly.aliases.count == 1)
        precondition(aliasOnly.aliases[0].concept.id == original.id && aliasOnly.aliases[0].evidence == quote && aliasOnly.aliases[0].name == "쉼칸")
        let withAlias = try room()
        precondition(withAlias.id == original.id && withAlias.aliases == ["쉼칸"])
        let fabricated = ConceptAlias(conceptID: original.id, name: "사랑방", evidence: quote)
        precondition((try? db.apply(id: aliasNote, version: 1, extraction: Extraction(facts: [], todos: [], aliases: [fabricated]))) == nil)
        let unchanged = try room()
        precondition(unchanged.aliases == ["쉼칸"])
        let second = try db.add(quote)
        try db.apply(id: second, version: 1, extraction: aliasBatch)
        try db.edit(id: aliasNote, text: "이름을 변경했다.")
        let editedAliasNote = try db.all().first { $0.id == aliasNote }!
        precondition(editedAliasNote.aliases.isEmpty)
        let supportedElsewhere = try room()
        precondition(supportedElsewhere.aliases == ["쉼칸"])
        try db.apply(id: second, version: 1, extraction: Extraction(facts: [], todos: []))
        let withdrawn = try room()
        precondition(withdrawn.id == original.id && withdrawn.aliases.isEmpty)
    }

    static func checkConceptMigration(_ path: String) throws {
        var handle: OpaquePointer?
        precondition(sqlite3_open(path, &handle) == SQLITE_OK)
        // Recorded v2 identities are triples of strings. A correction keeps the original key.
        let fixture = """
            PRAGMA user_version=2;
            CREATE TABLE notes(id TEXT PRIMARY KEY,created REAL,version INTEGER,extracted INTEGER);
            CREATE TABLE revisions(note TEXT,version INTEGER,text TEXT,modified REAL,PRIMARY KEY(note,version));
            CREATE TABLE items(id TEXT PRIMARY KEY,note TEXT,kind TEXT,identity TEXT,subject TEXT,relation TEXT,
                object TEXT,evidence TEXT,evidenceVersion INTEGER,active INTEGER DEFAULT 1,corrected INTEGER DEFAULT 0,
                excluded INTEGER DEFAULT 0,done INTEGER DEFAULT 0,review INTEGER DEFAULT 0,statement TEXT,due TEXT,
                UNIQUE(note,kind,identity));
            CREATE TABLE fact_sources(item TEXT,noteID TEXT,version INTEGER,factID TEXT,subject TEXT,
                relation TEXT,object TEXT,quote TEXT,PRIMARY KEY(item,factID));
            INSERT INTO notes VALUES ('first',1,1,1),('next',2,1,1);
            INSERT INTO revisions VALUES ('first',1,'목성은 행성이다.',1),('next',1,'목성을 관측했다.',2);
            INSERT INTO items(id,note,kind,identity,subject,relation,object,evidence,evidenceVersion,corrected)
                VALUES ('f','first','fact','["목성","분류","천체"]','목성','분류','행성','목성은 행성이다.',1,1),
                       ('wiki-w','next','wiki','["목성","위키 설명","행성 관측 대상에 속한다."]',
                        '목성','위키 설명','행성 관측 대상에 속한다.','목성을 관측했다.',1,0);
            INSERT INTO fact_sources VALUES ('wiki-w','first',1,'f','목성','분류','행성','목성은 행성이다.');
            """
        let inserted = sqlite3_exec(handle, fixture, nil, nil, nil)
        sqlite3_close(handle)
        precondition(inserted == SQLITE_OK)
        let db = try Library(path: path)
        func assertLinked() throws {
            let notes = try Library(path: path).all()
            let fact = notes.first { $0.id == "first" }!.facts[0]
            let wiki = notes.first { $0.id == "next" }!.wikiEntries[0]
            precondition(fact.id == "f" && fact.object == "행성" && wiki.sourceID == "wiki-w")
            precondition(wiki.concept != nil && wiki.concept?.id == fact.subjectConcept?.id)
        }
        try assertLinked()
        let old = ExtractedFact(subject: "목성", relation: "분류", object: "천체", evidence: "목성은 행성이다.")
        try db.apply(id: "first", version: 1, extraction: Extraction(facts: [old], todos: []))
        try assertLinked()
    }

    static func checkWikiEntries(_ path: String) throws {
        let db = try Library(path: path)
        let raw = "마도요는 갯벌에서 갯지렁이를 먹는다."
        let origin = try db.add(raw)
        func note(_ id: String) throws -> Note { try Library(path: path).all().first { $0.id == id }! }
        try db.apply(id: origin, version: 1, extraction: Extraction(facts: [], todos: [], questions: ["쉴 때는?"]))
        let question = try note(origin).clarifications[0]
        try db.answerClarification(noteID: origin, version: 1, id: question.id, answer: "만조 때 쉰다.")
        let food = WikiEntry(title: "마도요의 먹이", summary: "마도요의 먹이에는 갯지렁이가 있다.", evidence: raw, sourceID: "untrusted", factIndices: [0])
        let rest = WikiEntry(title: "마도요의 휴식", summary: "수위가 높아지면 활동을 멈춘다.", evidence: "만조 때 쉰다.")
        let copied = WikiEntry(title: "복사", summary: "갯벌에서 갯지렁이를 먹는다.", evidence: raw)
        let invalid = WikiEntry(title: "모델 질문", summary: "다른 행동을 한다.", evidence: question.question)
        let fact = ExtractedFact(subject: "마도요", relation: "먹이", object: "갯지렁이", evidence: "갯지렁이를 먹는다.")
        let batch = Extraction(facts: [fact], todos: [], wikiEntries: [food, rest, food, copied, invalid])
        try db.apply(id: origin, version: 1, extraction: batch)
        let saved = try note(origin)
        precondition(saved.text == raw && Set(saved.wikiEntries.map(\.title)) == [food.title, rest.title] && saved.wikiEntries.count == 2)
        let entry = saved.wikiEntries.first { $0.title == food.title }!
        precondition(entry.summary == food.summary && entry.evidence == raw && entry.sourceID != nil && entry.sourceID != food.sourceID)
        let localSource = PriorFactEvidence(noteID: origin, version: 1, factID: saved.facts[0].id,
            subject: fact.subject, relation: fact.relation, object: fact.object, quote: fact.evidence,
            subjectConcept: saved.facts[0].subjectConcept, objectConcept: saved.facts[0].objectConcept)
        try checkWikiSources(entry.priorEvidence, [localSource], "same-note factIndices")
        try checkWikiSources(saved.wikiEntries.first { $0.title == rest.title }!.priorEvidence, [], "independent clarification wiki")
        let target = try db.add("관찰한 종류는 마도요였다.")
        func inference(version: Int) -> Extraction {
            let source = PriorFactEvidence(noteID: origin, version: version, factID: entry.sourceID!, subject: entry.title,
                                           relation: WikiEntry.predicate, object: entry.summary, quote: entry.evidence)
            let result = ExtractedFact(subject: "관찰한 새", relation: "먹이", object: "갯지렁이",
                                       evidence: "관찰한 종류는 마도요였다.", priorEvidence: [source])
            return Extraction(facts: [result], todos: [])
        }
        try db.apply(id: target, version: 1, extraction: inference(version: 1))
        let initial = try note(target)
        precondition(!initial.facts[0].needsReview)
        try db.excludeFact(noteID: origin, id: saved.facts[0].id)
        let excluded = try note(origin), dependent = try note(target)
        precondition(excluded.wikiEntries.map(\.title) == [rest.title] && dependent.facts[0].needsReview)
        try db.restore(noteID: origin, id: saved.facts[0].id)
        let restored = try note(target)
        precondition(!restored.facts[0].needsReview)
        try db.apply(id: origin, version: 1, extraction: Extraction(facts: [fact], todos: []))
        let withdrawn = try note(origin), missing = try note(target)
        precondition(withdrawn.wikiEntries.isEmpty && missing.facts[0].needsReview)
        try db.apply(id: origin, version: 1, extraction: batch)
        let retried = try note(target)
        precondition(!retried.facts[0].needsReview)
        try db.edit(id: origin, text: raw + " 다음 날에도 관찰했다.")
        try db.apply(id: origin, version: 1, extraction: batch)
        let pending = try note(origin)
        precondition(pending.wikiEntries.isEmpty && !pending.extracted)
        try db.apply(id: origin, version: 2, extraction: batch)
        let revision = try note(origin)
        precondition(revision.wikiEntries.map(\.title) == [food.title])
        precondition((try? db.apply(id: target, version: 1, extraction: inference(version: 1))) == nil)
        try db.apply(id: target, version: 1, extraction: inference(version: 2))
        try db.correctFact(noteID: origin, id: revision.facts[0].id, subject: "마도요", relation: "관찰한 먹이", object: "갯지렁이")
        let corrected = try note(origin), needsReview = try note(target)
        precondition(corrected.wikiEntries.isEmpty && needsReview.facts[0].needsReview)

        let overlapID = try db.add("습지에서 멸종위기 조류를 기록했다. 조사원은 습지에서 멸종위기 조류를 기록했다. 안내문에는 습지에서 멸종위기 조류를 보호하라고 썼다.")
        let overlap = WikiEntry(title: "습지 조사", summary: "보호가 필요한 새를 현장에서 관찰한다.",
                                evidence: "조사원은 습지에서 멸종위기 조류를", factIndices: [0])
        let distinct = WikiEntry(title: "관찰 안내문", summary: "안내문은 조사 대상 새들의 보호를 권한다.",
                                 evidence: "안내문에는 습지에서 멸종위기 조류를")
        let observed = ExtractedFact(subject: "조사원", relation: "관찰", object: "멸종위기 조류",
                                     evidence: "습지에서 멸종위기 조류를 기록했다.")
        try db.apply(id: overlapID, version: 1, extraction: Extraction(facts: [observed], todos: [], wikiEntries: [overlap, distinct]))
        let beforeExclusion = try note(overlapID)
        precondition(beforeExclusion.wikiEntries.count == 2)
        try db.excludeFact(noteID: overlapID, id: beforeExclusion.facts[0].id)
        let afterExclusion = try note(overlapID)
        precondition(afterExclusion.wikiEntries.map(\.title) == [distinct.title],
                     "해당 관계에 의존하는 위키 설명만 회수해야 합니다.")
    }

    static func checkWikiSources(_ actual: [PriorFactEvidence], _ expected: [PriorFactEvidence], _ label: String) throws {
        func addresses(_ sources: [PriorFactEvidence]) -> [[String]] {
            sources.map { [$0.noteID, String($0.version), $0.factID, $0.quote, $0.subject, $0.relation, $0.object,
                           $0.subjectConcept?.id ?? "", $0.objectConcept?.id ?? ""] }
        }
        let got = addresses(actual), want = addresses(expected)
        let log = try JSONSerialization.data(withJSONObject: ["case": label, "expected": want, "actual": got], options: [.sortedKeys])
        FileHandle.standardOutput.write(log + Data("\n".utf8))
        precondition(got == want, "Stored wiki direct source addresses were not restored: " + label)
    }

    static func checkWikiSourceReadback(_ path: String) throws {
        var writes = 0
        let db = try Library(path: path, fault: { if $0 == .beforeCommit { writes += 1 } })
        let opening = KnowledgeConcept(id: "opening", name: "개관식"), hall = KnowledgeConcept(id: "hall", name: "본관")
        let a = try db.add("개관식은 본관에서 연다.")
        let venue = ExtractedFact(subject: opening.name, relation: "장소", object: hall.name, evidence: "개관식은 본관에서 연다.",
                                  subjectConcept: opening, objectConcept: hall)
        try db.apply(id: a, version: 1, extraction: Extraction(facts: [venue], todos: []))
        let factID = try db.all()[0].facts[0].id
        let original = PriorFactEvidence(noteID: a, version: 1, factID: factID, subject: opening.name, relation: "장소", object: hall.name,
                                         quote: venue.evidence, subjectConcept: opening, objectConcept: hall)
        let b = try db.add("리허설은 개관식 장소를 따른다.")
        let rehearsal = KnowledgeConcept(id: "rehearsal", name: "리허설")
        let bridge = WikiEntry(title: rehearsal.name, summary: "리허설 장소는 본관이다.", evidence: "리허설은 개관식 장소를 따른다.",
                               priorEvidence: [original, original], concept: rehearsal)
        try db.apply(id: b, version: 1, extraction: Extraction(facts: [], todos: [], wikiEntries: [bridge]))
        let bridgeID = try db.all().first { $0.id == b }!.wikiEntries[0].sourceID!
        let directWiki = PriorFactEvidence(noteID: b, version: 1, factID: bridgeID, subject: rehearsal.name, relation: WikiEntry.predicate,
                                           object: bridge.summary, quote: bridge.evidence, subjectConcept: rehearsal)
        let c = try db.add("안내팀은 리허설 장소에서 안내한다. 접수는 아홉 시다.")
        let team = KnowledgeConcept(id: "team", name: "안내팀"), guide = KnowledgeConcept(id: "guide", name: "안내")
        let registration = KnowledgeConcept(id: "registration", name: "접수"), nine = KnowledgeConcept(id: "nine", name: "아홉 시")
        let time = ExtractedFact(subject: registration.name, relation: "시각", object: nine.name, evidence: "접수는 아홉 시다.",
                                subjectConcept: registration, objectConcept: nine)
        let role = ExtractedFact(subject: team.name, relation: "역할", object: guide.name, evidence: "안내팀은 리허설 장소에서 안내한다.",
                                subjectConcept: team, objectConcept: guide)
        let consumer = WikiEntry(title: team.name, summary: "안내팀은 본관에서 접수를 안내한다.", evidence: role.evidence,
                                 factIndices: [1, 0, 1], priorEvidence: [directWiki, directWiki], concept: team)
        let independent = WikiEntry(title: registration.name, summary: "접수 시작 시각은 아홉 시다.", evidence: time.evidence, factIndices: [])
        try db.apply(id: c, version: 1, extraction: Extraction(facts: [time, role], todos: [], wikiEntries: [consumer, independent]))
        let saved = try db.all().first { $0.id == c }!
        let roleID = saved.facts.first { $0.subject == team.name }!.id, timeID = saved.facts.first { $0.subject == registration.name }!.id
        let expected = [PriorFactEvidence(noteID: c, version: 1, factID: roleID, subject: team.name, relation: "역할", object: guide.name,
                                         quote: role.evidence, subjectConcept: team, objectConcept: guide),
                        PriorFactEvidence(noteID: c, version: 1, factID: timeID, subject: registration.name, relation: "시각", object: nine.name,
                                         quote: time.evidence, subjectConcept: registration, objectConcept: nine), directWiki]
        // Observe the persisted rows through a separate read-only fixture handle.
        var handle: OpaquePointer?
        precondition(sqlite3_open_v2(path, &handle, SQLITE_OPEN_READONLY, nil) == SQLITE_OK)
        defer { sqlite3_close(handle) }
        func storedRows() -> [[String]] {
            let sql = """
                SELECT 'note',id,CAST(version AS TEXT),CAST(extracted AS TEXT) FROM notes
                UNION ALL SELECT 'revision',note,CAST(version AS TEXT),text FROM revisions
                UNION ALL SELECT 'item',id,kind,printf('%d/%d/%d',active,excluded,review) FROM items
                UNION ALL SELECT 'source',item,factID,printf('%d',version)||quote FROM fact_sources
                ORDER BY 1,2,3,4
                """
            var statement: OpaquePointer?
            precondition(sqlite3_prepare_v2(handle, sql, -1, &statement, nil) == SQLITE_OK)
            defer { sqlite3_finalize(statement) }
            var rows: [[String]] = [], step = sqlite3_step(statement)
            while step == SQLITE_ROW {
                rows.append((0..<4).map { String(cString: sqlite3_column_text(statement, Int32($0))) })
                step = sqlite3_step(statement)
            }
            precondition(step == SQLITE_DONE)
            return rows
        }
        let before = storedRows(), priorWrites = writes
        for notes in [try db.all(), try db.all(), try Library(path: path).all()] {
            let middle = notes.first { $0.id == b }!.wikiEntries[0]
            let entries = notes.first { $0.id == c }!.wikiEntries
            let last = entries.first { $0.summary == consumer.summary }!
            try checkWikiSources(middle.priorEvidence, [original], "direct fact deduplicated after all/reopen")
            try checkWikiSources(last.priorEvidence, expected, "local order then direct wiki, no transitive address")
            try checkWikiSources(entries.first { $0.summary == independent.summary }!.priorEvidence, [], "empty support remains empty")
            precondition(Set(last.supportingNoteIDs ?? []) == [a, b] && !last.priorEvidence.contains { $0.noteID == a },
                         "Transitive support IDs were confused with direct source addresses")
        }
        precondition(storedRows() == before && writes == priorWrites, "Repeated reads changed rows, revisions, refinement state or wrote")
        let captured = try db.all().first { $0.id == c }!.wikiEntries.first { $0.summary == consumer.summary }!.priorEvidence
        let capturedWiki = captured[2]
        let v1 = try db.revisionText(id: capturedWiki.noteID, version: capturedWiki.version)
        precondition(v1 == bridge.evidence && capturedWiki.quote == bridge.evidence)
        try db.excludeFact(noteID: a, id: factID)
        let excluded = try db.all()
        precondition(excluded.first { $0.id == b }!.wikiEntries.isEmpty)
        precondition(excluded.first { $0.id == c }!.wikiEntries.map(\.summary) == [independent.summary])
        try db.restore(noteID: a, id: factID)
        try checkWikiSources(try db.all().first { $0.id == c }!.wikiEntries.first { $0.summary == consumer.summary }!.priorEvidence,
                             expected, "exclude/restore preserves direct addresses")
        try db.edit(id: b, text: "리허설 장소를 다시 확인한다.")
        try checkWikiSources(captured, expected, "captured v1 is unchanged after source v2")
        let oldText = try db.revisionText(id: capturedWiki.noteID, version: capturedWiki.version)
        let versions = try db.versions(id: b), current = try db.all()
        precondition(oldText == v1 && versions == [2, 1] && capturedWiki.version == 1)
        precondition(current.first { $0.id == b }!.version == 2 && current.first { $0.id == b }!.wikiEntries.isEmpty)
        precondition(current.first { $0.id == c }!.wikiEntries.map(\.summary) == [independent.summary],
                     "Current all() resurrected a consumer with invalid v1 support")
        FileHandle.standardOutput.write(Data("Wiki source readback: rows/revisions/extracted unchanged; direct order/dedup; transitive IDs separate; captured v1 retained; invalid consumers excluded\n".utf8))
    }

    static func checkLegacyWikiGrounding(_ path: String) throws {
        let db = try Library(path: path)
        let venue = try db.add("개관식은 본관에서 연다.")
        let location = ExtractedFact(subject: "개관식", relation: "장소", object: "본관", evidence: "개관식은 본관에서 연다.")
        try db.apply(id: venue, version: 1, extraction: Extraction(facts: [location], todos: []))
        let source = PriorFactEvidence(noteID: venue, version: 1, factID: try db.all()[0].facts[0].id, subject: location.subject,
                                       relation: location.relation, object: location.object, quote: location.evidence)
        let raw = "리허설은 개관식과 같은 곳에서 한다."
        let rehearsal = try db.add(raw)
        let inferred = ExtractedFact(subject: "리허설", relation: "장소", object: "본관", evidence: raw, priorEvidence: [source])
        let wiki = WikiEntry(title: "리허설", summary: "본관에서 리허설을 진행한다.", evidence: raw)
        try db.apply(id: rehearsal, version: 1, extraction: Extraction(facts: [inferred], todos: [], wikiEntries: [wiki]))
        let archiveRaw = "기록관은 동문에 있고 화요일은 휴관한다."
        let archive = try db.add(archiveRaw)
        let gate = ExtractedFact(subject: "기록관", relation: "위치", object: "동문", evidence: archiveRaw)
        let closing = WikiEntry(title: "기록관", summary: "화요일은 기록관의 정기 휴관일이다.", evidence: "화요일은 휴관한다.", factIndices: [])
        let archiveBatch = Extraction(facts: [gate], todos: [], wikiEntries: [closing])
        try db.apply(id: archive, version: 1, extraction: archiveBatch)
        let oldArchive = try db.all().first { $0.id == archive }!
        try db.excludeFact(noteID: archive, id: oldArchive.facts[0].id)
        // v1 stored this local link separately and only by quotation overlap.
        var handle: OpaquePointer?
        precondition(sqlite3_open(path, &handle) == SQLITE_OK)
        defer { sqlite3_close(handle) }
        let legacy = """
            CREATE TABLE wiki_fact_grounding (wiki TEXT, fact TEXT, version INTEGER, wikiQuote TEXT);
            INSERT INTO wiki_fact_grounding
                SELECT w.id,f.id,w.evidenceVersion,w.evidence FROM items w JOIN items f ON f.note=w.note
                WHERE w.kind='wiki' AND f.kind='fact';
            PRAGMA user_version=1;
            """
        precondition(sqlite3_exec(handle, legacy, nil, nil, nil) == SQLITE_OK)
        let migrated = try Library(path: path)
        let oldClosing = try migrated.all().first { $0.id == archive }!
        precondition(oldClosing.wikiEntries.isEmpty, "기존 사용자의 제외 결정을 이관 중에 되살리면 안 됩니다")
        try migrated.apply(id: archive, version: 1, extraction: archiveBatch)
        let refinedArchive = try Library(path: path).all().first { $0.id == archive }!
        precondition(refinedArchive.facts.isEmpty && refinedArchive.wikiEntries.map(\.summary) == [closing.summary],
                     "명시적인 근거로 다시 정제하면 오래된 인용 겹침 연결이 교체되어야 합니다")
        let migratedNote = try migrated.all().first { $0.id == rehearsal }!
        precondition(migratedNote.wikiEntries.count == 1)
        let oldWiki = PriorFactEvidence(noteID: rehearsal, version: 1, factID: migratedNote.wikiEntries[0].sourceID!,
                                        subject: wiki.title, relation: WikiEntry.predicate, object: wiki.summary, quote: raw)
        // Closing the loop through the newly migrated dependency must roll back the entire extraction.
        var loop = location
        loop.priorEvidence = [oldWiki]
        precondition((try? migrated.apply(id: venue, version: 1, extraction: Extraction(facts: [loop], todos: []))) == nil)
        try migrated.edit(id: venue, text: "개관식은 별관에서 연다.")
        let pending = try Library(path: path).all().first { $0.id == rehearsal }!
        precondition(pending.wikiEntries.isEmpty && pending.facts.first?.needsReview == true)
    }

    static func checkPriorEvidence(_ path: String) throws {
        let db = try Library(path: path)
        let originID = try db.add("매입과 매출 코드가 있다.")
        try db.apply(id: originID, version: 1, extraction: Extraction(facts: [], todos: [], questions: ["매출 코드는?"]))
        let prompt = try db.all()[0].clarifications[0]
        let origin = ExtractedFact(subject: "2", relation: "의미", object: "매출", evidence: "2는 매출이다.")
        try db.answerClarification(noteID: originID, version: 1, id: prompt.id, answer: origin.evidence)
        try db.apply(id: originID, version: 1, extraction: Extraction(facts: [origin], todos: []))
        let sourceFact = try db.all()[0].facts[0]
        let source = PriorFactEvidence(noteID: originID, version: 1, factID: sourceFact.id,
                                       subject: "2", relation: "의미", object: "매출", quote: origin.evidence)
        let typeID = try db.add("전표는 거래 서류다.")
        let type = ExtractedFact(subject: "전표", relation: "분류", object: "거래 서류", evidence: "전표는 거래 서류다.")
        try db.apply(id: typeID, version: 1, extraction: Extraction(facts: [type], todos: []))
        let typeFactID = try db.all().first { $0.id == typeID }!.facts[0].id
        let typeSource = PriorFactEvidence(noteID: typeID, version: 1, factID: typeFactID,
                                           subject: type.subject, relation: type.relation, object: type.object, quote: type.evidence)
        let targetID = try db.add("전표의 코드는 2이다.")
        let association = ExtractedFact(subject: "전표", relation: "종류", object: "매출", evidence: "전표의 코드는 2이다.",
                                       priorEvidence: [source, typeSource, source])
        let batchJSON = try JSONEncoder().encode(Extraction(facts: [association], todos: []))
        let batch = try JSONDecoder().decode(Extraction.self, from: batchJSON)
        try db.apply(id: targetID, version: 1, extraction: batch)
        func target() throws -> Fact { try Library(path: path).all().first { $0.id == targetID }!.facts[0] }
        let saved = try target()
        precondition(saved.priorEvidence == [source, typeSource] && !saved.needsReview && saved.evidence == association.evidence)

        let bad = PriorFactEvidence(noteID: originID, version: 1, factID: sourceFact.id,
                                    subject: "2", relation: "의미", object: "매입", quote: source.quote)
        let derived = PriorFactEvidence(noteID: targetID, version: 1, factID: saved.id,
                                        subject: saved.subject, relation: saved.relation, object: saved.object, quote: saved.evidence)
        let third = try db.add("이 전표는 후처리한다.")
        let changedQuote = PriorFactEvidence(noteID: originID, version: 1, factID: sourceFact.id,
                                             subject: "2", relation: "의미", object: "매출",
                                             quote: source.quote.decomposedStringWithCanonicalMapping)
        for ref in [bad, derived, changedQuote] {
            let valid = ExtractedFact(subject: "전표", relation: "처리", object: "후처리", evidence: "후처리한다.")
            var invalid = ExtractedFact(subject: "전표", relation: "처리", object: "매출 후처리", evidence: "이 전표는 후처리한다.")
            invalid.priorEvidence = [source, ref]
            precondition((try? db.apply(id: third, version: 1, extraction: Extraction(facts: [valid, invalid], todos: []))) == nil)
            let rolledBack = try db.all().first { $0.id == third }!
            precondition(rolledBack.facts.isEmpty && !rolledBack.extracted)
        }
        var selfReference = origin
        selfReference.priorEvidence = [source]
        precondition((try? db.apply(id: originID, version: 1, extraction: Extraction(facts: [selfReference], todos: []))) == nil)

        for quote in [saved.evidence, nil] {
            try db.correctFact(noteID: targetID, id: saved.id, subject: saved.subject, relation: saved.relation,
                               object: saved.object, evidence: quote)
        }
        try db.excludeFact(noteID: originID, id: sourceFact.id)
        let excluded = try target()
        precondition(excluded.needsReview && excluded.priorEvidence == [source, typeSource])
        precondition((try? db.apply(id: targetID, version: 1, extraction: batch)) == nil)
        try db.correctFact(noteID: originID, id: sourceFact.id, subject: "2", relation: "의미", object: "매입",
                           evidence: "매입과 매출 코드가 있다.")
        try db.restore(noteID: originID, id: sourceFact.id)
        let restored = try target()
        precondition(!restored.needsReview && restored.priorEvidence == [source, typeSource])
        try db.correctFact(noteID: originID, id: sourceFact.id, subject: "2", relation: "의미", object: "매입")
        let changed = try target()
        precondition(changed.needsReview)
        try db.correctFact(noteID: originID, id: sourceFact.id, subject: "2", relation: "의미", object: "매출")
        try db.correctFact(noteID: targetID, id: saved.id, subject: "전표", relation: "코드", object: "2", evidence: saved.evidence)
        try db.apply(id: targetID, version: 1, extraction: batch)
        let corrected = try target()
        precondition(corrected.priorEvidence.isEmpty && !corrected.needsReview && corrected.object == "2")

        var late = ExtractedFact(subject: "전표", relation: "종류", object: "매출", evidence: "이 전표는 후처리한다.")
        late.priorEvidence = [source]
        try db.apply(id: third, version: 1, extraction: Extraction(facts: [late], todos: []))
        try db.edit(id: originID, text: "2는 매출이다. 새 설명.")
        try db.apply(id: originID, version: 2, extraction: Extraction(facts: [origin], todos: []))
        let oldReference = try db.all().first { $0.id == third }!.facts[0]
        precondition(oldReference.needsReview && oldReference.priorEvidence == [source])
        precondition((try? db.apply(id: third, version: 1, extraction: Extraction(facts: [late], todos: []))) == nil)
    }

    static func checkClarifications(_ path: String) throws {
        let db = try Library(path: path)
        let raw = "반품은 별도 처리한다. 그 날짜가 기준이다."
        let id = try db.add(raw)
        let question = "회계팀 검토일이 기준인가요?"
        let reply = """
            {"facts":[{"subject":"반품","relation":"처리","object":"별도","evidence":"반품은 별도 처리한다."}],
             "todos":[],"questions":["  회계팀 검토일이 기준인가요?  ","회계팀 검토일이 기준인가요?","담당자는 누구인가요?"," "]}
            """
        let first = try JSONDecoder().decode(Extraction.self, from: Data(reply.utf8))
        try db.apply(id: id, version: 1, extraction: first)
        let opened = try Library(path: path).all()[0]
        precondition(opened.extracted && opened.facts.count == 1)
        precondition(opened.clarifications.map(\.question) == [question, "담당자는 누구인가요?"])
        precondition(opened.evidenceTexts == [raw])
        let prompt = opened.clarifications[0].id
        let next = Extraction(facts: first.facts, todos: [], questions: [question, "어디에 알리나요?"])
        try db.apply(id: id, version: 1, extraction: next)
        let pending = try db.all()[0].clarifications
        precondition(pending.map(\.question) == [question, "어디에 알리나요?"] && pending[0].id == prompt)
        precondition((try? db.answerClarification(noteID: id, version: 1, id: prompt, answer: "  ")) == nil)
        let answer = "  승인일 기준이다.  "
        try db.answerClarification(noteID: id, version: 1, id: prompt, answer: answer)
        try db.answerClarification(noteID: id, version: 1, id: pending[1].id, answer: "화요일에 총무팀에 알린다.")
        let saved = try Library(path: path).all()[0]
        precondition(saved.text == raw && saved.version == 1 && !saved.extracted)
        precondition(saved.evidenceTexts == [raw, answer, "화요일에 총무팀에 알린다."])
        precondition((try? db.answerClarification(noteID: id, version: 1, id: prompt, answer: "주문일")) == nil)

        let accepted = ExtractedFact(subject: "반품", relation: "기준", object: "승인일", evidence: "승인일 기준이다.")
        let invalid = [question, raw + answer, answer + "화요일에 총무팀에 알린다."]
        let rejected = invalid.map { ExtractedFact(subject: "반품", relation: "기준", object: "회계일", evidence: $0) }
        let task = ExtractedTodo(title: "총무팀에 알림", evidence: "화요일에 총무팀에 알린다.", due: "화요일")
        let retry = Extraction(facts: first.facts + [accepted] + rejected,
                               todos: [task] + invalid.map { ExtractedTodo(title: "잘못된 인용", evidence: $0) },
                               questions: [question, "보관 기간은?"])
        try db.apply(id: id, version: 1, extraction: retry, expectedAnswers: [])
        let stale = try db.all()[0]
        precondition(!stale.extracted && stale.facts.count == 1 && stale.todos.isEmpty)
        try db.apply(id: id, version: 1, extraction: retry, expectedAnswers: [answer, task.evidence])
        try db.answerClarification(noteID: id, version: 1, id: prompt, answer: answer)
        let complete = try db.all()[0]
        precondition(complete.extracted && complete.facts.count == 2 && complete.todos.map(\.due) == ["화요일"])
        precondition(complete.clarifications.map(\.answer) == [answer, task.evidence, nil])
        let factID = complete.facts.first { $0.object == "승인일" }!.id
        for quote in invalid {
            precondition((try? db.correctFact(noteID: id, id: factID, subject: "반품", relation: "기준일",
                                              object: "승인일", evidence: quote)) == nil)
        }
        try db.correctFact(noteID: id, id: factID, subject: "반품", relation: "기준일", object: "승인일", evidence: "승인일")
        try db.edit(id: id, text: "새 기록")
        let edited = try Library(path: path).all()[0]
        precondition(edited.clarifications.isEmpty && edited.evidenceTexts == ["새 기록"])
        precondition(edited.facts[0].needsReview && edited.facts[0].evidenceVersion == 1)
        let history = try db.clarifications(noteID: id, version: 1)
        precondition(history[0].answer == answer && history[1].answer == task.evidence)
        let staleID = complete.clarifications[2].id
        precondition((try? db.answerClarification(noteID: id, version: 1, id: staleID, answer: "1년")) == nil)
        try db.apply(id: id, version: 2, extraction: retry)
        let latest = try db.all()[0]
        precondition(latest.facts.count == 1 && latest.facts[0].needsReview && latest.todos.isEmpty)
        precondition(latest.clarifications.allSatisfy { $0.answer == nil })
    }

    static func checkRefinedStatements(_ path: String) throws {
        let db = try Library(path: path)
        let text = "매입/매출 헤더야 TRANS_DI로 매출/매입이 구분돼"
        let id = try db.add(text)
        let reply = """
            {"facts":[{"subject":"TRANS_DI","relation":"용도","object":"거래 유형 구분",
            "statement":"헤더의 TRANS_DI 값으로 매입과 매출을 구분한다.","evidence":"TRANS_DI로 매출/매입이 구분돼"}],"todos":[]}
            """
        let extraction = try JSONDecoder().decode(Extraction.self, from: Data(reply.utf8))
        try db.apply(id: id, version: 1, extraction: extraction)
        let fact = try Library(path: path).all()[0].facts[0]
        precondition(fact.statement == "헤더의 TRANS_DI 값으로 매입과 매출을 구분한다.", "정제 문장이 저장 후 사라졌습니다")
        precondition(fact.evidence == "TRANS_DI로 매출/매입이 구분돼")

        var retry = extraction.facts[0]
        for unusable in [nil, "  ", text, fact.evidence + "."] {
            retry.statement = unusable
            try db.apply(id: id, version: 1, extraction: Extraction(facts: [retry], todos: []))
            let fallback = try db.all()[0].facts[0]
            precondition(fallback.id == fact.id && fallback.statement == nil)
            precondition(fallback.relationPath == "TRANS_DI → 용도 → 거래 유형 구분" && fallback.evidence == fact.evidence)
        }
        try db.apply(id: id, version: 1, extraction: extraction)
        try db.correctFact(noteID: id, id: fact.id, subject: "TRANS_DI", relation: "구분 대상", object: "매입·매출")
        try db.apply(id: id, version: 1, extraction: extraction)
        let corrected = try db.all()[0].facts[0]
        precondition(corrected.statement == nil && corrected.relationPath == "TRANS_DI → 구분 대상 → 매입·매출")
    }

    static func checkOccurrences(_ db: Library) throws {
        let title = "점검표 보내기"
        let first = ExtractedTodo(title: title, evidence: "이번 금요일 점검표 보내기", due: "이번 금요일")
        let second = ExtractedTodo(title: title, evidence: "다음 금요일 점검표 보내기", due: "다음 금요일")
        let id = try db.add(first.evidence + ". " + second.evidence)
        let invalid = ExtractedFact(subject: "점검표", relation: "보내기\u{0}무시", object: "회계팀", evidence: first.evidence)
        let batch = Extraction(facts: [invalid], todos: [first, second])
        try db.apply(id: id, version: 1, extraction: batch)
        let note = try db.all()[0]
        precondition(note.todos.count == 2 && note.facts.isEmpty)
        let done = note.todos.first { $0.due == first.due }!
        try db.toggle(noteID: id, todoID: done.id)
        let reworded = ExtractedTodo(title: "점검표 발송", evidence: first.evidence, due: first.due)
        try db.apply(id: id, version: 1, extraction: Extraction(facts: [], todos: [second, reworded]))
        let repeated = try db.all()[0].todos
        precondition(repeated.count == 2 && repeated.filter(\.done).map(\.id) == [done.id])
        try db.excludeTodo(noteID: id, id: done.id)
        let hidden = try db.all()[0].todos
        precondition(hidden.count == 1 && !hidden[0].done)
        try db.restore(noteID: id, id: done.id)
        let restored = try db.all()[0].todos
        precondition(restored.count == 2 && restored.first { $0.id == done.id }?.done == true)
        let later = ExtractedTodo(title: title, evidence: "다다음 금요일 점검표 보내기", due: "다다음 금요일")
        try db.edit(id: id, text: later.evidence)
        try db.apply(id: id, version: 2, extraction: Extraction(facts: [], todos: [later]))
        let rescheduled = try db.all()[0].todos
        precondition(rescheduled.count == 1 && !rescheduled[0].done && rescheduled[0].id != done.id)
    }
    static func checkLegacyOccurrence(_ path: String) throws {
        let db = try Library(path: path)
        let quote = "금요일과 월요일에 점검표 보내기"
        let friday = ExtractedTodo(title: "점검표", evidence: quote, due: "금요일")
        let monday = ExtractedTodo(title: "점검표", evidence: quote, due: "월요일")
        let oldFact = ExtractedFact(subject: "EX_T_DEMOX120", relation: "종류", object: "매출 데이터 아이템",
                                    evidence: "EX_T_DEMOX120은 매출 데이터 아이템이고")
        let id = try db.add(oldFact.evidence + "\n" + quote)
        try db.apply(id: id, version: 1, extraction: Extraction(facts: [oldFact], todos: [friday]))
        let originalID = try db.all()[0].todos[0].id
        try db.toggle(noteID: id, todoID: originalID)
        var handle: OpaquePointer?
        precondition(sqlite3_open(path, &handle) == SQLITE_OK)
        defer { sqlite3_close(handle) }
        let legacy = """
            DROP TABLE fact_sources;
            ALTER TABLE items DROP COLUMN statement;
            UPDATE items SET identity='["점검표","",""]' WHERE kind='todo';
            PRAGMA user_version=0;
            """
        precondition(sqlite3_exec(handle, legacy, nil, nil, nil) == SQLITE_OK)
        let reopened = try Library(path: path)
        let migrated = try reopened.all()[0].facts[0]
        precondition(migrated.priorEvidence.isEmpty && !migrated.needsReview)
        precondition(migrated.statement == nil && migrated.relationPath == "EX_T_DEMOX120 → 종류 → 매출 데이터 아이템")
        precondition(migrated.evidence == oldFact.evidence)
        try reopened.apply(id: id, version: 1, extraction: Extraction(facts: [], todos: [monday, friday]))
        let values = try reopened.all()[0].todos
        precondition(values.count == 2 && values.filter(\.done).map(\.id) == [originalID])
        precondition(values.first { $0.due == "월요일" }?.done == false)
        let renamed = ExtractedTodo(title: "점검표 발송", evidence: quote, due: "금요일")
        try reopened.apply(id: id, version: 1, extraction: Extraction(facts: [], todos: [monday, renamed]))
        let retried = try reopened.all()[0].todos
        precondition(retried.count == 2 && retried.filter(\.done).map(\.id) == [originalID])
    }
}
