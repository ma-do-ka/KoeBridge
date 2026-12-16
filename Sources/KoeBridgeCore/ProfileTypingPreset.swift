import Foundation

/// Change only the on-device punctuation override. No engine or network overrides.
public enum ProfileTypingPreset: String, CaseIterable, Identifiable, Sendable {
    case plain, tidy
    public var id: String { rawValue }
    public var title: String { self == .plain ? "原文を残す" : "句読点を整理" }
    public func preview(_ input: String) -> String? {
        guard input.utf8.count <= 4096, !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return nil }
        return self == .plain ? input : TextContextChecking.check(input).text
    }

    public func applying(to profile: AppProfile, id: UUID) -> AppProfile? {
        guard profile.id == id, profile.isEnabled, !profile.bundleIdentifier.isEmpty else { return nil }
        var copy = profile
        copy.textContextCheckEnabled = self == .tidy
        return copy
    }
}
