import CLadybug
import Foundation

struct GraphFact: Sendable {
    let subject: String
    let relation: String
    let object: String
    var subjectID: String? = nil
    var objectID: String? = nil
    var subjectSense: String? = nil
    var objectSense: String? = nil
}

struct GraphProperty: Hashable, Sendable {
    let subjectID, subject: String
    let subjectSense: String?
    let relation, objectID: String?
    let key, value, evidence, noteID: String
}

struct GraphEdge: Hashable, Sendable {
    let subject: String
    let relation: String
    let object: String
    let noteID: String
    var subjectID: String? = nil
    var objectID: String? = nil
    var subjectSense: String? = nil
    var objectSense: String? = nil

    var sourceKey: String { subjectID ?? subject }
    var targetKey: String { objectID ?? object }
}

final class GraphIndex: @unchecked Sendable {
    private let lock = NSLock()
    private var database = lbug_database()
    private var connection = lbug_connection()

    init(path: String) throws {
        try Self.validateText(path)
        var config = lbug_default_system_config()
        config.buffer_pool_size = 128 * 1024 * 1024
        // Small repeated commits can fill the 128 MiB buffer before the default WAL
        // threshold triggers a checkpoint. Flush earlier without raising the memory cap.
        config.checkpoint_threshold = 1024 * 1024
        config.max_num_threads = UInt64(min(4, ProcessInfo.processInfo.activeProcessorCount))
        guard lbug_database_init(path, config, &database) == LbugSuccess else {
            throw Self.databaseError("Could not open the graph database")
        }
        guard lbug_connection_init(&database, &connection) == LbugSuccess else {
            throw Self.databaseError("Could not connect to the graph database")
        }
        // Workspace replays its SQLite facts into these tables when opening a pre-ID graph.
        try run("CREATE NODE TABLE IF NOT EXISTS KnowledgeConcept(id STRING, name STRING, sense STRING, PRIMARY KEY(id))")
        try run("CREATE REL TABLE IF NOT EXISTS FactEvidence(FROM KnowledgeConcept TO KnowledgeConcept, note_id STRING, predicate STRING)")
        for table in ["KnowledgeConcept", "FactEvidence"] {
            try run("ALTER TABLE \(table) ADD IF NOT EXISTS properties STRUCT(note_id STRING, label STRING, val STRING, quote STRING)[] DEFAULT []")
        }
    }

    deinit {
        lbug_connection_destroy(&connection)
        lbug_database_destroy(&database)
    }

    func replace(noteID: String, facts: [GraphFact], properties: [GraphProperty] = []) throws {
        lock.lock()
        defer { lock.unlock() }

        try run("BEGIN TRANSACTION")
        do {
            try withStatement("""
                MATCH (:KnowledgeConcept)-[edge:FactEvidence]->(:KnowledgeConcept)
                WHERE edge.note_id = $noteID
                DELETE edge
                """) { statement in
                try Self.bind(noteID, as: "noteID", to: &statement)
                try execute(&statement)
            }
            if !facts.isEmpty {
                try withStatement("""
                    MERGE (source:KnowledgeConcept {id: $subjectID})
                    SET source.name = $subject, source.sense = $subjectSense
                    MERGE (target:KnowledgeConcept {id: $objectID})
                    SET target.name = $object, target.sense = $objectSense
                    MERGE (source)-[:FactEvidence {note_id: $noteID, predicate: $relation}]->(target)
                    """) { statement in
                    try Self.bind(noteID, as: "noteID", to: &statement)
                    for fact in facts {
                        try Self.bind(fact.subject, as: "subject", to: &statement)
                        try Self.bind(fact.object, as: "object", to: &statement)
                        try Self.bind(fact.subjectID ?? fact.subject, as: "subjectID", to: &statement)
                        try Self.bind(fact.objectID ?? fact.object, as: "objectID", to: &statement)
                        try Self.bind(fact.subjectSense ?? "", as: "subjectSense", to: &statement)
                        try Self.bind(fact.objectSense ?? "", as: "objectSense", to: &statement)
                        try Self.bind(fact.relation, as: "relation", to: &statement)
                        try execute(&statement)
                    }
                }
            }
            try replaceProperties(noteID: noteID, properties: properties)
            try run("COMMIT")
        } catch {
            try? run("ROLLBACK")
            throw error
        }
    }

