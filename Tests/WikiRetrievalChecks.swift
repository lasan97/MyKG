import Foundation

@main
enum WikiRetrievalChecks {
    static func main() throws {
        conceptRetrieval()
        memoSearch()
        let valid = WikiSource(noteID: "field", factID: "f1", version: 2, supportingNoteIDs: ["manual"])
        let own = WikiSource(noteID: "current", factID: "f2", version: 3, supportingNoteIDs: [])
        let dependent = WikiSource(noteID: "later", factID: "f3", version: 1, supportingNoteIDs: ["current"])
        let plant = WikiPage(name: "해바라기", claims: [
            claim("해바라기", "과정", "광합성", "햇빛을 써서 양분을 만든다.", [own, valid, dependent]),
            claim("해바라기", "보관", "금고", "다른 기록에서 추측했다.", [dependent])
        ])
        let chemistry = WikiPage(name: "광합성", claims: [claim("광합성", "물질", "엽록소", "빛 에너지가 필요하다.", [valid])])
        let nextHop = WikiPage(name: "엽록소", claims: [claim("엽록소", "색", "녹색", "색소", [valid])])
        let unrelated = WikiPage(name: "금고", claims: [claim("금고", "재질", "강철", "보관함", [valid])])
        let standalone = WikiPage(name: "탐조 지침", claims: [], passages: [
            WikiPassage(text: "마도요는 갯벌에서 관찰한다.", noteIDs: ["current", "shore"], versions: [3, 6]),
            WikiPassage(text: "숨은 좌표", noteIDs: ["current"], versions: [3])
        ])
        let pages = [unrelated, nextHop, standalone, plant, chemistry]
        let selected = WikiRetrieval.select(query: "해바라기를 설명해 줘", preferredNames: [], pages: pages, excludingNoteIDs: ["current"])
        precondition(selected.map(\.name) == ["해바라기", "광합성"])
        precondition(selected[0].claims.count == 1 && selected[0].claims[0].sources == [valid])
        precondition(Set(selected[0].sourceNoteIDs) == ["field", "manual"])
        let compiled = WikiRetrieval.select(query: "햇빛", preferredNames: [], pages: pages)
        precondition(compiled.first?.name == "해바라기")
        let article = WikiRetrieval.select(query: "마도요", preferredNames: [], pages: pages, excludingNoteIDs: ["current"])
        precondition(article.map(\.name) == ["탐조 지침"] && article[0].claims.isEmpty)
        precondition(article[0].passages.count == 1 && article[0].passages[0].versions == [6] && article[0].sourceNoteIDs == ["shore"])
        let preferred = WikiRetrieval.select(query: "", preferredNames: ["탐조 지침"], pages: pages, excludingNoteIDs: ["current"])
        precondition(preferred.map(\.name) == ["탐조 지침"] && preferred[0].passages.count == 1)
        precondition(WikiRetrieval.select(query: "숨은 좌표", preferredNames: [], pages: pages, excludingNoteIDs: ["current"]).isEmpty)
        precondition(WikiRetrieval.select(query: "미술관", preferredNames: [], pages: pages).isEmpty)
        let codes = ["INV-A", "INV-A429", "INV-B429"].map { name in
            WikiPage(name: name, claims: [], passages: [.init(text: "기호 설명", noteIDs: ["inventory"], versions: [1])])
        }
        let family = WikiRetrieval.select(query: "INV-A421", preferredNames: [], pages: codes)
        precondition(family.first?.name == "INV-A" && !family.contains { $0.name == "INV-B429" })

        let many = (0..<45).map { index in
            WikiPage(name: "전시관 \(index)", claims: [], passages: (0..<8).map { n in
                WikiPassage(text: "직물 \(n) " + String(repeating: "미술 ", count: 200), noteIDs: ["n\(index)"], versions: [1])
            })
        }
        let bounded = WikiRetrieval.select(query: "직물", preferredNames: [], pages: many)
        let count = bounded.reduce(0) { $0 + $1.claims.count + $1.passages.count }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        let data = try encoder.encode(bounded)
        precondition(count > 0 && count <= 16 && data.count <= 16_384)
        let reordered = WikiRetrieval.select(query: "직물", preferredNames: [], pages: Array(many.reversed()))
        let reorderedData = try encoder.encode(reordered)
        precondition(reorderedData == data)
        print("위키 본문 검색·인접 페이지·자기 참조 제외·인용과 크기 제한 통과")
    }

