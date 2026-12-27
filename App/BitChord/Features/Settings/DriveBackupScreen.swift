// Google Drive backup, sync schedule, and cross-device Replay management settings screen.
import BitChordCore
import SwiftUI

/// Opened from Settings → Your data → Google Drive Backup.
/// Manages Google Drive OAuth, automatic backup cadence, synced devices, and device restore.
struct DriveBackupScreen: View {
    @Environment(AppModel.self) private var app
    @State private var manager = DriveBackupManager.shared
    @State private var downloadsBackup = DriveDownloadsBackup.shared
    @State private var showingDevices = false
    @State private var refreshOnOpen = true
    @State private var checkingDevices = true
    @State private var deviceToDelete: RemoteDriveDevice?
    @State private var confirmRestoreDownloads = false
    @State private var confirmDeleteDownloads = false

    var body: some View {
        List {
            driveAccountSection

            if manager.isConnected {
                downloadedSongsSection
                scheduleSection
                if !manager.needsDevice { syncedDevicesSection }
            }
        }
        .settingsGroupList()
        .collectionsListBottomInset()
        .navigationTitle("Google Drive Backup")
        .navigationBarTitleDisplayMode(.large)
        .modifier(DriveBackupAlertsModifier(
            deviceToDelete: $deviceToDelete,
            confirmRestoreDownloads: $confirmRestoreDownloads,
            confirmDeleteDownloads: $confirmDeleteDownloads,
            manager: manager,
            downloadsBackup: downloadsBackup
        ))
        .sheet(isPresented: $showingDevices) {
            DriveDevicesSheet(manager: manager, refreshOnOpen: refreshOnOpen)
        }
        #if DEBUG
        .onAppear {
            if SettingsDebugLaunch.rawTarget == "driveDevices", manager.isConnected { showingDevices = true }
        }
        #endif
        .task(id: manager.accountEmail) {
            guard manager.isConnected else { return }
            checkingDevices = true
            if !manager.needsDevice && !showingDevices {
                await manager.refreshDevices()
            }
            guard !Task.isCancelled else { return }
            checkingDevices = false
            await downloadsBackup.refreshRemoteSummary()
        }
    }

    @ViewBuilder
    private var driveAccountSection: some View {
        SettingsGroup(header: "Google Drive", topSpacing: 8) {
            VStack(alignment: .leading, spacing: 8) {
                Text("BitChord uses your Google name and email to identify your account. Replay, settings, search history and device details sync to a hidden folder in Google Drive.")
                Text("Back Up & Sync Now also saves downloaded songs, artwork and collection details in My Drive › BitChord Backups › Downloads when access is granted. Automatic downloads backup is optional.")
                Text("BitChord can manage files it creates or you share with it. Backups go directly to Google and stay in Drive after you disconnect.")
            }
            .font(.subheadline)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)

            if manager.isConnected {
                LabeledContent("Google Account", value: manager.accountEmail ?? "")
                if !manager.needsDevice, let lastSyncAt = manager.lastSyncAt {
                    LabeledContent("Last Synced", value: lastSyncAt.formatted(date: .abbreviated, time: .shortened))
                }
                if let status = manager.statusText ?? (downloadsBackup.isRunning ? downloadsBackup.statusText : nil) {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(status)
                            .foregroundStyle(.secondary)
                    }
                }
                if !manager.needsDevice {
                    Button {
                        Task { await manager.syncNow(stats: app.replayStats, downloadLibrary: app.downloadLibrary) }
                    } label: {
                        Label("Back Up & Sync Now", systemImage: "arrow.triangle.2.circlepath")
                    }
                    .disabled(manager.isSyncing || downloadsBackup.isRunning)
                }
                SettingsRow(
                    symbol: "rectangle.on.rectangle",
                    title: manager.needsDevice ? L10n.driveChooseDevice : L10n.driveRestoreAsTitle,
                    subtitle: manager.needsDevice ? L10n.driveChooseDeviceSubtitle : L10n.driveRestoreAsSubtitle
                ) {
                    refreshOnOpen = true
                    showingDevices = true
                }
                .disabled(manager.isSyncing || downloadsBackup.isRunning)

                Button("Disconnect Google Drive", role: .destructive) {
                    Task { await manager.disconnect(stats: app.replayStats) }
                }
                .disabled(manager.isSyncing || downloadsBackup.isRunning)
            } else {
                if let status = manager.statusText ?? (downloadsBackup.isRunning ? downloadsBackup.statusText : nil) {
                    HStack(spacing: 10) {
                        ProgressView()
                        Text(status)
                            .foregroundStyle(.secondary)
                    }
                }

                Button {
                    Task {
                        await manager.connect(stats: app.replayStats)
                        if manager.needsDevice {
                            refreshOnOpen = false
                            showingDevices = true
                        }
                    }
                } label: {
                    Label("Connect Google Drive", systemImage: "icloud.and.arrow.up")
                }
                .disabled(manager.isSyncing || !DriveAuthSession.isConfigured)

            }

