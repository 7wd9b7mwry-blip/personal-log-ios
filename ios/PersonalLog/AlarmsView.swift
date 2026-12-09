import SwiftUI

/// The wake-ups (public.app_alarms / app_alarm_set; Home Assistant keeps the schedule, the app changes it through the
/// logger): each weekday's time, whether the bed rings that morning too or only the phone / watch, and whether it's a
/// flexible morning (the time is the latest; smart wake rings at light sleep once I've slept enough); the one-off for
/// the next morning; smart wake; snooze / push back. A change shows at once and reaches Home Assistant within ~10 s.
struct AlarmsView: View {
    @EnvironmentObject var store: Store
    @State private var data: [String: Any] = [:]
    @State private var error: String?
    @State private var pending: [String: Task<Void, Never>] = [:]
    @State private var pushed: Date?
    @State private var snoozed = false

    private static let names = ["monday": "Monday", "tuesday": "Tuesday", "wednesday": "Wednesday", "thursday": "Thursday",
                                "friday": "Friday", "saturday": "Saturday", "sunday": "Sunday"]

    var body: some View {
        Form {
            if let error { Text(error).foregroundStyle(.red).font(.footnote) }
            if let next = data["next"] as? String, let d = ISO8601DateFormatter().date(from: next) {
                Section {
                    LabeledContent("Next wake-up", value: d.formatted(.dateTime.weekday(.wide).hour().minute()))
                } footer: {
                    if let e = data["wake_error"] as? [String: Any], let typ = (e["typical"] as? NSNumber)?.doubleValue,
                       let n = (e["n"] as? NSNumber)?.intValue, n > 0 {
                        Text("Typically off by \(Int(typ.rounded())) min: when the ring says you woke vs what this said at 3 AM, last \(n) mornings.")
                    }
                }
            }
            Section {
                if bedRinging {
                    Button {
                        Task { await snoozeBed() }
                    } label: {
                        Label(snoozed ? "Bed snoozed" : "Snooze the bed\(bedSnoozeText)", systemImage: "zzz")
                    }
                    .disabled(snoozed)
                }
                Menu {
                    ForEach([15, 30, 45, 60, 90, 120], id: \.self) { m in
                        Button(m < 60 ? "\(m) min" : m % 60 == 0 ? "\(m / 60) h" : "\(m / 60) h \(m % 60) min") {
                            Task { await pushBack(m) }
                        }
                    }
                } label: {
                    Label("Push back", systemImage: "clock.arrow.circlepath")
                }
                if let pushed {
                    LabeledContent("Wake-up now", value: pushed.formatted(date: .omitted, time: .shortened))
                }
            } header: {
                Text("Snooze")
            } footer: {
                Text("Push back moves this morning's wake-up later (from the planned time, or from now once it has rung) without ending it: the bed, light and phone follow the new time, and the phone rings then for sure. Snooze: the bed rings again after its own snooze minutes.")
            }
            Section {
                ForEach(Array(days.enumerated()), id: \.offset) { _, d in dayRow(d) }
            } header: {
                Text("Every week")
            } footer: {
                Text("Bed: the Eight Sleep rings that morning too; off, only the phone and watch. Flexible: the time is the latest; smart wake rings at light sleep once you've slept enough.")
            }
            Section {
                let o = data["one_off"] as? [String: Any] ?? [:]
                Toggle("Use for the next morning", isOn: binding(o["on"] as? Bool ?? false) { set(["one_off": true, "on": $0]) })
                DatePicker("Time", selection: timeBinding(o["time"] as? String) { set(["one_off": true, "time": $0]) },
                           displayedComponents: .hourAndMinute)
                Toggle("Bed rings too", isOn: binding(o["bed"] as? Bool ?? true) { set(["one_off": true, "bed": $0]) })
            } header: {
                Text("One-off")
            } footer: {
                Text("Replaces the next morning's time once, then turns itself off.")
            }
            Section {
                let o = data["one_off_wind_down"] as? [String: Any] ?? [:]
                Toggle("Use for the next evening", isOn: binding(o["on"] as? Bool ?? false) { set(["one_off_wind_down": true, "on": $0]) })
                DatePicker("Time", selection: timeBinding(o["time"] as? String) { set(["one_off_wind_down": true, "time": $0]) },
                           displayedComponents: .hourAndMinute)
            } header: {
                Text("One-off wind-down")
            } footer: {
                Text("Wind-down: the lights start dimming and the blinds close; a time after midnight counts for the evening before.")
            }
            Section("Ramps") {
                let m = data["minutes"] as? [String: Any] ?? [:]
                minutes("Wind-down dimming", m["wind_down"], "wind_down", 5...180)
                minutes("Wake light", m["wake_light"], "wake_light", 0...120)
                minutes("Blinds open before", m["blinds"], "blinds", 0...120)
            }
            Section {
                Toggle("Smart wake", isOn: binding(data["smart_wake"] as? Bool ?? true) { set(["smart_wake": $0]) })
            } footer: {
                Text("Rings a little early in light sleep, or waits out deep / REM sleep (bed mornings).")
            }
        }
        .navigationTitle("Alarms")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
    }

    private var days: [[String: Any]] { data["days"] as? [[String: Any]] ?? [] }

    private func date(_ key: String) -> Date? { (data[key] as? String).flatMap { ISO8601DateFormatter().date(from: $0) } }

    /// the Eight Sleep rang in the last 30 min (Home Assistant counts it ringing that long)
    private var bedRinging: Bool {
        guard let at = date("bed_next_alarm") else { return false }
        return at <= Date() && Date().timeIntervalSince(at) < 1800
    }

    private var bedSnoozeText: String {
        (data["bed_snooze_minutes"] as? NSNumber).map { " \($0.intValue) min" } ?? ""
    }

