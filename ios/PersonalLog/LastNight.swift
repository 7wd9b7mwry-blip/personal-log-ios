import SwiftUI

/// Last night at a glance (2026-12-05, the user: "somewhere I could quickly see how much sleep I got in the morning ...
/// if I got a full 8 hours or if it woke me earlier than it should have"). public.app_last_night in one call:
///   morning   time asleep vs the target (input_number.flexible_sleep_hours, 8 h): Oura once synced, else the bed's live
///             count, else the Muse EEG night; in bed / fell asleep / up; the planned wake-up T, the hard limit
///             (T + late minutes; T on a flexible morning), when the smart wake rang, which rule and the stage, and the
///             cost in plain words ("Rang 7:58 at light sleep, 2 min before 8:00. You had 6 h 27 m; staying until 8:00
///             would have given ~6 h 29 m.") (analysis.smart_wake_morning)
///   tally     the last 14 mornings: rung early, minutes cut before T on short nights, waited past T, average vs target
/// Shown as the Log tab's top section in the morning (from the wake-up until noon, until opened) and on the Sleep
/// screen (LastNightLinkCard); both open LastNightView. Home Assistant's Home dashboard has the same (Now > Last night).
struct LastNightData {
    var day = ""
    var fresh = false
    var morning: [String: Any] = [:]
    var tally: [String: Any] = [:]
    var tallyText: String?
    var rows: [[String: Any]] = []
    var lab: String?
    var mask: [String: Any]?   // the sleep mask worn that night {on, off, minutes} (home.device_use 'Sleep Mask Worn')

    init() {}

    init(_ j: [String: Any]) {
        day = j["day"] as? String ?? ""
        fresh = j["fresh"] as? Bool ?? false
        morning = j["morning"] as? [String: Any] ?? [:]
        tally = j["tally"] as? [String: Any] ?? [:]
        tallyText = j["tally_text"] as? String
        rows = j["rows"] as? [[String: Any]] ?? []
        lab = j["lab"] as? String
        mask = j["mask"] as? [String: Any]
    }

    static func load(_ store: Store, day: String? = nil) async throws -> LastNightData {
        var body: [String: Any] = [:]
        if let day { body["p_day"] = day }
        let d = try await API(creds: store.creds).rpc("app_last_night", json: body)
        return LastNightData((try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:])
    }

    static func number(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }

    /// "7 h 31 m"
    static func hm(_ minutes: Double?) -> String? {
        guard let m = minutes else { return nil }
        let r = Int(m.rounded())
        return "\(r / 60) h " + String(format: "%02d", r % 60) + " m"
    }

    /// "7:38 AM"
    static func clock(_ v: Any?) -> String? {
        guard let d = ModelChart.instant(v) else { return nil }
        return d.formatted(.dateTime.hour().minute())
    }

    static func source(_ s: String?) -> String {
        switch s {
        case "oura": return "Oura"
        case "bed_live", "bed_day": return "bed"
        case "eeg": return "EEG"
        default: return s ?? "–"
        }
    }

    var asleep: Double? { Self.number(morning["asleep_min"]) }
    var targetH: Double { Self.number(morning["target_h"]) ?? 8 }
    var under: Bool { morning["under"] as? Bool ?? false }
    var verdict: String? { morning["verdict"] as? String }
    var hasMorning: Bool { morning["rang"] != nil || asleep != nil }

    /// "7 h 47 m asleep · target 8 h"
    var headline: String {
        guard let a = Self.hm(asleep) else { return "No sleep on record yet" }
        return a + " asleep · target " + Fmt.num(targetH) + " h"
    }

    /// "In bed 2:09 AM · asleep 2:22 AM · up 10:34 AM"
    /// "1:06 AM – 5:46 AM (4 h 40 m)"
    var maskText: String? {
        guard let m = mask, let on = Self.clock(m["on"]), let off = Self.clock(m["off"]) else { return nil }
        return on + " – " + off + (Self.hm(Self.number(m["minutes"])).map { " (" + $0 + ")" } ?? "")
    }

    var times: String? {
        let parts = [("In bed", morning["in_bed"]), ("asleep", morning["fell_asleep"]), ("up", morning["up"])]
            .compactMap { label, v in Self.clock(v).map { label + " " + $0 } }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }
}

/// The Log tab's top section in the morning: this morning's sleep and the smart wake's verdict, from the wake-up
/// until noon or until opened (then it's on the Sleep screen).
struct LastNightSection: View {
    @EnvironmentObject var store: Store
    @State private var data: LastNightData?
    @AppStorage("lastNightOpenedDay") private var openedDay = ""

