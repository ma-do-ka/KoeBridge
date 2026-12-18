<p align="center"><img src="docs/images/koebridge-hero.webp" alt="KoeBridge：音声入力の設定画面を基にしたイメージと主な機能" width="100%" /></p>

<h1 align="center">KoeBridge</h1>
<p align="center"><strong>声を、いつもの入力欄へ。</strong><br />Macのための、Swift製・メニューバー常駐のオープンソース音声入力アプリ。</p>
<p align="center"><strong>macOS 15+</strong> · <strong>Apple Silicon / Intel</strong> · <a href="LICENSE">MIT License</a> · <a href="README_EN.md">English README</a></p>
<p align="center"><a href="#ダウンロード">ダウンロード</a> · <a href="#3ステップで音声入力">使い方</a> · <a href="#できること">機能</a> · <a href="#よく使う設定">設定</a> · <a href="#入力できないとき">困ったとき</a> · <a href="#ソースからビルド">開発者向け</a></p>

## ダウンロード

**[KoeBridge v2.1.0（Build 101）をダウンロード — macOS Universal ZIP](https://github.com/ma-do-ka/KoeBridge/releases/download/v2.1.0/KoeBridge-v2.1.0-macOS-universal-development.zip)**  
[リリース詳細](https://github.com/ma-do-ka/KoeBridge/releases/tag/v2.1.0) · [変更履歴](#最近の更新)

Release資産はZIP 1件のみで、`SHA256SUMS.txt` はありません。ZIPは10,388,767バイト、SHA-256は `4f3226ad5a3881132846eb46c53edb8d75363c57b5ff6bb40fe838ddbe264832` です。

> [!IMPORTANT]
> 更新後は **設定 → KoeBridgeについて** で「2.1.0」「ビルド：101」を確認してください。別フォルダーの旧アプリを起動し続けないようご注意ください。
>
> **配布ZIPはApple Development証明書で署名した開発版です（アドホック署名ではありません）。** Apple公証済みの配布として案内するものではないため、初回起動時にGatekeeperの警告が表示される場合があります。ダウンロード元と上記のSHA-256を確認し、不安な場合は下記の手順でソースからビルドしてください。起動中のKoeBridgeを終了し、現在のアプリを退避してから入れ替えてください。macOSの権限を再度求められる場合があります。OSの保護機能をまとめて無効化しないでください。

### 30秒でわかるKoeBridge

<p align="center"><img src="docs/images/koebridge-intro-inline.webp" alt="KoeBridgeの紹介映像：音声入力の流れと認識方式の設定画面（30秒・無音・繰り返し再生）" width="100%" /></p>

> このアニメーションは実際の画面をもとに編集した**紹介イメージ**で、音声付きの動画プレイヤーではありません。入力速度・認識精度・入力成功率の実測デモではありません。利用前に上記の開発版の注意事項と、下記の動作環境をご確認ください。

### 動作環境

| 項目 | 内容 |
| --- | --- |
| OS | **macOS 15以降** |
| Mac | Apple Silicon / Intel |
| Gemini認識 | インターネット接続と本人のGemini APIキーが必要（API利用料は別途） |
| AmiVoice認識 | インターネット接続と本人のAmiVoice APIキーが必要（API利用料は別途）。[AmiVoice連携の詳細](docs/amivoice-and-benchmark.md) |
| Apple認識 | 対応するMac・言語・オンデバイス認識環境が必要。Gemini APIキーは不要 |
| 権限 | マイク、アクセシビリティ、入力イベント送信などの許可が必要。選ぶ録音キーによって入力監視も必要 |

### 使用しているヘッドセット

開発・日常の音声入力では、次のヘッドセットを使用しています。

| メーカー・型番 | 接続方式 |
| --- | --- |
| **SENNHEISER ADAPT 130 USB II** | USB接続（有線） |
| **SHOKZ OpenComm2 UC 2025** | MacへBluetoothで直接接続（専用USBアダプターは不使用） |

使用機器の記録であり、すべての環境での動作を保証する一覧ではありません。Bluetooth接続時のマイク準備時間や連続使用時の安定性は、引き続き確認しています。

## 3ステップで音声入力

1. **入力欄をクリック** — ChatGPT、メモ、エディターなど、文字を入れたい欄を選ぶ。
2. **録音キーを押して話す** — 初期設定や選択したショートカット（F8など）で録音開始。
3. **同じキーでもう一度押す** — 録音を確定し、認識した文章を元の入力欄へ直接入力するよう試みます。

録音を止めた直後に次の録音も開始できます。入力先が変わった場合や入力を安全に確認できない場合は誤入力を防ぐため中止し、**直近10件の履歴から全文をコピー**できます。すべてのアプリでの自動入力を保証するものではありません。

## できること

| 機能 | 内容 |
| --- | --- |
| **3種類の音声認識** | Gemini 3.5 Transcribe Live／AmiVoice（クラウド）／Appleオンデバイスを切替 |
| **録音ショートカット** | F8、右Commandなどから選択。開始と終了は同じキー |
| **連続音声入力** | 確定を待たずに次の録音を始め、入力順序と入力先を安全に照合 |
| **文章スタイル** | 逐語／読みやすく／AIエージェント指示を選択（完全な認識精度は保証しません） |
| **専門用語の補助** | 登録語と開発・IT用語を独立してON/OFF。両方OFFなら候補を送信しません |
| **文脈チェック** | 句読点の限定補正と任意の音声再照合を個別に選択。音声再照合は追加の通信・料金が発生 |
| **履歴・利用統計** | 直近10件からコピー。試行回数・音声処理時間・報告されたトークン数を確認 |
| **入力失敗の調査** | 診断記録ON時のみ、送信・反映確認の重要記録を優先保持。録音IDごとの要約でBuild・入力先・送信状況・終了理由を追跡 |
| **無音の誤入力対策** | Mac内の音分類器で発話を確認。音量だけでは候補表示・自動入力を許可せず、不確かな認識結果は履歴で確認 |

**設計上の方針：** SwiftとmacOSの標準フレームワークを中心に使用。Electron、常駐Webサーバー、別途Python常駐プロセスは不要です。速度・CPU・メモリが他製品より優れているという実測上の保証はありません。

## よく使う設定

メニューバーの **KoeBridge → 設定…** から開きます。

| やりたいこと | 設定する場所 |
| --- | --- |
| 認識方式をGemini／AmiVoice／Appleで変更 | **音声入力 → 文字起こしの方法** |
| 録音キーを変更 | **ショートカット → 録音の開始・終了キー** |
| 自動入力のON/OFF | **音声入力 → 認識した文章を自動入力する** |
| Gemini APIキーを登録・削除 | **AI・Gemini → Gemini APIキー**（macOSキーチェーン保存） |
| AmiVoice APIキーを登録・削除 | **AmiVoice → AmiVoice APIキー**（macOSキーチェーン保存） |
| スタイルや専門用語・文脈チェックを変更 | **AI・Gemini → 文字起こしスタイル／専門用語の補助** など |
| 権限の状態を確認 | **権限** |
| 保存した文章をコピー | メニューバーの **認識履歴（直近10件）…** または **履歴とデータ → 文字起こし履歴** |
| 不具合調査の記録をON/OFF | **履歴とデータ → 問題調査用の記録を残す**（初期OFF） |
| 利用量を確認 | **履歴とデータ → 認識エンジンの利用回数** |
| 更新情報を確認 | **KoeBridgeについて → アップデート**、またはメニューバーの更新確認 |

## 話していないのに単語が出るとき

Build 29の音量・変動による判定では環境音も通過できたため、**Build 30でMac内のSoundAnalysisによる発話分類へ置き換えました。** 発話確認前の候補表示と自動入力を止め、Geminiへの発話開始通知も最初の送信対象音声まで遅らせます。発話後の考える間を無音だけで区切る変更ではありません。

分類器にも誤検出・見逃しがあります。本人の声とテレビ・他人の声を区別する機能ではありません。小声・短い発話など不確かな音声は録音停止後に認識へ渡し、結果が得られれば履歴で確認できます。最初の候補表示は分類を待つため遅れる場合があります。

「GitHub」など特定の語を禁止してはいません。用語補助の設定は維持されます。診断をONにすると、本文や音声ではなく分類状態・スコア・許可結果を記録します。[Build 30の修正と検証範囲](docs/releases/v1.1.3.md)。現行版でもこの無音対策を維持しています。

## 入力できないとき

「認識されたのに、カーソルのある欄へ文字が入らない」場合は、次の順番で確認してください。

1. **録音開始前**に目的の入力欄が選択されていたか、終了まで別のウィンドウへ移動していないか確認。
2. **設定 → 権限** でアクセシビリティ・入力イベント送信などを確認。更新後は再許可が必要な場合があります。
3. 認識した文章は **認識履歴（直近10件）** からコピー可能。送信されたが受理不明の文を自動で再送しないため、二重入力を避けられます。
4. 失敗が繰り返される場合のみ、**設定 → 履歴とデータ →「問題調査用の記録を残す」** をONにして再現。`~/Library/Logs/KoeBridge.log`（あれば `.1`・`.2` も）、マイクの問題では `KoeBridge-mic.log`（あれば `.1`〜`.7` も）を確認してください。時刻が不明でも、`input_summary v=2` から録音ごとの入力先・終了理由を探せます。

診断に記録するのは入力先アプリ識別子、macOSの応答番号、照合結果、処理時間、発話分類の数値などです。**認識本文・入力欄の本文・音声・APIキー・ウィンドウ名・URLは記録しません。** ログはMac内に保存され、自動送信されません。現在の保存容量は設定画面の「履歴とデータ」に表示されます。[詳細な調査手順](docs/input-diagnostics.md) · [v1.1.4の記録保持・要約](docs/releases/v1.1.4.md)。

## クラウド認識API・料金・プライバシー

- **Geminiモード**：録音した音声をGoogle APIへ送信します。APIキーはユーザー自身が発行し、KoeBridgeの設定画面からキーチェーンに保存します。API利用料金や利用上限はGoogle側の契約によります。
- **AmiVoiceモード**：録音した音声をAmiVoiceのクラウドへ送信します。音声認識の接続先は `nolog`（ログ保存なし）エンドポイントで、APIキーはユーザー自身が発行し、設定画面からキーチェーンに保存します。任意の語彙自動同期を有効にした場合の送信内容は、設定画面の説明を確認してください。利用料金や利用上限はAmiVoice側の契約によります。[AmiVoice連携の詳細](docs/amivoice-and-benchmark.md)
- **Appleオンデバイスモード**：対応環境ではMac内で認識します。Gemini APIキーは不要です。
- **発話分類**：Mac内で処理し、分類のための外部API呼び出しは追加しません。停止後の復旧を含め、Gemini認識に渡した音声には通常のAPI利用料が発生し得ます。
- **履歴**：直近500件の認識本文をMac内に**平文**で保存します。不要な履歴は削除できます。音声保存は初期値OFFの個別設定で、履歴JSONとは別のWAVに保存します（7日／合計250 MB／1件14 MB PCM以内）。[会議モード・音声保存と再文字起こし](docs/meeting-and-retention.md)。
- **Google AI Proのクレジット**：加入だけでGemini APIが無料になるわけではありません。クレジット種別と請求先・API対象可否は[Googleの課金案内](https://ai.google.dev/gemini-api/docs/billing?hl=ja)と本人の請求画面で確認してください。

KoeBridgeにはクラウド認識API支出の自動上限設定はありません。[料金の試算と注意点](docs/cost-estimate.md) · [SECURITY.md](SECURITY.md)

## ソースからビルド

開発版ZIPを使わず、自分のMacでビルドしたい場合の手順です（Swift / Xcode Command Line Toolsが必要）。

```bash
# Command Line Toolsを未導入の場合だけ
xcode-select --install

# 公式リポジトリを取得（同名フォルダが既にある場合は実行しない）
git clone https://github.com/ma-do-ka/KoeBridge.git
cd KoeBridge

# テスト、ビルド、署名検証、起動
bash scripts/verify_and_build.sh --open
```

`dist/KoeBridge.app` が生成されます。通常ビルドは適切な署名証明書が見つからない場合に停止します。**個人の開発テストでアドホック署名を明示的に許可する場合のみ**、次を使用してください。

```bash
KOEBRIDGE_ALLOW_ADHOC=1 bash scripts/verify_and_build.sh --open
```

既存のクローンで作業している場合は変更を保護したうえで `git pull --ff-only origin main` を行ってください。既存アプリやローカル変更を無断上書きしないでください。

<details>
<summary><strong>開発者向け：個別テスト・構成・注意事項</strong></summary>

```bash
swift test --parallel
swift run -c release KoeBridgeSelfTest
```

- `Sources/KoeBridge/`：macOSアプリ・設定・録音・文字入力
- `Sources/KoeBridgeCore/`：共通の認識・履歴・入力安全性ロジック
- `Tests/`：Swift Testing。GitHub Actionsでもビルドと回帰テストを実行
- `scripts/verify_and_build.sh`：Swift Testingを使える場合に実施し、別途自己テストとアプリ生成を行います

手元の署名・OS権限・入力先アプリの対応状況はCIから保証できません。[テストの範囲](TEST_REPORT.md)
</details>

## 最近の更新

| バージョン | 主な変更 |
| --- | --- |
| **[v2.1.0 / Build 101](https://github.com/ma-do-ka/KoeBridge/releases/tag/v2.1.0)** | 現行の開発版リリース。配布資産と注意事項は上記「ダウンロード」とリリースページを参照 |
| **[v1.1.4 / Build 31](docs/releases/v1.1.4.md)** | 入力診断の送信計画・照合予定値などを優先保持。録音ごとの要約を追加。入力の安全判定は変更なし |
| **[v1.1.3 / Build 30](docs/releases/v1.1.3.md)** | Build 29の無音誤認識対策を再修正。Mac内の発話分類、冒頭音声の保留、候補表示・自動入力の独立確認 |
| **[v1.1.2](docs/releases/v1.1.2.md)** | 入力先の取得不能・位置変更・入力送信後の確認失敗を区別する診断を追加。AXの時間設定の残留を修正 |
| **[v1.1.1](docs/releases/v1.1.1.md)** | 録音・履歴・設定のリファクタリングと不具合修正 |
| **[v1.1.0](docs/releases/v1.1.0.md)** | 確定直後の連続入力、明示的な発話区切り、独立した補助チェック |

[すべてのリリース](https://github.com/ma-do-ka/KoeBridge/releases) · [動作検証の範囲](TEST_REPORT.md)

---

**Open Source · MIT License** — 改造、フォーク、商用利用、再配布が可能です。著作権表示とライセンス文を維持してください。  
KoeBridgeはGoogle・Appleと提携していない独立したプロジェクトです。
