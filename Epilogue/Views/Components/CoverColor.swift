import SwiftUI
import UIKit

/// The colour a player takes from a cover: the one you'd name when describing it, dark enough for white text.
struct CoverColor: Equatable {
    var hue: Double
    var saturation: Double
    var brightness: Double

    /// Behind the player until a cover is read, or when there is none.
    static let neutral = CoverColor(hue: 0.07, saturation: 0.18, brightness: 0.24)

    var color: Color { Color(hue: hue, saturation: saturation, brightness: brightness) }
    /// A light shade of the same colour, for the progress bar and whatever is switched on.
    var accent: Color { Color(hue: hue, saturation: min(saturation * 0.6, 0.4), brightness: 0.97) }

    /// The highest relative luminance that keeps white text readable (contrast of at least 4.5 to 1).
    static let brightest = 0.18

    /// `pixels` are red, green and blue from 0 to 1. The hue covering most of the picture wins, so a blue
    /// cover with a red detail turns out blue rather than a muddy mix of the two.
    static func pick(_ pixels: [(r: Double, g: Double, b: Double)]) -> CoverColor {
        guard !pixels.isEmpty else { return neutral }
        let bins = 24
        var weight = [Double](repeating: 0, count: bins)
        var sums = [(r: Double, g: Double, b: Double)](repeating: (0, 0, 0), count: bins)
        var gray = (r: 0.0, g: 0.0, b: 0.0)
        var colourful = 0
        for pixel in pixels {
            let (hue, saturation, brightness) = hsb(pixel.r, pixel.g, pixel.b)
            gray.r += pixel.r; gray.g += pixel.g; gray.b += pixel.b
            guard saturation > 0.2, brightness > 0.15 else { continue }
            colourful += 1
            let bin = min(bins - 1, Int(hue * Double(bins)))
            let amount = 0.3 + saturation
            weight[bin] += amount
            sums[bin].r += pixel.r * amount; sums[bin].g += pixel.g * amount; sums[bin].b += pixel.b * amount
        }

        let found: (h: Double, s: Double, b: Double)
        if Double(colourful) >= Double(pixels.count) * 0.12 {
            // Neighbouring bins count along, so a colour that straddles two isn't split in half.
            var best = 0
            var most = 0.0
            for i in 0..<bins {
                let left: Double = weight[(i + bins - 1) % bins]
                let right: Double = weight[(i + 1) % bins]
                let around: Double = left + weight[i] + right
                if around > most {
                    most = around
                    best = i
                }
            }
            var r = 0.0, g = 0.0, b = 0.0, total = 0.0
            for i in [(best + bins - 1) % bins, best, (best + 1) % bins] {
                r += sums[i].r
                g += sums[i].g
                b += sums[i].b
                total += weight[i]
            }
            found = hsb(r / total, g / total, b / total)
        } else {
            let count = Double(pixels.count)
            found = hsb(gray.r / count, gray.g / count, gray.b / count)
        }

        var result = CoverColor(hue: found.h, saturation: min(found.s * 1.2, 0.66), brightness: min(max(found.b, 0.24), 0.75))
        while result.luminance > brightest { result.brightness -= 0.01 }
        return result
    }

    /// How light the colour looks, as used for contrast (sRGB).
    var luminance: Double {
        let (r, g, b) = Self.rgb(hue, saturation, brightness)
        func linear(_ c: Double) -> Double { c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        let red: Double = 0.2126 * linear(r)
        let green: Double = 0.7152 * linear(g)
        let blue: Double = 0.0722 * linear(b)
        return red + green + blue
    }

    static func from(_ image: UIImage) -> CoverColor {
        guard let cg = image.cgImage else { return neutral }
        let side = 32
        var bytes = [UInt8](repeating: 0, count: side * side * 4)
        let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            context.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
            return true
        }
        guard drawn else { return neutral }
        var pixels: [(r: Double, g: Double, b: Double)] = []
        pixels.reserveCapacity(side * side)
        for start in stride(from: 0, to: bytes.count, by: 4) {
            let r = Double(bytes[start]) / 255.0
            let g = Double(bytes[start + 1]) / 255.0
            let b = Double(bytes[start + 2]) / 255.0
            pixels.append((r: r, g: g, b: b))
        }
        return pick(pixels)
    }

    private static func hsb(_ r: Double, _ g: Double, _ b: Double) -> (h: Double, s: Double, b: Double) {
        let high = max(r, g, b), spread = high - min(r, g, b)
        guard high > 0, spread > 0 else { return (0, 0, high) }
        var hue: Double
        if high == r {
            hue = (g - b) / spread
        } else if high == g {
            hue = (b - r) / spread + 2.0
        } else {
            hue = (r - g) / spread + 4.0
        }
        hue = (hue / 6.0).truncatingRemainder(dividingBy: 1.0)
        if hue < 0 { hue += 1.0 }
        return (h: hue, s: spread / high, b: high)
    }

    private static func rgb(_ h: Double, _ s: Double, _ v: Double) -> (Double, Double, Double) {
        let sector = (h - h.rounded(.down)) * 6
        let f = sector - sector.rounded(.down)
        let p = v * (1 - s), q = v * (1 - s * f), t = v * (1 - s * (1 - f))
        switch Int(sector) % 6 {
        case 0: return (v, t, p)
        case 1: return (q, v, p)
        case 2: return (p, v, t)
        case 3: return (p, q, v)
        case 4: return (t, p, v)
        default: return (v, p, q)
        }
    }
}

extension EnvironmentValues {
    /// The light shade that goes with a player's background.
    @Entry var coverAccent: Color = .accentColor
    /// The player's background colour itself.
    @Entry var coverBase: Color = CoverColor.neutral.color
}

#if os(iOS)
private struct CoverColored: ViewModifier {
    let url: URL?
    @State private var color: CoverColor
    /// Remembered, so reopening a player doesn't flash the neutral colour first.
    @MainActor private static var known: [URL: CoverColor] = [:]

    init(url: URL?) {
        self.url = url
        _color = State(initialValue: url.flatMap { Self.known[$0] } ?? .neutral)
    }

    func body(content: Content) -> some View {
        content
            .environment(\.coverAccent, color.accent)
            .environment(\.coverBase, color.color)
            .background {
                color.color
                    // A little deeper towards the bottom, where the controls are.
                    .overlay(LinearGradient(colors: [.clear, .black.opacity(0.12)], startPoint: .center, endPoint: .bottom))
                    .ignoresSafeArea()
                    .animation(.easeInOut(duration: 0.5), value: color)
            }
            .task(id: url) {
                guard let url else { color = .neutral; return }
                if let found = Self.known[url] { color = found; return }
                guard let image = await ImagePipeline.shared.image(for: url), !Task.isCancelled else { return }
                let found = CoverColor.from(image)
                Self.known[url] = found
                color = found
            }
    }
}

extension View {
    /// Fills the background with the cover's own colour.
    func coverColored(_ url: URL?) -> some View { modifier(CoverColored(url: url)) }
}
#endif
