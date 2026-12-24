import SwiftUI

/// Keep the app icon's coral hue, with a darker tint for small text on light surfaces.
extension Color {
    static let personAccent = Color(uiColor: UIColor { traits in
        if traits.userInterfaceStyle == .dark {
            return UIColor(red: 1, green: 0.44, blue: 0.30, alpha: 1)
        }
        return UIColor(red: 0.79, green: 0.215, blue: 0.08, alpha: 1)
    })
}
