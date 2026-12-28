# AozoraOCR

macOS 15以降で、LM Studio上のMuse Glimmerを使って縦書きJPEG・PNGをOCRし、青空文庫形式とMarkdownに書き出すアプリです。画像とOCRはローカルで処理されます。接続先にはHTTPのlocalhostのみを指定できます。

## ビルド

XcodeとXcodeGenを用意し、リポジトリで次を実行してください。

```sh
xcodegen generate
xcodebuild -project AozoraOCR.xcodeproj -scheme AozoraOCR -configuration Release build
```

Xcodeで生成されたプロジェクトを開き、AozoraOCRスキームで実行することもできます。テストは同スキームのTestから実行できます。

## 使い方

1. LM Studioでローカルサーバーを起動し、Vision対応のMuse Glimmer 1.5 30B UDをロードします。設定画面の接続確認で、指定したモデルIDが使えることを確認してください。
2. 「画像を追加」でJPEG・PNGまたはフォルダを選びます。ページは自然順に並び、見開きと判断された画像は右、左の順に追加されます。
3. OCR開始時に保存先を選びます。`.aozoraocr`パッケージにページ情報と結果が保存されます。元画像は複製されないため、移動した場合は設定の「画像フォルダを再指定」を使ってください。
4. OCR中の「一時停止」は現在のページを完了して止まり、「キャンセル」は現在のページを中断して未処理に戻します。完了したページは順次保存され、プロジェクトを開き直して残りを再開できます。切断時はLM Studioを復旧してから再開してください。
5. ページを選択して本文を校正し、必要に応じて除外候補を復元します。「確認済みにする」は一括OCRから校正済みページを保護します。「再OCR」は選択ページを再処理します。
6. 「書き出し」でフォルダを選ぶとUTF-8のTXTとMarkdownを保存します。ルビと傍点の表示にはHTML対応のMarkdownビューアーが必要です。

## 制限と評価

元画像へのアクセス権やファイルを保持してください。モデルの日本語縦書き、特に小さいルビの認識精度や処理時間は実スキャン画像で未評価です。実画像と正解テキストを用いた文字誤り率、ルビ一致率、柱の誤除外率の評価は後日必要です。OCR結果と自動分類は必ず原稿と照合してください。

## 実測（合成原稿）

`Scripts/generate_fixture.swift` が生成する2400×3400 JPEGと、本番Swiftクライアント `Scripts/verify_ocr.swift` を使い、指定モデルをコンテキスト8192・並列1・推論lowでロードして各1回測定しました。CLIプロセスのみの最大RSSです。アプリ全体やモデルのメモリ使用量を表す値ではありません。

| 長辺 | 時間 | CLI最大RSS | 認識結果 |
|---|---:|---:|---|
| 1280px | 42.60秒 | 46,383,104 B | ページ番号・章見出し・柱を取得 |
| 2560px | 54.14秒 | 102,350,848 B | 章見出し・柱を取得、ページ番号は未取得 |

両条件でJSON解析は成功し、本文と章見出しの計58文字に対し全角空白2文字が欠落（CER 3.45%）、ルビは1/1一致しました。いずれも単一の合成原稿・単一回の結果であり、実書籍に一般化できません。初期値は2560pxです。

再現するにはLM Studioで上記モデルと設定をロードしてローカルサーバーを起動し、次を実行します。

```sh
swift Scripts/generate_fixture.swift /tmp/aozora-fixture.jpg
swiftc -parse-as-library AozoraOCR/Models/*.swift AozoraOCR/Services/ImageProcessing/*.swift AozoraOCR/Services/OCR/*.swift Scripts/verify_ocr.swift -o /tmp/aozora-verify
/usr/bin/time -l /tmp/aozora-verify /tmp/aozora-fixture.jpg 1280
/usr/bin/time -l /tmp/aozora-verify /tmp/aozora-fixture.jpg 2560
```

配布用ビルドが存在する場合は `dist/AozoraOCR.app` から起動できます。

300ページの合成負荷テストでは、600×900 JPEG 1枚を参照する300ページについて、実際の画像前処理・模擬OCR応答・SQLite保存を実行しました。1回の測定でRSSは開始186,433,536 B、51ページ257,179,648 B、151ページ257,736,704 B、250ページ255,229,952 B、最大259,981,312 B、終了255,377,408 Bでした。短時間の合成テストであり、実書籍・大きな画像・長時間推論でのメモリ使用を保証するものではありません。

傍点指示の追加と省メモリ修正後に同じ合成原稿を各1回再測定したところ、2560pxは50.17秒・CLI最大RSS 94,306,304 Bでページ番号128を取得、1280pxは47.04秒・36,356,096 Bでページ番号を取得できませんでした。両方とも章見出しと柱を取得し、CER 3.45%、ルビ1/1でした。初回とは条件が異なり、ページ番号の認識は不安定です。
