# 開発・ビルド・検証手順

[README](../README.md) · [開発計画](../plan.md) · [高速化の検証結果](inference-optimization.md) · [エンジン設計](inference-engine.md) · [検証記録](validation.md)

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


## 専用推論エンジンの比較

開発用の [比較CLI](../Scripts/EngineComparison/Compare.swift) は、現行の内蔵HTTPサーバーと、同じb13743を使う [専用プロセス](../Engine/main.cpp) を順に起動します。専用プロセスはポートを開かず、パイプで要求と応答を渡します。配布用ランタイムは置き換えません。

リポジトリのルートで実行します。実モデル比較にはアプリで使用するGGUFと画像プロジェクターが必要です。原稿の生成先には同名ファイルを上書きしてよい作業用ディレクトリを指定してください。

```sh
Scripts/build_inference.sh
Scripts/build_ocr_engine.sh
Scripts/build_engine_comparison.sh
Scripts/build_engine_comparison.sh --test
swift Scripts/generate_illustration_fixture.swift .build/ocr-engine/corpus --comparison
.build/ocr-engine/compare-engine ".build/ocr-engine/$(uname -m)/aozora-engine" \
  .build/inference/runtime .build/ocr-engine/corpus 1 > .build/ocr-engine/comparison.jsonl
echo "$?"
```

- `--test` はビルド済みランタイムのマニフェストと模擬プロセスを使い、実モデルを読み込まずに採点、ログ、通信と異常終了処理を検査します。Intel向けに専用プロセスをビルドする場合は `ENGINE_ARCH=x86_64 Scripts/build_ocr_engine.sh` を使います。
- `--comparison` で作る比較対象は同梱の縦書き原稿と図形のみの挿絵の2ページです。同時に生成する `mixed.png` は対象外です。同梱原稿だけを試す場合は第3引数に `AozoraOCR/Resources/RuntimeFixtures` を指定します。
- 第4引数は周回数（1〜100）です。各周で各プロセスを起動し直します。通常の2経路比較では奇数周はHTTP、偶数周は専用プロセスから始めます。各経路ではモデルを保持し、原稿順に1回ずつ処理します。再試行はありません。送信本文は実行中に各ページ1回だけ作成し、全周・全経路で同じバイト列を使います。別の実行と比較するときは `bodySHA256` を確認します。

### 合成原稿の事前検査

次のコマンドはモデルを読み込みません。生成先を分けると速度比較用の2ページを維持できます。

```sh
swift Scripts/generate_illustration_fixture.swift .build/ocr-engine/extended --extended-comparison
.build/ocr-engine/compare-engine --inspect-corpus .build/ocr-engine/extended
.build/ocr-engine/compare-engine --inspect-inputs .build/ocr-engine/extended
```

拡張版は従来の2ページに、同じ文を分けた縦書き2ページ（番号、柱、傍点あり）、白紙、本文と挿絵の混在ページを加えます。実モデルで試すときは第3引数をこの生成先に替え、集計に `--pages 6` を指定します。AppKitの描画倍率や色空間は実行環境に依存します。比較中は同じ生成済み原稿を使い、別の実行の時間を合算しないでください。

[検査結果](../Scripts/EngineComparison/CorpusInspection.swift) の `distinctPreparedImages` は前処理後の画像の種類数、`duplicateOf` は重複ページと初出ページの組です。ページ順は1から始まります。`pagesWithReference` は正解に各要素があるページ数を示します。`inconsistentAfterPages` は次ページと継続指定が矛盾する箇所、`invalidIllustrationsOnPages` は挿絵の範囲や挿入位置の不備です。画像が30種類あっても、独立した実スキャンであることや転記の正しさは別途確認します。

`--inspect-inputs` は通常の比較と同じ設定で送信本文を生成し、ページ順とハッシュ2種だけを返します。比較ログにも同じ指標を記録します。`bodySHA256` は実際に送るバイト列、`sortedBodySHA256` はJSONオブジェクトのキーをソートして再符号化した結果です。配列順は変えません。後者だけが一致するなら、キー順やエスケープなどの表現の違いを調べます。後者も違う場合は画像や設定などの値を確認します。スキーマの項目順は生成に影響し得るため、比較の同一性には常に前者を使います。事前検査と実測は別々に送信本文を作るので、実測時の値はそのログで確認してください。

### 合成6ページの誤りを切り分ける

事前検査と同じ拡張原稿を使います。実モデルを使うこの検査は専用プロセスの既定設定で1周し、結果をページ順のJSON配列で返します。通常の速度比較とは出力形式が異なります。

```sh
.build/ocr-engine/compare-engine ".build/ocr-engine/$(uname -m)/aozora-engine" \
  .build/inference/runtime .build/ocr-engine/extended --audit-synthetic \
  > .build/ocr-engine/quality.json
echo "$?"
python3 -m json.tool .build/ocr-engine/quality.json
```

[検査処理](../Scripts/EngineComparison/QualityAudit.swift) は従来の `measurement.accepted` を維持します。全ページ合格なら終了コード0、不合格を含めば3、入力不備や実行・解析失敗は2です。次の内訳は原因調査に使います。

