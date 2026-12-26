import BitChordCore
import SwiftUI
import UIKit

/// The window's root: builds the app once and hands it to every view through the environment.
///
/// In the unit-test host no app is built (tests construct what they exercise), so a test run
/// never starts the engine, restores a queue or talks to the network.
struct RootView: View {
    // `AppModel.current` first: a widget button, Siri or CarPlay may have started the app in the
    // background before any window existed (SystemAppAccess), and there must be one app, not two.
    @State private var model: AppModel? = RootView.isUnitTestHost ? nil : (AppModel.current ?? AppModel.live())

    /// XCTest injects its configuration into the host app's environment; UI tests don't (their
    /// runner is a separate process), so they get the real app.
    static var isUnitTestHost: Bool {
        ProcessInfo.processInfo.environment["XCTestConfigurationFilePath"] != nil
    }

    var body: some View {
        if let model {
            AppShell(model: model)
        } else {
            Color(.systemBackground)
        }
    }
}

/// The running app: the tab shell with every environment value it reads, the theme and language,
/// deep links, and the scene lifecycle.
struct AppShell: View {
    let model: AppModel
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage(OnboardingScreen.doneKey) private var onboardingDone = false
    @State private var onboardingPresented = false
    @State private var pendingSignIn = false
    @State private var askingForAnalytics = false
    @State private var playlistApproval: OfflineSyncController.Approval?
    @State private var backupPrompt: BackupImport.Prompt?

    private var nextBackupPrompt: BackupImport.Prompt? {
        guard scenePhase == .active, onboardingDone, !onboardingPresented, !pendingSignIn,
              !askingForAnalytics, playlistApproval == nil, model.router.sheet == nil,
              !model.router.nowPlaying.isPresented else { return nil }
        return model.backupImport.pending
    }

    private var nextPlaylistApproval: OfflineSyncController.Approval? {
        guard scenePhase == .active, onboardingDone, !onboardingPresented, !pendingSignIn,
              !askingForAnalytics, !canAskForAnalytics, model.router.sheet == nil,
              model.backupImport.pending == nil || playlistApproval != nil,
              !model.router.nowPlaying.isPresented else { return nil }
        return model.offlineSync.approvals.first
    }

    private var canAskForAnalytics: Bool {
        AppUsageReporter.isConfigured && !model.launch.isUITest && model.backupImport.pending == nil &&
        onboardingDone && !onboardingPresented && !pendingSignIn &&
        scenePhase == .active && model.router.sheet == nil &&
        !model.router.nowPlaying.isPresented && model.settings.appAnalyticsChoice == .undecided
    }

    private func updateAnalytics() {
        guard !model.launch.isUITest, scenePhase != .inactive || model.settings.appAnalyticsChoice != .allowed else { return }
        model.appUsage.update(settings: model.settings, foreground: scenePhase == .active,
                              isPad: UIDevice.current.userInterfaceIdiom == .pad)
    }

