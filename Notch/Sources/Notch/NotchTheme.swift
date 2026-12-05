import AppKit
import SwiftUI

enum NotchTheme: String, CaseIterable, Identifiable {
    case blue, orange, purple, pink, mint, neutral
    var id: String { rawValue }
    var title: String { rawValue.capitalized }
    var nsColor: NSColor {
        switch self {
        case .blue: return NSColor(srgbRed: 0.30, green: 0.64, blue: 1, alpha: 1)
        case .orange: return NSColor(srgbRed: 1, green: 0.61, blue: 0.27, alpha: 1)
        case .purple: return NSColor(srgbRed: 0.72, green: 0.52, blue: 1, alpha: 1)
        case .pink: return NSColor(srgbRed: 1, green: 0.48, blue: 0.70, alpha: 1)
        case .mint: return NSColor(srgbRed: 0.39, green: 0.87, blue: 0.71, alpha: 1)
        case .neutral: return NSColor(white: 0.85, alpha: 1)
        }
    }
    var color: Color { Color(nsColor: nsColor) }
}

enum AccentMode: String, CaseIterable, Identifiable {
    case preset, custom, artwork

    var id: String { rawValue }
    var title: String {
        switch self {
        case .preset: return "Preset"
        case .custom: return "Custom sRGB"
        case .artwork: return "Automatic from album art"
        }
    }
}

enum ArtworkAccent {
    static func color(for artwork: NSImage) -> NSColor? {
        let side = 8
        guard let image = artwork.cgImage(forProposedRect: nil, context: nil, hints: nil),
              let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8,
                                      bytesPerRow: side * 4, space: colorSpace,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue |
                                          CGBitmapInfo.byteOrder32Big.rawValue),
              let data = context.data else { return nil }
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        let pixels = data.assumingMemoryBound(to: UInt8.self)
        var bins = Array(repeating: (red: 0.0, green: 0.0, blue: 0.0, weight: 0.0), count: 64)
        for index in stride(from: 0, to: side * side * 4, by: 4) where pixels[index + 3] >= 192 {
            let alpha = CGFloat(pixels[index + 3])
            let r = min(1, CGFloat(pixels[index]) / alpha)
            let g = min(1, CGFloat(pixels[index + 1]) / alpha)
            let b = min(1, CGFloat(pixels[index + 2]) / alpha)
            let peak = max(r, g, b)
            guard peak >= 0.15 else { continue }
            let saturation = 1 - min(r, g, b) / peak
            let weight = 0.12 + saturation * peak
            let bin = Int(r * 3.99) * 16 + Int(g * 3.99) * 4 + Int(b * 3.99)
            bins[bin].red += r * weight
            bins[bin].green += g * weight
            bins[bin].blue += b * weight
            bins[bin].weight += weight
        }
        guard let accent = bins.max(by: { $0.weight < $1.weight }), accent.weight > 0 else { return nil }
        let r = accent.red / accent.weight
        let g = accent.green / accent.weight
        let b = accent.blue / accent.weight
        let lightness = 0.2126 * r + 0.7152 * g + 0.0722 * b
        let tint = lightness < 0.55 ? (0.55 - lightness) / (1 - lightness) : 0
        return NSColor(srgbRed: r + (1 - r) * tint, green: g + (1 - g) * tint, blue: b + (1 - b) * tint, alpha: 1)
    }
}

struct ThemeSwatches: View {
    let selection: NotchTheme?
    let select: (NotchTheme) -> Void
    var body: some View {
        HStack(spacing: 8) {
            ForEach(NotchTheme.allCases) { theme in
                Button { select(theme) } label: {
                    Circle().fill(theme.color).frame(width: 12, height: 12)
                        .padding(3)
                        .overlay(Circle().stroke(selection == theme ? theme.color : .clear, lineWidth: 1.5))
                        .frame(width: 22, height: 22).contentShape(Circle())
                }.buttonStyle(.plain).help(theme.title)
                    .accessibilityLabel("\(theme.title) theme")
                    .accessibilityAddTraits(selection == theme ? .isSelected : [])
            }
        }
    }
}

/// Native macOS switches may retain system green despite SwiftUI's tint.
struct ThemeSwitchStyle: ToggleStyle {
    let color: Color
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func makeBody(configuration: Configuration) -> some View {
        Button {
            withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.16)) {
                configuration.isOn.toggle()
            }
        } label: {
            HStack(spacing: 8) {
                configuration.label
                Spacer(minLength: 4)
                Capsule().fill(configuration.isOn ? color : Color.white.opacity(0.18))
                    .frame(width: 28, height: 16)
                    .overlay {
                        Circle().fill(.white).frame(width: 12, height: 12)
                            .offset(x: configuration.isOn ? 6 : -6)
                    }
            }.contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
    }
}
