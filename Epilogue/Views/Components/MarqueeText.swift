import SwiftUI

// Shared with the Apple Watch and Apple TV apps.

/// One line of text. If it doesn't fit, it scrolls past instead of being cut off.
struct MarqueeText: View {
    let text: String
    /// Where the line sits when it fits.
    var alignment: Alignment = .leading
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var width: CGFloat = 0
    #if os(tvOS)
    private let gap: CGFloat = 80
    private let speed: Double = 60
    #else
    private let gap: CGFloat = 40
    private let speed: Double = 30
    #endif

    init(_ text: String, alignment: Alignment = .leading) {
        self.text = text
        self.alignment = alignment
    }

    var body: some View {
        // The hidden copy gives the line its height and takes whatever width there is.
        Text(text).lineLimit(1).hidden()
            .frame(maxWidth: .infinity, alignment: alignment)
            .overlay(alignment: alignment) {
                if reduceMotion {
                    Text(text).lineLimit(1)
                } else {
                    ViewThatFits(in: .horizontal) {
                        Text(text).lineLimit(1)
                        scrolling
                    }
                }
            }
            .clipped()
            .accessibilityElement()
            .accessibilityLabel(text)
    }

    private var scrolling: some View {
        HStack(spacing: gap) {
            Text(text).fixedSize()
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            Text(text).fixedSize()
        }
        .keyframeAnimator(initialValue: CGFloat.zero, repeating: width > 0) { content, x in
            content.offset(x: x)
        } keyframes: { _ in
            // Rest at the start, then move until the second copy sits where the first one was.
            LinearKeyframe(0, duration: 2)
            LinearKeyframe(-(width + gap), duration: Double(width + gap) / speed)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .id(text)
    }
}

/// A song or album name: wraps onto a second line, or scrolls along one, as chosen under Appearance.
struct LongTitle: View {
    static let scrollKey = "titles.scroll"
    let text: String
    var alignment: Alignment = .leading
    @AppStorage(LongTitle.scrollKey) private var scrolls = false

    var body: some View {
        if scrolls {
            MarqueeText(text, alignment: alignment)
        } else {
            Text(text).lineLimit(2).multilineTextAlignment(alignment == .center ? .center : .leading)
        }
    }
}
