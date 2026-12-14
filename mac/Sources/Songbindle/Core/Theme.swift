import AppKit
import SwiftUI

/// The look of the window: chosen in Settings, remembered between launches.
enum Theme: String, CaseIterable, Identifiable {
    case songbindle, graphite, native, shop, cover, streaming
    var id: String { rawValue }

    var name: String {
        switch self {
        case .songbindle: "Songbindle green"
        case .graphite: "Graphite & signal orange"
        case .native: "Plain macOS"
        case .shop: "Record shop"
        case .cover: "Cover-tinted"
        case .streaming: "Streaming"
        }
    }

    var blurb: String {
        switch self {
        case .songbindle: "The original greens."
        case .graphite: "Hardware-like greys with one hot orange for actions."
        case .native: "System colours and your Mac’s accent colour."
        case .shop: "Warm white, black type, tomato red."
        case .cover: "Buttons and the sidebar take the colour of the album you open."
        case .streaming: "Near-black panels and a bright green, like a streaming app."
        }
    }

    /// The type: the Mac's own font families, so every text style follows.
    var fontDesign: Font.Design {
        switch self {
        case .songbindle, .native, .streaming: .default
        case .graphite: .monospaced   // SF Mono: a hardware readout
        case .shop: .serif            // New York: printed sleeve notes
        case .cover: .rounded         // SF Rounded: soft, like the covers
        }
    }
    var fontWidth: Font.Width? {
        switch self {
        case .streaming: .condensed   // tight and bold, like a streaming app
        default: nil
        }
    }
    var fontWeight: Font.Weight? {
        switch self {
        case .streaming: .medium
        default: nil
        }
    }
    var fontName: String {
        switch self {
        case .songbindle, .native: "SF Pro"
        case .graphite: "SF Mono"
        case .shop: "New York"
        case .cover: "SF Rounded"
        case .streaming: "SF Pro Condensed, medium"
        }
    }

    /// A light and a dark colour that follow the window's appearance.
    fileprivate static func pair(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { a in
            a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? .hex(dark) : .hex(light)
        })
    }
}

/// What the screens read their colours from.
struct Palette {
    /// Buttons, ticks, progress: anything you can act on.
    var accent: Color
    /// Lighter highlight (selected storage, rings, bars).
    var soft: Color
    /// "On the player". Never the same as accent.
    var onPlayer: Color
    var warn: Color
    /// Window backgrounds; nil keeps the system's.
    var background: Color?
    var sidebar: Color?
    var panel: Color?
}

@MainActor
@Observable
final class ThemeStore {
    static let shared = ThemeStore()

    enum Appearance: String, CaseIterable, Identifiable {
        case system = "System", light = "Light", dark = "Dark"
        var id: String { rawValue }
    }

    var theme: Theme = Theme(rawValue: UserDefaults.standard.string(forKey: "theme") ?? "") ?? .songbindle {
        didSet { UserDefaults.standard.set(theme.rawValue, forKey: "theme") }
    }
    var appearance: Appearance = Appearance(rawValue: UserDefaults.standard.string(forKey: "appearance") ?? "") ?? .system {
        didSet { UserDefaults.standard.set(appearance.rawValue, forKey: "appearance"); applyAppearance() }
    }
    /// The open album's colour, for the Cover-tinted theme.
    var coverTint: Color?

    func applyAppearance() {
        switch appearance {
        case .system: NSApp.appearance = nil
        case .light: NSApp.appearance = NSAppearance(named: .aqua)
        case .dark: NSApp.appearance = NSAppearance(named: .darkAqua)
        }
    }

