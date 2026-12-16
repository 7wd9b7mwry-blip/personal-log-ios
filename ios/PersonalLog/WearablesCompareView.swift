import SwiftUI

/// Integrations > Wearables side by side (request #151, public.app_wearables_compare): Oura vs Apple Watch vs Eight
/// Sleep (and the Happy Ring once it has data) night by night - what selling the Oura would lose, agreement per metric
/// (bias, 95 % range, r, r of the night-to-night changes), within-night HR / stage agreement, failure nights.
/// Written by analysis/wearables_compare.py in the daily run.
struct WearablesCompareView: View {
    @EnvironmentObject var store: Store
    @State private var s: [String: Any] = [:]
    @State private var error: String?

    private var names: [String: String] { s["devices"] as? [String: String] ?? [:] }
    private var metrics: [String: [String: String]] { s["metrics"] as? [String: [String: String]] ?? [:] }
    private static let order = ["hr_mean", "hr_min", "hrv_rmssd", "hrv_sdnn", "hrv_eight_hrv", "onset", "wake", "total",
                                "deep", "rem", "light", "awake"]

    var body: some View {
        List {
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            if let ag = s["agreement"] as? [String: [String: [String: Any]]] {
                Section {
                    if let h = headline { Text(h).font(.subheadline.weight(.semibold)) }
                    ForEach(Self.order.filter { ag[$0] != nil }, id: \.self) { m in scoreRow(m, ag[m]!) }
                    if let d = dayHRRow { d }
                    if let v = s["verdict"] as? [String], !v.isEmpty {
                        DisclosureGroup("Details") {
                            ForEach(Array(v.enumerated()), id: \.offset) { _, line in Text(line).font(.caption) }
                        }
                    }
                } header: { Text("If the Oura goes") } footer: {
                    Text("Replaced: agreement (CCC) 0.8+ with the ring over 7+ nights; partly: 0.5+ or r 0.7+; lost: lower.")
                }
            }
            if let h = s["hrv_types"] as? [String: String] {
                Section {
                    ForEach(h.keys.sorted(), id: \.self) { k in
                        LabeledContent(names[k] ?? k) { Text(h[k] ?? "").font(.caption).multilineTextAlignment(.trailing) }
                    }
                } header: { Text("HRV: what each device reports") } footer: {
                    Text("SDNN runs higher than RMSSD by design; the Watch's HRV is compared on its trend, not its level.")
                }
            }
            if let ag = s["agreement"] as? [String: [String: [String: Any]]] {
                ForEach(Self.order.filter { ag[$0] != nil }, id: \.self) { m in
                    Section(metrics[m]?["label"] ?? m) {
                        ForEach(ag[m]!.keys.sorted(), id: \.self) { p in pairRow(p, ag[m]![p]!, unit: metrics[m]?["unit"] ?? "") }
                    }
                }
            }
            if let w = s["within_night"] as? [String: [String: Any]], !w.isEmpty {
                Section("Within the night (5-min)") {
                    ForEach(w.keys.sorted(), id: \.self) { k in withinRow(k, w[k]!) }
                }
            }
            if let f = s["failures"] as? [[String: Any]], !f.isEmpty {
                Section("Nights one device clearly failed") {
                    ForEach(Array(f.reversed().enumerated()), id: \.offset) { _, x in
                        Text(failureText(x)).font(.caption)
                    }
                }
            }
            if let at = s["at"] as? String {
                Text("Updated \(at.prefix(10)) by the daily run").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Wearables side by side")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
        .overlay { if s.isEmpty && error == nil { ProgressView() } }
    }

    /// #1380: the answer to 'can the ring go' first. Watch coverage is the one blocker while it has under 14 nights
    /// or under 12 h/day of daytime HR.
    private var headline: String? {
        guard let cov = s["coverage"] as? [String: Any] else { return nil }
        let nights = Int(num((cov["watch"] as? [String: Any])?["nights"]) ?? 0)
        let dayHR = num((cov["day_hr_hours"] as? [String: Any])?["watch"]) ?? 0
        if nights >= 14 && dayHR >= 12 { return nil }
        return "The Watch can't replace the ring yet: \(nights) night\(nights == 1 ? "" : "s"), \(Fmt.num(dayHR)) h/day of daytime HR."
    }

    private var dayHRRow: AnyView? {
        guard let d = (s["coverage"] as? [String: Any])?["day_hr_hours"] as? [String: Any],
              let oura = num(d["oura"]), let watch = num(d["watch"]) else { return nil }
        let (chip, color) = watch >= oura * 0.8 ? ("Replaced", Color.green) : watch >= oura * 0.4 ? ("Partly", .orange) : ("Lost", .red)
        return AnyView(LabeledContent {
            Text("\(chip) · Watch \(Fmt.num(watch)) of \(Fmt.num(oura)) h/day").font(.caption).foregroundStyle(color)
        } label: { Text("Daytime HR").font(.subheadline) })
    }

    /// The best non-Oura device for metric m: (device, agreement, n) from its oura~x pair, judged on 7+ nights.
    private func best(_ pairs: [String: [String: Any]]) -> (String, Double, Double, Int)? {
        var out: (String, Double, Double, Int)?
        for (p, st0) in pairs {
            let ends = p.split(separator: "~").map(String.init)
            guard ends.count == 2, ends.contains("oura") else { continue }
            let other = ends[0] == "oura" ? ends[1] : ends[0]
            let st = (st0["clean"] as? [String: Any]).flatMap { (num($0["n"]) ?? 0) >= 3 ? $0 : nil } ?? st0
            let n = Int(num(st["n"]) ?? 0)
            guard n >= 7, let r = num(st["r"]) else { continue }
            let ccc = num(st["ccc"]) ?? r
            if out == nil || ccc > out!.1 { out = (other, ccc, r, n) }
        }
        return out
    }

    @ViewBuilder private func scoreRow(_ m: String, _ pairs: [String: [String: Any]]) -> some View {
        let label = metrics[m]?["label"] ?? m
        if let b = best(pairs) {
            let dev = names[b.0] ?? b.0
            let chip = b.1 >= 0.8 ? "Replaced by \(dev)" : (b.1 >= 0.5 || b.2 >= 0.7) ? "Partly (\(dev))" : "Lost without the ring"
            let color: Color = b.1 >= 0.8 ? .green : (b.1 >= 0.5 || b.2 >= 0.7) ? .orange : .red
            LabeledContent {
                Text("\(chip) · CCC \(String(format: "%.2f", b.1)), \(b.3) nights").font(.caption).foregroundStyle(color)
                    .multilineTextAlignment(.trailing)
            } label: { Text(label).font(.subheadline) }
        } else {
            LabeledContent {
                Text("Not judged yet (under 7 nights)").font(.caption).foregroundStyle(.secondary)
            } label: { Text(label).font(.subheadline) }
        }
    }

    private func failureText(_ x: [String: Any]) -> String {
        let day = x["day"] as? String ?? ""
        let dev = names[x["device"] as? String ?? ""] ?? ""
        let label = x["label"] as? String ?? ""
        let value = num(x["value"]).map { Fmt.num($0) } ?? "-"
        let other = num(x["others"]).map { " vs \(Fmt.num($0))" } ?? ""
        let unit = x["unit"] as? String ?? ""
        return "\(day) \(dev): \(label) \(value)\(other) \(unit)"
    }

    private func pairName(_ p: String) -> String {
        p.split(separator: "~").map { names[String($0)] ?? String($0) }.joined(separator: " − ")
    }

    @ViewBuilder private func pairRow(_ p: String, _ st0: [String: Any], unit: String) -> some View {
        let st = (st0["clean"] as? [String: Any]).flatMap { (num($0["n"]) ?? 0) >= 3 ? $0 : nil } ?? st0
        let n = Int(num(st["n"]) ?? 0)
        let left = Int(num(st0["n"]) ?? 0) - n
        VStack(alignment: .leading, spacing: 2) {
            Text(pairName(p) + " · \(n) nights" + (left > 0 ? " (\(left) failure night\(left == 1 ? "" : "s") left out)" : ""))
                .font(.subheadline)
            let parts = pairParts(st, unit: unit)
            Text(n < 7 ? parts.joined(separator: " · ") + " · too few nights to judge" : parts.joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    private func pairParts(_ st: [String: Any], unit: String) -> [String] {
        var a: [String] = []
        if let b = num(st["bias"]) { a.append("bias \(signed(b)) \(unit)") }
        if let lo = num(st["loa_lo"]), let hi = num(st["loa_hi"]) { a.append("95 % of nights \(signed(lo)) to \(signed(hi))") }
        if let r = num(st["r"]) { a.append("r \(String(format: "%.2f", r))") }
        if let rc = num(st["r_change"]) { a.append("changes r \(String(format: "%.2f", rc))") }
        return a
    }

    @ViewBuilder private func withinRow(_ k: String, _ st: [String: Any]) -> some View {
        let parts = k.split(separator: ":").map(String.init)
        let kind = parts.first ?? ""
        let pair = parts.count > 1 ? pairName(parts[1]) : ""
        VStack(alignment: .leading, spacing: 2) {
            Text((kind == "stages" ? "Stages " : kind == "hr" ? "HR " : "RMSSD ") + pair).font(.subheadline)
            Text(withinText(kind, st)).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func withinText(_ kind: String, _ st: [String: Any]) -> String {
        var a: [String] = ["\(Int(num(st["nights"]) ?? 0)) nights"]
        if kind == "stages" {
            if let x = num(st["accuracy"]) { a.append("agree \(Int((x * 100).rounded())) %") }
            if let k = num(st["kappa"]) { a.append("kappa \(String(format: "%.2f", k))") }
        } else {
            if let b = num(st["bias"]) { a.append("bias \(signed(b))") }
            if let r = num(st["r_median"]) { a.append("within-night r \(String(format: "%.2f", r))") }
        }
        return a.joined(separator: " · ")
    }

    private func num(_ x: Any?) -> Double? { (x as? NSNumber)?.doubleValue }
    private func signed(_ x: Double) -> String { (x >= 0 ? "+" : "−") + String(format: "%.1f", abs(x)) }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_wearables_compare")
            s = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            error = s.isEmpty ? "No comparison yet (the daily run writes it)." : nil
        } catch {
            self.error = APIError.describe(error)
        }
    }
}
