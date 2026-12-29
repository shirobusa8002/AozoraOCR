import SwiftUI

struct RuntimeUpdateView: View {
    @ObservedObject var projectModel: ProjectViewModel
    @StateObject private var model = RuntimeUpdateViewModel()
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text("推論ランタイムの更新").font(.headline)
                Spacer()
                Button("最新版を確認") { Task { await model.check() } }
                    .disabled(model.isChecking).accessibilityIdentifier("runtime.check")
                if model.isChecking { ProgressView().controlSize(.small) }
            }
            if let runtime = model.currentRuntime {
                Text("使用中: \(runtime.displayVersion)（\(runtime.origin.rawValue)）").accessibilityIdentifier("runtime.current")
                Text("コミット: \(runtime.commit)").font(.caption).textSelection(.enabled)
                if let manifest = runtime.manifest {
                    Text("対象: \(manifest.architectures.joined(separator: ", ")) / macOS \(manifest.minimumMacOS)以降").font(.caption)
                    Text("ビルド: \(manifest.builtAt) / macOS \(manifest.buildOS)").font(.caption)
                } else { Text("旧形式のリビジョン情報です。ビルド詳細は記録されていません。").font(.caption) }
            } else { Text("使用中のランタイム情報を読み取れません。").foregroundStyle(.red) }
            Picker("検証・切り替え対象", selection: $model.chosenRuntimeID) {
                Text("同梱版（復旧用）").tag("__bundled__")
                ForEach(model.installed) { entry in
                    Text(entry.descriptor?.displayVersion ?? "\(entry.id)（破損・利用不可）").tag(entry.id)
                }
            }.accessibilityIdentifier("runtime.candidate")
            HStack {
                Button("追加ランタイムを登録…") { model.register(project: projectModel) }
                Button("回帰テストを実行") { model.validate(project: projectModel) }
                    .disabled(model.chosenRuntime == nil).accessibilityIdentifier("runtime.validate")
            }
            HStack {
                Button("この版を使用") { model.activate(project: projectModel) }.disabled(!model.canActivate || model.isInspectingValidation)
                    .accessibilityIdentifier("runtime.activate")
                Button("以前の版に戻す") { model.activate(project: projectModel, rollback: true) }.disabled(!model.hasPrevious)
                Button("同梱版へ復旧") { model.activate(project: projectModel, bundled: true) }
            }
            if let message = model.operationMessage { Text(message).font(.caption).textSelection(.enabled).accessibilityIdentifier("runtime.operation") }
            if !model.regressionProgress.isEmpty { Text(model.regressionProgress).font(.caption) }
            HStack {
                Text("選択候補のファイル・環境の検証状態: \(model.validationStatus.rawValue)").accessibilityIdentifier("runtime.validation")
                Button("検証状態を照合") { Task { await model.inspectValidation(config: projectModel.localModels, settings: projectModel.project.settings) } }
                    .disabled(model.isInspectingValidation)
                if model.isInspectingValidation { ProgressView().controlSize(.small) }
            }
            if let details = model.validationDetails { Text(details).font(.caption) }
            Text("同梱b13743の過去の検証範囲: Apple M5・24GB、UD-IQ2_MとBF16 mmproj（2026-12-29）。Intelの実モデル動作は未評価です。")
                .font(.caption).foregroundStyle(.secondary)
            if let latest = model.cache.release {
                Text("GitHubの正式最新版: \(latest.tag_name)（公開情報のみ・実行ファイルは未検証）")
                Text(model.confirmedThisSession ? latest.comparison(to: model.currentRuntime?.tag).rawValue : "前回成功時の情報です。最新版は再確認してください。")
                Text("公開: \(latest.published_at.formatted())").font(.caption)
                DisclosureGroup("最新版の変更履歴") {
                    ScrollView {
                        Text(verbatim: latest.body?.isEmpty == false ? latest.body! : "変更履歴はありません。")
                            .font(.caption).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 120)
                    Text("表示は最新1件の変更履歴です。間のリリースは一覧で確認してください。").font(.caption)
                    HStack { Link("公式リリース", destination: latest.html_url); Link("リリース一覧", destination: GitHubReleaseService.releasesURL) }
                }
            } else { Text("最新版は未確認です。") }
            if let date = model.cache.checkedAt { Text("確認成功: \(date.formatted())").font(.caption) }
            if let error = model.checkError { Text(error).foregroundStyle(.red).textSelection(.enabled).accessibilityIdentifier("runtime.check.error") }
            Text("確認操作ではランタイムを変更しません。").font(.caption).foregroundStyle(.secondary)
        }
        .task { await model.restoreCache() }
        .onChange(of: model.chosenRuntimeID) { _, _ in model.invalidateValidation() }
        .onChange(of: projectModel.project.settings) { _, _ in model.invalidateValidation() }
        .onChange(of: projectModel.localModels) { _, _ in model.invalidateValidation() }
    }
}