    private func replaceProperties(noteID: String, properties: [GraphProperty]) throws {
        try withStatement("""
            MATCH (n:KnowledgeConcept) WHERE list_contains(list_transform(n.properties, p -> p.note_id), $noteID)
            UNWIND n.properties AS p
            WITH n, collect(CASE WHEN p.note_id <> $noteID THEN p ELSE cast(NULL AS STRUCT(note_id STRING, label STRING, val STRING, quote STRING)) END) AS kept
            SET n.properties = kept
            """) { statement in
            try Self.bind(noteID, as: "noteID", to: &statement)
            try execute(&statement)
        }
        // Edges for this note were recreated above. Node properties can have multiple contributing notes.
        let value = "{note_id:$noteID, label:$key, val:$value, quote:$evidence}"
        for edge in [false, true] {
            let rows = properties.filter { ($0.relation != nil) == edge }
            guard !rows.isEmpty else { continue }
            let query = edge ? """
                MATCH (:KnowledgeConcept {id:$id})-[e:FactEvidence]->(:KnowledgeConcept {id:$object})
                WHERE e.note_id=$noteID AND e.predicate=$predicate
                SET e.properties=list_append(coalesce(e.properties, []), \(value))
                """ : """
                MERGE (n:KnowledgeConcept {id:$id}) SET n.name=$name, n.sense=$sense,
                    n.properties=list_append(coalesce(n.properties, []), \(value))
                """
            try withStatement(query) { statement in
                try Self.bind(noteID, as: "noteID", to: &statement)
                for row in rows {
                    if let relation = row.relation, let object = row.objectID {
                        try Self.bind(relation, as: "predicate", to: &statement)
                        try Self.bind(object, as: "object", to: &statement)
                    } else {
                        try Self.bind(row.subject, as: "name", to: &statement)
                        try Self.bind(row.subjectSense ?? "", as: "sense", to: &statement)
                    }
                    try Self.bind(row.subjectID, as: "id", to: &statement)
                    try Self.bind(row.key, as: "key", to: &statement)
                    try Self.bind(row.value, as: "value", to: &statement)
                    try Self.bind(row.evidence, as: "evidence", to: &statement)
                    try execute(&statement)
                }
            }
        }
    }

    func properties() throws -> [GraphProperty] {
        lock.lock()
        defer { lock.unlock() }
        let columns = "n.id, n.name, n.sense,"
        let values = "p.label, p.val, p.quote, p.note_id"
        var rows: [GraphProperty] = []
        for query in [
            "MATCH (n:KnowledgeConcept) UNWIND n.properties AS p RETURN \(columns) '', '', \(values)",
            "MATCH (n:KnowledgeConcept)-[e:FactEvidence]->(t:KnowledgeConcept) UNWIND e.properties AS p RETURN \(columns) e.predicate, t.id, \(values)"
        ] {
            try withStatement(query) { statement in
                try execute(&statement) { tuple in
                    rows.append(try GraphProperty(subjectID: Self.string(in: &tuple, column: 0), subject: Self.string(in: &tuple, column: 1),
                        subjectSense: Self.sense(in: &tuple, column: 2), relation: Self.sense(in: &tuple, column: 3),
                        objectID: Self.sense(in: &tuple, column: 4), key: Self.string(in: &tuple, column: 5),
                        value: Self.string(in: &tuple, column: 6), evidence: Self.string(in: &tuple, column: 7),
                        noteID: Self.string(in: &tuple, column: 8)))
                }
            }
        }
        return rows.sorted { ($0.key, $0.value, $0.noteID, $0.evidence) < ($1.key, $1.value, $1.noteID, $1.evidence) }
    }

    func conceptNames() throws -> Set<String> {
        try conceptValues("MATCH (concept:KnowledgeConcept) RETURN concept.name")
    }

    func conceptIDs() throws -> Set<String> {
        try conceptValues("MATCH (concept:KnowledgeConcept) RETURN concept.id")
    }

    private func conceptValues(_ query: String) throws -> Set<String> {
        lock.lock()
        defer { lock.unlock() }

        return try withStatement(query) { statement in
            var names = Set<String>()
            try execute(&statement) { tuple in
                names.insert(try Self.string(in: &tuple, column: 0))
            }
            return names
        }
    }

    func edges() throws -> [GraphEdge] {
        lock.lock()
        defer { lock.unlock() }

        return try withStatement("""
            MATCH (source:KnowledgeConcept)-[edge:FactEvidence]->(target:KnowledgeConcept)
            RETURN source.name, edge.predicate, target.name, edge.note_id, source.id, target.id, source.sense, target.sense
            ORDER BY source.name, source.id, edge.predicate, target.name, target.id, edge.note_id
            """) { statement in
            var edges: [GraphEdge] = []
            try execute(&statement) { tuple in
                edges.append(try GraphEdge(
                    subject: Self.string(in: &tuple, column: 0),
                    relation: Self.string(in: &tuple, column: 1),
                    object: Self.string(in: &tuple, column: 2),
                    noteID: Self.string(in: &tuple, column: 3),
                    subjectID: Self.string(in: &tuple, column: 4),
                    objectID: Self.string(in: &tuple, column: 5),
                    subjectSense: Self.sense(in: &tuple, column: 6),
                    objectSense: Self.sense(in: &tuple, column: 7)
                ))
            }
            return edges
        }
    }

