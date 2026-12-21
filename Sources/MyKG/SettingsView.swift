import SwiftUI

private enum ProviderTab: Hashable { case connection, models }
private enum ProviderOperation: Equatable { case verify, models, judge }
private let chatGPTUsageURL = URL(string: "https://chatgpt.com/settings/usage")!

private enum LoginAction: Equatable {
    case signIn(profileID: String? = nil, requestSharing: Bool = false)
    case selectProfile(String), disconnect, refresh, test(String)

    var progress: String {
        switch self {
        case .signIn: return "브라우저 로그인 및 권한 확인 중…"
        case .selectProfile: return "프로필 전환 중…"
        case .disconnect: return "연결 해제 중…"
        case .refresh: return "모델 목록 조회 중…"
        case let .test(model): return "\(model) 응답 대기 중…"
        }
    }
}

private struct LoginControls {
    var action: LoginAction?
    var lastAction: LoginAction?
    var requestID = UUID()
    var feedback: (text: String, failed: Bool, model: String?)?
    var preferredModel = ""

    mutating func start(_ action: LoginAction) {
        guard self.action == nil else { return }
        if case let .test(model) = action { preferredModel = model }
        feedback = nil
        requestID = UUID()
        lastAction = action
        self.action = action
    }

    mutating func stop() { requestID = UUID(); action = nil }
}

private enum ProviderSheet: Identifiable, Hashable {
    case provider(ModelRoute, ProviderTab)
    case addServer(ModelProvider)
    var id: Self { self }
}

private extension ModelRoute {
    var connectionTitle: String {
        if let method = provider.openAIConnectionMethod { return "OpenAI · \(method)" }
        guard provider.usesServerAddress, let url = customURL, let host = url.host else { return provider.rawValue }
        let address = host + (url.port.map { ":\($0)" } ?? "")
        return provider == .local ? "로컬 · \(address)" : address
    }

    @MainActor func modelLabel(_ id: String, in settings: ModelSettings) -> String {
        let name = settings.modelDisplayName(id, for: self)
        return name == id ? id : "\(name) · \(id)"
    }

    @MainActor func selectionTitle(in settings: ModelSettings) -> String {
        if provider == .codex { return modelID.isEmpty ? "모델 선택" : "Codex CLI · \(modelID)" }
        if provider == .chatGPT { return "ChatGPT · " + modelLabel(modelID, in: settings) }
        let modelName = provider == .laya && modelID == "multilingual" ? "다국어" : modelID
        let name = provider == .openAI ? provider.rawValue : connectionTitle
        return modelName.isEmpty ? "모델 선택" : "\(name) · \(modelName)"
    }
}

private extension ModelRole {
    var taskTitle: String {
        switch self {
        case .extraction: return "메모 정리"
        case .answer: return "질문 답변"
        case .review: return "답변 근거 검토"
        }
    }

    var dataUsage: String {
        switch self {
        case .extraction: return "정리를 기다리는 메모와 새 메모의 본문, 관련 근거를 보냅니다."
        case .answer: return "질문할 때 질문과 관련 메모의 근거를 보냅니다."
        case .review: return "답변을 검토할 때 답변 초안과 관련 근거를 보냅니다."
        }
    }
}

private enum SettingsPage: Hashable {
    case setup, roles, connections
}

