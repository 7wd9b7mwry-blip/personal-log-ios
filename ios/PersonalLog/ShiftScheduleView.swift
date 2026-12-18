import SwiftUI

/// Work sessions > "Schedule" (phone request #261): the order scheduled work is taken in (your requests, the build lane,
/// the finder lanes, the issue fixer) and how often each shift role is projected to run over the next 7 days
/// (public.app_shift_schedule: scripts/autonomous_shift.py forecast(), refreshed at each scheduled-task run). On top, how
/// often each kind of worker runs (the user, 2026-12-17: "one page that shows the work frequency scheduled for each type
/// of worker"; scripts/worker_schedule.py -> the forecast's "workers").
struct ShiftScheduleView: View {
    @EnvironmentObject var store: Store
    @State private var d: [String: Any] = [:]
    @State private var error: String?

    private var roles: [[String: Any]] { d["roles"] as? [[String: Any]] ?? [] }
    private var slots: [[String: Any]] { d["slots"] as? [[String: Any]] ?? [] }
    private var resting: [String: Any] { d["resting"] as? [String: Any] ?? [:] }
    private var days: Int { num(d["days"]).map(Int.init) ?? 7 }
    private var workers: [[String: Any]] { d["workers"] as? [[String: Any]] ?? [] }
    private var workerGroups: [(String, [[String: Any]])] {
        var order: [String] = [], g: [String: [[String: Any]]] = [:]
        for w in workers {
            let k = w["group"] as? String ?? ""
            if g[k] == nil { order.append(k) }
            g[k, default: []].append(w)
        }
        return order.map { ($0, g[$0] ?? []) }
    }

