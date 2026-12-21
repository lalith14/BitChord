import BitChordCore
import SwiftUI

/// Settings, Content preferences: where YouTube Music's recommendations come from.
enum RecommendationsText {
    static let pureTitle = "Pure YouTube recommendations"
    static let pureSubtitle = "Home, AutoPlay and radio exactly as YouTube Music shows them for your account, "
        + "with nothing added by BitChord"
    static let countryTitle = "Recommendations country"
    static let countrySubtitle = "YouTube's charts, new songs and suggestions come from this country"
    static let languageTitle = "Recommendations language"
    static let languageSubtitle = "The language YouTube's section names are shown in"

    /// Two-letter codes YouTube takes as `gl`.
    static let countries: [(value: String, name: String)] = [
        ("IN", "India"), ("AU", "Australia"), ("US", "United States"), ("GB", "United Kingdom"),
        ("LK", "Sri Lanka"), ("SG", "Singapore"), ("MY", "Malaysia"), ("CA", "Canada"),
        ("AE", "United Arab Emirates"), ("NZ", "New Zealand"),
    ]

    /// YouTube's `hl` values; empty follows the app's own language.
    static let languages: [(value: String, name: String)] = [
        ("en-IN", "English (India)"), ("en", "English (US)"), ("en-GB", "English (UK)"),
        ("ta", "Tamil"), ("hi", "Hindi"), ("", "Same as the app"),
    ]
}

/// A Settings row with a menu of choices on its right.
struct RecommendationsPickerRow: View {
    let symbol: String
    let title: String
    let subtitle: String
    let choices: [(value: String, name: String)]
    @Binding var selection: String

    var body: some View {
        HStack(spacing: SettingsMetrics.iconGap) {
            SettingsIcon(symbol: symbol)
            SettingsRowText(title: title, subtitle: subtitle, titleLineLimit: 2)
            Spacer(minLength: 8)
            Menu {
                Picker(title, selection: $selection) {
                    ForEach(choices, id: \.value) { choice in
                        Text(choice.name).tag(choice.value)
                    }
                }
            } label: {
                HStack(spacing: 4) {
                    Text(choices.first { $0.value == selection }?.name ?? selection)
                    Image(systemName: "chevron.up.chevron.down").font(.caption2.weight(.semibold))
                }
                .font(.subheadline)
                .foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
    }
}
