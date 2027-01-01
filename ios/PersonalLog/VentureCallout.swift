import SwiftUI

/// The venture call to action (#2774; the user 2027-01-01: "if some real gem does get found and the prototype built for
/// it, it should get my attention"). On Home and at the top of Venture ideas: a line that passed the strict gem review
/// (scripts/venture_gem.py, Opus + web) with a working prototype, what works now, what it needs from you (approvals /
/// blockers with their buttons), Pursue / Not for me; and the approvals / blockers that waited over 48 h on live lines.
/// Data: public.app_venture_callout; answers: app_venture_gem_choice. Shows nothing when nothing waits.
@MainActor final class VentureCalloutModel: ObservableObject {
    @Published var data: [String: Any] = [:]
    @Published var error: String?

    var ready: [[String: Any]] { data["ready"] as? [[String: Any]] ?? [] }
    var waiting: [[String: Any]] { data["waiting"] as? [[String: Any]] ?? [] }
    var verdicts: [String: Any] { data["verdicts"] as? [String: Any] ?? [:] }
    func verdict(_ line: Int?) -> [String: Any]? { line.flatMap { verdicts[String($0)] as? [String: Any] } }

    func load(_ creds: Credentials) async {
        do {
            data = try await Ven.call("app_venture_callout", [:], creds) as? [String: Any] ?? [:]
            error = nil
        } catch { self.error = APIError.describe(error) }
    }
}

struct VentureCalloutSection: View {
    @EnvironmentObject var store: Store
    @ObservedObject var model: VentureCalloutModel
    @Binding var opened: Int?   // the screen's .navigationDestination(item:) (none inside a List row)
    @State private var confirmPass: Int?
    @State private var busy: Int?

    var body: some View {
        ForEach(Array(model.ready.enumerated()), id: \.offset) { _, g in gemSection(g) }
        if !model.waiting.isEmpty { waitingSection }
    }

    private func gemSection(_ g: [String: Any]) -> some View {
        let id = Hunt.int(g["line_id"]) ?? 0
        let proto = g["proto"] as? [String: Any] ?? [:]
        let approvals = g["approvals"] as? [[String: Any]] ?? []
        let blockers = g["blockers"] as? [[String: Any]] ?? []
        return Section {
            VStack(alignment: .leading, spacing: 6) {
                Text(g["title"] as? String ?? "").font(.headline)
                if let p = g["pitch"] as? String { Text(p).font(.callout).lineLimit(2) }
                if let r = g["reason"] as? String {
                    Label(r, systemImage: "sparkles").font(.caption).foregroundStyle(.purple)
                }
            }
            VStack(alignment: .leading, spacing: 3) {
                Text("Works now").font(.caption.bold())
                let done = Hunt.int(proto["mvp_done"]) ?? 0, all = Hunt.int(proto["mvp_total"]) ?? 0
                let media = Hunt.int(proto["media"]) ?? 0
                let works: [String?] = [all > 0 ? "\(done)/\(all) prototype milestones" : nil,
                                        media > 0 ? "\(media) screenshots / clips on its page" : nil]
                Text(works.compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.secondary)
                if let h = proto["how_to_run"] as? String { Text(h).font(.caption2).lineLimit(3).textSelection(.enabled) }
            }
            if let t = g["user_todo"] as? String {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Your part").font(.caption.bold())
                    Text(t).font(.caption).lineLimit(4)
                }
            }
            ForEach(Array(approvals.enumerated()), id: \.offset) { _, a in
                VentureApprovalRow(a: a) { await model.load(store.creds) }
            }
            ForEach(Array(blockers.enumerated()), id: \.offset) { _, b in
                VentureBlockerRow(b: b) { await model.load(store.creds) }
            }
            HStack {
                Button { Task { await choose(id, "pursue") } } label: { Label("Pursue", systemImage: "hand.thumbsup") }
                    .buttonStyle(.borderedProminent).tint(.purple)
                Button { confirmPass = id } label: { Label("Not for me", systemImage: "hand.thumbsdown") }
                    .buttonStyle(.bordered)
                Spacer()
                Button("Open") { opened = id }.font(.callout).buttonStyle(.borderless)
            }
            .disabled(busy == id)
            .confirmationDialog("Not for you?", isPresented: Binding(get: { confirmPass == id }, set: { if !$0 { confirmPass = nil } }),
                                titleVisibility: .visible) {
                Button("Park it, no more alerts", role: .destructive) { Task { await choose(id, "pass") } }
            } message: { Text("It gets a thumbs down and is parked; nothing is deleted.") }
            if let e = model.error { Text(e).font(.footnote).foregroundStyle(.red) }
        } header: {
            Text("A venture is ready for you")
        } footer: {
            Text("Passed the strict gem review (Opus with web search): real payers, cited demand, not niche.")
        }
    }

    private var waitingSection: some View {
        Section {
            ForEach(Array(model.waiting.prefix(6).enumerated()), id: \.offset) { _, w in
                Button { if let l = Hunt.int(w["line_id"]) { opened = l } } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(w["title"] as? String ?? "").font(.callout).lineLimit(2).foregroundStyle(.primary)
                        let name: String? = (w["line_title"] as? String).map { t in
                            t.components(separatedBy: ":").first ?? t
                        }
                        let sub: [String?] = [name, Ven.waitedLabel(w["since"])]
                        Text(sub.compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(.orange)
                    }
                }
            }
            if model.waiting.count > 6 {
                NavigationLink { VentureApprovalsView() } label: { Text("All \(model.waiting.count)").font(.callout) }
            }
        } header: {
            Text("Ventures waiting on you (\(model.waiting.count))")
        } footer: {
            Text("Approvals and blockers on live ideas that have waited over 2 days.")
        }
    }

    private func choose(_ id: Int, _ c: String) async {
        busy = id
        defer { busy = nil }
        do {
            _ = try await Ven.call("app_venture_gem_choice", ["id": id, "choice": c], store.creds)
            await model.load(store.creds)
            if c == "pursue" { opened = id }   // its approvals and blockers are on the idea page
        } catch { model.error = APIError.describe(error) }
    }
}

extension Ven {
    /// "waiting 4 days" from an ISO timestamp.
    static func waitedLabel(_ v: Any?) -> String? {
        guard let s = v as? String else { return nil }
        // Postgres sends microseconds (".995624"), more than the formatter's fractional seconds read: drop them
        let t = s.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)
        guard let d = ISO8601DateFormatter().date(from: t) else { return nil }
        let days = max(1, Int(Date().timeIntervalSince(d) / 86400))
        return "waiting \(days) day\(days == 1 ? "" : "s")"
    }
    /// The gem review's verdict as a label and color (gem / promising / niche).
    static func verdictLabel(_ v: String) -> (String, Color) {
        switch v {
        case "gem": return ("Gem", .purple)
        case "promising": return ("Promising", .blue)
        default: return ("Niche", .secondary)
        }
    }
}
