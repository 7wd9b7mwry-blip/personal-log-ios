import SwiftUI

/// Games > Who played: one card per co-op game session (two controllers in use at once; public.app_coop_nights):
/// the title, who held which controller in each stretch (wrist, headband or a best guess), my EEG focus / relax /
/// workload (percentiles, clean epochs only) and heart rate per stretch, the session vs the rest of the day, scare
/// meter events and up to 3 intense moments. No co-op session in 30 days: no card. Each stretch has a menu to say
/// whose controller was whose (public.app_device_label -> home.device_label; devices.py treats it as ground truth).
enum CoopNights {
    static func fetch(_ creds: Credentials) async -> [[String: Any]] {
        guard let d = try? await API(creds: creds).rpc("app_coop_nights", json: ["p_days": 30]) else { return [] }
        return (try? JSONSerialization.jsonObject(with: d) as? [[String: Any]]) ?? []
    }

    /// Say who held which controller in a stretch: `mine` my controller's device (nil: none was mine), or clear the
    /// label (back to the model's guess). True when saved.
    static func label(_ creds: Credentials, stretch: [String: Any], mine: String?, clear: Bool = false) async -> Bool {
        let devs = (stretch["controllers"] as? [[String: Any]] ?? []).compactMap { $0["device"] as? String }
        guard let s = stretch["start_at"] as? String, let e = stretch["end_at"] as? String, !devs.isEmpty else { return false }
        var body: [String: Any] = ["p_start": s, "p_end": e, "p_devices": devs, "p_clear": clear]
        if let mine { body["p_mine"] = mine }
        return (try? await API(creds: creds).rpc("app_device_label", json: body)) != nil
    }

    static func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }

    static func date(_ s: Any?) -> Date? {
        guard let s = s as? String else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s) ?? ISO8601DateFormatter().date(from: s)
    }

    static func clock(_ s: Any?) -> String {
        guard let d = date(s) else { return "?" }
        return d.formatted(date: .omitted, time: .shortened)
    }

    /// "PS5 controller white" -> "white"
    static func short(_ label: String) -> String {
        if let r = label.range(of: "controller ", options: .caseInsensitive) { return String(label[r.upperBound...]) }
        return label
    }
}

struct CoopNightCard: View {
    let night: [String: Any]
    var onLabel: () async -> Void = {}

