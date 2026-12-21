import SwiftUI

@main
@MainActor
struct MyKGApp: App {
    @StateObject private var settings: ModelSettings
    @StateObject private var workspace: Workspace
    @Environment(\.openWindow) private var openWindow
    @State private var menuRequest: MemoWindowRequest?

    init() {
        let models = ModelSettings()
        _settings = StateObject(wrappedValue: models)
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        let userLibrary = support.appendingPathComponent("MyKG", isDirectory: true)
        _workspace = StateObject(wrappedValue: Workspace(models: models, directory: userLibrary))
    }

    var body: some Scene {
        Window("지식노트", id: "library") {
            WorkspaceView(workspace: workspace, settings: settings, menuRequest: menuRequest)
                .frame(minWidth: 820, minHeight: 560)
        }
        .defaultSize(width: 1060, height: 740)
        .commands {
            SidebarCommands()
            CommandGroup(replacing: .newItem) {
                Button("새 메모") {
                    menuRequest = MemoWindowRequest(action: .compose)
                    openWindow(id: "library")
                }.keyboardShortcut("n")
            }
            CommandGroup(after: .textEditing) {
                Button("보관함에서 메모 찾기…") {
                    menuRequest = MemoWindowRequest(action: .find)
                    openWindow(id: "library")
                }.keyboardShortcut("f")
            }
        }
        Settings {
            SettingsView(settings: settings)
                .frame(width: 752, height: 520)
        }
    }
}
