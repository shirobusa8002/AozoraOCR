import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: ProjectViewModel
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        VStack(alignment: .leading) {
            ScrollView {
            Form {
                TextField("書名", text: $model.project.title)
                TextField("著者", text: $model.project.author)
                Picker("推論方式", selection: $model.project.settings.backend) {
                    ForEach(InferenceBackend.allCases, id: \.self) { backend in Text(backend.title).tag(backend) }
                }
                .accessibilityIdentifier("inference.backend")
                if model.project.settings.backend == .embedded {
                    LabeledContent("モデル本体") {
                        Text(model.localModels.modelPath.isEmpty ? "未指定" : URL(fileURLWithPath: model.localModels.modelPath).lastPathComponent)
                            .lineLimit(2).help(model.localModels.modelPath)
                        Button("選択…") { model.selectLocalModel(projector: false) }
                    }
                    LabeledContent("画像認識用") {
                        Text(model.localModels.projectorPath.isEmpty ? "未指定" : URL(fileURLWithPath: model.localModels.projectorPath).lastPathComponent)
                            .lineLimit(2).help(model.localModels.projectorPath)
                        Button("選択…") { model.selectLocalModel(projector: true) }
                    }
                    Text(model.modelFileStatus).font(.caption).foregroundStyle(.secondary)
                    HStack {
                        Button("モデルを読み込む") { model.checkConnection() }
                        Button("モデルを解放") { model.releaseLocalModel() }
                        Text(model.engineState.rawValue).accessibilityIdentifier("inference.state")
                    }
                } else {
                    TextField("ローカルサーバーURL", text: $model.project.settings.endpoint).accessibilityIdentifier("inference.endpoint")
                    TextField("モデルID", text: $model.project.settings.model)
                    HStack { Button("接続確認") { model.checkConnection() }; Text(model.connection) }
                }
                RuntimeUpdateView(projectModel: model)
                TextField("最大トークン", value: $model.project.settings.maxTokens, format: .number)
                TextField("画像の最大長辺", value: $model.project.settings.maxImageDimension, format: .number)
                TextField("タイムアウト（秒）", value: $model.project.settings.timeout, format: .number)
                TextField("再試行回数", value: $model.project.settings.retries, format: .number)
                Button("画像フォルダを再指定…") { model.relinkFolder() }
            }.disabled(model.isBusy)
            }.frame(maxHeight: 620)
            HStack {
                if model.isLoadingModel || model.isManagingRuntime { ProgressView().controlSize(.small); Button("処理をキャンセル") { model.cancel() } }
                Spacer(); Button("閉じる") { dismiss() }.keyboardShortcut(.defaultAction) }
        }.padding().frame(width: 640)
    }
}

struct SearchView: View {
    @ObservedObject var model: ProjectViewModel
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var replacement = ""
    var matches: Int { guard !query.isEmpty else { return 0 }; return model.project.pages.reduce(0) { $0 + ($1.result?.blocks.reduce(0) { $0 + $1.text.components(separatedBy: query).count - 1 } ?? 0) } }
    var body: some View {
        VStack(alignment: .leading) {
            TextField("検索", text: $query); TextField("置換", text: $replacement)
            Text("\(matches) 件")
            if !query.isEmpty {
                List(model.project.pages.filter { $0.result?.blocks.contains(where: { $0.text.contains(query) }) == true }) { page in
                    Button(page.sourceURL.lastPathComponent) { model.filter = .all; model.selectedID = page.id; dismiss() }
                }.frame(height: 150)
            }
            HStack {
                Button("すべて置換") {
                    for i in model.project.pages.indices {
                        guard var result = model.project.pages[i].result else { continue }
                        var changed = false
                        for j in result.blocks.indices where result.blocks[j].text.contains(query) {
                            result.blocks[j].text = result.blocks[j].text.replacingOccurrences(of: query, with: replacement); changed = true
                        }
                        if changed { model.project.pages[i].result = result; model.project.pages[i].isProofread = true }
                    }
                }.disabled(query.isEmpty || model.isBusy)
                Spacer(); Button("閉じる") { dismiss() }
            }
        }.padding().frame(width: 420)
    }
}
