# 開発・ビルド・検証手順

[README](../README.md) · [開発計画](../plan.md) · [検証記録](validation.md)

コマンドはすべてリポジトリのルートで実行します。現在のアプリ版は`project.yml`を参照してください。

## ビルド

Xcode、XcodeGen、CMake 3.14以降、Python 3を用意し、リポジトリで次を実行してください。初回ビルドでは固定したllama.cppソースを取得するためネット接続が必要です。モデルのダウンロードは行いません。

```sh
xcodegen generate
xcodebuild -project AozoraOCR.xcodeproj -scheme AozoraOCR -configuration Release build
```

Xcodeで生成されたプロジェクトを開き、AozoraOCRスキームで実行することもできます。ビルド時に推論ランタイムを自動同梱します。CMakeをPATHに追加するか、`CMAKE=/absolute/path/to/cmake`を指定してください。ランタイムだけを先に作る場合は`Scripts/build_inference.sh`を実行します。

llama.cppは公式b13743のコミット`7635c1fd4ea1183536bbefe7bf1f2d5aafafdad9`に固定し、アーカイブのSHA-256を検証します。Apple Silicon向けMetal版とIntel向けCPU版を別々にビルドしてUniversal化します。推論ライブラリとMetalリソースは実行ファイルに組み込み、配布先にCMakeやHomebrewは不要です。ライセンスと依存ライブラリの通知はアプリ内の`Contents/Resources/Inference/`に同梱します。

単体・UIテストは次で実行できます。UIテストには署名済みアプリが必要です。以下はApple Silicon向けの実行例です。Intelではdestinationの`arch=arm64`を`arch=x86_64`へ変更してください。

```sh
xcodebuild -project AozoraOCR.xcodeproj -scheme AozoraOCR \
  -destination 'platform=macOS,arch=arm64' CODE_SIGN_IDENTITY=- test
python3 Scripts/test_inference_supervisor.py
```

## 配布用アプリの作成

Xcode、XcodeGen、CMake、Python 3とmacOS標準の開発ツールを用意し、リポジトリのルートで次を実行します。

```sh
Scripts/build_release.sh
```

macOS 15以降に対応するApple Silicon・Intel両対応のRelease版をビルドし、ローカルMac向けのアドホック署名を付けます。署名、アーキテクチャ、ディスクイメージを検証した後、次の2ファイルを生成します。

- `dist/AozoraOCR.app` — 直接起動するアプリ。
- `dist/AozoraOCR-1.2.0.dmg` — アプリ、`/Applications`へのリンク、日本語の「はじめに.txt」を含む読み取り専用イメージ。

DMG内のアプリを「Applications」へドラッグしてインストールできます。自分のユーザフォルダ内の「アプリケーション」に配置することもできます。リリースはDeveloper ID署名・Apple公証を受けていないため、macOSのセキュリティ機能が起動を拒否する場合があります。セキュリティ設定を無効にせず、入手元と署名を確認してください。組織管理のMacでは管理者に確認してください。

アプリ内で使うアイコンは、次のコマンドで再生成できます。スクリプトはAppIconの画像と定義を更新し、既存のAsset Catalogの親メタデータは保持します。

```sh
Scripts/generate_icon.swift
```

## 候補ランタイムの作成とCLI回帰試験

開発者が候補パッケージを作る場合は、公式コミット・タグ・ソースアーカイブのSHA-256を確認して変数へ設定し、同梱版とは別の出力先を指定します。

```sh
INFERENCE_REVISION="$candidate_commit" INFERENCE_TAG="$candidate_tag" \
  INFERENCE_SOURCE_SHA256="$candidate_sha256" \
  Scripts/build_inference.sh "$candidate_directory"
python3 Scripts/package_runtime.py "$candidate_directory" .build/runtime-packages/candidate.zip
```

通常はApple SiliconとIntelのUniversal版を作成します。マニフェストには署名後のファイル識別情報と対応オプションを記録し、同じコミットでも異なるビルドを区別します。配布先でのCMake・ソースビルドは不要です。

CLIでの回帰試験は次で再現できます。結果は開発用の別領域に保存し、アプリ版・手順版などの条件が異なる記録はアプリの使用版選択に流用しません。

```sh
swiftc -O -parse-as-library AozoraOCR/Models/*.swift \
  AozoraOCR/Services/ImageProcessing/*.swift AozoraOCR/Services/OCR/*.swift \
  AozoraOCR/Services/Runtime/*.swift AozoraOCR/Services/Export/*.swift \
  AozoraOCR/Persistence/ProjectStore.swift Scripts/verify_runtime.swift \
  -lsqlite3 -o /tmp/aozora-verify-runtime
/tmp/aozora-verify-runtime .build/inference/runtime "$candidate_directory"
```

## OCRの実モデル検証

再現手順は次のとおりです。`--repeat 3`を追加すると同じモデルを保持して同一原稿を3回処理し、ページごとのプロジェクト保存・再読込と書き出しも確認します。既存の書籍プロジェクトには書き込みません。

```sh
Scripts/build_inference.sh
swift Scripts/generate_fixture.swift /tmp/aozora-fixture.jpg
swiftc -O -parse-as-library AozoraOCR/Models/*.swift \
  AozoraOCR/Services/ImageProcessing/*.swift AozoraOCR/Services/OCR/*.swift AozoraOCR/Services/Runtime/*.swift \
  AozoraOCR/Services/Export/*.swift AozoraOCR/Persistence/ProjectStore.swift \
  Scripts/verify_ocr.swift -lsqlite3 -o /tmp/aozora-verify
/usr/bin/time -l /tmp/aozora-verify /tmp/aozora-fixture.jpg 2560 --output /tmp/aozora-verification
```

`--runtime /path/to/AozoraOCR.app/Contents/Resources/Inference`で配布アプリ内のランタイムも検証できます。`--external`を指定すると従来の外部サーバーへ接続します。


## 挿絵OCRの実モデル試験

オリジナルの図形と縦書き本文を使う合成原稿は、`swift Scripts/generate_illustration_fixture.swift /tmp/aozora-illustrations`で生成します。上記のOCR検証CLIをビルドし、`mixed.png`と`illustration.png`をそれぞれ入力してください。`--output`を指定すると、登録した挿絵を含むプロジェクトの保存・再読込を検査し、TXT・Markdown・PNGを出力します。

OCRプロンプト版は2、ランタイム検証手順版は3です。挿絵の応答形式を追加したため、手順版2の実モデル合格記録は現行版の合格として流用しません。旧手順での評価結果は検証記録に履歴として保持します。
