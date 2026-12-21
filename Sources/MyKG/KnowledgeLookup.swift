import Foundation

struct KnowledgeLookup {
    struct Entry: Encodable {
        let id, subject, relation, object: String
        var subjectSense: String?
        var objectSense: String?
    }

    struct Request: Decodable {
        let ids, terms: [String]
    }

    let catalog: [Entry]
    private let catalogSources: [String: PriorFactEvidence]
    private let available: Set<PriorFactEvidence>

    init(context: ExtractionContext, available: [PriorFactEvidence]) {
        self.available = Set(available)
        var seen = Set(context.priorFacts.map { Self.triple($0.source) })
        let ordered = available.sorted {
            ($0.subject, $0.relation, $0.object, $0.noteID, $0.factID, $0.version) <
            ($1.subject, $1.relation, $1.object, $1.noteID, $1.factID, $1.version)
        }
        var entries: [Entry] = []
        var sources: [String: PriorFactEvidence] = [:]
        let encoder = JSONEncoder()
        var bytesLeft = 8_192 - 2 // JSON array delimiters.
        for source in ordered {
            let triple = Self.triple(source)
            guard !seen.contains(triple), Self.sourceBytes(source) != nil else { continue }
            seen.insert(triple)
            let id = "r\(entries.count + 1)"
            let entry = Entry(id: id, subject: source.subject, relation: source.relation, object: source.object,
                              subjectSense: source.subjectConcept?.sense, objectSense: source.objectConcept?.sense)
            guard let encoded = try? encoder.encode(entry), encoded.count + 1 <= bytesLeft else { continue }
            entries.append(entry)
            sources[id] = source
            bytesLeft -= encoded.count + 1
            if entries.count == 64 { break }
        }
        catalog = entries
        catalogSources = sources
    }

    func resolved(_ request: Request, context: ExtractionContext, searched: ExtractionContext) throws -> ExtractionContext {
        let requested = try request.ids.map { id in
            guard let source = catalogSources[id] else {
                throw WorkspaceIssue("추가 조회에서 목록에 없는 관계를 선택했습니다. 다시 정제해 주세요.")
            }
            return source
        }
        var matches: [PriorFactEvidence] = []
        if request.terms.contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) {
            for fact in searched.priorFacts {
                if let index = available.firstIndex(of: fact.source) { matches.append(available[index]) }
            }
        }
        let original = context.priorFacts.map(\.source)
        let originalTriples = Set(original.map(Self.triple))
        var sourceBudget = 32_768
        var seen = Set<[String]>()
        var selected: [PriorFactEvidence] = []
        for source in requested + matches + original {
            let key = Self.triple(source)
            guard !seen.contains(key) else { continue }
            if !originalTriples.contains(key) {
                guard let size = Self.sourceBytes(source), size <= sourceBudget else { continue }
                sourceBudget -= size
            }
            selected.append(source)
            seen.insert(key)
            if selected.count == 16 { break }
        }
        var needed = Set(selected.map(Self.triple))
        var facts = context.priorFacts.filter { needed.remove(Self.triple($0.source)) != nil }
        let reserved = Set(context.priorFacts.map(\.id) + context.existingNodes.map(\.id))
        var factIDs = Handles(prefix: "p", reserved: reserved)
        for source in selected where needed.remove(Self.triple(source)) != nil {
            facts.append(.init(id: factIDs.next(), source: source))
        }

        let endpoints = facts.flatMap { $0.source.endpoints }
        var seenNames = Set<String>()
        let preferred = (endpoints.map(\.id) + context.existingNodes.map(\.key)).filter { seenNames.insert($0).inserted }
        var neededNames = Set(preferred.prefix(36))
        var nodes = context.existingNodes.filter { neededNames.remove($0.key) != nil }
        var nodeIDs = Handles(prefix: "k", reserved: reserved)
        for concept in endpoints where neededNames.remove(concept.id) != nil {
            nodes.append(.init(id: nodeIDs.next(), name: concept.name, concept: concept))
        }
        return ExtractionContext(existingNodes: nodes, priorFacts: facts)
    }

    private static func triple(_ source: PriorFactEvidence) -> [String] {
        [source.subjectConcept?.id ?? source.subject, source.relation, source.objectConcept?.id ?? source.object]
    }

    private static func sourceBytes(_ source: PriorFactEvidence) -> Int? {
        let limit = 16_384
        let text = [source.noteID, source.factID, source.subject, source.relation, source.object, source.quote]
        guard text.reduce(0, { $0 + $1.utf8.count }) <= limit,
              let data = try? JSONEncoder().encode(source), data.count <= limit else { return nil }
        return data.count
    }

    private struct Handles {
        let prefix: String
        let reserved: Set<String>
        var number = 1

        mutating func next() -> String {
            while reserved.contains("\(prefix)\(number)") { number += 1 }
            defer { number += 1 }
            return "\(prefix)\(number)"
        }
    }
}