- `text.bodyErrors` と `bodyLength` は青空文庫の傍点注記を除いて既存の文字照合を再実行した値です。`expectedMarks`、`matchedMarks`、`extraMarks` は傍点の正解数、一致数、余分な数です。形式が `時計［＃「時計」に傍点］` の注記について、直前の対象語、ブロック番号、その語の出現順を照合します。閉じていない注記などは本文側に残ります。`expectedImages` と `detectedImages` で挿絵の過検出も確認します。配列自体が欠落すれば後者は省略されます。
- `measurement.pageChecks` で前後方向の継続と番号を検査します。4ページ目の `boundaryBefore` には3ページ目末尾と4ページ目先頭の判定値（`outgoing`、`incoming`）と、実際の書き出し処理で段落がつながったか（`txtJoined`、`markdownJoined`）が入ります。両ページを一緒に出力した文字列を個別出力の連結と照合します。判定できない場合は該当項目を省略します。
- `reference` は正解、`observed` は認識結果です。コピー上で継続だけを正解にした `correctedFlags`、さらに挿絵も正解にした `correctedFlagsAndImages` と比較します。原稿やOCR結果は書き換えません。
- 挿絵が正解・検出とも1枚の場合、`ink` は元画像を8ビットグレーに変換し、濃度値128未満の画素を数えます。800 × 1000の作図座標で正解枠の内側4ポイントより奥を絵柄、外側2ポイントから内側4ポイントまでを外枠として扱います。`darkInterior`、`darkBorder` が各総数、`lostInterior`、`lostBorder` が実際の切り抜きと同じピクセル境界への切り上げ・切り下げ後に外れる数です。この分類は生成スクリプトの白い余白に依存し、実書籍には適用できません。

### 比較結果の読み方

標準出力は各周・各ページにつき1行のJSONです。比較CLIの記録には本文、推論内容、画像、認証情報を含めません。子プロセスの標準出力にはOCR結果が含まれるため、計測ログには比較CLIの出力だけを保存します。

| 終了コード | 判定 |
|---|---|
| 0 | 全ページで最終出力が一致し、全経路が原稿別の基準に合格 |
| 1 | 同じ周の経路間で最終出力が異なる、またはHTTPの結果が初回から変化。精度不合格もある場合はこちらを優先 |
| 2 | 引数、起動、通信、応答の読み取りなどで比較を完了できなかった |
| 3 | 最終出力は一致したが、原稿別の基準に不合格 |

`sameOutput` は最終メッセージのUTF-8バイト列と終了理由の一致、2周目以降の `baselineStable` は初回HTTPとの一致です。`accepted` は `stop` で終了し、OCR結果を解析でき、既存の回帰基準を満たし、挿絵の配列（範囲・掲載位置・説明文を含む）が正解と完全に一致した場合に真になります。本文には原稿ごとの許容誤り数があります。

`illustrationDifferences` は配列がない場合に `missingArray`、件数が異なる場合に `count` を返します。件数が同じ場合は配列順に比較し、異なる項目だけを `bounds`（範囲）、`beforeBlock`（掲載位置）、`description`（説明文）で示します。OCR結果を解析できなければこの項目は出力されません。

挿絵の正解があり件数が同じ場合、`illustrationOverlap` は画像内の各枠について、正解面積を覆う割合（`coverage`）、共通部分と和集合の面積比（`intersectionOverUnion`）、正解全体を含むか（`containsReference`）、ページ全体か（`wholePage`）を配列順に返します。無効な枠は `null` です。全体を覆っていても範囲が違えば厳密な照合には合格しません。

`pageChecks` は番号の一致（`matched`）、欠落（`missing`）、番号のない原稿での検出（`unexpected`）、誤読（`wrong`）を区別します。ページ種別と柱の一致、判読不明箇所の有無も記録します。値そのものは含めません。番号の欠落を許す原稿でも、取得率は別に確認します。

`elapsedMS` は1ページの往復時間です。`timings` の入力評価・生成、専用プロセスの `handlerMS`、画像エンコードと文法処理の時間は内訳なので加算しません。`prepareMS` は原稿ごとに1回、`httpLoadMS` と `directLoadMS` は周ごとに各1回だけ数えます。`peakRSSBytes` は専用プロセスの起動からその時点までの最大値です。アプリでの校正・保存・書き出しは上記の実モデル検証で別途確認します。

### 3周の比較と集計

上で作成した2ページを1回の起動で3周処理します。以下では実行結果を別ファイルに保存します。比較CLIが終了コード1や3を返した場合も、最後まで出力された結果は集計できます。

```sh
.build/ocr-engine/compare-engine ".build/ocr-engine/$(uname -m)/aozora-engine" \
  .build/inference/runtime .build/ocr-engine/corpus 3 > .build/ocr-engine/rounds.jsonl
python3 Scripts/summarize_engine.py .build/ocr-engine/rounds.jsonl --rounds 3 --pages 2
```

[集計スクリプト](../Scripts/summarize_engine.py) には予定した周回数と1周のページ数を指定します。記録の欠落、順序や同一ページの送信本文の変更、通常測定とMetal診断の混在があれば終了コード2を返します。比較CLIと同じ終了コードで一致と精度を判定し、次の統計を出力します。

- `matchingOutputs` は経路間の一致件数、`changedBaselines` は初回HTTPから変化したHTTPの件数です。`acceptedByPage` はページ順の合格回数です。
- `qualityByPage` は各ページの周別の文字誤り数・ルビ未一致数、番号の判定別件数、検査項目や挿絵の不一致件数を示します。`failedChecks.continuity` は継続の不一致があった周の数です。方向を記録したログでは、前ページからの続き（`fromPrevious`）と次ページへの続き（`toNext`）の不一致もそれぞれ数えます。両方を誤る場合があるので合算しません。
- `roundMS` は周ごとの往復合計、`includingLoadMS` はそこに各経路の起動を1回加えた時間です。画像準備や保存は含みません。
- `roundStats`、`includingLoadStats`、`pageStats` はそれぞれ周合計、起動込み、ページ別の最小値・中央値・95パーセンタイル・最大値です。95パーセンタイルは昇順の件数×0.95を切り上げた順位を使うため、3周では最大値と同じです。

