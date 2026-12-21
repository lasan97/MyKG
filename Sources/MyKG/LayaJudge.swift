import Foundation

/// Laya Studio returns a decision for the supplied evidence and claim.
enum LayaJudge {
    private struct Conflict: LocalizedError {
        let operation: String
        let code: String?
        var errorDescription: String? {
            let detail = code.map { " · " + $0 } ?? ""
            return "Laya가 \(operation) 중 충돌을 반환했습니다 (HTTP 409\(detail))."
        }
    }

    private static func check(_ data: Data, status: Int, operation: String, key: String) throws {
        if status == 409 {
            // A free-form provider message can echo a private claim or a credential.
            let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let code = (json?["error"] as? [String: Any])?["code"] as? String
            let safeCode = code.flatMap {
                $0.range(of: #"\A[A-Za-z][A-Za-z0-9_.-]{0,79}\z"#, options: .regularExpression) != nil &&
                    !$0.localizedCaseInsensitiveContains(key) && !$0.localizedCaseInsensitiveContains("lsk_") ? $0 : nil
            }
            throw Conflict(operation: operation, code: safeCode)
        }
        guard (200..<300).contains(status) else { throw ModelServiceError.http(status) }
    }

    static func verifyKey(_ key: String, send: (URLRequest) async throws -> (Data, Int)) async throws {
        var request = URLRequest(url: URL(string: "https://api.laya.studio/v1/usage")!, timeoutInterval: 20)
        request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let (data, status) = try await send(request)
        try check(data, status: status, operation: "키 확인", key: key)
        guard let usage = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              !usage.isEmpty, usage["error"] == nil else { throw ModelServiceError.response }
    }

    private enum Choice: String, Decodable { case supported, unsupported, uncertain }
    private struct Decision: Decodable {
        struct Answer: Decodable { let type: String; let choice: Choice }
        struct Usage: Decodable { let truncated: Bool? }
        let answers: [String: Answer]
        let usage: Usage?
    }

    static func review(_ points: [AnswerPoint], key: String, model: String,
                       send: (URLRequest) async throws -> (Data, Int)) async throws -> [AnswerPoint] {
        var accepted: [AnswerPoint] = []
        for point in points {
            try Task.checkCancellation()
            var request = URLRequest(url: URL(string: "https://api.laya.studio/v1/systemone")!, timeoutInterval: 60)
            request.httpMethod = "POST"
            request.setValue("Bearer " + key, forHTTPHeaderField: "Authorization")
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: [
                "model": model,
                "state": ["claim": point.statement, "evidence": point.quote],
                "questions": ["support": [
                    "type": "choice",
                    "instructions": "인용문(evidence)이 답변(claim)을 뒷받침하는지 판단하세요. 점검 제안은 인용문에서 그 제안의 이유를 확인할 수 있으면 지지됩니다.",
                    "criteria": ["supported": "인용문에서 주장의 근거 또는 점검 제안의 이유를 확인할 수 있다.",
                                 "unsupported": "주장이 인용문과 모순되거나 인용문에 없는 사실을 단정한다.",
                                 "uncertain": "인용문만으로 판단하기 부족하다."]
                ]]
            ])
            let (data, status) = try await send(request)
            try check(data, status: status, operation: "판단 요청", key: key)
            guard let decision = try? JSONDecoder().decode(Decision.self, from: data),
                  let answer = decision.answers["support"], answer.type == "choice" else {
                throw ModelServiceError.response
            }
            if decision.usage?.truncated != true && answer.choice == .supported { accepted.append(point) }
        }
        return accepted
    }
}