    var palette: Palette {
        let warn = Theme.pair(0xC8452A, 0xF07158)
        switch theme {
        case .songbindle:
            return Palette(accent: Theme.pair(0x146350, 0x3FB58A), soft: .hex(0x4FC79A), onPlayer: Theme.pair(0x146350, 0x4FC79A), warn: warn)
        case .graphite:
            return Palette(accent: Theme.pair(0xE2560B, 0xFF6B1A), soft: .hex(0xFF8A3D), onPlayer: Theme.pair(0x2F7D52, 0x5DB07F), warn: Theme.pair(0xB3261E, 0xFF5A52),
                           background: Theme.pair(0xF4F4F5, 0x1B1C1F), sidebar: Theme.pair(0xE8E8EA, 0x202125), panel: Theme.pair(0xEDEDEF, 0x232428))
        case .native:
            return Palette(accent: .accentColor, soft: .accentColor, onPlayer: Theme.pair(0x248A3D, 0x30D158), warn: warn)
        case .shop:
            return Palette(accent: Theme.pair(0xD8341F, 0xFF5A43), soft: Theme.pair(0xE23D28, 0xFF6A55), onPlayer: Theme.pair(0x2F7D52, 0x5DB07F), warn: Theme.pair(0x9E2A12, 0xFF8A6E),
                           background: Theme.pair(0xFBFAF7, 0x1A1917), sidebar: Theme.pair(0xF1EFE9, 0x22201D), panel: Theme.pair(0xF4F2EC, 0x24221F))
        case .cover:
            let tint = coverTint ?? Theme.pair(0x2F4A5C, 0x8FB3C9)
            return Palette(accent: tint, soft: tint, onPlayer: Theme.pair(0x2F7D52, 0x5DB07F), warn: warn,
                           background: Theme.pair(0xF5F4F2, 0x1C1C1E), sidebar: Theme.pair(0xEBE9E4, 0x232325), panel: tint.opacity(0.14))
        case .streaming:
            return Palette(accent: Theme.pair(0x15883E, 0x1ED760), soft: Theme.pair(0x1DB954, 0x1ED760), onPlayer: Theme.pair(0x2D6FD6, 0x6EA8FF), warn: Theme.pair(0xC0392B, 0xF3727F),
                           background: Theme.pair(0xFFFFFF, 0x121212), sidebar: Theme.pair(0xF2F2F2, 0x000000), panel: Theme.pair(0xF7F7F7, 0x181818))
        }
    }

    /// The average colour of a cover, darkened or lightened enough to read as a button.
    static func tint(of image: NSImage) -> Color? {
        guard let cg = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else { return nil }
        var px = [UInt8](repeating: 0, count: 4)
        guard let ctx = CGContext(data: &px, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                  space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        ctx.interpolationQuality = .medium
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        let c = NSColor(red: CGFloat(px[0]) / 255, green: CGFloat(px[1]) / 255, blue: CGFloat(px[2]) / 255, alpha: 1)
        var h: CGFloat = 0, s: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        c.usingColorSpace(.deviceRGB)?.getHue(&h, saturation: &s, brightness: &b, alpha: &a)
        let light = NSColor(hue: h, saturation: min(1, max(s, 0.35)), brightness: min(b, 0.55), alpha: 1)
        let dark = NSColor(hue: h, saturation: min(1, max(s, 0.30)), brightness: max(b, 0.78), alpha: 1)
        return Color(nsColor: NSColor(name: nil) { ap in ap.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light })
    }
}

extension NSColor {
    static func hex(_ v: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat((v >> 16) & 0xFF) / 255, green: CGFloat((v >> 8) & 0xFF) / 255, blue: CGFloat(v & 0xFF) / 255, alpha: 1)
    }
}

extension Color {
    static func hex(_ v: UInt32) -> Color { Color(nsColor: .hex(v)) }
}

/// Paints a screen or panel with the theme's background, when it has one.
struct ThemedBackground: ViewModifier {
    var kind: KeyPath<Palette, Color?> = \.background
    func body(content: Content) -> some View {
        if let c = ThemeStore.shared.palette[keyPath: kind] {
            content.scrollContentBackground(.hidden).background(c)
        } else {
            content
        }
    }
}

/// The theme's type, for the whole window.
struct ThemedFont: ViewModifier {
    func body(content: Content) -> some View {
        let t = ThemeStore.shared.theme
        content.fontDesign(t.fontDesign).fontWidth(t.fontWidth).fontWeight(t.fontWeight)
    }
}

extension View {
    func themedFont() -> some View { modifier(ThemedFont()) }
    func themed(_ kind: KeyPath<Palette, Color?> = \.background) -> some View { modifier(ThemedBackground(kind: kind)) }
}
