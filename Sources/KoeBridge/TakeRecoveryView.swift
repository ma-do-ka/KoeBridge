#if os(macOS)
import SwiftUI
import KoeBridgeCore

struct TakeRecoveryView: View {
    @ObservedObject var controller: VoiceController
    @Environment(\.dismiss) private var dismiss
    @State private var selectedID: UUID?
    @State private var pendingDiscard: TranscriptRecord?
    @State private var notice = ""

    private var rows: [TranscriptRecord] {
        controller.history.filter { TakeRecovery.disposition($0) != .omitted }
    }

    var body: some View {
        let items = rows
        let selected = selectedID.flatMap { TakeRecovery.unique($0, in: controller.history) }
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("復旧箱").font(.title2).bold()
                Spacer()
                Button("閉じる") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("元の履歴を表示しています。未保存の結果はアプリ終了で失われます。")
                .font(.callout)
            if !controller.historyProblem.isEmpty { Text(controller.historyProblem).foregroundStyle(.red) }
            if let rejected = controller.rejectedHistoryText {
                Button("上限を超えた最新の結果をコピー") {
                    controller.takeRecoveryIntent = nil
                    notice = TextInsertion.copy(rejected) ? "コピーしました。" : "コピーできませんでした。もう一度お試しください。"
                }
            }
            if items.isEmpty {
                if !controller.historyProblem.isEmpty || controller.rejectedHistoryText != nil {
                    ContentUnavailableView("一覧に表示できる復旧項目がありません", systemImage: "exclamationmark.triangle",
                                           description: Text("上の履歴の警告や未保存の結果を確認してください。"))
                } else {
                    ContentUnavailableView("復旧待ちの文章はありません", systemImage: "tray",
                                           description: Text("入力できなかった文章や確認が必要な文章をここに表示します。"))
                }
            } else {
                HStack(alignment: .top, spacing: 14) {
                    List(selection: $selectedID) {
                        ForEach(Array(items.enumerated()), id: \.offset) { _, item in
                            VStack(alignment: .leading, spacing: 4) {
                                Text(item.recordedAt.formatted(date: .abbreviated, time: .standard))
                                    .font(.caption)
                                Text(item.delivery.label).lineLimit(3)
                                if !controller.isHistorySaved(item.id) { Text("未保存・起動中のみ").bold() }
                            }
                            .accessibilityElement(children: .combine)
                            .tag(item.id)
                        }
                    }.frame(width: 222).accessibilityLabel("録音日時と復旧理由")
                    if let selected {
                        VStack(alignment: .leading, spacing: 10) {
                            ScrollView {
                                VStack(alignment: .leading, spacing: 8) {
                                    Text(selected.delivery.label).font(.headline)
                                    if let detail = selected.deliveryDetail {
                                        Text(DictationDelivery.displayDetail(detail, saved: controller.isHistorySaved(selected.id)))
                                    }
                                    if TakeRecovery.disposition(selected) == .inspect {
                                        Text("途中・保留・受理未確認などのため再挿入はできません。入力済みの範囲と内容を照合し、不足分だけ貼り付けてください。")
                                    } else {
                                        Text("「再挿入を準備」では送信しません。2分以内に入力欄を選び、メニューバーのKoeBridgeを右クリックして「復旧箱から再挿入」を選んでください。")
                                    }
                                    Divider()
                                    Text(verbatim: selected.text).textSelection(.enabled)
                                }.frame(maxWidth: .infinity, alignment: .leading)
                            }
                            HStack {
                                if TakeRecovery.disposition(selected) == .manual {
                                    Button("再挿入を準備") {
                                        guard !controller.hasPendingWork,
                                              let intent = TakeRecovery.Intent(for: selected.id, rows: controller.history,
                                                                               revision: controller.historyRevision) else {
                                            notice = "入力処理が終わってから項目を選び直してください。"; return
                                        }
                                        controller.takeRecoveryIntent = intent
                                        notice = ""
                                    }.accessibilityHint("まだ送信しません。入力先を選びメニューから確定します。")
                                }
                                Button("全文をコピー") {
                                    guard let current = TakeRecovery.unique(selected.id, in: controller.history), current == selected else {
                                        notice = "履歴が変わりました。選び直してください。"; return
                                    }
                                    controller.takeRecoveryIntent = nil
                                    notice = controller.copyRecord(current) ? "コピーしました。" : "コピーに失敗しました。もう一度お試しください。"
                                }
                                Spacer()
                                Button("破棄…", role: .destructive) { pendingDiscard = selected }
                                    .disabled(controller.hasPendingWork)
                            }
                        }
                    } else {
                        Text(selectedID == nil ? "左から確認する文章を選んでください。" : "項目を特定できません。履歴で確認してください。")
                    }
                }
            }
            if let intent = controller.takeRecoveryIntent {
                TimelineView(.periodic(from: .now, by: 1)) { _ in
                    HStack {
                        if let row = intent.resolve(in: controller.history, revision: controller.historyRevision) {
                            Text("再挿入の準備中：\(row.recordedAt.formatted(date: .abbreviated, time: .standard))")
                        } else {
                            Text("期限切れ、または履歴が変わりました。もう一度準備してください。")
                        }
                        Button("準備を解除") { controller.takeRecoveryIntent = nil; notice = "" }
                    }
                }
            }
            if !notice.isEmpty {
                Text(notice).accessibilityLabel("操作結果：\(notice)")
            }
        }
        .padding(18)
        .frame(width: 646, height: 418)
        .alert("元の履歴からも削除しますか？", isPresented: Binding(
            get: { pendingDiscard != nil }, set: { if !$0 { pendingDiscard = nil } }
        ), presenting: pendingDiscard) { row in
            Button("履歴から削除", role: .destructive) {
                guard !controller.hasPendingWork, TakeRecovery.unique(row.id, in: controller.history) == row else {
                    notice = "履歴が変わったか、入力処理中です。削除していません。"; return
                }
                controller.takeRecoveryIntent = nil
                controller.deleteRecord(row.id)
                selectedID = nil
                notice = controller.history.contains { $0.id == row.id } ? "削除に失敗しました。履歴を確認してください。" : "履歴から削除しました。"
            }
            Button("キャンセル", role: .cancel) {}
        } message: { row in
            Text("\(row.recordedAt.formatted())の文章を削除します。取り消せません。保存音声は次回の整理対象になります。")
        }
    }
}
#endif