@MainActor
struct SettingsView: View {
    @ObservedObject var settings: ModelSettings
    @State private var page: SettingsPage? = .setup
    @State private var sheet: ProviderSheet?
    @State private var refreshedAccounts = Set<String>()
    @State private var chatGPTControls = LoginControls()
    @State private var codexControls = LoginControls()
    @AppStorage("mykg.didWelcomeChatGPTPlan") private var didWelcomeChatGPTPlan = false
    @State private var welcomingChatGPTPlan = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        HStack(spacing: 0) {
            List(selection: $page) {
                Section("AI 설정") {
                    sidebarItem("AI 연결", "link", .setup)
                    sidebarItem("업무별 설정", "slider.horizontal.3", .roles)
                }
                Section("공급자") {
                    sidebarItem("연결 관리", "server.rack", .connections)
                }
            }
            .listStyle(.sidebar)
            .frame(width: 178)
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: MemoStyle.gap) {
                    switch page ?? .setup {
                    case .setup: setupPage
                    case .roles: rolePage
                    case .connections: otherConnections
                    }
                }
                .padding(24)
                .frame(maxWidth: .infinity, alignment: .topLeading)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(paper)
        }
        .tint(leaf)
        .onAppear {
            if settings.chatGPTProfile?.sharing == true { chatGPTControls.start(.refresh) }
            if settings.isConnected(ModelRoute(provider: .codex, model: "")) { codexControls.start(.refresh) }
        }
        .onDisappear {
            chatGPTControls.stop()
            codexControls.stop()
        }
        .task(id: chatGPTControls.requestID) { [action = chatGPTControls.action, id = chatGPTControls.requestID] in
            if let action { await perform(action, for: .chatGPT, requestID: id) }
        }
        .task(id: codexControls.requestID) { [action = codexControls.action, id = codexControls.requestID] in
            if let action { await perform(action, for: .codex, requestID: id) }
        }
        .onChange(of: settings.chatGPTProfile?.sharing == true, initial: true) { _, sharing in
            if sharing && !didWelcomeChatGPTPlan {
                didWelcomeChatGPTPlan = true
                welcomingChatGPTPlan = true
            }
        }
        .alert("MyKG에서 ChatGPT 플랜을 사용합니다", isPresented: $welcomingChatGPTPlan) {
            Button("확인") {}
            Button("사용량 관리") { openURL(chatGPTUsageURL) }
        } message: {
            Text("이 연결로 보내는 모델 요청은 ChatGPT 플랜 사용량에 반영됩니다. ChatGPT의 사용량 설정에서 확인하고 관리할 수 있습니다.")
        }
        .task(id: sheet == nil) {
            guard sheet == nil else { return }
            for route in settings.connectionRoutes {
                guard !Task.isCancelled else { return }
                guard route.provider != .codex, route.provider != .chatGPT, let account = route.account, settings.isConnected(route),
                      !refreshedAccounts.contains(account) || !settings.hasFetchedCatalog(for: route) else { continue }
                _ = try? await settings.loadModels(for: route, candidate: nil)
                if !Task.isCancelled { refreshedAccounts.insert(account) }
            }
        }
        .sheet(item: $sheet) { sheet in
            switch sheet {
            case let .provider(route, tab):
                ProviderDetails(settings: settings, route: route, initialTab: tab)
            case let .addServer(provider):
                AddServerSheet(settings: settings, provider: provider)
            }
        }
    }

    private func sidebarItem(_ title: String, _ symbol: String, _ destination: SettingsPage) -> some View {
        Label(title, systemImage: symbol).padding(.vertical, 4).tag(destination)
    }

    private func heading(_ title: String, _ detail: String) -> some View {
        MemoHeading(title: title, subtitle: detail)
    }

    @ViewBuilder private var setupPage: some View {
        let chatGPT = ModelRoute(provider: .chatGPT, model: "")
        let hasWritingService = !settings.connectedRoutes(for: .extraction).isEmpty
        heading("AI 연결", "메모는 이 Mac에 바로 저장됩니다. AI를 연결하면 메모를 정리하고 질문에 답할 수 있습니다.")
        Label("AI 없이 원문·첨부 저장 및 다시 열기", systemImage: "internaldrive")
            .font(.callout).foregroundStyle(leaf)
        VStack(alignment: .leading, spacing: 12) {
            readinessRow(.extraction)
            Divider()
            readinessRow(.answer)
            Divider()
            readinessRow(.review)
            Text("모델 지정은 저장된 설정입니다. 실제 응답 성공은 업무 요청 또는 연결 테스트에서 확인합니다.")
                .font(MemoStyle.metadata).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            Button(hasWritingService ? "업무별 설정 열기" : "공급자 연결 관리") { page = hasWritingService ? .roles : .connections }.buttonStyle(.borderedProminent)
                .accessibilityIdentifier("ai.openRoles")
        }
        .settingsPanel()
        if hasWritingService && !settings.isConnected(chatGPT) && settings.chatGPTProfiles.isEmpty {
            DisclosureGroup("ChatGPT 계정 연결") { loginPanel(for: chatGPT).padding(.top, 8) }
        } else {
            loginPanel(for: chatGPT)
        }
        Button("API 키 또는 내 서버로 연결") { page = .connections }.buttonStyle(.link)
    }

    private func readinessRow(_ role: ModelRole) -> some View {
        return VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 10) {
                Text(role.taskTitle).font(.headline)
                Spacer()
                Text(AISetupPresentation.status(role, in: settings)).font(.callout).foregroundStyle(.secondary)
            }
            if role == .answer && settings.isConfigured(.answer) && settings.usesReviewer && !settings.isConfigured(.review) {
                Text(AISetupPresentation.nextStep(role, in: settings))
                    .font(MemoStyle.metadata).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        }
        .accessibilityElement(children: .combine)
    }

    @ViewBuilder private var otherConnections: some View {
        heading("연결 관리", "사용할 서비스의 ‘키 연결’을 눌러 시작하세요. 등록한 연결은 여기에서 관리할 수 있습니다.")
        VStack(alignment: .leading, spacing: 12) {
            Text("API 키로 연결").font(MemoStyle.section)
            ForEach([ModelProvider.openAI, .anthropic, .gemini, .laya], id: \.self) { provider in
                if provider != .openAI { Divider() }
                apiConnectionRow(provider)
            }
        }
        .settingsPanel()
        Button { page = .roles } label: {
            Label("연결한 AI를 업무에 지정하기", systemImage: "arrow.right.circle")
        }.buttonStyle(.link)
        HStack {
            VStack(alignment: .leading, spacing: 4) {
                Text("ChatGPT 계정").font(.headline)
                Text("API 키 없이 계정으로 연결").font(MemoStyle.metadata).foregroundStyle(.secondary)
            }
            Spacer()
            Button("계정 관리…") { page = .setup }
                .accessibilityIdentifier("ai.manage.ChatGPT")
        }.settingsPanel()
        serverPage
        if hasLegacyCodex {
            loginPanel(for: ModelRoute(provider: .codex, model: ""))
        }
    }

    private func apiConnectionRow(_ provider: ModelProvider) -> some View {
        let route = ModelRoute(provider: provider, model: provider.initialModel)
        let connected = settings.isConnected(route)
        return HStack(spacing: 12) {
            Image(systemName: provider == .laya ? "checkmark.shield" : "key.horizontal")
                .font(.title3).foregroundStyle(leaf).frame(width: 28)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(provider.rawValue).font(.headline)
                Text(provider == .laya ? "답변이 메모 근거와 맞는지 검토" : "메모 정리 · 질문 답변")
                    .font(MemoStyle.metadata).foregroundStyle(.secondary)
                if connected {
                    Label("키 등록됨", systemImage: "checkmark.circle")
                        .font(MemoStyle.metadata).foregroundStyle(leaf)
                }
            }
            Spacer(minLength: 8)
            Button(connected ? "관리…" : "키 연결…") { sheet = .provider(route, .connection) }
                .accessibilityLabel("\(provider.rawValue) \(connected ? "관리" : "키 연결")")
                .accessibilityIdentifier("ai.\(connected ? "manage" : "connect").\(provider.rawValue)")
        }
    }

    private var hasLegacyCodex: Bool {
        settings.isConnected(ModelRoute(provider: .codex, model: "")) ||
            ModelRole.allCases.contains { settings.route($0).provider == .codex }
    }

    private func controls(for provider: ModelProvider) -> Binding<LoginControls> {
        provider == .chatGPT ? $chatGPTControls : $codexControls
    }

    private func loginPanel(for route: ModelRoute) -> some View {
        let direct = route.provider == .chatGPT
        let controls = controls(for: route.provider)
        let profile = direct ? settings.chatGPTProfile : nil
        let connected = settings.isConnected(route)
        let state = controls.wrappedValue
        let models = settings.catalogModels(for: route)
        let assigned = settings.activeRoles(for: route).map { settings.route($0).modelID }
        let model = models.contains(state.preferredModel) ? state.preferredModel : assigned.first(where: models.contains) ?? models.first ?? ""
        return VStack(alignment: .leading, spacing: 12) {
            Label(direct ? "ChatGPT 계정" : "기존 Codex CLI", systemImage: direct ? "person.crop.circle" : "terminal")
                .font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
            if connected {
                Label(direct ? "요금제 사용 승인됨" : "로그인됨", systemImage: "checkmark.circle")
                    .font(.callout)
                DisclosureGroup("연결 계정 관리") {
                    accountControls(route, controls: controls)
                        .padding(.top, 6).frame(maxWidth: .infinity, alignment: .leading)
                }
            } else {
                accountControls(route, controls: controls)
            }
            if connected {
                Divider()
                planModelControls(route: route, models: models, model: model, controls: controls)
            } else if direct, let profile, profile.signedIn {
                Text("로그인을 마쳤습니다. 브라우저에서 MyKG의 요금제 사용을 승인하면 모델을 선택할 수 있습니다.")
                    .font(.callout).foregroundStyle(.secondary)
                Button("요금제 사용 승인…") {
                    controls.wrappedValue.start(.signIn(profileID: profile.id, requestSharing: true))
                }
                .buttonStyle(.borderedProminent).disabled(state.action != nil)
            } else if direct && profile == nil && !settings.chatGPTProfiles.isEmpty {
                Text("사용할 계정을 선택하거나 다른 계정을 추가하세요.")
                    .font(.callout).foregroundStyle(.secondary)
            } else if direct {
                Text("브라우저에서 로그인한 뒤 MyKG가 ChatGPT 요금제를 사용하도록 승인하세요. AI 작업은 이 계정의 사용량에 반영됩니다.")
                    .font(.callout).foregroundStyle(.secondary)
                Button(profile?.signedIn == false ? "ChatGPT 다시 로그인…" : "ChatGPT로 로그인…") { controls.wrappedValue.start(.signIn(profileID: profile?.id)) }
                    .buttonStyle(.borderedProminent).disabled(state.action != nil)
            } else {
                Text("이 Mac에 설치한 Codex CLI의 로그인을 사용합니다. 필요한 경우 브라우저에서 Codex에 로그인합니다.")
                    .font(.callout).foregroundStyle(.secondary)
                Button("Codex CLI 연결") { controls.wrappedValue.start(.signIn()) }
                    .buttonStyle(.borderedProminent).disabled(state.action != nil)
            }
            if let action = state.action {
                HStack {
                    ProgressView().controlSize(.small)
                    Text(action.progress).font(.callout)
                    Spacer()
                    if action != .disconnect {
                        Button("중단") { controls.wrappedValue.stop() }
                    }
                }
            } else if let feedback = state.feedback,
                      feedback.model == nil || feedback.model == model || (!connected && feedback.failed) {
                Label(feedback.text, systemImage: feedback.failed ? "exclamationmark.circle" : "checkmark.circle")
                    .font(.callout).foregroundStyle(feedback.failed ? Color.red : Color.primary)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                if feedback.failed {
                    Button("다시 시도") {
                        if let action = state.lastAction { controls.wrappedValue.start(action) }
                    }
                }
            }
        }
        .settingsPanel()
    }

    @ViewBuilder private func accountControls(_ route: ModelRoute, controls: Binding<LoginControls>) -> some View {
        let direct = route.provider == .chatGPT
        let profile = direct ? settings.chatGPTProfile : nil
        VStack(alignment: .leading, spacing: 10) {
            ForEach(settings.activeRoles(for: route), id: \.self) { role in
                Text(role.dataUsage).font(.callout).foregroundStyle(.secondary)
            }
            if direct && !settings.chatGPTProfiles.isEmpty {
                Text("ChatGPT를 사용하는 모든 업무에 선택한 계정이나 작업공간이 적용됩니다.")
                    .font(.callout).foregroundStyle(.secondary)
                Picker("연결 계정", selection: Binding(get: { profile?.id ?? "" }, set: { id in
                    guard id != profile?.id, let chosen = settings.chatGPTProfiles.first(where: { $0.id == id }) else { return }
                    controls.wrappedValue.start(chosen.signedIn ? .selectProfile(id) : .signIn(profileID: id))
                })) {
                    if profile == nil { Text("계정 선택").tag("") }
                    ForEach(settings.chatGPTProfiles) { saved in
                        Text(saved.signedIn ? saved.label : "\(saved.label) · 다시 로그인…").tag(saved.id)
                    }
                }
                Button("계정 추가…") { controls.wrappedValue.start(.signIn()) }
            }
            if settings.isConnected(route) || profile?.signedIn == true {
                Button("MyKG 연결 해제") { controls.wrappedValue.start(.disconnect) }
            }
        }
        .disabled(controls.wrappedValue.action != nil)
    }

    @ViewBuilder private func planModelControls(route: ModelRoute, models: [String], model: String,
                                               controls: Binding<LoginControls>) -> some View {
        let direct = route.provider == .chatGPT
        let state = controls.wrappedValue
        HStack {
            Text("사용할 AI 모델").font(.headline)
            Spacer()
            Button { controls.wrappedValue.start(.refresh) } label: {
                Label("새로고침", systemImage: "arrow.clockwise")
            }
        }
        .disabled(state.action != nil)
        if models.isEmpty {
            if state.action == nil {
                Text("모델 목록을 불러오려면 새로고침하세요. 목록이 계속 비어 있으면 연결 계정을 확인하세요.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        } else {
            Text("선택 모델은 아래 업무 적용 또는 예시 테스트에 사용합니다.")
                .font(MemoStyle.metadata).foregroundStyle(.secondary)
            Picker("사용할 AI 모델", selection: Binding(get: { model }, set: {
                controls.wrappedValue.preferredModel = $0
                controls.wrappedValue.feedback = nil
            })) {
                ForEach(models, id: \.self) { id in
                    Text(route.modelLabel(id, in: settings)).tag(id)
                }
            }
            .labelsHidden().help(route.modelLabel(model, in: settings))
            .disabled(state.action != nil)
            let pending = [ModelRole.extraction, .answer].filter { !settings.isConfigured($0) }
            if !pending.isEmpty {
                ForEach(pending, id: \.self) { role in
                    Text(role.dataUsage).font(.callout).foregroundStyle(.secondary)
                }
                Button(pending.map(\.taskTitle).joined(separator: "·") + "에 사용") {
                    let selected = ModelRoute(provider: route.provider, model: model)
                    controls.wrappedValue.preferredModel = model
                    for role in pending where !settings.isConfigured(role) {
                        settings.configure(role, route: selected)
                    }
                }
                .buttonStyle(.borderedProminent).disabled(state.action != nil)
            } else {
                Button("업무별 모델 변경…") { page = .roles }
            }
        }
        if !models.isEmpty || direct {
            DisclosureGroup("연결 테스트 및 사용량") {
                VStack(alignment: .leading, spacing: 8) {
                    if !model.isEmpty {
                        Text(direct ? "예시 요청 한 건을 보내며 ChatGPT 요금제 또는 크레딧 사용량에 반영됩니다."
                             : "예시 요청 한 건을 보내며 Codex 구독 사용량에 반영됩니다.")
                            .font(.callout).foregroundStyle(.secondary)
                        Button("응답 테스트") { controls.wrappedValue.start(.test(model)) }
                            .disabled(state.action != nil)
                    }
                    if direct { Link("ChatGPT 사용량 관리", destination: chatGPTUsageURL) }
                }
                .padding(.top, 5).frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func perform(_ action: LoginAction, for provider: ModelProvider, requestID: UUID) async {
        let controls = controls(for: provider)
        let direct = provider == .chatGPT
        defer {
            if !Task.isCancelled && controls.wrappedValue.requestID == requestID { controls.wrappedValue.action = nil }
        }
        do {
            try Task.checkCancellation()
            switch action {
            case let .signIn(profileID, requestSharing):
                if direct {
                    try await settings.connectChatGPT(profileID: profileID, requestSharing: requestSharing)
                } else {
                    try await settings.connectCodex(allowSignIn: true)
                }
            case let .selectProfile(id):
                try await settings.selectChatGPTProfile(id)
            case .disconnect:
                if direct { try await settings.disconnectChatGPT() } else { settings.disconnectCodex() }
                try Task.checkCancellation()
                guard controls.wrappedValue.requestID == requestID else { return }
                controls.wrappedValue.preferredModel = ""
            case .refresh:
                try await settings.loadModels(for: ModelRoute(provider: provider, model: ""), candidate: nil)
            case let .test(model):
                if direct { try await settings.testChatGPT(model: model) }
                else { try await settings.testCodex(model: model) }
                try Task.checkCancellation()
                guard controls.wrappedValue.requestID == requestID else { return }
                controls.wrappedValue.feedback = ("예시 응답 성공 · \(model). 업무 모델 지정과 메모 정리 결과는 업무별로 확인하세요.", false, model)
            }
        } catch {
            guard !Task.isCancelled, !(error is CancellationError), controls.wrappedValue.requestID == requestID else { return }
            if case let .test(model) = action {
                controls.wrappedValue.feedback = ("\(model) 응답 테스트 실패. \(error.localizedDescription)", true, model)
            } else {
                controls.wrappedValue.feedback = (error.localizedDescription, true, nil)
            }
        }
    }

    @ViewBuilder private var rolePage: some View {
        heading("업무별 설정", "각 업무를 맡길 AI를 선택하세요. 선택한 서비스에서 해당 업무의 내용을 처리합니다.")
        VStack(alignment: .leading, spacing: 16) {
            if settings.connectedRoutes(for: .extraction).isEmpty {
                HStack {
                    Text("메모 정리와 질문 답변에 사용할 AI를 먼저 연결하세요.")
                        .font(.callout)
                    Spacer()
                    Button("AI 연결 열기") { page = .setup }
                        .buttonStyle(.borderedProminent)
                }
                Divider()
            }
            ForEach(ModelRole.allCases, id: \.self) { role in
                if role != .extraction { Divider() }
                RoleModelRow(settings: settings, role: role)
            }
        }
        .settingsPanel()
        Text("진행 중인 요청은 이전 모델에서 끝날 수 있습니다. 변경은 다음 요청부터 적용됩니다.")
            .font(MemoStyle.metadata).foregroundStyle(.secondary)
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("모호한 내용 자동 해석").font(.headline)
                Spacer()
                Toggle("모호한 내용 자동 해석", isOn: $settings.autoInterpret)
                    .labelsHidden().toggleStyle(.switch).controlSize(.small)
            }
            Text("메모 내용이 모호하면 보충 질문을 받습니다. 이 설정을 켜면 AI가 메모 속 근거로 해석합니다.")
                .font(.callout).foregroundStyle(.secondary)
        }
        .settingsPanel()
    }

    @ViewBuilder private var serverPage: some View {
        let servers = settings.connectionRoutes.filter { $0.provider.usesServerAddress }
        VStack(alignment: .leading, spacing: 12) {
            Text("서버 추가").font(.headline)
            Text("이 Mac의 로컬 모델이나 OpenAI 호환 서버를 연결하세요.")
                .font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("로컬 LLM 연결…") { sheet = .addServer(.local) }
                Button("OpenAI 호환 서버 추가…") { sheet = .addServer(.custom) }
            }
        }
        .settingsPanel()
        if !servers.isEmpty {
            VStack(alignment: .leading, spacing: 12) {
                Text("등록된 서버").font(.headline)
                ForEach(servers, id: \.self) { route in
                    Divider()
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(route.connectionTitle)
                            Text(route.endpoint).font(.caption).foregroundStyle(.secondary)
                                .lineLimit(1).truncationMode(.middle).help(route.endpoint)
                        }
                        Spacer()
                        Button("모델 목록") { sheet = .provider(route, .models) }
                        Button(settings.isConnected(route) ? "관리…" : "연결…") { sheet = .provider(route, .connection) }
                    }
                }
            }
            .settingsPanel()
        }
    }
}

