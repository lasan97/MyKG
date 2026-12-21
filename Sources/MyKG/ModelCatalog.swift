import Foundation

enum ModelCatalog {
    private struct ModelList: Decodable {
        struct Model: Decodable { let id: String }
        let data: [Model]
        let has_more: Bool?
        let last_id: String?
    }

    private struct GeminiList: Decodable {
        struct Model: Decodable {
            let name: String
            let supportedGenerationMethods: [String]?
        }
        // Protobuf JSON can omit the array on an empty page.
        let models: [Model]?
        let nextPageToken: String?
    }

    static func fetch(for route: ModelRoute, key: String?,
                      send: (URLRequest) async throws -> (Data, Int)) async throws -> [String] {
        let firstRequest = try request(for: route, key: key)
        var request = firstRequest
        var models = Set<String>()
        var cursors = Set<String>()
        while true {
            try Task.checkCancellation()
            let (data, status) = try await send(request)
            try Task.checkCancellation()
            if status == 404 || status == 405 { throw ModelServiceError.noModels }
            guard (200..<300).contains(status) else { throw ModelServiceError.http(status) }
            let (ids, next) = try page(data, provider: route.provider)
            models.formUnion(ids.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty })
            guard let next else { break }
            guard !next.value.isEmpty, cursors.insert(next.value).inserted else { throw ModelServiceError.noModels }
            var url = URLComponents(url: firstRequest.url!, resolvingAgainstBaseURL: false)!
            url.queryItems = (url.queryItems ?? []) + [URLQueryItem(name: next.name, value: next.value)]
            url.percentEncodedQuery = url.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B")
            request.url = url.url
        }
        guard !models.isEmpty else { throw ModelServiceError.noModels }
        return models.sorted { $0.localizedStandardCompare($1) == .orderedAscending }
    }

    private static func request(for route: ModelRoute, key: String?) throws -> URLRequest {
        let url: URL
        var headers = ["Accept": "application/json"]
        switch route.provider {
        case .codex, .chatGPT: throw ModelServiceError.noModels
        case .openAI:
            url = URL(string: "https://api.openai.com/v1/models")!
            guard let key else { throw ModelServiceError.key }
            headers["Authorization"] = "Bearer " + key
        case .anthropic:
            url = URL(string: "https://api.anthropic.com/v1/models?limit=100")!
            guard let key else { throw ModelServiceError.key }
            headers["x-api-key"] = key
            headers["anthropic-version"] = "2023-06-01"
        case .gemini:
            url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models?pageSize=100")!
            guard let key else { throw ModelServiceError.key }
            headers["x-goog-api-key"] = key
        case .laya:
            url = URL(string: "https://api.laya.studio/v1/models")!
        case .custom, .local:
            guard let endpoint = route.customURL else { throw ModelServiceError.configuration }
            var base = endpoint.deletingLastPathComponent()
            if endpoint.lastPathComponent == "completions", base.lastPathComponent == "chat" {
                base.deleteLastPathComponent()
            }
            url = base.appendingPathComponent("models")
            if route.provider != .local, let key { headers["Authorization"] = "Bearer " + key }
        }
        var request = URLRequest(url: url, timeoutInterval: 20)
        request.allHTTPHeaderFields = headers
        return request
    }

    private static func page(_ data: Data, provider: ModelProvider) throws -> (ids: [String], next: (name: String, value: String)?) {
        if provider == .gemini {
            guard let list = try? JSONDecoder().decode(GeminiList.self, from: data),
                  list.models != nil || list.nextPageToken != nil else { throw ModelServiceError.noModels }
            let models = (list.models ?? []).compactMap { model -> String? in
                guard model.supportedGenerationMethods?.contains("generateContent") == true,
                      model.name.hasPrefix("models/") else { return nil }
                let id = String(model.name.dropFirst("models/".count))
                guard ModelRoute(provider: .gemini, model: id).valid,
                      !["-tts", "-image", "-native-audio", "-robotics", "-computer-use", "-nano-banana"].contains(where: { id.contains($0) })
                else { return nil }
                return id
            }
            let token = list.nextPageToken ?? ""
            return (models, token.isEmpty ? nil : ("pageToken", token))
        }

        guard let list = try? JSONDecoder().decode(ModelList.self, from: data) else { throw ModelServiceError.noModels }
        let ids = list.data.map(\.id)
        if provider == .anthropic, list.has_more == true {
            guard let cursor = list.last_id else { throw ModelServiceError.noModels }
            return (ids, ("after_id", cursor))
        }
        return (provider == .openAI ? ids.filter(isOpenAIChatCandidate) : ids, nil)
    }

    // OpenAI lists IDs without endpoint capabilities. Exclude known incompatible families
    // while letting new chat models and fine-tunes through to the normal connection check.
    private static func isOpenAIChatCandidate(_ id: String) -> Bool {
        let parts = id.lowercased().split(separator: ":")
        let base = parts.first == "ft" && parts.count > 1 ? String(parts[1]) : id.lowercased()
        let prefixes = ["text-", "omni-moderation", "whisper-", "tts-", "dall-e", "sora-", "babbage", "davinci",
                        "computer-use-", "codex-", "gpt-image", "chatgpt-image"]
        let families = ["-realtime", "-audio", "-transcribe", "-tts", "-embedding", "-deep-research", "-codex", "-instruct"]
        return !prefixes.contains(where: base.hasPrefix) && !families.contains(where: base.contains)
    }
}