            if !DriveAuthSession.isConfigured {
                Text("Google Drive backup isn't available in this build.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }

            if let err = manager.lastError {
                Text(err)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
    }

    @ViewBuilder
    private var scheduleSection: some View {
        SettingsGroup(
            header: "Schedule & Device",
            footer: "iOS decides when background sync runs. BitChord also checks for overdue backups when you open the app. Choose Off to stop automatic backups, including downloads."
        ) {
            Picker("Automatic Sync", selection: Binding(
                get: { manager.frequency },
                set: { manager.setFrequency($0) }
            )) {
                ForEach(BackupFrequency.allCases) { freq in
                    Text(freq.label).tag(freq)
                }
            }
            Toggle("Sync Over Cellular", isOn: Binding(
                get: { manager.overCellular },
                set: { manager.setOverCellular($0) }
            ))
            .tint(AppTheme.switchTint)
            TextField("This Device Name", text: Binding(
                get: { manager.deviceName },
                set: { manager.setDeviceName($0) }
            ))
        }
    }

    @ViewBuilder
    private var syncedDevicesSection: some View {
        let loading = checkingDevices || manager.isSyncing
        let unknownCount = manager.devices.isEmpty && (loading || manager.deviceListError != nil)
        SettingsGroup(
            header: unknownCount ? "Synced Devices" : "Synced Devices (\(manager.devices.count))",
            footer: "Listening history from all synced Android and iOS devices is merged automatically into Replay without double-counting."
        ) {
            if manager.devices.isEmpty && loading {
                ProgressView(L10n.driveDevicesChecking)
            } else if let error = manager.deviceListError {
                SettingsRow(symbol: "arrow.clockwise", title: L10n.retry,
                            subtitle: L10n.driveDevicesFailed(error)) {
                    Task { await manager.refreshDevices(interactive: true) }
                }
                .disabled(loading || downloadsBackup.isRunning)
            } else if manager.devices.isEmpty {
                Text("No synced devices yet. Tap Back Up & Sync Now to upload this device.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                ForEach(manager.devices) { device in
                    syncedDeviceRow(device)
                }
            }
        }
    }

    private func syncedDeviceRow(_ device: RemoteDriveDevice) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(device.name)
                    .font(.headline)
                if device.deviceId == manager.deviceId {
                    Text("This Device")
                        .font(.caption2.weight(.bold))
                        .padding(.horizontal, 8)
                        .padding(.vertical, 3)
                        .background(Color.accentColor.opacity(0.18), in: Capsule())
                }
                Spacer()
                Text(ByteCountFormatter.string(fromByteCount: device.sizeBytes, countStyle: .file))
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Text("\(SettingsBackup.countOfMonths(device.monthCount)) · Updated \(device.updatedAt.formatted(date: .abbreviated, time: .shortened))")
                .font(.caption)
                .foregroundStyle(.secondary)
            if device.deviceId != manager.deviceId {
                Button("Remove", role: .destructive) {
                    deviceToDelete = device
                }
                .font(.caption)
                .buttonStyle(.borderless)
                .disabled(manager.isSyncing || downloadsBackup.isRunning)
                .padding(.top, 2)
            }
        }
        .padding(.vertical, 4)
    }

