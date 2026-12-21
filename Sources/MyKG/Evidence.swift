import Foundation

struct ConfirmedAnswer: Codable {
    let question, answer: String
}

enum SourceLocation: Hashable { case text, clarification(String) }

// UTF-16 positions are display hints in this exact immutable string, never persistent identity.
struct CitationRange: Hashable {
    let offset: Int
    let length: Int
}

struct SourceReference: Hashable {
    let noteID: String
    let version: Int
    var location: SourceLocation? = nil
    var quote: String? = nil
    var range: CitationRange? = nil
    var itemID: String? = nil
}

struct CitationPassage {
    let location: SourceLocation
    let text: String
    var offset = 0
}

struct ResolvedAnswer: Equatable {
    let point: AnswerPoint
    // Repeated text and identical text/clarification quotes intentionally retain all candidates.
    let sources: [SourceReference]
}

struct SourceContext: Codable {
    let id: String
    let text: String
    let relations: [String]
    let tasks: [String]
    var feedback: [ConfirmedAnswer] = []
    var supportingIDs: [String] = []
    // Keep the boundaries of literal excerpts for citation checks after removing a retired claim.
    var citationPassages: [String]? = nil
    var version: Int? = nil
    var citationOrigins: [CitationPassage]? = nil
    private enum CodingKeys: String, CodingKey { case id, text, relations, tasks, feedback, supportingIDs }

    func excluding(_ quotes: [String], historicalMentions: [(text: String, within: String)]) -> Self {
        guard !quotes.isEmpty || !historicalMentions.isEmpty else { return self }
        func passages(_ original: String) -> [(text: String, offset: Int)] {
            let whole = original.startIndex..<original.endIndex
            func occurrences(of phrase: String, within bounds: Range<String.Index>) -> [Range<String.Index>] {
                guard !phrase.isEmpty else { return [] }
                var start = bounds.lowerBound
                var matches: [Range<String.Index>] = []
                while start < bounds.upperBound, let hit = original.range(of: phrase, options: .literal, range: start..<bounds.upperBound) {
                    matches.append(hit)
                    start = original.index(after: hit.lowerBound)
                }
                return matches
            }
            var hidden = quotes.flatMap { occurrences(of: $0, within: whole) }
            for mention in historicalMentions {
                for statement in occurrences(of: mention.within, within: whole) {
                    hidden += occurrences(of: mention.text, within: statement)
                }
            }
            var kept: [(text: String, offset: Int)] = []
            var start = original.startIndex
            for removed in hidden.sorted(by: { $0.lowerBound < $1.lowerBound }) {
                if start < removed.lowerBound {
                    kept.append((String(original[start..<removed.lowerBound]), NSRange(start..<removed.lowerBound, in: original).location))
                }
                start = max(start, removed.upperBound)
            }
            if start < original.endIndex { kept.append((String(original[start...]), NSRange(start..<original.endIndex, in: original).location)) }
            return kept
        }
        let textParts = passages(text).map(\.text)
        var citable = textParts
        let kept = feedback.compactMap { item -> ConfirmedAnswer? in
            let parts = passages(item.answer).map(\.text)
            guard parts.contains(where: { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }) else { return nil }
            citable += parts
            return ConfirmedAnswer(question: passages(item.question).map(\.text).joined(separator: "\n"), answer: parts.joined(separator: "\n"))
        }
        let origins = citationOrigins?.flatMap { origin in
            passages(origin.text).map { CitationPassage(location: origin.location, text: $0.text, offset: origin.offset + $0.offset) }
        }
        return Self(id: id, text: textParts.joined(separator: "\n"), relations: relations, tasks: tasks,
                    feedback: kept, supportingIDs: supportingIDs, citationPassages: citable,
                    version: version, citationOrigins: origins)
    }
}

struct AnswerPoint: Codable, Hashable {
    let statement: String
    let sourceID: String
    let quote: String
}

enum ModelJSON {
    static func decode<T: Decodable>(_ type: T.Type, from response: String) throws -> T {
        var text = response.trimmingCharacters(in: .whitespacesAndNewlines)
        if text.hasPrefix("```"), text.hasSuffix("```"), let firstLine = text.firstIndex(of: "\n") {
            text = String(text[text.index(after: firstLine)...].dropLast(3))
        }
        do {
            return try JSONDecoder().decode(T.self, from: Data(text.utf8))
        } catch {
            throw WorkspaceIssue("모델 응답 형식을 읽을 수 없습니다. 다시 시도하거나 설정에서 모델을 변경하세요.")
        }
    }

    static func string<T: Encodable>(_ value: T) throws -> String {
        String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }
}

struct WorkspaceIssue: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum EvidenceSearch {
    private struct Answer: Decodable { let points: [AnswerPoint] }

    static func seeds(for query: String, selected: String?, sources: [SourceContext]) -> [String] {
        let words = query.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let pairs = Set(words.flatMap { word in zip(word, word.dropFirst()).map { String([$0, $1]) } })
        let scores = sources.enumerated().map { offset, source in
            let searchable = ([source.text] + source.feedback.map(\.answer) + source.relations + source.tasks).joined(separator: "\n").lowercased()
            let exact = words.filter { searchable.contains($0) }.count
            let overlap = pairs.filter { searchable.contains($0) }.count
            return (id: source.id, score: 4 * exact + overlap, offset: offset)
        }
        let matches = scores.filter { $0.score > 0 && $0.id != selected }.sorted {
            $0.score == $1.score ? $0.offset < $1.offset : $0.score > $1.score
        }
        var hits = matches.prefix(4).map(\.id)
        if let selected, sources.contains(where: { $0.id == selected }) { hits.insert(selected, at: 0) }
        return hits
    }

    static func validate(reply: String, sources: [SourceContext]) throws -> [AnswerPoint] {
        let answer = try ModelJSON.decode(Answer.self, from: reply)
        let originals = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0.citationPassages ?? ([$0.text] + $0.feedback.map(\.answer))) })
        var seen = Set<AnswerPoint>()
        return answer.points.filter { point in
            !point.statement.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !point.quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            originals[point.sourceID]?.contains(where: { $0.range(of: point.quote, options: .literal) != nil }) == true && seen.insert(point).inserted
        }
    }

    static func resolve(_ points: [AnswerPoint], sources: [SourceContext]) -> [ResolvedAnswer] {
        let originals = Dictionary(uniqueKeysWithValues: sources.map { ($0.id, $0) })
        return points.compactMap { point in
            guard !point.quote.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                  let source = originals[point.sourceID], let version = source.version else { return nil }
            let candidates = (source.citationOrigins ?? []).flatMap { passage -> [SourceReference] in
                var matches: [SourceReference] = []
                var start = passage.text.startIndex
                while start < passage.text.endIndex,
                      let hit = passage.text.range(of: point.quote, options: .literal, range: start..<passage.text.endIndex) {
                    let range = NSRange(hit, in: passage.text)
                    matches.append(SourceReference(noteID: source.id, version: version, location: passage.location,
                                                   quote: point.quote, range: CitationRange(offset: passage.offset + range.location, length: range.length)))
                    start = passage.text.index(after: hit.lowerBound)
                }
                return matches
            }
            return candidates.isEmpty ? nil : ResolvedAnswer(point: point, sources: candidates)
        }
    }
}
