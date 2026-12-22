import SwiftUI

enum WinARMTheme {
    static let bg = Color(red: 0.04, green: 0.06, blue: 0.10)
    static let card = Color(red: 0.09, green: 0.12, blue: 0.19)
    static let cardBorder = Color.white.opacity(0.08)
    static let accent = Color(red: 0.22, green: 0.56, blue: 1.0)
    static let accentSoft = Color(red: 0.22, green: 0.56, blue: 1.0).opacity(0.18)
    static let ok = Color(red: 0.18, green: 0.80, blue: 0.44)
    static let warn = Color(red: 1.0, green: 0.68, blue: 0.16)
    static let danger = Color(red: 0.96, green: 0.30, blue: 0.34)
    static let textPrimary = Color.white
    static let textSecondary = Color.white.opacity(0.65)
}

struct GlassCardModifier: ViewModifier {
    func body(content: Content) -> some View {
        content
            .padding(14)
            .background(
                RoundedRectangle(cornerRadius: 16, style: .continuous)
                    .fill(WinARMTheme.card)
                    .overlay(
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .stroke(WinARMTheme.cardBorder, lineWidth: 1)
                    )
            )
    }
}

extension View {
    func glassCard() -> some View {
        modifier(GlassCardModifier())
    }
}