    var body: some View {
        List {
            if let e = error { Text(e).font(.footnote).foregroundStyle(.red) }
            if d["enabled"] as? Bool == false {
                Label("Autonomous shifts are off", systemImage: "pause.circle").foregroundStyle(.secondary)
            }
            ForEach(workerGroups, id: \.0) { group, rows in
                Section {
                    ForEach(rows.indices, id: \.self) { i in workerRow(rows[i]) }
                } header: {
                    Text(group == workerGroups.first?.0 ? "How often · \(group)" : group)
                }
            }
            Section {
                priorityRow(1, "Your requests", "iphone", requestsText)
                priorityRow(2, "Builder", "hammer", buildText)
                priorityRow(3, "Finders", "magnifyingglass", finderText)
                priorityRow(4, "Issue fixer & reviews", "ladybug", fixerText)
            } header: { Text("Priority") } footer: {
                Text("One queue on the PC: requests first, then shifts in the order they were scheduled. Finders only read and file, so they run beside it.")
            }
            if !roles.isEmpty {
                Section {
                    ForEach(roles.indices, id: \.self) { i in roleRow(roles[i]) }
                } header: { Text("Next \(days) days · ≈\(slots.count) shifts") } footer: {
                    Text(assumptions)
                }
                Section("By day") {
                    ForEach(byDay, id: \.0) { day, rows in
                        DisclosureGroup {
                            ForEach(byTime(rows), id: \.0) { t, rs in
                                HStack(alignment: .firstTextBaseline) {
                                    Text(t.formatted(date: .omitted, time: .shortened)).font(.caption.monospacedDigit())
                                        .frame(width: 72, alignment: .leading)
                                    Text(rs.map(Self.roleName).joined(separator: ", ")).font(.caption)
                                    Spacer()
                                }
                            }
                        } label: {
                            LabeledContent(day.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()),
                                           value: dayCounts(rows))
                        }
                    }
                }
            } else if error == nil {
                Text("No projection yet: it's written at the next scheduled shift time.").foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Schedule")
        .navigationBarTitleDisplayMode(.inline)
        .trackScreen("Shift schedule")
        .refreshable { await load() }
        .task { await load() }
    }

    // MARK: rows

    private func workerRow(_ w: [String: Any]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(w["name"] as? String ?? "").font(.subheadline)
                Spacer()
                Text(w["every"] as? String ?? "").font(.subheadline.weight(.medium))
                    .foregroundStyle((w["every"] as? String) == "Off" ? .secondary : .primary)
            }
            if let detail = w["detail"] as? String, !detail.isEmpty {
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func priorityRow(_ n: Int, _ title: String, _ icon: String, _ detail: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            Text("\(n)").font(.headline.monospacedDigit()).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 3) {
                Label(title, systemImage: icon).font(.subheadline.weight(.medium))
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private func roleRow(_ r: [String: Any]) -> some View {
        let role = r["role"] as? String ?? ""
        let count = num(r["count"]).map(Int.init) ?? 0
        VStack(alignment: .leading, spacing: 2) {
            HStack(alignment: .firstTextBaseline) {
                Text(Self.roleName(role)).font(.subheadline)
                Spacer()
                Text("\(count)×").font(.subheadline.monospacedDigit().weight(.medium))
                Text(String(format: "%.1f/day", Double(count) / Double(max(days, 1))))
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 58, alignment: .trailing)
            }
            Text(roleDetail(r)).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func roleDetail(_ r: [String: Any]) -> String {
        var parts = ["\(r["lane"] as? String ?? "finder") lane",
                     (r["model"] as? String ?? "").capitalized]
        if let until = DevRequest.date(resting[r["role"] as? String ?? ""]), until > Date() {
            parts.append("resting until \(Self.when(until))")
        }
        if let next = DevRequest.date(r["next_at"]) { parts.append("next \(Self.when(next))") }
        else { parts.append("not this week") }
        return parts.filter { !$0.isEmpty }.joined(separator: " · ")
    }

    // MARK: text

    private var requestsText: String {
        let n = num(d["requests_queued"]).map(Int.init) ?? 0
        return "Go ahead of every scheduled shift (Run next and answered follow-ups jump the line); a shift already running finishes first. \(n) queued now."
    }

    /// "every hour" for a lane on all 24 hours (12-17), else the times
    private static func timesText(_ t: [String]) -> String {
        t.count == 24 ? "every hour" : t.sorted().joined(separator: ", ")
    }

    private var buildText: String {
        let times = Self.timesText(d["build_times"] as? [String] ?? [])
        let cycle = d["build_cycle"] as? [String] ?? []
        let builds = cycle.filter { $0 == "build" }.count, vsys = cycle.filter { $0 == "venture_system" }.count
        let refactors = cycle.count - builds - vsys
        let scheduled = (d["build_times"] as? [String] ?? []).count
        var s = "\(scheduled) scheduled times a day (\(times)), one at a time. Rotation: \(builds) build"
            + (vsys > 0 ? ", \(vsys) venture loop" : "") + (refactors > 0 ? " then \(refactors) refactor" : "") + " slots. Takes the top of Ideas & issues (\(num(d["backlog"]).map { Int($0) } ?? 0) open: yours and broken things first)."
        // #1384: the projection also turns finder slots into builds, so say the total the role list below adds up to.
        let lane = slots.filter { ($0["lane"] as? String) == "build" }
        if !lane.isEmpty {
            let perDay = Double(lane.count) / Double(max(days, 1)), extra = Int((perDay - Double(scheduled)).rounded())
            let counts = roles.filter { ($0["lane"] as? String) == "build" }
                .map { "\(num($0["count"]).map(Int.init) ?? 0) \(Self.roleName($0["role"] as? String ?? "").lowercased())" }
            s += String(format: " Projected ≈%.0f a day", perDay)
                + (extra > 0 ? " (\(scheduled) scheduled + \(extra) finder slots turned into builds)" : "")
                + ": \(counts.joined(separator: " + ")) in the next \(days) days."
        }
        if let rate = num(d["fix_rate"]), let lim = num(d["brake_threshold"]) {
            s += (d["brake"] as? Bool == true ? " Stability brake ON" : " Stability brake off")
                + String(format: " (fix-of-a-fix %.0f %%, brakes at %.0f %%).", rate * 100, lim * 100)
        }
        if let sun = DevRequest.date(d["sunset_next"]) { s += " Monthly sunset review takes a slot from \(sun.formatted(date: .abbreviated, time: .omitted))." }
        return s
    }

    private var finderText: String {
        let times = Self.timesText(d["finder_times"] as? [String] ?? [])
        let n = num(d["finder_count"]).map(Int.init) ?? 1
        let cycle = (d["finder_cycle"] as? [String] ?? []).map(Self.roleName).joined(separator: " → ")
        var s = "Up to \(n) side by side, \(times). Rotation: \(cycle)."
        if d["adaptive"] as? Bool == true {
            let share = (num(d["dry_share"]) ?? 0) * 100, recent = num(d["recent"]).map(Int.init) ?? 0
            s += String(format: " A role whose shifts run out of work rests (2, then 4 days); %.0f %% of the last %d finder shifts did", share, recent)
                + (share * Double(n) / 100 >= 0.5 ? ", so some finder slots become builds."
                   : String(format: " (finder slots turn into builds from %.0f %%).", 50 / Double(max(n, 1))))
        }
        let found = slots.filter { ($0["lane"] as? String ?? "").hasPrefix("finder") }.count
        if !slots.isEmpty {
            s += String(format: " Projected ≈%.0f finder shifts a day (\(found) in the next \(days) days).", Double(found) / Double(max(days, 1)))
        }
        return s
    }

    private var fixerText: String {
        let n = num(d["issues_open"]).map(Int.init) ?? 0
        return "The issue fixer runs once a day after the morning report (\(n) issues open). Every session with commits gets a code review by a second Claude model; a high finding goes to the front of the queue."
    }

    private var assumptions: String {
        let mins = num(d["minutes"]).map(Int.init) ?? 45
        var s = "About \(mins) min each (longer when the Max week has room; finders shorter when it runs hot). Assumes today's rotation, rests and dry share hold; a build still waiting when the next one is due merges with it, so builds are at most this."
        if let at = DevRequest.date(d["at"]) { s += " Projected \(Self.when(at))." }
        return s
    }

    // MARK: grouping

    private var byDay: [(Date, [[String: Any]])] {
        let cal = Calendar.current
        let g = Dictionary(grouping: slots) { cal.startOfDay(for: DevRequest.date($0["at"]) ?? .distantPast) }
        return g.keys.sorted().map { ($0, g[$0] ?? []) }
    }

    private func byTime(_ rows: [[String: Any]]) -> [(Date, [String])] {
        let g = Dictionary(grouping: rows) { DevRequest.date($0["at"]) ?? .distantPast }
        return g.keys.sorted().map { t in (t, (g[t] ?? []).compactMap { $0["role"] as? String }) }
    }

    private func dayCounts(_ rows: [[String: Any]]) -> String {
        let b = rows.filter { ($0["lane"] as? String) == "build" }.count
        let v = rows.filter { ($0["lane"] as? String) == "venture" }.count
        return "\(b) build · \(rows.count - b - v) finder" + (v > 0 ? " · \(v) venture" : "")
    }

    // MARK: helpers

    static func roleName(_ r: String) -> String {
        switch r {
        case "build": return "Builder"
        case "refactor": return "Refactor"
        case "sunset": return "Sunset review"
        case "ux": return "UX"
        case "ml": return "ML"
        case "venture_scout": return "Venture scout"
        case "venture_refine": return "Venture refine"
        case "venture_mvp": return "Venture MVP"
        case "venture_gtm": return "Venture go-to-market"
        case "venture_system": return "Venture loop builder"
        default: return r.capitalized
        }
    }

    static func when(_ t: Date) -> String {
        let cal = Calendar.current
        let time = t.formatted(date: .omitted, time: .shortened)
        return cal.isDateInToday(t) ? time : cal.isDateInTomorrow(t) ? "tomorrow \(time)" : "\(t.formatted(.dateTime.weekday(.abbreviated))) \(time)"
    }

    private func num(_ x: Any?) -> Double? { DevRequest.num(x) }

    private func load() async {
        do {
            let data = try await API(creds: store.creds).rpc("app_shift_schedule")
            d = (try JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
            error = nil
        } catch { self.error = APIError.describe(error) }
    }
}
