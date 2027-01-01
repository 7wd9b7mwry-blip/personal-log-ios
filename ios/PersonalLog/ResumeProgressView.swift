import Charts
import SwiftUI

/// Progress by specialty (phone request #331): each specialty's tries over time on the AI review (and fit), the current
/// resume's score as a step line, and whether the rewrites still pay off or have hit diminishing returns. Built from
/// app_resume's history rows (review_total = the rescored total where there is one, fit, review_sd = the review's
/// run-to-run spread).
struct ResumeProgress: Identifiable {
    struct Point: Identifiable {
        let id: Int; let at: Date; let review: Double; let accepted: Bool; let fit: Double?; let ats: Double?
        /// The specialty's current resume right after this try (the newest accepted one up to here).
        let current: Double?; let currentFit: Double?
    }
    /// One accepted version's change in the current resume's AI review.
    struct Step: Identifiable { let id: Int; let n: Int; let at: Date; let gain: Double }

    let key: String
    let name: String
    let points: [Point]   // oldest first, tries with a review
    let steps: [Step]
    /// The review's run-to-run spread (median sd of the total): a gain smaller than this is within the review's noise.
    let noise: Double?
    var id: String { key }
    /// #1212: the one gain size that counts as past the noise (sinceRaise, the verdict, the bar colors): 1 point
    /// when the versions have no review spread.
    var threshold: Double { noise ?? 1 }

    init(key: String, name: String, history: [ResumeModel.Version]) {
        self.key = key; self.name = name
        let vs = history.filter { $0.track == key && $0.at != nil && ($0.review != nil || $0.accepted) }
            .sorted { ($0.at!, $0.id) < ($1.at!, $1.id) }
        // base: the reviewed version the next accepted rewrite's gain is measured from
        var cur: Double?, base: Double?, curFit: Double?, pts: [Point] = [], steps: [Step] = []
        for v in vs {
            // #1214: an accepted rewrite without a review still changed the resume: the next gain isn't measured across it
            guard let r = v.review else { base = nil; continue }
            if v.accepted {
                if let c = base { steps.append(Step(id: v.id, n: steps.count + 1, at: v.at!, gain: r - c)) }
                cur = r; base = r; curFit = v.fit ?? curFit
            }
            pts.append(Point(id: v.id, at: v.at!, review: r, accepted: v.accepted, fit: v.fit, ats: v.ats,
                             current: cur, currentFit: curFit))
        }
        points = pts; self.steps = steps
        let sds = vs.compactMap(\.reviewSD).sorted()
        noise = sds.isEmpty ? nil : sds[sds.count / 2]
    }

    var tries: Int { points.count }
    var accepted: Int { points.filter(\.accepted).count }
    var start: Double? { points.first { $0.accepted }?.review }
    var now: Double? { points.last?.current }
    var gain: Double? { now.flatMap { n in start.map { n - $0 } } }
    /// Tries since the current score last rose past the noise: since the try that lifted it from more than the noise
    /// below today's (small steps adding up count), or since the first version when it never was that far below.
    var sinceRaise: Int {
        guard let z = now, let first = points.firstIndex(where: { $0.accepted }) else { return tries }
        let low = points.lastIndex { ($0.current ?? .infinity) < z - threshold }
        return tries - 1 - (low.map { $0 + 1 } ?? first)
    }
    /// The current score's change over the first and second half of the tries since the first version.
    var halves: (first: Double, second: Double)? {
        guard let s = points.firstIndex(where: { $0.accepted }), points.count - s >= 4,
              let a = points[s].current, let z = points.last?.current else { return nil }
        let m = points[s + (points.count - 1 - s) / 2].current ?? a
        return (m - a, z - m)
    }
    /// The last few tries' gain in the current score.
    var recent: (tries: Int, gain: Double)? {
        let k = min(5, tries - 1)
        guard k >= 2, let z = points.last?.current, let a = points[points.count - 1 - k].current else { return nil }
        return (k, z - a)
    }
    /// Tries that weren't accepted: how far their review was from the current resume's at the time (positive = they
    /// scored higher but failed another gate: accuracy, one page, ATS).
    var rejectedGap: Double? {
        var prev: Double?, gaps: [Double] = []
        for p in points {
            if !p.accepted, let c = prev { gaps.append(p.review - c) }
            prev = p.current
        }
        return gaps.isEmpty ? nil : gaps.reduce(0, +) / Double(gaps.count)
    }
    var fitGain: Double? {
        guard let a = points.first(where: { $0.accepted })?.currentFit, let z = points.last?.currentFit else { return nil }
        return z - a
    }

    enum Verdict: String { case early = "Too early", climbing = "Still climbing", slowing = "Slowing", plateau = "Diminishing returns" }
    var verdict: Verdict {
        let t = threshold
        guard accepted >= 2, tries >= 4 else { return .early }
        if sinceRaise >= 4 || (recent.map { $0.tries >= 4 && $0.gain < t } ?? false) { return .plateau }
        if let h = halves, h.first > 0, h.second < h.first / 2 { return .slowing }
        return .climbing
    }
    var verdictColor: Color {
        switch verdict {
        case .early: return Theme.muted
        case .climbing: return Theme.good
        case .slowing: return Theme.warn
        case .plateau: return .red
        }
    }

