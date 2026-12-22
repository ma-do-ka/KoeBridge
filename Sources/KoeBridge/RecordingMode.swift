#if os(macOS)
import SwiftUI
import AppKit

@MainActor final class RecordingMode: NSObject, ObservableObject {
    static let shared = RecordingMode(pipeline: RecordingPipeline(store: .local, source: RecordingCapture(),
        version: Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "unknown",
        build: Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "unknown",
        recognize: RecordingPipeline.apple), defaults: .standard)

    enum Phase { case off, confirming, enabled, opening, ready, taking, saving }
    @Published private(set) var phase = Phase.off
    @Published private(set) var count = 0
    @Published var notice = ""
    @Published var label = ""
    @Published var sessions: [RecordSession] = []
    @Published var keys: [RecordKey] = []
    private let pipeline: RecordingPipeline
    private let defaults: UserDefaults?
    private let consentKey = "RecordingMode.approval"
    private var consent: RecordConsent?
    private var work: Task<Void, Never>?
    private var status: NSStatusItem?
    private var window: NSWindow?
    var active: Bool { [.opening, .ready, .taking, .saving].contains(phase) }

    init(pipeline: RecordingPipeline, defaults: UserDefaults? = nil) {
        self.pipeline = pipeline
        self.defaults = defaults
        super.init()
        if let data = defaults?.data(forKey: consentKey),
           let approval = try? JSONDecoder().decode(RecordConsent.self, from: data) {
            consent = approval
            phase = .enabled
        }
    }

