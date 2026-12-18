import AppCore
import SwiftUI

extension View {
    /// Dates, numbers and plural rules in this view follow the interface
    /// language instead of the system's, and change with it.
    func interfaceLanguage(_ l10n: L10n) -> some View {
        modifier(InterfaceLanguageModifier(l10n: l10n))
    }
}

private struct InterfaceLanguageModifier: ViewModifier {
    let l10n: L10n

    func body(content: Content) -> some View {
        content
            .environment(\.locale, l10n.locale)
            .environment(l10n)
    }
}

/// The language switch (onboarding's top-right corner and General settings).
/// Takes effect at once; nothing restarts. Each language is named in itself,
/// so either one can be found whatever is showing now.
struct LanguagePicker: View {
    let l10n: L10n

    var body: some View {
        SegmentedChoice(
            options: AppLanguage.allCases.map { .init(value: $0, title: l10n(Self.nameKey($0))) },
            selection: Binding(get: { l10n.language }, set: { l10n.setLanguage($0) })
        )
        .accessibilityElement(children: .contain)
        .accessibilityLabel(Text(l10n("common.language.label")))
    }

    static func nameKey(_ language: AppLanguage) -> String {
        switch language {
        case .english: "common.language.english"
        case .simplifiedChinese: "common.language.simplifiedChinese"
        }
    }
}