    /// One plain-words line on how it's going.
    var read: String {
        guard let now else { return "No accepted version yet (\(tries) tries)." }
        var s = "Now \(f1(now))"
        if let g = gain, accepted > 1 { s += " (\(sgn(g)) since its first version, \(accepted - 1) accepted rewrites in \(tries - 1) tries)" }
        s += ". "
        switch verdict {
        case .early: s += "Too few tries to tell a trend."
        case .plateau:
            s += sinceRaise > 0 ? "\(sinceRaise) tries since it last rose past the review's noise" : "Recent gains are within the review's noise"
            if let r = recent { s += "; the last \(r.tries) tries moved it \(sgn(r.gain))" }
            s += "."
        case .slowing:
            if let h = halves { s += "Gains are shrinking: \(sgn(h.first)) in the first half of the tries, \(sgn(h.second)) in the second." }
        case .climbing:
            if let h = halves { s += "Still gaining: \(sgn(h.first)) in the first half of the tries, \(sgn(h.second)) in the second." }
        }
        return s
    }
}

private func f1(_ v: Double) -> String { String(format: "%.1f", v) }
private func sgn(_ v: Double) -> String { String(format: "%+.1f", v) }

/// More > Resume > Progress by specialty: the read across specialties first, then one chart per specialty.
struct ResumeProgressPage: View {
    @ObservedObject var model: ResumeModel

    private var all: [ResumeProgress] {
        let named = model.tracks.map { ($0.key, $0.name) }
        let more = Set(model.history.map(\.track)).subtracting(named.map(\.0)).sorted()
            .map { ($0, ResumeFind.kindTitle($0)) }
        return (named + more).map { ResumeProgress(key: $0.0, name: $0.1, history: model.history) }.filter { !$0.points.isEmpty }
    }

