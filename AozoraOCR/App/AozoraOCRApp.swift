import SwiftUI

@main
struct AozoraOCRApp: App {
    @StateObject private var model = ProjectViewModel()
    var body: some Scene {
        WindowGroup {
            ContentView(model: model)
                .onOpenURL { model.open($0) }
                .onChange(of: model.project) { _, _ in model.scheduleSave() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in model.flush() }
                .task { model.checkConnection() }
        }
        .defaultSize(width: 1200, height: 780)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("新規プロジェクト") { model.newProject() }.keyboardShortcut("n")
                Button("プロジェクトを開く…") { model.openPanel() }.keyboardShortcut("o")
                Button("名前を付けて保存…") { model.saveAs() }.keyboardShortcut("s", modifiers: [.command, .shift])
                Button("保存") { if model.packageURL == nil { model.saveAs() } else { model.flush() } }.keyboardShortcut("s")
            }
        }
    }
}