    private var stretches: [[String: Any]] { night["stretches"] as? [[String: Any]] ?? [] }
    private var moments: [[String: Any]] { night["moments"] as? [[String: Any]] ?? [] }

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Co-op · " + title).font(.headline)
            Text(when).font(.caption).foregroundStyle(.secondary)
            if let line = brainLine { Text(line).font(.caption) }
            ForEach(Array(stretches.enumerated()), id: \.offset) { _, s in CoopStretchRow(stretch: s, onLabel: onLabel) }
            if !moments.isEmpty {
                Text("Intense: " + moments.map { CoopNights.clock($0["at"]) + " " + ($0["what"] as? String ?? "") }
                    .joined(separator: " · "))
                    .font(.caption).foregroundStyle(Theme.warn)
            }
            if let sc = night["scares"] as? [String: Any], let n = CoopNights.num(sc["events"]) {
                Text("Scare meter: \(Int(n)) startles" + (CoopNights.num(sc["top"]).map { String(format: ", top %.2f", $0) } ?? ""))
                    .font(.caption)
            }
        }
        .padding(.vertical, 2)
    }

    private var title: String {
        let t = (night["titles"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
        return t.isEmpty ? (night["device"] as? String ?? "game") : t.joined(separator: " + ")
    }

    private var when: String {
        var p = [CoopNights.clock(night["start_at"]) + "–" + CoopNights.clock(night["end_at"])]
        if let d = CoopNights.date(night["start_at"]) { p.insert(d.formatted(.dateTime.weekday().month().day()), at: 0) }
        if let m = CoopNights.num(night["minutes"]) { p.append("\(Int(m)) min") }
        return p.joined(separator: " · ")
    }

    /// the session vs the rest of the day (SD; HR in bpm), or why there's none
    private var brainLine: String? {
        if let r = night["reason"] as? String { return r }
        guard let b = night["brain"] as? [String: Any], b["enough"] as? Bool == true else {
            return "EEG: too few clean minutes for the session as a whole"
        }
        var p: [String] = []
        for (k, n) in [("focus_vs_rest", "focus"), ("relax_vs_rest", "relax"), ("workload_vs_rest", "workload")] {
            if let v = CoopNights.num(b[k]) { p.append(n + String(format: " %+.1f SD", v)) }
        }
        if let h = CoopNights.num(b["hr_vs_rest"]) { p.append(String(format: "HR %+.0f bpm", h)) }
        guard !p.isEmpty else { return nil }
        return "vs the rest of the day: " + p.joined(separator: ", ")
    }
}

struct CoopStretchRow: View {
    @EnvironmentObject var store: Store
    let stretch: [String: Any]
    var onLabel: () async -> Void = {}
    @State private var saving = false

    private var controllers: [[String: Any]] { stretch["controllers"] as? [[String: Any]] ?? [] }
    private var said: Bool { stretch["by"] as? String == "you said" }

    var body: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 1) {
                Text(head).font(.subheadline)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer(minLength: 4)
            Menu {
                ForEach(Array(controllers.enumerated()), id: \.offset) { _, c in
                    if let d = c["device"] as? String {
                        Button("Mine: " + name(c)) { save(mine: d) }
                    }
                }
                Button(controllers.count > 1 ? "Neither was mine" : "Not mine") { save(mine: nil) }
                if said { Button("Clear (back to the guess)", role: .destructive) { save(mine: nil, clear: true) } }
            } label: {
                if saving { ProgressView() } else {
                    Image(systemName: said ? "person.fill.checkmark" : "person.fill.questionmark")
                }
            }
            .accessibilityLabel("Whose controller")
        }
    }

    private func name(_ c: [String: Any]) -> String {
        CoopNights.short(c["label"] as? String ?? c["device"] as? String ?? "?")
    }

    private func save(mine: String?, clear: Bool = false) {
        saving = true
        Task {
            _ = await CoopNights.label(store.creds, stretch: stretch, mine: mine, clear: clear)
            await onLabel()
            saving = false
        }
    }

    private var head: String {
        let span = CoopNights.clock(stretch["start_at"]) + "–" + CoopNights.clock(stretch["end_at"])
        let n = (CoopNights.num(stretch["players"]) ?? 1) > 1 ? "2 players" : "solo"
        return [span, n, whoText].joined(separator: " · ")
    }

    private var whoText: String {
        let name = { (c: [String: Any]) in CoopNights.short(c["label"] as? String ?? c["device"] as? String ?? "?") }
        if let me = controllers.first(where: { $0["who"] as? String == "me" }) {
            let b = stretch["by"] as? String ?? ""
            let by = b == "you said" ? " (you said)" : b.contains("head") ? " (headband)" : ""
            return "you: " + name(me) + by
        }
        if controllers.contains(where: { $0["who"] as? String == "unclear" }), let top = controllers.first {
            return "you: unclear, best guess " + name(top)
        }
        let tail = said ? " (you said)" : ""
        return (controllers.count > 1 ? "neither was you" : "someone else") + tail
    }

    private var detail: String {
        var p: [String] = []
        let e = stretch["eeg"] as? [String: Any] ?? [:]
        if let f = CoopNights.num(e["focus"]) {
            p.append("focus \(Int(f)) · relax \(Int(CoopNights.num(e["relax"]) ?? 0)) · workload \(Int(CoopNights.num(e["workload"]) ?? 0)) pct")
        } else if let n = CoopNights.num(e["epochs"]), let m = CoopNights.num(stretch["minutes"]), n / 2 < m / 2 {
            // 30-s epochs for under half the stretch: the band was mostly off, not noisy (4 min stretch, 2 epochs)
            p.append("EEG on only \(Int((n / 2).rounded())) of \(Int(m)) min")
        } else if let n = CoopNights.num(e["epochs"]) {
            p.append("EEG too noisy (\(Int(CoopNights.num(e["clean"]) ?? 0)) clean of \(Int(n)) epochs)")
        } else {
            p.append("no headband")
        }
        if let h = CoopNights.num(stretch["watch_hr"]) { p.append("HR \(Int(h)) (watch)") }
        else if let h = CoopNights.num(e["hr"]) { p.append("HR \(Int(h))") }
        return p.joined(separator: " · ")
    }
}
