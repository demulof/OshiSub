import SwiftUI

/// 報紙網格風：紙色底、墨色字、細線分隔，只用一個紅色標示直播。
enum Theme {
    static let paper = color(light: 0xF6F3EC, dark: 0x141311)
    static let ink = color(light: 0x1B1916, dark: 0xEFEAE0)
    static let faded = color(light: 0x655F55, dark: 0xA49C8E)
    static let rule = color(light: 0xCFC8BA, dark: 0x3A362F)
    static let live = color(light: 0xB3261E, dark: 0xFF7A6E)

    private static func color(light: UInt32, dark: UInt32) -> Color {
        Color(uiColor: UIColor { $0.userInterfaceStyle == .dark ? rgb(dark) : rgb(light) })
    }
    private static func rgb(_ v: UInt32) -> UIColor {
        UIColor(red: CGFloat(v >> 16 & 0xFF) / 255, green: CGFloat(v >> 8 & 0xFF) / 255,
                blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }
}

struct SectionRule: View {
    let title: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Rectangle().fill(Theme.ink).frame(height: 2)
            Text(title).font(.system(.title3, design: .serif, weight: .bold)).foregroundStyle(Theme.ink)
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}
