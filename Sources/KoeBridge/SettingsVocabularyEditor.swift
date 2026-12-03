#if os(macOS)
import SwiftUI
import KoeBridgeCore

/// Add/edit form (GD-469 02 §1). Saving is explicit; cancelling with dirty
/// fields asks first (§3.1). Issues render inline per GD-469 03 §3.
struct AmiVoiceVocabularyEntryForm: View {
    enum Mode {
        case add
        case edit(AmiVoiceDictionaryEntry)
    }

    @ObservedObject var controller: VoiceController
    let mode: Mode
    let onDone: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var written = ""
    @State private var spoken = ""
    @State private var alternativeSpoken = ""
    @State private var className = ""
    @State private var syncMode: AmiVoiceVocabularySaveMode = .sync
    @State private var issues: [AmiVoiceVocabularyFormIssue] = []
    @State private var confirmDiscard = false
    @State private var saving = false

    private var key: AmiVoiceDictionaryProfileKey { controller.amiVoiceDictionaryProfileKey }
    private var copy: AmiVoiceVocabularyManagementCopy.Type { AmiVoiceVocabularyManagementCopy.self }
    private var family: AmiVoiceDictionaryEngineFamily { AmiVoiceDictionaryEngineFamily(engine: key.engine) }
    private var existing: AmiVoiceDictionaryEntry? {
        if case .edit(let entry) = mode { return entry }
        return nil
    }
    private var initialSyncMode: AmiVoiceVocabularySaveMode {
        existing?.engineState(for: key)?.state == .ignored ? .excluded : .sync
    }
    private var dirty: Bool {
        written != (existing?.written ?? "")
            || spoken != (existing?.spoken ?? "")
            || className != (existing?.className ?? "")
            || alternativeSpoken != ""
            || syncMode != initialSyncMode
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(existing == nil ? copy.formTitleAdd : copy.formTitleEdit)
                .font(.system(size: 15, weight: .semibold))
            formField(label: copy.formWrittenLabel, note: copy.formWrittenNote,
                      placeholder: copy.formWrittenPlaceholder, text: $written)
            if family == .hybrid {
                formField(label: copy.formReadingLabel, note: copy.formReadingNote,
                          placeholder: copy.formReadingPlaceholder, text: $spoken)
                formField(label: copy.formAlternativeReadingLabel, note: copy.formAlternativeReadingNote,
                          placeholder: copy.formAlternativeReadingPlaceholder, text: $alternativeSpoken)
            } else {
                Text(copy.columnReadingE2E)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            formField(label: copy.formClassLabel, note: copy.formClassNote,
                      placeholder: copy.formClassPlaceholder, text: $className)
            VStack(alignment: .leading, spacing: 4) {
                Text(copy.formSyncModeLabel)
                    .font(.system(size: 13, weight: .medium))
                Picker("", selection: $syncMode) {
                    Text(copy.formSyncModeSync).tag(AmiVoiceVocabularySaveMode.sync)
                    Text(copy.formSyncModeExclude).tag(AmiVoiceVocabularySaveMode.excluded)
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
                Text(copy.formSyncModeNote)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let existing,
               let source = controller.amiVoiceVocabularyManagement.learningSource(for: existing, learnedTerms: controller.learnedTerms) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(copy.formLearningSourceLabel)
                        .font(.system(size: 12, weight: .medium))
                    Text(copy.learningSourceFallback(fragment: source.originalFragment, term: source.term))
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                }
            }
            ForEach(issues, id: \.self) { issue in
                Label(issue.message, systemImage: issue.isBlocking ? "exclamationmark.circle.fill" : "exclamationmark.triangle")
                    .font(.system(size: 12))
                    .foregroundStyle(issue.isBlocking ? .red : .orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack {
                Button(copy.formCancelButton) {
                    if dirty { confirmDiscard = true } else { dismiss() }
                }
                Spacer()
                Button(saving ? copy.formSaving : saveButtonTitle) { save() }
                    .buttonStyle(.borderedProminent)
                    .disabled(saving)
            }
        }
        .padding(20)
        .frame(minWidth: 500, idealWidth: 560, maxWidth: 640)
        .onAppear {
            if let existing {
                written = existing.written
                spoken = existing.spoken ?? ""
                className = existing.className ?? ""
                syncMode = initialSyncMode
            }
            revalidate()
        }
        .alert(copy.unsavedTitle, isPresented: $confirmDiscard) {
            Button(copy.unsavedSaveAndClose) { save() }
            Button(copy.unsavedContinueEditing, role: .cancel) {}
            Button(copy.unsavedDiscard, role: .destructive) { dismiss() }
        } message: {
            Text(copy.unsavedBody)
        }
        .onChange(of: written) { _ in revalidate() }
        .onChange(of: spoken) { _ in revalidate() }
        .onChange(of: alternativeSpoken) { _ in revalidate() }
    }

    private var saveButtonTitle: String {
        if existing != nil { return copy.formSaveEditButton }
        return controller.amiVoiceDictionarySyncEnabled ? copy.formSaveAddButton : copy.formSaveAddButtonSyncOff
    }

    private func formField(label: String, note: String, placeholder: String, text: Binding<String>) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.system(size: 13, weight: .medium))
            TextField(placeholder, text: text)
                .textFieldStyle(.roundedBorder)
            Text(note)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func revalidate() {
        let management = controller.amiVoiceVocabularyManagement
        var computed = management.validateForm(
            written: written,
            spoken: spoken,
            family: family,
            excluding: existing?.id
        )
        // Same alternative-reading branch `saveManualEntry` validates, so a
        // bad 別の読み surfaces inline instead of only on Save.
        let trimmedAlt = alternativeSpoken.trimmingCharacters(in: .whitespacesAndNewlines)
        if family == .hybrid,
           !trimmedAlt.isEmpty,
           LearnedTermPolicy.normalized(trimmedAlt)
               != LearnedTermPolicy.normalized(spoken.trimmingCharacters(in: .whitespacesAndNewlines)) {
            computed += management.validateForm(
                written: written,
                spoken: trimmedAlt,
                family: family,
                excluding: existing?.id
            )
        }
        var seen = Set<AmiVoiceVocabularyFormIssue>()
        issues = computed.filter { seen.insert($0).inserted }
    }

    private func save() {
        saving = true
        Task {
            let outcome = await controller.amiVoiceVocabularyManagement.saveManualEntry(
                id: existing?.id,
                written: written,
                spoken: spoken,
                className: className,
                mode: syncMode,
                alternativeSpoken: alternativeSpoken,
                for: key
            )
            await MainActor.run {
                saving = false
                if outcome.saved {
                    let surface = AmiVoiceVocabularyManagement.normalizedWrittenForm(written)
                    onDone(controller.amiVoiceDictionarySyncEnabled
                           ? copy.savedToast(surface: surface)
                           : copy.savedToastSyncOff(surface: surface))
                    dismiss()
                } else {
                    issues = outcome.issues.isEmpty ? issues : outcome.issues
                    if issues.isEmpty {
                        issues = [.duplicatePair]
                    }
                }
            }
        }
    }
}

/// Review queue panel (GD-469 02 §2): hold reason + suggested reading chip +
/// approve (with optional reading edit) / exclude / later.
struct AmiVoiceReviewPanel: View {
    @ObservedObject var controller: VoiceController
    let row: AmiVoiceVocabularyRow
    let onDone: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var reading: String
    @State private var info: AmiVoiceVocabularyReviewInfo
    @State private var issues: [AmiVoiceVocabularyFormIssue] = []