private extension View {
    func settingsPanel() -> some View {
        padding(16).frame(maxWidth: .infinity, alignment: .leading).notebookCard()
    }
}

@MainActor
private struct RoleModelRow: View {
    @ObservedObject var settings: ModelSettings
    let role: ModelRole
    @State private var choosing = false

    private var detail: String {
        role == .review ? AISetupPresentation.reviewUsage(in: settings) : role.dataUsage
    }

    private var selectionTitle: String {
        settings.isConfigured(role) ? settings.route(role).selectionTitle(in: settings) : "모델 선택…"
    }

    var body: some View {
        let enabled = role != .review || settings.usesReviewer
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .center) {
                Text(role.taskTitle).font(.headline)
                Spacer()
                Text(AISetupPresentation.status(role, in: settings)).font(MemoStyle.metadata).foregroundStyle(.secondary)
                if role == .review {
                    Toggle("답변 근거 검토 사용", isOn: $settings.usesReviewer)
                        .labelsHidden().toggleStyle(.switch).controlSize(.small)
                }
            }
            Text(detail).font(MemoStyle.metadata).foregroundStyle(.secondary)
            if enabled {
                if settings.isConfigured(role) {
                    AIRouteSummary(settings: settings, role: role)
                } else {
                    Text(AISetupPresentation.nextStep(role, in: settings))
                        .font(MemoStyle.metadata).foregroundStyle(.secondary)
                }
            }
            if enabled && !settings.connectedRoutes(for: role).isEmpty {
                let label = selectionTitle
                Button { choosing = true } label: {
                    HStack(spacing: 5) {
                        Text(settings.isConfigured(role) ? "모델 변경…" : label)
                        Image(systemName: "chevron.up.chevron.down").font(.caption2)
                    }
                }
                .accessibilityLabel("\(role.taskTitle) 모델 선택, \(label)")
                .accessibilityIdentifier("ai.choose.\(role.rawValue)")
                .help(label)
                .popover(isPresented: $choosing) {
                    RoleModelPicker(settings: settings, role: role) { route in
                        settings.configure(role, route: route)
                        choosing = false
                    }
                }
            }
        }
    }
}

