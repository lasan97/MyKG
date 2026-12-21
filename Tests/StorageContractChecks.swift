import Foundation
import SQLite3

@MainActor
private final class OfflineStorageModels: ModelCalling {
    var extractionConfigured = false
    var calls = 0
    var response: (() async throws -> String)?
    var autoInterpret = false
    var usesReviewer = false
    var usesLayaJudge = false
    func isConfigured(_ role: ModelRole) -> Bool { role == .extraction && extractionConfigured }
    func request(_ role: ModelRole, system: String, user: String) async throws -> String {
        precondition(role == .extraction)
        calls += 1
        return try await response?() ?? #"{"nodes":[],"edges":[],"todos":[],"questions":[]}"#
    }
    func reviewWithLaya(_ points: [AnswerPoint]) async throws -> [AnswerPoint] { fatalError("Unexpected review") }
}

@main
enum StorageContractChecks {
    @MainActor static func main() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("mykg-storage-contract-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try await initialReadFailure(root.appendingPathComponent("initial-read"))
        try await initialOpenFailure(root.appendingPathComponent("initial-open"))
        try await initialRefinementRecovery(root.appendingPathComponent("initial-refinement"))
        var failRead = false
        let work = Workspace(models: OfflineStorageModels(), directory: root, libraryFault: { point in
            if point == .beforeReadAll && failRead { throw WorkspaceIssue("synthetic read failure") }
        })
        work.draft = "저장된 원문"
        let id = await work.saveDraft()!
        failRead = true
        work.edit(work.selected!, text: "커밋된 수정문")
        let db = try Library(path: root.appendingPathComponent("library.sqlite3").path)
        let saved = try db.all()
        precondition(saved.count == 1 && saved[0].id == id && saved[0].version == 2 && saved[0].text == "커밋된 수정문")
        precondition(work.errorMessage?.contains("저장됨") == true,
                     "A committed edit with a failed reload must be distinguished from an unsaved edit")
        try await wait { !work.isProjecting }
        try await draftFailures(root.appendingPathComponent("draft"))
        try await itemFailures(root.appendingPathComponent("items"))
        try await refinementDuringReload(root.appendingPathComponent("pending-refinement"))
        try await recoveryOwnership(root.appendingPathComponent("recovery-ownership"))
        try await historicalReceiptVersion(root.appendingPathComponent("historical-receipt"))
        print("커밋 후 읽기 실패의 저장 결과 구분 통과")
    }

    static func require(_ value: @autoclosure () throws -> Bool, _ message: String) throws {
        if try !value() { throw WorkspaceIssue(message) }
    }