    var body: some View {
        Group {
            if let d = data, d.fresh, d.hasMorning, openedDay != d.day {
                Section {
                    // by value (EntityRoute.night): a view push under the Log tab's path stack misroutes later value links
                    NavigationLink(value: EntityRoute.night(day: d.day.isEmpty ? nil : d.day)) {
                        VStack(alignment: .leading, spacing: 4) {
                            Label(d.headline, systemImage: "bed.double")
                                .font(.subheadline.weight(.semibold))
                                .foregroundStyle(d.under ? Color.orange : Color.primary)
                            if let v = d.verdict {
                                Text(v).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                    .simultaneousGesture(TapGesture().onEnded { openedDay = d.day })
                } header: {
                    Text("Last night")
                }
            }
        }
        .task { await load() }
        .onChange(of: store.refreshedAt) { _, _ in Task { await load() } }
    }

    private func load() async {
        if let d = try? await LastNightData.load(store) { data = d }
    }
}

/// The Sleep screen's link to it (always there, unlike the Log tab's morning section).
struct LastNightLinkCard: View {
    @EnvironmentObject var store: Store
    @State private var data: LastNightData?

    var body: some View {
        Card(title: "Last night") {
            NavigationLink(value: EntityRoute.night(day: data.flatMap { $0.day.isEmpty ? nil : $0.day })) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(data?.headline ?? "Loading…")
                            .font(.system(size: 14, weight: .semibold))
                            .foregroundStyle(data?.under == true ? Theme.warn : Theme.accent)
                        if let v = data?.verdict {
                            Text(v).font(.system(size: 13)).foregroundStyle(Theme.muted).lineLimit(2)
                        }
                    }
                    Spacer()
                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.muted.opacity(0.6))
                }
                .padding(.vertical, 8)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .task { data = try? await LastNightData.load(store) }
    }
}

/// The whole morning: hours vs the target per source, the times, what the smart wake did and why, and the last
/// 14 mornings (each opens its own morning).
struct LastNightView: View {
    @EnvironmentObject var store: Store
    var initial: LastNightData?
    var day: String?
    @State private var data: LastNightData?
    @State private var error: String?
    @State private var sleepMetrics: [AnalysisLinksSection.Item]?
    @State private var scoreId: Int?

    var body: some View {
        let d = data ?? initial ?? LastNightData()
        List {
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            Section {
                // the entity header every entity page uses (EntityPage.swift)
                EntityHeader(value: d.headline, status: d.asleep.map { a in d.targetH * 60 - a > 0.5 ? "short" : "on target" },
                             statusKind: d.under ? .warn : .good, off: d.under,
                             sentence: [d.asleep.map { (a: Double) -> String in
                                 let short = d.targetH * 60 - a
                                 return short > 0.5 ? (LastNightData.hm(short) ?? "") + " short of \(Fmt.num(d.targetH)) h" : "At least the \(Fmt.num(d.targetH)) h target"
                             }, d.times].compactMap { $0 }.joined(separator: ". "))
                .padding(.vertical, 4)
                ForEach(sources(d), id: \.0) { name, value in
                    LabeledContent(name, value: value)
                }
                if let m = d.maskText { LabeledContent("Sleep mask", value: m) }
            } header: {
                Text(dayTitle(d.day))
            } footer: {
                Text("Headline: Oura once it syncs, else the bed's live count, else the EEG night.")
            }

            // AI first, right under the header (the user: "Let's start with AI summaries at top")
            if let s = scoreId { EntityAskSection(id: s) }

            // the verdict sentence says it all; the facts behind it fold away (the user, 2026-12-06: "more complex than
            // it needs to be")
            Section("Wake-up") {
                if let v = d.verdict { Text(v).font(.subheadline) }
                DisclosureGroup("Details") { wakeDetails(d) }.font(.subheadline)
            }

            // the night as an entity page (analysis/out/app_cohesion_2026-12-06.md): what moves the sleep score, every
            // sleep metric's report view, the AI's look, the headband's night
            if let s = scoreId { EntityDriversSection(id: s, title: "What moves your sleep score", name: "the sleep score") }
            AnalysisLinksSection(items: sleepMetrics, none: "No sleep metric has days in the analysis yet.", title: "Sleep in the analysis")

            Section("Related") {
                NavigationLink(value: EntityRoute.eegNights) { Label("Headband nights: stages, brain age, markers", systemImage: "brain.head.profile") }
                NavigationLink(value: Route.sleep) { Label("Sleep: tonight, predictions, timing before bed", systemImage: "bed.double") }
            }

            if !d.rows.isEmpty {
                Section {
                    ForEach(Array(d.rows.enumerated()), id: \.offset) { _, r in
                        NavigationLink(value: EntityRoute.night(day: r["day"] as? String)) { row(r) }
                    }
                } header: {
                    // "days", not "mornings": a day with no wake-up on record has no row (11 rows in 14 days)
                    Text("Last \(LastNightData.number(d.tally["days"]).map { Int($0) } ?? 14) days")
                } footer: {
                    VStack(alignment: .leading, spacing: 4) {
                        if let t = d.tallyText { Text(t) }
                        if d.lab != "on" {
                            Text("Labs > Sleep > Wake-up > \"Smart wake: early only after 8 h\" makes early rings on regular mornings wait for the target too.")
                        }
                    }
                }
            }
        }
        .navigationTitle("Last night")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { if data == nil { await load() } }
        .task { await loadAnalysis() }   // with the page: it decides the AI card at the top
    }

