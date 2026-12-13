import Foundation

/// Clipboard-free key events keep graphemes together when they fit. Oversized
/// graphemes break only between scalars, even when a single scalar exceeds the limit.
public enum UnicodeTypingPlan {
    /// Literal newlines and tabs can submit a chat message or change focus.
    /// Automatic typing uses spaces; the history retains the original text.
    public static func safeText(_ text: String) -> String {
        var output = ""
        for c in text.unicodeScalars {
            switch c.value {
            case 0x09, 0x0A, 0x0D, 0x85, 0x2028, 0x2029:
                if !output.hasSuffix(" ") { output.append(" ") }
            case 0x00...0x08, 0x0B...0x0C, 0x0E...0x1F, 0x7F:
                continue
            default:
                output.unicodeScalars.append(c)
            }
        }
        return output
    }

    public static func chunks(_ original: String, maximumUTF16Units: Int = 16) -> [String] {
        chunks(sanitized: safeText(original), maximumUTF16Units: maximumUTF16Units)
    }

    public static func chunks(sanitized: String, maximumUTF16Units: Int = 16) -> [String] {
        precondition(maximumUTF16Units > 0)
        var result: [String] = []
        var current = ""
        var unitsInCurrent = 0
        func flush() {
            if !current.isEmpty {
                result.append(current)
                current = ""
                unitsInCurrent = 0
            }
        }
        for character in sanitized {
            let count = character.utf16.count
            if count <= maximumUTF16Units {
                if !current.isEmpty && unitsInCurrent + count > maximumUTF16Units {
                    flush()
                }
                current.append(character)
                unitsInCurrent += count
            } else {
                flush()
                for scalar in character.unicodeScalars {
                    let scalarUnits = scalar.utf16.count
                    if !current.isEmpty && unitsInCurrent + scalarUnits > maximumUTF16Units {
                        flush()
                    }
                    current.unicodeScalars.append(scalar)
                    unitsInCurrent += scalarUnits
                }
                flush()
            }
        }
        flush()
        return result
    }
}
