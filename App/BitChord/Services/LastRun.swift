import BitChordCore
import Foundation
import MetricKit

/// How the app ended last time, said in the log when it is opened again: closed, put away by iOS
/// while it slept, or stopped by itself in the middle of something. The log alone only showed that a
/// new run began, which made a crash and a swipe in the App Switcher look the same.
@MainActor
final class LastRun {
    static let shared = LastRun(defaults: .standard)

    struct Record: Codable, Equatable {
        var build: String
        var isOpen = false
        var isPlaying = false
        /// iOS told the app it was being closed.
        var closed = false
        var at: Date
    }

    enum Ending: Equatable {
        /// Swiped away in the App Switcher, or closed by iOS with notice.
        case closed
        /// In the background with nothing playing: iOS clears such apps out whenever it needs the room.
        case putAway
        /// In use or playing, with no notice: a crash, or iOS stopping it (out of memory, an update).
        case stoppedByItself
    }

    private let defaults: UserDefaults?
    private var record: Record?
    private static let key = "app.lastRun.v1"

    init(defaults: UserDefaults?) { self.defaults = defaults }

    nonisolated static func ending(of record: Record) -> Ending {
        if record.closed { return .closed }
        return record.isOpen || record.isPlaying ? .stoppedByItself : .putAway
    }

    /// Logs how the run before this one ended, and starts this one's record.
    func begin(build: String, now: Date = Date()) {
        if let data = defaults?.data(forKey: Self.key), let last = try? JSONDecoder().decode(Record.self, from: data) {
            let doing = (last.isPlaying ? "playing" : "not playing") + (last.isOpen ? ", on screen" : ", in the background")
            let seen = "last noted \(last.at.formatted(date: .abbreviated, time: .standard)), \(doing), build \(last.build)"
            switch Self.ending(of: last) {
            case .closed:
                TrackLog.i("App", "last time: closed normally (\(seen))", about: nil)
            case .putAway:
                TrackLog.i("App", "last time: iOS put the app away while it slept, which is normal (\(seen))", about: nil)
            case .stoppedByItself:
                TrackLog.w("App", "last time: the app stopped by itself (\(seen)): a crash, or iOS ended it"
                    + (last.build != build ? "; the new build being installed does this too" : ""), about: nil)
            }
        }
        record = Record(build: build, at: now)
        save()
        CrashReports.shared.start()
    }

    func note(isOpen: Bool? = nil, isPlaying: Bool? = nil, closed: Bool? = nil) {
        guard var next = record else { return }
        if let isOpen { next.isOpen = isOpen }
        if let isPlaying { next.isPlaying = isPlaying }
        // Opened or played again after being told it would close.
        next.closed = closed ?? (isOpen == true || isPlaying == true ? false : next.closed)
        guard next != record else { return }
        next.at = Date()
        record = next
        save()
    }

    private func save() {
        guard let record, let data = try? JSONEncoder().encode(record) else { return }
        defaults?.set(data, forKey: Self.key)
    }
}

/// iOS's own crash reports, which it hands to the app the next time it runs. One line each in the
/// log: what kind, and the last few places in the code, as offsets a developer can look up.
final class CrashReports: NSObject, MXMetricManagerSubscriber, @unchecked Sendable {
    static let shared = CrashReports()

    func start() { MXMetricManager.shared.add(self) }

    func didReceive(_ payloads: [MXMetricPayload]) {}

    func didReceive(_ payloads: [MXDiagnosticPayload]) {
        for payload in payloads {
            for crash in payload.crashDiagnostics ?? [] {
                let kind = [
                    crash.exceptionType.map { "exception \($0)" },
                    crash.signal.map { "signal \($0)" },
                    crash.terminationReason,
                ].compactMap { $0 }.joined(separator: ", ")
                TrackLog.w("App", "iOS reports a crash of build \(crash.metaData.applicationBuildVersion) before "
                    + "\(payload.timeStampEnd.formatted(date: .abbreviated, time: .shortened)): \(kind.isEmpty ? "no reason given" : kind); at "
                    + Self.places(in: crash.callStackTree.jsonRepresentation()), about: nil)
            }
        }
    }

    /// The crashed thread's innermost frames, `BitChord+123456 < UIKitCore+789`.
    static func places(in tree: Data, most: Int = 12) -> String {
        guard let root = try? JSONSerialization.jsonObject(with: tree) as? [String: Any],
              let stacks = root["callStacks"] as? [[String: Any]],
              let stack = stacks.first(where: { $0["threadAttributed"] as? Bool == true }) ?? stacks.first else { return "an unknown place" }
        var places: [String] = []
        var frame = (stack["callStackRootFrames"] as? [[String: Any]])?.first
        while let current = frame, places.count < most {
            let offset = (current["offsetIntoBinaryTextSegment"] as? NSNumber)?.int64Value ?? 0
            places.append("\(current["binaryName"] as? String ?? "?")+\(offset)")
            frame = (current["subFrames"] as? [[String: Any]])?.first
        }
        return places.isEmpty ? "an unknown place" : places.joined(separator: " < ")
    }
}
