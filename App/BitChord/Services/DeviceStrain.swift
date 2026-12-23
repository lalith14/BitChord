// The phone's own signs of strain, for the parts of the interface that move only for looks.

import BitChordCore
import Foundation
import Observation

/// Whether Low Power Mode is on, and whether the phone is hot, as views can watch them.
///
/// Reading `ProcessInfo` in a view's body answers for that moment only: the view isn't drawn again
/// when Low Power Mode is switched on or the phone heats up. Standing decoration down in heat is an
/// idea from Lxxnnc's BitChord-iOS fork (Sona), its `DeviceLoad`.
@MainActor
@Observable
final class DeviceStrain {
    static let shared = DeviceStrain()

    private(set) var lowPowerMode = ProcessInfo.processInfo.isLowPowerModeEnabled
    /// iOS calls the heat serious or critical, and is slowing apps down.
    private(set) var isHot = DeviceStrain.hot(ProcessInfo.processInfo.thermalState)

    private init() {
        let center = NotificationCenter.default
        center.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { DeviceStrain.shared.read() }
        }
        center.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated { DeviceStrain.shared.read() }
        }
    }

    private func read() {
        let low = ProcessInfo.processInfo.isLowPowerModeEnabled
        if low != lowPowerMode {
            lowPowerMode = low
            TrackLog.i("Device", "Low Power Mode is now \(low ? "on" : "off")")
        }
        let hot = Self.hot(ProcessInfo.processInfo.thermalState)
        if hot != isHot {
            isHot = hot
            TrackLog.i("Device", hot ? "the phone is hot: the player's moving colours are paused"
                : "the phone has cooled down: the player's moving colours may move again")
        }
    }

    nonisolated static func hot(_ state: ProcessInfo.ThermalState) -> Bool {
        state == .serious || state == .critical
    }
}
