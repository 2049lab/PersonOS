import Foundation

/// Keep these fallbacks local until the app's translation catalog includes the media controls.
enum MediaCopy {
    static func text(_ zh: String, _ en: String) -> String {
        let preferred = Bundle.main.preferredLocalizations.first ?? Locale.preferredLanguages.first ?? "zh"
        return preferred.hasPrefix("en") ? en : zh
    }
}
