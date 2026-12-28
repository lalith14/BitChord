import BitChordCore
import SwiftUI

// The Settings hub in the "clean iOS list" layout: the account card, then five short groups of
// pages, each row with a coloured icon tile, a one-line description and its current value, like
// the iPhone's own Settings app.

/// Where a hub row goes.
enum SettingsHubDestination: Hashable {
    case page(SettingsCategory)
    case sources
    case widgets
    case language
    case updates
    case about
}

/// One row on the hub.
struct SettingsHubItem: Identifiable, Hashable {
    let destination: SettingsHubDestination
    let title: String
    let summary: String
    let symbol: String
    let tint: Color

    var id: SettingsHubDestination { destination }

    init(_ category: SettingsCategory, tint: Color) {
        destination = .page(category)
        title = category.title
        summary = category.summary
        symbol = category.symbol
        self.tint = tint
    }

    init(_ destination: SettingsHubDestination, title: String, summary: String, symbol: String, tint: Color) {
        self.destination = destination
        self.title = title
        self.summary = summary
        self.symbol = symbol
        self.tint = tint
    }
}

/// One group of hub rows under a header.
struct SettingsHubSection: Identifiable {
    let id: String
    let header: String
    let items: [SettingsHubItem]

    /// The hub's layout, top to bottom.
    static let all: [SettingsHubSection] = [
        SettingsHubSection(id: "listening", header: "Listening", items: [
            SettingsHubItem(.sound, tint: Color(red: 0.90, green: 0.25, blue: 0.31)),
            SettingsHubItem(.sources, title: "Lossless sources", summary: "Your add-ons, in the order they're asked",
                            symbol: "diamond.fill", tint: Color(red: 0.56, green: 0.36, blue: 0.90)),
            SettingsHubItem(.playback, tint: Color(red: 0.94, green: 0.55, blue: 0.18)),
        ]),
        SettingsHubSection(id: "whatYouSee", header: "What you see", items: [
            SettingsHubItem(.home, tint: Color(red: 0.23, green: 0.51, blue: 0.97)),
            SettingsHubItem(.nowPlaying, tint: Color(red: 0.88, green: 0.27, blue: 0.48)),
            SettingsHubItem(.look, tint: Color(red: 0.35, green: 0.34, blue: 0.84)),
        ]),
        SettingsHubSection(id: "offlineAndData", header: "Offline and data", items: [
            SettingsHubItem(.downloads, tint: Color(red: 0.18, green: 0.66, blue: 0.31)),
            SettingsHubItem(.storage, tint: Color(red: 0.42, green: 0.42, blue: 0.44)),
            SettingsHubItem(.backup, tint: Color(red: 0.18, green: 0.66, blue: 0.72)),
        ]),
        SettingsHubSection(id: "onYourIPhone", header: "On your iPhone", items: [
            SettingsHubItem(.widgets, title: "Widgets and Live Activity", summary: "Home Screen, Lock Screen, Dynamic Island",
                            symbol: "square.grid.2x2.fill", tint: Color(red: 0.88, green: 0.66, blue: 0.0)),
            SettingsHubItem(.connections, tint: Color(red: 0.23, green: 0.51, blue: 0.97)),
            SettingsHubItem(.language, title: "Language", summary: "The app's language",
                            symbol: "globe", tint: Color(red: 0.42, green: 0.42, blue: 0.44)),
        ]),
        SettingsHubSection(id: "help", header: "Help", items: [
            SettingsHubItem(.updates, title: "Updates", summary: "Check for a new build",
                            symbol: "arrow.down.circle.fill", tint: Color(red: 0.18, green: 0.66, blue: 0.31)),
            SettingsHubItem(.advanced, tint: Color(red: 0.42, green: 0.42, blue: 0.44)),
            SettingsHubItem(.about, title: "About", summary: "Credits, links and licences",
                            symbol: "info.circle.fill", tint: Color(red: 0.42, green: 0.42, blue: 0.44)),
        ]),
    ]
}

/// The iPhone Settings icon: a white glyph on a rounded colour tile.
struct SettingsTileIcon: View {
    let symbol: String
    let tint: Color
    @ScaledMetric(relativeTo: .body) private var box: CGFloat = 30

    var body: some View {
        Image(systemName: symbol)
            .font(.system(size: box * 0.52, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: box, height: box)
            .background(tint, in: RoundedRectangle(cornerRadius: box * 0.27, style: .continuous))
            .accessibilityHidden(true)
    }
}

/// A hub row: tile, title over a one-line description, the current value and a chevron.
struct SettingsHubRow: View {
    let item: SettingsHubItem
    let value: String?
    let action: () -> Void
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                SettingsTileIcon(symbol: item.symbol, tint: item.tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title)
                        .font(.body)
                        .foregroundStyle(.primary)
                        .lineLimit(typeSize.isAccessibilitySize ? 3 : 1)
                    Text(item.summary)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(typeSize.isAccessibilitySize ? nil : 1)
                    if typeSize.isAccessibilitySize, let value {
                        Text(value).foregroundStyle(.secondary)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .alignmentGuide(.listRowSeparatorLeading) { $0[.leading] }
                if let value, !typeSize.isAccessibilitySize {
                    Text(value)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                }
                SettingsChevron()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(SettingsRowButtonStyle())
        .accessibilityElement(children: .combine)
    }
}

/// The card at the top of the hub: who is signed in, and what the account page holds.
struct SettingsAccountCard: View {
    let account: Account?
    let signedIn: Bool
    let action: () -> Void
    @ScaledMetric(relativeTo: .title2) private var avatar: CGFloat = 56

