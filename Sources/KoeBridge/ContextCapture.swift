#if os(macOS)
import AppKit
import Carbon
import KoeBridgeCore

struct CapturedContext {
    let source: InsertionTarget
    var appName: String?
    var selectedText: String?
    var surroundingText: String?

    @MainActor func forRecheck(registry: Set<String>?, app: Bool, selection: Bool, surrounding: Bool,
                               reads: InsertionTarget.FocusReads = .init()) -> CapturedContext? {
        var allowed = self
        if !app { allowed.appName = nil }
        if !selection { allowed.selectedText = nil }
        if !surrounding { allowed.surroundingText = nil }
        guard allowed.appName != nil || allowed.selectedText != nil || allowed.surroundingText != nil,
              source.permitsExternalSource(registry, reads: reads,
                  needsText: allowed.selectedText != nil || allowed.surroundingText != nil) else { return nil }
        return allowed
    }

    var fields: String {
        [(appName != nil ? "app" : nil), (selectedText != nil ? "selection" : nil),
         (surroundingText != nil ? "surrounding" : nil)].compactMap { $0 }.joined(separator: ",")
    }
    var prompt: String? {
        let parts = [appName.map { "アプリ名: \($0)" },
                     selectedText.map { "選択テキスト: \($0)" },
                     surroundingText.map { "周辺テキスト: \($0)" }].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: "\n")
    }
}

@MainActor enum ContextCapture {
    static func capture(target: InsertionTarget?, app: Bool, selection: Bool,
                        surrounding: Bool,
                        protectedBundleIdentifiers: Set<String>?,
                        reads: InsertionTarget.FocusReads = .init()) -> CapturedContext? {
        guard let target, app || selection || surrounding,
              target.permitsExternalSource(protectedBundleIdentifiers, reads: reads, needsText: false) else { return nil }
        let access = InsertionTarget.ExternalTextAccess()
        let selected = selection ? target.selectedContextText(externalText: access, reads: reads) : nil
        guard !access.refused else { return nil }
        if surrounding && !target.permitsExternalSource(protectedBundleIdentifiers, reads: reads) { return nil }
        let snapshot = surrounding ? target.observedSnapshot(timeout: 0.04, externalText: access, reads: reads)?.snapshot : nil
        guard !access.refused,
              target.permitsExternalSource(protectedBundleIdentifiers, reads: reads,
                                          needsText: selected != nil || snapshot != nil) else { return nil }
        return CapturedContext(source: target.removingTextSnapshot(),
            appName: app ? target.localizedName.map(ContextTextPolicy.selected) : nil,
            selectedText: selected.map(ContextTextPolicy.selected),
            surroundingText: snapshot.map {
                ContextTextPolicy.surrounding($0.text, selection: $0.selection)
            })
    }
}
#endif
