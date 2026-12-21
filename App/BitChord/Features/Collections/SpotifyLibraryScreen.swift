// Displays the listener's Spotify playlists and Liked Songs for browsing and YouTube Music playback.

import BitChordCore
import Canvas
import Integrations
import SwiftUI

/// Spotify library screen (ports ui/screens/SpotifyLibraryScreen.kt), pushed from Library -> Spotify.
struct SpotifyLibraryScreen: View {
    @Environment(AppModel.self) private var model
    @Environment(AppSettings.self) private var settings

    @State private var playlists: [SpotifyPlaylist] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var showingSpotifyLogin = false
    @State private var showingSpdcSetup = false
    @State private var needsSignIn = false
    @State private var loadID = UUID()
    @State private var loadedConnection: Connection?

    private enum Connection: Equatable {
        case oauth(Int)
        case saved(Int)
    }

    private var store: CollectionsStore { CollectionsStore.shared(for: model) }
    private var connection: Connection? {
        if let id = model.spotifyAccount.sessionID { return .oauth(id) }
        let saved = settings.spotifySpdcToken.trimmingCharacters(in: .whitespacesAndNewlines)
        return saved.isEmpty ? nil : .saved(saved.hashValue)
    }

    var body: some View {
        Group {
            if connection == nil || (needsSignIn && loadedConnection == connection) {
                signedOutView
            } else if loadedConnection != connection || (isLoading && playlists.isEmpty) {
                ProgressView(L10n.spotifyLibraryLoading)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let errorMessage, playlists.isEmpty {
                MessageState(message: errorMessage, actionLabel: L10n.retry) {
                    Task { await reload() }
                }
            } else {
                playlistList
            }
        }
        .navigationTitle(L10n.spotify)
        .navigationBarTitleDisplayMode(.large)
        .toolbar {
            ToolbarItemGroup(placement: .topBarTrailing) {
                Button {
                    Haptics.shared.play(.tap)
                    model.router.present(.spotifyImport)
                } label: {
                    Image(systemName: "link.badge.plus")
                }
                .accessibilityLabel(L10n.spotifyImportTitle)

                if connection != nil {
                    Button {
                        Haptics.shared.play(.tap)
                        Task { await reload() }
                    } label: {
                        Image(systemName: "arrow.clockwise")
                    }
                    .disabled(isLoading)
                    .accessibilityLabel(L10n.retry)
                }
            }
        }
        .sheet(isPresented: $showingSpotifyLogin) {
            SpotifyLibrarySignInSheet(account: model.spotifyAccount)
                .environment(model)
                .environment(settings)
        }
        .navigationDestination(isPresented: $showingSpdcSetup) {
            SpotifyCanvasSetupScreen()
        }
        .task(id: connection) {
            if loadedConnection != connection {
                loadID = UUID()
                loadedConnection = connection
                playlists = []
                needsSignIn = false
                errorMessage = nil
                isLoading = false
            }
            if connection != nil { await reload() }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("screen.spotifyLibrary")
    }

    private var signedOutView: some View {
        VStack(spacing: 16) {
            Spacer()
            ZStack {
                Circle()
                    .fill(Color(red: 0.114, green: 0.725, blue: 0.329).opacity(0.16))
                    .frame(width: 72, height: 72)
                Image(systemName: "music.note.list")
                    .font(.system(size: 30, weight: .semibold))
                    .foregroundStyle(Color(red: 0.114, green: 0.725, blue: 0.329))
            }
            .accessibilityHidden(true)

            Text(L10n.spotify)
                .font(AppTheme.Typeface.headline)
            Text(needsSignIn ? L10n.tr("spotify_expired") : model.spotifyAccount.failure?.message ?? L10n.spotifyReadAccess)
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal, 32)

            VStack(spacing: 10) {
                Button {
                    Haptics.shared.play(.tap)
                    showingSpotifyLogin = true
                } label: {
                    Text(L10n.spotifySignIn)
                        .font(.body.weight(.semibold))
                        .frame(maxWidth: 260)
                        .frame(height: 46)
                }
                .buttonStyle(.borderedProminent)
                .tint(Color(red: 0.114, green: 0.725, blue: 0.329))
                .accessibilityIdentifier("spotifyLibrary.signIn")

                Button {
                    Haptics.shared.play(.tap)
                    showingSpdcSetup = true
                } label: {
                    Text(L10n.spotifyUseSpdcToken)
                        .font(.subheadline.weight(.medium))
                }
                .buttonStyle(.plain)
                .foregroundStyle(.secondary)
                .padding(.top, 4)
                .accessibilityIdentifier("spotifyLibrary.useSpdc")
            }
            .padding(.top, 4)

            Spacer()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.horizontal, CollectionsMetrics.gutter)
    }

    private var playlistList: some View {
        let items = [
            SpotifyPlaylist(
                id: SpotifyBrowse.likedId,
                name: L10n.spotifyLikedSongs,
                owner: L10n.spotify,
                coverUrl: SpotifyBrowse.likedCoverUrl,
                trackCount: 0
            )
        ] + playlists

        return ScrollView {
            LazyVStack(spacing: 0) {
                if let errorMessage {
                    Text(errorMessage)
                        .font(.footnote)
                        .foregroundStyle(.red)
                        .padding(.horizontal, CollectionsMetrics.gutter)
                        .padding(.bottom, 8)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                ForEach(items) { playlist in
                    playlistRow(playlist)
                    if playlist.id != items.last?.id {
                        Divider()
                            .padding(.leading, CollectionsMetrics.gutter + 66)
                    }
                }

                if playlists.isEmpty && !isLoading {
                    Text(L10n.spotifyNoPlaylists)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .padding(.top, 24)
                }
            }
            .padding(.vertical, 8)
        }
        .refreshable {
            await reload()
        }
        .collectionsListBottomInset()
    }

    private func playlistRow(_ playlist: SpotifyPlaylist) -> some View {
        let browseId = SpotifyBrowse.playlistBrowseId(playlist.id)
        let seed = BrowseItem(
            browseId: browseId,
            title: playlist.name,
            subtitle: playlist.owner,
            thumbnailUrl: playlist.coverUrl,
            type: .playlist
        )
        let subtitle: String = {
            if playlist.trackCount > 0 && !playlist.owner.isEmpty {
                return "\(playlist.owner) · \(L10n.trackCountPlural(playlist.trackCount))"
            }
            if playlist.trackCount > 0 {
                return L10n.trackCountPlural(playlist.trackCount)
            }
            return playlist.owner
        }()

        return Button {
            Haptics.shared.play(.tap)
            model.router.open(.playlist(browseId: browseId, seed: seed))
        } label: {
            HStack(spacing: 14) {
                ArtworkImage(playlist.coverUrl, pixels: ArtworkSize.row, cornerRadius: AppTheme.artCorner)
                    .artworkFrame(52, cornerRadius: AppTheme.artCorner)
                VStack(alignment: .leading, spacing: 2) {
                    Text(playlist.name)
                        .font(CollectionsType.title)
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    if !subtitle.isEmpty {
                        Text(subtitle)
                            .font(CollectionsType.bodySmall)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                Image(systemName: "chevron.right")
                    .font(.system(size: 13, weight: .semibold))
                    .foregroundStyle(.tertiary)
            }
            .padding(.horizontal, CollectionsMetrics.gutter)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("spotifyLibrary.playlist.\(playlist.id)")
    }

    @MainActor
    private func reload() async {
        guard let source = connection, !Task.isCancelled else { return }
        let request = UUID()
        loadID = request
        isLoading = true
        errorMessage = nil
        defer { if request == loadID { isLoading = false } }
        do {
            let fetched = try await store.service.spotifyPlaylists()
            try Task.checkCancellation()
            guard source == connection, request == loadID else { return }
            needsSignIn = false
            playlists = fetched
        } catch is CancellationError {
            return
        } catch {
            guard source == connection, request == loadID, !Task.isCancelled else { return }
            DebugLog.w("SpotifyLibrary", "Could not refresh Spotify playlists")
            switch error {
            case SpotifyLibraryError.notConnected, SpotifyLibraryError.httpError(401), SpotifyAccount.Failure.expired:
                playlists = []
                needsSignIn = true
            case let failure as SpotifyAccount.Failure:
                errorMessage = failure.message
            default:
                errorMessage = L10n.tr("spotify_retry")
            }
        }
    }
}
