import Foundation

@main
enum EvidenceChecks {
    static func main() throws {
        let closing = SourceContext(id: "closing", text: "월말 정산은 출고 확정일을 따른다.", relations: [], tasks: [])
        let unrelated = SourceContext(id: "other", text: "사무실 우편함은 1층에 있다.", relations: [], tasks: [])
        let evidence = [unrelated, closing]
        precondition(EvidenceSearch.seeds(for: "출고 확정일을 바꾸면?", selected: nil, sources: evidence).first == closing.id)
        precondition(EvidenceSearch.seeds(for: "여기서 어떻게 하지?", selected: closing.id, sources: evidence).first == closing.id)
        let valid = #"{"points":[{"statement":"출고 확정일을 확인하세요.","sourceID":"closing","quote":"출고 확정일을 따른다."},{"statement":"근거 누락","sourceID":"absent","quote":"출고"},{"statement":"잘못된 인용","sourceID":"closing","quote":"승인 필수"}]}"#
        let points = try EvidenceSearch.validate(reply: valid, sources: evidence)
        precondition(points.count == 1 && points.first?.sourceID == "closing")
        let fenced = "```json\n" + valid + "\n```"
        let decoded = try EvidenceSearch.validate(reply: fenced, sources: evidence)
        precondition(decoded.count == 1)
        let confirmed = SourceContext(id: "header", text: "필드 소속 확인", relations: [], tasks: [],
                                      feedback: [ConfirmedAnswer(question: "다른 헤더에 속하나요?", answer: "LEDGER의 필드다.")])
        precondition(EvidenceSearch.seeds(for: "LEDGER", selected: nil, sources: [confirmed]) == ["header"])
        let fromFeedback = #"{"points":[{"statement":"LEDGER에 속한다.","sourceID":"header","quote":"LEDGER의 필드다."},{"statement":"다른 헤더에 속한다.","sourceID":"header","quote":"다른 헤더에 속하나요?"}]}"#
        let checked = try EvidenceSearch.validate(reply: fromFeedback, sources: [confirmed])
        precondition(checked.map(\.statement) == ["LEDGER에 속한다."])
        let mixed = SourceContext(id: "memo", text: "앞부분 옛장소 뒷부분. 약속은 본관. 정정문에서 본관은 오류다.", relations: [], tasks: [],
                                  feedback: [ConfirmedAnswer(question: "어디인가요?", answer: "옛장소")])
            .excluding(["옛장소"], historicalMentions: [("본관", "정정문에서 본관은 오류다.")])
        precondition(mixed.text.contains("약속은 본관.") && !mixed.text.contains("정정문에서 본관") && mixed.feedback.isEmpty)
        let quotes = ["옛장소", "앞부분 \n 뒷부분", "약속은 본관."]
        let claimed = quotes.map { AnswerPoint(statement: $0, sourceID: "memo", quote: $0) }
        let current = try EvidenceSearch.validate(reply: ModelJSON.string(["points": claimed]), sources: [mixed])
        precondition(current.map(\.quote) == ["약속은 본관."])
        let versioned = SourceContext(id: "revision", text: "🙂 반복 반복 옛장소 뒤쪽", relations: [], tasks: [],
                                      feedback: [ConfirmedAnswer(question: "무엇?", answer: "반복")], version: 7,
                                      citationOrigins: [CitationPassage(location: .text, text: "🙂 반복 반복 옛장소 뒤쪽"),
                                                        CitationPassage(location: .clarification("answer-id"), text: "반복")])
        let reply = #"{"points":[{"statement":"반복","sourceID":"revision","quote":"반복","version":999}]}"#
        let resolved = EvidenceSearch.resolve(try EvidenceSearch.validate(reply: reply, sources: [versioned]), sources: [versioned])
        precondition(resolved.count == 1 && resolved[0].sources.count == 3)
        precondition(resolved[0].sources.allSatisfy { $0.noteID == "revision" && $0.version == 7 })
        precondition(resolved[0].sources.map(\.location) == [.text, .text, .clarification("answer-id")])
        precondition(resolved[0].sources.map { $0.range!.offset } == [3, 6, 0])
        let masked = versioned.excluding(["옛장소"], historicalMentions: [])
        let crossing = AnswerPoint(statement: "경계", sourceID: "revision", quote: "반복 \n 뒤쪽")
        let tail = AnswerPoint(statement: "뒤쪽", sourceID: "revision", quote: "뒤쪽")
        let allowed = try EvidenceSearch.validate(reply: ModelJSON.string(["points": [crossing, tail]]), sources: [masked])
        let located = EvidenceSearch.resolve(allowed, sources: [masked])
        precondition(allowed == [tail] && located[0].sources[0].range?.offset == 13)
        precondition(EvidenceSearch.resolve([crossing], sources: [masked]).isEmpty)
        let payload = try ModelJSON.string(masked)
        precondition(!payload.contains("citationOrigins") && !payload.contains("version") && !payload.contains("answer-id"))
        print("근거 검색·선택 범위·인용 검증·불변 버전·반복/확인답변 위치·마스킹 경계 검증 통과")
    }
}
