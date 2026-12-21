import SwiftUI

/// Presentation of saved configuration; none of these values imply a live response.
@MainActor enum AISetupPresentation {
    static func status(_ role: ModelRole, in settings: ModelSettings) -> String {
        if role == .review && !settings.usesReviewer { return "검토 꺼짐" }
        if role == .answer && settings.isConfigured(.answer) && settings.usesReviewer && !settings.isConfigured(.review) {
            return "검토 설정 필요"
        }
        if settings.isConfigured(role) { return "모델 지정됨" }
        return settings.connectedRoutes(for: role).isEmpty ? "연결 필요" : "모델 선택 필요"
    }

    static func composerGuidance(in settings: ModelSettings) -> String {
        if settings.isConfigured(.extraction) {
            return "원문을 먼저 저장한 뒤 AI 정리를 요청합니다. AI 실패와 관계없이 원문·첨부는 보관됩니다."
        }
        if !settings.connectedRoutes(for: .extraction).isEmpty {
            return "정리 모델 미지정 · 원문·첨부는 저장됩니다. 기존 연결에서 정리 모델을 선택하면 본문이 있는 대기 메모부터 처리합니다."
        }
        return "AI 미연결 · 원문과 첨부를 저장할 수 있습니다. 공급자를 연결하고 정리 모델을 지정하면 본문이 있는 대기 메모부터 처리합니다."
    }

    static func reviewUsage(in settings: ModelSettings) -> String {
        guard settings.usesReviewer else { return "근거 검토 꺼짐 · 별도 검토 요청을 보내지 않습니다." }
        guard settings.isConfigured(.review) else { return "검토 모델 지정이 필요합니다. 모델을 선택하거나 근거 검토를 끄면 질문할 수 있습니다." }
        let provider = settings.route(.review).provider.rawValue
        if settings.usesLayaJudge {
            return "답변의 각 항목과 메모 인용문을 \(provider)에 보내 근거를 검토합니다."
        }
        return "질문, 답변 초안과 관련 메모의 근거를 \(provider)에 보내 검토합니다."
    }

    static func nextStep(_ role: ModelRole, in settings: ModelSettings) -> String {
        if role == .review && !settings.usesReviewer { return "답변을 별도 모델로 검토하지 않습니다." }
        if role == .answer && settings.isConfigured(.answer) && settings.usesReviewer && !settings.isConfigured(.review) {
            return "검토 모델을 지정하거나 근거 검토를 끄면 질문할 수 있습니다."
        }
        if settings.isConfigured(role) {
            return role == .extraction ? "본문이 있는 대기 메모부터 순서대로 정리합니다." : "요청할 때 선택한 연결의 응답을 확인합니다."
        }
        if !settings.connectedRoutes(for: role).isEmpty { return "등록한 공급자의 모델을 이 업무에 지정하세요." }
        return role == .extraction ? "공급자를 연결하고 정리 모델을 선택하세요. 원문·첨부 저장은 계속 가능합니다." : "공급자를 연결한 뒤 이 업무의 모델을 선택하세요."
    }

    static func destination(_ route: ModelRoute, in settings: ModelSettings) -> String {
        if route.provider == .chatGPT { return settings.chatGPTProfile?.label ?? "ChatGPT 계정 선택 필요" }
        if route.provider == .codex { return "이 Mac의 Codex CLI 프로필" }
        if route.provider == .laya { return "https://api.laya.studio/v1/systemone" }
        if route.provider.usesServerAddress { return route.customURL?.absoluteString ?? route.endpoint }
        return (try? route.makeRequest(key: "", system: "", user: "").url?.absoluteString) ?? route.provider.rawValue
    }

    static func failure(_ error: Error, operation: String) -> String {
        if error is CancellationError { return "\(operation)을 중단했습니다. 설정을 유지했습니다. 다시 시도할 수 있습니다." }
        return "\(operation) 실패 · \(error.localizedDescription)"
    }
}

struct AIRouteSummary: View {
    @ObservedObject var settings: ModelSettings
    let role: ModelRole

    var body: some View {
        let route = settings.route(role)
        VStack(alignment: .leading, spacing: 3) {
            Text(route.provider.rawValue + " · " + route.modelID)
                .font(.system(size: 13, weight: .medium)).fixedSize(horizontal: false, vertical: true)
            Text(AISetupPresentation.destination(route, in: settings))
                .font(MemoStyle.metadata).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .textSelection(.enabled)
        .accessibilityIdentifier("ai.route.\(role.rawValue)")
    }
}
