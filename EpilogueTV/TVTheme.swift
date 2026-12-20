import SwiftUI
import UIKit

/// Muted, cover-driven colours for the Apple TV app.
enum TVTheme {
    static let base = Color(red: 0.08, green: 0.067, blue: 0.059)
    static let defaultTint = Color(red: 0.66, green: 0.47, blue: 0.31)
    static let cream = Color(red: 0.93, green: 0.87, blue: 0.80)
    static let ink = Color(red: 0.17, green: 0.12, blue: 0.08)

    /// A soft, low-contrast colour taken from a cover: favours colourful pixels, then lowers saturation and clamps brightness.
    static func tint(from image: UIImage) -> Color {
        guard let cg = image.cgImage else { return defaultTint }
        let w = 8, h = 8
        var pixels = [UInt8](repeating: 0, count: w * h * 4)
        let drawn = pixels.withUnsafeMutableBytes { buffer -> Bool in
            guard let context = CGContext(
                data: buffer.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.interpolationQuality = .medium
            context.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
            return true
        }
        guard drawn else { return defaultTint }
        var r = 0.0, g = 0.0, b = 0.0, total = 0.0
        for i in 0..<(w * h) {
            let rr = Double(pixels[i * 4]) / 255, gg = Double(pixels[i * 4 + 1]) / 255, bb = Double(pixels[i * 4 + 2]) / 255
            let weight = 0.15 + (max(rr, gg, bb) - min(rr, gg, bb))
            r += rr * weight; g += gg * weight; b += bb * weight; total += weight
        }
        guard total > 0 else { return defaultTint }
        var hue: CGFloat = 0, sat: CGFloat = 0, bri: CGFloat = 0, alpha: CGFloat = 0
        UIColor(red: r / total, green: g / total, blue: b / total, alpha: 1).getHue(&hue, saturation: &sat, brightness: &bri, alpha: &alpha)
        return Color(hue: Double(hue), saturation: Double(min(sat * 0.7, 0.55)), brightness: Double(min(max(bri, 0.42), 0.68)))
    }
}

/// Dark background with soft glows in the given colour.
struct TVBackdrop: View {
    var tint: Color

    var body: some View {
        ZStack {
            TVTheme.base
            RadialGradient(colors: [tint.opacity(0.45), .clear], center: UnitPoint(x: 0.2, y: 0.15), startRadius: 0, endRadius: 1100)
            RadialGradient(colors: [tint.opacity(0.28), .clear], center: UnitPoint(x: 0.9, y: 0.9), startRadius: 0, endRadius: 1000)
        }
        .ignoresSafeArea()
        .animation(.easeInOut(duration: 0.8), value: tint)
    }
}

/// A backdrop coloured by one title's own cover (used behind book and album pages).
struct TVTitleBackdrop: View {
    let url: URL?
    @State private var tint = TVTheme.defaultTint

    var body: some View {
        TVBackdrop(tint: tint)
            .task(id: url) {
                guard let url, let data = try? await PlexHTTP.send(URLRequest(url: url)),
                      let image = UIImage(data: data) else { return }
                tint = TVTheme.tint(from: image)
            }
    }
}