    @objc func show() {
        if window == nil {
            let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 630, height: 540),
                styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
            w.title = "記録モード"
            w.isReleasedWhenClosed = false
            w.contentView = NSHostingView(rootView: RecordingPanel(model: self))
            w.center()
            window = w
        }
        if !active { refresh() }
        window?.makeKeyAndOrderFront(nil)
    }

    func relock() {
        if active { stop() }
        if phase == .confirming { confirm(false) }
        window?.orderOut(nil)
    }
    func request() { if phase == .off { phase = .confirming } }
    func confirm(_ allowed: Bool) {
        guard phase == .confirming else { return }
        guard allowed else { phase = .off; return }
        let record = RecordConsent(id: UUID(), accepted: .now(), version: pipeline.version)
        consent = record
        defaults?.set(try? JSONEncoder().encode(record), forKey: consentKey)
        phase = .enabled
    }
    private func indicator() {
        guard defaults != nil else { return }
        if let status { NSStatusBar.system.removeStatusItem(status); self.status = nil }
        guard active else { return }
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.title = "● 記録中 \(count)"
        let menu = NSMenu()
        menu.addItem(withTitle: "記録モード", action: #selector(show), keyEquivalent: "").target = self
        menu.addItem(withTitle: "セッション停止", action: #selector(stop), keyEquivalent: "").target = self
        item.menu = menu
        status = item
    }
    @discardableResult func open() -> Task<Void, Never>? {
        guard phase == .enabled, let consent else { return nil }
        count = 0
        notice = ""
        phase = .opening
        indicator()
        work = Task {
            do {
                try Task.checkCancellation()
                try await pipeline.open(consent)
                if !Task.isCancelled { phase = .ready }
            } catch { if !Task.isCancelled { fail() } }
        }
        return work
    }
    func begin() {
        guard phase == .ready else { return }
        do { try pipeline.begin(); phase = .taking }
        catch { fail() }
    }
    @discardableResult func finish() -> Task<Void, Never>? {
        guard phase == .taking else { return nil }
        phase = .saving
        work = Task {
            do {
                try Task.checkCancellation()
                try await pipeline.finish(number: count + 1, label: label.isEmpty ? nil : label)
                guard !Task.isCancelled else { return }
                count += 1
                label = ""
                phase = .ready
                indicator()
            } catch { if !Task.isCancelled { fail() } }
        }
        return work
    }
    private func fail() {
        stop()
        notice = "収集または保存に失敗しました。権限・機器・空き容量を確認してください。"
    }
    @objc func stop() {
        work?.cancel()
        work = nil
        pipeline.close()
        phase = consent == nil ? .off : .enabled
        label = ""
        indicator()
        refresh()
    }
    func disable() {
        consent = nil
        defaults?.removeObject(forKey: consentKey)
        stop()
    }
    func manage(_ change: (RecordingStore) throws -> Void) {
        guard !active else { return }
        do { try change(pipeline.store) }
        catch { notice = "保存データの操作に失敗しました。" }
        refresh()
    }
    func refresh() {
        let store = pipeline.store
        do {
            sessions = try store.catalog()
            keys = sessions.isEmpty ? [] : try store.rows(store.indexURL)
        } catch { notice = "保存データを読み取れません。" }
    }
    func inspect() {
        manage {
            let r = try $0.inspect()
            notice = "\(r.takes)件・cadence 不合格 \(r.failed)件・ギャップ \(r.gaps)回・欠落 \(r.missingNS / 1e6) ms"
        }
    }
}

private struct RecordingPanel: View {
    @ObservedObject var model: RecordingMode
    @State private var deletion: (() -> Void)?
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("記録モード").font(.title)
            if model.active {
                Text("● 記録中　保存済み \(model.count) 件").foregroundStyle(.red).font(.headline)
                TextField("台本（自由発話なら空欄）", text: $model.label).disabled(model.phase != .ready)
                HStack {
                    switch model.phase {
                    case .opening: Text("起動中")
                    case .ready: Button("テイク開始") { model.begin() }
                    case .taking: Button("テイク終了・保存") { model.finish() }
                    case .saving: Text("認識・保存中")
                    default: EmptyView()
                    }
                    Button("セッション停止（未保存分を破棄）") { model.stop() }
                }
            } else if model.phase == .enabled {
                Text("カメラ・マイク使用の事前了承を得た範囲内でのみ開始してください。")
                Button("セッション開始") { model.open() }
            }
            if model.phase == .off || model.phase == .confirming {
                Button("記録モードを有効にする") { model.request() }
                    .alert("この Mac での記録を許可しますか？", isPresented: Binding(
                        get: { model.phase == .confirming }, set: { _ in })) {
                        Button("了承する") { model.confirm(true) }
                        Button("キャンセル", role: .cancel) { model.confirm(false) }
                    } message: {
                        Text("開始時にカメラとマイクを使用し、顔映像・音声・認識結果をこの Mac にのみ保存します。20GB または90日で古いセッションから自動削除します（保護分を除く）。この画面からテイク別・セッション別・全件の完全削除ができます。")
                    }
            } else {
                Button("記録モードを無効にする（保存済みデータは保持）") { model.disable() }
            }
            Text(model.notice)
            Divider()
            if !model.active {
                HStack {
                    Button("検証・集計") { model.inspect() }.disabled(model.sessions.isEmpty)
                    Button("全削除") { deletion = { model.manage { try $0.deleteAll() } } }
                }
                List(model.sessions) { s in
                    HStack {
                        Text(s.start.wall_iso)
                        Button(s.protected ? "保護解除" : "保護") { model.manage { try $0.protect(s.id, !s.protected) } }
                        Button("セッション削除") { deletion = { model.manage { try $0.delete(s.id) } } }
                    }
                    ForEach(model.keys.filter { $0.session == s.id }, id: \.self) { key in
                        Button("テイク \(key.take) を削除") {
                            deletion = { model.manage { try $0.delete(s.id, number: key.take) } }
                        }
                    }
                }
            }
            Spacer()
        }
        .padding(24).frame(minWidth: 560, minHeight: 420)
        .alert("選択したデータを完全に削除しますか？", isPresented: Binding(
            get: { deletion != nil }, set: { _ in })) {
            Button("完全削除", role: .destructive) { deletion?(); deletion = nil }
            Button("キャンセル", role: .cancel) { deletion = nil }
        }
    }
}
#endif
