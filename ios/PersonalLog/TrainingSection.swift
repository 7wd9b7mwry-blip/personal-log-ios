import SwiftUI

/// Log: training after a break (feature request 137, public.app_training -> analysis.training_today). A muscle group
/// back after 7+ days off (and longer than its usual gap) at its usual volume: "Expect soreness in chest / quads
/// through Fri" for 3 days, and before that group's next session ~70 % of the last top set, per exercise. Groups
/// rested past their usual gap get the same lighter-return line, folded into one tappable line. Hidden when there's
/// nothing to say.
struct TrainingSection: View {
    @EnvironmentObject var store: Store
    @State private var data: [String: Any] = [:]
    @State private var showAll = false

    private var sore: [[String: Any]] { data["sore"] as? [[String: Any]] ?? [] }
    private var next: [[String: Any]] { data["next"] as? [[String: Any]] ?? [] }
    private var pct: Int { Int((((data["return_pct"] as? NSNumber)?.doubleValue ?? 0.7) * 100).rounded()) }

    var body: some View {
        Section {
            ForEach(Array(sore.enumerated()), id: \.offset) { _, s in
                HStack(alignment: .top, spacing: 10) {
                    Image(systemName: "figure.strengthtraining.traditional").foregroundStyle(.orange).frame(width: 20)
                    Text(s["text"] as? String ?? "").font(.subheadline)
                }
            }
            // one line until tapped (walkthrough e: 4 group rows + a button pushed the Log buttons down a screen)
            if showAll {
                ForEach(Array(next.enumerated()), id: \.offset) { _, n in row(n) }
            }
            if !next.isEmpty {
                Button {
                    showAll.toggle()
                } label: {
                    Label(showAll ? "Fewer" : "Lighter next session: " + next.map { ($0["group"] as? String ?? "").capitalized }
                            .joined(separator: ", "), systemImage: showAll ? "chevron.up" : "chevron.down")
                        .font(.footnote)
                }
            }
        } header: {
            if !sore.isEmpty || !next.isEmpty { Text("Training") }
        } footer: {
            if !next.isEmpty { Text("Next session of each: ~\(pct) % of the last top set, then build back up.") }
        }
        .task { await load() }
    }

    private func row(_ n: [String: Any]) -> some View {
        let ex = n["exercises"] as? [[String: Any]] ?? []
        return VStack(alignment: .leading, spacing: 3) {
            Text("\((n["group"] as? String ?? "").capitalized): \(n["why"] as? String ?? "")").font(.subheadline.weight(.semibold))
            ForEach(Array(ex.enumerated()), id: \.offset) { _, e in
                Text(line(e)).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    /// "Chest Press (Machine): 132 lb x 12 -> ~90 lb" / "Pull Up: 12 reps -> ~8 reps"
    private func line(_ e: [String: Any]) -> String {
        var name = e["exercise"] as? String ?? ""
        for gym in [" (Apartment Gym)", " (Work Gym)", " (Trainer Day)"] { name = name.replacingOccurrences(of: gym, with: "") }
        let reps = (e["top_reps"] as? NSNumber)?.intValue
        if let top = (e["top_lb"] as? NSNumber)?.doubleValue, top > 0, let s = (e["suggest_lb"] as? NSNumber)?.doubleValue {
            return "\(name): \(Fmt.num(top)) lb" + (reps.map { " x \($0)" } ?? "") + " → ~\(Fmt.num(s)) lb"
        }
        if let reps, let s = (e["suggest_reps"] as? NSNumber)?.intValue { return "\(name): \(reps) reps → ~\(s) reps" }
        return name
    }

    private func load() async {
        guard let d = try? await API(creds: store.creds).rpc("app_training"),
              let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any] else { return }
        data = j
    }
}