### CPUとMetalの分担を比較する

Apple Siliconで[専用推論エンジンの比較](#専用推論エンジンの比較)のビルドと合成2ページの準備を済ませます。ほかのGPU試験やビルドは終了してから実行します。

```sh
.build/ocr-engine/compare-engine .build/ocr-engine/arm64/aozora-engine \
  .build/inference/runtime .build/ocr-engine/corpus 3 --compare-cpu \
  > .build/ocr-engine/cpu.jsonl
python3 -B Scripts/summarize_engine.py .build/ocr-engine/cpu.jsonl --rounds 3 --pages 2
```

[比較CLI](../Scripts/EngineComparison/Trial.swift)は配布版と同じ1スロットで原稿を逐次処理し、各条件でプロセスを起動し直します。原稿の送信本文を固定して実行順を周ごとに入れ替えます。各条件の完了ごとに1行を保存します。最終JSONのバイト列と終了理由は全条件を初周の現行版と照合します。

| 条件 | 起動設定 | 言語モデルの反復層 | 出力層 | 画像プロジェクター |
|---|---|---|---|---|
| stock | 現行の `--n-gpu-layers 99` | 52層ともGPU | GPU | GPU |
| firstLayer | `--n-gpu-layers 52` | 先頭1層がCPU、残る51層がGPU | GPU | GPU |
| projector | 現行に `--no-mmproj-offload` を追加 | 52層ともGPU | GPU | CPU |

通常の `--compare-cpu` は上の2条件です。`--compare-cpu-all` に置き換えると3条件を順にローテーションします。CPUでの画像処理は既定の応答期限（300秒）を超えることがあります。終了コード2の記録は未完了として扱ってください。終了コード1は出力差、3は出力一致かつ正解照合に不合格です。ログを別の起動の結果と結合しないでください。

- [ワーカー](../Engine/main.cpp)は `AOZORA_CPU_TRIAL=1` のときだけ、ロード後の各層のデバイスと画像側が初期化した主バックエンド、CPUスレッド設定を報告します。指定した配置と違えばCLIは停止します。配置は演算ごとの実行率を示すものではありません。
- `cpuMS` は各要求の前後の `getrusage(RUSAGE_SELF)` から求めたワーカー全スレッドのユーザー時間とシステム時間の合計です。ロード、CLI側の画像準備、アプリ全体のCPU使用量は含みません。`meanCores` は累積CPU時間をページの経過時間合計で割った値で、1が平均1コア相当です。GPUとの重なりや消費電力は分かりません。
- `generationMSPerToken` は生成時間合計を生成数合計で割った参考値です。`matchedPages` には出力、プロンプト数、キャッシュ数、生成数が全周で条件間一致したページだけを含めます。全ページで一致した候補だけに `paired` の合計短縮率を出します。

### GPU推論中に次ページの画像をCPUで準備する

Apple Siliconで[専用推論エンジンの比較](#専用推論エンジンの比較)のビルドと合成原稿の準備を済ませます。2ページ以上が必要です。測定中はほかのビルドやGPU試験を避けてください。

```sh
.build/ocr-engine/compare-engine .build/ocr-engine/arm64/aozora-engine \
  .build/inference/runtime .build/ocr-engine/corpus 4 --compare-prefetch \
  > .build/ocr-engine/prefetch.jsonl
python3 -B Scripts/summarize_engine.py .build/ocr-engine/prefetch.jsonl --rounds 4 --pages 2
```

[比較処理](../Scripts/EngineComparison/PreparationTrial.swift)は両方式とも1スロット、現行のGPU配置で動きます。画像プロジェクターの処理はGPUのままです。開始前に全ページの画像を準備する通常の比較とは異なり、測定範囲に[送信本文の作成](../AozoraOCR/Services/OCR/OCRClient.swift)も含めます。

- 逐次版は前ページの結果を受け取った後に次ページを準備します。先読み版は送信完了から1秒後にバックグラウンドで次の1ページを準備します。この遅延はGPU処理と重なる時間を観測するための試験設定です。次の推論要求は前の応答を受けてから送るため、順序は変わりません。
- 両方式でJSONメタデータのキーをソートして毎回本文を再生成し、実際に送信したバイト列のSHA-256を初回と照合します。ソートはこの試験だけに適用します。配布版のキー順や他の試験の時間と直接比較しないでください。
- `stageMS` はメタデータ作成、画像読み込みと縮小、切り抜きと回転、JPEG化、Base64化、本文結合の順です。ImageIOの縮小読み込みはまとめて計測します。遅延デコードが後段の時間に含まれる場合があります。
- `prepareMS` は準備自体の時間、`waitMS` は送信側が本文の準備完了を待った時間です。`overlapMS` は前の要求の送信後から応答受信までと重なる準備時間です。`gpuOverlapMS` は準備区間とMetalコマンドバッファのGPU実行区間の共通部分です。重なるGPU区間は二重に数えません。
- `AOZORA_PREPARE_TRIAL=1` のワーカーは、既存の同期時に完了済みの追加コマンドバッファから各要求で最大256件の時刻を取得します。新しい同期待ちは入れません。観測範囲外のGPU実行もあるので重複時間は下限です。画像準備とGPU実行の時刻はホストの起動後の秒数で比較します。
- `deliveredMS` はロード後から各応答までの累積時間で、ハッシュ計算や通信も含みます。合計には最終値を使います。各方式のワーカー最大RSSはプロセス別、`cliPeakRSSBytes` は全方式共通のCLI起動以来の最大値です。`maxNextBodyBytes` は次ページの送信本文のサイズで、作成中の一時メモリは含みません。

方式ごとに新規ワーカーを起動し、先行する方式を周ごとに交代します。終了コードは0が出力一致かつ正解照合合格、1が出力差、2が不完全な計測、3が出力一致かつ正解照合不合格です。出力とトークン数が揃う場合だけ集計に `paired` が付きます。待ち時間の短縮と全体時間の変化を別々に確認します。

### 生成中のMetal演算を調べる

Apple Siliconで以下を実行します。専用プロセスのみに `--profile-metal` の診断を適用し、同梱縦書き原稿1ページの出力を現行HTTPと照合します。

```sh
.build/ocr-engine/compare-engine .build/ocr-engine/arm64/aozora-engine \
  .build/inference/runtime AozoraOCR/Resources/RuntimeFixtures 1 --profile-metal \
  > .build/ocr-engine/metal.jsonl
python3 Scripts/summarize_engine.py .build/ocr-engine/metal.jsonl --rounds 1 --pages 1
```

専用プロセスは各ページで8トークン生成済みの時点の次の1トークン分を計測します。[計測処理](../Engine/metal-sample.inc) は、ggmlの演算を融合された単位ごとに別々のMetalコマンドバッファに入れ、完了後のGPU終了時刻と開始時刻の差を集計します。入力評価や画像処理は対象外です。生成が短すぎる場合や、計測対応前のプロセスからデータが届かない場合、有効な時刻を取得できない場合は終了コード2で停止します。

`samples` は原稿の処理順です。`byOpAndTypeMS` は先頭の演算と第1入力のデータ型ごとの累計時間です。`groups` はさらに両入力の形状（ggmlの `ne[0...3]`）、融合されたノード数ごとにまとめ、累計時間の長い順に表示します。`calls` はそのグループの実行回数です。コマンドバッファの分割と同期待ちにより実行の重なり方が変わります。**この診断は最適化候補を絞るために使い、通常の速度比較には含めません。** 集計結果にもページ時間の統計は出しません。

モデルを使わないテストは以下の3つです。Swiftの試験には先に `Scripts/build_inference.sh` で作成したマニフェストを使用します。

```sh
c++ -std=c++17 Scripts/test_metal_profile.cpp -o .build/test-metal-profile && .build/test-metal-profile
AOZORA_IQ3_ROWS2=1 .build/test-metal-profile
AOZORA_IQ3_ROWS2=xxs .build/test-metal-profile
AOZORA_IQ3_ROWS2=invalid .build/test-metal-profile
Scripts/build_engine_comparison.sh --test
python3 -B Scripts/test_summarize_engine.py
```

### IQ3_Sの行列ベクトル積を比較する

Apple Siliconで専用プロセスをビルドした後、以下を実行します。最初のコマンドは合成データだけを使います。次の2つは実モデルと上記の2ページを使う試験と集計です。

```sh
Scripts/benchmark_iq3.sh
.build/ocr-engine/compare-engine .build/ocr-engine/arm64/aozora-engine \
  .build/inference/runtime .build/ocr-engine/corpus 1 --iq3-rows2 \
  > .build/ocr-engine/rows2.jsonl
python3 Scripts/summarize_engine.py .build/ocr-engine/rows2.jsonl --rounds 1 --pages 2
```

[単体試験](../Engine/benchmark-iq3.mm) はビルド済みのb13743のシェーダーを読み、実測で時間を占めた2形状のIQ3_S行列と3本のfloatベクトルを固定シードで作ります。SIMDグループが担当する行数を4（現行）、2、8と変え、順番を交代しながら各45回計測します。出力CSVの `median_gpu_us` はGPU時間の中央値（マイクロ秒）です。各ベクトルの現行出力を基準とし、ウォームアップを含めて全行をバイト単位で照合します。差があれば終了コード1、ビルド後の試験実行に失敗すると2を返します。

実モデル試験の `--iq3-rows2` は専用プロセスの単一トークン生成時だけ、重み形状が6656 × 19968または19968 × 6656のIQ3_S行列とfloatベクトルの積に [2行の処理](../Engine/iq3-rows.h) を使います。入力評価、画像処理、ほかの形状や型では従来の処理を維持します。指定を外すと全演算が従来の処理に戻ります。1ページでも `iq3Rows2Calls` が0または未記録なら比較は終了コード2で停止します。Metal診断との同時指定はできません。3周以上試すときは比較CLIの第4引数と集計の `--rounds` をそろえます。

### 専用プロセスの4行と2行を直接比較する

Apple Siliconで上記のビルドと2ページの原稿生成を済ませてから実行します。両実験とも現行HTTPと、同じ専用プロセスの既定4行・候補2行を順に測ります。各試験は別々に起動し、ログも分けます。

```sh
.build/ocr-engine/compare-engine .build/ocr-engine/arm64/aozora-engine \
  .build/inference/runtime .build/ocr-engine/corpus 3 --compare-iq3 \
  > .build/ocr-engine/controlled.jsonl
python3 Scripts/summarize_engine.py .build/ocr-engine/controlled.jsonl --rounds 3 --pages 2

Scripts/benchmark_iq3.sh --iq3-xxs
.build/ocr-engine/compare-engine .build/ocr-engine/arm64/aozora-engine \
  .build/inference/runtime .build/ocr-engine/corpus 3 --compare-iq3-xxs \
  > .build/ocr-engine/xxs.jsonl
python3 Scripts/summarize_engine.py .build/ocr-engine/xxs.jsonl --rounds 3 --pages 2
```

- `--compare-iq3` は上記のIQ3_Sの2形状、`--compare-iq3-xxs` はIQ3_XXSの6656 × 19968だけを変更します。いずれも単一トークン生成時に限ります。候補の対象演算の回数（`iq3Rows2Calls` または `iq3XXSRows2Calls`）がページごとに正であることを検査します。型の混在、対象外の経路での適用、Metal診断の併用はエラーです。
- [実行順](../Scripts/EngineComparison/Trial.swift) は `executionOrder` に記録します。最初の3周は「HTTP→4行→2行」「2行→HTTP→4行」「4行→2行→HTTP」で各経路が各位置に1回ずつ入ります。6周で全順列を試し、以後繰り返します。
- `sameOutput` はHTTPと4行（`direct`）、`candidateMatchesHTTP` と `candidateMatchesDirect` は2行（`candidate`）と各経路の一致を示します。全組と初回HTTPの安定性を確認し、さらに4行と2行の入力・生成・キャッシュのトークン数が全件一致したときだけ、集計に `paired` が出ます。
- `paired` では周ごとの生成合計（`generationMS`）、往復合計（`roundMS`）、起動込み（`includingLoadMS`）を比較します。`savedPercent` は各周の（4行の時間 − 2行の時間）÷ 4行の時間 × 100、`medianSavedPercent` はその中央値です。正の値が短縮です。全経路が同じ誤りを返しても比較値は出ます。`accurate` が偽の結果は原因調査に限って使います。

### 2ページ同時生成を比較する

Apple Siliconで上記の専用プロセス、比較CLI、合成2ページを準備します。入力は内容の異なる2ページです。実測中は別のGPU試験を実行しないでください。

```sh
Scripts/benchmark_iq3.sh --pair
.build/ocr-engine/compare-engine .build/ocr-engine/arm64/aozora-engine \
  .build/inference/runtime .build/ocr-engine/corpus 3 --compare-pair \
  > .build/ocr-engine/pair.jsonl
python3 Scripts/summarize_engine.py .build/ocr-engine/pair.jsonl --rounds 3 --pages 2
```

単体試験の `serial` は同じコマンドバッファでベクトルを1本ずつ2回実行します。`grid` は既存のMetal関数で2本を一括処理します。`shared` は [実験用の関数](../Engine/iq3-pair.h) で重みの復元を共有し、各ベクトルの積和を別々に保持します。各方式ともSIMDグループ当たり4行です。`median_gpu_us` は2本分のGPU時間、`median_saved_percent` は同じ試行の逐次処理からの短縮率の中央値です。どちらか一方でもビット差が出れば試験は終了コード1を返します。

実モデルは専用プロセスの通常のバッチ処理を使います。各周で逐次と同時の順番を入れ替え、各方式でプロセスを新しく起動します。同時生成のみ `AOZORA_PAGE_PAIR=1` を設定し、独立した2要求を別スロットに渡します。各スロットに8192トークンを確保し、ページごとに出力文法と停止判定を維持します。単体試験の共有関数と2行処理は使用しません。

- 比較ログは1周1行です。`serial` と `pair` の `firstMS` は先頭ページを受け取るまで、`totalMS` は両方を受け取るまでの経過時間です。応答は原稿順に返します。同時処理の各ページの `elapsedMS` は共通の送信開始時点からの累積時間なので合算しません。`loadMS` は起動時間、`peakRSSBytes` は専用プロセスの最大RSSです。
- `pairedDecodes` は両スロットが生成中の2トークン一括処理の回数です。0または欠落なら試験は無効です。`sameOutput` はページ単位の最終出力と終了理由の一致、`baselineStable` は初周の逐次処理との一致です。出力が変われば集計で短縮率を出しません。正解基準による合否は別に確認します。
- 入力キャッシュの再利用条件はスロット数によって変わります。時間差は2ページを処理する方式全体の差として読みます。モデルを使わない回帰試験は `Scripts/build_engine_comparison.sh --test` と `python3 -B Scripts/test_summarize_engine.py` です。

### 6ページで先頭優先と全ペアを比較する

Apple Siliconで専用プロセスと比較CLIをビルドし、[合成6ページ](#合成原稿の事前検査)を用意します。

```sh
.build/ocr-engine/compare-engine .build/ocr-engine/arm64/aozora-engine \
  .build/inference/runtime .build/ocr-engine/extended 3 --compare-book \
  > .build/ocr-engine/book.jsonl
python3 -B Scripts/summarize_engine.py .build/ocr-engine/book.jsonl --rounds 3 --pages 6
```

各方式でプロセスを起動し、6ページを通してモデルを保持します。グループごとに全応答を原稿順に受信してから次へ進みます。2スロットを使う場合も1枚だけのグループを送れます。

| 方式 | グループ（ページ番号） | スロット |
|---|---|---:|
| 逐次 `serial` | 1、2、3、4、5、6 | 1 |
| 全ペア `pairs` | 1と2、3と4、5と6 | 2 |
| 先頭優先 `firstThenPairs` | 1、2と3、4と5、6 | 2 |

[実行順](../Scripts/EngineComparison/BookTrial.swift) は3周で各方式が先頭・中間・最後を1回ずつ担当します。出力は方式ごとに6ページを完了してから1行、3周で9行です。各ページの送信本文はCLI起動中固定します。`matchesInitialSerial` は初周の逐次処理と最終JSON・終了理由が一致したかを示します。正解との比較は [合成原稿の品質検査](#合成6ページの誤りを切り分ける) と同じです。

- `deliveredMS` は送信開始から各ページを受信するまでの累積時間です。先頭の値が `firstMS`、末尾が `totalMS` です。モデル起動は `loadMS`、その後の品質検査と保存は時間に含めません。`measurement.elapsedMS` は各グループ開始からの経過時間で、同時処理では足し合わせません。
- `groupSizes` はグループの枚数、`pairedDecodes` は2枚のグループごとの同時生成回数です。比較では正の回数を必須とし、実行中に片方だけが終了しても、もう一方の結果が届くまで待ちます。パイプ切断や順序違反の場合は当該方式の未完の行を出力しません。
- 集計は全方式の全出力が基準と一致した場合に、各方式の逐次に対する同一周内の短縮率を出します。不一致時も `matchesByPage`、`qualityByPage` と時間の実測値を確認できます。欠落したログを少ない周回数に読み替えて採否を決めないでください。

### IQ3_XXSの共有関数とMMAを直接比較する

Apple Siliconで `Scripts/build_ocr_engine.sh` を実行した後、他のGPU試験を止めて以下を実行します。出力先には新しい作業用ディレクトリを使います。

```sh
(
  set -e
  dir=$(mktemp -d .build/iq3-mma.XXXXXX)
  echo "$dir"
  for round in 1 2 3; do
    rc=0
    Scripts/benchmark_iq3.sh --pair-mma > "$dir/$round.csv" || rc=$?
    echo "round=$round exit=$rc"
    case "$rc" in
      0|1) test "$(wc -l < "$dir/$round.csv")" -eq 55 ;;
      *) exit "$rc" ;;
    esac
  done
)
```

[単体試験](../Engine/benchmark-iq3.mm)は生成済みの `ggml-metal-embed-mul_mv_mma.metal` から実測した関数を読み込みます。b13743の対象形状に合わせ、8 SIMDグループ、32 × 8スレッド、624 × 1グループ、共有メモリ8192バイト、加算融合なしで起動します。8グループを使えない端末では停止します。共有関数は従来の `--pair` と同じ実装です。

各周とも固定シードの合成重み1組と右入力3組を使用します。入力ごとに各関数を初回照合後に18回ずつ予熱し、先に実行する関数を交互に変えて18回ずつ計測します。出力は毎回初期化し、各関数の初回結果と全ビット照合します。1行が同じ入力の2関数の測定対です。

- `mma_us` と `shared_us` は2ベクトル分のGPU時間です。短縮率は行ごとに `100 * (mma_us - shared_us) / mma_us` を計算し、54行の中央値を取ります。
- `different_f32` は39,936個の出力中でビットが異なる要素数、`max_abs` は最大絶対差、`relative_l2` は差のL2ノルムをMMA出力のL2ノルムで割った値です。同じ入力の18行では初回照合の値を繰り返します。
- 終了コード0は全ビット一致、1はMMAとの不一致、2は計測失敗です。非有限値、出力の再現失敗、共有関数と従来の `grid` の不一致も計測失敗です。1の場合も速度は集計できますが、実モデル試験に進む条件を満たしません。

### IQ3_XXSのMMAタイル数を比較する

Apple Siliconで `Scripts/build_ocr_engine.sh` を実行後、他のGPU試験を止めて実行します。

```sh
(
  set -e
  dir=$(mktemp -d .build/iq3-tiles.XXXXXX)
  echo "$dir"
  for round in 1 2 3; do
    Scripts/benchmark_iq3.sh --mma-tiles > "$dir/$round.csv"
    test "$(wc -l < "$dir/$round.csv")" -eq 55
  done
)
```

[単体試験](../Engine/benchmark-iq3.mm)では同一ライブラリから `kernel_mul_mv_mma_iq3_xxs_f32_nt{4,2,1}_rt1` の3関数を起動します。重みと右入力は上の直接比較と同じです。8 SIMDグループ、加算融合なしで固定し、タイル数に合わせて起動グループ数と共有メモリ量を変えます。

| タイル数 | 担当行数 | 起動グループ数 | 共有メモリ/グループ |
|---|---:|---:|---:|
| 4 | 32 | 624 | 8192バイト |
| 2 | 16 | 1248 | 4096バイト |
| 1 | 8 | 2496 | 2048バイト |

各入力で初回の全39,936要素を4タイルとビット比較します。予熱18回と本測定18回では各関数の出力を毎回その関数の初回と照合します。各区間で実行順の全6通りを3回ずつ使います。終了コード0は全ビット一致、1はタイル間の不一致、2は不安定な出力や計測失敗です。

CSVの1行は同一入力の3関数の測定です。`order` の421は4、2、1タイルの順を表します。`nt*_us` は2ベクトル分のGPU時間、`nt*_different_f32` は初回の4タイルとの不一致要素数です。増加率は行ごとに `100 * (候補時間 - nt4_us) / nt4_us` を求めてから中央値を取ります。

### IQ3_Sの主要2形状でMMAタイル数を比較する

Apple Siliconで `Scripts/build_ocr_engine.sh` を実行後、他のGPU試験を止めて実行します。

```sh
(
  set -e
  dir=$(mktemp -d .build/iq3-s-tiles.XXXXXX)
  echo "$dir"
  for round in 1 2 3; do
    Scripts/benchmark_iq3.sh --mma-tiles-s > "$dir/$round.csv"
    test "$(wc -l < "$dir/$round.csv")" -eq 109
  done
)
```

[単体試験](../Engine/benchmark-iq3.mm)は `kernel_mul_mv_mma_iq3_s_f32_nt{4,2,1}_rt1` を使います。CSVの `columns,rows` は重みの形状です。各周とも下表の順に各54組を測定します。重みは各形状で57,108,480バイトの合成IQ3_S、右入力はF32の2ベクトルです。

| 重み | 右入力 | 出力要素数 | 起動グループ数（4 / 2 / 1タイル） |
|---|---|---:|---:|
| 6656 × 19968 | 6656 × 2 | 39,936 | 624 / 1248 / 2496 |
| 19968 × 6656 | 19968 × 2 | 13,312 | 208 / 416 / 832 |

両形状とも8 SIMDグループで、共有メモリ量、予熱、実行順、照合方法、終了コードは[IQ3_XXSのタイル数比較](#iq3_xxsのmmaタイル数を比較する)と共通です。測定値は形状ごとに集計し、各行の4タイルを基準にします。

### Muse GlimmerのIQ3_S形状別MMAを比較する

Apple Siliconで[専用推論エンジンの比較](#専用推論エンジンの比較)のビルドと合成2ページの準備を済ませます。GPU試験は一つずつ実行します。

```sh
(
  set -e
  dir=$(mktemp -d .build/iq3-fixed.XXXXXX)
  echo "$dir"
  for round in 1 2 3; do
    Scripts/benchmark_iq3.sh --mma-fixed-s > "$dir/$round.csv"
    test "$(wc -l < "$dir/$round.csv")" -eq 217
  done
)
```

[形状別関数](../Engine/iq3-mma-fixed.h)は、読み込んだb13743のMMAテンプレートから別名のMetal関数を作ります。`args.ne00 / 64` をテンプレート引数で固定し、現行の関数も同じライブラリに残します。生成済みシェーダーのファイルは変更しません。どちらもIQ3_S、F32入力2本、4タイル、8 SIMDグループ、加算融合なしです。

| 重みの形状 | 64要素の区間数 | Metal関数 |
|---|---:|---|
| 6656 × 19968 | 104 | `aozora_iq3_s_6656x19968_nt4_rt1` |
| 19968 × 6656 | 312 | `aozora_iq3_s_19968x6656_nt4_rt1` |

[単体試験](../Engine/benchmark-iq3.mm)は形状ごとに固定シードの合成重みと右入力3組を使用します。各入力で初回の出力全要素をビット照合し、各関数18回の予熱と36回の測定で初回出力との一致を確認します。先行する関数を交互に変えます。`different_f32` は初回の不一致要素数です。形状ごとに各行の `100 * (stock_us - fixed_us) / stock_us` の中央値を求めます。終了コード0は全ビット一致、1は関数間の不一致、2は不安定な出力や計測失敗です。

#### 6656列の実モデル比較

```sh
.build/ocr-engine/compare-engine .build/ocr-engine/arm64/aozora-engine \
  .build/inference/runtime .build/ocr-engine/corpus 4 --compare-fixed-s \
  > .build/ocr-engine/fixed-s.jsonl
python3 -B Scripts/summarize_engine.py .build/ocr-engine/fixed-s.jsonl --rounds 4 --pages 2
```

両方式とも2スロットで、各周で起動順を反転します。候補のみ `AOZORA_PAGE_PAIR=fixed` を設定し、両スロットが生成中の6656 × 19968だけで専用関数を使用します。入力評価、単独生成、逆形状は現行経路を維持します。演算ごとのGPU同期は行いません。比較CLIは専用関数の呼び出しがない場合に停止します。集計では[現行モデルの診断](validation.md#同時生成で切り替わる関数)に基づき、同時生成1ステップに56回の呼び出しを確認します。モデル変更時にはこの回数を再確認してください。

`firstMS` は先頭ページ受信まで、`totalMS` は2ページ目受信までの時間です。両者は重なるため合算しません。`includingLoadMS` は起動込みです。比較と集計の終了コードは0が一致かつ正解照合合格、1が出力差、2が計測失敗、3が出力一致かつ正解照合不合格です。3でも速度を集計できます。

### 2トークン生成のMetal診断

Apple Siliconで[専用推論エンジンの比較](#専用推論エンジンの比較)のビルドと合成2ページの準備を済ませてから実行します。試行回数の引数は付けません。

```sh
.build/ocr-engine/compare-engine .build/ocr-engine/arm64/aozora-engine \
  .build/inference/runtime .build/ocr-engine/corpus --profile-pair \
  > .build/ocr-engine/pair-metal.jsonl
python3 -B Scripts/summarize_engine.py .build/ocr-engine/pair-metal.jsonl --rounds 1 --pages 2
```

同じ送信本文で診断あり、なしの順に2ページずつ同時処理し、各ページの最終JSONのバイト列と終了理由を照合します。出力が異なると終了コード1、計測不足や不正な記録は2、出力が一致しても正解との厳密な照合に不合格なら3です。3でも集計できます。

- `both` は別々のスロットで各1トークンを生成したステップ、`tail` はその後に片方だけが生成し、もう一方が空いたステップです。画像とプロンプトの評価は除き、各区間の9、25、41回目を抽出します。両区間とも最低9回必要です。
- `groups` の `calls` と `gpuMS` は抽出した全ステップの累計です。1ステップ平均は `sampledSteps` の要素数で割ります。`functions` は実際に呼ばれたMetal関数の順序です。複数関数を含む演算でもGPU時間は一度だけ加算します。`dispatches` は関数の呼び出し総数です。
- `matrixBytesPerStep` は行列積の左入力サイズを実行回数で重み付けした1ステップ分の合計です。実際のメモリ転送量は測っていません。演算ごとに同期するため、通常処理の速度比較には使えません。

保存済みの[測定記録](metal-pair-20261230.json)を再集計するには次を実行します。今回の記録では終了コード3になります。

```sh
python3 -m json.tool --compact docs/metal-pair-20261230.json | \
  python3 -B Scripts/summarize_engine.py /dev/stdin --rounds 1 --pages 2
```

## 挿絵OCRの実モデル試験

オリジナルの図形と縦書き本文を使う合成原稿は、`swift Scripts/generate_illustration_fixture.swift /tmp/aozora-illustrations`で生成します。上記のOCR検証CLIをビルドし、`mixed.png`と`illustration.png`をそれぞれ入力してください。`--output`を指定すると、登録した挿絵を含むプロジェクトの保存・再読込を検査し、TXT・Markdown・PNGを出力します。

OCRプロンプト版は2、ランタイム検証手順版は3です。挿絵の応答形式を追加したため、手順版2の実モデル合格記録は現行版の合格として流用しません。旧手順での評価結果は検証記録に履歴として保持します。

### 同じ2スロットを比較する

合成2ページと比較CLIを準備し、他のGPU試験やビルドを終えてから実行する。

```sh
.build/ocr-engine/compare-engine .build/ocr-engine/arm64/aozora-engine \
  .build/inference/runtime .build/ocr-engine/corpus 4 --compare-aa > .build/aa.jsonl
python3 -B Scripts/summarize_engine.py .build/aa.jsonl --rounds 4 --pages 2
```

既存の固定形状比較と同じログ形式で、`experiment=compare-aa` のときだけ `stock` がA、`fixed` がBを表す。どちらも通常の2スロットで `fixedCalls` は0。奇数周はAB、偶数周はBA。各回プロセスを起動し、診断・再試行なしで同じ本文を送る。初回の起動時間を含む値は `includingLoadMS`、モデル読み込み後の2ページ完了は `totalMS`。2回目以降もプロセス間でモデルは共有しない。OSのファイルキャッシュは制御しない。

`generation1MS` と `generation2MS` は各スロットの生成時間で、一部重なる。入力・キャッシュ・生成トークン数や同時生成回数が異なると `sameWork=false` になり、周別の速度差を集計しない。最終JSON・終了理由の一致と正解判定は別に確認する。

### 実GGUFの配置と2スロットOCRの比較

Apple Siliconで専用ワーカーと比較CLIを再ビルドする。`model` はアプリで使うMuse Glimmer UD-IQ2_MのGGUFのパス。元ファイルは読み取り専用。単体試験は独立に実行する。

```sh
Scripts/benchmark_iq3.sh --iq3-s-index "$model" > .build/index.csv
Scripts/benchmark_iq3.sh --iq3-s-repack "$model" > .build/repack.csv
for r in 1 2 3; do
    Scripts/benchmark_iq3.sh --iq3-s-metal "$model" > ".build/layouts$r.csv" || break
done
```

インデックスは型・形状・用途と個数を検査する。変換は標準コピー、フィールド別、4行単位からの復元を全バイト照合する。Metal試験は全行列で1入力と2入力を分け、各行列につき予熱後に6順列を測る。`order` の0、1、2は標準、フィールド別、4行単位。全ビット一致で終了コード0、不一致1、測定失敗や出力の不安定性は2。1または2の試行は速度比較に使わない。

合成2ページで対象関数の使用を検査する。計数は診断だけで行う。MMAは同時生成1回につき56回、単一用は残りのページを生成するときに呼ばれる。変換が完了しなければ比較CLIは停止する。

```sh
cli=.build/ocr-engine/compare-engine
worker=.build/ocr-engine/arm64/aozora-engine
runtime=.build/inference/runtime
corpus=.build/ocr-engine/corpus
"$cli" "$worker" "$runtime" "$corpus" 1 --check-repack > .build/pack-check.jsonl
"$cli" "$worker" "$runtime" "$corpus" 4 --compare-repack > .build/pack4.jsonl
python3 -B Scripts/summarize_engine.py .build/pack4.jsonl --rounds 4 --pages 2
```

診断では候補だけを起動し、正解を照合する。比較では奇数周に標準を先に、偶数周に候補を先にする。1条件につき1行を記録する。合成6ページの正解照合には拡張版の原稿を指定し、2ページずつ同じプロセスで処理する。診断・比較とも正解不合格なら出力一致時の終了コードは3。診断の自己比較は実装間の一致を示さない。

- `loadMS` はプロセス起動から準備完了までで、変換 `packMS` を含む。`deliveredMS` は準備完了後から原稿順の各ページ受信まで。`pairImageMS` は2ページごとの画像エンコード時間の合計。入力評価と生成の各スロット時間は重なり得る。
- `pressureWarning` はCLIが試行中に受け取ったメモリ圧迫の警告または重大通知の有無。通知がなくても圧迫がなかったとは断定できない。`peakRSSBytes` はワーカーの最大RSS。
- `sameOutput` は初回標準との最終JSON・終了理由・生成数の一致。集計は実行順と本文ハッシュを検査し、処理量または出力に差がある場合は速度差を出さない。別のCLI起動の結果は混ぜない。
