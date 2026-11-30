import SwiftUI

/// The wake-ups (public.app_alarms / app_alarm_set; Home Assistant keeps the schedule, the app changes it through the
/// logger): each weekday's time, whether the bed rings that morning too or only the phone / watch, and whether it's a
/// flexible morning (the time is the latest; smart wake rings at light sleep once I've slept enough); the one-off for
/// the next morning; smart wake. A change shows at once and reaches Home Assistant within ~10 s.
struct AlarmsView: View {
    @EnvironmentObject var store: Store
    @State private var data: [String: Any] = [:]
    @State private var error: String?

    private static let names = ["monday": "Monday", "tuesday": "Tuesday", "wednesday": "Wednesday", "thursday": "Thursday",
                                "friday": "Friday", "saturday": "Saturday", "sunday": "Sunday"]

    var body: some View {
        Form {
            if let error { Text(error).foregroundStyle(.red).font(.footnote) }
            if let next = data["next"] as? String, let d = ISO8601DateFormatter().date(from: next) {
                Section { LabeledContent("Next wake-up", value: d.formatted(.dateTime.weekday(.wide).hour().minute())) }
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

    private func set(_ p: [String: Any]) {
        Task {
            do {
                _ = try await API(creds: store.creds).rpc("app_alarm_set", json: ["p": p])
                await load()
            } catch {
                self.error = error.localizedDescription
            }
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
