import Foundation
import SQLite3

struct NoteAttachment: Identifiable, Sendable {
    let id: String
    let name: String
}

struct Note: Identifiable {
    let id: String
    let text: String
    let version: Int
    let created: Date
    let extracted: Bool
    let facts: [Fact]
    let todos: [TodoItem]
    var clarifications: [Clarification] = []
    var wikiEntries: [WikiEntry] = []
    var aliases: [GroundedAlias] = []
    var supersededClaims: [SupersededClaim] = []
    var retiredEvidence: [String] = []
    var attachments: [NoteAttachment] = []

    var displayTitle: String {
        if let firstLine = text.split(maxSplits: 1, whereSeparator: \.isNewline).first {
            return String(firstLine)
        }
        return attachments.first?.name ?? ""
    }

    var sourcePreview: String {
        let title = displayTitle
        guard !title.isEmpty else { return "제목 없는 메모" }
        let excerpt = title.prefix(60)
        return excerpt.endIndex == title.endIndex ? String(excerpt) : String(excerpt) + "…"
    }
    var evidenceTexts: [String] { [text] + clarifications.compactMap(\.answer) }
}

struct KnowledgeConcept: Codable, Hashable, Identifiable, Sendable {
    let id, name: String
    var sense: String? = nil
    var aliases: [String] = []
}

struct GroundedAlias {
    let concept: KnowledgeConcept
    let name, evidence: String
}

struct ConceptAlias: Codable {
    let conceptID, name, evidence: String
}

struct KnowledgeProperty: Codable, Equatable, Sendable {
    let key, value: String
    var edgeID: String? = nil

    func grounded(in quote: String) -> Bool {
        [key, value].allSatisfy { !clean($0).isEmpty && $0.rangeOfCharacter(from: .controlCharacters) == nil }
            && key.count <= 80 && value.count <= 200 && quotes(quote, value)
    }
}

struct WikiEntry: Codable, Equatable, Sendable {
    let title, summary, evidence: String
    var sourceID: String? = nil
    // Positions are local to a single extraction. SQLite stores the resolved item and revision instead.
    var factIndices: [Int]? = nil
    var priorEvidence: [PriorFactEvidence] = []
    var supportingNoteIDs: [String]? = nil

    var concept: KnowledgeConcept? = nil

    var property: KnowledgeProperty? = nil

    static let predicate = "위키 설명"

    func grounded(in texts: [String]) -> Bool {
        let sentence = clean(summary).trimmingCharacters(in: .punctuationCharacters)
        return !clean(title).isEmpty && title.count <= 120 && title.rangeOfCharacter(from: .controlCharacters) == nil
            && !sentence.isEmpty && summary.count <= 600 && !summary.utf8.contains(0)
            && texts.contains { quotes($0, evidence) } && (property?.grounded(in: evidence) ?? !texts.contains { $0.contains(sentence) })
    }
}

struct Clarification: Identifiable, Codable {
    let id, question: String
    let answer: String?
}

struct NoteRevision {
    let noteID: String
    let version: Int
    let text: String?
    let clarifications: [Clarification]
    let currentVersion: Int?
}

struct PriorFactEvidence: Codable, Hashable {
    let noteID: String
    let version: Int
    let factID: String
    let subject, relation, object, quote: String
    var subjectConcept: KnowledgeConcept? = nil
    var objectConcept: KnowledgeConcept? = nil
    // Descriptive metadata and aliases can change while the quoted source remains the same.
    // SQLite additionally checks the endpoint IDs of every citation before accepting it.
    static func == (lhs: Self, rhs: Self) -> Bool { lhs.bindings == rhs.bindings }
    func hash(into hasher: inout Hasher) { hasher.combine(bindings) }
    var conceptNames: [String] { factID.hasPrefix("wiki-") ? [subject] : [subject, object] }

    fileprivate var bindings: [String] { [noteID, String(version), factID, subject, relation, object, quote] }

    fileprivate func matchesSnapshot(_ other: Self) -> Bool {
        let lhs = bindings + [subjectConcept?.id ?? "", objectConcept?.id ?? ""]
        let rhs = other.bindings + [other.subjectConcept?.id ?? "", other.objectConcept?.id ?? ""]
        return zip(lhs, rhs).allSatisfy { $0.utf8.elementsEqual($1.utf8) }
    }
}

struct ClaimCorrection: Codable {
    let target: PriorFactEvidence
    var replacementFactIndex: Int? = nil
    var replacementWikiIndex: Int? = nil
    let evidence: String
}

struct SupersededClaim {
    let target: PriorFactEvidence
    let replacementNoteID: String
    let replacementVersion: Int
    let replacementID: String
    let evidence: String
}

private extension KeyedDecodingContainer {
    // Direct facts in existing exports and model responses can omit the priorEvidence field.
    func decode(_ type: [PriorFactEvidence].Type, forKey key: Key) throws -> [PriorFactEvidence] {
        try decodeIfPresent(type, forKey: key) ?? []
    }
}

struct Fact: Codable, Identifiable {
    let id, subject, relation, object, evidence: String
    let needsReview: Bool
    var evidenceVersion: Int? = nil
    var statement: String? = nil
    var priorEvidence: [PriorFactEvidence] = []
    var subjectConcept: KnowledgeConcept? = nil
    var objectConcept: KnowledgeConcept? = nil

    var relationPath: String { [subject, relation, object].joined(separator: " → ") }
}

struct TodoItem: Codable, Identifiable {
    let id, title, evidence: String
    let done: Bool
    var due: String? = nil
}

struct ExtractedFact: Codable {
    let subject, relation, object, evidence: String
    var statement: String? = nil
    var priorEvidence: [PriorFactEvidence] = []
    var subjectConcept: KnowledgeConcept? = nil
    var objectConcept: KnowledgeConcept? = nil

    func refinedStatement(for sources: [String]) -> String? {
        guard let statement else { return nil }
        let sentence = clean(statement)
        let content = sentence.trimmingCharacters(in: CharacterSet.punctuationCharacters.union(.whitespacesAndNewlines))
        guard !content.isEmpty, !sources.contains(where: { $0.contains(content) }) else { return nil }
        return sentence
    }
}
struct ExtractedTodo: Codable {
    let title, evidence: String
    var due: String? = nil

    fileprivate var quotedDue: String? { due.flatMap { quotes(evidence, $0) ? $0 : nil } }
}
struct Extraction: Codable {
    let facts: [ExtractedFact]
    let todos: [ExtractedTodo]
    var questions: [String]? = nil
    var wikiEntries: [WikiEntry]? = nil
    var aliases: [ConceptAlias]? = nil
    var concepts: [KnowledgeConcept]? = nil
    var corrections: [ClaimCorrection]? = nil
    var pendingCorrectionEvidence: [String]? = nil
    var withdrawnCorrections: [PriorFactEvidence]? = nil
}

private struct LibraryError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

private typealias Row = OpaquePointer

private func string(_ row: Row, _ column: Int32) -> String {
    guard let pointer = sqlite3_column_text(row, column) else { return "" }
    let count = Int(sqlite3_column_bytes(row, column))
    return String(decoding: UnsafeBufferPointer(start: pointer, count: count), as: UTF8.self)
}

private func clarification(_ row: Row) -> Clarification {
    Clarification(id: string(row, 0), question: string(row, 1),
                  answer: sqlite3_column_type(row, 2) == SQLITE_NULL ? nil : string(row, 2))
}

private func clean(_ value: String) -> String {
    value.trimmingCharacters(in: .whitespacesAndNewlines)
}

private func quotes(_ text: String, _ evidence: String) -> Bool {
    !clean(evidence).isEmpty && text.range(of: evidence, options: .literal) != nil
}

private func validGraphText(_ value: String) -> Bool {
    !value.isEmpty && !value.utf8.contains(0)
}

