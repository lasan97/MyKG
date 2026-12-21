import Foundation

enum ChatGPTPlanError: LocalizedError {
    case signIn, permission, noModels, unavailableModel, interrupted, incomplete, response, request(Int?, String?)

    var errorDescription: String? {
        switch self {
        case .signIn: return "설정에서 ChatGPT로 로그인해 주세요."
        case .permission: return "이 계정에서 MyKG의 ChatGPT 플랜 사용을 승인해 주세요."
        case .noModels: return "이 ChatGPT 계정에서 사용할 수 있는 모델이 없습니다."
        case .unavailableModel: return "이 모델은 현재 계정의 목록에 없습니다. 설정에서 다른 모델을 선택해 주세요."
        case .interrupted: return "응답이 완료되기 전에 연결이 끊겼습니다."
        case .incomplete: return "ChatGPT가 응답을 끝까지 생성하지 못했습니다."
        case .response: return "ChatGPT가 올바른 응답을 반환하지 않았습니다."
        case let .request(status, code):
            switch (status, code) {
            case (_, "subscription_sharing_usage_limit_exceeded"), (429, _):
                return "ChatGPT 사용 한도에 도달했습니다. ChatGPT 사용량 관리에서 플랜과 앱 한도를 확인하세요."
            case (_, "subscription_sharing_user_not_eligible"):
                return "이 계정 또는 작업공간에서는 ChatGPT 플랜을 사용할 수 없습니다."
            case (401, _): return "ChatGPT 인증을 확인할 수 없습니다. 계정을 다시 연결해 주세요."
            case (403, _): return "ChatGPT가 접근을 거부했습니다. 작업공간과 플랜 사용 권한을 확인해 주세요."
            case (503, _), (_, "subscription_sharing_usage_unavailable"), (_, "subscription_sharing_user_unavailable"):
                return "지금은 ChatGPT 플랜을 사용할 수 없습니다. 잠시 후 다시 시도하세요."
            default: return status.map { "ChatGPT 요청에 실패했습니다 (HTTP \($0))." } ?? "ChatGPT 요청에 실패했습니다."
            }
        }
    }
}

struct ChatGPTPlanModel: Decodable {
    let slug: String
    let display_name: String?
    let visibility: String?
}

struct ChatGPTPlan {
    let session: URLSession

    func models(token: String) async throws -> [ChatGPTPlanModel] {
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/models")!, timeoutInterval: 30)
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        let (data, response) = try await session.data(for: request)
        try Self.check(response, data: data)
        struct Catalog: Decodable { let models: [ChatGPTPlanModel] }
        guard let catalog = try? JSONDecoder().decode(Catalog.self, from: data) else { throw ChatGPTPlanError.response }
        var seen = Set<String>()
        return catalog.models.filter { $0.visibility == "list" && !$0.slug.isEmpty && seen.insert($0.slug).inserted }
    }

    func reply(model: String, token: String, system: String, user: String) async throws -> String {
        var request = URLRequest(url: URL(string: "https://api.openai.com/v1/responses")!, timeoutInterval: 120)
        request.httpMethod = "POST"
        request.setValue("Bearer " + token, forHTTPHeaderField: "Authorization")
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.httpBody = try JSONSerialization.data(withJSONObject: [
            "model": model, "instructions": system, "input": [["role": "user", "content": user]],
            "store": false, "stream": true
        ])
        let (bytes, response) = try await session.bytes(for: request)
        guard let status = (response as? HTTPURLResponse)?.statusCode, (200..<300).contains(status) else {
            var data = Data()
            for try await byte in bytes {
                if data.count >= 32_768 { break }
                data.append(byte)
            }
            try Self.check(response, data: data)
            throw ChatGPTPlanError.response
        }
        // Parse SSE records, including multi-line data and both LF and CRLF streams.
        var line = Data()
        var event = ResponseEventStream()
        for try await byte in bytes {
            if byte == 10 {
                if line.last == 13 { line.removeLast() }
                if let result = try event.consume(line: line) { return result }
                line.removeAll(keepingCapacity: true)
            } else {
                line.append(byte)
            }
        }
        throw ChatGPTPlanError.interrupted
    }

    private static func check(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse else { throw ChatGPTPlanError.response }
        guard (200..<300).contains(http.statusCode) else {
            let body = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
            let code = (body?["error"] as? [String: Any])?["code"] as? String
            throw ChatGPTPlanError.request(http.statusCode, code)
        }
    }

    private struct ResponseEventStream {
        var dataLines = [String]()
        var text = ""

        mutating func consume(line: Data) throws -> String? {
            if !line.isEmpty {
                let field = String(decoding: line, as: UTF8.self)
                if field.hasPrefix("data:") {
                    var value = field.dropFirst(5)
                    if value.first == " " { value = value.dropFirst() }
                    dataLines.append(String(value))
                }
                return nil
            }
            guard !dataLines.isEmpty else { return nil }
            let payload = dataLines.joined(separator: "\n")
            dataLines.removeAll(keepingCapacity: true)
            guard payload != "[DONE]" else { throw ChatGPTPlanError.interrupted }
            guard let event = (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any],
                  let type = event["type"] as? String else { throw ChatGPTPlanError.response }
            let response = event["response"] as? [String: Any]
            switch type {
            case "response.output_text.delta":
                guard let delta = event["delta"] as? String else { throw ChatGPTPlanError.response }
                text += delta
            case "response.completed":
                let result = text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !result.isEmpty else { throw ChatGPTPlanError.response }
                return result
            case "response.incomplete": throw ChatGPTPlanError.incomplete
            case "error", "response.failed":
                let error = (response?["error"] ?? event["error"]) as? [String: Any]
                throw ChatGPTPlanError.request(nil, (error?["code"] ?? event["code"]) as? String)
            default: break
            }
            return nil
        }
    }
}
