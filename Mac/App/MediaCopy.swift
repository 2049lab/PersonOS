import Foundation

/// Keep these fallbacks local until the app's translation catalog includes the media controls.
enum MediaCopy {
    static var english: Bool {
        let preferred = Bundle.main.preferredLocalizations.first ?? Locale.preferredLanguages.first ?? "zh"
        return preferred.hasPrefix("en")
    }

    static func text(_ zh: String, _ en: String) -> String {
        english ? Bundle.main.localizedString(forKey: zh, value: en, table: nil) : zh
    }
}
