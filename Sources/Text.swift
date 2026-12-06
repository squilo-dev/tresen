// Sprache: Tresen spricht Deutsch, wenn Deutsch die bevorzugte Systemsprache ist,
// sonst Englisch. Beide Texte stehen direkt im Code, ohne .strings-Dateien.

import Foundation

enum Text {
    static let german = Locale.preferredLanguages.first?.hasPrefix("de") ?? false

    /// „64 %“ auf Deutsch, „64%“ auf Englisch.
    static func percent(_ value: Int) -> String { german ? "\(value) %" : "\(value)%" }
}

/// Text in der Sprache des Systems: erst Deutsch, dann Englisch.
func tr(_ de: String, _ en: String) -> String { Text.german ? de : en }
