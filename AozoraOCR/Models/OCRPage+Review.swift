import Foundation

extension OCRPage {
    /// Shared by the review filter, navigation, and status display.
    var isReviewTarget: Bool { needsReview && !reviewConfirmed && status != .excluded }

    /// Human-readable next actions; stored reason codes are never discarded.
    var reviewMessages: [String] {
        guard isReviewTarget else { return [] }
        var messages: [String] = []
        func add(_ value: String) { if !messages.contains(value) { messages.append(value) } }
        switch status {
        case .pending: add("未処理です。OCRを実行してください。")
        case .processing: add("OCR処理中です。完了後に確認してください。")
        case .failed: add("処理に失敗しました。エラーを確認して再OCRしてください。")
        case .completed where result == nil: add("OCR結果がありません。再OCRしてください。")
        default: break
        }
        for reason in reviewReasons {
            switch reason {
            case "illustration": add("挿絵の範囲・掲載位置・説明文を確認してください。")
            case "image": add("画像の向きや見開き分割を確認してください。")
            case "pageType": add("ページの種類を画像と照らして確認してください。")
            case "furniture", "manualFurniture": add("柱・ページ番号の保留内容を確認してください。")
            case "furnitureAnalysis": add("柱・ページ番号を解析できません。画像を確認して再判定してください。")
            case "boundary": add("前後のページと文章のつながりを確認してください。")
            case "model": add("認識が曖昧な箇所を原稿と照らして確認してください。")
            case "response": add("OCR応答を解析できません。生の応答を確認して再OCRしてください。")
            case "paragraph": add("段落・字下げ・ページ境界を原稿と照らして確認してください。")
            default: add("確認理由を特定できません。原稿とOCR結果を確認してください。")
            }
        }
        if messages.isEmpty { add("原稿とOCR結果を確認してください。") }
        return messages
    }
}
