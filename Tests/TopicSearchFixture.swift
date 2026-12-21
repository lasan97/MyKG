import Foundation

enum TopicSearchFixture {
    static func seed(_ library: Library) throws {
        let invoice = KnowledgeConcept(id: "invoice", name: "거래명세서", sense: "업무 절차")
        let template = KnowledgeConcept(id: "template", name: "거래명세서", sense: "양식")
        let finance = KnowledgeConcept(id: "finance", name: "재무팀")
        let alias = "거래명세서는 명세표라고도 부른다."
        try library.add(alias, id: "alias")
        try library.apply(id: "alias", version: 1, extraction: Extraction(facts: [], todos: [],
            aliases: [ConceptAlias(conceptID: invoice.id, name: "명세표", evidence: alias)], concepts: [invoice]))
        let entries = [
            ("old", "첫 회의\n영업팀은 수정 요청을 받는다.", "영업팀이 수정을 접수한다.", invoice),
            ("new", "두 번째 회의\n재무팀은 수정 내용을 확인한다.", "재무팀이 수정 내역을 확인한다.", invoice),
            ("other", "물류 점검\n보관 양식을 점검한다.", "물류 점검에 쓰는 양식이다.", template)
        ]
        for (id, text, summary, concept) in entries {
            try library.add(text, id: id)
            let facts = id == "new" ? [ExtractedFact(subject: invoice.name, relation: "검토", object: finance.name,
                evidence: "재무팀은 수정 내용을 확인한다.", subjectConcept: invoice, objectConcept: finance)] : []
            try library.apply(id: id, version: 1, extraction: Extraction(facts: facts, todos: [], wikiEntries: [
                WikiEntry(title: concept.name, summary: summary, evidence: text, factIndices: [], concept: concept)
            ], concepts: [concept] + (id == "new" ? [finance] : [])))
        }
        try library.add("업무 메모\n오늘 명세표 수정", id: "raw")
        try library.add("", id: "file", attachments: [NoteAttachment(id: "fixture-file", name: "명세표.pdf")])
    }
}