    @ViewBuilder
    private var downloadedSongsSection: some View {
        let pending = downloadsBackup.pendingSummary(library: app.downloadLibrary)
        SettingsGroup(
            header: "Downloaded Songs Backup",
            footer: "Saves BitChord downloaded audio files, covers, and release metadata in My Drive › BitChord Backups › Downloads (excludes imported Local Music). Deleting songs on this device keeps your Drive backup intact."
        ) {
            LabeledContent("Drive Folder", value: "BitChord Backups › Downloads")

            if !manager.hasDownloadsFileScope {
                Text("Grant folder access to back up and restore downloaded audio files in your Google Drive.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                Button {
                    Task {
                        if await manager.authorizeDownloadsFolderAccess() {
                            await downloadsBackup.refreshRemoteSummary()
                        }
                    }
                } label: {
                    Label("Grant Downloads Folder Access", systemImage: "folder.badge.plus")
                }
                .disabled(manager.isSyncing || downloadsBackup.isRunning)
            } else {
                if let summary = downloadsBackup.remoteSummary {
                    let sizeText = ByteCountFormatter.string(fromByteCount: summary.totalBytes, countStyle: .file)
                    LabeledContent(
                        "Backed Up in Drive",
                        value: "\(summary.trackCount) song\(summary.trackCount == 1 ? "" : "s") · \(sizeText)"
                    )
                }

                if pending.pendingTrackCount > 0 {
                    let pendingSize = ByteCountFormatter.string(fromByteCount: pending.pendingBytes, countStyle: .file)
                    LabeledContent(
                        "Ready to Back Up",
                        value: "\(pending.pendingTrackCount) song\(pending.pendingTrackCount == 1 ? "" : "s") · \(pendingSize)"
                    )
                } else if pending.totalLocalTracks > 0 {
                    LabeledContent(
                        "On Device",
                        value: "\(pending.totalLocalTracks) song\(pending.totalLocalTracks == 1 ? "" : "s") up to date"
                    )
                }

                if let lastBackup = downloadsBackup.lastBackupAt {
                    LabeledContent("Last Songs Backup", value: lastBackup.formatted(date: .abbreviated, time: .shortened))
                }

                Toggle("Auto-Back Up Downloads", isOn: Binding(
                    get: { downloadsBackup.autoBackupEnabled },
                    set: { downloadsBackup.setAutoBackup($0) }
                ))
                .tint(AppTheme.switchTint)
                .disabled(downloadsBackup.isRunning)

                if downloadsBackup.isRunning {
                    VStack(alignment: .leading, spacing: 8) {
                        if let fraction = downloadsBackup.progressFraction {
                            ProgressView(value: fraction)
                                .tint(Color.accentColor)
                        } else {
                            ProgressView()
                        }
                        HStack {
                            Text(downloadsBackup.statusText ?? "Working…")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(2)
                            Spacer()
                            Button("Cancel", role: .cancel) {
                                downloadsBackup.cancelActiveOperation()
                            }
                            .font(.caption.weight(.semibold))
                            .disabled(downloadsBackup.isCancelling)
                        }
                    }
                    .padding(.vertical, 4)
                } else if let status = downloadsBackup.statusText {
                    Text(status)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                let missingCount = downloadsBackup.missingFromDeviceCount(library: app.downloadLibrary)

                if pending.pendingTrackCount > 0 {
                    Button {
                        Task { await downloadsBackup.backUpDownloads(library: app.downloadLibrary) }
                    } label: {
                        Label("Back Up Now (\(pending.pendingTrackCount) Pending)", systemImage: "icloud.and.arrow.up")
                    }
                    .disabled(downloadsBackup.isRunning || manager.isSyncing)
                } else if pending.totalLocalTracks == 0 {
                    Text("No downloaded songs on device")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }

                if missingCount > 0 {
                    Button {
                        confirmRestoreDownloads = true
                    } label: {
                        Label(
                            "Restore Downloaded Songs (\(missingCount) Missing)",
                            systemImage: "icloud.and.arrow.down"
                        )
                    }
                    .disabled(downloadsBackup.isRunning || manager.isSyncing)
                }

                if (downloadsBackup.remoteSummary?.trackCount ?? 0) > 0 {
                    Button("Delete Downloads Backup", role: .destructive) {
                        confirmDeleteDownloads = true
                    }
                    .disabled(downloadsBackup.isRunning || manager.isSyncing)
                }
            }

            if let err = downloadsBackup.lastError {
                Text(err)
                    .font(.footnote)
                    .foregroundStyle(.red)
            }
        }
    }
}

private struct DriveDevicesSheet: View {
    @Environment(AppModel.self) private var app
    @Environment(\.dismiss) private var dismiss
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.accessibilityReduceTransparency) private var reduceTransparency
    let manager: DriveBackupManager
    let refreshOnOpen: Bool
    @State private var selected: RemoteDriveDevice?
    @State private var loading = true

