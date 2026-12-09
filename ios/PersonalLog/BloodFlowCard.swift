import SwiftUI

/// Blood flow (the headband's red light) as extra measurements in a task's results (the user, 2026-12-05: "just blood
/// flow used in the games that test other things ... as additional measurements"). Per session: forehead activation
/// (HbO - HbR) during the task vs the red light's warm-up before it, optics heart rate, and for the tasks whether blood
/// flow follows their own trials (analysis/task_blood.py; each row's 'blood', the summary's 'blood' block with ready
/// lines). Shown in Results and trends (Arrows / Stop and win, Gatekeeper / Freeze) and the brain check trends.
struct BloodFlowCard: View {
    let rows: [[String: Any]]           // the task / check rows of this kind (each may carry 'blood')
    let summary: [String: Any]          // summary.blood[kind] (or app_eeg_checks' 'blood')

    static let intro = "Forehead activation (HbO − HbR) during the task vs the red light's warm-up before it, optics heart rate, and whether blood flow follows the task's own trials."

    private var points: [BehaviorMeasureCard.Point] {
        rows.compactMap { (t: [String: Any]) -> BehaviorMeasureCard.Point? in
            guard let b = t["blood"] as? [String: Any], b["optics"] as? Bool == true,
                  let v = EEGView.num(b["act"]), let at = ModelSkillView.date(t["at"] as? String) else { return nil }
            return BehaviorMeasureCard.Point(id: EEGView.int(t["id"]), at: at, value: v, lo: nil, hi: nil, warmup: false)
        }
    }

    private var lines: [String] {
        let l = summary["lines"] as? [String] ?? []
        if !l.isEmpty { return l }
        let withRed = rows.filter { (($0["blood"] as? [String: Any])?["optics"] as? Bool) == true }.count
        let need = max(0, 3 - withRed)
        return need > 0 ? ["Needs \(need) more session\(need == 1 ? "" : "s") with the red light."]
                        : ["Computed in the next nightly run."]
    }

    var body: some View {
        let pts = points
        Card(title: "Blood flow (red light)", intro: BloodFlowCard.intro) {
            if pts.count >= 2 {
                BehaviorPointsChart(points: pts, title: "Activation vs warm-up", unit: "uM")
            }
            ForEach(lines, id: \.self) { line in
                Muted(text: line).padding(.top, 3)
            }
        }
    }
}
