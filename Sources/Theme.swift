import SwiftUI

/// Color themes, including high contrast ones for low vision.
enum Theme: String, CaseIterable, Identifiable {
    case standard, yellowOnBlack, whiteOnBlack, blackOnWhite, yellowOnBlue, blackOnYellow

    var id: String { rawValue }

    var name: String {
        switch self {
        case .standard: "Standard"
        case .yellowOnBlack: "Yellow on black"
        case .whiteOnBlack: "White on black"
        case .blackOnWhite: "Black on white"
        case .yellowOnBlue: "Yellow on blue"
        case .blackOnYellow: "Black on yellow"
        }
    }

    private static let yellow = Color(red: 1, green: 0.83, blue: 0)          // #FFD400
    private static let navy = Color(red: 0, green: 0.12, blue: 0.42)         // #001F6B

    var isStandard: Bool { self == .standard }

    /// Screen background.
    var background: Color {
        switch self {
        case .standard: Color(.systemBackground)
        case .yellowOnBlack, .whiteOnBlack: .black
        case .blackOnWhite: .white
        case .yellowOnBlue: Self.navy
        case .blackOnYellow: Self.yellow
        }
    }

    /// Text and lines.
    var foreground: Color {
        switch self {
        case .standard: .primary
        case .yellowOnBlack, .yellowOnBlue: Self.yellow
        case .whiteOnBlack: .white
        case .blackOnWhite, .blackOnYellow: .black
        }
    }

    /// Text on a filled button (the button fill is the foreground color).
    var onButton: Color { isStandard ? .white : background }

    var colorScheme: ColorScheme? {
        switch self {
        case .standard: nil
        case .yellowOnBlack, .whiteOnBlack, .yellowOnBlue: .dark
        case .blackOnWhite, .blackOnYellow: .light
        }
    }
}

extension Theme {
    static var current: Theme { Theme(rawValue: UserDefaults.standard.string(forKey: "theme") ?? "") ?? .standard }
}

/// Big, solid, bordered buttons. In high contrast themes every button is a solid block of the text color.
struct ThemedButtonStyle: ButtonStyle {
    let theme: Theme
    var fill: Color? = nil          // standard theme only: e.g. green Start, red Stop
    var prominent = false

    func makeBody(configuration: Configuration) -> some View {
        let bg: Color = theme.isStandard ? (fill ?? (prominent ? .accentColor : Color(.secondarySystemFill))) : theme.foreground
        let fg: Color = theme.isStandard ? (fill != nil || prominent ? .white : .accentColor) : theme.onButton
        configuration.label
            .foregroundStyle(fg)
            .padding(.horizontal, 12)
            .background(RoundedRectangle(cornerRadius: 18).fill(bg))
            .overlay(RoundedRectangle(cornerRadius: 18).stroke(theme.isStandard ? .clear : theme.foreground, lineWidth: 3))
            .opacity(configuration.isPressed ? 0.7 : 1)
    }
}

/// Recolors a Form or List sheet for the chosen theme.
struct ThemedForm: ViewModifier {
    let theme: Theme
    func body(content: Content) -> some View {
        if theme.isStandard {
            content
        } else {
            content
                .scrollContentBackground(.hidden)
                .background(theme.background)
                .foregroundStyle(theme.foreground)
                .tint(theme.foreground)
                .preferredColorScheme(theme.colorScheme)
        }
    }
}

/// Row background for themed forms: the screen color, so text keeps full contrast.
struct ThemedRow: ViewModifier {
    let theme: Theme
    func body(content: Content) -> some View {
        if theme.isStandard { content } else { content.listRowBackground(theme.background) }
    }
}

extension View {
    func themedForm(_ t: Theme) -> some View { modifier(ThemedForm(theme: t)) }
    func themedRow(_ t: Theme) -> some View { modifier(ThemedRow(theme: t)) }
}
