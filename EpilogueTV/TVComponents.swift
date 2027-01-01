import SwiftUI

// Buttons, rows and bars shared by the players and the detail pages.
// Focus is shown the same way everywhere: white, with dark text, a little larger.

/// A rounded button with a label. `selected` marks the chosen tab.
struct TVPillStyle: ButtonStyle {
    var selected = false
    var wide = false

    func makeBody(configuration: Configuration) -> some View {
        Look(configuration: configuration, selected: selected, wide: wide)
    }

    private struct Look: View {
        let configuration: Configuration
        let selected: Bool
        let wide: Bool
        @Environment(\.isFocused) private var focused

        var body: some View {
            configuration.label
                .font(.ui(.callout, .bold))
                .lineLimit(1)
                .foregroundStyle(focused || selected ? TVTheme.ink : .white)
                .padding(.horizontal, 34)
                .frame(maxWidth: wide ? .infinity : nil)
                .frame(minHeight: 76)
                .background(focused ? Color.white : selected ? TVTheme.cream : Color.white.opacity(0.13), in: Capsule())
                .scaleEffect(focused ? 1.06 : 1)
                .shadow(color: .black.opacity(focused ? 0.4 : 0), radius: 20, y: 12)
                .animation(.easeOut(duration: 0.15), value: focused)
        }
    }
}

/// Covers stay their size when focused; `tvFocusRing` marks the one you're on.
struct TVCoverStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
    }
}

private struct TVFocusRing: ViewModifier {
    let radius: CGFloat
    let style: RoundedCornerStyle
    @Environment(\.isFocused) private var focused

    func body(content: Content) -> some View {
        content.overlay {
            RoundedRectangle(cornerRadius: radius + 8, style: style)
                .stroke(.white, lineWidth: 6)
                .padding(-8)
                .opacity(focused ? 1 : 0)
        }
    }
}

extension View {
    func tvFocusRing(radius: CGFloat = 14, style: RoundedCornerStyle = .continuous) -> some View {
        modifier(TVFocusRing(radius: radius, style: style))
    }
}

/// A circle around one symbol.
struct TVRoundStyle: ButtonStyle {
    var size: CGFloat = 88
    var solid = false
    var on = false

    func makeBody(configuration: Configuration) -> some View {
        Look(configuration: configuration, size: size, solid: solid, on: on)
    }

    private struct Look: View {
        let configuration: Configuration
        let size: CGFloat
        let solid: Bool
        let on: Bool
        @Environment(\.isFocused) private var focused

        private var fill: Color {
            if focused { return .white }
            if solid { return TVTheme.cream }
            return on ? Color.white.opacity(0.34) : Color.white.opacity(0.13)
        }

        var body: some View {
            configuration.label
                .font(.system(size: size * 0.36, weight: .semibold))
                .foregroundStyle(focused || solid ? TVTheme.ink : .white)
                .frame(width: size, height: size)
                .background(fill, in: Circle())
                .scaleEffect(focused ? 1.1 : 1)
                .shadow(color: .black.opacity(focused ? 0.4 : 0), radius: 20, y: 12)
                .animation(.easeOut(duration: 0.15), value: focused)
        }
    }
}

/// A plain line in a list: no box until it has focus.
struct TVRowStyle: ButtonStyle {
    var current = false

    func makeBody(configuration: Configuration) -> some View {
        Look(configuration: configuration, current: current)
    }

    private struct Look: View {
        let configuration: Configuration
        let current: Bool
        @Environment(\.isFocused) private var focused

        var body: some View {
            configuration.label
                .font(.ui(.callout))
                .foregroundStyle(focused ? TVTheme.ink : current ? Color(red: 1, green: 0.85, blue: 0.66) : .white)
                .padding(.horizontal, 24)
                .padding(.vertical, 16)
                .frame(maxWidth: .infinity, minHeight: 72, alignment: .leading)
                .background(focused ? Color.white : .clear, in: RoundedRectangle(cornerRadius: 18, style: .continuous))
                .overlay(alignment: .bottom) {
                    Rectangle().fill(.white.opacity(focused ? 0 : 0.1)).frame(height: 1)
                }
                .scaleEffect(focused ? 1.015 : 1)
                .shadow(color: .black.opacity(focused ? 0.4 : 0), radius: 20, y: 12)
                .animation(.easeOut(duration: 0.15), value: focused)
        }
    }
}

/// Number (or what's playing), title with an optional second line, and the length.
struct TVLine: View {
    var number: String?
    var playing = false
    var done = false
    let title: String
    var detail: String?
    var trailing: String

    var body: some View {
        HStack(spacing: 22) {
            Group {
                if playing { Image(systemName: "play.fill") }
                else if done { Image(systemName: "checkmark").foregroundStyle(.secondary) }
                else if let number { Text(number).foregroundStyle(.secondary).monospacedDigit() }
            }
            .frame(width: 48)
            VStack(alignment: .leading, spacing: 2) {
                Text(title).lineLimit(2).multilineTextAlignment(.leading)
                if let detail { Text(detail).font(.ui(.caption)).foregroundStyle(.secondary).lineLimit(1) }
            }
            Spacer(minLength: 16)
            Text(trailing).foregroundStyle(.secondary).monospacedDigit()
        }
    }
}

/// The progress bar with a soft track.
struct TVBar: View {
    let fraction: Double
    var height: CGFloat = 10

    var body: some View {
        GeometryReader { geometry in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.22))
                Capsule().fill(TVTheme.cream)
                    .frame(width: geometry.size.width * min(max(fraction, 0), 1))
            }
        }
        .frame(height: height)
    }
}

/// A short label above a title, such as "ALBUM".
struct TVEyebrow: View {
    let text: String
    var body: some View {
        Text(text.uppercased()).font(.ui(.caption, .bold)).kerning(2).foregroundStyle(.white.opacity(0.65))
    }
}

/// A square cover with a shadow.
struct TVLargeCover: View {
    let url: URL?
    let title: String
    let side: CGFloat

    var body: some View {
        TVCover(url: url, title: title)
            .frame(width: side, height: side)
            .shadow(color: .black.opacity(0.45), radius: 36, y: 22)
    }
}
