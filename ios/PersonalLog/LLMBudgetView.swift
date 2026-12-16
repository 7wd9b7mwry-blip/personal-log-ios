import SwiftUI

/// Integrations > AI budget (public.app_llm_budget): what the PC's AI jobs ran on this month through the LLM router
/// (analysis/llm_router.py): the Claude Code CLI on the subscription, the Claude API on pay-as-you-go credits (capped
/// per month in analysis.setting 'llm_router') and ChatGPT through the Codex CLI. Spend is list price for the API; the
/// two subscriptions show calls only.
struct LLMBudgetView: View {
    @EnvironmentObject var store: Store
    @State private var s: [String: Any] = [:]
    @State private var error: String?

    var body: some View {
        List {
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            if !s.isEmpty {
                Section("Claude API this month") {
                    let spent = num(s["spent_usd"]) ?? 0, cap = num(s["cap_usd"]) ?? 0
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(money(spent)) of \(money(cap))").font(.title3.weight(.semibold))
                        ProgressView(value: cap > 0 ? min(spent / cap, 1) : 0)
                            .tint(cap > 0 && spent / cap > 0.85 ? .orange : .accentColor)
                        Text("\(money(num(s["remaining_usd"]) ?? 0)) left · at most \(money(num(s["per_call_max_usd"]) ?? 0)) a call")
                            .font(.caption).foregroundStyle(.secondary)
                        if cap > 0 && (num(s["remaining_usd"]) ?? 0) < 0.5 {
                            Text("Cap reached: API calls are skipped and the jobs run on the next backend until \(Self.day(s["cap_resets"] as? String))")
                                .font(.caption).foregroundStyle(.orange)
                        }
                    }
                    if (s["enabled"] as? Bool) == false {
                        Text("Router off: every job runs on the Claude subscription").font(.caption).foregroundStyle(.secondary)
                    }
                }
                let backends = s["by_backend"] as? [[String: Any]] ?? []
                if !backends.isEmpty {
                    Section("By backend") {
                        ForEach(Array(backends.enumerated()), id: \.offset) { _, b in
                            row(Self.backendName(b["backend"] as? String ?? ""), detail: callsText(b),
                                value: (b["backend"] as? String) == "claude_api" ? money(num(b["cost_usd"]) ?? 0) : nil)
                        }
                    }
                }
                let tasks = s["by_task"] as? [[String: Any]] ?? []
                if !tasks.isEmpty {
                    Section("By job") {
                        ForEach(Array(tasks.enumerated()), id: \.offset) { _, t in
                            row((t["task"] as? String ?? "").replacingOccurrences(of: "_", with: " ").capitalized,
                                detail: Self.backendName(t["backend"] as? String ?? "") + " · " + callsText(t),
                                value: (num(t["cost_usd"]) ?? 0) > 0 ? money(num(t["cost_usd"]) ?? 0) : nil)
                        }
                    }
                }
                let days = s["last_7_days"] as? [[String: Any]] ?? []
                if !days.isEmpty {
                    Section("Last 7 days") {
                        ForEach(Array(days.enumerated()), id: \.offset) { _, d in
                            row(d["day"] as? String ?? "", detail: "\(Int(num(d["calls"]) ?? 0)) calls",
                                value: money(num(d["cost_usd"]) ?? 0))
                        }
                    }
                }
                if let e = s["last_error"] as? [String: Any] {
                    Section("Last failure") {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("\(Self.backendName(e["backend"] as? String ?? "")) · \(e["task"] as? String ?? "")")
                                .font(.subheadline)
                            Text(e["error"] as? String ?? "").font(.caption).foregroundStyle(.secondary).lineLimit(4)
                        }
                    }
                }
            }
        }
        .navigationTitle("AI budget")
        .refreshable { await load() }
        .task { await load() }
        .overlay { if s.isEmpty && error == nil { ProgressView() } }
    }

    static func backendName(_ k: String) -> String {
        switch k {
        case "claude_cli": return "Claude subscription"
        case "claude_cli_2": return "Claude subscription #2"
        case "claude_api": return "Claude API"
        case "codex": return "ChatGPT (Codex)"
        default: return k
        }
    }

    @ViewBuilder private func row(_ title: String, detail: String, value: String?) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(title).font(.subheadline)
                Text(detail).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if let value { Text(value).font(.subheadline.monospacedDigit()) }
        }
    }

    /// Budget skips (over the cap / allowance: no call made, the job moved on) apart from real failures (#1314).
    private func callsText(_ x: [String: Any]) -> String {
        let calls = Int(num(x["calls"]) ?? 0), failed = Int(num(x["failed"]) ?? 0), skipped = Int(num(x["skipped"]) ?? 0)
        return "\(calls) call\(calls == 1 ? "" : "s")" + (skipped > 0 ? ", \(skipped) skipped (cap)" : "")
            + (failed > 0 ? ", \(failed) failed" : "")
    }

    /// "2027-01-01" -> "Jan 1"
    static func day(_ iso: String?) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd"
        guard let iso, let d = f.date(from: iso) else { return "next month" }
        f.dateFormat = "MMM d"
        return f.string(from: d)
    }

    private func num(_ x: Any?) -> Double? { (x as? NSNumber)?.doubleValue ?? (x as? String).flatMap(Double.init) }
    private func money(_ x: Double) -> String { String(format: "$%.2f", x) }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_llm_budget")
            s = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            error = s.isEmpty ? "No AI budget yet." : nil
        } catch {
            self.error = APIError.describe(error)
        }
    }
}