@MainActor
private struct RoleModelPicker: View {
    @ObservedObject var settings: ModelSettings
    let role: ModelRole
    let choose: (ModelRoute) -> Void
    @State private var query = ""

    var body: some View {
        let connections = settings.connectedRoutes(for: role)
        let selected = settings.route(role)
        VStack(alignment: .leading, spacing: 8) {
            Text("\(role.taskTitle) 모델 선택").font(.headline)
            Text(role.dataUsage).font(.callout).foregroundStyle(.secondary)
            if connections.isEmpty {
                Text("‘AI 연결’에서 사용할 서비스를 먼저 연결하세요.").foregroundStyle(.secondary)
            } else {
                TextField("공급자 또는 모델 검색", text: $query).textFieldStyle(.roundedBorder)
                let matches = connections.map { route in
                    let choices = settings.modelChoices(for: route).filter {
                        query.isEmpty || "\(route.connectionTitle) \(route.endpoint) \(route.modelLabel($0, in: settings))".localizedCaseInsensitiveContains(query)
                    }.map { model in
                        var choice = route
                        choice.model = model
                        return choice
                    }
                    return (route: route, choices: choices)
                }.filter { !$0.choices.isEmpty }
                if matches.isEmpty {
                    Text(query.isEmpty ? "공급자 화면에서 모델 목록을 새로고침해 주세요." : "일치하는 모델이 없습니다.")
                        .foregroundStyle(.secondary)
                } else {
                    ScrollView {
                        LazyVStack(alignment: .leading, spacing: 4) {
                            ForEach(matches, id: \.route) { group in
                                Text(group.route.provider.usesServerAddress ? group.route.endpoint : group.route.connectionTitle)
                                    .font(.caption.weight(.semibold)).foregroundStyle(.secondary)
                                    .padding(.top, 6)
                                // A model ID can occur on multiple servers. Keep the
                                // row identity and action tied to the complete route.
                                ForEach(group.choices, id: \.self) { choice in
                                    Button { choose(choice) } label: {
                                        HStack {
                                            Text(choice.modelLabel(choice.modelID, in: settings))
                                            Spacer()
                                            if choice.account == selected.account && choice.modelID == selected.modelID {
                                                Image(systemName: "checkmark").accessibilityLabel("선택됨")
                                            }
                                        }
                                        .padding(.vertical, 3).contentShape(Rectangle())
                                    }
                                    .buttonStyle(.plain)
                                    .id(choice)
                                    .focusable()
                                    .onKeyPress(keys: [.space, .return]) { _ in
                                        choose(choice)
                                        return .handled
                                    }
                                    .accessibilityIdentifier("ai.model.\(choice.account ?? choice.provider.rawValue).\(choice.modelID)")
                                }
                            }
                        }
                    }
                    .frame(height: 215)
                }
            }
        }
        .padding(14).frame(width: 350, alignment: .leading)
    }
}