private func encodedIdentity(_ parts: [String]) throws -> String {
    String(decoding: try JSONEncoder().encode(parts), as: UTF8.self)
}

enum LibraryFaultPoint { case beforeCommit, beforeReadAll }

final class Library {
    private let db: OpaquePointer
    private var fault: ((LibraryFaultPoint) throws -> Void)?

    init(path: String, fault: ((LibraryFaultPoint) throws -> Void)? = nil) throws {
        var handle: OpaquePointer?
        guard sqlite3_open(path, &handle) == SQLITE_OK, let opened = handle else {
            let message = handle.map { String(cString: sqlite3_errmsg($0)) } ?? "SQLite 열기 실패"
            sqlite3_close(handle)
            throw LibraryError(message)
        }
        db = opened
        sqlite3_busy_timeout(db, 5000)
        try execute("PRAGMA foreign_keys = ON")
        try transaction {
            try execute("""
                CREATE TABLE IF NOT EXISTS notes (
                    id TEXT PRIMARY KEY, created REAL NOT NULL, version INTEGER NOT NULL, extracted INTEGER NOT NULL
                )
                """)
            try execute("""
                CREATE TABLE IF NOT EXISTS note_attachments (
                    id TEXT PRIMARY KEY, note TEXT NOT NULL REFERENCES notes(id), name TEXT NOT NULL
                )
                """)
            try execute("""
                CREATE TABLE IF NOT EXISTS revisions (
                    note TEXT NOT NULL REFERENCES notes(id), version INTEGER NOT NULL, text TEXT NOT NULL,
                    modified REAL NOT NULL, PRIMARY KEY(note, version)
                )
                """)
            try execute("""
                CREATE TABLE IF NOT EXISTS clarifications (
                    id TEXT PRIMARY KEY, note TEXT NOT NULL, version INTEGER NOT NULL,
                    question TEXT NOT NULL, answer TEXT, UNIQUE(note, version, question),
                    FOREIGN KEY(note, version) REFERENCES revisions(note, version)
                )
                """)
            try execute("""
                CREATE TABLE IF NOT EXISTS items (
                    id TEXT PRIMARY KEY, note TEXT NOT NULL, kind TEXT NOT NULL, identity TEXT NOT NULL,
                    subject TEXT NOT NULL, relation TEXT NOT NULL, object TEXT NOT NULL,
                    evidence TEXT NOT NULL, evidenceVersion INTEGER NOT NULL, active INTEGER NOT NULL DEFAULT 1,
                    corrected INTEGER NOT NULL DEFAULT 0, excluded INTEGER NOT NULL DEFAULT 0,
                    done INTEGER NOT NULL DEFAULT 0, review INTEGER NOT NULL DEFAULT 0,
                    UNIQUE(note, kind, identity),
                    FOREIGN KEY(note, evidenceVersion) REFERENCES revisions(note, version)
                )
                """)
            try execute("""
                CREATE TABLE IF NOT EXISTS fact_sources (
                    item TEXT NOT NULL REFERENCES items(id), noteID TEXT NOT NULL, version INTEGER NOT NULL,
                    factID TEXT NOT NULL REFERENCES items(id), subject TEXT NOT NULL, relation TEXT NOT NULL,
                    object TEXT NOT NULL, quote TEXT NOT NULL, PRIMARY KEY(item, factID),
                    FOREIGN KEY(noteID, version) REFERENCES revisions(note, version)
                )
                """)
            try execute("""
                CREATE TABLE IF NOT EXISTS knowledge_properties (
                    item TEXT PRIMARY KEY REFERENCES items(id), key TEXT NOT NULL, value TEXT NOT NULL,
                    edge TEXT REFERENCES items(id)
                )
                """)
            try execute("CREATE INDEX IF NOT EXISTS fact_sources_by_source ON fact_sources(factID)")
            let columns = try query("PRAGMA table_info(items)") { string($0, 1) }
            if !columns.contains("due") {
                try execute("ALTER TABLE items ADD COLUMN due TEXT")
            }
            if !columns.contains("statement") {
                try execute("ALTER TABLE items ADD COLUMN statement TEXT")
            }
            let schemaVersion = try query("PRAGMA user_version") { sqlite3_column_int($0, 0) }.first
            if schemaVersion == 0 {
                let legacy = try query("SELECT id,identity,evidence,COALESCE(due,'') FROM items WHERE kind='todo'") {
                    (string($0, 0), string($0, 1), string($0, 2), string($0, 3))
                }
                for (id, key, evidence, due) in legacy {
                    let fields = try JSONDecoder().decode([String].self, from: Data(key.utf8))
                    let updated = try encodedIdentity(fields + [evidence, due])
                    try execute("UPDATE items SET identity=? WHERE id=?", [updated, id])
                }
            }
            try execute("""
                CREATE TABLE IF NOT EXISTS concepts (
                    id TEXT PRIMARY KEY, name TEXT NOT NULL, sense TEXT
                )
                """)
            try execute("CREATE INDEX IF NOT EXISTS concepts_by_name ON concepts(name)")
            try execute("""
                CREATE TABLE IF NOT EXISTS concept_aliases (
                    concept TEXT NOT NULL REFERENCES concepts(id), name TEXT NOT NULL,
                    note TEXT NOT NULL, version INTEGER NOT NULL, evidence TEXT NOT NULL,
                    PRIMARY KEY(concept,name,note,version,evidence),
                    FOREIGN KEY(note,version) REFERENCES revisions(note,version)
                )
                """)
            try execute("""
                CREATE TABLE IF NOT EXISTS concept_declarations (
                    note TEXT NOT NULL REFERENCES notes(id), concept TEXT NOT NULL REFERENCES concepts(id),
                    PRIMARY KEY(note,concept)
                )
                """)
            for table in ["items", "fact_sources"] {
                let present = try query("PRAGMA table_info(\(table))") { string($0, 1) }
                for column in ["subjectID", "objectID"] where !present.contains(column) {
                    try execute("ALTER TABLE \(table) ADD COLUMN \(column) TEXT REFERENCES concepts(id)")
                }
            }
            if (schemaVersion ?? 0) < 2 {
                let oldLinks = try query("SELECT 1 FROM sqlite_master WHERE type='table' AND name='wiki_fact_grounding'") { _ in true }
                if !oldLinks.isEmpty {
                    // v1 recorded overlapping quotes, without the semantic distinction now supplied by the model.
                    // Keep those dependencies until the note is refined with explicit support.
                    // A previously corrected relation no longer carries its pre-correction fields.
                    try execute("""
                        UPDATE items AS w SET review=1 WHERE w.kind='wiki' AND EXISTS (
                            SELECT 1 FROM wiki_fact_grounding g JOIN items f ON f.id=g.fact
                            WHERE g.wiki=w.id AND g.version=w.evidenceVersion AND g.wikiQuote=w.evidence AND f.corrected)
                        """)
                    try execute("""
                        INSERT OR IGNORE INTO fact_sources(item,noteID,version,factID,subject,relation,object,quote)
                        SELECT w.id,f.note,g.version,f.id,f.subject,f.relation,f.object,f.evidence
                        FROM wiki_fact_grounding g JOIN items w ON w.id=g.wiki JOIN items f ON f.id=g.fact
                        WHERE w.evidenceVersion=g.version AND w.evidence=g.wikiQuote
                        """)
                    // v1 could reuse a wiki summary without knowing it depended on the consuming note.
                    try execute("""
                        WITH RECURSIVE path(wiki,ancestor) AS (
                            SELECT item,factID FROM fact_sources JOIN items w ON w.id=item WHERE w.kind='wiki'
                            UNION SELECT path.wiki,p.factID FROM path JOIN fact_sources p ON p.item=path.ancestor
                        )
                        UPDATE items SET review=1 WHERE id IN (SELECT wiki FROM path WHERE wiki=ancestor)
                        """)
                }
            }
            if (schemaVersion ?? 0) < 3 {
                try migrateConcepts()
            }
            try execute("""
                CREATE TABLE IF NOT EXISTS claim_corrections (
                    note TEXT NOT NULL, version INTEGER NOT NULL, targetID TEXT NOT NULL REFERENCES items(id),
                    replacementID TEXT NOT NULL REFERENCES items(id), targetSnapshot TEXT NOT NULL,
                    replacementSnapshot TEXT NOT NULL, evidence TEXT NOT NULL,
                    PRIMARY KEY(note,version,targetID), FOREIGN KEY(note,version) REFERENCES revisions(note,version)
                )
                """)
            try execute("""
                CREATE TABLE IF NOT EXISTS pending_correction_evidence (
                    note TEXT NOT NULL, version INTEGER NOT NULL, quote TEXT NOT NULL,
                    PRIMARY KEY(note,version,quote), FOREIGN KEY(note,version) REFERENCES revisions(note,version)
                )
                """)
            if (schemaVersion ?? 0) < 4 { try execute("PRAGMA user_version=4") }
        }
        self.fault = fault
    }

