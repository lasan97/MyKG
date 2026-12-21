import Foundation
import SQLite3
import Combine

@MainActor
private final class HeldQueryModels: ModelCalling {
    var autoInterpret = false
    var usesReviewer = false
    var usesLayaJudge = false
    var inputs: [String] = []
    var pending: [Int: CheckedContinuation<String, Error>] = [:]
    func isConfigured(_ role: ModelRole) -> Bool { role == .answer }
    func reviewWithLaya(_ points: [AnswerPoint]) async throws -> [AnswerPoint] { fatalError("Unexpected review") }
    func request(_ role: ModelRole, system: String, user: String) async throws -> String {
        precondition(role == .answer)
        let id = inputs.count
        inputs.append(user)
        // Deliberately ignores cancellation, as an already delivered remote response could.
        return try await withCheckedThrowingContinuation { pending[id] = $0 }
    }
    func finish(_ id: Int, _ points: [AnswerPoint]) throws {
        pending.removeValue(forKey: id)!.resume(returning: try ModelJSON.string(["points": points]))
    }
}

private final class ProjectionFaults {
    private let lock = NSLock()
    private var failing = false
    private(set) var failures = 0
    func set(_ value: Bool) { lock.lock(); defer { lock.unlock() }; failing = value }
    func check(_ point: ProjectionFaultPoint) throws {
        lock.lock(); defer { lock.unlock() }
        if failing { failures += 1; throw WorkspaceIssue("synthetic projection failure") }
    }
}

