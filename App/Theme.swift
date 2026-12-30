import SwiftUI

extension Color {
    static let ink = adaptive(0x4A3558, 0xF6EAFB)
    static let softInk = adaptive(0x75617F, 0xC4B2CE)
    static let card = adaptive(0xFFFFFF, 0x3A2C48)
    static let berry = adaptive(0xC93A78, 0xFF8FBE)
    static let button = adaptive(0xC93A78, 0xC93A78)
    static let skyTop = adaptive(0xFFE3EE, 0x2A1F38)
    static let skyBottom = adaptive(0xE4E0FF, 0x1F2440)

    private static func adaptive(_ light: Int, _ dark: Int) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let value = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: Double(value >> 16) / 255, green: Double(value >> 8 & 255) / 255,
                           blue: Double(value & 255) / 255, alpha: 1)
        })
    }
}
