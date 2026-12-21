import CLadybug
import Foundation

@main
enum GraphChecks {
    private struct CheckFailure: Error {
        let description: String
    }

    static func main() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: temp) }
        let path = temp.appendingPathComponent("graph.lbug").path

        let seed = "seed '한글' \\"
        let objectMatch = "connected by object"
        let subjectMatch = "connected by subject"
        let subject = "O'Reilly \\ 한글"
        let object = #"He said "회신"; \ café"#
        let relationship = GraphFact(subject: subject, relation: "must 'reply' \\", object: object)
        do {
            let graph = try GraphIndex(path: path)
            try graph.replace(noteID: seed, facts: [relationship, relationship])
            try graph.replace(noteID: objectMatch, facts: [
                GraphFact(subject: object, relation: "responds", object: "mail"),
            ])
            try graph.replace(noteID: subjectMatch, facts: [
                GraphFact(subject: "policy", relation: "mentions", object: subject),
            ])
            try graph.replace(noteID: "unrelated", facts: [
                GraphFact(subject: "a", relation: "is", object: "b"),
            ])
            try check(try graph.related(to: [seed]), equals: [objectMatch, subjectMatch])
            try check(try graph.related(to: [seed, seed, objectMatch, "unknown"]), equals: [subjectMatch])
            try check(try graph.related(to: []), equals: [])

            try graph.replace(noteID: seed, facts: [relationship])
            try check(try graph.related(to: [seed]), equals: [objectMatch, subjectMatch])
            var rejectedInvalidFact = false
            do {
                try graph.replace(noteID: seed, facts: [
                    GraphFact(subject: "a", relation: "would match", object: "b"),
                    GraphFact(subject: "bad\u{0}text", relation: "rejected", object: "c"),
                ])
            } catch {
                rejectedInvalidFact = true
            }
            guard rejectedInvalidFact else {
                throw CheckFailure(description: "Replacement accepted a NUL byte")
            }
            try check(try graph.related(to: [seed]), equals: [objectMatch, subjectMatch])
        }
        do {
            let graph = try GraphIndex(path: path)
            try check(try graph.related(to: [seed]), equals: [objectMatch, subjectMatch])
            try graph.replace(noteID: seed, facts: [
                GraphFact(subject: "new concept", relation: "shares", object: "b"),
            ])
            try check(try graph.related(to: [seed]), equals: ["unrelated"])
            try graph.replace(noteID: seed, facts: [])
            try check(try graph.related(to: [seed]), equals: [])
        }
        do {
            let graph = try GraphIndex(path: path)
            try check(try graph.related(to: [seed]), equals: [])
            try check(try graph.related(to: [objectMatch]), equals: [])
        }
        try checkEvidenceEdges(at: temp.appendingPathComponent("evidence.lbug").path)
        try checkProperties(at: temp.appendingPathComponent("properties.lbug").path)
        let upgraded = temp.appendingPathComponent("homonyms.lbug").path
        try createLegacyGraph(at: upgraded)
        try checkHomonyms(at: upgraded)
        try checkManyCommits(at: temp.appendingPathComponent("many-commits.lbug").path)
        print("LadybugDB disk checks passed")
    }

    private static func checkManyCommits(at path: String) throws {
        let count = 10_000
        do {
            let graph = try GraphIndex(path: path)
            for index in 0..<count {
                try graph.replace(noteID: "record-\(index)", facts: [
                    GraphFact(subject: "업무 \(index % 50)", relation: "장소", object: "회의실 \(index % 13)",
                              subjectID: "topic-\(index % 50)", objectID: "place-\(index % 13)")
                ])
            }
            let ids = Set(try graph.edges().map(\.noteID))
            guard ids == Set((0..<count).map { "record-\($0)" }) else {
                throw CheckFailure(description: "Repeated graph commits lost evidence")
            }
        }
        let reopened = try GraphIndex(path: path)
        guard try reopened.edges().count == count else {
            throw CheckFailure(description: "Checkpointed graph did not reopen completely")
        }
        try reopened.replace(noteID: "record-0", facts: [])
        guard try reopened.edges().count == count - 1 else {
            throw CheckFailure(description: "Checkpointed evidence could not be removed")
        }
        print("10,000 graph commits within the 128 MiB buffer, reopen and removal passed")
    }

    private static func checkProperties(at path: String) throws {
        let graph = try GraphIndex(path: path)
        let edge = GraphFact(subject: "민지", relation: "진행", object: "독서회")
        let capacity = GraphProperty(subjectID: "독서회", subject: "독서회", subjectSense: nil, relation: nil, objectID: nil,
                                     key: "정원", value: "12명", evidence: "정원은 12명", noteID: "모집")
        let status = GraphProperty(subjectID: "독서회", subject: "독서회", subjectSense: nil, relation: nil, objectID: nil,
                                   key: "상태", value: "활동 중", evidence: "활동 중이다.", noteID: "운영")
        let start = GraphProperty(subjectID: "민지", subject: "민지", subjectSense: nil, relation: "진행", objectID: "독서회",
                                  key: "시작", value: "3월", evidence: "3월부터 진행한다.", noteID: "운영")
        try graph.replace(noteID: "모집", facts: [], properties: [capacity])
        try graph.replace(noteID: "운영", facts: [edge], properties: [status, start])
        guard try Set(graph.properties()) == [capacity, status, start], try graph.edges().count == 1 else {
            throw CheckFailure(description: "Node and edge properties lost their owner or evidence")
        }
        try check(try graph.conceptIDs().sorted(), equals: ["독서회", "민지"])
        try check(try graph.related(to: ["모집"]), equals: ["운영"])
        try check(try graph.related(to: ["운영"]), equals: ["모집"])
        try graph.replace(noteID: "운영", facts: [])
        guard try graph.properties() == [capacity] else { throw CheckFailure(description: "Note replacement left stale properties") }
        try graph.replace(noteID: "모집", facts: [], properties: [capacity])
        guard try graph.properties() == [capacity] else { throw CheckFailure(description: "Retry duplicated a property") }
    }

    private static func checkHomonyms(at path: String) throws {
        do {
            let graph = try GraphIndex(path: path)
            try graph.replace(noteID: "별칭", facts: [
                GraphFact(subject: "탐사선", relation: "관측", object: "Mercury",
                          subjectID: "probe", objectID: "planet", objectSense: "태양계 행성"),
            ])
            try graph.replace(noteID: "천문", facts: [
                GraphFact(subject: "수성", relation: "공전", object: "태양",
                          subjectID: "planet", objectID: "sun", subjectSense: "태양계 행성"),
            ])
            try graph.replace(noteID: "독서", facts: [
                GraphFact(subject: "수성", relation: "토론", object: "소설",
                          subjectID: "club", objectID: "novel", subjectSense: "독서 모임"),
            ])
        }
        let graph = try GraphIndex(path: path)
        try check(try graph.related(to: ["천문"]), equals: ["별칭"])
        try check(try graph.related(to: ["독서"]), equals: [])
        try check(try graph.conceptIDs().sorted(), equals: ["club", "novel", "planet", "probe", "sun"])
        let edges = try graph.edges()
        guard edges.count == 3, edges.filter({ $0.subject == "수성" }).count == 2,
              edges.first(where: { $0.noteID == "천문" })?.subjectID == "planet",
              edges.first(where: { $0.noteID == "별칭" })?.objectID == "planet",
              edges.first(where: { $0.noteID == "독서" })?.subjectSense == "독서 모임" else {
            throw CheckFailure(description: "Graph endpoints lost their concept IDs or senses")
        }
    }

    private static func createLegacyGraph(at path: String) throws {
        var database = lbug_database()
        var config = lbug_default_system_config()
        config.buffer_pool_size = 128 * 1024 * 1024
        guard lbug_database_init(path, config, &database) == LbugSuccess else {
            throw CheckFailure(description: "Could not create legacy graph")
        }
        defer { lbug_database_destroy(&database) }
        var connection = lbug_connection()
        guard lbug_connection_init(&database, &connection) == LbugSuccess else {
            throw CheckFailure(description: "Could not connect to legacy graph")
        }
        defer { lbug_connection_destroy(&connection) }
        for query in [
            "CREATE NODE TABLE Concept(name STRING, PRIMARY KEY(name))",
            "CREATE REL TABLE Evidence(FROM Concept TO Concept, note_id STRING, predicate STRING)",
            "CREATE (s:Concept {name: '수성'})-[:Evidence {note_id: '독서', predicate: '옛 관계'}]->(:Concept {name: '태양'})",
        ] {
            var result = lbug_query_result()
            defer { lbug_query_result_destroy(&result) }
            guard lbug_connection_query(&connection, query, &result) == LbugSuccess else {
                throw CheckFailure(description: "Could not seed legacy graph")
            }
        }
    }

    private static func checkEvidenceEdges(at path: String) throws {
        let hub = "O'Reilly의 프로젝트"
        let task = "메일 회신"
        let assignment = GraphFact(subject: hub, relation: "포함", object: task)
        let reverse = GraphFact(subject: task, relation: "근거", object: hub)
        let loop = GraphFact(subject: hub, relation: "참조", object: hub)
        let original = GraphEdge(subject: hub, relation: "포함", object: task, noteID: "첫 기록", subjectID: hub, objectID: task)
        let corroboration = GraphEdge(subject: hub, relation: "포함", object: task, noteID: "두 번째", subjectID: hub, objectID: task)
        let reversed = GraphEdge(subject: task, relation: "근거", object: hub, noteID: "두 번째", subjectID: task, objectID: hub)
        let selfLoop = GraphEdge(subject: hub, relation: "참조", object: hub, noteID: "두 번째", subjectID: hub, objectID: hub)
        let names = [hub, task].sorted()
        do {
            let graph = try GraphIndex(path: path)
            try check(try graph.conceptNames().sorted(), equals: [])
            try graph.replace(noteID: "첫 기록", facts: [assignment, assignment])
            try graph.replace(noteID: "두 번째", facts: [assignment, reverse, loop])
            try checkEdges(try graph.edges(), equals: [original, corroboration, reversed, selfLoop])
            try check(try graph.conceptNames().sorted(), equals: names)
        }
        do {
            let graph = try GraphIndex(path: path)
            try checkEdges(try graph.edges(), equals: [original, corroboration, reversed, selfLoop])
            try graph.replace(noteID: "두 번째", facts: [reverse])
            try checkEdges(try graph.edges(), equals: [original, reversed])
            try graph.replace(noteID: "첫 기록", facts: [])
            try checkEdges(try graph.edges(), equals: [reversed])
            try graph.replace(noteID: "두 번째", facts: [])
            try checkEdges(try graph.edges(), equals: [])
            try check(try graph.conceptNames().sorted(), equals: names)
        }
        do {
            let graph = try GraphIndex(path: path)
            try check(try graph.conceptNames().sorted(), equals: names)
            try graph.replace(noteID: "새 기록", facts: [reverse, reverse])
            try check(try graph.conceptNames().sorted(), equals: names)
            try checkEdges(try graph.edges(), equals: [GraphEdge(subject: task, relation: "근거", object: hub, noteID: "새 기록", subjectID: task, objectID: hub)])
        }
    }

    private static func checkEdges(_ actual: [GraphEdge], equals expected: Set<GraphEdge>) throws {
        guard actual.count == expected.count, Set(actual) == expected else {
            throw CheckFailure(description: "Expected \(expected), got \(actual)")
        }
    }

    private static func check(_ actual: [String], equals expected: [String]) throws {
        guard actual == expected else {
            throw CheckFailure(description: "Expected \(expected), got \(actual)")
        }
    }
}
