import SwiftUI

/// Log (Today): heart flags without a symptom tap (request #154, public.app_heart_flags): last night's HR well above
/// your usual, HR over the bar at rest for a while, Apple's irregular-rhythm / high-HR notifications, ECG findings.
/// Shows nothing when there's nothing (thresholds in analysis.setting 'heart_flags', calibrated on history by
/// analysis/heart_flags.py to about one flag day a month).
struct HeartFlagsSection: View {
    @EnvironmentObject var store: Store
    @State private var flags: [[String: Any]] = []
    @State private var rate: Double?

    var body: some View {
        Group {
            if !flags.isEmpty {
                Section {
                    ForEach(Array(flags.enumerated()), id: \.offset) { _, f in
                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: icon(f["kind"] as? String)).foregroundStyle(.red).frame(width: 20)
                            VStack(alignment: .leading, spacing: 2) {
                                Text(f["title"] as? String ?? "").font(.subheadline)
                                let sub = [day(f["day"] as? String), f["detail"] as? String].compactMap { $0 }.joined(separator: " · ")
                                if !sub.isEmpty { Text(sub).font(.caption).foregroundStyle(.secondary) }
                                if let c = f["context"] as? String, !c.isEmpty {
                                    Text(c).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                } header: {
                    Text("Heart")
                } footer: {
                    if let rate { Text("On your history these fire about \(Fmt.num(rate)) days a month.") }
                }
            }
        }
        .task { await load() }
    }

    private func icon(_ kind: String?) -> String {
        switch kind {
        case "ecg": return "waveform.path.ecg"
        case "notification": return "applewatch"
        case "night_hr": return "bed.double"
        default: return "heart.fill"
        }
    }

    private func day(_ s: String?) -> String? {
        guard let s else { return nil }
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: s) else { return s }
        if Calendar.current.isDateInToday(d) { return "Today" }
        if Calendar.current.isDateInYesterday(d) { return "Yesterday" }
        return d.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day())
    }

    private func load() async {
        guard let d = try? await API(creds: store.creds).rpc("app_heart_flags", json: ["p_days": 2]),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
        flags = j["flags"] as? [[String: Any]] ?? []
        rate = (j["rate"] as? NSNumber)?.doubleValue
    }
}
