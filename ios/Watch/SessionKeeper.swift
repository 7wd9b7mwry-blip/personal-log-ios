import Foundation
import UserNotifications
import WatchKit
import os

/// Keeps the habit watch running (2026-12-02). From 11-30 to 12-02 the session stopped by itself three times (the app
/// ended after 4.5, 4.8 and 6.8 h: no session_end, the system saved the workout) and nothing brought it back: the
/// last time it stayed off 20.6 h, about 8 of them on the wrist. watchOS gives an app no wrist-on or charger-off event
/// and only starts a workout session from the app in front (or the iPhone's startWatchApp), so:
/// - a dead man's switch: while the session runs, three local notifications ("Habit watch is off", with a Start
///   button) are pushed forward every minute to 15 min, 1 h and 3 h ahead (night hours moved to 8 AM). If the app
///   dies they go off; a stop by hand removes them.
/// - wanted: started and not stopped by hand (a stop by hand counts until 5 AM the next day). Any open of the app while
///   it's wanted and not running starts it (a notification tap, a complication, the Start control). Since 2026-12-05
///   a stop by hand is only the confirmed Stop (Monitor.stop "user"; a stray one-tap Stop kept it off the 12-04
///   evening), and since 2026-12-05 that Stop ("Stop all logging") sits at the bottom of Settings: the home screen
///   only pauses the habit buzzes (Monitor.pauseBuzzes; the session keeps running); any other end restarts a few seconds later (Monitor.restartSoon) unless another app's workout took over.
/// - why it stopped: every minute the last-alive mark (battery, charging, memory, CPU) is kept; the next start after
///   an end without a session_end records 'session_lost' with it, and an 'alive' record every 15 min carries memory
///   and CPU, to tell a memory or CPU kill from the rest.
@MainActor
final class SessionKeeper: NSObject, UNUserNotificationCenterDelegate {
    static let shared = SessionKeeper()
    static let category = "habit-off"
    private let ids = ["habit-off-1", "habit-off-2", "habit-off-3"]
    private let delays: [TimeInterval] = [15 * 60, 60 * 60, 3 * 3600]
    private let d = UserDefaults.standard
    private var lastCpu: (wall: Date, cpu: Double)?
    private var scheduledAt = Date.distantPast

    func setup() {
        let c = UNUserNotificationCenter.current()
        c.delegate = self
        let start = UNNotificationAction(identifier: "start", title: "Start habit watch", options: [.foreground])
        c.setNotificationCategories([UNNotificationCategory(identifier: Self.category, actions: [start], intentIdentifiers: [])])
        c.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    // MARK: wanted

    /// Started and not stopped by hand since (a stop by hand holds until 5 AM the next day).
    var wanted: Bool {
        guard d.bool(forKey: "keeper.everStarted") else { return false }
        guard let s = d.object(forKey: "keeper.userStop") as? Date else { return true }
        return Date() >= Self.nextMorning(after: s)
    }

    static func nextMorning(after s: Date) -> Date {
        let cal = Calendar.current
        let five = cal.date(bySettingHour: 5, minute: 0, second: 0, of: s)!
        return five > s ? five : cal.date(byAdding: .day, value: 1, to: five)!
    }

    /// The session started (by hand, from the phone, recovered or resumed).
    func started() {
        d.set(true, forKey: "keeper.everStarted")
        d.removeObject(forKey: "keeper.userStop")
        lastCpu = nil
        scheduledAt = .distantPast
    }

    /// The session ended. By hand (or a bowel-movement capture ending the session it started): no reminders. Otherwise
    /// (watchOS ended it, a workout in Apple's app took over, it failed) the reminders stay and go off.
    func stopped(byUser: Bool) {
        d.removeObject(forKey: "keeper.alive")
        if byUser {
            d.set(Date(), forKey: "keeper.userStop")
            UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: ids)
        }
    }

    // MARK: alive

