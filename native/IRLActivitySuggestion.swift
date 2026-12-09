import Foundation
import CoreMotion

/// On-device, user-initiated suggestion only. No GPS, background monitoring,
/// network calls, raw motion uploads or automatic sharing.
/// Integrate into the native session-completion screen; the user may reject
/// or edit the suggestion before selecting an audience in the web UI.
final class IRLActivitySuggestion {
    private let manager = CMMotionActivityManager()

    func suggest(start: Date, end: Date, completion: @escaping (String?) -> Void) {
        let now = Date()
        guard CMMotionActivityManager.isActivityAvailable(),
              start < end, end <= now,
              now.timeIntervalSince(end) <= 24 * 3600,
              end.timeIntervalSince(start) <= 180 * 60,
              CMMotionActivityManager.authorizationStatus() != .denied,
              CMMotionActivityManager.authorizationStatus() != .restricted else {
            completion(nil)
            return
        }
        manager.queryActivityStarting(from: start, to: end, to: .main) { records, error in
            guard error == nil, let records = records else {
                completion(nil)
                return
            }
            let ordered = records.sorted { $0.startDate < $1.startDate }
            var totals: [String: TimeInterval] = [:]
            for (index, record) in ordered.enumerated() {
                guard record.confidence != .low else { continue }
                let next = index + 1 < ordered.count ? ordered[index + 1].startDate : end
                let duration = max(0, min(end, next).timeIntervalSince(max(start, record.startDate)))
                let label: String
                if record.automotive { label = "Traveling" }
                else if record.cycling { label = "Cycling" }
                else if record.running { label = "Running" }
                else if record.walking { label = "Walking" }
                else { continue }
                totals[label, default: 0] += duration
            }
            guard let best = totals.max(by: { $0.value < $1.value }),
                  best.value >= 30,
                  best.value >= end.timeIntervalSince(start) * 0.5 else {
                completion(nil)
                return
            }
            completion(best.key)
        }
    }
}