    var body: some View {
        Button(action: action) {
            HStack(spacing: 14) {
                avatarView
                VStack(alignment: .leading, spacing: 3) {
                    Text(signedIn ? (account?.name.isEmpty == false ? account!.name : L10n.signedIn) : "Sign in")
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text(signedIn
                         ? (account?.email.isEmpty == false ? account!.email : "YouTube Music account")
                         : "Your YouTube Music library, history and playlists")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Text("Account · Last.fm · Discord · Spotify")
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                SettingsChevron()
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(SettingsRowButtonStyle())
        .accessibilityElement(children: .combine)
        .accessibilityIdentifier("settings.accountCard")
    }

    @ViewBuilder
    private var avatarView: some View {
        if signedIn, let url = account?.thumbnailUrl, !url.isEmpty {
            ArtworkImage(url, pixels: 168, cornerRadius: avatar / 2, placeholderSymbol: AppSymbol.account)
                .frame(width: avatar, height: avatar)
                .clipShape(Circle())
                .accessibilityHidden(true)
        } else {
            Text(initial)
                .font(.title2.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: avatar, height: avatar)
                .background(Color(red: 0.90, green: 0.25, blue: 0.31), in: Circle())
                .accessibilityHidden(true)
        }
    }

    private var initial: String {
        guard signedIn, let first = account?.name.first else { return "?" }
        return String(first).uppercased()
    }
}

/// The line under a page's title saying what the page is for.
struct SettingsPageIntro: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .listRowBackground(Color.clear)
            .listRowInsets(EdgeInsets(top: 2, leading: 20, bottom: 0, trailing: 20))
    }
}

/// Log lines for the new layout, so a shared log shows which Settings the build has.
enum SettingsLayoutLog {
    @MainActor private static var hubLogged = false

    @MainActor static func hubOpened() {
        guard !hubLogged else { return }
        hubLogged = true
        let pages = SettingsHubSection.all.reduce(0) { $0 + $1.items.count }
        TrackLog.i("Settings", "Settings opened in the clean iOS layout: \(SettingsHubSection.all.count) groups, "
                   + "\(pages) pages, \(SettingsRowID.allCases.count) settings", about: nil)
    }

    @MainActor static func pageOpened(_ category: SettingsCategory, rows: Int) {
        TrackLog.i("Settings", "Settings page '\(category.title)' opened (\(rows) settings shown)", about: nil)
    }
}

/// Descriptions written for the redesign for rows that had none. English only for now.
enum SettingsWords {
    static let hideHomeChipsSubtitle = "Hides the row of mood and genre buttons at the top of Home"
    static let hideRecentsSubtitle = "Hides your recently played row on Home"
    static let adaptiveQualityTitle = "Adapt to your connection"
    static let adaptiveQualitySubtitle = "Steps quality down while the connection is too slow for it, and back up once it isn't. Never above your choice."
    static let letterSyncTitle = "Letter-by-letter lyrics"
    static let letterSyncSubtitle = "Each letter lights up and rises as it's sung. Off lights each word whole."
    static let driftTitle = "Moving cover colours"
    static let driftSubtitle = "The cover's colours drift slowly behind the player while music plays"
    static let bassPulseTitle = "Pulse with the bass"
    static let bassPulseSubtitle = "Part of the background swells on each bass beat"
    static let backdropLowPowerTitle = "Pause in Low Power Mode"
    static let backdropLowPowerSubtitle = "Stops the moving colours to save battery while Low Power Mode is on"
    static let portraitCoverTitle = "Taller cover"
    static let portraitCoverSubtitle = "The big cover reaches further down the player, behind the song's title. The sides are cropped a little."
    static let smoothnessLogTitle = "Log screen stutters"
    static let smoothnessLogSubtitle = "Also notes when the screen stutters or freezes. Uses more battery, so turn it on only while you're chasing a stutter."
    static let hideLibraryArtists = "Hide Artists in Library"
    static let hideLibrarySubscriptions = "Hide Subscriptions in Library"
    static let hideLibraryPodcasts = "Hide Podcasts in Library"
    static let hideLibrarySubtitle = "Only hides the row in Library; nothing is unfollowed"
    static let pureBlackTitle = "Pure black (OLED)"
    static let pureBlackSubtitle = "In the dark theme, lists, Settings and the mini player go true black instead of dark grey"
    static let creditsLeft = "credits left"
    static let creditsReset = "Resets"
    static let creditsUsedUp = "Used up"
    static let creditsBack = "Back at"
    static let creditsNotUsedYet = "Not used yet today"
    static let hideHomeMoodsSubtitle = "Hides the moods section on Home"
}