    var body: some View {
        NavigationStack {
            List {
                if manager.needsDevice {
                    SettingsGroup(footer: L10n.driveNewDeviceFooter, topSpacing: 12) {
                        SettingsRow(symbol: "icloud.and.arrow.up", title: L10n.driveNewDevice,
                                    subtitle: manager.deviceName,
                                    enabled: !loading && !manager.isSyncing && manager.deviceListError == nil) {
                            Task { await manager.chooseNewDevice(stats: app.replayStats) }
                            dismiss()
                        }
                        .listRowBackground(Color.primary.opacity(0.075))
                    }
                }
                SettingsGroup(header: L10n.driveRestoreAsHeader) {
                    if loading || manager.isSyncing {
                        HStack(spacing: 12) {
                            ProgressView()
                            Text(L10n.driveDevicesChecking).foregroundStyle(.secondary)
                        }
                    } else if let error = manager.deviceListError {
                        SettingsRow(symbol: "arrow.clockwise", title: L10n.retry,
                                    subtitle: L10n.driveDevicesFailed(error)) {
                            Task { await manager.refreshDevices(interactive: true) }
                        }
                        .listRowBackground(Color.primary.opacity(0.075))
                    } else {
                        let others = manager.devices.filter { $0.id != manager.deviceId }
                        if others.isEmpty {
                            Text(L10n.driveDevicesNoneOther).foregroundStyle(.secondary)
                        }
                        ForEach(others) { device in
                            Button {
                                selected = device
                            } label: {
                                HStack(spacing: 14) {
                                    SettingsIcon(symbol: "iphone")
                                    VStack(alignment: .leading, spacing: 4) {
                                        Text(device.name).font(.headline).foregroundStyle(.primary)
                                        Text(device.updatedAt.formatted(date: .abbreviated, time: .shortened))
                                        Text("\(SettingsBackup.countOfMonths(device.monthCount)) · \(ByteCountFormatter.string(fromByteCount: device.sizeBytes, countStyle: .file))")
                                    }
                                    .font(.subheadline)
                                    .foregroundStyle(.secondary)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    Image(systemName: "icloud.and.arrow.down").accessibilityHidden(true)
                                }
                                .contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .listRowBackground(Color.primary.opacity(0.075))
                            .accessibilityHint(L10n.driveRestoreAction)
                        }
                    }
                }
            }
            .settingsGroupList()
            .scrollContentBackground(.hidden)
            .navigationTitle(L10n.driveDevicesTitle)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(L10n.close, systemImage: "xmark") { dismiss() }
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.visible)
        .presentationCornerRadius(26)
        .presentationBackground {
            if colorScheme == .dark {
                PlayerSheetGlassBackdrop()
            } else if reduceTransparency || app.settings.reduceDynamicBlur {
                Color(.systemBackground)
            } else {
                Rectangle().fill(.thinMaterial)
            }
        }
        .task {
            if refreshOnOpen { await manager.refreshDevices() }
            loading = false
        }
        .alert(L10n.driveRestoreConfirmTitle(selected?.name ?? ""), isPresented: Binding(
            get: { selected != nil },
            set: { if !$0 { selected = nil } }
        ), presenting: selected) { device in
            Button(L10n.cancel, role: .cancel) {}
            Button(L10n.driveRestoreAction, role: .destructive) {
                Task { await manager.restore(device: device, stats: app.replayStats) }
                dismiss()
            }
        } message: { device in
            Text(manager.keepsLocalListening ? L10n.driveRestoreFirst : L10n.driveRestoreConfirmBody(device.name))
        }
    }
}

private struct DriveBackupAlertsModifier: ViewModifier {
    @Environment(AppModel.self) private var app
    @Binding var deviceToDelete: RemoteDriveDevice?
    @Binding var confirmRestoreDownloads: Bool
    @Binding var confirmDeleteDownloads: Bool
    let manager: DriveBackupManager
    let downloadsBackup: DriveDownloadsBackup

    func body(content: Content) -> some View {
        content
            .alert("Remove Device Backup?", isPresented: Binding(
                get: { deviceToDelete != nil },
                set: { if !$0 { deviceToDelete = nil } }
            )) {
                Button("Cancel", role: .cancel) { deviceToDelete = nil }
                Button("Remove", role: .destructive) {
                    if let dev = deviceToDelete {
                        Task { await manager.deleteRemoteDevice(dev) }
                    }
                    deviceToDelete = nil
                }
            } message: {
                let name = deviceToDelete?.name ?? "the device"
                Text("This permanently deletes \(name)'s backup files from your Google Drive.")
            }
            .alert("Restore Downloaded Songs?", isPresented: $confirmRestoreDownloads) {
                Button("Cancel", role: .cancel) {}
                Button("Restore") {
                    Task { await downloadsBackup.restoreDownloads(library: app.downloadLibrary) }
                }
            } message: {
                Text("Downloads missing songs from My Drive › BitChord Backups › Downloads onto this device without overwriting songs you already have.")
            }
            .alert("Delete Downloads Backup?", isPresented: $confirmDeleteDownloads) {
                Button("Cancel", role: .cancel) {}
                Button("Delete", role: .destructive) {
                    Task { await downloadsBackup.deleteRemoteDownloadsBackup() }
                }
            } message: {
                Text("Permanently removes your backed-up song files from My Drive › BitChord Backups › Downloads. Songs currently saved on this device won't be deleted.")
            }
            .alert("Google Drive Error", isPresented: Binding(
                get: { manager.lastError != nil },
                set: { if !$0 { manager.lastError = nil } }
            )) {
                Button("OK", role: .cancel) { manager.lastError = nil }
            } message: {
                Text(manager.lastError ?? "")
            }
    }
}
