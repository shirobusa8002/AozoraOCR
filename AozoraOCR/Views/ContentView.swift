import AppKit
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

struct ContentView: View {
    @ObservedObject var model: ProjectViewModel
    @ObservedObject var textDisplay: OCRTextDisplaySettings
    @State private var showSettings = false
    @State private var showSearch = false
    @State private var zoom = 1.0
    @State private var preview = 0
    @State private var showIllustrations = false
    var body: some View {
        VStack(spacing: 0) {
            HSplitView {
                pageList.frame(minWidth: 190, idealWidth: 230, maxWidth: 280, maxHeight: .infinity)
                imagePane.frame(minWidth: 280, idealWidth: 450, maxHeight: .infinity)
                resultPane.frame(minWidth: 300, idealWidth: 420, maxHeight: .infinity)
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
            Divider()
            HStack {
                Text("Muse Glimmer: \(model.connection)")
                Spacer()
                if model.isReconstructing { Text(model.reconstructionProgress) }
                if let average = model.elapsedPerPage, model.isRunning { Text("残り約 \(Int(average * Double(model.remainingCount) / 60)) 分") }
                Text("\(model.completedCount) / \(model.project.pages.count) ページ")
                ProgressView(value: Double(model.completedCount), total: Double(max(1, model.project.pages.count))).frame(width: 140)
            }.font(.caption).padding(8)
        }
        .frame(minWidth: 900, minHeight: 550)
        .toolbar {
            ToolbarItemGroup {
                Button("画像を追加", systemImage: "plus") { model.addImages() }.disabled(model.isBusy).help("JPEG・PNGまたはフォルダを追加")
                Button("OCR開始", systemImage: "play.fill") { model.start() }.disabled(model.isBusy || model.project.pages.isEmpty).help("未処理のページのOCRを開始")
                Button("一時停止", systemImage: "pause.fill") { model.pause() }.disabled(!model.isRunning || model.pauseRequested).help("現在のページを終えて一時停止")
                Button("キャンセル", systemImage: "stop.fill") { model.cancel() }.disabled(!model.isRunning && !model.isLoadingModel && !model.isManagingRuntime).help("モデル読み込み、または現在のページを中断")
                Menu {
                    Button("選択ページを復元") { model.reconstructExisting(selectedOnly: true) }.disabled(model.selectedID == nil)
                    Button("未校正ページを一括復元") { model.reconstructExisting(selectedOnly: false) }
                } label: { Label("段落復元", systemImage: "text.alignleft") }.disabled(model.isBusy || model.project.pages.isEmpty).help("画像とOCR結果から段落・字下げを復元")
                Menu {
                    Button("選択ページを再判定") { model.reassessExisting(selectedOnly: true) }.disabled(model.selectedID == nil)
                    Button("未校正ページを一括再判定") { model.reassessExisting(selectedOnly: false) }
                } label: { Label("画像と柱を再判定", systemImage: "text.viewfinder") }.disabled(model.isBusy || model.project.pages.isEmpty).help("画像の種別と柱・ページ番号の根拠を再解析")
                Button("書き出し", systemImage: "square.and.arrow.up") { export() }.disabled(model.isBusy || model.project.pages.isEmpty).help("TXT・Markdownと挿絵PNGを書き出す")
                Button("検索・置換", systemImage: "magnifyingglass") { showSearch = true }.disabled(model.isBusy).help("書籍全体を検索・置換")
                Button("設定", systemImage: "gear") { showSettings = true }.disabled(model.isBusy).help("書籍とOCRの設定")
            }
        }
        .sheet(isPresented: $showSettings) { SettingsView(model: model) }
        .sheet(isPresented: $showIllustrations) {
            VStack(alignment: .leading) {
                Text("挿絵の登録・編集").font(.headline)
                if let index = model.selectedIndex {
                    ScrollView { IllustrationEditor(model: model, page: model.project.pages[index]) }
                }
                Button("閉じる") { showIllustrations = false }.keyboardShortcut(.cancelAction)
            }.padding().frame(width: 520, height: 680)
        }
        .sheet(isPresented: $showSearch) { SearchView(model: model) }
        .alert("エラー", isPresented: Binding(get: { model.error != nil }, set: { if !$0 { model.error = nil } })) {
            Button("OK") { model.error = nil }
        } message: { Text(model.error ?? "") }
        .onDrop(of: [.fileURL], isTargeted: nil) { providers in
            let collector = DropCollector()
            let group = DispatchGroup()
            for provider in providers {
                group.enter()
                _ = provider.loadObject(ofClass: URL.self) { url, _ in
                    if let url { collector.add(url) }
                    group.leave()
                }
            }
            group.notify(queue: .main) { model.importURLs(collector.urls) }
            return !providers.isEmpty
        }
    }
    private var pageList: some View {
        VStack(alignment: .leading) {
            Text("ページ一覧  \(model.project.pages.count)").font(.headline)
            Picker("絞り込み", selection: $model.filter) { ForEach(ProjectViewModel.PageFilter.allCases) { Text($0.rawValue).tag($0) } }.accessibilityIdentifier("page.filter")
            HStack {
                Text("要確認 \(model.reviewCount) 件").accessibilityIdentifier("review.count")
                Spacer()
                Button("前", systemImage: "chevron.left") { model.navigateReview(.previous) }
                    .labelStyle(.iconOnly).accessibilityLabel("前の要確認ページ").accessibilityIdentifier("review.previous")
                    .disabled(!model.canNavigateReview(.previous)).help("前の要確認ページ（⌥⌘←）。先頭から末尾へ折り返します。")
                Button("次", systemImage: "chevron.right") { model.navigateReview(.next) }
                    .labelStyle(.iconOnly).accessibilityLabel("次の要確認ページ").accessibilityIdentifier("review.next")
                    .disabled(!model.canNavigateReview(.next)).help("次の要確認ページ（⌥⌘→）。末尾から先頭へ折り返します。")
            }
            ScrollViewReader { proxy in
                List(selection: $model.selectedID) {
                    ForEach(model.filteredPages) { page in
                        HStack {
                            Thumbnail(url: page.sourceURL)
                            VStack(alignment: .leading) {
                                Text(page.sourceURL.lastPathComponent).lineLimit(1)
                                Text("\(page.side == .right ? "右" : page.side == .left ? "左" : "単")  \(status(page))").font(.caption).foregroundStyle(page.isReviewTarget ? .orange : .secondary)
                            }
                        }.tag(page.id).id(page.id).accessibilityIdentifier("page-row-\(page.order)")
                    }
                }
                .onChange(of: model.selectedID) { _, id in
                    if let id { proxy.scrollTo(id, anchor: .center) }
                }
                .onChange(of: model.filteredPages.map(\.id)) { _, _ in
                    if let id = model.selectedID { proxy.scrollTo(id, anchor: .center) }
                }
            }
            HStack {
                Button("↑") { model.moveSelected(-1) }.disabled(model.selectedIndex == nil).help("選択ページを上へ移動"); Button("↓") { model.moveSelected(1) }.disabled(model.selectedIndex == nil).help("選択ページを下へ移動")
                Button(model.selectedIndex.map { model.project.pages[$0].status == .excluded } == true ? "除外を解除" : "OCR・出力から除外") { model.toggleSelectedExclusion() }.disabled(model.selectedIndex == nil).help("ページをOCRと書き出しから除外、または再包含")
                Menu("再処理") { Button("選択ページ") { model.retrySelected() }; Button("エラーのみ") { model.retryErrors() } }
            }.disabled(model.isBusy)
        }.padding(8)
    }
    private func status(_ page: OCRPage) -> String {
        switch page.status {
        case .excluded: return "除外"
        case .pending: return page.isReviewTarget ? "未処理・要確認" : "未処理"
        case .processing: return page.isReviewTarget ? "処理中・要確認" : "処理中"
        case .failed: return page.isReviewTarget ? "エラー・要確認" : "エラー"
        case .completed:
            if page.isReviewTarget { return "⚠ 要確認" }
            return page.reviewConfirmed ? "確認済み" : "完了"
        }
    }
    @ViewBuilder private var imagePane: some View {
        if let index = model.selectedIndex {
            let page = model.project.pages[index]
            VStack {
                Text(page.sourceURL.lastPathComponent).font(.headline).accessibilityIdentifier("selected.page.name")
                HStack {
                    let effective = page.pageTypeOverride ?? page.suggestedPageType ?? page.result?.pageType ?? .unknown
                    Text("種別: \(pageTypeName(effective))").font(.caption)
                    if page.pageTypeOverride == nil && page.suggestedPageType != nil && page.needsReview && page.reviewReasons.contains("pageType") { Text("画像からの候補・要確認").font(.caption).foregroundStyle(.orange) }
                    Picker("種別を訂正", selection: Binding<PageType?>(get: { model.project.pages[index].pageTypeOverride }, set: { model.setPageType($0) })) {
                        Text("自動判定").tag(Optional<PageType>.none)
                        ForEach([PageType.body, .chapter, .illustration, .blank, .cover, .frontispiece, .unknown], id: \.rawValue) { type in Text(pageTypeName(type)).tag(Optional(type)) }
                    }.frame(maxWidth: 190).disabled(model.isBusy)
                }
                GeometryReader { geometry in
                    ScrollView([.horizontal, .vertical]) {
                        if let image = NSImage(contentsOf: page.sourceURL) {
                            ZStack {
                                Image(nsImage: image).resizable().scaledToFit()
                                GeometryReader { overlay in
                                    let scale = min(overlay.size.width / image.size.width, overlay.size.height / image.size.height)
                                    let w = image.size.width * scale
                                    let h = image.size.height * scale
                                    let x = (overlay.size.width - w) / 2
                                    let y = (overlay.size.height - h) / 2
                                    Rectangle().stroke(.green, lineWidth: 2)
                                        .frame(width: w * page.crop.width, height: h * page.crop.height)
                                        .position(x: x + w * page.crop.midX, y: y + h * page.crop.midY)
                                    ForEach(Array(page.layoutRegions.enumerated()), id: \.offset) { _, region in
                                        Rectangle().fill(region.needsReview ? .orange.opacity(0.3) : .blue.opacity(0.18))
                                            .frame(width: w * region.rect.width, height: h * region.rect.height)
                                            .position(x: x + w * region.rect.midX, y: y + h * region.rect.midY)
                                    }
                                }.allowsHitTesting(false)
                            }.rotationEffect(.degrees(Double(page.rotation) + page.deskewAngle))
                                .frame(width: max(100, geometry.size.width * zoom), height: max(100, geometry.size.height * zoom))
                        } else { ContentUnavailableView("画像を開けません", systemImage: "photo.badge.exclamationmark", description: Text("設定から画像フォルダを再指定してください。")) }
                    }
                }
                HStack {
                    Button("－") { zoom = max(0.25, zoom - 0.25) }; Text("\(Int(zoom * 100))%")
                    Button("＋") { zoom = min(4, zoom + 0.25) }; Button("フィット") { zoom = 1 }
                    Button("回転") { model.project.pages[index].rotation = (page.rotation + 90) % 360 }
                }.disabled(model.isBusy)
                HStack { Text("傾き \(page.deskewAngle, specifier: "%.1f")°"); Slider(value: $model.project.pages[index].deskewAngle, in: -10...10, step: 0.1); Button("リセット") { model.project.pages[index].deskewAngle = 0 } }.disabled(model.isBusy)
                Menu("ページの分割・結合") {
                    Button("見開きを分割") { model.splitSelected() }.disabled(page.side != .single || page.result != nil)
                    Button("見開きを結合") { model.mergeSelected() }.disabled(page.side == .single || page.result != nil)
                    Button("単ページとして扱う") { model.project.pages[index].side = .single; model.project.pages[index].crop = CGRect(x: 0, y: 0, width: 1, height: 1) }
                    Button("右ページとして扱う") { model.project.pages[index].side = .right; model.project.pages[index].crop = CGRect(x: 0.5, y: 0, width: 0.5, height: 1) }
                    Button("左ページとして扱う") { model.project.pages[index].side = .left; model.project.pages[index].crop = CGRect(x: 0, y: 0, width: 0.5, height: 1) }
                }.disabled(model.isBusy)
                if page.side != .single {
                    HStack { Text("分割位置"); Slider(value: Binding(get: { page.side == .right ? page.crop.minX : page.crop.maxX }, set: { model.adjustSplit($0) }), in: 0.1...0.9) }.disabled(model.isBusy)
                }
                DisclosureGroup("OCR対象範囲（緑枠、0〜1）") {
                    HStack {
                        Text("左"); Slider(value: $model.project.pages[index].crop.origin.x, in: 0...0.95)
                        Text("上"); Slider(value: $model.project.pages[index].crop.origin.y, in: 0...0.95)
                    }
                    HStack {
                        Text("幅"); Slider(value: $model.project.pages[index].crop.size.width, in: 0.05...1)
                        Text("高"); Slider(value: $model.project.pages[index].crop.size.height, in: 0.05...1)
                    }
                }.disabled(model.isBusy)
            }.padding(8)
                .onChange(of: page.crop) { _, _ in model.reassessPageEvidence() }
                .onChange(of: page.rotation) { _, _ in model.reassessPageEvidence() }
                .onChange(of: page.deskewAngle) { _, _ in model.reassessPageEvidence() }
                .id(page.id)
        } else {
            ContentUnavailableView {
                Label("画像を追加して始める", systemImage: "photo.on.rectangle")
            } description: {
                Text("JPEG・PNG画像やフォルダをここにドラッグ＆ドロップできます。")
            } actions: {
                Button("画像・フォルダを選択…") { model.addImages() }
            }.frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
    @ViewBuilder private var resultPane: some View {
        if let index = model.selectedIndex {
            let pageID = model.project.pages[index].id
            VStack(alignment: .leading) {
                Picker("表示", selection: $preview) { Text("本文").tag(0); Text("青空文庫").tag(1); Text("Markdown").tag(2) }.pickerStyle(.segmented).accessibilityIdentifier("ocr.preview.mode")
                HStack {
                    Text("文字サイズ")
                    Button("−") { textDisplay.decrease() }.disabled(!textDisplay.canDecrease)
                        .accessibilityLabel("OCR文字を縮小").accessibilityIdentifier("ocr.font.decrease")
                    Text("\(Int(textDisplay.fontSize)) pt").monospacedDigit().accessibilityIdentifier("ocr.font.size")
                    Button("＋") { textDisplay.increase() }.disabled(!textDisplay.canIncrease)
                        .accessibilityLabel("OCR文字を拡大").accessibilityIdentifier("ocr.font.increase")
                    Button("標準") { textDisplay.reset() }.accessibilityIdentifier("ocr.font.reset")
                }.font(.caption)
                Button("挿絵の登録・編集（\(model.project.pages[index].illustrations.count)件）") { showIllustrations = true }
                    .disabled(model.isBusy).accessibilityIdentifier("illustration.manage")
                if preview == 0 {
                    if let result = model.project.pages[index].result {
                        ScrollView {
                            ForEach(Array(result.blocks.enumerated()), id: \.element.id) { blockIndex, block in
                                ForEach(model.project.pages[index].orderedIllustrations.filter { min(max(0, $0.beforeBlock), result.blocks.count) == blockIndex }) { item in
                                    IllustrationThumbnail(page: model.project.pages[index], item: item)
                                }
                                VStack(alignment: .leading) {
                                    Text(block.type == .heading ? "大見出し" : block.type == .subheading ? "中見出し" : block.type == .dialogue ? "会話" : "本文").font(.caption).foregroundStyle(.secondary)
                                    TextEditor(text: Binding(get: {
                                        model.project.pages.first(where: { $0.id == pageID })?.result?.blocks.first(where: { $0.id == block.id })?.text ?? ""
                                    }, set: { value in
                                        guard let p = model.project.pages.firstIndex(where: { $0.id == pageID }), let b = model.project.pages[p].result?.blocks.firstIndex(where: { $0.id == block.id }), model.project.pages[p].result?.blocks[b].text != value else { return }
                                        model.project.pages[p].result?.blocks[b].text = value; model.project.pages[p].isProofread = true
                                    })).font(.system(size: textDisplay.fontSize)).frame(minHeight: max(100, textDisplay.fontSize * 5))
                                    if block.text.contains("《") || block.text.contains("判読") { Text("ルビ・判読箇所: " + block.text).font(.caption).foregroundStyle(.orange).textSelection(.enabled) }
                                }
                            }
                            ForEach(model.project.pages[index].orderedIllustrations.filter { $0.beforeBlock >= result.blocks.count }) { item in
                                IllustrationThumbnail(page: model.project.pages[index], item: item)
                            }
                        }.disabled(model.isBusy)
                    } else {
                        ScrollView {
                            ForEach(model.project.pages[index].orderedIllustrations) { item in
                                IllustrationThumbnail(page: model.project.pages[index], item: item)
                            }
                        }
                        Text("構造化された本文はありません。")
                        Button("本文を手入力") { model.project.pages[index].result = OCRResult(blocks: [TextBlock(type: .paragraph, text: "")]); model.project.pages[index].isProofread = true; model.project.pages[index].status = .completed }.disabled(model.isBusy)
                    }
                    if let raw = model.project.pages[index].rawResponse { DisclosureGroup("OCRの生応答") { ScrollView { Text(raw).font(.system(size: textDisplay.fontSize)).textSelection(.enabled) }.frame(maxHeight: 160) } }
                } else {
                    let pageProject = BookProject(title: "", author: "", pages: [model.project.pages[index]], settings: model.project.settings)
                    if !model.project.pages[index].illustrations.isEmpty {
                        ScrollView { IllustratedPagePreview(page: model.project.pages[index], format: preview == 1 ? .aozora : .markdown, fontSize: textDisplay.fontSize) }
                    } else {
                        ScrollView { Text(TextExporter.render(project: pageProject, format: preview == 1 ? .aozora : .markdown)).font(.system(size: textDisplay.fontSize)).accessibilityIdentifier("ocr.preview.text").frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled) }
                    }
                }
                if let result = model.project.pages[index].result {
                    HStack {
                        Toggle("前ページから続く", isOn: Binding(get: { model.project.pages[index].result?.continuesFromPreviousPage ?? false }, set: { model.project.pages[index].result?.continuesFromPreviousPage = $0; model.project.pages[index].isProofread = true }))
                        Toggle("次ページへ続く", isOn: Binding(get: { model.project.pages[index].result?.continuesToNextPage ?? false }, set: { model.project.pages[index].result?.continuesToNextPage = $0; model.project.pages[index].isProofread = true }))
                    }.disabled(model.isBusy)
                    if !result.uncertainTexts.isEmpty { Text("判読要確認: " + result.uncertainTexts.joined(separator: "、")).foregroundStyle(.orange) }
                    let imageCandidates = model.project.pages[index].layoutRegions.filter { $0.kind == "topCandidate" }.compactMap(\.text)
                    if !imageCandidates.isEmpty { Text("画像上部の認識: " + imageCandidates.joined(separator: " / ")).font(.caption).textSelection(.enabled) }
                    let candidates = Array(Set([result.pageNumber].compactMap { $0 } + result.runningHeaders + model.project.pages[index].heldTexts + model.project.pages[index].restoredTexts + model.project.pages[index].excludedTexts)).sorted()
                    ForEach(candidates, id: \.self) { candidate in
                        HStack {
                            Text(candidate).lineLimit(1)
                            Text(imageCandidates.contains(where: { normalizeFurniture($0) == normalizeFurniture(candidate) }) ? "画像認識と文字一致" : "画像の対応未確認").font(.caption2).foregroundStyle(.secondary)
                            Spacer()
                            Text(model.project.pages[index].restoredTexts.contains(candidate) ? "復元" : model.project.pages[index].excludedTexts.contains(candidate) ? "除外" : model.project.pages[index].heldTexts.contains(candidate) ? "保留" : "自動除外").font(.caption)
                            Menu("変更") {
                                ForEach(["保留", "除外", "復元"], id: \.self) { choice in Button(choice) { model.classifyCandidate(candidate, as: choice) } }
                            }
                        }.disabled(model.isBusy)
                    }
                }
                let selectedPage = model.project.pages[index]
                if selectedPage.isReviewTarget {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("確認が必要な理由と次の操作").font(.headline)
                        ScrollView {
                            VStack(alignment: .leading, spacing: 3) {
                                ForEach(Array(selectedPage.reviewMessages.enumerated()), id: \.offset) { offset, message in
                                    Text("• " + message).frame(maxWidth: .infinity, alignment: .leading)
                                        .accessibilityIdentifier("review.reason.\(offset)")
                                }
                            }
                        }.frame(maxHeight: 120)
                    }.font(.caption).foregroundStyle(.orange)
                }
                if let message = model.project.pages[index].errorMessage { Text(message).font(.caption).foregroundStyle(.red).textSelection(.enabled) }
                HStack {
                    Button("再OCR") { model.retrySelected(); model.start(only: model.selectedID) }
                    Button("確認済みにする") { model.confirmSelected() }
                        .accessibilityIdentifier("review.confirm")
                        .disabled(!model.canConfirmSelected)
                }.disabled(model.isBusy)
            }.padding(8)
        } else { ContentUnavailableView("OCR結果", systemImage: "text.page", description: Text("画像を追加してページを選択してください。")) .frame(maxWidth: .infinity, maxHeight: .infinity) }
    }
    private func normalizeFurniture(_ text: String) -> String {
        text.precomposedStringWithCompatibilityMapping.filter { !$0.isWhitespace }
    }
    private func pageTypeName(_ type: PageType) -> String {
        switch type {
        case .body: "本文"; case .chapter: "章扉"; case .illustration: "挿絵"; case .blank: "白紙"; case .cover: "カバー"; case .frontispiece: "口絵"; case .unknown: "未判定"
        }
    }
    private func export() {
        let panel = NSOpenPanel(); panel.canChooseFiles = false; panel.canChooseDirectories = true; panel.prompt = "書き出し"
        guard panel.runModal() == .OK, let directory = panel.url else { return }
        do {
            let name = (model.project.title.isEmpty ? "output" : model.project.title).replacingOccurrences(of: "/", with: "_")
            let files = try TextExporter.files(project: model.project, name: name)
            let targets = files.keys.map { directory.appendingPathComponent($0) }
            if targets.contains(where: { FileManager.default.fileExists(atPath: $0.path) }) {
                let alert = NSAlert(); alert.messageText = "既存の書き出しファイルを上書きしますか？"; alert.informativeText = "同名のTXT・Markdownまたは挿絵PNGが既に存在します。"; alert.addButton(withTitle: "上書き"); alert.addButton(withTitle: "キャンセル")
                guard alert.runModal() == .alertFirstButtonReturn else { return }
            }
            for (filename, bytes) in files { try bytes.write(to: directory.appendingPathComponent(filename), options: .atomic) }
        } catch { model.error = error.localizedDescription }
    }
}

private struct Thumbnail: View {
    let url: URL
    @State private var thumbnail: NSImage?
    var body: some View {
        Group {
            if let thumbnail { Image(nsImage: thumbnail).resizable().scaledToFit() }
            else { Image(systemName: "photo") }
        }.frame(width: 36, height: 50)
        .task(id: url) {
            thumbnail = nil
            let bytes: Data? = await Task.detached(priority: .utility) {
                guard let source = CGImageSourceCreateWithURL(url as CFURL, nil), let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [kCGImageSourceCreateThumbnailFromImageAlways: true, kCGImageSourceThumbnailMaxPixelSize: 80] as CFDictionary) else { return nil }
                let data = NSMutableData()
                guard let destination = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else { return nil }
                CGImageDestinationAddImage(destination, image, nil)
                return CGImageDestinationFinalize(destination) ? data as Data : nil
            }.value
            if !Task.isCancelled, let bytes { thumbnail = NSImage(data: bytes) }
        }
    }
}

private final class DropCollector: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [URL] = []
    func add(_ url: URL) { lock.lock(); defer { lock.unlock() }; values.append(url) }
    var urls: [URL] { lock.lock(); defer { lock.unlock() }; return values }
}