    var body: some View {
        let ps = all
        List {
            Section {
                Text(overview(ps)).font(.callout)
            } header: { Text("Read") } footer: {
                Text("Each dot is a try on the AI review (filled = accepted, hollow = not), the line is that specialty's current resume. Diminishing returns: 4+ tries since the current score last rose by more than the review's own run-to-run spread, or the last tries together moved it less than that. Slowing: the second half of the tries gained under half what the first half did.")
            }
            ForEach(ps) { p in
                Section {
                    NavigationLink { ResumeTrackProgressPage(p: p) } label: {
                        VStack(alignment: .leading, spacing: 6) {
                            HStack {
                                Text(p.name).font(.headline)
                                Spacer()
                                Text(p.verdict.rawValue).font(.caption.bold())
                                    .padding(.horizontal, 6).padding(.vertical, 2)
                                    .background(p.verdictColor.opacity(0.15), in: Capsule()).foregroundStyle(p.verdictColor)
                            }
                            Text(p.read).font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    ResumeProgressChart(p: p, height: 130)
                }
            }
        }
        .navigationTitle("Progress by specialty")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func overview(_ ps: [ResumeProgress]) -> String {
        let by = Dictionary(grouping: ps, by: \.verdict)
        func names(_ v: ResumeProgress.Verdict) -> String? {
            guard let x = by[v], !x.isEmpty else { return nil }
            return "\(v.rawValue): " + x.map(\.name).joined(separator: ", ")
        }
        var parts = [ResumeProgress.Verdict.plateau, .slowing, .climbing, .early].compactMap(names)
        if let best = ps.filter({ $0.accepted > 1 }).max(by: { ($0.gain ?? 0) < ($1.gain ?? 0) }), let g = best.gain {
            parts.append("Biggest gain: \(best.name) \(sgn(g))")
        }
        if let n = ps.compactMap(\.noise).sorted().dropFirst(ps.compactMap(\.noise).count / 2).first {
            parts.append("The review's run-to-run spread is about ±\(f1(n)), so smaller steps can be noise")
        }
        return parts.joined(separator: ". ") + "."
    }
}

/// One specialty: the review and fit over time, each accepted rewrite's gain against the noise, and the numbers.
struct ResumeTrackProgressPage: View {
    let p: ResumeProgress

    var body: some View {
        List {
            Section {
                HStack {
                    Text(p.verdict.rawValue).font(.headline).foregroundStyle(p.verdictColor)
                    Spacer()
                }
                Text(p.read).font(.callout)
            }
            Section {
                ResumeProgressChart(p: p, height: 200)
            } header: { Text("AI review per try") } footer: {
                Text("Filled = accepted, hollow = not accepted; the line is the current resume. A hollow dot above the line passed the review but failed another gate (accuracy, one page, ATS).")
            }
            if p.points.contains(where: { $0.fit != nil }) {
                Section {
                    ResumeProgressChart(p: p, fit: true, height: 160)
                } header: { Text("Specialty fit per try") }
            }
            if !p.steps.isEmpty {
                Section {
                    ResumeStepChart(p: p)
                } header: { Text("Gain per accepted rewrite") } footer: {
                    Text(p.noise.map { "Each accepted rewrite's change in the current resume's review. The dashed line is the review's run-to-run spread (±\(f1($0))): bars under it are within noise. Shrinking bars = diminishing returns." }
                         ?? "Each accepted rewrite's change in the current resume's review.")
                }
            }
            Section {
                row("Tries", "\(p.tries), \(p.accepted) accepted (\(Int((Double(p.accepted) / Double(max(p.tries, 1)) * 100).rounded())) %)")
                if let s = p.start, let n = p.now { row("AI review", "\(f1(s)) → \(f1(n))") }
                if let h = p.halves { row("Gain, 1st / 2nd half of tries", "\(sgn(h.first)) / \(sgn(h.second))") }
                if let r = p.recent { row("Last \(r.tries) tries", sgn(r.gain)) }
                row("Tries since it rose past noise", "\(p.sinceRaise)")
                if let g = p.rejectedGap { row("Not-accepted tries vs current", sgn(g)) }
                if let f = p.fitGain, let z = p.points.last?.currentFit { row("Specialty fit", "\(f1(z - f)) → \(f1(z))") }
                if let a = p.points.last(where: { $0.accepted })?.ats { row("ATS (current)", "\(Int(a.rounded()))") }
                if let n = p.noise { row("Review noise (run sd)", "±\(f1(n))") }
            } header: { Text("Numbers") }
        }
        .navigationTitle(p.name)
        .navigationBarTitleDisplayMode(.inline)
    }

    private func row(_ k: String, _ v: String) -> some View {
        HStack { Text(k); Spacer(); Text(v).monospacedDigit().foregroundStyle(.secondary) }.font(.callout)
    }
}

/// A specialty's tries as dots (filled = accepted) with the current resume as a step line; scrub to read a try.
struct ResumeProgressChart: View {
    let p: ResumeProgress
    var fit = false
    var height: CGFloat = 160
    @State private var sel: Date?

    private func y(_ t: ResumeProgress.Point) -> Double? { fit ? t.fit : t.review }
    private func line(_ t: ResumeProgress.Point) -> Double? { fit ? t.currentFit : t.current }

    var body: some View {
        let pts = p.points
        let name = fit ? "Fit" : "AI review"
        Chart {
            ForEach(pts) { t in
                if let c = line(t) {
                    LineMark(x: .value("When", t.at), y: .value(name, c), series: .value("Series", "Current"))
                        .interpolationMethod(.stepEnd).foregroundStyle(Theme.accent.opacity(0.7))
                }
                if let v = y(t) {
                    if t.accepted {
                        PointMark(x: .value("When", t.at), y: .value(name, v))
                            .symbol { Circle().fill(Theme.accent).frame(width: 8, height: 8) }
                    } else {
                        PointMark(x: .value("When", t.at), y: .value(name, v))
                            .symbol { Circle().strokeBorder(Theme.muted, lineWidth: 1.5).frame(width: 8, height: 8) }
                    }
                }
            }
            if let s = Scrub.nearest(pts, at: sel, by: { $0.at }) {
                ScrubRule(x: s.at, title: s.at.formatted(.dateTime.month().day().hour().minute()) + (s.accepted ? " · accepted" : " · not accepted"), lines: [
                    ScrubLine(name: "Try", value: y(s).map(f1) ?? "-", color: s.accepted ? Theme.accent : Theme.muted),
                    ScrubLine(name: "Current", value: line(s).map(f1) ?? "-", color: Theme.accent),
                ])
            }
        }
        .chartYScale(domain: .automatic(includesZero: false))
        .chartXSelection(value: $sel)
        .sensoryFeedback(.selection, trigger: Scrub.nearest(pts, at: sel, by: { $0.at })?.id)
        .frame(height: height)
    }
}

/// Each accepted rewrite's gain as a bar, the review's noise as dashed lines either side of zero.
struct ResumeStepChart: View {
    let p: ResumeProgress
    var body: some View {
        Chart {
            ForEach(p.steps) { s in
                BarMark(x: .value("Rewrite", "#\(s.n)"), y: .value("Gain", s.gain))
                    .foregroundStyle(s.gain > p.threshold ? Theme.good : Theme.muted.opacity(0.6))
                    .annotation(position: s.gain >= 0 ? .top : .bottom) {
                        Text(sgn(s.gain)).font(.system(size: 9).monospacedDigit()).foregroundStyle(Theme.sub)
                    }
            }
            if let n = p.noise {
                RuleMark(y: .value("Noise", n)).foregroundStyle(Theme.warn).lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                RuleMark(y: .value("Noise", -n)).foregroundStyle(Theme.warn).lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
            }
            RuleMark(y: .value("Zero", 0)).foregroundStyle(Theme.muted.opacity(0.4))
        }
        .frame(height: 150)
    }
}