    private func snoozeBed() async {
        do {
            _ = try await API(creds: store.creds).rpc("app_home_action", json: ["p_action": "bed_alarm_snooze"])
            snoozed = true
        } catch {
            self.error = error.localizedDescription
        }
    }

    /// The wake-up `minutes` later without ending it: from the next wake-up when it is still ahead tonight / this
    /// morning, else (it has rung) from now. It becomes the one-off wake-up (Home Assistant moves the bed, the light
    /// ramp and the phone chain to it), the ringing bed stops, and one phone alarm is set at the new time: Home
    /// Assistant doesn't move the bed's alarm in the 30 min after it rang, so the phone is the one that surely rings.
    private func pushBack(_ minutes: Int) async {
        let now = Date()
        let base = date("next").flatMap { $0 > now && $0 < now.addingTimeInterval(16 * 3600) ? $0 : nil } ?? now
        let to = base.addingTimeInterval(Double(minutes * 60))
        let c = Calendar.current.dateComponents([.hour, .minute], from: to)
        let p: [String: Any] = ["one_off": true, "time": String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0),
                                "bed": true, "on": true]
        applyLocally(p)
        do {
            let api = API(creds: store.creds)
            _ = try await api.rpc("app_alarm_set", json: ["p": p])
            if bedRinging { _ = try await api.rpc("app_home_action", json: ["p_action": "bed_alarm_stop"]) }
            pushed = to
            if !(await MorningAlarms.pushBack(to: to)) {
                error = "Moved, but the phone alarm couldn't be set (allow Alarms for the app in Settings)."
            }
            try? await Task.sleep(for: .seconds(3))
            await load()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func dayRow(_ d: [String: Any]) -> some View {
        let day = d["day"] as? String ?? ""
        return VStack(alignment: .leading, spacing: 6) {
            DatePicker(Self.names[day] ?? day, selection: timeBinding(d["time"] as? String) { set(["day": day, "time": $0]) },
                       displayedComponents: .hourAndMinute)
            DatePicker("Wind-down", selection: timeBinding(d["wind_down"] as? String) { set(["day": day, "wind_down": $0]) },
                       displayedComponents: .hourAndMinute)
                .font(.footnote).foregroundStyle(.secondary)
            HStack(spacing: 18) {
                Toggle("Bed", isOn: binding(d["bed"] as? Bool ?? true) { set(["day": day, "bed": $0]) }).fixedSize()
                Toggle("Flexible", isOn: binding(d["flexible"] as? Bool ?? false) { set(["day": day, "flexible": $0]) }).fixedSize()
            }
            .font(.footnote)
            .toggleStyle(.button)
        }
    }

    private func minutes(_ label: String, _ v: Any?, _ key: String, _ range: ClosedRange<Int>) -> some View {
        let n = (v as? NSNumber)?.intValue ?? 15
        return Stepper(value: Binding(get: { n }, set: { set(["minutes": [key: $0]]) }), in: range, step: 5) {
            LabeledContent(label, value: "\(n) min")
        }
    }

    private func binding(_ v: Bool, _ onSet: @escaping (Bool) -> Void) -> Binding<Bool> {
        Binding(get: { v }, set: { onSet($0) })
    }

    /// "HH:mm" <-> a Date today
    private func timeBinding(_ hhmm: String?, _ onSet: @escaping (String) -> Void) -> Binding<Date> {
        let parts = (hhmm ?? "08:00").split(separator: ":").compactMap { Int($0) }
        let date = Calendar.current.date(bySettingHour: parts.first ?? 8, minute: parts.count > 1 ? parts[1] : 0, second: 0, of: Date()) ?? Date()
        return Binding(get: { date }, set: { d in
            let c = Calendar.current.dateComponents([.hour, .minute], from: d)
            onSet(String(format: "%02d:%02d", c.hour ?? 0, c.minute ?? 0))
        })
    }

    /// A change is shown at once and sent after 1.2 s without another to the same field (a time wheel reports every
    /// step it scrolls through; only where it stops goes to Home Assistant).
    private func set(_ p: [String: Any]) {
        applyLocally(p)
        let field = p.keys.sorted().joined(separator: ",") + "|" + (p["day"] as? String ?? "")
            + ((p["minutes"] as? [String: Any])?.keys.sorted().joined(separator: ",") ?? "")
        pending[field]?.cancel()
        pending[field] = Task {
            try? await Task.sleep(for: .seconds(1.2))
            if Task.isCancelled { return }
            do {
                _ = try await API(creds: store.creds).rpc("app_alarm_set", json: ["p": p])
                pending[field] = nil
                if pending.isEmpty { await load() }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    /// the screen's own copy, so a picker doesn't jump back while its change waits to be sent
    private func applyLocally(_ p: [String: Any]) {
        if let day = p["day"] as? String, var days = data["days"] as? [[String: Any]], let i = days.firstIndex(where: { $0["day"] as? String == day }) {
            for (k, v) in p where k != "day" { days[i][k] = v }
            data["days"] = days
        } else if p["one_off"] != nil, var o = data["one_off"] as? [String: Any] {
            for (k, v) in p where k != "one_off" { o[k] = v }
            data["one_off"] = o
        } else if p["one_off_wind_down"] != nil, var o = data["one_off_wind_down"] as? [String: Any] {
            for (k, v) in p where k != "one_off_wind_down" { o[k] = v }
            data["one_off_wind_down"] = o
        } else if let m = p["minutes"] as? [String: Any], var cur = data["minutes"] as? [String: Any] {
            for (k, v) in m { cur[k] = v }
            data["minutes"] = cur
        } else if let v = p["smart_wake"] {
            data["smart_wake"] = v
        }
    }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_alarms")
            data = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}
