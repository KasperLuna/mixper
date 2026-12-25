import SwiftUI
import AppKit

struct AdaptiveColor: Equatable {
    let light: UInt32
    let dark: UInt32

    var color: Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let scheme: ColorScheme = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                ? .dark
                : .light
            return NSColor(hex: self.hex(for: scheme))
        })
    }

    func hex(for scheme: ColorScheme) -> UInt32 {
        scheme == .dark ? dark : light
    }
}

struct StatusColors: Equatable {
    let foreground: AdaptiveColor
    let surface: AdaptiveColor
}

enum MixperColors {
    static let warning = StatusColors(
        foreground: AdaptiveColor(light: 0x8A4600, dark: 0xFFB454),
        surface: AdaptiveColor(light: 0xF7F1EC, dark: 0x3B352D)
    )
    static let error = StatusColors(
        foreground: AdaptiveColor(light: 0xB3261E, dark: 0xFF6B7A),
        surface: AdaptiveColor(light: 0xF9EFEF, dark: 0x3B2F30)
    )
    static let success = StatusColors(
        foreground: AdaptiveColor(light: 0x1B6E3C, dark: 0x5CD68D),
        surface: AdaptiveColor(light: 0xEDF4F0, dark: 0x2E3832)
    )
    static let info = StatusColors(
        foreground: AdaptiveColor(light: 0x1E5AA8, dark: 0x6CB6FF),
        surface: AdaptiveColor(light: 0xEDF0F5, dark: 0x2F353B)
    )

    static let liveCurrentRowBackground = AdaptiveColor(light: 0x3F2541, dark: 0x3F2541)
    static let liveCurrentRowText = AdaptiveColor(light: 0xFFFFFF, dark: 0xFFFFFF)
    static let liveCurrentRowSecondaryText = AdaptiveColor(light: 0xD5CFD5, dark: 0xD5CFD5)
    static let liveCurrentRowStripe = AdaptiveColor(light: 0xFE5139, dark: 0xFE5139)
}

private extension NSColor {
    convenience init(hex: UInt32) {
        let red = CGFloat((hex >> 16) & 0xFF) / 255.0
        let green = CGFloat((hex >> 8) & 0xFF) / 255.0
        let blue = CGFloat(hex & 0xFF) / 255.0
        self.init(srgbRed: red, green: green, blue: blue, alpha: 1)
    }
}
