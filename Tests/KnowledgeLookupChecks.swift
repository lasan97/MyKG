import Foundation

@main
enum KnowledgeLookupChecks {
    static func main() throws {
        let known = source(0, "도서관", "열람 장소", "자료실")
        let initial = ExtractionContext(existingNodes: [.init(id: "k2", name: "도서관"), .init(id: "k4", name: "자료실")],
                                        priorFacts: [.init(id: "p2", source: known)])
        let synonym = source(1, "Cardiologist", "specialty", "Heart medicine")
        let repeated = source(2, synonym.subject, synonym.relation, synonym.object)
        let outside = source(3, "ZZZ taxonomy", "habitat", "Wetland")
        let others = (10..<100).map { source($0, "Museum \($0)", "location", "Gallery \($0)") }
        let available = [known, repeated, synonym, outside] + others
        let lookup = KnowledgeLookup(context: initial, available: available)

        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let menu = try encoder.encode(lookup.catalog)
        let rows = try JSONSerialization.jsonObject(with: menu) as! [[String: String]]
        precondition(rows.count == 64 && rows.allSatisfy { Set($0.keys) == ["id", "subject", "relation", "object"] })
        precondition(rows.map { $0["id"]! } == (1...rows.count).map { "r\($0)" })
        let exposed = String(decoding: menu, as: UTF8.self)
        precondition(!exposed.contains("91A4EEF2") && !exposed.contains("Local source quote"))
        precondition(!lookup.catalog.contains { $0.subject == known.subject || $0.subject == outside.subject })
        precondition(lookup.catalog.filter { $0.subject == synonym.subject }.count == 1)
        let reversed = KnowledgeLookup(context: initial, available: Array(available.reversed()))
        let reversedMenu = try encoder.encode(reversed.catalog)
        precondition(menu == reversedMenu)
        let long = (0..<100).map { source($0, String(repeating: "건축", count: 40) + String($0), "분야", String(repeating: "디자인", count: 24)) }
        let longMenu = try encoder.encode(KnowledgeLookup(context: initial, available: long).catalog)
        precondition(longMenu.count <= 8_192)

        // The model can select this English label for a Korean note about 심장 전문의 without a shared token.
        let choice = lookup.catalog.first { $0.subject == "Cardiologist" }!.id
        let forbidden = source(200, "Private", "uses", "Private tool")
        let searched = ExtractionContext(existingNodes: [.init(id: "k2", name: "Private")],
            priorFacts: [.init(id: "p2", source: outside), .init(id: "p3", source: forbidden), .init(id: "p4", source: repeated)])
        let selection = KnowledgeLookup.Request(ids: [choice, choice], terms: ["습지"])
        let expanded = try lookup.resolved(selection, context: initial, searched: searched)
        precondition(expanded.priorFacts.map(\.source) == [known, synonym, outside])
        precondition(expanded.priorFacts.first?.id == "p2" && Set(expanded.priorFacts.map(\.id)).count == 3)
        let nodeIDs = Dictionary(uniqueKeysWithValues: expanded.existingNodes.map { ($0.name, $0.id) })
        precondition(nodeIDs["도서관"] == "k2" && nodeIDs["자료실"] == "k4")
        precondition(Set(nodeIDs.keys) == ["도서관", "자료실", "Cardiologist", "Heart medicine", "ZZZ taxonomy", "Wetland"])
        precondition(Set(nodeIDs.values).count == nodeIDs.count)
        let idOnly = try lookup.resolved(.init(ids: [choice], terms: [" "]), context: initial, searched: searched)
        precondition(idOnly.priorFacts.map(\.source) == [known, synonym])
        precondition((try? lookup.resolved(.init(ids: [choice, "r999"], terms: []), context: initial, searched: searched)) == nil)
        let all = try lookup.resolved(.init(ids: lookup.catalog.map(\.id), terms: ["more"]), context: initial, searched: searched)
        precondition(all.priorFacts.count <= 16 && all.existingNodes.count <= 36)
        let endpoints = Set(all.priorFacts.flatMap { [$0.source.subject, $0.source.object] })
        precondition(Set(all.existingNodes.map(\.name)).isSuperset(of: endpoints))

        let large = (0..<9).map { n in
            PriorFactEvidence(noteID: "long-\(n)", version: 1, factID: "paragraph-\(n)", subject: "Painting \(n)",
                              relation: "depicts", object: "Grove", quote: String(repeating: "x", count: n == 0 ? 40_000 : 8_000))
        }
        let bounded = KnowledgeLookup(context: initial, available: large)
        precondition(!bounded.catalog.contains { $0.subject == "Painting 0" } && bounded.catalog.count == 8)
        let search = ExtractionContext(existingNodes: [], priorFacts: [.init(id: "p1", source: large[0])])
        let hydrated = try bounded.resolved(.init(ids: bounded.catalog.map(\.id), terms: ["artist"]), context: initial, searched: search)
        let additions = hydrated.priorFacts.map(\.source).filter { $0 != known }
        let byteCount = try additions.reduce(0) { try $0 + encoder.encode($1).count }
        precondition(!additions.isEmpty && byteCount <= 32_768)
        precondition(additions.allSatisfy { large.contains($0) && $0.quote.count == 8_000 })
        print("추가 지식 목록·검색어 확장·출처 제한·식별자 보존 통과")
    }

    private static func source(_ n: Int, _ subject: String, _ relation: String, _ object: String) -> PriorFactEvidence {
        let noteID = String(format: "91A4EEF2-5761-48D5-AB86-%012d", n)
        return PriorFactEvidence(noteID: noteID, version: 2, factID: "fact-\(n)",
                                 subject: subject, relation: relation, object: object, quote: "Local source quote \(n)")
    }
}
