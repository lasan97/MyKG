import Foundation

private struct GraphCheckFailure: Error { let message: String }

@main enum GraphExplorationChecks {
    static func main() throws {
        func edge(_ source: String, _ target: String, _ relation: String = "연결", note: String = "memo") -> GraphEdge {
            GraphEdge(subject: source, relation: relation, object: target, noteID: note, subjectID: source, objectID: target)
        }
        func require(_ value: Bool, _ message: String) throws {
            if !value { throw GraphCheckFailure(message: message) }
        }
        let edges = [edge("a", "b"), edge("b", "c"), edge("c", "d"), edge("b", "a", "역방향"),
                     edge("c", "c", "자기 참조"), edge("a", "b", note: "second"),
                     edge("incoming", "a"), edge("c", "branch"), edge("unrelated", "other")]
        let one = GraphExploration(edges: edges, focus: "a", depth: 1, labels: [:])
        try require(Set(one.nodes) == ["a", "b", "incoming"], "1단계는 들어오는 연결도 포함하되 2단계를 제외해야 합니다")
        try require(one.records[GraphConnection(edges[0])] == ["memo", "second"], "같은 관계의 모든 출처를 합쳐야 합니다")
        try require(one.connections.contains(GraphConnection(edges[3])), "반대 방향의 관계를 합치면 안 됩니다")
        let two = GraphExploration(edges: edges, focus: "a", depth: 2, labels: [:])
        try require(Set(two.nodes) == ["a", "b", "c", "incoming"] && two.distances["c"] == 2, "깊이 경계가 틀립니다")
        try require(two.connections.contains(GraphConnection(edges[4])), "도달한 주제의 순환 관계를 보존해야 합니다")
        try require(two.nodes.count == Set(two.nodes).count, "순환/여러 경로가 주제를 중복 표시하면 안 됩니다")
        let three = GraphExploration(edges: edges, focus: "a", depth: 3, labels: [:])
        try require(Set(three.nodes) == ["a", "b", "c", "d", "branch", "incoming"], "3단계의 갈래를 모두 찾아야 합니다")
        let reverse = GraphExploration(edges: edges, focus: "d", depth: 3, labels: [:])
        try require(reverse.distances["a"] == 3 && reverse.connections.contains(GraphConnection(edges[0])), "역방향 탐색 중 원래 화살표를 보존해야 합니다")
        let shortcut = GraphExploration(edges: edges + [edge("a", "c")], focus: "a", depth: 2, labels: [:])
        try require(shortcut.distances["c"] == 1 && shortcut.distances["d"] == 2, "단계는 가장 짧은 연결 수여야 합니다")
        let isolated = GraphExploration(edges: edges, focus: "property-only", depth: 5, labels: [:])
        try require(isolated.nodes == ["property-only"] && isolated.connections.isEmpty, "속성만 있는 주제도 중심으로 남아야 합니다")
        let reordered = GraphExploration(edges: edges.reversed(), focus: "a", depth: 3, labels: [:])
        try require(reordered.nodes == three.nodes && reordered.connections == three.connections, "입력 순서에 따라 화면 순서가 바뀌면 안 됩니다")

        let large = (1...1200).map { edge("hub", String(format: "topic-%04d", $0)) }
        let wide = GraphExploration(edges: large, focus: "hub", depth: 5, labels: [:])
        let drawing = wide.drawing()
        try require(wide.nodes.count == 1201 && wide.connections.count == 1200, "지도 표시 제한으로 실제 결과가 소실되면 안 됩니다")
        try require(drawing.nodes.count == 60 && drawing.connections.count == 59, "대량 지도는 명시한 표시 범위를 지켜야 합니다")
        let dense = GraphExploration(edges: (0..<20).flatMap { a in (0..<20).map { edge("\(a)", "\($0)") } }, focus: "0", depth: 2, labels: [:])
        try require(dense.connections.count == 400 && dense.drawing().connections.count == 100, "관계가 조밀해도 목록은 모든 관계를 유지해야 합니다")
        let crowded = (0..<20).flatMap { a in (0..<20).map { edge("node-\(a)", "node-\($0)") } }
            + (0..<20).map { edge("zz-root", "node-\($0)") }
        let crowdedMap = GraphExploration(edges: crowded, focus: "zz-root", depth: 2, labels: [:]).drawing()
        try require((0..<20).allSatisfy { node in crowdedMap.connections.contains {
            $0.subjectID == "zz-root" && $0.objectID == "node-\(node)"
        } }, "지도 관계 제한 시에도 표시한 주제로 가는 경로는 남아야 합니다")

        let note = Note(id: "aliases", text: "별칭 예시", version: 1, created: Date(), extracted: true, facts: [], todos: [],
                        aliases: [GroundedAlias(concept: KnowledgeConcept(id: "planet", name: "수성"), name: "Mercury", evidence: "별칭 예시")])
        let labels = ["planet": "수성 (행성)", "club": "수성 (독서회)", "property": "회의실"]
        let catalog = GraphTopicOption.catalog(labels: labels, edges: [], notes: [note])
        try require(Set(GraphTopicOption.matching("수성", in: catalog).map(\.id)) == ["planet", "club"], "동명 주제는 ID별로 선택할 수 있어야 합니다")
        try require(GraphTopicOption.matching("mercury", in: catalog).map(\.id) == ["planet"], "대소문자를 무시하고 별칭을 찾아야 합니다")
        try require(GraphTopicOption.matching("수성 행성", in: catalog).map(\.id) == ["planet"], "이름과 뜻을 함께 검색할 수 있어야 합니다")
        try require(GraphTopicOption.matching("회의", in: catalog).map(\.id) == ["property"], "속성 주제도 검색해야 합니다")
        try require(GraphTopicOption.matching("없음", in: catalog).isEmpty && GraphTopicOption.matching("  ", in: catalog) == catalog, "빈 검색과 일치 없음이 구별돼야 합니다")
        print("Graph exploration: depth 1–5, cycles, shortest distance, direction, sources, stable order, 1,200 neighbors, dense limit and topic/alias search passed")
    }
}
