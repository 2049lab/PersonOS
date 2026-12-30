import SwiftUI

/// A static directory. Displaying hardware never starts discovery or requests access.
enum SmartHardware: String, CaseIterable {
    case looki, rokid, livis, rayneo

    var name: String {
        switch self {
        case .looki: "Looki L1"
        case .rokid: "Rokid Glasses"
        case .livis: String(localized: "理想 Livis")
        case .rayneo: String(localized: "雷鸟 RayNeo")
        }
    }

    var kind: String { self == .looki ? String(localized: "穿戴式相机") : String(localized: "智能眼镜") }
    var symbol: String { self == .looki ? "camera" : "eyeglasses" }
    var logo: NSImage? { AppIcon.image(at: "HardwareIcons/\(rawValue).jpg") }

    func matches(_ query: String) -> Bool {
        let alias = switch self {
        case .looki: "穿戴式相机 wearable camera"
        case .rokid: "Rokit 智能眼镜 smart glasses"
        case .livis: "理想 智能眼镜 smart glasses"
        case .rayneo: "雷鸟 智能眼镜 smart glasses"
        }
        let index = [name, kind, alias, "智能硬件 设备 smart hardware devices"].joined(separator: " ")
        return query.split(whereSeparator: \.isWhitespace).allSatisfy {
            index.localizedCaseInsensitiveContains(String($0))
        }
    }
}
