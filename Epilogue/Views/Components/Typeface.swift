import Observation
import SwiftUI

// Shared with the Apple TV app.

/// The fonts to choose from in Settings. All are bundled (SIL Open Font License, texts in Resources/Fonts).
enum Typeface: String, CaseIterable, Identifiable {
    case literata, sourceSerif, lora, fraunces, figtree

    var id: String { rawValue }

    var name: String {
        switch self {
        case .literata: return "Literata"
        case .sourceSerif: return "Source Serif"
        case .lora: return "Lora"
        case .fraunces: return "Fraunces"
        case .figtree: return "Figtree"
        }
    }

    var note: String {
        switch self {
        case .literata: return "Made for reading books on screens"
        case .sourceSerif: return "Crisp and calm"
        case .lora: return "Soft, with brushed curves"
        case .fraunces: return "Old-style and warm"
        case .figtree: return "No serifs, used for all text"
        }
    }

    /// The serif fonts are for titles only; this one is for everything.
    var isForAllText: Bool { self == .figtree }

    private func file(_ weight: Font.Weight) -> String {
        let family = self == .sourceSerif ? "SourceSerif4" : name
        switch weight {
        case .bold, .heavy, .black: return family + "-Bold"
        case .semibold: return family + "-SemiBold"
        case .medium: return family + (self == .figtree ? "-Medium" : "-SemiBold")
        default: return family + "-Regular"
        }
    }

    /// Grows and shrinks with the text size chosen in iOS, like the system font does.
    func font(_ style: Font.TextStyle, _ weight: Font.Weight) -> Font {
        .custom(file(weight), size: Self.size(style), relativeTo: style)
    }

    func font(fixedSize: CGFloat, _ weight: Font.Weight) -> Font { .custom(file(weight), fixedSize: fixedSize) }

    /// Apple's own sizes for each text style.
    private static func size(_ style: Font.TextStyle) -> CGFloat {
        #if os(tvOS)
        switch style {
        case .largeTitle, .title: return 76
        case .title2: return 57
        case .title3: return 48
        case .headline, .subheadline: return 38
        case .callout: return 31
        case .caption: return 25
        case .caption2: return 23
        default: return 29
        }
        #else
        switch style {
        case .largeTitle: return 34
        case .title: return 28
        case .title2: return 22
        case .title3: return 20
        case .callout: return 16
        case .subheadline: return 15
        case .footnote: return 13
        case .caption: return 12
        case .caption2: return 11
        default: return 17
        }
        #endif
    }
}

/// The chosen font. Observable, so every screen that uses it changes as soon as another one is picked.
@Observable
final class TypefaceSetting {
    static let shared = TypefaceSetting()
    private static let key = "app.typeface"

    var choice: Typeface {
        didSet {
            UserDefaults.standard.set(choice.rawValue, forKey: Self.key)
            onChange?()
        }
    }
    @ObservationIgnored var onChange: (() -> Void)?

    private init() {
        choice = UserDefaults.standard.string(forKey: Self.key).flatMap(Typeface.init(rawValue:)) ?? .literata
    }
}

extension Font {
    /// Titles, big numbers and the small player: always in the chosen font.
    static func display(_ style: TextStyle, _ weight: Weight = .regular) -> Font {
        TypefaceSetting.shared.choice.font(style, weight)
    }

    static func display(size: CGFloat, _ weight: Weight = .regular) -> Font {
        TypefaceSetting.shared.choice.font(fixedSize: size, weight)
    }

    /// All other text: Apple's font, unless the chosen one is meant for everything.
    static func ui(_ style: TextStyle, _ weight: Weight? = nil) -> Font {
        let choice = TypefaceSetting.shared.choice
        if choice.isForAllText { return choice.font(style, weight ?? (style == .headline ? .semibold : .regular)) }
        let system = Font.system(style)
        return weight.map { system.weight($0) } ?? system
    }
}

// MARK: - Settings

struct TypefaceSettingsView: View {
    @State private var setting = TypefaceSetting.shared
    #if os(iOS)
    @AppStorage(LongTitle.scrollKey) private var scrollTitles = false
    #endif

    var body: some View {
        List {
            Section {
                ForEach(Typeface.allCases) { typeface in
                    Button { setting.choice = typeface } label: { row(typeface) }
                        #if !os(tvOS)
                        .buttonStyle(.plain)
                        #endif
                        .accessibilityAddTraits(setting.choice == typeface ? .isSelected : [])
                }
            } footer: {
                Text("Used for titles, large numbers and the small player. Figtree is used for all text in the app's pages.")
            }
            #if os(iOS)
            Section {
                Toggle("Scroll long titles", isOn: $scrollTitles)
            } footer: {
                Text("Song, album and book names that don't fit move along one line. Off, they wrap onto a second line.")
            }
            #endif
        }
        .navigationTitle("Appearance")
        #if !os(tvOS)
        .navigationBarTitleDisplayMode(.inline)
        #endif
    }

    private func row(_ typeface: Typeface) -> some View {
        HStack(spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("A Christmas Carol").font(typeface.font(.title2, .bold))
                Text("\(typeface.name) \u{2022} \(typeface.note)").font(.ui(.subheadline)).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
            if setting.choice == typeface {
                Image(systemName: "checkmark").font(.ui(.headline)).foregroundStyle(.tint)
            }
        }
        .padding(.vertical, 6)
        .contentShape(Rectangle())
    }
}
