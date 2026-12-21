import Foundation
import Security

@main
enum ProviderChecks {
    static func main() throws {
        if CommandLine.arguments.contains("--keychain") { try checkKeychain() }
        for provider in ModelProvider.available(for: .answer) where provider.usesAPIKey || provider == .local {
            let endpoint = provider == .local ? "http://localhost:11434/v1" : "https://example.org/v1/chat/completions"
            let route = ModelRoute(provider: provider, model: "demo", endpoint: endpoint)
            let request = try route.makeRequest(key: "synthetic", system: "instructions", user: "question")
            precondition(request.httpMethod == "POST")
            let data = request.httpBody!
            let body = try JSONSerialization.jsonObject(with: data) as! [String: Any]
            precondition(!String(decoding: data, as: UTF8.self).contains("synthetic"))
            precondition(request.url?.absoluteString.contains("synthetic") == false)

            let response: String
            switch provider {
            case .laya, .codex, .chatGPT: fatalError("This provider does not use the chat HTTP transport")
            case .openAI, .custom, .local:
                let expectedHeader = provider == .local ? nil : "Bearer synthetic"
                precondition(request.value(forHTTPHeaderField: "Authorization") == expectedHeader)
                precondition((body["messages"] as? [[String: String]])?.first?["content"] == "instructions")
                response = #"{"choices":[{"message":{"content":"answer"}}]}"#
            case .anthropic:
                precondition(request.value(forHTTPHeaderField: "x-api-key") == "synthetic")
                precondition(body["system"] as? String == "instructions")
                response = #"{"content":[{"type":"text","text":"answer"}]}"#
            case .gemini:
                precondition(request.value(forHTTPHeaderField: "x-goog-api-key") == "synthetic")
                precondition(body["systemInstruction"] != nil)
                response = #"{"candidates":[{"content":{"parts":[{"thought":true,"text":"ignore"},{"text":"answer"}]}}]}"#
            }
            let result = try route.decode(Data(response.utf8), status: 200)
            precondition(result == "answer")
            do {
                _ = try route.decode(Data("echo: synthetic".utf8), status: 401)
                fatalError("Expected authentication failure")
            } catch {
                precondition(!error.localizedDescription.contains("synthetic"))
            }
            precondition((try? route.decode(Data("{}".utf8), status: 200)) == nil)
        }

        let endpoints = ["https://first.example.org/api", "https://second.example.org/api", "https://first.example.org/other"]
        let accounts = endpoints.compactMap { ModelRoute(provider: .custom, model: "demo", endpoint: $0).account }
        precondition(Set(accounts).count == endpoints.count)
        for invalid in ["http://example.org", "https://user:password@example.org", "https://example.org?token=leak", "https://example.org/#frag"] {
            let route = ModelRoute(provider: .custom, model: "demo", endpoint: invalid)
            precondition((try? route.makeRequest(key: "synthetic", system: "", user: "")) == nil)
        }
        print("공급자별 요청·응답·오류 처리와 사용자 지정 키 분리 검증 통과")
    }

    private static func checkKeychain() throws {
        let manager = FileManager.default
        let directory = manager.temporaryDirectory.appendingPathComponent("mykg-keys-" + UUID().uuidString)
        try manager.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? manager.removeItem(at: directory) }
        let path = directory.appendingPathComponent("provider-check.keychain").path
        let password = UUID().uuidString
        var temporary: SecKeychain?
        let status = password.withCString {
            SecKeychainCreate(path, UInt32(password.utf8.count), $0, false, nil, &temporary)
        }
        guard status == errSecSuccess, let temporary else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(status))
        }
        let keys = ProviderKeys(keychain: temporary)
        let account = UUID().uuidString
        precondition(!keys.present(account))
        try keys.store("first-synthetic-value", for: account)
        precondition(keys.present(account))
        let first = try keys.read(account)
        precondition(first == "first-synthetic-value")
        try keys.store("replacement-synthetic-value", for: account)
        let replacement = try keys.read(account)
        precondition(replacement == "replacement-synthetic-value")
        try keys.delete(account)
        precondition(!keys.present(account))
        do {
            _ = try keys.read(account)
            fatalError("Deleted test key is still readable")
        } catch ModelServiceError.key {}
        try keys.delete(account)
        print("격리한 임시 macOS 키체인에서 저장·조회·교체·삭제 통과")
    }

}
