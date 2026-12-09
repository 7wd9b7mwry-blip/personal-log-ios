import SwiftUI

/// A food's predicted health score per serving (food.health_score, the same number in the food log, recipe rows,
/// Suggested next and Rankings > Food): the predicted change in the goal outcomes (SD, + = better) from what one serving
/// is made of, from published research per component, blended with the food model only where it predicts held-out
/// days (basis "research only" = low confidence). parts = the serving's largest helping, then hurting, components.
/// Supplements (kind "supplement": a pack like Morning Supplements, or a recipe's zero-kcal powders such as
/// citrulline added to its food score): each one's combined effect from the Supplements ranking at the logged dose,
/// a pack summed over its members; unscored = members with no research yet (medications, new items).
struct FoodHealth: Codable, Hashable {
    struct Part: Codable, Hashable {
        let attr: String
        var text: String? = nil
        let effect: Double
    }
    let value: Double
    var sd: Double? = nil
    var per_100kcal: Double? = nil
    var research: Double? = nil
    var kcal: Double? = nil
    let word: String          // better | typical | worse: against the spread of the recipes I've logged
    var phrase: String? = nil // "better than most of your foods" / "typical of your foods" / "worse than most of your foods"
    var median: Double? = nil // the median logged recipe's score, on the scale it was judged on
    var judged: String? = nil // "per 100 kcal" (food quality, so a big meal isn't better for its size) | "per serving" (no calories)
    var basis: String? = nil  // research only | research + my data
    var confidence: String? = nil   // low (research only) | weak | moderate | strong
    @LossyOptionalArray var parts: [Part]? = nil   // not a list (the "[]" string of 2026-12-05) = nil
    var kind: String? = nil       // "supplement" when it's supplements only (no food score)
    var versus: String? = nil     // what the word compares with: "your supplements" (else your foods)
    var members: Int? = nil       // supplements counted in the number
    @LossyOptionalArray var unscored: [String]? = nil // parts with no research yet (medications, foods not scored yet)

    init?(_ raw: Any?) {
        guard let d = raw as? [String: Any], let data = try? JSONSerialization.data(withJSONObject: d),
              let h = try? JSONDecoder().decode(FoodHealth.self, from: data) else { return nil }
        self = h
    }

    var low: Bool { confidence == "low" && !noResearch }
    /// Nothing in it has research yet: shown as words instead of a number.
    var noResearch: Bool { word == "no research yet" }
    /// "+0.002", "−0.005", "0.000".
    var number: String {
        let s = String(format: "%.3f", abs(value))
        return value > 0 && s != "0.000" ? "+" + s : value < 0 && s != "0.000" ? "−" + s : s
    }
    var short: String { noResearch ? word : "\(number) · \(word)" }
    var color: Color { word == "better" || word == "good" ? Theme.good : word == "worse" || word == "poor" ? .red : Theme.muted }
    var helping: [Part] { (parts ?? []).filter { $0.effect > 0 } }
    var hurting: [Part] { (parts ?? []).filter { $0.effect < 0 } }

    static let explainer = "Health = predicted change in your goal outcomes from one serving (in usual day-to-day swings, + = better). Foods: from what the food is made of, against the same calories of a typical diet (grams of vegetables, fruit, legumes and nuts; finer food groups such as processed vs red meat, whole vs refined grains, olive oil; added sugar, sweeteners, emulsifiers, processing), published research per component with Food Compass 2.0 as the prior, plus your own data once the food model predicts days it hasn't seen; better / worse = per 100 kcal (quality, not size), in the top / bottom quarter of the foods you log and clearly away from the middle; else typical. Supplements: each one's combined effect from the Supplements ranking (research + your days on vs off) at the logged dose; a pack is the sum of its members, called better / worse by its average per supplement against the supplements you take (same quarter rule). Faded = research only (low confidence). Open an entry for what helps and hurts."
}

/// "health +0.002 · better" (faded when only research supports it).
struct HealthBadge: View {
    let health: FoodHealth
    var label = true

    var body: some View {
        Text((label ? "health " : "") + health.short)
            .font(.caption.monospacedDigit())
            .foregroundStyle(health.color)
            .opacity(health.low ? 0.6 : 1)
            .accessibilityLabel(health.noResearch ? "Health: no research yet" : "Health \(health.number), \(health.word)\(health.low ? ", low confidence" : "")")
    }
}

/// The breakdown: the score, what it's based on, and the components helping / hurting (a Form / List section).
struct FoodHealthSection: View {
    let health: FoodHealth
    var servings: Double = 1

    var body: some View {
        Section {
            LabeledContent("A serving") { HealthBadge(health: health, label: false) }
            if let p = health.phrase, !health.noResearch {
                LabeledContent("Compared with \(health.versus ?? "your foods")") {
                    Text(p + (health.median.map { String(format: " (%@ middle %+.4f)", health.judged ?? "", $0) } ?? "")).foregroundStyle(health.color)
                }
            }
            if servings != 1 && !health.noResearch {
                LabeledContent("This log (\(Fmt.amount(servings)))") {
                    Text(String(format: "%+.3f", health.value * servings)).monospacedDigit().foregroundStyle(health.color)
                }
            }
            LabeledContent("Based on") {
                Text((health.basis ?? "research") + (health.low ? " · low confidence" : health.confidence.map { " · \($0)" } ?? ""))
            }
            if let p = health.per_100kcal, let k = health.kcal, k > 0 {
                LabeledContent("Per 100 kcal") { Text(String(format: "%+.4f · %.0f kcal a serving", p, k)).monospacedDigit() }
            }
            ForEach(health.helping, id: \.self) { part in partRow(part) }
            ForEach(health.hurting, id: \.self) { part in partRow(part) }
            if let u = health.unscored, !u.isEmpty {
                LabeledContent("No research yet") { Text(u.joined(separator: ", ")).multilineTextAlignment(.trailing) }
            }
        } header: { Text("Health (predicted)") } footer: {
            Text(FoodHealth.explainer.replacingOccurrences(of: " Open an entry for what helps and hurts.", with: "")
                 + (health.sd.map { String(format: " Uncertainty ± %.3f.", $0) } ?? ""))
        }
    }

    private func partRow(_ p: FoodHealth.Part) -> some View {
        HStack {
            Image(systemName: p.effect > 0 ? "arrow.up" : "arrow.down").font(.caption)
                .foregroundStyle(p.effect > 0 ? Theme.good : .red)
            Text(p.text ?? p.attr)
            Spacer()
            Text(String(format: "%+.4f", p.effect)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
        }
    }
}

/// The breakdown on its own (from a log entry).
struct FoodHealthSheet: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let health: FoodHealth
    var servings: Double = 1

    var body: some View {
        NavigationStack {
            Form { FoodHealthSection(health: health, servings: servings) }
                .navigationTitle(title)
                .navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
        }
    }
}

struct FoodHealthTarget: Identifiable {
    let title: String
    let health: FoodHealth
    var servings: Double = 1
    var id: String { title }
}
