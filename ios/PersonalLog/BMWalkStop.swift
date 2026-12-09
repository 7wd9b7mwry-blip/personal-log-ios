import CoreMotion
import Foundation

/// The phone's side of "a bowel movement ends when walking starts" (2026-12-01): when the app opens with the Bowel
/// Movement session running (started here or on the watch), the phone's motion history (CMMotionActivity: walking or
/// running, not low confidence, starting at least a minute after the start, confirmed by 15+ steps in its first 30 s)
/// gives the walking onset, sent as the session's end (public.app_bm_session, source manual_walk_stop; the first end
/// wins, so the watch's and this one never both land). None after 45 min: it ends at the cap. The fallback for when the
/// watch isn't worn: the watch ends it live (ios/Watch/BMCapture.swift).
@MainActor
final class BMWalkStop {
    static let shared = BMWalkStop()
    let name = "Bowel Movement"
    private let activity = CMMotionActivityManager()
    private let pedometer = CMPedometer()
    private var checking = false

    func check(_ store: Store) async {
        guard !checking, store.creds.isComplete, let start = store.running[name] else { return }
        let now = Date()
        // an old forgotten one is left alone (the cap would put an end hours back)
        guard now.timeIntervalSince(start) < 6 * 3600 else { return }
        checking = true
        defer { checking = false }
        let arm: TimeInterval = 60, cap: TimeInterval = 45 * 60, window: TimeInterval = 30, need = 15
        var end: Date?, by = "walking", steps: Int?
        let from = start.addingTimeInterval(arm)
        if CMMotionActivityManager.isActivityAvailable(), now > from {
            let acts = await activities(from: from, to: now)
            for a in acts where (a.walking || a.running) && a.confidence != .low && a.startDate >= from && a.startDate < now {
                let s = await stepCount(from: a.startDate, to: min(now, a.startDate.addingTimeInterval(window)))
                if (s ?? need) >= need {   // no pedometer: the activity alone
                    end = a.startDate
                    steps = s
                    break
                }
            }
        }
        if end == nil, now.timeIntervalSince(start) >= cap {
            end = start.addingTimeInterval(cap)
            by = "cap"
        }
        guard let end else { return }
        var p: [String: Any] = ["action": "end", "start_at": Fmt.iso(start), "at": Fmt.iso(end), "by": by,
                                "device": "phone", "detected_at": Fmt.iso(now)]
        if let steps { p["steps"] = steps }
        do {
            let d = try await API(creds: store.creds).rpc("app_bm_session", json: ["p": p])
            let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] ?? [:]
            if j["ended"] as? Bool == true {
                store.message = "\(name) ended at \(end.formatted(date: .omitted, time: .shortened))"
                    + (by == "walking" ? " (you started walking)" : " (45-min cap)")
            }
            await store.refresh()
        } catch {
            // left running; tried again on the next open
        }
    }

    private func activities(from a: Date, to b: Date) async -> [CMMotionActivity] {
        await withCheckedContinuation { cont in
            activity.queryActivityStarting(from: a, to: b, to: .main) { acts, _ in cont.resume(returning: acts ?? []) }
        }
    }

    private func stepCount(from a: Date, to b: Date) async -> Int? {
        guard CMPedometer.isStepCountingAvailable(), b > a else { return nil }
        return await withCheckedContinuation { cont in
            pedometer.queryPedometerData(from: a, to: b) { d, _ in cont.resume(returning: d?.numberOfSteps.intValue) }
        }
    }
}