    /// sleep metrics with days, key metrics first; the score drives "What moves it" and the AI's look
    private func loadAnalysis() async {
        let ms = await store.catalogMetrics(prefixes: ["sleep_"])
        let keyIds = Set(store.report?.keyMetrics.map(\.id) ?? [])
        let sorted = ms.filter { keyIds.contains($0.id) } + ms.filter { !keyIds.contains($0.id) }
        sleepMetrics = sorted.map { .init(id: $0.id, title: $0.name, sub: "\($0.n) nights in the analysis") }
        scoreId = ms.first { $0.key == "sleep_score" }?.id ?? sorted.first?.id
    }

    private func load() async {
        do {
            data = try await LastNightData.load(store, day: day ?? initial.map(\.day).flatMap { $0.isEmpty ? nil : $0 })
            error = nil
        } catch {
            self.error = APIError.describe(error)
        }
    }

    private func sources(_ d: LastNightData) -> [(String, String)] {
        let s = d.morning["sources"] as? [String: Any] ?? [:]
        return [("Oura", "oura"), ("Bed", "bed"), ("EEG", "eeg")].compactMap { name, key in
            guard let x = s[key] as? [String: Any], let m = LastNightData.number(x["asleep_min"]) else { return nil }
            var v = LastNightData.hm(m) ?? ""
            if key == "bed", let r = LastNightData.number(x["at_ring_min"]) { v += " (" + (LastNightData.hm(r) ?? "") + " at the ring)" }
            return (name, v)
        }
    }

    private func dayTitle(_ s: String) -> String {
        guard let d = ModelChart.day(s) else { return s }
        if Calendar.current.isDateInToday(d) { return "This morning" }
        if Calendar.current.isDateInYesterday(d) { return "Yesterday morning" }
        return d.formatted(.dateTime.weekday(.wide).month(.abbreviated).day())
    }

    /// "Thu Dec 3   6 h 27 m   rang 7:58, 2 min early (window)"
    /// The wake-up's facts (behind "Details"): planned / latest, hard limit, rang, rule, stage, the would-have and needed-until.
    @ViewBuilder private func wakeDetails(_ d: LastNightData) -> some View {
        if let p = LastNightData.clock(d.morning["planned"]) {
            LabeledContent(d.morning["flexible"] as? Bool == true ? "Latest (flexible morning)" : "Planned", value: p)
        }
        if let l = LastNightData.clock(d.morning["limit"]), d.morning["flexible"] as? Bool != true {
            LabeledContent("Hard limit", value: l)
        }
        if let r = LastNightData.clock(d.morning["rang"]) { LabeledContent("Rang", value: r) }
        if let rule = d.morning["rule_label"] as? String { LabeledContent("Rule", value: rule) }
        if let s = d.morning["stage"] as? String {
            let stretch = LastNightData.number(d.morning["stretch_min"]).map { " for \(Int($0)) min" } ?? ""
            LabeledContent("Stage", value: s + stretch)
        }
        if let w = LastNightData.number(d.morning["would_have_min"]), (LastNightData.number(d.morning["early_min"]) ?? 0) > 0 {
            LabeledContent("Staying until the wake-up", value: "~" + (LastNightData.hm(w) ?? ""))
        }
        if let n = LastNightData.clock(d.morning["needed_until"]) {
            LabeledContent("\(Fmt.num(d.targetH)) h needed until", value: n)
        }
    }

    private func row(_ r: [String: Any]) -> some View {
        let early = Int(LastNightData.number(r["early_min"]) ?? 0)
        let target = LastNightData.number(r["target_h"]) ?? 8
        let asleep = LastNightData.number(r["asleep_min"])
        let short = asleep.map { $0 < target * 60 - 0.5 } ?? false
        let when = early > 0 ? "\(early) min early" : early < 0 ? "\(-early) min late" : "at the wake-up"
        let rule = r["rule"] as? String
        let flex = r["flexible"] as? Bool == true
        let rang: String = LastNightData.clock(r["rang"]) ?? "–"
        // the stage it rang at (flexible mornings ring at light sleep too); older rows without one: by the rule
        let lightRules: Set<String> = ["window", "light_ending", "awake_early"]
        var stageText: String = ""
        if let s = r["stage"] as? String {
            switch s {
            case "awake": stageText = " (awake)"
            case "rem": stageText = " (REM)"
            default: stageText = " (\(s) sleep)"
            }
        } else if lightRules.contains(rule ?? "") {
            stageText = " (light sleep)"
        }
        let flexText: String = flex ? " · flexible" : ""
        let lost: Int = Int(LastNightData.number(r["lost_min"]) ?? 0)
        let lostText: String = lost > 0 ? " · cut \(lost) min" : ""
        let line: String = "Rang " + rang + ", " + when + stageText + flexText + lostText
        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(ModelChart.day(r["day"]).map { $0.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()) } ?? "")
                    .font(.subheadline)
                Spacer()
                Text(LastNightData.hm(asleep) ?? "–").font(.subheadline.monospacedDigit())
                    .foregroundStyle(short ? Color.orange : Color.primary)
            }
            Text(line)
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