    private var key: AmiVoiceDictionaryProfileKey { controller.amiVoiceDictionaryProfileKey }
    private var copy: AmiVoiceVocabularyManagementCopy.Type { AmiVoiceVocabularyManagementCopy.self }
    private var family: AmiVoiceDictionaryEngineFamily { AmiVoiceDictionaryEngineFamily(engine: key.engine) }

    init(controller: VoiceController, row: AmiVoiceVocabularyRow, onDone: @escaping (String) -> Void) {
        self.controller = controller
        self.row = row
        self.onDone = onDone
        let management = controller.amiVoiceVocabularyManagement
        let derived = management.reviewInfo(
            for: row.entry, for: controller.amiVoiceDictionaryProfileKey,
            learnedTerms: controller.learnedTerms
        )
        _info = State(initialValue: derived)
        _reading = State(initialValue: derived.suggestedReading ?? row.entry.spoken ?? "")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(copy.reviewPanelTitle)
                .font(.system(size: 15, weight: .semibold))
            Text(row.entry.written)
                .font(.system(size: 14, weight: .medium))
            Text(info.reasonText)
                .font(.system(size: 12))
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let suggested = info.suggestedReading, !suggested.isEmpty {
                Button(copy.reviewSuggestedChip(suggested)) {
                    reading = suggested
                }
                .buttonStyle(.bordered)
                .controlSize(.small)
            } else {
                Text(copy.reviewNoSuggestion)
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
            }
            VStack(alignment: .leading, spacing: 4) {
                Text(copy.formReadingLabel).font(.system(size: 13, weight: .medium))
                TextField(copy.formReadingPlaceholder, text: $reading)
                    .textFieldStyle(.roundedBorder)
            }
            ForEach(issues, id: \.self) { issue in
                Label(issue.message, systemImage: issue.isBlocking ? "exclamationmark.circle.fill" : "exclamationmark.triangle")
                    .font(.system(size: 12))
                    .foregroundStyle(issue.isBlocking ? .red : .orange)
                    .fixedSize(horizontal: false, vertical: true)
            }
            Divider()
            HStack(spacing: 12) {
                Button(copy.reviewApproveButton) {
                    revalidate()
                    // The same validateForm gate as the entry form: a blocking
                    // issue keeps the panel open with inline issues and never
                    // fires the success toast.
                    guard !issues.contains(where: \.isBlocking) else { return }
                    Task {
                        _ = await controller.amiVoiceVocabularyManagement.approveReviewEntry(
                            id: row.entry.id, reading: reading, for: key
                        )
                        await MainActor.run {
                            onDone(copy.approveToast(surface: row.entry.written))
                            dismiss()
                        }
                    }
                }
                .buttonStyle(.borderedProminent)
                Button(copy.reviewExcludeButton) {
                    Task {
                        _ = await controller.amiVoiceVocabularyManagement.rejectReviewEntry(id: row.entry.id, for: key)
                        await MainActor.run {
                            onDone(copy.excludeToast(surface: row.entry.written))
                            dismiss()
                        }
                    }
                }
                Spacer()
                Button(copy.reviewLaterButton) { dismiss() }
                    .buttonStyle(.link)
            }
        }
        .padding(20)
        .frame(minWidth: 480, idealWidth: 540, maxWidth: 600)
        .onChange(of: reading) { _ in revalidate() }
    }

    private func revalidate() {
        issues = controller.amiVoiceVocabularyManagement.validateForm(
            written: row.entry.written,
            spoken: reading,
            family: family,
            excluding: row.entry.id
        )
    }
}
#endif
