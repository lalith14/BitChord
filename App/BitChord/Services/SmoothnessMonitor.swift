// Logs when the screen stutters or freezes, and when iOS warns of low memory or heat, for the diagnostic log.

import BitChordCore
import Foundation
import QuartzCore
import UIKit

/// Watches the phone's strain while the diagnostic log is on, and how smoothly the app draws when
/// "Log screen stutters" is on too.
///
/// A display link counts frames while the app is in front. A gap of more than ``freezeGap``
/// between two frames is logged as a freeze; a stretch of seconds below ``lowFPS`` is logged as
/// one line when it ends, with its average and lowest second. Each line says what was going on
/// (``context``): what playback was doing, and whether the player was open or moving. Low-memory
/// warnings and changes of the phone's heat level are logged as they come.
///
/// The display link keeps the screen drawing at 60 frames a second, which costs battery all the time
/// the app is open, so it runs only when asked for. With the log off nothing runs, no observers either.
@MainActor
final class SmoothnessMonitor {
    /// Below this many frames a second, a second counts as a stutter.
    static let lowFPS = 50
    /// A gap between frames longer than this is a freeze.
    static let freezeGap: CFTimeInterval = 0.25

    /// What was happening, for each line: playback, and the player screen.
    var context: () -> String = { "" }
    /// The track to file the lines against, so they show in that song's log too.
    var currentTrack: () -> String? = { nil }

    private var link: CADisplayLink?
    private var observers: [NSObjectProtocol] = []
    private var lastFrame: CFTimeInterval?
    private var windowStart: CFTimeInterval?
    private var windowFrames = 0
    /// A stretch of low seconds still going: when it began, its seconds' rates.
    private var lowStretch: (began: Date, rates: [Int], context: String)?

    private var countsFrames = false

    func setEnabled(_ on: Bool, frames: Bool) {
        let framesChanged = countsFrames != (on && frames)
        countsFrames = on && frames
        on ? start() : stop()
        guard on, framesChanged else { return }
        TrackLog.i("Device", frames ? "screen stutters are logged (uses more battery)" : "screen stutters are not logged")
        if !frames {
            stopLink()
        } else if UIApplication.shared.applicationState == .active {
            startLink()
        }
    }

    private func start() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers.append(center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.startLink() }
        })
        observers.append(center.addObserver(forName: UIApplication.willResignActiveNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.stopLink() }
        })
        observers.append(center.addObserver(forName: UIApplication.didReceiveMemoryWarningNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                TrackLog.w("Device", "iOS warned the app is low on memory, while \(self.context())", about: self.currentTrack())
            }
        })
        observers.append(center.addObserver(forName: ProcessInfo.thermalStateDidChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated {
                guard let self else { return }
                TrackLog.i("Device", "the phone's heat level is now \(Self.describe(ProcessInfo.processInfo.thermalState))"
                    + " (iOS slows apps down when serious or critical), while \(self.context())", about: self.currentTrack())
            }
        })
        TrackLog.i("Device", "the phone's heat level is \(Self.describe(ProcessInfo.processInfo.thermalState))")
    }

    private func stop() {
        stopLink()
        observers.forEach(NotificationCenter.default.removeObserver)
        observers.removeAll()
    }

    private func startLink() {
        guard countsFrames, link == nil else { return }
        let link = CADisplayLink(target: SmoothnessLinkTarget(self), selector: #selector(SmoothnessLinkTarget.step(_:)))
        link.add(to: .main, forMode: .common)
        self.link = link
        lastFrame = nil
        windowStart = nil
        windowFrames = 0
    }

    private func stopLink() {
        link?.invalidate()
        link = nil
        // Going to the background is not a stutter: a stretch still open is closed as it stood.
        endLowStretch()
        lastFrame = nil
        windowStart = nil
    }

    fileprivate func frame(at timestamp: CFTimeInterval) {
        if let last = lastFrame, timestamp - last > Self.freezeGap {
            TrackLog.w("Smoothness", "the screen froze for \(Int(((timestamp - last) * 1_000).rounded())) ms while \(context())",
                       about: currentTrack())
        }
        lastFrame = timestamp
        guard let start = windowStart else {
            windowStart = timestamp
            windowFrames = 0
            return
        }
        windowFrames += 1
        let elapsed = timestamp - start
        guard elapsed >= 1 else { return }
        let fps = Int((Double(windowFrames) / elapsed).rounded())
        windowStart = timestamp
        windowFrames = 0
        // Low Power Mode holds the whole phone to 30 frames a second: that is not a stutter.
        let floor = ProcessInfo.processInfo.isLowPowerModeEnabled ? 25 : Self.lowFPS
        if fps < floor {
            if lowStretch == nil { lowStretch = (began: Date(), rates: [], context: context()) }
            lowStretch?.rates.append(fps)
        } else {
            endLowStretch()
        }
    }

    private func endLowStretch() {
        guard let stretch = lowStretch, !stretch.rates.isEmpty else {
            lowStretch = nil
            return
        }
        lowStretch = nil
        let average = stretch.rates.reduce(0, +) / stretch.rates.count
        TrackLog.w("Smoothness", "the screen ran at \(average) frames a second on average (lowest \(stretch.rates.min() ?? average))"
            + " for \(stretch.rates.count) s, from when \(stretch.context)", about: currentTrack())
    }

    nonisolated static func describe(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "normal"
        case .fair: return "warm"
        case .serious: return "hot (serious)"
        case .critical: return "very hot (critical)"
        @unknown default: return "unknown"
        }
    }
}

/// Holds the monitor weakly, so the display link (which retains its target) can't keep it alive.
private final class SmoothnessLinkTarget {
    weak var monitor: SmoothnessMonitor?

    init(_ monitor: SmoothnessMonitor) { self.monitor = monitor }

    @objc func step(_ link: CADisplayLink) {
        MainActor.assumeIsolated {
            guard let monitor else { return link.invalidate() }
            monitor.frame(at: link.timestamp)
        }
    }
}