    @MainActor static func wait(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(20))
        while !condition() {
            guard ContinuousClock.now < deadline else { throw WorkspaceIssue("Storage contract timeout") }
            try await Task.sleep(for: .milliseconds(15))
        }
    }

    @MainActor static func initialReadFailure(_ root: URL) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let db = try Library(path: root.appendingPathComponent("library.sqlite3").path)
        let attachment = NoteAttachment(id: "saved-file", name: "자료.bin")
        let id = try db.add("이미 저장한 원문", attachments: [attachment])
        _ = try db.edit(id: id, text: "수정된 원문")
        let file = root.appendingPathComponent("attachments/\(id)/saved-file/자료.bin")
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        let bytes = Data([0, 255, 13, 10])
        try bytes.write(to: file)
        var failRead = true, reads = 0, writes = 0
        let model = OfflineStorageModels()
        let work = Workspace(models: model, directory: root, libraryFault: {
            if $0 == .beforeCommit { writes += 1 }
            if $0 == .beforeReadAll {
                reads += 1
                if failRead { throw WorkspaceIssue("synthetic initial read failure") }
            }
        })
        work.errorMessage = nil
        work.showArchive()
        try require(!work.ready, "Initial read failure must not expose an empty snapshot as ready")
        work.showWiki()
        work.showGraph()
        try require(work.projectionRunID == nil && !work.isProjecting,
                    "Initial read failure must not project an empty snapshot")
        try require(try db.all().map(\.id) == [id], "Initial read failure lost stored data")
        try require(work.initialLoadState == .readFailed("synthetic initial read failure"), "Read failure lost its persistent cause")
        work.draft = "복구 중 보존할 입력"
        try require(!work.canSaveDraft, "Initial read failure must offer recovery before a new save")
        work.retryInitialLoad()
        try require(!work.ready && reads == 2 && work.initialLoadState == .readFailed("synthetic initial read failure"),
                    "Repeated read failure must remain retryable")
        failRead = false
        work.retryInitialLoad()
        try await wait { !work.isProjecting }
        try require(work.ready && work.initialLoadState == .loaded && work.errorMessage == nil, "Initial retry did not recover")
        try require(work.notes.count == 1 && work.notes[0].text == "수정된 원문" && work.notes[0].version == 2,
                    "Initial retry did not load the existing revision")
        try require(work.notes[0].attachments.map(\.id) == ["saved-file"] && (try Data(contentsOf: work.fileURL(for: attachment, noteID: id))) == bytes,
                    "Initial retry changed the stored attachment")
        try require(try db.versions(id: id) == [2, 1] && db.revisionText(id: id, version: 1) == "이미 저장한 원문",
                    "Initial retry changed historical revisions")
        try require(writes == 0 && model.calls == 0 && work.dataGeneration == 0 && work.snapshotGeneration == 0 && work.refreshReceipt == nil && work.lastSaveResult == nil,
                    "Initial retry invented a commit, mutation or save receipt")
        try require(work.draft == "복구 중 보존할 입력" && work.canSaveDraft, "Recovery discarded the draft or kept save disabled")
        work.searchArchive("수정된")
        try await wait { !work.archiveSearch.isSearching }
        try require(work.archiveSearch.matches.map(\.id) == [id] && work.projectionGeneration == 0, "Recovery did not restore search and projection")
        let run = work.projectionRunID
        work.retryInitialLoad()
        try require(reads == 3 && work.projectionRunID == run, "Repeated successful startup retry restarted work")
        let reopened = Workspace(models: model, directory: root)
        try await wait { !reopened.isProjecting }
        try require(reopened.notes.map(\.id) == [id], "Relaunch did not retain the recovered note")
    }

    @MainActor static func initialOpenFailure(_ root: URL) async throws {
        let blockedDB = root.appendingPathComponent("library.sqlite3", isDirectory: true)
        try FileManager.default.createDirectory(at: blockedDB, withIntermediateDirectories: true)
        let work = Workspace(models: OfflineStorageModels(), directory: root)
        guard case .openFailed = work.initialLoadState else { throw WorkspaceIssue("Open failure was classified as empty/read failure") }
        work.errorMessage = nil
        work.retryInitialLoad()
        try require(!work.ready && work.errorMessage != nil, "Persistent open failure lost recovery state")
        try FileManager.default.removeItem(at: blockedDB)
        work.retryInitialLoad()
        try require(work.ready && work.notes.isEmpty && work.initialLoadState == .loaded, "Empty store after open recovery was not recognized")
        try require(work.projectionRunID == nil && work.lastSaveResult == nil, "Empty startup fabricated work")
        let normal = Workspace(models: OfflineStorageModels(), directory: root)
        try require(normal.ready && normal.initialLoadState == .loaded && normal.errorMessage == nil, "Normal empty store looks like failure")
    }

    @MainActor static func initialRefinementRecovery(_ root: URL) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let db = try Library(path: root.appendingPathComponent("library.sqlite3").path)
        let id = try db.add("정제 대기 중인 원문")
        let model = OfflineStorageModels()
        model.extractionConfigured = true
        var failRead = true
        let work = Workspace(models: model, directory: root, libraryFault: {
            if $0 == .beforeReadAll && failRead { throw WorkspaceIssue("initial refinement read failure") }
        })
        work.resumePendingExtractions()
        try require(work.extracting.isEmpty && model.calls == 0, "Unloaded records started refinement")
        failRead = false
        work.retryInitialLoad()
        try await wait { work.extracting.isEmpty && !work.isProjecting }
        try require(model.calls == 1 && work.notes[0].extracted, "Initial recovery did not resume pending refinement once")
        work.retryInitialLoad()
        try require(model.calls == 1 && (try db.all()).count == 1 && (try db.versions(id: id)) == [1], "Initial recovery duplicated data or refinement")
    }

    @MainActor static func draftFailures(_ root: URL) async throws {
        let model = OfflineStorageModels()
        var beforeCommit = false, afterCommit = false
        let work = Workspace(models: model, directory: root, libraryFault: {
            if ($0 == .beforeCommit && beforeCommit) || ($0 == .beforeReadAll && afterCommit) {
                throw WorkspaceIssue("synthetic storage failure")
            }
        })
        let input = root.appendingPathComponent("original.bin")
        let bytes = Data([0, 255, 13, 10])
        try bytes.write(to: input)
        work.draft = "  입력 보존  "
        work.addDraftFiles([input])
        beforeCommit = true
        let failed = await work.saveDraftResult()
        try require(failed.receipt == nil && failed.recovery == .retrySave, "Pre-commit failure must retry input")
        let db = try Library(path: root.appendingPathComponent("library.sqlite3").path)
        try require(try db.all().isEmpty, "Rolled-back draft added a row")
        try require(work.draft == "  입력 보존  " && work.draftAttachments.map(\.id) == [input.absoluteString], "Draft input was lost")
        try require(try Data(contentsOf: input) == bytes, "Original attachment changed")
        try require(try FileManager.default.contentsOfDirectory(atPath: root.appendingPathComponent("attachments").path).isEmpty,
                    "Rolled-back draft left copied attachments")
        try require(work.dataGeneration == 0, "Rollback advanced the data generation")

        beforeCommit = false; afterCommit = true
        let committed = await work.saveDraftResult()
        guard case .refreshRequired(let receipt, _) = committed else { throw WorkspaceIssue("Committed draft classified as unsaved") }
        try require(receipt.version == 1 && receipt.generation == 1 && work.snapshotGeneration == 0, "Missing commit identity/generation")
        try require(work.draft.isEmpty && work.draftAttachments.isEmpty, "Committed input restored as an unsaved draft")
        let saved = try db.all()
        try require(saved.count == 1 && saved[0].id == receipt.noteID && saved[0].text == "입력 보존", "Committed row mismatch")
        let attachment = saved[0].attachments[0]
        try require(try Data(contentsOf: work.fileURL(for: attachment, noteID: receipt.noteID)) == bytes, "Committed attachment mismatch")
        let stillFailed = work.refreshAfterCommit(receipt)
        try require(stillFailed.receipt == receipt && stillFailed.recovery == .reload, "Read retry changed the receipt")
        afterCommit = false; model.extractionConfigured = true
        let recovered = work.refreshAfterCommit(receipt)
        try require(recovered == .committed(receipt), "Read recovery did not finish the same operation")
        try await wait { work.extracting.isEmpty && !work.isProjecting }
        try require(model.calls == 1 && work.notes[0].extracted, "Recovery did not resume pending refinement exactly once")
        try require(work.lastSaveResult == recovered, "AI result overwrote the save result")
        _ = work.refreshAfterCommit(receipt)
        try await wait { !work.isProjecting }
        try require(model.calls == 1 && (try db.all()).count == 1 && (try db.revisionText(id: receipt.noteID, version: 2)) == nil,
                    "Recovery repeated the mutation or refinement")
        try require(work.notes[0].attachments.map(\.id) == [attachment.id], "Recovery duplicated attachment references")
    }

    @MainActor static func itemFailures(_ root: URL) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let db = try Library(path: root.appendingPathComponent("library.sqlite3").path)
        let text = "장소는 본관이다. 내일 전송한다."
        let id = try db.add(text)
        try db.apply(id: id, version: 1, extraction: Extraction(
            facts: [ExtractedFact(subject: "모임", relation: "장소", object: "본관", evidence: "장소는 본관이다.")],
            todos: [ExtractedTodo(title: "전송", evidence: "내일 전송한다.")]))
        var failure: LibraryFaultPoint?
        let work = Workspace(models: OfflineStorageModels(), directory: root, libraryFault: {
            if $0 == failure { throw WorkspaceIssue("synthetic item failure") }
        })
        try await wait { !work.isProjecting }
        let note = work.notes[0], fact = note.facts[0], todo = note.todos[0]
        failure = .beforeCommit
        let failed = work.editResult(note, text: "보존할 편집 입력")
        try require(failed.recovery == .retrySave && failed.receipt == nil, "Edit rollback classified as committed")
        try require(try db.revisionText(id: id, version: 2) == nil, "Failed edit appended a revision")
        try require(try db.all()[0].text == text, "Failed edit changed the original")
        try require(work.toggleResult(todo, noteID: id).receipt == nil, "Toggle did not roll back")
        try require(try !db.all()[0].todos[0].done, "Failed toggle changed the item")
        try require(work.changeFactResult(noteID: id, id: fact.id, subject: "행사", relation: "장소", object: "본관", evidence: fact.evidence).receipt == nil,
                    "Fact correction did not roll back")
        try require(try db.all()[0].facts[0].subject == "모임", "Failed relation change persisted")

        failure = .beforeReadAll
        let toggled = work.toggleResult(todo, noteID: id)
        guard let toggleReceipt = toggled.receipt else { throw WorkspaceIssue("Toggle commit lost") }
        try require(toggled.recovery == .reload && work.dataGeneration == 1 && work.snapshotGeneration == 0, "Toggle result/generation wrong")
        try require(try db.all()[0].todos[0].done, "Toggle not committed")
        failure = nil
        _ = work.refreshAfterCommit(toggleReceipt)
        _ = work.refreshAfterCommit(toggleReceipt)
        try require(try db.all()[0].todos[0].done, "Reload toggled the item again")
        failure = .beforeReadAll
        let edited = work.editResult(note, text: "수정 후 본문")
        guard let editReceipt = edited.receipt else { throw WorkspaceIssue("Edit commit lost") }
        try require(editReceipt.version == 2 && edited.recovery == .reload, "Edit receipt version missing")
        failure = nil
        _ = work.refreshAfterCommit(editReceipt)
        try await wait { !work.isProjecting }
        try require(try db.revisionText(id: id, version: 1) == text, "Old revision changed")
        try require(try db.revisionText(id: id, version: 2) == "수정 후 본문", "New revision missing")
        try require(try db.revisionText(id: id, version: 3) == nil, "Reload added a duplicate revision")
        try require(try db.versions(id: id) == [2, 1], "Revision list mismatch")
        let historical = try db.revision(id: id, version: 1), missing = try db.revision(id: id, version: 99)
        try require(historical.text == text && historical.currentVersion == 2, "Historic revision replaced by current text")
        try require(missing.text == nil && missing.currentVersion == 2, "Missing revision silently substituted")
        try require(work.dataGeneration == 2 && work.snapshotGeneration == 2, "Read recovery advanced the mutation generation")
    }

    @MainActor static func refinementDuringReload(_ root: URL) async throws {
        let model = OfflineStorageModels()
        model.extractionConfigured = true
        var held: CheckedContinuation<Void, Never>?
        model.response = {
            if model.calls == 1 { await withCheckedContinuation { held = $0 } }
            return #"{"nodes":[],"edges":[],"todos":[],"questions":[]}"#
        }
        var failRead = false
        let work = Workspace(models: model, directory: root, libraryFault: {
            if $0 == .beforeReadAll && failRead { throw WorkspaceIssue("synthetic pending read failure") }
        })
        work.draft = "첫 원문"
        let id = await work.saveDraft()!
        try await wait { held != nil }
        failRead = true
        let edit = work.editResult(work.notes[0], text: "두 번째 원문")
        guard let receipt = edit.receipt else { throw WorkspaceIssue("Pending edit did not commit") }
        held?.resume()
        try await wait { work.extracting.isEmpty && !work.isProjecting }
        let db = try Library(path: root.appendingPathComponent("library.sqlite3").path)
        try require(work.dataGeneration == 2 && (try db.all())[0].version == 2 && !(try db.all())[0].extracted,
                    "Old refinement wrote while the screen snapshot was stale")
        failRead = false
        _ = work.refreshAfterCommit(receipt)
        try await wait { work.extracting.isEmpty && !work.isProjecting }
        try require(model.calls == 2 && work.notes[0].extracted && work.notes[0].text == "두 번째 원문", "Recovery did not refine the committed revision")
        try require(try db.versions(id: id) == [2, 1], "Refinement recovery saved the input again")
    }

    @MainActor static func recoveryOwnership(_ root: URL) async throws {
        var failures: [String] = []
        func expect(_ value: Bool, _ message: String) {
            FileHandle.standardOutput.write(Data("F1 \(message): \(value)\n".utf8))
            if !value { failures.append(message) }
        }
        // A delayed internal commit must not take ownership of a failed user edit.
        do {
            let directory = root.appendingPathComponent("internal")
            let model = OfflineStorageModels()
            model.extractionConfigured = true
            var held: CheckedContinuation<Void, Never>?, failCommit = false, failRead = false
            model.response = {
                await withCheckedContinuation { held = $0 }
                return #"{"nodes":[],"edges":[],"todos":[],"questions":[]}"#
            }
            let work = Workspace(models: model, directory: directory, libraryFault: {
                if $0 == .beforeCommit && failCommit { throw WorkspaceIssue("U1 unsaved edit") }
                if $0 == .beforeReadAll && failRead { throw WorkspaceIssue("E reload failed") }
            })
            work.draft = "N v1 original"
            let u0 = await work.saveDraftResult()
            try await wait { held != nil }
            failCommit = true
            let u1 = work.editResult(work.notes[0], text: "U1 unsaved input")
            let userError = work.errorMessage
            try require(u1.recovery == .retrySave && userError == "U1 unsaved edit", "U1 fixture did not fail before commit")
            failCommit = false; failRead = true
            held?.resume()
            try await wait { work.extracting.isEmpty && !work.isProjecting }
            guard let internalReceipt = work.refreshReceipt else { throw WorkspaceIssue("Missing E pending receipt") }
            expect(internalReceipt.generation == 2 && internalReceipt.version == 1 && internalReceipt.operationID != u0.receipt?.operationID,
                   "E has its own committed identity")
            expect(work.lastSaveResult == u1 && work.errorMessage == userError, "E failed reload preserves U1 result and error")
            let failedRetry = work.refreshAfterCommit(internalReceipt)
            expect(failedRetry.receipt == internalReceipt && failedRetry.recovery == .reload, "E failed retry returns E")
            expect(work.lastSaveResult == u1 && work.errorMessage == userError, "E failed retry preserves U1 result and error")
            failRead = false
            let recovered = work.refreshAfterCommit(internalReceipt)
            try await wait { !work.isProjecting }
            expect(recovered == .committed(internalReceipt), "E successful recovery returns E")
            expect(work.lastSaveResult == u1 && work.errorMessage == userError, "E recovery preserves U1 result and error")
            expect(work.refreshReceipt == nil && work.snapshotGeneration == 2 && work.dataGeneration == 2, "E recovery clears reflected pending")
            let db = try Library(path: directory.appendingPathComponent("library.sqlite3").path)
            let rows = try db.all()
            expect(rows.count == 1 && rows[0].text == "N v1 original" && rows[0].version == 1 && rows[0].extracted,
                   "U1 remains unsaved while E is committed")
            expect(try db.versions(id: rows[0].id) == [1] && model.calls == 1, "E recovery adds no revision or model call")
        }
        // An old retry must neither regress pending nor leave the latest user receipt stale after a full read.
        do {
            let directory = root.appendingPathComponent("pending")
            let model = OfflineStorageModels()
            var readError: String?
            let work = Workspace(models: model, directory: directory, libraryFault: {
                if $0 == .beforeReadAll, let readError { throw WorkspaceIssue(readError) }
            })
            readError = "A reload failed"; work.draft = "A older"
            let a = await work.saveDraftResult()
            readError = "B reload failed"; work.draft = "B newer"
            let b = await work.saveDraftResult()
            let bError = work.errorMessage
            guard let ar = a.receipt, let br = b.receipt else { throw WorkspaceIssue("Missing A/B receipt") }
            readError = "A retry failed"
            let retry = work.refreshAfterCommit(ar)
            expect(retry.receipt == ar && retry.recovery == .reload, "A failed retry returns A")
            expect(work.refreshReceipt == br && work.lastSaveResult == b && work.errorMessage == bError,
                   "A failed retry preserves B pending result and error")
            readError = nil
            expect(work.refreshAfterCommit(ar) == .committed(ar), "A full recovery returns A")
            expect(work.lastSaveResult == .committed(br) && work.errorMessage == nil,
                   "Full read updates B using B ownership")
            expect(work.refreshReceipt == nil && work.snapshotGeneration == 2, "Full read clears all reflected pending")
            readError = "B retry failed"
            let sameRetry = work.refreshAfterCommit(br)
            expect(work.lastSaveResult == sameRetry && work.errorMessage?.contains("B retry failed") == true,
                   "Same operation retry updates its error context")
            readError = nil
            expect(work.refreshAfterCommit(br) == .committed(br) && work.lastSaveResult == .committed(br) && work.errorMessage == nil,
                   "Same operation recovery clears its error")
            try await wait { !work.isProjecting }
            let db = try Library(path: directory.appendingPathComponent("library.sqlite3").path)
            expect(try db.all().map(\.text).sorted() == ["A older", "B newer"] && db.versions(id: ar.noteID) == [1] && db.versions(id: br.noteID) == [1],
                   "Pending recovery performs no writes")
            expect(work.dataGeneration == 2 && model.calls == 0, "Pending recovery adds no generation or model call")
        }
        // A saved old receipt is still callable after newer user success or failure.
        do {
            let directory = root.appendingPathComponent("old")
            var failRead = false, failCommit = false
            let work = Workspace(models: OfflineStorageModels(), directory: directory, libraryFault: {
                if $0 == .beforeReadAll && failRead { throw WorkspaceIssue("old receipt read failure") }
                if $0 == .beforeCommit && failCommit { throw WorkspaceIssue("latest user edit failure") }
            })
            failRead = true; work.draft = "A saved once"
            let a = await work.saveDraftResult(), ar = a.receipt!
            failRead = false; work.draft = "B saved once"
            let b = await work.saveDraftResult()
            failRead = true
            _ = work.refreshAfterCommit(ar)
            expect(work.lastSaveResult == b && work.errorMessage == nil && work.refreshReceipt == nil,
                   "Old failed retry preserves latest success and already current snapshot")
            failRead = false
            _ = work.refreshAfterCommit(ar)
            expect(work.lastSaveResult == b && work.errorMessage == nil, "Old recovery preserves latest success")
            failCommit = true
            let bNote = work.notes.first { $0.id == b.receipt?.noteID }!
            let failed = work.editResult(bNote, text: "B unsaved edit")
            let error = work.errorMessage
            failCommit = false; failRead = true
            _ = work.refreshAfterCommit(ar)
            expect(work.lastSaveResult == failed && work.errorMessage == error, "Old failed retry preserves latest user failure")
            failRead = false
            _ = work.refreshAfterCommit(ar)
            expect(work.lastSaveResult == failed && work.errorMessage == error, "Old recovery preserves latest user failure")
            try await wait { !work.isProjecting }
            let db = try Library(path: directory.appendingPathComponent("library.sqlite3").path)
            expect(try db.all().count == 2 && db.versions(id: bNote.id) == [1] && db.revisionText(id: bNote.id, version: 1) == "B saved once",
                   "Old recovery does not save failed input")
        }
        try require(failures.isEmpty, "F1 recovery ownership: " + failures.joined(separator: "; "))
    }


    private static func todoStates(_ path: String) throws -> [String: [Int]] {
        var db: OpaquePointer?, statement: OpaquePointer?
        guard sqlite3_open_v2(path, &db, SQLITE_OPEN_READONLY, nil) == SQLITE_OK else {
            throw WorkspaceIssue("Cannot inspect synthetic todo fixture")
        }
        defer { sqlite3_close(db) }
        guard sqlite3_prepare_v2(db, "SELECT id,done,active FROM items WHERE kind='todo'", -1, &statement, nil) == SQLITE_OK else {
            throw WorkspaceIssue("Cannot inspect synthetic todo states")
        }
        defer { sqlite3_finalize(statement) }
        var result: [String: [Int]] = [:]
        var step = sqlite3_step(statement)
        while step == SQLITE_ROW {
            result[String(cString: sqlite3_column_text(statement, 0))] =
                [Int(sqlite3_column_int(statement, 1)), Int(sqlite3_column_int(statement, 2))]
            step = sqlite3_step(statement)
        }
        try require(step == SQLITE_DONE, "Incomplete todo inspection")
        return result
    }

    @MainActor static func historicalReceiptVersion(_ root: URL) async throws {
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let path = root.appendingPathComponent("library.sqlite3").path, db = try Library(path: path)
        let original = "첫 작업을 한다. 둘째 작업을 한다."
        let id = try db.add(original)
        try db.apply(id: id, version: 1, extraction: Extraction(facts: [], todos: [
            ExtractedTodo(title: "첫 작업", evidence: "첫 작업을 한다."),
            ExtractedTodo(title: "둘째 작업", evidence: "둘째 작업을 한다.")]))
        let model = OfflineStorageModels()
        var failRead = false, commits = 0
        let work = Workspace(models: model, directory: root, libraryFault: {
            if $0 == .beforeCommit { commits += 1 }
            if $0 == .beforeReadAll && failRead { throw WorkspaceIssue("F2 synthetic read failure") }
        })
        try await wait { !work.isProjecting }
        let note = work.notes[0]
        try require(note.todos.count == 2, "F2 fixture needs two independent todos")
        failRead = true
        let u1 = work.toggleResult(note.todos[0], noteID: id)
        let u2 = work.toggleResult(note.todos[1], noteID: id)
        guard case .refreshRequired(let receipt, _) = u2 else { throw WorkspaceIssue("Missing U2 receipt") }
        try require(u1.receipt?.version == 1 && receipt.version == nil && receipt.generation == 2,
                    "F2 fixture did not produce an unknown commit version")
        try require(work.snapshotGeneration == 0 && work.dataGeneration == 2 && commits == 2,
                    "F2 fixture did not commit two independent operations")
        try require(try db.all()[0].version == 1 && db.versions(id: id) == [1], "U2 did not commit on v1")
        let atU2 = try todoStates(path)
        try require(atU2.count == 2 && atU2.values.allSatisfy { $0 == [1, 1] }, "U2 todo state mismatch")
        failRead = false
        let edit = work.editResult(note, text: "N v2 later edit")
        try await wait { !work.isProjecting }
        try require(edit.receipt?.version == 2 && work.dataGeneration == 3 && commits == 3, "Later edit did not create v2")
        let before = try todoStates(path)
        try require(before.count == 2 && before.values.allSatisfy { $0 == [1, 0] }, "v2 todo history mismatch")
        let recovered = work.refreshAfterCommit(receipt)
        try await wait { !work.isProjecting }
        try require(recovered.receipt?.operationID == receipt.operationID && recovered.receipt?.generation == 2,
                    "U2 recovery changed operation or generation")
        try require(work.lastSaveResult == edit && work.errorMessage == nil, "U2 recovery replaced the later edit result")
        try require(try db.all().count == 1 && db.all()[0].text == "N v2 later edit" && db.all()[0].version == 2,
                    "U2 recovery changed the current row")
        try require(try db.versions(id: id) == [2, 1] && db.revisionText(id: id, version: 1) == original &&
                    db.revisionText(id: id, version: 2) == "N v2 later edit", "U2 recovery changed revision history")
        try require(try todoStates(path) == before && commits == 3 && work.dataGeneration == 3 &&
                    work.snapshotGeneration == 3 && model.calls == 0, "U2 recovery wrote or requested a model")
        FileHandle.standardOutput.write(Data(("F2 U2 commit version=nil; recovered version=\(String(describing: recovered.receipt?.version)); " +
            "operation/generation preserved; DB v2, revisions [2,1], todos unchanged, additional writes=0\n").utf8))
        try require(recovered == .committed(receipt), "F2 recovery borrowed a future note version for U2")
    }

}