@MainActor
private struct AddServerSheet: View {
    @ObservedObject var settings: ModelSettings
    let provider: ModelProvider
    @Environment(\.dismiss) private var dismiss
    @State private var address: String
    @State private var server: ModelRoute?

    private static let ollama = "http://localhost:11434/v1"
    private static let lmStudio = "http://localhost:1234/v1"

    init(settings: ModelSettings, provider: ModelProvider) {
        self.settings = settings
        self.provider = provider
        _address = State(initialValue: provider == .local ? Self.ollama : "")
    }

    var body: some View {
        if let server {
            ProviderDetails(settings: settings, route: server, initialTab: .connection)
        } else {
            let local = provider == .local
            let route = ModelRoute(provider: provider, model: "", endpoint: address.trimmingCharacters(in: .whitespacesAndNewlines))
            VStack(alignment: .leading, spacing: 12) {
                Text(local ? "로컬 LLM 연결" : "OpenAI 호환 서버 추가").font(.headline)
                if local {
                    Text("이 Mac에서 모델과 로컬 서버를 실행한 뒤 서버 주소를 확인하세요.")
                    HStack {
                        Text("기본 주소").foregroundStyle(.secondary)
                        Button("Ollama") { address = Self.ollama }
                        Button("LM Studio") { address = Self.lmStudio }
                    }
                } else {
                    Text("채팅 요청을 받는 전체 HTTPS 주소를 입력하세요.")
                }
                TextField(local ? Self.ollama : "https://host/v1/chat/completions", text: $address)
                    .textFieldStyle(.roundedBorder).accessibilityLabel("서버 요청 주소")
                HStack {
                    Spacer()
                    Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                    Button("다음") { server = route }.keyboardShortcut(.defaultAction)
                        .disabled(route.customURL == nil)
                }
            }
            .padding(20).frame(width: 440)
        }
    }
}