    var body: some View {
        RootTabView()
            .id(model.languageRevision)
            .environment(model)
            .environment(model.router)
            .environment(model.player)
            .environment(model.settings)
            .environment(model.likeState)
            .environment(model.searchHistory)
            // Theme.kt: System follows the device; Light and Dark force it on every screen,
            // presented sheets included.
            .preferredColorScheme(model.settings.themeMode.colorScheme)
            // The in-app language (LanguageBundle): number formats and right-to-left mirroring.
            .environment(\.locale, LanguageBundle.locale)
            .environment(\.layoutDirection, LanguageBundle.layoutDirection)
            .onOpenURL { url in model.open(url) }
            .task(id: nextBackupPrompt?.id) {
                guard let next = nextBackupPrompt else { return }
                do {
                    // A local picker may still be animating away when decoding finishes.
                    repeat {
                        try await Task.sleep(for: .milliseconds(350))
                    } while AppRouter.hasActiveModalPresentation()
                    if nextBackupPrompt?.id == next.id { backupPrompt = next }
                } catch is CancellationError {
                    return
                } catch {
                    DebugLog.w("Backup", "Import confirmation interrupted")
                }
            }
            .alert(backupPrompt?.file == nil ? L10n.importData : L10n.importBackupTitle,
                   isPresented: Binding(get: { backupPrompt != nil }, set: { if !$0 { backupPrompt = nil } }),
                   presenting: backupPrompt) { prompt in
                if prompt.file != nil {
                    Button(L10n.importData, role: .destructive) {
                        let backup = SettingsBackup(settings: model.settings, stats: model.replayStats,
                                                    searchHistory: model.searchHistory)
                        model.backupImport.respond(to: prompt, restoreUsing: backup)
                    }
                    Button(L10n.cancel, role: .cancel) { model.backupImport.respond(to: prompt) }
                } else {
                    Button(L10n.done) { model.backupImport.respond(to: prompt) }
                }
            } message: { prompt in
                Text(verbatim: prompt.message)
            }
            .onContinueUserActivity(NSUserActivityTypeBrowsingWeb) { activity in
                if let url = activity.webpageURL { model.open(url) }
            }
            .onChange(of: scenePhase) { _, phase in
                model.scenePhaseChanged(phase)
                updateAnalytics()
            }
            .onChange(of: model.settings.appAnalyticsChoice, initial: true) { updateAnalytics() }
            .task(id: canAskForAnalytics) {
                guard canAskForAnalytics else { return }
                do {
                    try await Task.sleep(for: .milliseconds(850))
                    if canAskForAnalytics { askingForAnalytics = true }
                } catch { return }
            }
            .alert(L10n.appAnalyticsTitle, isPresented: $askingForAnalytics) {
                Button(L10n.appAnalyticsAllow) { model.settings.appAnalyticsChoice = .allowed }
                Button(L10n.appAnalyticsDecline, role: .cancel) { model.settings.appAnalyticsChoice = .declined }
            } message: {
                Text(L10n.appAnalyticsMessage)
            }
            .task(id: nextPlaylistApproval?.id) {
                playlistApproval = nil
                guard let next = nextPlaylistApproval else { return }
                do {
                    // Settings also presents sheets locally, outside the router.
                    repeat {
                        try await Task.sleep(for: .milliseconds(400))
                    } while AppRouter.hasActiveModalPresentation()
                    if nextPlaylistApproval?.id == next.id { playlistApproval = next }
                } catch is CancellationError {
                    return
                } catch {
                    DebugLog.d("Downloads", "Playlist confirmation interrupted")
                }
            }
            .alert(item: $playlistApproval) { approval in
                Alert(title: Text(approval.title),
                      message: Text(L10n.playlistSyncConfirm(approval.count)),
                      primaryButton: .default(Text(L10n.download)) {
                          model.offlineSync.respond(to: approval, download: true)
                      },
                      secondaryButton: .cancel(Text(L10n.later)) {
                          model.offlineSync.respond(to: approval, download: false)
                      })
            }
            .task { model.start() }
            .task {
                // First run only: users upgrading with an active account or queue skip onboarding.
                guard !onboardingDone else { return }
                do {
                    try await Task.sleep(for: .milliseconds(700))
                } catch {
                    return
                }
                if model.accounts.isSignedIn || model.player.currentSong != nil || model.player.hasNext {
                    onboardingDone = true
                } else {
                    onboardingPresented = true
                }
            }
            .fullScreenCover(
                isPresented: $onboardingPresented,
                onDismiss: {
                    if pendingSignIn {
                        pendingSignIn = false
                        model.router.present(.googleSignIn)
                    }
                }
            ) {
                OnboardingScreen {
                    pendingSignIn = true
                }
                .environment(model)
                .environment(model.router)
                .environment(model.settings)
                .preferredColorScheme(model.settings.themeMode.colorScheme)
                .environment(\.locale, LanguageBundle.locale)
                .environment(\.layoutDirection, LanguageBundle.layoutDirection)
            }
    }
}