@main
enum QueryContractChecks {
    static func require(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        if try !value() { throw WorkspaceIssue(message) }
    }
    @MainActor static func wait(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
        while !condition() {
            guard ContinuousClock.now < deadline else { throw WorkspaceIssue("Query contract timeout") }
            try await Task.sleep(for: .milliseconds(10))
        }
    }
    @MainActor static func initialQueryRecovery(_ root: URL) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let db = try Library(path: root.appendingPathComponent("library.sqlite3").path)
        let id = try db.add("저장된 근거 문장")
        let models = HeldQueryModels()
        var failRead = true
        let work = Workspace(models: models, directory: root, libraryFault: {
            if $0 == .beforeReadAll && failRead { throw WorkspaceIssue("initial query read failure") }
        })
        work.showQuestions(); work.question = "근거 문장은?"; work.ask()
        try await Task.sleep(for: .milliseconds(50))
        try require(!work.answering && work.querySession == nil && work.answer == nil && models.inputs.isEmpty,
                    "Initial read failure must not answer with an empty source set")
        failRead = false; work.retryInitialLoad()
        try await wait { !work.isProjecting }
        work.ask()
        try await wait { models.pending[0] != nil }
        try require(models.inputs[0].contains("저장된 근거 문장"), "Recovered query omitted existing evidence")
        try models.finish(0, [AnswerPoint(statement: "근거 확인", sourceID: id, quote: "저장된 근거 문장")])
        try await wait { !work.answering }
        try require(work.answer?.first?.sourceID == id, "Recovered query did not resolve the existing source")
    }

    @MainActor static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mykg-query-contract-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        try await initialQueryRecovery(root.appendingPathComponent("initial-query"))
        try await queuedQueryCancellation(root.appendingPathComponent("queued-query"))
        let db = try Library(path: root.appendingPathComponent("library.sqlite3").path)
        let text = "🙂 공통 문구 공통 문구. 장소는 본관이다. 접수는 아홉 시다."
        let id = try db.add(text)
        try db.apply(id: id, version: 1, extraction: Extraction(
            facts: [ExtractedFact(subject: "모임", relation: "장소", object: "본관", evidence: "장소는 본관이다.")],
            todos: [ExtractedTodo(title: "접수", evidence: "접수는 아홉 시다.")], questions: ["첫 질문", "두 번째 질문"]))
        let questions = try db.all()[0].clarifications
        try db.answerClarification(noteID: id, version: 1, id: questions[0].id, answer: "공통 문구")
        let faults = ProjectionFaults(), models = HeldQueryModels()
        var failRead = false
        let work = Workspace(models: models, directory: root,
                             libraryFault: { if $0 == .beforeReadAll && failRead { throw WorkspaceIssue("synthetic reload failure") } },
                             projectionFault: faults.check)
        try await wait { !work.isProjecting }
        work.select(id); work.startMode(.question); work.question = "공통 문구와 접수는?"
        work.ask()
        try await wait { models.pending[0] != nil }
        let session = work.querySession!, run = work.projectionRunID
        work.project()
        try await wait { !work.isProjecting }
        try require(work.querySession?.id == session.id && work.answering && work.projectionRunID != run,
                    "Same-data projection cancelled the pending query")
        try require(work.dataGeneration == session.generation && !work.queryNeedsRefresh, "Projection advanced data generation")
        let page = work.page, mode = work.mode, selection = work.selection
        let ref = SourceReference(noteID: id, version: 1)
        let visit = work.openSource(ref)
        try require(visit.status == .available && visit.isReadOnly && visit.querySessionID == session.id, "Read-only visit missing")
        try models.finish(0, [AnswerPoint(statement: "공통 문구", sourceID: id, quote: "공통 문구")])
        try await wait { !work.answering }
        try require(work.sourceVisit?.reference == ref && work.page == page && work.mode == mode && work.selection == selection,
                    "A background answer moved the source view")
        let answer = work.answer, resolved = work.resolvedAnswer!
        try require(resolved[0].sources.count == 3 && resolved[0].sources.allSatisfy { $0.version == 1 }, "Repeated source candidates lost")
        for candidate in resolved[0].sources {
            try require(work.openSource(candidate).status == .available, "Captured citation did not resolve to immutable text")
        }
        work.closeSource()
        try require(work.querySession?.id == session.id && work.answer == answer && models.inputs.count == 1,
                    "Source round-trip changed the question/answer or called the model")
        try require(work.question == session.question && !work.queryNeedsRefresh, "Unchanged source return became stale")
        work.project()
        try await wait { !work.isProjecting }
        try require(work.answer == answer && work.querySession?.id == session.id && !work.queryNeedsRefresh,
                    "Same-data publication erased the completed answer")

        // Same-version semantic changes retain the completed answer but immediately invalidate currency.
        let firstNote = work.notes[0]
        _ = work.toggleResult(firstNote.todos[0], noteID: id)
        try require(work.queryNeedsRefresh && work.answer == answer && work.querySession?.id == session.id,
                    "Todo change erased or kept current the old answer")
        try require(work.notes[0].version == 1 && work.dataGeneration > session.generation, "Todo reused note version as data generation")
        _ = work.openSource(resolved[0].sources[0]); work.closeSource()
        try require(work.queryNeedsRefresh && models.inputs.count == 1, "Source return incorrectly restored currency")
        _ = work.answerClarificationResult(questions[1], in: work.notes[0], answer: "새 확인 답변")
        try require(work.notes[0].version == 1 && work.queryNeedsRefresh && work.answer == answer, "Clarification change lost the old answer")
        try await wait { !work.isProjecting }

        // Two intentional queries complete in reverse order. Only the matching session may publish.
        work.ask(); try await wait { models.pending[1] != nil }
        let older = work.querySession!.id
        work.question = "접수 시각은?"; work.ask(); try await wait { models.pending[2] != nil }
        let newer = work.querySession!.id
        try require(newer != older, "New question reused the session token")
        let latestPoint = AnswerPoint(statement: "아홉 시", sourceID: id, quote: "접수는 아홉 시다.")
        try models.finish(2, [latestPoint]); try await wait { !work.answering }
        try models.finish(1, [AnswerPoint(statement: "늦은 답", sourceID: id, quote: "공통 문구")])
        await Task.yield()
        try require(work.answer == [latestPoint] && work.querySession?.id == newer, "Late response overwrote the latest session")

        // A commit invalidates currency before a failing reload; source return uses the same predicate.
        failRead = true
        let saved = work.editResult(work.notes[0], text: "v2 본문. 공통 문구는 달라졌다.")
        guard case .refreshRequired(let receipt, _) = saved else { throw WorkspaceIssue("Expected committed/reload-needed result") }
        try require(work.queryNeedsRefresh && work.answer == [latestPoint] && work.snapshotGeneration < work.dataGeneration,
                    "Committed edit left the old answer current")
        _ = work.openSource(resolved[0].sources[0])
        try require(work.sourceVisit?.revision?.text == text && work.sourceVisit?.revision?.currentVersion == 2, "v1 source opened v2")
        work.closeSource()
        try require(work.queryNeedsRefresh && work.answer == [latestPoint], "Source return erased stale answer or made it current")
        let calls = models.inputs.count
        work.ask()
        try require(models.inputs.count == calls && work.answer == [latestPoint], "Stale screen snapshot started a fresh request")
        failRead = false
        _ = work.refreshAfterCommit(receipt)
        try await wait { !work.isProjecting }
        try require(work.queryNeedsRefresh && work.answer == [latestPoint] && models.inputs.count == calls,
                    "Read recovery automatically re-asked or cleared the answer")
        try require(work.openSource(SourceReference(noteID: id, version: 2)).revision?.text == work.notes[0].text, "v2 source missing")
        try require(work.openSource(SourceReference(noteID: id, version: 90)).status == .missingVersion, "Missing version substituted")
        try require(work.openSource(SourceReference(noteID: id, version: 1, location: .clarification(questions[0].id), quote: "공통 문구")).status == .available,
                    "Historical clarification not resolved by ID")
        try require(work.openSource(SourceReference(noteID: id, version: 1, location: .clarification("wrong"), quote: "공통 문구")).status == .sourceMismatch,
                    "Unknown clarification silently matched the body")
        try require(work.openSource(SourceReference(noteID: id, version: 1, location: .text, quote: "공통 문구", range: CitationRange(offset: 0, length: 5))).status == .sourceMismatch,
                    "Incorrect range matched a different occurrence")
        try withoutQueryStateChanges(work, model: models) {
            try require(try work.sourceVersions(noteID: id) == [2, 1], "Source versions are not descending")
            try require(try work.sourceVersions(noteID: "missing-note") == [], "Missing note has source versions")
        }
        work.closeSource()

        // A pending model response from v2 cannot be relabelled as v3 after the edit.
        work.question = "공통 문구는?"; work.ask(); try await wait { models.pending[3] != nil }
        let captured = work.querySession!
        _ = work.editResult(work.notes[0], text: "v3 다른 내용")
        try models.finish(3, [AnswerPoint(statement: "v2", sourceID: id, quote: "v2 본문.")])
        try await wait { !work.isProjecting }
        await Task.yield()
        try require(work.querySession?.id == captured.id && work.queryNeedsRefresh && work.answer == nil,
                    "Late v2 answer became current after a v3 commit")
        try require(captured.sources.first { $0.id == id }?.version == 2, "Query did not capture actual source version")

        try await projectionRecovery(root.appendingPathComponent("projection"))
        try await sourceRangeBoundaries(root.appendingPathComponent("unicode-ranges"))
        try await missingHistory(root.appendingPathComponent("missing-history"))
        try unavailableSourceVersions(root.appendingPathComponent("unavailable-store"))
        print("저장 세대·질문 세션·투영 실행 분리, 역순 응답, 역사 출처 왕복·확인답변·조회 복구 검증 통과")
    }

    @MainActor private static func withoutQueryStateChanges(_ work: Workspace, model: HeldQueryModels,
                                                           _ action: () throws -> Void) throws {
        let calls = model.inputs.count
        var changes = 0
        let observer = work.objectWillChange.sink { changes += 1 }
        defer { observer.cancel() }
        try action()
        try require(changes == 0 && model.inputs.count == calls, "Version lookup changed published state or called the model")
    }

    @MainActor static func queuedQueryCancellation(_ root: URL) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let db = try Library(path: root.appendingPathComponent("library.sqlite3").path)
        let id = try db.add("접수는 아홉 시다. 장소는 본관이다.")
        let model = HeldQueryModels(), work = Workspace(models: model, directory: root)
        try await wait { !work.isProjecting }
        work.showQuestions()
        work.question = "이전 질문 접수 시각은?"; work.ask()
        let old = work.querySession!.id
        work.question = "최신 질문 장소는?"; work.ask()
        let latest = work.querySession!.id
        try await wait { model.pending[0] != nil }
        try require(old != latest && model.inputs.count == 1 && model.inputs[0].contains("최신 질문 장소는?"),
                    "Superseded preparation made a model request")
        try model.finish(0, [AnswerPoint(statement: "본관", sourceID: id, quote: "장소는 본관이다.")])
        try await wait { !work.answering }
        try require(work.querySession?.id == latest && work.answer?.first?.sourceID == id,
                    "Latest prepared query lost its session or source")

        work.question = "저장 직전 질문"; work.ask()
        let captured = work.querySession!
        _ = work.editResult(work.notes[0], text: "장소는 별관이다.")
        try await wait { !work.isProjecting }
        try await Task.sleep(for: .milliseconds(50))
        try require(model.inputs.count == 1 && work.answer == nil && work.queryNeedsRefresh &&
                    work.querySession?.id == captured.id && captured.sources.first?.version == 1,
                    "A prepared query crossed a committed data generation")

        work.question = "취소할 질문"; work.ask(); work.startMode(.record)
        try await Task.sleep(for: .milliseconds(50))
        try require(model.inputs.count == 1 && work.querySession == nil && !work.answering,
                    "Cancelled preparation made a model request or restored its session")
        print("질문 준비 대기: 연속 질문 최신 요청만 호출, 저장 세대 변경·화면 전환 시 게시 차단 통과")
    }

    @MainActor static func unavailableSourceVersions(_ root: URL) throws {
        try Data("synthetic file blocks directory creation".utf8).write(to: root)
        let model = HeldQueryModels(), work = Workspace(models: model, directory: root)
        try require(!work.ready && work.errorMessage != nil, "Unavailable store fixture unexpectedly opened")
        try withoutQueryStateChanges(work, model: model) {
            var failure: Error?
            do { _ = try work.sourceVersions(noteID: "missing-note") } catch { failure = error }
            try require(failure is WorkspaceIssue && failure?.localizedDescription == "저장소를 열 수 없습니다.",
                        "Unavailable version lookup did not throw the source-opening error")
        }
        print("출처 버전 조회: 저장소 미준비 throw, 공개 상태·모델 호출 불변 통과")
    }

    @MainActor static func missingHistory(_ root: URL) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let path = root.appendingPathComponent("library.sqlite3").path
        let db = try Library(path: path)
        let id = try db.add("과거 원문")
        try db.edit(id: id, text: "현재 v2 원문")
        // Simulate an imported/incomplete history: v2 exists but the referenced v1 is absent.
        var handle: OpaquePointer?
        precondition(sqlite3_open(path, &handle) == SQLITE_OK)
        defer { sqlite3_close(handle) }
        precondition(sqlite3_exec(handle, "DELETE FROM revisions WHERE version=1", nil, nil, nil) == SQLITE_OK)
        let model = HeldQueryModels(), work = Workspace(models: model, directory: root)
        let past = work.openSource(SourceReference(noteID: id, version: 1))
        try require(past.status == .missingVersion && past.revision?.text == nil && past.revision?.currentVersion == 2,
                    "A missing historical v1 was replaced by the available v2")
        let current = work.openSource(SourceReference(noteID: id, version: 2))
        try require(current.status == .available && current.revision?.text == "현재 v2 원문", "Existing current revision was lost")
        try withoutQueryStateChanges(work, model: model) {
            try require(try work.sourceVersions(noteID: id) == [2], "Version lookup invented missing history")
        }
        work.closeSource()
        try require(model.inputs.isEmpty, "Missing history triggered a model reconstruction")
        try await wait { !work.isProjecting }
        // Reuse the synthetic history connection to provoke a real read error without a new fault point.
        precondition(sqlite3_exec(handle, "DROP TABLE revisions", nil, nil, nil) == SQLITE_OK)
        try withoutQueryStateChanges(work, model: model) {
            var failure: Error?
            do { _ = try work.sourceVersions(noteID: id) } catch { failure = error }
            try require(failure?.localizedDescription.contains("no such table: revisions") == true,
                        "Version lookup swallowed the storage query error")
        }
        print("출처 버전 조회: [2,1]·없는 ID []·없는 과거 [2]·조회 오류 전파, 공개 상태·모델 호출 불변 통과")
    }

    @MainActor static func projectionRecovery(_ root: URL) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let db = try Library(path: root.appendingPathComponent("library.sqlite3").path)
        for name in ["첫 모임", "둘째 모임"] {
            let id = try db.add(name + "은 본관이다.")
            try db.apply(id: id, version: 1, extraction: Extraction(
                facts: [ExtractedFact(subject: name, relation: "장소", object: "본관", evidence: name + "은 본관이다.")], todos: []))
        }
        let faults = ProjectionFaults(), model = HeldQueryModels()
        let work = Workspace(models: model, directory: root, projectionFault: faults.check)
        try await wait { !work.isProjecting }
        let originals = work.notes
        work.startMode(.question); work.question = "첫 모임 장소는?"; work.ask()
        try await wait { model.pending[0] != nil }
        faults.set(true)
        for note in originals {
            let fact = note.facts[0]
            _ = work.changeFactResult(noteID: note.id, id: fact.id, subject: fact.subject + " 수정", relation: fact.relation,
                                      object: fact.object, evidence: fact.evidence)
        }
        try await wait { !work.isProjecting }
        try require(work.graphGeneration == nil && work.indexWarning != nil && work.wikiWarning != nil, "Partial projection failure not exposed")
        try require(work.lastSaveResult?.recovery == SaveResult.Recovery.none, "Projection failure changed the committed save result")
        // Start a new query on the committed snapshot using the same-generation fallback.
        work.question = "첫 모임은?"; work.ask()
        try await wait { model.pending[1] != nil }
        let generation = work.dataGeneration, session = work.querySession!.id, calls = model.inputs.count
        faults.set(false)
        work.project(); work.project()
        try await wait { !work.isProjecting }
        try require(work.graphGeneration == generation && work.wikiGeneration == generation && work.projectionGeneration == generation,
                    "Mixed graph/wiki/source generation published")
        try require(work.graphEdges?.count == 2 && work.graphEdges!.allSatisfy { $0.subject.hasSuffix("수정") }, "Partial graph writes not repaired")
        try require(work.indexWarning == nil && work.wikiWarning == nil && work.querySession?.id == session && model.inputs.count == calls,
                    "Projection retry changed the query session or called the model")
        try model.finish(0, [])
        await Task.yield()
        try require(work.answering && work.answer == nil && !work.queryNeedsRefresh, "Old response changed the pending current query")
        let note = work.notes[0]
        let point = AnswerPoint(statement: "본관", sourceID: note.id, quote: note.text)
        try model.finish(1, [point])
        try await wait { !work.answering }
        try require(work.answer == [point] && !work.queryNeedsRefresh, "Same-data projection recovery discarded its pending response")
        let wiki = WikiIndex(directory: root.appendingPathComponent("generation-check"))
        _ = try await wiki.synchronize(work.notes, generation: 2)
        do { _ = try await wiki.synchronize(originals, generation: 1); throw WorkspaceIssue("Newer cache returned for older wiki input") }
        catch let error as WorkspaceIssue { try require(error.message.contains("이전 세대"), "Unexpected wiki generation error") }
    }

    @MainActor static func sourceRangeBoundaries(_ root: URL) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let db = try Library(path: root.appendingPathComponent("library.sqlite3").path)
        let text = "🙂가가가 OLD 뒤쪽 e\u{301}"
        let id = try db.add(text)
        try db.apply(id: id, version: 1, extraction: Extraction(facts: [], todos: [], questions: ["확인?"]))
        let question = try db.all()[0].clarifications[0]
        try db.answerClarification(noteID: id, version: 1, id: question.id, answer: text)
        let model = HeldQueryModels()
        let work = Workspace(models: model, directory: root)
        try await wait { !work.isProjecting }
        let ranges: [(Int, Int, SourceVisit.Status)] = [(0, 2, .available), (0, 1, .sourceMismatch), (1, 1, .sourceMismatch)]
        var failures: [String] = []
        for location: SourceLocation in [.text, .clarification(question.id)] {
            for (offset, length, expected) in ranges {
                let visit = work.openSource(SourceReference(noteID: id, version: 1, location: location, quote: "🙂",
                                                           range: CitationRange(offset: offset, length: length)))
                FileHandle.standardOutput.write(Data("F3 \(location) UTF16 (\(offset),\(length)): \(visit.status), expected \(expected)\n".utf8))
                if visit.status != expected { failures.append("\(location) (\(offset),\(length))") }
                try require(visit.revision?.text?.utf8.elementsEqual(text.utf8) == true, "Source visit changed original bytes")
            }
        }
        let source = SourceContext(id: id, text: text, relations: [], tasks: [],
                                   feedback: [ConfirmedAnswer(question: question.question, answer: text)], version: 1,
                                   citationOrigins: [CitationPassage(location: .text, text: text),
                                                     CitationPassage(location: .clarification(question.id), text: text)])
        let point = AnswerPoint(statement: "반복", sourceID: id, quote: "가가")
        let resolved = EvidenceSearch.resolve([point], sources: [source])[0].sources
        try require(resolved.map { $0.range!.offset } == [2, 3, 2, 3], "Overlapping body/clarification candidates changed")
        for candidate in resolved {
            try require(work.openSource(candidate).status == .available, "Valid overlapping range rejected")
        }
        let masked = source.excluding(["OLD"], historicalMentions: [])
        let crossing = AnswerPoint(statement: "횡단", sourceID: id, quote: "가가가 \n 뒤쪽")
        let tail = AnswerPoint(statement: "뒤쪽", sourceID: id, quote: "뒤쪽")
        let allowed = try EvidenceSearch.validate(reply: ModelJSON.string(["points": [crossing, tail]]), sources: [masked])
        try require(allowed == [tail] && EvidenceSearch.resolve([crossing], sources: [masked]).isEmpty, "Masked boundary became citable")
        let tails = EvidenceSearch.resolve(allowed, sources: [masked])[0].sources
        try require(tails.map { $0.range!.offset } == [10, 10], "Masked original offsets changed")
        for candidate in tails {
            try require(work.openSource(candidate).status == .available, "Valid masked tail rejected")
        }
        let combined = work.openSource(SourceReference(noteID: id, version: 1, location: .text, quote: "e\u{301}",
                                                       range: CitationRange(offset: 13, length: 2)))
        try require(combined.status == .available, "Exact combining sequence rejected")
        let normalized = work.openSource(SourceReference(noteID: id, version: 1, location: .text, quote: "é",
                                                        range: CitationRange(offset: 13, length: 2)))
        try require(normalized.status == .sourceMismatch, "Nonliteral normalized quote accepted")
        work.closeSource()
        try require(try db.revisionText(id: id, version: 1)?.utf8.elementsEqual(text.utf8) == true &&
                    db.clarifications(noteID: id, version: 1)[0].answer?.utf8.elementsEqual(text.utf8) == true,
                    "Range validation changed body or clarification bytes")
        try require(model.inputs.isEmpty && work.dataGeneration == 0 && work.querySession == nil, "Source visits started a request or mutation")
        FileHandle.standardOutput.write(Data("F3 overlapping offsets [2,3,2,3], masked tail [10,10], combining sequence and literal bytes preserved\n".utf8))
        try require(failures.isEmpty, "F3 invalid UTF16 source ranges: " + failures.joined(separator: "; "))
    }

}