    deinit { sqlite3_close(db) }

    private var failure: LibraryError { LibraryError(String(cString: sqlite3_errmsg(db))) }

    private func query<T>(_ sql: String, _ values: [String] = [], map: (Row) -> T) throws -> [T] {
        var pointer: Row?
        guard sqlite3_prepare_v2(db, sql, -1, &pointer, nil) == SQLITE_OK, let row = pointer else { throw failure }
        defer { sqlite3_finalize(row) }
        for (offset, value) in values.enumerated() {
            let result = value.withCString {
                sqlite3_bind_text(row, Int32(offset + 1), $0, Int32(value.utf8.count), unsafeBitCast(-1, to: sqlite3_destructor_type.self))
            }
            guard result == SQLITE_OK else { throw failure }
        }
        var results: [T] = []
        while true {
            switch sqlite3_step(row) {
            case SQLITE_ROW: results.append(map(row))
            case SQLITE_DONE: return results
            default: throw failure
            }
        }
    }

    private func execute(_ sql: String, _ values: [String] = []) throws {
        _ = try query(sql, values) { _ in () }
    }

    private func transaction<T>(write: Bool = true, _ body: () throws -> T) throws -> T {
        try execute(write ? "BEGIN IMMEDIATE" : "BEGIN")
        do {
            let result = try body()
            if write { try fault?(.beforeCommit) }
            try execute("COMMIT")
            return result
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }

    private func resolveConcept(_ supplied: KnowledgeConcept?, name: String) throws -> String {
        if let supplied {
            guard validGraphText(name), validGraphText(supplied.id), supplied.name == name else {
                throw LibraryError("개념 ID와 표제어를 확인하세요.")
            }
            try execute("INSERT OR IGNORE INTO concepts(id,name,sense) VALUES(?,?,NULLIF(?,''))",
                        [supplied.id, name, supplied.sense ?? ""])
            let stored = try query("SELECT name,sense FROM concepts WHERE id=?", [supplied.id]) {
                (name: string($0, 0), sense: string($0, 1))
            }.first
            guard let stored, stored.name == name,
                  supplied.sense.map({ $0 == stored.sense }) ?? true else {
                throw LibraryError("저장된 개념의 표제어나 의미가 다릅니다.")
            }
            return supplied.id
        }
        let matches = try query("""
            SELECT id FROM concepts WHERE name=?
            UNION SELECT a.concept FROM concept_aliases a JOIN notes n ON n.id=a.note AND n.version=a.version WHERE a.name=?
            """, [name, name]) { string($0, 0) }
        guard matches.count <= 1 else { throw LibraryError("‘\(name)’에 해당하는 개념이 여러 개입니다. 대상을 구분해 주세요.") }
        if let id = matches.first { return id }
        let id = UUID().uuidString
        try execute("INSERT INTO concepts(id,name) VALUES(?,?)", [id, name])
        return id
    }

    private func migrateConcepts() throws {
        // Historical keys may differ from the displayed fields after a user's correction.
        let items = try query("""
            SELECT id,kind,identity,subject,object FROM items WHERE kind IN ('fact','wiki') AND subjectID IS NULL
            """) { row in
                (id: string(row, 0), kind: string(row, 1), identity: string(row, 2), subject: string(row, 3), object: string(row, 4))
            }
        for item in items {
            let isFact = item.kind == "fact"
            let original = try JSONDecoder().decode([String].self, from: Data(item.identity.utf8))
            guard original.count == 3 else { throw LibraryError("이전 정제 항목의 식별자를 확인할 수 없습니다.") }
            let subject = try resolveConcept(nil, name: item.subject)
            let object = isFact ? try resolveConcept(nil, name: item.object) : ""
            let keySubject = try resolveConcept(nil, name: original[0])
            let keyObject = isFact ? try resolveConcept(nil, name: original[2]) : original[2]
            let key = try encodedIdentity([keySubject, original[1], keyObject])
            try execute("UPDATE items SET subjectID=?,objectID=NULLIF(?,''),identity=? WHERE id=?", [subject, object, key, item.id])
        }
        let citations = try query("""
            SELECT p.item,p.factID,p.subject,p.object,f.kind FROM fact_sources p JOIN items f ON f.id=p.factID WHERE p.subjectID IS NULL
            """) { row in
                (item: string(row, 0), source: string(row, 1), subject: string(row, 2), object: string(row, 3), kind: string(row, 4))
            }
        for citation in citations {
            let subject = try resolveConcept(nil, name: citation.subject)
            let object = citation.kind == "fact" ? try resolveConcept(nil, name: citation.object) : ""
            try execute("UPDATE fact_sources SET subjectID=?,objectID=NULLIF(?,'') WHERE item=? AND factID=?",
                        [subject, object, citation.item, citation.source])
        }
    }

    private func readConcepts() throws -> [String: KnowledgeConcept] {
        let aliases = try query("""
            SELECT DISTINCT a.concept,a.name FROM concept_aliases a JOIN notes n ON n.id=a.note AND n.version=a.version
            ORDER BY a.name
            """) { (string($0, 0), string($0, 1)) }
        let byID = Dictionary(grouping: aliases, by: { $0.0 })
        let concepts = try query("SELECT id,name,sense FROM concepts") { row in
            let id = string(row, 0)
            return KnowledgeConcept(id: id, name: string(row, 1),
                                    sense: sqlite3_column_type(row, 2) == SQLITE_NULL ? nil : string(row, 2),
                                    aliases: byID[id]?.map { $0.1 } ?? [])
        }
        return Dictionary(uniqueKeysWithValues: concepts.map { ($0.id, $0) })
    }

    func concepts(for note: String) throws -> [KnowledgeConcept] {
        try transaction(write: false) {
            let concepts = try readConcepts()
            let ids = try query("""
                SELECT subjectID FROM items WHERE note=?1 UNION SELECT objectID FROM items WHERE note=?1
                UNION SELECT json_extract(identity,'$[0]') FROM items WHERE note=?1 AND kind IN ('fact','wiki')
                UNION SELECT json_extract(identity,'$[2]') FROM items WHERE note=?1 AND kind='fact'
                UNION SELECT concept FROM concept_declarations WHERE note=?1 UNION SELECT concept FROM concept_aliases WHERE note=?1
                """, [note]) { string($0, 0) }
            return ids.compactMap { concepts[$0] }
        }
    }

    private static let currentItems = """
        SELECT i.note AS noteID,n.version,i.id AS factID,i.subject,i.relation,i.object,i.evidence AS quote,i.kind,i.subjectID,i.objectID
        FROM items i JOIN notes n ON n.id=i.note AND n.version=i.evidenceVersion
        JOIN revisions r ON r.note=n.id AND r.version=n.version
        WHERE i.kind IN ('fact','wiki') AND i.active AND NOT i.excluded AND NOT i.review AND i.evidence<>''
          AND (instr(CAST(r.text AS BLOB),CAST(i.evidence AS BLOB))>0 OR EXISTS (
              SELECT 1 FROM clarifications c WHERE c.note=n.id AND c.version=n.version
              AND instr(CAST(c.answer AS BLOB),CAST(i.evidence AS BLOB))>0))
        """

    // A missing or changed citation invalidates its consumer and every downstream consumer.
    private static let groundedItems = """
        WITH RECURSIVE currentItems AS (\(currentItems)), invalid(id) AS (
            SELECT p.item FROM fact_sources p JOIN items consumer ON consumer.id=p.item
            LEFT JOIN currentItems s ON (s.noteID,s.version,s.factID,s.subject,s.relation,s.object,s.quote)
                                      =(p.noteID,p.version,p.factID,p.subject,p.relation,p.object,p.quote)
            WHERE s.factID IS NULL OR s.subjectID IS NOT p.subjectID OR s.objectID IS NOT p.objectID
               OR (consumer.note<>p.noteID AND s.kind='fact' AND EXISTS (SELECT 1 FROM fact_sources other WHERE other.item=s.factID))
            UNION
            SELECT p.item FROM fact_sources p JOIN invalid ON invalid.id=p.factID
        )
        SELECT * FROM currentItems s
        WHERE NOT EXISTS (SELECT 1 FROM invalid WHERE id=s.factID)
        """

    // Only direct facts and grounded wiki descriptions can be cited by another note.
    private static let reusableSources = """
        SELECT * FROM (\(groundedItems)) s
        WHERE s.kind='wiki' OR NOT EXISTS (SELECT 1 FROM fact_sources p WHERE p.item=s.factID)
        """

    private func claim(_ row: Row) -> PriorFactEvidence {
        let subject = string(row, 3), object = string(row, 5)
        func endpoint(_ column: Int32, _ name: String) -> KnowledgeConcept? {
            guard sqlite3_column_type(row, column) != SQLITE_NULL else { return nil }
            return KnowledgeConcept(id: string(row, column), name: name,
                                    sense: sqlite3_column_type(row, column + 2) == SQLITE_NULL ? nil : string(row, column + 2))
        }
        return PriorFactEvidence(noteID: string(row, 0), version: Int(sqlite3_column_int64(row, 1)),
                                 factID: string(row, 2), subject: subject, relation: string(row, 4),
                                 object: object, quote: string(row, 6), subjectConcept: endpoint(7, subject),
                                 objectConcept: endpoint(8, object))
    }

    private func claims(from items: String, id: String? = nil) throws -> [PriorFactEvidence] {
        try query("""
            SELECT s.noteID,s.version,s.factID,s.subject,s.relation,s.object,s.quote,s.subjectID,s.objectID,l.sense,r.sense
            FROM (\(items)) s
            LEFT JOIN concepts l ON l.id=s.subjectID LEFT JOIN concepts r ON r.id=s.objectID
            \(id == nil ? "" : "WHERE s.factID=?")
            """, id.map { [$0] } ?? [], map: claim)
    }

    private struct CorrectionState {
        var links: [String: [SupersededClaim]] = [:]
        var retired: Set<String> = []
        var quotesByNote: [String: [String]] = [:]
    }

    private func correctionState() throws -> CorrectionState {
        var state = CorrectionState()
        let records = try query("""
            SELECT c.targetSnapshot,c.replacementSnapshot,c.evidence FROM claim_corrections c
            JOIN notes n ON n.id=c.note AND n.version=c.version
            JOIN items t ON t.id=c.targetID JOIN notes origin ON origin.id=t.note
            WHERE origin.version=json_extract(c.targetSnapshot,'$.version')
              AND NOT EXISTS (SELECT 1 FROM fact_sources p WHERE p.item=c.replacementID)
            ORDER BY c.rowid
            """) { (string($0, 0), string($0, 1), string($0, 2)) }
        guard !records.isEmpty else { return state }
        let current = try Dictionary(uniqueKeysWithValues: claims(from: Self.currentItems).map { ($0.factID, $0) })
        var pending: [PriorFactEvidence] = []
        for (old, new, evidence) in records {
            let target = try JSONDecoder().decode(PriorFactEvidence.self, from: Data(old.utf8))
            let replacement = try JSONDecoder().decode(PriorFactEvidence.self, from: Data(new.utf8))
            guard current[replacement.factID]?.matchesSnapshot(replacement) == true else { continue }
            // The immutable revision still contains the old quote if a retry omits the target.
            // Hide its historical quote without retiring a later, edited item sharing the same ID.
            state.quotesByNote[target.noteID, default: []].append(target.quote)
            state.links[target.factID, default: []].append(SupersededClaim(target: target, replacementNoteID: replacement.noteID,
                replacementVersion: replacement.version, replacementID: replacement.factID, evidence: evidence))
            if current[target.factID]?.matchesSnapshot(target) == true { state.retired.insert(target.factID) }
            pending.append(target)
        }
        guard !pending.isEmpty else { return state }
        let citations = try query("""
            SELECT noteID,version,factID,subject,relation,object,quote,subjectID,objectID,NULL,NULL,item FROM fact_sources
            """) { (source: claim($0), consumer: string($0, 11)) }
        let consumers = Dictionary(grouping: citations, by: { $0.source.factID })
        // Correction links are separate from ordinary support. In A → B → C, B still corrects A.
        while let retired = pending.popLast() {
            for citation in consumers[retired.factID] ?? [] where citation.source.matchesSnapshot(retired) {
                guard let source = current[citation.consumer], state.retired.insert(source.factID).inserted else { continue }
                state.quotesByNote[source.noteID, default: []].append(source.quote)
                pending.append(source)
            }
        }
        return state
    }

    func all() throws -> [Note] {
        try fault?(.beforeReadAll)
        return try transaction(write: false) { try readNotes() }
    }

    private func readNotes() throws -> [Note] {
        let corrections = try correctionState()
        let superseded = Dictionary(grouping: corrections.links.values.flatMap { $0 }, by: { $0.target.noteID })
        var withheldQuotes = corrections.quotesByNote
        for (id, quote) in try query("""
            SELECT p.note,p.quote FROM pending_correction_evidence p JOIN notes n ON n.id=p.note AND n.version=p.version
            """, map: { (string($0, 0), string($0, 1)) }) {
            withheldQuotes[id, default: []].append(quote)
        }
        let concepts = try readConcepts()
        let currentAliases = try query("""
            SELECT a.note,a.concept,a.name,a.evidence FROM concept_aliases a
            JOIN notes n ON n.id=a.note AND n.version=a.version ORDER BY a.rowid
            """) { row -> (String, GroundedAlias)? in
                guard let concept = concepts[string(row, 1)] else { return nil }
                return (string(row, 0), GroundedAlias(concept: concept, name: string(row, 2), evidence: string(row, 3)))
            }
        let aliasesByNote = Dictionary(grouping: currentAliases.compactMap { $0 }, by: { $0.0 })
        let records = try query("""
            SELECT n.id, r.text, n.version, n.created, n.extracted
            FROM notes n JOIN revisions r ON r.note = n.id AND r.version = n.version
            ORDER BY n.created DESC, n.rowid DESC
            """) { (string($0, 0), string($0, 1), Int(sqlite3_column_int64($0, 2)),
                    Date(timeIntervalSince1970: sqlite3_column_double($0, 3)), sqlite3_column_int($0, 4) != 0) }
        let references = try query("""
            SELECT p.item,p.noteID,p.version,p.factID,p.subject,p.relation,p.object,p.quote,d.factID IS NULL OR d.subjectID IS NOT p.subjectID OR d.objectID IS NOT p.objectID,p.subjectID,p.objectID
            FROM fact_sources p LEFT JOIN (\(Self.reusableSources)) d USING (noteID, version, factID, subject, relation, object, quote)
            JOIN items target ON target.id=p.item AND target.active AND NOT target.excluded
            ORDER BY p.rowid
            """) { row in
            let source = PriorFactEvidence(noteID: string(row, 1), version: Int(sqlite3_column_int64(row, 2)),
                                           factID: string(row, 3), subject: string(row, 4), relation: string(row, 5),
                                           object: string(row, 6), quote: string(row, 7), subjectConcept: concepts[string(row, 9)],
                                           objectConcept: concepts[string(row, 10)])
            return (item: string(row, 0), source: source, stale: sqlite3_column_int(row, 8) != 0)
        }
        let byFact = Dictionary(grouping: references, by: \.item)
        let facts = try query("""
            SELECT note, id, subject, relation, object, evidence, review, evidenceVersion, statement, subjectID, objectID FROM items
            WHERE kind = 'fact' AND active AND NOT excluded
                AND instr(subject,char(0))=0 AND instr(relation,char(0))=0 AND instr(object,char(0))=0
            ORDER BY rowid
            """) { row in
            let id = string(row, 1)
            let sources = byFact[id] ?? []
            let fact = Fact(id: id, subject: string(row, 2), relation: string(row, 3),
                            object: string(row, 4), evidence: string(row, 5),
                            needsReview: sqlite3_column_int(row, 6) != 0 || sources.contains(where: \.stale) || corrections.retired.contains(id),
                            evidenceVersion: Int(sqlite3_column_int64(row, 7)),
                            statement: sqlite3_column_type(row, 8) == SQLITE_NULL ? nil : string(row, 8),
                            priorEvidence: sources.map(\.source), subjectConcept: concepts[string(row, 9)],
                            objectConcept: concepts[string(row, 10)])
            return (string(row, 0), fact)
        }
        let todos = try query("""
            SELECT note, id, subject, evidence, done, due FROM items
            WHERE kind = 'todo' AND active AND NOT excluded ORDER BY rowid
            """) { (string($0, 0), TodoItem(id: string($0, 1), title: string($0, 2), evidence: string($0, 3),
                                           done: sqlite3_column_int($0, 4) != 0,
                                           due: sqlite3_column_type($0, 5) == SQLITE_NULL ? nil : string($0, 5))) }
        let byNoteFacts = Dictionary(grouping: facts, by: { $0.0 })
        let byNoteTodos = Dictionary(grouping: todos, by: { $0.0 })
        let feedback = try query("""
            SELECT c.id, c.question, c.answer, c.note FROM clarifications c
            JOIN notes n ON n.id=c.note AND n.version=c.version ORDER BY c.rowid
            """) { (string($0, 3), clarification($0)) }
        let byNoteFeedback = Dictionary(grouping: feedback, by: { $0.0 })
        func supportingNotes(for item: String, excluding ownNote: String) -> [String]? {
            var pending = [item], visited = Set<String>(), ids = Set<String>()
            while let next = pending.popLast() {
                guard visited.insert(next).inserted else { continue }
                for citation in byFact[next] ?? [] {
                    ids.insert(citation.source.noteID)
                    pending.append(citation.source.factID)
                }
            }
            ids.remove(ownNote)
            return ids.isEmpty ? nil : ids.sorted()
        }
        let entries = try query("""
            SELECT noteID,subject,object,quote,factID,subjectID,p.key,p.value,p.edge FROM (\(Self.reusableSources))
            LEFT JOIN knowledge_properties p ON p.item=factID
            WHERE factID LIKE 'wiki-%' ORDER BY subject,object,factID
            """) { row -> (String, WikiEntry)? in
                let noteID = string(row, 0), itemID = string(row, 4)
                guard !corrections.retired.contains(itemID) else { return nil }
                return (noteID, WikiEntry(title: string(row, 1), summary: string(row, 2), evidence: string(row, 3),
                                          sourceID: itemID, priorEvidence: (byFact[itemID] ?? []).map(\.source),
                                          supportingNoteIDs: supportingNotes(for: itemID, excluding: noteID),
                                          concept: concepts[string(row, 5)],
                                          property: sqlite3_column_type(row, 6) == SQLITE_NULL ? nil :
                                              KnowledgeProperty(key: string(row, 6), value: string(row, 7),
                                                  edgeID: sqlite3_column_type(row, 8) == SQLITE_NULL ? nil : string(row, 8))))
            }
        let byNoteEntries = Dictionary(grouping: entries.compactMap { $0 }, by: { $0.0 })
        let attachments = try query("SELECT note,id,name FROM note_attachments ORDER BY rowid") {
            (string($0, 0), NoteAttachment(id: string($0, 1), name: string($0, 2)))
        }
        let attachmentsByNote = Dictionary(grouping: attachments, by: { $0.0 })
        return records.map { id, text, version, created, extracted in
            var seenQuotes = Set<Data>()
            let quotes = (withheldQuotes[id] ?? []).filter { seenQuotes.insert(Data($0.utf8)).inserted }
            return Note(id: id, text: text, version: version, created: created, extracted: extracted,
                 facts: byNoteFacts[id]?.map { $0.1 } ?? [], todos: byNoteTodos[id]?.map { $0.1 } ?? [],
                 clarifications: byNoteFeedback[id]?.map { $0.1 } ?? [], wikiEntries: byNoteEntries[id]?.map { $0.1 } ?? [],
                 aliases: aliasesByNote[id]?.map { $0.1 } ?? [],
                 supersededClaims: (superseded[id] ?? []).sorted { ($0.target.factID, $0.replacementID) < ($1.target.factID, $1.replacementID) },
                 retiredEvidence: quotes.sorted(), attachments: attachmentsByNote[id]?.map { $0.1 } ?? [])
        }
    }

    func revisionText(id: String, version: Int) throws -> String? {
        try query("SELECT text FROM revisions WHERE note=? AND version=?", [id, String(version)]) { string($0, 0) }.first
    }

    func revision(id: String, version: Int) throws -> NoteRevision {
        try transaction(write: false) {
            let current = try query("SELECT version FROM notes WHERE id=?", [id]) { Int(sqlite3_column_int64($0, 0)) }.first
            return try NoteRevision(noteID: id, version: version, text: revisionText(id: id, version: version),
                                    clarifications: clarifications(noteID: id, version: version), currentVersion: current)
        }
    }

    func versions(id: String) throws -> [Int] {
        try query("SELECT version FROM revisions WHERE note=? ORDER BY version DESC", [id]) { Int(sqlite3_column_int64($0, 0)) }
    }

    func clarifications(noteID: String, version: Int) throws -> [Clarification] {
        try query("SELECT id,question,answer FROM clarifications WHERE note=? AND version=? ORDER BY rowid",
                  [noteID, String(version)], map: clarification)
    }

    func answerClarification(noteID: String, version: Int, id: String, answer: String) throws {
        guard !clean(answer).isEmpty else { throw LibraryError("확인 질문에 답변을 입력하세요.") }
        try transaction {
            guard let prompt = try query("""
                SELECT c.id,c.question,c.answer FROM clarifications c
                JOIN notes n ON n.id=c.note AND n.version=c.version
                WHERE c.note=? AND c.version=? AND c.id=?
                """, [noteID, String(version), id], map: clarification).first else {
                throw LibraryError("현재 기록에서 질문을 찾을 수 없습니다.")
            }
            if let saved = prompt.answer {
                guard saved.utf8.elementsEqual(answer.utf8) else { throw LibraryError("이미 답변한 질문입니다.") }
                return
            }
            try execute("UPDATE clarifications SET answer=? WHERE id=?", [answer, id])
            try execute("UPDATE notes SET extracted=0 WHERE id=?", [noteID])
        }
    }

    @discardableResult
    func add(_ text: String, id: String = UUID().uuidString, attachments: [NoteAttachment] = []) throws -> String {
        guard !clean(text).isEmpty || !attachments.isEmpty else { throw LibraryError("본문을 입력하거나 파일을 첨부하세요.") }
        let now = String(Date().timeIntervalSince1970)
        return try transaction {
            try execute("INSERT INTO notes VALUES (?, ?, 1, 0)", [id, now])
            try execute("INSERT INTO revisions VALUES (?, 1, ?, ?)", [id, text, now])
            for attachment in attachments {
                try execute("INSERT INTO note_attachments(id,note,name) VALUES (?,?,?)", [attachment.id, id, attachment.name])
            }
            return id
        }
    }

    @discardableResult
    func edit(id: String, text: String) throws -> Int {
        guard !clean(text).isEmpty else { throw LibraryError("기록할 문장을 입력하세요.") }
        return try transaction {
            guard let previous = try query("""
                SELECT r.version, r.text FROM notes n JOIN revisions r ON n.id=r.note AND n.version=r.version WHERE n.id=?
                """, [id], map: { (Int(sqlite3_column_int64($0, 0)), string($0, 1)) }).first else {
                throw LibraryError("기록을 찾을 수 없습니다.")
            }
            guard !previous.1.utf8.elementsEqual(text.utf8) else { return previous.0 }
            let version = String(previous.0 + 1)
            try execute("INSERT INTO revisions VALUES (?, ?, ?, ?)", [id, version, text, String(Date().timeIntervalSince1970)])
            try execute("UPDATE notes SET version=?, extracted=0 WHERE id=?", [version, id])
            // A corrected fact retains its previous evidence revision until it is matched again.
            try execute("UPDATE items SET active=(kind='fact' AND corrected), review=(kind='fact' AND corrected) WHERE note=?", [id])
            return previous.0 + 1
        }
    }

    private func withdrawCorrections(_ withdrawals: [PriorFactEvidence], confirmed: [ClaimCorrection], note: String, version: String) throws {
        let confirmedIDs = Set(confirmed.map { $0.target.factID })
        for withdrawn in withdrawals {
            let key = [note, version, withdrawn.factID]
            guard !confirmedIDs.contains(withdrawn.factID),
                  let snapshot = try query("SELECT targetSnapshot FROM claim_corrections WHERE note=? AND version=? AND targetID=?",
                                           key, map: { string($0, 0) }).first,
                  try JSONDecoder().decode(PriorFactEvidence.self, from: Data(snapshot.utf8)).matchesSnapshot(withdrawn) else {
                throw LibraryError("이 기록에서 이전에 정정한 주장만 철회할 수 있습니다.")
            }
            try execute("DELETE FROM claim_corrections WHERE note=? AND version=? AND targetID=?", key)
        }
    }

    private struct VerifiedCorrection {
        let request: ClaimCorrection
        let target: PriorFactEvidence
        let previousReplacement: PriorFactEvidence?
    }

    private func verifyCorrections(_ requests: [ClaimCorrection], note: String, version: Int,
                                   sources: [String], state: CorrectionState) throws -> [VerifiedCorrection] {
        var seen = Set<String>()
        return try requests.map { request in
            let target = request.target
            let retry = state.links[target.factID]?.first {
                $0.replacementNoteID == note && $0.replacementVersion == version && $0.target.matchesSnapshot(target)
            }
            guard seen.insert(target.factID).inserted,
                  !state.retired.contains(target.factID) || retry != nil,
                  try query("SELECT 1 FROM notes old JOIN notes new ON old.rowid<new.rowid WHERE old.id=? AND new.id=?",
                            [target.noteID, note], map: { _ in true }).first == true,
                  sources.contains(where: { quotes($0, request.evidence) }) else {
                throw LibraryError("현재 유효한 이전 주장과 정정 원문의 인용을 확인하세요.")
            }
            if let current = try claims(from: Self.groundedItems, id: target.factID).first, current.matchesSnapshot(target) {
                return VerifiedCorrection(request: request, target: current, previousReplacement: nil)
            }
            // The old quote remains in the immutable revision even if a retry omitted or edited its claim.
            // Only the owner of the existing link can reaffirm it, with the very same replacement.
            guard let retry, let oldReplacement = try claims(from: Self.currentItems, id: retry.replacementID).first else {
                throw LibraryError("현재 유효한 이전 주장을 확인할 수 없습니다.")
            }
            return VerifiedCorrection(request: request, target: retry.target, previousReplacement: oldReplacement)
        }
    }

    private func saveCorrections(_ verified: [VerifiedCorrection], facts: [Int: PriorFactEvidence], wiki wikiEntries: [Int: PriorFactEvidence]) throws {
        for check in verified {
            let request = check.request, target = check.target
            let proposed: PriorFactEvidence?
            switch (request.replacementFactIndex, request.replacementWikiIndex) {
            case (let fact?, nil): proposed = facts[fact]
            case (nil, let wiki?): proposed = wikiEntries[wiki]
            default: proposed = nil
            }
            guard let proposed, let replacement = try claims(from: Self.currentItems, id: proposed.factID).first,
                  try query("SELECT 1 FROM fact_sources WHERE item=? LIMIT 1", [proposed.factID], map: { _ in true }).isEmpty,
                  proposed.matchesSnapshot(replacement), check.previousReplacement?.matchesSnapshot(replacement) != false,
                  let subjectID = target.subjectConcept?.id,
                  subjectID == replacement.subjectConcept?.id,
                  target.factID.hasPrefix("wiki-") || replacement.factID.hasPrefix("wiki-") || target.relation == replacement.relation,
                  target.object != replacement.object || target.objectConcept?.id != replacement.objectConcept?.id else {
                throw LibraryError("같은 대상에 대해 원문이 뒷받침하는 대체 주장을 확인하세요.")
            }
            let encoder = JSONEncoder()
            let before = String(decoding: try encoder.encode(target), as: UTF8.self)
            let after = String(decoding: try encoder.encode(replacement), as: UTF8.self)
            try execute("""
                INSERT INTO claim_corrections(note,version,targetID,replacementID,targetSnapshot,replacementSnapshot,evidence)
                VALUES(?,?,?,?,?,?,?) ON CONFLICT(note,version,targetID) DO UPDATE SET replacementID=excluded.replacementID,
                    targetSnapshot=excluded.targetSnapshot,replacementSnapshot=excluded.replacementSnapshot,evidence=excluded.evidence
                """, [replacement.noteID, String(replacement.version), target.factID, replacement.factID, before, after, request.evidence])
        }
    }

    func apply(id: String, version: Int, extraction: Extraction, expectedAnswers: [String]? = nil) throws {
        try transaction {
            let current = String(version)
            guard let source = try query("""
                SELECT r.text FROM notes n JOIN revisions r ON n.id=r.note AND n.version=r.version
                WHERE n.id=? AND n.version=?
                """, [id, current], map: { string($0, 0) }).first else { return }
            let feedback = try clarifications(noteID: id, version: version)
            let answers = feedback.compactMap(\.answer)
            if let expectedAnswers, expectedAnswers != answers { return }
            let sources = [source] + answers
            let requests = extraction.corrections ?? []
            try withdrawCorrections(extraction.withdrawnCorrections ?? [], confirmed: requests, note: id, version: current)
            let correctionStateBefore = try correctionState()
            let verified = try verifyCorrections(requests, note: id, version: version, sources: sources, state: correctionStateBefore)
            try execute("DELETE FROM pending_correction_evidence WHERE note=? AND version=?", [id, current])
            for quote in extraction.pendingCorrectionEvidence ?? [] {
                guard sources.contains(where: { quotes($0, quote) }) else { throw LibraryError("확인할 정정 근거가 원문에 없습니다.") }
                try execute("INSERT OR IGNORE INTO pending_correction_evidence VALUES(?,?,?)", [id, current, quote])
            }
            try execute("DELETE FROM concept_aliases WHERE note=? AND version=?", [id, current])
            for concept in extraction.concepts ?? [] {
                let conceptID = try resolveConcept(concept, name: concept.name)
                try execute("INSERT OR IGNORE INTO concept_declarations VALUES(?,?)", [id, conceptID])
            }
            let entries = (extraction.wikiEntries ?? []).enumerated().filter { $0.element.grounded(in: sources) }
            let references = extraction.facts.flatMap(\.priorEvidence) + entries.flatMap { $0.element.priorEvidence }
            // SQLite compares the literal source bytes, including Unicode normalization.
            for reference in references {
                let valid = try query("""
                    SELECT subjectID,objectID FROM (\(Self.reusableSources))
                    WHERE (noteID,version,factID,subject,relation,object,quote)=(?,?,?,?,?,?,?)
                    """, reference.bindings) { (string($0, 0), string($0, 1)) }.first
                guard reference.noteID != id, !correctionStateBefore.retired.contains(reference.factID), let valid,
                      reference.subjectConcept.map({ $0.id == valid.0 }) ?? true,
                      reference.objectConcept.map({ $0.id == valid.1 }) ?? true else {
                    throw LibraryError("이전 기록의 근거 관계를 확인할 수 없습니다. 최신 기록으로 다시 추출하세요.")
                }
            }
            try execute("""
                UPDATE items SET active=(corrected AND (kind='fact' OR evidenceVersion=?)),
                    review=CASE WHEN corrected AND kind='fact' AND evidenceVersion<>? THEN 1 ELSE review END
                WHERE note=?
                """, [current, current, id])
            let factsByQuote = Dictionary(grouping: extraction.facts, by: \.evidence)
            let todosByQuote = Dictionary(grouping: extraction.todos, by: \.evidence)
            let todosByOccurrence = Dictionary(grouping: extraction.todos) { [$0.evidence, $0.quotedDue ?? ""] }
            var localSources: [Int: PriorFactEvidence] = [:]
            for (index, fact) in extraction.facts.enumerated() {
                let fields = [fact.subject, fact.relation, fact.object].map(clean)
                guard fields.allSatisfy(validGraphText), sources.contains(where: { quotes($0, fact.evidence) }) else { continue }
                let subjectID = try resolveConcept(fact.subjectConcept, name: fields[0])
                let objectID = try resolveConcept(fact.objectConcept, name: fields[2])
                let factID = try upsert(note: id, version: current, kind: "fact", fields: fields, evidence: fact.evidence,
                                        uniqueQuote: factsByQuote[fact.evidence]?.count == 1, statement: fact.refinedStatement(for: sources),
                                        priorEvidence: fact.priorEvidence, subjectID: subjectID, objectID: objectID)
                localSources[index] = PriorFactEvidence(noteID: id, version: version, factID: factID, subject: fields[0],
                                                       relation: fields[1], object: fields[2], quote: fact.evidence,
                                                       subjectConcept: KnowledgeConcept(id: subjectID, name: fields[0]),
                                                       objectConcept: KnowledgeConcept(id: objectID, name: fields[2]))
            }
            for todo in extraction.todos {
                let title = clean(todo.title)
                guard !title.isEmpty, sources.contains(where: { quotes($0, todo.evidence) }) else { continue }
                let due = todo.quotedDue
                try upsert(note: id, version: current, kind: "todo", fields: [title, "", ""], evidence: todo.evidence,
                           uniqueQuote: todosByOccurrence[[todo.evidence, due ?? ""]]?.count == 1, due: due,
                           allowMissingDue: todosByQuote[todo.evidence]?.count == 1)
            }
            var localWiki: [Int: PriorFactEvidence] = [:]
            for (index, entry) in entries {
                let local = try (entry.factIndices ?? []).map { index in
                    guard let reference = localSources[index] else { throw LibraryError("위키 설명의 근거 관계가 없습니다.") }
                    return reference
                }
                let title = clean(entry.title), summary = clean(entry.summary)
                let subjectID = try resolveConcept(entry.concept, name: title)
                let edgeID = entry.property == nil ? nil : local.first?.factID
                let propertyIdentity = entry.property.map { [$0.key, $0.value, edgeID ?? ""] } ?? []
                let itemID = try upsert(note: id, version: current, kind: "wiki",
                                        fields: [title, WikiEntry.predicate, summary],
                                        evidence: entry.evidence, uniqueQuote: false, priorEvidence: local + entry.priorEvidence,
                                        subjectID: subjectID, identitySuffix: propertyIdentity)
                if let property = entry.property {
                    try execute("""
                        INSERT INTO knowledge_properties(item,key,value,edge) VALUES(?,?,?,NULLIF(?,''))
                        ON CONFLICT(item) DO UPDATE SET key=excluded.key,value=excluded.value,edge=excluded.edge
                        """, [itemID, property.key, property.value, edgeID ?? ""])
                }
                localWiki[index] = PriorFactEvidence(noteID: id, version: version, factID: itemID, subject: title,
                    relation: WikiEntry.predicate, object: summary, quote: entry.evidence, subjectConcept: KnowledgeConcept(id: subjectID, name: title))
            }
            try saveCorrections(verified, facts: localSources, wiki: localWiki)
            for alias in extraction.aliases ?? [] {
                let name = clean(alias.name)
                guard validGraphText(name), sources.contains(where: { quotes($0, alias.evidence) }),
                      quotes(alias.evidence, name),
                      let canonical = try query("SELECT name FROM concepts WHERE id=?", [alias.conceptID],
                                                map: { string($0, 0) }).first,
                      name != canonical, quotes(alias.evidence, canonical) else {
                    throw LibraryError("별칭과 개념 이름을 함께 확인할 수 있는 원문 근거가 필요합니다.")
                }
                try execute("INSERT OR IGNORE INTO concept_aliases(concept,name,note,version,evidence) VALUES(?,?,?,?,?)",
                            [alias.conceptID, name, id, current, alias.evidence])
            }
            let questions = (extraction.questions ?? []).map(clean).filter(validGraphText)
            let requested = Set(questions)
            for pending in feedback where pending.answer == nil && !requested.contains(pending.question) {
                try execute("DELETE FROM clarifications WHERE id=?", [pending.id])
            }
            var existing = Set(feedback.map(\.question))
            for question in questions where existing.insert(question).inserted {
                try execute("INSERT INTO clarifications (id,note,version,question) VALUES (?,?,?,?)",
                            [UUID().uuidString, id, current, question])
            }
            try execute("UPDATE notes SET extracted=1 WHERE id=?", [id])
        }
    }

    @discardableResult
    private func upsert(note: String, version: String, kind: String, fields: [String], evidence: String, uniqueQuote: Bool,
                        statement: String? = nil, priorEvidence: [PriorFactEvidence] = [], due: String? = nil,
                        allowMissingDue: Bool = false, subjectID: String = "", objectID: String = "", identitySuffix: [String] = []) throws -> String {
        let occurrence = kind == "todo" ? [evidence, due ?? ""] : []
        let key = kind == "todo" ? fields + occurrence : [subjectID, fields[1], kind == "wiki" ? fields[2] : objectID]
        let identity = try encodedIdentity(key + identitySuffix)
        // Model wording can change between revisions. A one-to-one quote match preserves reviewed items.
        if uniqueQuote {
            try execute("""
                UPDATE items SET identity=?,
                    subject=CASE WHEN corrected THEN subject ELSE ? END,
                    relation=CASE WHEN corrected THEN relation ELSE ? END,
                    object=CASE WHEN corrected THEN object ELSE ? END,
                    subjectID=CASE WHEN corrected THEN subjectID ELSE NULLIF(?,'') END,
                    objectID=CASE WHEN corrected THEN objectID ELSE NULLIF(?,'') END
                WHERE id=(
                    SELECT min(id) FROM items WHERE note=? AND kind=? AND evidence=?
                        AND (kind<>'fact' OR NOT EXISTS (
                            SELECT 1 FROM concepts c
                            WHERE (c.id=json_extract(items.identity,'$[0]') AND c.name=? AND c.id<>?)
                               OR (c.id=json_extract(items.identity,'$[2]') AND c.name=? AND c.id<>?)
                        ))
                        AND (kind='fact' OR COALESCE(due,'')=? OR (?='1' AND (due IS NULL OR ?='')))
                    HAVING count(*)=1
                ) AND NOT EXISTS (SELECT 1 FROM items WHERE note=? AND kind=? AND identity=?)
                """, [identity] + fields + [subjectID, objectID, note, kind, evidence,
                                             fields[0], subjectID, fields[2], objectID,
                                             due ?? "", allowMissingDue ? "1" : "0", due ?? "", note, kind, identity])
        }
        let updated = try query("""
            INSERT INTO items (id,note,kind,identity,subject,relation,object,evidence,evidenceVersion,due,statement,subjectID,objectID)
            VALUES (?,?,?,?,?,?,?,?,?,NULLIF(?,''),NULLIF(?,''),NULLIF(?,''),NULLIF(?,''))
            ON CONFLICT(note,kind,identity) DO UPDATE SET
                active=1, due=excluded.due,
                statement=CASE WHEN corrected THEN NULL ELSE excluded.statement END,
                evidence=CASE WHEN corrected AND kind='fact' AND evidence<>excluded.evidence THEN evidence ELSE excluded.evidence END,
                evidenceVersion=CASE WHEN corrected AND kind='fact' AND evidence<>excluded.evidence THEN evidenceVersion ELSE excluded.evidenceVersion END,
                review=CASE WHEN corrected AND kind='fact' AND evidence<>excluded.evidence THEN review ELSE 0 END
            RETURNING id, corrected
            """, [(kind == "wiki" ? "wiki-" : "") + UUID().uuidString, note, kind, identity] + fields + [evidence, version, due ?? "", statement ?? "", subjectID, objectID]) {
                (id: string($0, 0), corrected: sqlite3_column_int($0, 1) != 0)
            }.first
        guard let updated else { throw LibraryError("정제 결과를 저장하지 못했습니다.") }
        guard kind != "todo", !updated.corrected else { return updated.id }
        try execute("DELETE FROM fact_sources WHERE item=?", [updated.id])
        var seen = Set<PriorFactEvidence>()
        for reference in priorEvidence where seen.insert(reference).inserted {
            try execute("""
                INSERT INTO fact_sources (item,noteID,version,factID,subject,relation,object,quote,subjectID,objectID)
                SELECT ?,?,?,?,?,?,?,?,COALESCE(NULLIF(?,''),subjectID),COALESCE(NULLIF(?,''),objectID)
                FROM items WHERE id=?
                """, [updated.id] + reference.bindings + [reference.subjectConcept?.id ?? "", reference.objectConcept?.id ?? "", reference.factID])
        }
        if !priorEvidence.isEmpty {
            let cycle = try query("""
                WITH RECURSIVE ancestors(id) AS (
                    SELECT factID FROM fact_sources WHERE item=?
                    UNION SELECT p.factID FROM fact_sources p JOIN ancestors a ON a.id=p.item
                ) SELECT 1 FROM ancestors WHERE id=? LIMIT 1
                """, [updated.id, updated.id]) { _ in true }
            guard cycle.isEmpty else { throw LibraryError("정제한 주장이 자기 자신을 근거로 삼을 수 없습니다.") }
        }
        return updated.id
    }

    func toggle(noteID: String, todoID: String) throws {
        try transaction { try execute("UPDATE items SET done=1-done WHERE note=? AND id=? AND kind='todo' AND active AND NOT excluded", [noteID, todoID]) }
    }

    func excludeFact(noteID: String, id: String) throws { try exclude(noteID, id, "fact") }
    func excludeTodo(noteID: String, id: String) throws { try exclude(noteID, id, "todo") }

    func restore(noteID: String, id: String) throws {
        try transaction { try execute("UPDATE items SET excluded=0 WHERE note=? AND id=?", [noteID, id]) }
    }

    private func exclude(_ note: String, _ id: String, _ kind: String) throws {
        try transaction { try execute("UPDATE items SET excluded=1 WHERE note=? AND id=? AND kind=?", [note, id, kind]) }
    }

    func correctFact(noteID: String, id: String, subject: String, relation: String, object: String, evidence: String? = nil) throws {
        let fields = [subject, relation, object].map(clean)
        guard fields.allSatisfy(validGraphText) else { throw LibraryError("관계의 각 항목을 입력하세요.") }
        try transaction {
            guard let old = try query("""
                SELECT subject,object,subjectID,objectID FROM items WHERE note=? AND id=? AND kind='fact' AND active AND NOT excluded
                """, [noteID, id], map: { row in
                    (subject: string(row, 0), object: string(row, 1), subjectID: string(row, 2), objectID: string(row, 3))
                }).first else { return }
            let subjectID = try fields[0] == old.subject ? old.subjectID : resolveConcept(nil, name: fields[0])
            let objectID = try fields[2] == old.object ? old.objectID : resolveConcept(nil, name: fields[2])
            let savedQuote = try query("""
                SELECT i.evidence FROM items i JOIN fact_sources p ON p.item=i.id
                WHERE i.note=? AND i.id=? AND i.kind='fact' AND i.active AND NOT i.excluded
                  AND (i.subject,i.relation,i.object)=(?,?,?) LIMIT 1
                """, [noteID, id] + fields) { string($0, 0) }.first
            if let savedQuote, (evidence ?? savedQuote).utf8.elementsEqual(savedQuote.utf8) { return }
            if let evidence {
                guard let revision = try query("""
                    SELECT r.text,r.version FROM revisions r JOIN notes n ON n.id=r.note AND n.version=r.version WHERE n.id=?
                    """, [noteID], map: { (string($0, 0), Int(sqlite3_column_int64($0, 1))) }).first else {
                    throw LibraryError("기록을 찾을 수 없습니다.")
                }
                let answers = try clarifications(noteID: noteID, version: revision.1).compactMap(\.answer)
                guard ([revision.0] + answers).contains(where: { quotes($0, evidence) }) else {
                    throw LibraryError("현재 원문이나 확인 답변에 있는 근거 문장을 그대로 입력하세요.")
                }
                try execute("""
                    UPDATE items SET evidence=?, evidenceVersion=?, review=0
                    WHERE note=? AND id=? AND kind='fact' AND active AND NOT excluded
                    """, [evidence, String(revision.1), noteID, id])
            }
            try execute("""
                UPDATE items SET subject=?, relation=?, object=?, subjectID=?,objectID=?,statement=NULL, corrected=1
                WHERE note=? AND id=? AND kind='fact' AND active AND NOT excluded
                """, fields + [subjectID, objectID, noteID, id])
            if sqlite3_changes(db) > 0 { try execute("DELETE FROM fact_sources WHERE item=?", [id]) }
        }
    }

    func correctTodo(noteID: String, id: String, title: String) throws {
        guard !clean(title).isEmpty else { throw LibraryError("할 일을 입력하세요.") }
        try transaction { try execute("""
            UPDATE items SET subject=?, corrected=1 WHERE note=? AND id=? AND kind='todo' AND active AND NOT excluded
            """, [clean(title), noteID, id]) }
    }
}
