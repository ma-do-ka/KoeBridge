#if os(macOS)
import SwiftUI
import AVFoundation
import UniformTypeIdentifiers
import KoeBridgeCore

private struct MeetingTextExport: FileDocument {
    static var readableContentTypes: [UTType] { [.plainText] }
    let bytes: Data
    init(_ bytes: Data) { self.bytes = bytes }
    init(configuration: ReadConfiguration) throws { throw CocoaError(.fileReadUnsupportedScheme) }
    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        FileWrapper(regularFileWithContents: bytes)
    }
}

struct MeetingShelfView: View {
    @ObservedObject var controller: VoiceController
    @ObservedObject private var guide = PermissionGuide.shared
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var selection: UUID?
    @State private var notice = ""
    @State private var exporting = false
    @State private var file: MeetingTextExport?
    @State private var requested: TranscriptRecord?

    var body: some View {
        let rows = MeetingShelf.matches(controller.history, query: query)
        let selected = selection.flatMap { MeetingShelf.current($0, in: controller.history) }
        let hasMeetingRecords = controller.history.contains(where: MeetingShelf.isMeeting)
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("会議の記録").font(.title2).bold()
                Spacer()
                Button("閉じる") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            TextField("会議の本文を検索（複数の語句は空白で区切る）", text: $query)
                .textFieldStyle(.roundedBorder).accessibilityLabel("会議の本文を検索")
            if !controller.historyProblem.isEmpty {
                Text("履歴に問題があります。閉じて履歴画面の警告を確認してください。")
                    .fixedSize(horizontal: false, vertical: true)
            }
            if rows.isEmpty {
                if !controller.historyProblem.isEmpty && !hasMeetingRecords {
                    ContentUnavailableView("会議の記録を確認できません", systemImage: "exclamationmark.triangle")
                } else {
                    let searching = !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                    ContentUnavailableView(searching ? "一致する会議はありません" : "会議の記録はありません",
                                           systemImage: "text.magnifyingglass",
                                           description: Text(searching ? "検索語を減らしてください。" : "会議モードの終了後にここに表示します。"))
                }
            } else {
                HStack(alignment: .top) {
                    List(selection: $selection) {
                        ForEach(Array(rows.enumerated()), id: \.offset) { _, row in
                            VStack(alignment: .leading) {
                                Text(row.recordedAt.formatted(date: .abbreviated, time: .standard))
                                Text(row.isPartial ? "途中結果" : "終了")
                                if !controller.isHistorySaved(row.id) { Text("未保存・起動中のみ").bold() }
                            }.accessibilityElement(children: .combine).tag(row.id)
                        }
                    }.frame(width: 220).accessibilityLabel("会議の開始日時")
                    if let row = selected, rows.contains(where: { $0.id == row.id }) {
                        VStack(alignment: .leading, spacing: 8) {
                            ScrollView {
                                Text(verbatim: row.text).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                            }
                            Text("書き出すと、保存先に会議の全文が残ります。再開はAppleで別の記録を始め、元の会議は変更しません。")
                                .font(.callout)
                            HStack {
                                Button("テキストを書き出す…") {
                                    guard let data = MeetingShelf.export(row, in: controller.history) else {
                                        notice = "記録を確認できません。選び直してください。"; return
                                    }
                                    notice = ""
                                    file = MeetingTextExport(data)
                                    exporting = true
                                }.disabled(exporting)
                                Button("会議を再開…") { requested = row }
                                    .disabled(controller.meetingRunning || controller.hasPendingWork || exporting)
                                    .accessibilityHint("参加者の同意を確認したあと、Appleで新しい録音を開始します")
                            }
                        }
                    } else {
                        Text(selection == nil ? "左の会議を選んでください。" : "記録を特定できません。選び直してください。")
                    }
                }
            }
            if !notice.isEmpty { Text(notice).accessibilityLabel("操作結果：\(notice)") }
        }
        .padding(18).frame(width: 646, height: 418)
        .onChange(of: query) { selection = nil; notice = "" }
        .fileExporter(isPresented: $exporting, document: file, contentType: .plainText,
                      defaultFilename: "KoeBridge-Meeting.txt", onCompletion: { result in
            file = nil
            switch result {
            case .success: notice = "テキストを書き出しました。"
            case .failure: notice = "書き出せませんでした。保存先を確認してください。"
            }
        })
        .onChange(of: exporting) { _, active in if !active { file = nil } }
        .alert("参加者全員の録音同意を確認しましたか？", isPresented: Binding(
            get: { requested != nil }, set: { if !$0 { requested = nil } }
        ), presenting: requested) { row in
            Button("同意を確認して新しく録音") {
                guide.refreshFromSettings()
                guard MeetingShelf.mayResume(row, in: controller.history,
                    local: controller.requestedMode == .local, consent: true,
                    permitted: controller.canStartMeeting && guide.microphoneStatus == .authorized,
                    busy: controller.meetingRunning || controller.hasPendingWork || controller.benchRecordingActive) else {
                    notice = "履歴、Appleの選択、会議モード、マイク・画面収録の許可と録音状態を確認してください。"
                    return
                }
                controller.toggleMeeting()
                if controller.meetingRunning { dismiss() }
                else { notice = controller.status }
            }
            Button("キャンセル", role: .cancel) {}
        } message: { _ in
            Text("Appleを選択時のみ利用できます。マイクとシステム音声を新しく収録します。過去の音声や本文を送信せず、時間は0から始まります。停止はメニューバーから行ってください。")
        }
    }
}
#endif
