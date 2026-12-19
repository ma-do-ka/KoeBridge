夜間査読P1 1〜3の修正と、P2決定論テストの束ねPRです。自動テスト（CI）の実走を目的に作成しています。マージは独立確認の判定と合わせて別途判断します。

## 変更（P1、7ファイル +107/-23）
1. 保存音声の削除: `RetainedAudioStore.clear()` が履歴の音声参照を先に全消去し、列挙失敗・1件削除失敗でも参照を戻さない。参照消去の保存失敗は成功表示しない。旧「参照保持」試験5系統を新契約へ更新＋ハードリンク混在の新規試験
2. 文言: `sentUnconfirmed` を「入力は受理未確認です。入力先を確認してください」へ（旧「入力完了」）。SelfTest/CoreTests同時更新
3. 再起動: `ApplicationRelauncher.restart(spawn:terminate:reportFailure:)` の縫い目を追加し、spawn成功時のみ終了、失敗時は診断＋アラートで終了しない。実spawn/NSAppなしの試験2件

## テスト追加（P2、1ファイル +197/-0）
決定論テスト4件: RecoveryAX.configure の deadline 境界（now列注入）、MicrophoneRouteSnapshot.diagnosticFields、InputDiagnosticTrace.uptimeMilliseconds、DisplayCache 直近1件。

## 基点と検証
- base は現行 main `18562286`。P1 の元候補は起点 `022b3406` で作成され、現行 main へ無競合で適用できることを隔離クローンで確認済み（Main.swift の差分は Relauncher のみに着地）
- 公式 MECH_GATE PASS（元候補時点、test_counts UNVERIFIED）
- 公開監査 PASS（463 files）
- 独立確認: PR #186 は PASS 済み。本PR分の独立確認は並行実施中（判定は記録フォルダへ）
- NOT_RUN: 実機（再起動・実音声削除・実UI）

Risk: Medium（参照消去と終了挙動）。How to revert: このPRを閉じる／revert。
