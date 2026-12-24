import SwiftUI

/// A static directory. Displaying hardware never starts discovery or requests access.
enum SmartHardware: String, CaseIterable {
    case looki, rokid, livis, rayneo

    var name: String {
        switch self {
        case .looki: "Looki L1"
        case .rokid: "Rokid Glasses"
        case .livis: "理想 Livis"
        case .rayneo: "雷鸟 RayNeo"
        }
    }

    var kind: String { self == .looki ? "穿戴式相机" : "智能眼镜" }
    var symbol: String { self == .looki ? "camera" : "eyeglasses" }
    var logo: NSImage? { AppIcon.image(at: "HardwareIcons/\(rawValue).jpg") }

    func matches(_ query: String) -> Bool {
        let alias = self == .rokid ? "Rokit" : ""
        let index = [name, kind, alias, "智能硬件 设备"].joined(separator: " ")
        return query.split(whereSeparator: \.isWhitespace).allSatisfy {
            index.localizedCaseInsensitiveContains(String($0))
        }
    }
}