    /// Every minute while running: the last-alive mark, the reminders pushed forward (at most every 50 s). Every 15th
    /// minute returns the fields of an 'alive' record (memory, CPU since the last one).
    func minute(battery: Int, charging: Bool, runningSince: Date) -> [String: Any]? {
        let now = Date()
        let mem = Self.memoryMB()
        d.set(["at": now.timeIntervalSince1970, "battery": battery, "charging": charging, "mem_mb": mem.used,
               "since": runningSince.timeIntervalSince1970], forKey: "keeper.alive")
        if now.timeIntervalSince(scheduledAt) > 50 { schedule(lastAlive: now) }
        guard Calendar.current.component(.minute, from: now) % 15 == 0 else { return nil }
        let cpu = Self.cpuSeconds()
        var f: [String: Any] = ["mem_mb": mem.used, "mem_free_mb": mem.free, "battery": battery, "charging": charging,
                                "thermal": ProcessInfo.processInfo.thermalState.rawValue,
                                "up_min": Int(now.timeIntervalSince(runningSince) / 60)]
        if let l = lastCpu, now.timeIntervalSince(l.wall) > 30 {
            f["cpu_pct"] = Int(((cpu - l.cpu) / now.timeIntervalSince(l.wall) * 100).rounded())
        }
        lastCpu = (now, cpu)
        return f
    }

    /// The previous run's last-alive mark, when it ended without a session_end (the app died): taken once.
    func takeLost() -> [String: Any]? {
        guard let a = d.dictionary(forKey: "keeper.alive"), let at = a["at"] as? Double else { return nil }
        d.removeObject(forKey: "keeper.alive")
        let last = Date(timeIntervalSince1970: at)
        guard Date().timeIntervalSince(last) > 90 else { return nil }
        var f: [String: Any] = ["last_alive": Uploader.iso(last), "off_min": Int(Date().timeIntervalSince(last) / 60)]
        if let b = a["battery"] { f["battery"] = b }
        if let c = a["charging"] { f["charging"] = c }
        if let m = a["mem_mb"] { f["mem_mb"] = m }
        if let s = a["since"] as? Double { f["ran_min"] = Int((at - s) / 60) }
        return f
    }

    private func schedule(lastAlive: Date) {
        scheduledAt = lastAlive
        let c = UNUserNotificationCenter.current()
        let t = lastAlive.formatted(date: .omitted, time: .shortened)
        for (id, delay) in zip(ids, delays) {
            let content = UNMutableNotificationContent()
            content.title = "Habit watch is off"
            content.body = "It stopped around \(t). Tap Start to watch for nail biting again."
            content.categoryIdentifier = Self.category
            content.sound = .default
            let fire = Self.outsideNight(lastAlive.addingTimeInterval(delay))
            let comps = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: fire)
            c.add(UNNotificationRequest(identifier: id, content: content,
                                        trigger: UNCalendarNotificationTrigger(dateMatching: comps, repeats: false)))
        }
    }

    /// No reminders at night: the shared budget's night (bedtime to the wake-up, from the poll) when known, moved to
    /// the wake-up; else 23:30-08:00, moved to 8 AM.
    static func outsideNight(_ t: Date) -> Date {
        if let n = Uploader.shared.budgetNight {
            return t >= n.from && t < n.to ? n.to : t
        }
        let cal = Calendar.current
        let h = cal.component(.hour, from: t), m = cal.component(.minute, from: t)
        if h >= 8 && (h < 23 || (h == 23 && m < 30)) { return t }
        let eight = cal.date(bySettingHour: 8, minute: 0, second: 0, of: t)!
        return eight > t ? eight : cal.date(byAdding: .day, value: 1, to: eight)!
    }

    // MARK: notifications

    nonisolated func userNotificationCenter(_ c: UNUserNotificationCenter, didReceive r: UNNotificationResponse,
                                            withCompletionHandler done: @escaping () -> Void) {
        let ours = r.notification.request.content.categoryIdentifier == Self.category
        Task { @MainActor in
            if ours && !Monitor.shared.running { await Monitor.shared.start(via: "reminder") }
            done()
        }
    }

    /// One of ours arriving with the app in front: shown only if the session is off (a stale one is dropped).
    nonisolated func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification,
                                            withCompletionHandler done: @escaping (UNNotificationPresentationOptions) -> Void) {
        let ours = n.request.content.categoryIdentifier == Self.category
        Task { @MainActor in done(ours && Monitor.shared.running ? [] : [.banner, .sound]) }
    }

    // MARK: process stats

    static func memoryMB() -> (used: Int, free: Int) {
        var info = task_vm_info_data_t()
        var count = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        let kr = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(count)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &count)
            }
        }
        let used = kr == KERN_SUCCESS ? Int(info.phys_footprint / 1_048_576) : -1
        return (used, Int(os_proc_available_memory() / 1_048_576))
    }

    static func cpuSeconds() -> Double {
        var u = rusage()
        getrusage(RUSAGE_SELF, &u)
        return Double(u.ru_utime.tv_sec + u.ru_stime.tv_sec) + Double(u.ru_utime.tv_usec + u.ru_stime.tv_usec) / 1e6
    }
}
