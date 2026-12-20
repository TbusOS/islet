import Foundation
import IsletKit

// The App's own UI text (DESIGN.md §23). Translations are in Sources/Islet/Resources/<lang>.lproj/Localizable.strings;
// the key is the English text. When the same English means different things in two places, the key gets a "##note"
// suffix, which the English value drops. The mechanism (pick by chosen language, fall back to English) is in IsletKit/Localization.swift.

/// The App's translation table (SwiftPM builds it into Islet_Islet.bundle)
let appTable = "Islet_Islet"

/// A UI sentence in the current language. Use it inside SwiftUI bodies; they redraw after a language switch
func L(_ key: String, _ args: Any...) -> String {
    Localization.shared.string(key, bundle: Localization.shared.table(appTable), args: args)
}

/// Same, but not translated yet: for text stored in models that stays on screen (follows a language switch)
func T(_ key: String, _ args: Any...) -> LText {
    LText(key, table: appTable, args: args)
}
