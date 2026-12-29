import SwiftUI

@main
struct AozoraOCRApp: App {
    @NSApplicationDelegateAdaptor(InferenceApplicationDelegate.self) private var applicationDelegate
    @StateObject private var model: ProjectViewModel
    @StateObject private var textDisplay: OCRTextDisplaySettings
    init() {
        let instance = ProjectViewModel()
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-ui-testing-review-fixture") {
            ReviewUITestFixture.install(on: instance)
        }
        #endif
        _model = StateObject(wrappedValue: instance)
        var displayDefaults = UserDefaults.standard
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("-ui-testing-runtime-isolated") {
            displayDefaults = UserDefaults(suiteName: "AozoraOCR.FontUITests.\(ProcessInfo.processInfo.processIdentifier)")!
        }
        #endif
        _textDisplay = StateObject(wrappedValue: OCRTextDisplaySettings(defaults: displayDefaults))
    }
    var body: some Scene {
        WindowGroup {
            ContentView(model: model, textDisplay: textDisplay)
                .onOpenURL { model.open($0) }
                .onChange(of: model.project) { _, _ in model.scheduleSave() }
                .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in model.flush() }
                .onChange(of: model.project.settings.backend) { _, _ in model.inferenceBackendChanged() }
                .task { await model.observeInferenceState() }
        }
        .defaultSize(width: 1200, height: 780)
        .commands {
            CommandGroup(after: .toolbar) {
                Button("OCR文字を拡大") { textDisplay.increase() }
                    .keyboardShortcut("+", modifiers: .command).disabled(!textDisplay.canIncrease)
                Button("OCR文字を拡大（セミコロン）") { textDisplay.increase() }
                    .keyboardShortcut(";", modifiers: .command).disabled(!textDisplay.canIncrease)
                Button("OCR文字を縮小") { textDisplay.decrease() }
                    .keyboardShortcut("-", modifiers: .command).disabled(!textDisplay.canDecrease)
                Button("OCR文字サイズを標準に戻す") { textDisplay.reset() }
                    .keyboardShortcut("0", modifiers: .command)
            }
            CommandMenu("校正") {
                Button("前の要確認ページ") { model.navigateReview(.previous) }
                    .keyboardShortcut(.leftArrow, modifiers: [.option, .command])
                    .disabled(!model.canNavigateReview(.previous))
                Button("次の要確認ページ") { model.navigateReview(.next) }
                    .keyboardShortcut(.rightArrow, modifiers: [.option, .command])
                    .disabled(!model.canNavigateReview(.next))
                Divider()
                Button("確認済みにする") { model.confirmSelected() }.disabled(!model.canConfirmSelected)
            }
            CommandGroup(replacing: .newItem) {
                Button("新規プロジェクト") { model.newProject() }.keyboardShortcut("n")
                Button("プロジェクトを開く…") { model.openPanel() }.keyboardShortcut("o")
                Button("名前を付けて保存…") { model.saveAs() }.keyboardShortcut("s", modifiers: [.command, .shift])
                Button("保存") { if model.packageURL == nil { model.saveAs() } else { model.flush() } }.keyboardShortcut("s")
            }
        }
    }
}

@MainActor
final class InferenceApplicationDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        Task {
            await LocalInferenceEngine.shared.stop()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }
}
