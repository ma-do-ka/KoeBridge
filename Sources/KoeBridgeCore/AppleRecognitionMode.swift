import Foundation

public enum AppleRecognitionMode: String, CaseIterable, Sendable {
    case speed
    case accuracy

    public static let preferenceKey = "appleRecognitionMode"

    public static func load(from defaults: UserDefaults) -> Self {
        defaults.string(forKey: preferenceKey).flatMap(Self.init(rawValue:)) ?? .accuracy
    }

    public func save(to defaults: UserDefaults) {
        defaults.set(rawValue, forKey: Self.preferenceKey)
    }

    public var label: String {
        switch self {
        case .speed: return "速さ優先"
        case .accuracy: return "正確さ優先"
        }
    }
}
