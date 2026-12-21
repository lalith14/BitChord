// About and developer details screen showing version info and maintainer links.

import BitChordCore
import SwiftUI

/// Settings sub-screen displaying developer details, app version, and community links.
struct AboutScreen: View {
    @Environment(\.openURL) private var openURL

    private var appBuild: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? "1"
    }

    var body: some View {
        List {
            Section {
                headerCard
                    .listRowBackground(Color.clear)
                    .listRowInsets(EdgeInsets(top: 12, leading: 0, bottom: 8, trailing: 0))
            }

            SettingsGroup(header: "Developer & Links") {
                SettingsRow(
                    symbol: "tag",
                    title: "Version",
                    subtitle: "Installed BitChord build",
                    value: "v\(SettingsBackup.appVersion) (\(appBuild))"
                )
                linkRow(
                    symbol: "person.crop.circle.fill",
                    title: "iOS Developer & Maintainer",
                    subtitle: "Karthik (K007-K)",
                    urlString: "https://github.com/K007-K"
                )
                NavigationLink {
                    CreditsAndLicenses()
                } label: {
                    SettingsRow(symbol: "doc.text", title: "Credits & Licenses",
                                subtitle: "Authors and open-source notices")
                }
                linkRow(
                    symbol: "chevron.left.forwardslash.chevron.right",
                    title: "GitHub Repository",
                    subtitle: "K007-K/BitChord",
                    urlString: "https://github.com/K007-K/BitChord"
                )
                linkRow(
                    symbol: "globe",
                    title: "Website",
                    subtitle: "bitchord-jade.vercel.app",
                    urlString: "https://bitchord-jade.vercel.app/"
                )
                linkRow(
                    symbol: "bubble.left.and.bubble.right.fill",
                    title: "Discord",
                    subtitle: "Join community & support chat",
                    urlString: "https://discord.gg/pDdKfrdHY6"
                )
            }
        }
        .settingsGroupList()
        .collectionsListBottomInset()
        .navigationTitle("About & Developer")
        .navigationBarTitleDisplayMode(.large)
    }

    private var headerCard: some View {
        VStack(spacing: 10) {
            Image("bch-logo")
                .renderingMode(.template)
                .resizable()
                .scaledToFit()
                .frame(width: 52, height: 36)
                .foregroundStyle(.white)
                .padding(18)
                .background(
                    LinearGradient(
                        colors: [
                            Color(red: 0.98, green: 0.36, blue: 0.45),
                            Color(red: 0.98, green: 0.14, blue: 0.23),
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    in: RoundedRectangle(cornerRadius: 24, style: .continuous)
                )
                .shadow(color: .red.opacity(0.28), radius: 14, y: 6)
                .accessibilityHidden(true)

            Text("BitChord")
                .font(.title2.weight(.bold))

            Text("iOS by Karthik (K007-K)")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
    }

    private func linkRow(symbol: String, title: String, subtitle: String, urlString: String) -> some View {
        SettingsRow(symbol: symbol, title: title, subtitle: subtitle) {
            if let url = URL(string: urlString) {
                openURL(url)
            }
        }
    }
}

private struct CreditsAndLicenses: View {
    var body: some View {
        List {
            SettingsGroup(header: "Contributors") {
                SettingsRow(title: "Karthik (K007-K)", subtitle: "iOS developer and maintainer")
                SettingsRow(title: "Kushagra Singh & contributors", subtitle: "Original BitChord for Android")
                SettingsRow(title: "Maanya Patel (maanya145)", subtitle: "Initial iOS port")
                SettingsRow(title: "Pradeep Naru (pradeep-git-dev)", subtitle: "Animated artwork and storefront fixes")
            }
            SettingsGroup(header: "Open Source", footer: "For source code, open GitHub Repository on the About & Developer screen.") {
                document("Third-party notices", "Project credits and attributions", "THIRD-PARTY-NOTICES.md")
                document("GPL v3", "BitChord for iOS", "LICENSE")
                document("AGPL v3", "Orchard by SFG545", "LICENSES/AGPL-3.0.txt")
                document("LGPL v2.1", "AMSMB2 and libsmb2", "LICENSES/LGPL-2.1.txt")
                document("Apache License 2.0", "AndroidX Core and Palette", "LICENSES/Apache-2.0.txt")
                document("MIT License", "Beat This!, beat_this_cpp, Open-Unmix and AMSMB2", "LICENSES/MIT.txt")
                document("MD4 notices", "RSA Data Security, Inc.", "LICENSES/MD4.txt")
            }
        }
        .settingsGroupList()
        .collectionsListBottomInset()
        .navigationTitle("Credits & Licenses")
        .navigationBarTitleDisplayMode(.large)
    }

    private func document(_ title: String, _ subtitle: String, _ path: String) -> some View {
        NavigationLink {
            LicenseDocument(path: path)
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
        } label: {
            SettingsRow(title: title, subtitle: subtitle)
        }
    }
}

/// Read the same documents shipped in the repository, even when the device is offline.
private struct LicenseDocument: View {
    let path: String

    var body: some View {
        ScrollView {
            content
                .font(.callout)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding()
        }
        .collectionsListBottomInset()
    }

    private var content: Text {
        do {
            let file = Bundle.main.bundleURL.appendingPathComponent(path)
            let source = try String(contentsOf: file, encoding: .utf8)
            guard file.pathExtension == "md" else {
                // Reflow hard-wrapped paragraphs for narrow screens without editing the files.
                let text = source
                    .replacingOccurrences(of: #"(?m)^[ \t]+"#, with: "", options: .regularExpression)
                    .replacingOccurrences(of: #"(?<=[\w,])\n(?=[a-z])"#, with: " ", options: .regularExpression)
                return Text(verbatim: text)
            }

            // Keep headings and links readable on a phone. Local licences have their own rows.
            let notices = source
                .replacingOccurrences(of: #"(?m)^#{1,3} (.+)$"#, with: "**$1**", options: .regularExpression)
                .replacingOccurrences(of: #"\[([^\]]+)\]\(LICENSE[^)]*\)"#, with: "$1", options: .regularExpression)
            do {
                return Text(try AttributedString(markdown: notices, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace)))
            } catch {
                DebugLog.w("About", "Cannot format third-party notices", error: error)
                return Text(verbatim: source)
            }
        } catch {
            DebugLog.w("About", "Cannot read bundled document \(path)", error: error)
            return Text("This document is unavailable. Open the GitHub repository from About & Developer to read it.")
        }
    }
}
