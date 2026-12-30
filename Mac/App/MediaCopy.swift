import Foundation

/// The media actions use a space between a verb and its object in English.
enum MediaCopy {
    static var english: Bool {
        let preferred = Bundle.main.preferredLocalizations.first ?? Locale.preferredLanguages.first ?? "zh"
        return preferred.hasPrefix("en")
    }
}
