import SwiftUI

struct RuntimeUpdateView: View {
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
            if let latest = model.cache.release {
                Text("GitHubの正式最新版: \(latest.tag_name)")
                Text(model.confirmedThisSession ? latest.comparison(to: "b13743").rawValue : "前回成功時の情報です。最新版は再確認してください。")
            } else { Text("最新版は未確認です。") }
            if let date = model.cache.checkedAt { Text("確認成功: \(date.formatted())").font(.caption) }
            if let error = model.checkError { Text(error).foregroundStyle(.red).textSelection(.enabled).accessibilityIdentifier("runtime.check.error") }
            Text("確認操作ではランタイムを変更しません。").font(.caption).foregroundStyle(.secondary)
        }
        .task { await model.restoreCache() }
    }
}