@MainActor
private struct ProviderDetails: View {
    @ObservedObject var settings: ModelSettings
    let route: ModelRoute
    let embedded: Bool
    @Environment(\.dismiss) private var dismiss
    @State private var tab: ProviderTab
    @State private var draftKey = ""
    @State private var testModel: String
    @State private var replacing = false
    @State private var confirmingDeletion = false
    @State private var work: Task<Void, Never>?
    @State private var progress = ""
    @State private var message = ""
    @State private var failed = false
    @State private var lastOperation: ProviderOperation?

    init(settings: ModelSettings, route: ModelRoute, initialTab: ProviderTab, embedded: Bool = false) {
        self.settings = settings
        self.route = route
        self.embedded = embedded
        _tab = State(initialValue: initialTab)
        let assigned = settings.activeRoles(for: route).map(settings.route).first(where: \.valid)
        let choices = settings.modelChoices(for: route)
        let initial = choices.contains(route.provider.initialModel) ? route.provider.initialModel : choices.first ?? ""
        _testModel = State(initialValue: assigned?.modelID ?? initial)
    }

    private var isLocal: Bool { route.provider == .local }
    private var editingKey: Bool { route.provider.usesAPIKey && (!settings.hasKey(route) || replacing) }
    private var candidate: String? {
        draftKey.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : draftKey
    }
    private var testRoute: ModelRoute {
        var selected = route
        selected.model = testModel
        return selected
    }
    private var canRefresh: Bool {
        route.provider == .laya || route.provider.usesServerAddress || candidate != nil || settings.hasKey(route)
    }