    func related(to noteIDs: [String]) throws -> [String] {
        guard !noteIDs.isEmpty else { return [] }

        lock.lock()
        defer { lock.unlock() }

        return try withStatement("""
            MATCH (shared:KnowledgeConcept)
            OPTIONAL MATCH (shared)-[edge:FactEvidence]-(:KnowledgeConcept)
            WITH shared, collect(DISTINCT edge.note_id) AS origins
            WITH shared.id AS concept, list_distinct(origins + list_transform(coalesce(shared.properties, []), p -> p.note_id)) AS origins
            UNWIND origins AS seed
            WITH DISTINCT concept, origins, seed WHERE seed IN $noteIDs
            UNWIND origins AS related_note
            WITH related_note, concept WHERE NOT (related_note IN $noteIDs)
            RETURN related_note, count(DISTINCT concept) AS overlap
            ORDER BY overlap DESC, related_note ASC
            """) { statement in
            var values: [UnsafeMutablePointer<lbug_value>?] = []
            defer { values.forEach { lbug_value_destroy($0) } }
            for id in noteIDs {
                try Self.validateText(id)
                guard let value = lbug_value_create_string(id) else {
                    throw Self.databaseError("Could not encode a graph note identifier")
                }
                values.append(value)
            }
            var list: UnsafeMutablePointer<lbug_value>?
            let count = UInt64(values.count)
            guard lbug_value_create_list(count, &values, &list) == LbugSuccess, let list else {
                throw Self.databaseError("Could not encode graph note identifiers")
            }
            defer { lbug_value_destroy(list) }
            guard lbug_prepared_statement_bind_value(&statement, "noteIDs", list) == LbugSuccess else {
                throw Self.databaseError("Could not bind graph note identifiers")
            }
            var relatedIDs: [String] = []
            try execute(&statement) { tuple in
                relatedIDs.append(try Self.string(in: &tuple, column: 0))
            }
            return relatedIDs
        }
    }

    private func run(_ query: String) throws {
        var result = lbug_query_result()
        defer { lbug_query_result_destroy(&result) }
        guard lbug_connection_query(&connection, query, &result) == LbugSuccess else {
            throw Self.databaseError("Could not update the graph database")
        }
    }

    private func withStatement<T>(
        _ query: String,
        execute: (inout lbug_prepared_statement) throws -> T
    ) throws -> T {
        var statement = lbug_prepared_statement()
        defer { lbug_prepared_statement_destroy(&statement) }
        guard lbug_connection_prepare(&connection, query, &statement) == LbugSuccess,
              lbug_prepared_statement_is_success(&statement) else {
            throw Self.databaseError(
                "Could not prepare a graph query",
                details: lbug_prepared_statement_get_error_message(&statement)
            )
        }
        return try execute(&statement)
    }

    private func execute(
        _ statement: inout lbug_prepared_statement,
        readRow: ((inout lbug_flat_tuple) throws -> Void)? = nil
    ) throws {
        var result = lbug_query_result()
        defer { lbug_query_result_destroy(&result) }
        guard lbug_connection_execute(&connection, &statement, &result) == LbugSuccess else {
            throw Self.databaseError("Could not execute a graph query")
        }
        guard let readRow else { return }

        while lbug_query_result_has_next(&result) {
            // The result owns the tuple and value, and reuses them on the next iteration.
            var tuple = lbug_flat_tuple()
            guard lbug_query_result_get_next(&result, &tuple) == LbugSuccess else {
                throw Self.databaseError("Could not read a graph query row")
            }
            try readRow(&tuple)
        }
    }

    private static func sense(in tuple: inout lbug_flat_tuple, column: UInt64) throws -> String? {
        let text = try string(in: &tuple, column: column)
        return text.isEmpty ? nil : text
    }

    private static func string(in tuple: inout lbug_flat_tuple, column: UInt64) throws -> String {
        var value = lbug_value()
        var text: UnsafeMutablePointer<CChar>?
        guard lbug_flat_tuple_get_value(&tuple, column, &value) == LbugSuccess,
              lbug_value_get_string(&value, &text) == LbugSuccess, let text else {
            throw databaseError("Could not read text from the graph")
        }
        defer { lbug_destroy_string(text) }
        return String(cString: text)
    }

    private static func bind(
        _ text: String,
        as parameter: String,
        to statement: inout lbug_prepared_statement
    ) throws {
        try validateText(text)
        guard lbug_prepared_statement_bind_string(&statement, parameter, text) == LbugSuccess else {
            throw databaseError("Could not bind a graph query parameter")
        }
    }

    private static func validateText(_ text: String) throws {
        guard !text.utf8.contains(0) else {
            throw GraphIndexError(message: "Graph text contains an unsupported null character.")
        }
    }

    private static func databaseError(
        _ message: String,
        details: UnsafeMutablePointer<CChar>? = nil
    ) -> GraphIndexError {
        guard let details = details ?? lbug_get_last_error() else {
            return GraphIndexError(message: message)
        }
        defer { lbug_destroy_string(details) }
        return GraphIndexError(message: "\(message). \(String(cString: details))")
    }
}

private struct GraphIndexError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}