    private static func memoSearch() {
        func note(_ id: String, _ body: String, files: [String] = []) -> Note {
            Note(id: id, text: body, version: 1, created: Date(), extracted: false, facts: [], todos: [],
                 attachments: files.map { NoteAttachment(id: $0, name: $0) })
        }
        let notes = [note("new", "두 번째 회의"), note("old", "첫 회의"), note("raw", "업무 메모\n오늘 명세표 수정"),
                     note("file", "", files: ["명세표.pdf"]), note("other", "물류 점검")]
        precondition(MemoSearch(query: " ", notes: notes, pages: []).memos.map(\.id) == notes.map(\.id))
        let topic = WikiPage(name: "거래명세서", claims: [], passages: [
            WikiPassage(text: "영업팀이 수정을 접수한다.", noteIDs: ["new", "old"], versions: [1, 1]),
            WikiPassage(text: "재무팀이 확인한다.", noteIDs: ["old"], versions: [1])
        ], concept: KnowledgeConcept(id: "invoice", name: "거래명세서", aliases: ["명세표"]))
        let neighbor = WikiPage(name: "재무팀", claims: [], passages: [
            WikiPassage(text: "명세표를 확인한다.", noteIDs: ["old"], versions: [1])
        ])
        let result = MemoSearch(query: " 명세표 ", notes: notes, pages: [neighbor, topic])
        precondition(result.memos.map(\.id) == ["new", "old", "raw", "file"])
        precondition(result.memos[0].excerpt == "영업팀이 수정을 접수한다.")
        precondition(result.memos[2].excerpt?.contains("오늘 명세표 수정") == true)
        precondition(result.memos[3].filename == "명세표.pdf" && result.topics.map(\.id) == ["invoice"])
        let byContent = MemoSearch(query: "재무팀", notes: notes, pages: [topic])
        precondition(byContent.memos.map(\.id) == ["old"] && byContent.memos[0].excerpt == "재무팀이 확인한다.")
        let homonym = WikiPage(name: "거래명세서", claims: [], passages: [
            WikiPassage(text: "물류 점검에 쓰는 양식", noteIDs: ["other"], versions: [1])
        ], concept: KnowledgeConcept(id: "template", name: "거래명세서", sense: "양식"))
        let pages = [topic, homonym]
        let byAlias = MemoSearch(query: "명세표", notes: notes, pages: pages)
        precondition(byAlias.choices.isEmpty && byAlias.memos.map(\.id) == ["new", "old", "raw", "file"])
        let ambiguous = MemoSearch(query: "거래명세서", notes: notes, pages: pages)
        precondition(Set(ambiguous.choices.map(\.id)) == ["invoice", "template"] && ambiguous.memos.isEmpty)
        let chosen = MemoSearch(query: "거래명세서", notes: notes, pages: pages, selectedTopic: "template")
        precondition(chosen.memos.map(\.id) == ["other"] && chosen.topics.map(\.id) == ["template"])
        let stale = WikiPage(name: "이전 버전", claims: [], passages: [
            WikiPassage(text: "교체한 내용", noteIDs: ["old"], versions: [2])
        ])
        precondition(MemoSearch(query: "교체한 내용", notes: notes, pages: [stale]).memos.isEmpty)
    }

    private static func conceptRetrieval() {
        func page(_ id: String, _ name: String, _ sense: String, aliases: [String] = []) -> WikiPage {
            WikiPage(name: name, claims: [], passages: [WikiPassage(text: "기록된 설명", noteIDs: [id + "-note"], versions: [1])],
                     concept: KnowledgeConcept(id: id, name: name, sense: sense, aliases: aliases))
        }
        let room = page("room", "고요방", "공간", aliases: ["쉼칸"])
        for title in ["고요방", "쉼칸"] {
            let result = WikiRetrieval.select(query: title, preferredNames: [], pages: [room])
            precondition(result.first?.name == "고요방" && result.flatMap(\.sourceNoteIDs) == ["room-note"], "Search either grounded label")
        }
        let planetConcept = KnowledgeConcept(id: "planet", name: "수성", sense: "행성", aliases: ["머큐리"])
        let orbit = WikiClaim(subject: "수성", relation: "공전 대상", object: "태양", statement: "태양을 돈다",
                              sources: [.init(noteID: "planet-note", factID: "orbit", version: 1, supportingNoteIDs: [])],
                              subjectID: planetConcept.id)
        let planet = WikiPage(name: "수성", claims: [orbit], concept: planetConcept)
        let club = page("club", "수성", "독서회")
        let passages = [
            WikiPassage(text: "수성의 추가 기록", noteIDs: ["derived-note", "unrelated-note"], versions: [1, 2],
                        supportingNotesByContributor: ["derived-note": ["club-note"]])
        ]
        let hidden = WikiClaim(subject: "수성", relation: "활동", object: "부록", statement: "수성의 독서 기록",
                               sources: [WikiSource(noteID: "club-note", factID: "club-claim", version: 1, supportingNoteIDs: [])],
                               subjectID: club.id)
        let related = WikiPage(name: "부록", claims: [hidden], passages: passages)
        let pages = [planet, club, related]
        let ambiguous = WikiRetrieval.select(query: "수성은?", preferredNames: [], pages: pages)
        precondition(ambiguous.isEmpty, "The model must not receive blended evidence for an ambiguous name")
        let scope = WikiRetrieval.scope(query: "수성은?", preferredIDs: [], pages: pages)
        precondition(Set(scope.ambiguous.map(\.id)) == ["planet", "club"])
        for (query, selected) in [("행성 수성", [String]()), ("수성", ["planet"]), ("수성의 공전 대상은?", ["club"])] {
            let result = WikiRetrieval.select(query: query, preferredNames: selected, pages: pages)
            let sources = Set(result.flatMap(\.sourceNoteIDs))
            precondition(sources.contains("planet-note") && !sources.contains("club-note") && !sources.contains("derived-note"))
            precondition(result.first { $0.name == "부록" }?.passages.first?.noteIDs == ["unrelated-note"])
        }
        let aliasScope = WikiRetrieval.scope(query: "머큐리", preferredIDs: [], pages: pages)
        precondition(aliasScope.excluded == ["club"] && aliasScope.ambiguous.isEmpty, "A unique alias also excludes other senses")
        let clubSearch = WikiRetrieval.select(query: "독서회 수성", preferredNames: [], pages: pages)
        precondition(clubSearch.flatMap(\.sourceNoteIDs).contains("club-note") && !clubSearch.flatMap(\.sourceNoteIDs).contains("planet-note"))
    }

    private static func claim(_ subject: String, _ relation: String, _ object: String, _ statement: String,
                              _ sources: [WikiSource]) -> WikiClaim {
        WikiClaim(subject: subject, relation: relation, object: object, statement: statement, sources: sources)
    }
}
