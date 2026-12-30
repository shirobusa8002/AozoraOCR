import AppKit
import SwiftUI

struct IllustrationEditor: View {
    @ObservedObject var model: ProjectViewModel
    let page: OCRPage
    @State private var expanded = true
    var body: some View {
        DisclosureGroup("挿絵（\(page.illustrations.count)件）", isExpanded: $expanded) {
            VStack(alignment: .leading) {
                Button("ページ全体を挿絵に登録") { model.addIllustration() }
                    .accessibilityIdentifier("illustration.add")
                Text("登録後に範囲と掲載位置を調整できます。本文・校正内容は保持されます。")
                    .font(.caption).foregroundStyle(.secondary)
                Text(page.illustrationState?.isManual == true ? "手動指定（再OCRでも保持）" : "OCRによる自動判定")
                    .font(.caption)
                ForEach(page.illustrations) { item in
                    VStack(alignment: .leading) {
                        IllustrationThumbnail(page: page, item: item)
                        TextField("説明文（任意）", text: Binding(get: { current(item).description }, set: {
                            var updated = current(item); updated.description = $0; model.updateIllustration(updated)
                        })).accessibilityIdentifier("illustration.description")
                        Picker("掲載位置", selection: Binding(get: { min(current(item).beforeBlock, page.result?.blocks.count ?? 0) }, set: {
                            var updated = current(item); updated.beforeBlock = $0; model.updateIllustration(updated)
                        })) {
                            Text("本文の先頭").tag(0)
                            ForEach(1..<max(1, (page.result?.blocks.count ?? 0) + 1), id: \.self) { boundary in
                                Text("本文ブロック \(boundary) の後").tag(boundary)
                            }
                        }.accessibilityIdentifier("illustration.position")
                        Text("範囲（登録時のOCR画像に対する0〜1座標）").font(.caption)
                        coordinate("左", item: item, key: \.origin.x)
                        coordinate("上", item: item, key: \.origin.y)
                        coordinate("幅", item: item, key: \.size.width)
                        coordinate("高さ", item: item, key: \.size.height)
                        HStack {
                            Button("↑") { model.moveIllustration(item.id, by: -1) }.help("同じ掲載位置の挿絵を前へ")
                            Button("↓") { model.moveIllustration(item.id, by: 1) }.help("同じ掲載位置の挿絵を後へ")
                            Spacer()
                            Button("挿絵指定を解除") { model.removeIllustration(item.id) }
                                .accessibilityIdentifier("illustration.remove")
                        }
                        Divider()
                    }
                }
            }
        }.disabled(model.isBusy).accessibilityIdentifier("illustration.editor")
    }
    private func current(_ item: Illustration) -> Illustration {
        model.project.pages.first(where: { $0.id == page.id })?.illustrations.first(where: { $0.id == item.id }) ?? item
    }
    private func coordinate(_ title: String, item: Illustration, key: WritableKeyPath<CGRect, CGFloat>) -> some View {
        HStack {
            Text(title).frame(width: 32)
            Slider(value: Binding(get: { Double(current(item).rect[keyPath: key]) }, set: { value in
                var updated = current(item)
                var rect = updated.rect
                rect[keyPath: key] = value
                rect.origin.x = min(rect.origin.x, 0.99); rect.origin.y = min(rect.origin.y, 0.99)
                rect.size.width = min(max(0.01, rect.width), 1 - rect.minX)
                rect.size.height = min(max(0.01, rect.height), 1 - rect.minY)
                updated.rect = rect
                model.updateIllustration(updated)
            }), in: 0...1)
            Text(String(format: "%.2f", Double(current(item).rect[keyPath: key]))).monospacedDigit().frame(width: 36)
        }.font(.caption)
    }
}

struct IllustrationThumbnail: View {
    let page: OCRPage
    let item: Illustration
    @State private var image: NSImage?
    @State private var failed = false
    var body: some View {
        VStack(alignment: .leading) {
            if let image {
                Image(nsImage: image).resizable().scaledToFit().frame(maxWidth: .infinity, maxHeight: 320)
                    .accessibilityLabel(item.description.isEmpty ? "挿絵" : item.description)
                    .accessibilityIdentifier("illustration.image")
            } else if failed { Label("挿絵画像を読み込めません。画像フォルダを再指定してください。", systemImage: "photo.badge.exclamationmark") }
            else { ProgressView() }
        }.task(id: ImageKey(page: page, item: item)) {
            image = nil; failed = false
            let snapshot = page, selection = item
            let result = await Task.detached(priority: .utility) {
                try? IllustrationImage.png(page: snapshot, item: selection, maxDimension: 1200).data
            }.value
            guard !Task.isCancelled else { return }
            image = result.flatMap(NSImage.init(data:)); failed = image == nil
        }
    }
    private struct ImageKey: Equatable { let page: OCRPage; let item: Illustration }
}

/// Interleave images and text using the same block boundaries as the exporter.
struct IllustratedPagePreview: View {
    let page: OCRPage
    let format: ExportFormat
    let fontSize: Double
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            ForEach(page.heldTexts + page.restoredTexts, id: \.self) { Text($0) }
            ForEach(0..<((page.result?.blocks.count ?? 0) + 1), id: \.self) { boundary in
                ForEach(page.orderedIllustrations.filter { min(max(0, $0.beforeBlock), page.result?.blocks.count ?? 0) == boundary }) { item in
                    Text(TextExporter.imageReference(item, format: format)).textSelection(.enabled)
                    IllustrationThumbnail(page: page, item: item)
                }
                if let blocks = page.result?.blocks, boundary < blocks.count {
                    Text(blockText(blocks[boundary])).textSelection(.enabled)
                }
            }
        }.font(.system(size: fontSize)).frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityIdentifier("ocr.preview.illustrated")
    }
    private func blockText(_ block: TextBlock) -> String {
        var copy = page
        copy.illustrationState = nil; copy.heldTexts = []; copy.restoredTexts = []
        copy.result = OCRResult(blocks: [block])
        return TextExporter.render(project: BookProject(pages: [copy]), format: format).trimmingCharacters(in: .newlines)
    }
}