    private var panel: some View {
        VStack(alignment: .leading, spacing: 14) {
            if !embedded { Text(route.connectionTitle).font(.title2.weight(.semibold)) }
            if route.provider.usesServerAddress {
                Text(route.endpoint).font(MemoStyle.metadata).foregroundStyle(.secondary).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Picker("공급자 설정", selection: $tab) {
                Text("연결").tag(ProviderTab.connection)
                Text("모델 목록").tag(ProviderTab.models)
            }
            .pickerStyle(.segmented).labelsHidden().disabled(work != nil)
            if tab == .connection { connectionPane } else { catalogPane }
        }
    }

    private var feedbackPanel: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !message.isEmpty {
                Label(message, systemImage: failed ? "exclamationmark.circle" : "checkmark.circle")
                    .font(.callout).foregroundStyle(failed ? Color.red : Color.secondary)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                if failed && work == nil {
                    Button("다시 시도") { retry() }.accessibilityIdentifier("ai.provider.retry")
                }
            }
            if !embedded || work != nil {
                Divider()
                HStack {
                    if work != nil {
                        ProgressView().controlSize(.small)
                        Text(progress).font(.callout)
                        Button("중단") { stopWork() }.accessibilityIdentifier("ai.provider.stop")
                    }
                    Spacer()
                    if !embedded {
                        Button("닫기") { stopWork(); dismiss() }.keyboardShortcut(.cancelAction)
                    }
                }
            }
        }
    }

    var body: some View {
        Group {
            if embedded { VStack(alignment: .leading, spacing: 14) { panel; feedbackPanel }.settingsPanel() }
            else {
                VStack(spacing: 0) {
                    ScrollView { panel.padding(20) }
                    Divider()
                    feedbackPanel.padding(.horizontal, 20).padding(.vertical, 12)
                }.frame(width: 500, height: 480)
            }
        }
        .onAppear { if (tab == .models && canRefresh) || (isLocal && testModel.isEmpty) { refreshModels() } }
        .onChange(of: tab) { _, newTab in
            message = ""
            if newTab == .models && canRefresh { refreshModels() }
        }
        .onDisappear {
            stopWork()
            if let account = route.account { settings.discardCatalogPreview(for: account) }
        }
        .onChange(of: settings.isConnected(route)) { _, connected in
            if !connected { stopWork(connectionEnded: true) }
        }
        .confirmationDialog(isLocal ? "로컬 서버 연결을 해제할까요?" : "저장한 API 키를 삭제할까요?", isPresented: $confirmingDeletion) {
            Button(isLocal ? "연결 해제" : "키 삭제", role: .destructive) {
                do {
                    if isLocal { settings.disconnectLocal(route) } else { try settings.deleteKey(for: route) }
                    if embedded { draftKey = ""; replacing = false; message = "" }
                    else { dismiss() }
                }
                catch { failed = true; message = error.localizedDescription }
            }
        } message: {
            Text("이 공급자를 사용하는 모든 용도에 적용됩니다.")
        }
    }

    @ViewBuilder private var connectionPane: some View {
        VStack(alignment: .leading, spacing: 12) {
            if isLocal {
                if settings.isConnected(route) {
                    HStack {
                        Label("서버 등록됨", systemImage: "desktopcomputer")
                        Spacer()
                        Button("연결 해제…", role: .destructive) { confirmingDeletion = true }
                    }
                }
            } else if editingKey {
                LabeledContent("API 키") {
                    SecureField(replacing ? "새 API 키 입력" : "API 키 입력", text: Binding(
                        get: { draftKey },
                        set: { value in
                            draftKey = value
                            message = ""
                            if let account = route.account { settings.discardCatalogPreview(for: account) }
                        }))
                        .textFieldStyle(.roundedBorder)
                }
            } else {
                HStack {
                    Label("키 등록됨", systemImage: "key")
                    Spacer()
                    Button("키 교체…") { replacing = true; message = "" }
                    Button("키 삭제…", role: .destructive) { confirmingDeletion = true }
                }
            }
            if settings.isConnected(route) {
                Text("등록된 연결 정보입니다. 현재 응답 여부는 아래 테스트에서 확인하세요.")
                    .font(MemoStyle.metadata).foregroundStyle(.secondary)
            }
            if route.provider == .laya {
                Text("키 확인은 Laya의 계정 사용량을 조회합니다.")
                    .font(.callout).foregroundStyle(.secondary)
            } else {
                testModelPicker
                Text(isLocal ? "선택한 모델에 예시 요청을 보내 응답을 확인합니다." : "연결 확인은 선택한 모델에 예시 요청 한 건을 보냅니다. 공급자 요금이 적용될 수 있습니다.")
                    .font(.callout).foregroundStyle(.secondary)
                Text("테스트 모델을 바꿔도 이미 지정한 업무 모델은 유지됩니다.")
                    .font(MemoStyle.metadata).foregroundStyle(.secondary)
            }
            if !settings.isConnected(route) {
                let assigned = settings.activeRoles(for: route)
                if !assigned.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("연결하면 이 서비스에서 처리할 업무").font(.callout.weight(.semibold))
                        ForEach(assigned, id: \.self) { role in
                            Text("\(role.taskTitle) · \(role.dataUsage)").font(.callout)
                        }
                    }
                }
            }
            HStack {
                if editingKey {
                    Text("검증한 키는 macOS 키체인에 저장합니다.").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button(verifyButtonTitle) { verify() }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
                    .accessibilityIdentifier("ai.provider.verify")
                    .disabled((route.provider != .laya && !testRoute.valid) || (editingKey && candidate == nil))
            }
            if route.provider == .laya && !editingKey {
                Divider()
                testModelPicker
                Text("판단 테스트는 예시 문장 한 건을 보내며 Laya 사용량에 반영될 수 있습니다.")
                    .font(.callout).foregroundStyle(.secondary)
                Button("판단 모델 테스트") {
                    lastOperation = .judge
                    let selected = testRoute
                    run("판단 모델 테스트 중…") {
                        try await settings.testLayaModel(selected)
                        return "\(selected.modelID) 모델의 판단 응답을 확인했습니다."
                    }
                }
                .disabled(!testRoute.valid)
            }
        }
        .disabled(work != nil)
        .onChange(of: testModel) { _, _ in message = "" }
        if !settings.activeRoles(for: route).isEmpty {
            Divider()
            Text("이 연결을 사용하는 업무").font(.headline)
            ForEach(settings.activeRoles(for: route), id: \.self) { role in
                VStack(alignment: .leading, spacing: 3) {
                    Text(role.taskTitle).font(MemoStyle.metadata).foregroundStyle(.secondary)
                    Text(settings.route(role).modelID).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }

    private var verifyButtonTitle: String {
        if route.provider == .laya { return editingKey ? "키 확인 후 저장" : "키 다시 확인" }
        if isLocal { return "서버 연결 확인" }
        return editingKey ? "연결 확인 후 저장" : "연결 확인"
    }

    private var testModelPicker: some View {
        LabeledContent("테스트 모델") {
            let choices = settings.modelChoices(for: route)
            HStack(spacing: 4) {
                TextField("모델 ID", text: $testModel).textFieldStyle(.roundedBorder)
                if !choices.isEmpty {
                    Menu {
                        ForEach(choices, id: \.self) { model in Button(model) { testModel = model } }
                    } label: { Image(systemName: "list.bullet") }
                    .fixedSize().accessibilityLabel("테스트 모델 선택")
                }
            }
        }
    }

    @ViewBuilder private var catalogPane: some View {
        let models = settings.catalogModels(for: route)
        HStack {
            Text(settings.hasFetchedCatalog(for: route) ? "공급자 목록 · \(models.count)개" : "기본 목록 · \(models.count)개")
                .font(.headline)
            Spacer()
            Button { refreshModels() } label: { Label("새로고침", systemImage: "arrow.clockwise") }
                .disabled(work != nil || !canRefresh)
                .accessibilityIdentifier("ai.provider.refresh")
        }
        if route.provider == .laya && !settings.hasKey(route) {
            Text("공개 목록은 키 없이 볼 수 있습니다. 판단을 실행하려면 API 키를 연결하세요.")
                .font(.callout).foregroundStyle(.secondary)
        } else if !canRefresh {
            Text("공급자 목록을 조회하려면 ‘연결’에서 API 키를 입력하세요.")
                .font(.callout).foregroundStyle(.secondary)
        }
        if models.isEmpty {
            Text("표시할 모델이 없습니다. ‘연결’에서 모델 ID를 직접 입력할 수 있습니다.")
                .foregroundStyle(.secondary)
        } else {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 6) {
                    ForEach(models, id: \.self) { model in Text(model).textSelection(.enabled) }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: min(CGFloat(models.count) * 24, 190))
        }
    }

    private func refreshModels() {
        lastOperation = .models
        let key = candidate
        run("모델 목록 조회 중…") {
            let count = try await settings.loadModels(for: route, candidate: key)
            try Task.checkCancellation()
            if isLocal && testModel.isEmpty { testModel = settings.catalogModels(for: route).first ?? "" }
            return "모델 목록 \(count)개를 받았습니다. 업무별 설정에서 사용할 모델을 선택하세요."
        }
    }

    private func verify() {
        lastOperation = .verify
        let selected = testRoute
        let key = editingKey ? candidate : nil
        run("연결 확인 중…") {
            if isLocal {
                try await settings.connectLocal(selected)
                return "\(selected.modelID) 응답을 확인했습니다. 업무별 설정에서 선택할 수 있습니다."
            }
            try await settings.verifyKey(key, for: selected)
            try Task.checkCancellation()
            replacing = false
            draftKey = ""
            if selected.provider == .laya {
                return key == nil ? "Laya API 키를 확인했습니다." : "Laya API 키를 확인하고 저장했습니다."
            }
            return key == nil ? "예시 응답 성공 · \(selected.modelID). 업무 지정은 유지했습니다." : "예시 응답 성공 · \(selected.modelID). 키를 저장했습니다. 업무별 설정에서 모델을 확인하세요."
        }
    }

    private func run(_ progressLabel: String, _ action: @escaping @MainActor () async throws -> String) {
        guard work == nil else { return }
        progress = progressLabel
        message = ""
        work = Task {
            defer { if !Task.isCancelled { work = nil } }
            do {
                try Task.checkCancellation()
                let result = try await action()
                guard !Task.isCancelled else { return }
                failed = false
                message = result
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                failed = true
                if isLocal, case ModelServiceError.network = error {
                    message = "로컬 서버에 연결할 수 없습니다. 서버 실행 상태와 주소를 확인하세요."
                } else if isLocal, case ModelServiceError.noModels = error {
                    message = "모델 목록을 받지 못했습니다. 서버에 채팅 모델을 준비하거나 모델 ID를 직접 입력하세요."
                } else {
                    message = AISetupPresentation.failure(error, operation: lastOperation == .models ? "모델 목록 조회" : "예시 응답 확인")
                }
            }
        }
    }

    private func stopWork(connectionEnded: Bool = false) {
        let interrupted = work != nil
        work?.cancel()
        work = nil
        if interrupted {
            failed = false
            message = connectionEnded
                ? "연결이 해제되어 요청을 종료했습니다. 저장된 업무 설정은 유지했습니다. 연결 정보를 확인하고 다시 연결하세요."
                : "요청을 중단했습니다. 저장된 업무 설정은 유지했습니다. 다시 시도할 수 있습니다."
        }
    }

    private func retry() {
        switch lastOperation {
        case .models: refreshModels()
        case .verify: verify()
        case .judge:
            let selected = testRoute
            run("판단 모델 테스트 중…") {
                try await settings.testLayaModel(selected)
                return "\(selected.modelID) 모델의 판단 응답을 확인했습니다."
            }
        case nil: break
        }
    }
}
