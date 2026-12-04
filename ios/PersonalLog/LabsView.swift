import SwiftUI

/// Labs (analysis.lab through public.app_labs / app_lab_set): experiments behind a switch until they prove themselves.
/// Each shows what it does, its options with the evidence the job wrote for each, and the one in use; tapping an
/// option switches to it (the media model labs take effect at once).
struct LabsView: View {
    @EnvironmentObject var store: Store
    @State private var labs: [[String: Any]] = []
    @State private var error: String?
    @State private var busy: String?
    @ObservedObject private var head = HeadMotion.shared

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red).font(.footnote) }
            if head.enabled { HeadPostureCard() }   // Labs 'airpods_posture': today's forward-head minutes
            // every model's skill over time, the weekly self-test and planted-effect recovery (feature request #78)
            NavigationLink { ModelSkillView() } label: { Label("Model skill history", systemImage: "chart.xyaxis.line") }
            ForEach(Array(labs.enumerated()), id: \.offset) { _, lab in section(lab) }
        }
        .overlay { if labs.isEmpty && error == nil { ProgressView() } }
        .navigationTitle("Labs")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
    }

    private func section(_ lab: [String: Any]) -> some View {
        let key = lab["key"] as? String ?? ""
        let value = lab["value"] as? String ?? ""
        let options = lab["options"] as? [[String: Any]] ?? []
        let results = lab["results"] as? [String: Any] ?? [:]
        return Section {
            Text(lab["description"] as? String ?? "").font(.footnote).foregroundStyle(.secondary)
            // a lab's overall verdict (e.g. "Kept Old. Leave-one-out ... old 0.46 vs new -0.01"), when the job writes
            // one for the whole lab rather than per option: it was stored but never shown
            if let s = results["summary"] as? String, !s.isEmpty {
                Label { Text(s).font(.footnote) } icon: { Image(systemName: "checkmark.seal") }
                    .foregroundStyle(.primary)
            } else if let t = results["trial"] as? [String: Any], let v = t["verdict"] as? String, !v.isEmpty {
                // a randomized trial's state (daylight / caffeine nudges): it was stored but not shown
                Label { Text("Trial: " + v).font(.footnote) } icon: { Image(systemName: "dice") }
                    .foregroundStyle(.primary)
            }
            ForEach(Array(options.enumerated()), id: \.offset) { _, o in
                let v = o["value"] as? String ?? ""
                Button {
                    Task { await set(key, v) }
                } label: {
                    HStack(alignment: .top) {
                        Image(systemName: v == value ? "largecircle.fill.circle" : "circle")
                            .foregroundStyle(v == value ? Color.accentColor : .secondary)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(o["label"] as? String ?? v).foregroundStyle(.primary)
                            if let r = results[v] as? [String: Any] {
                                if let top = r["top"] as? [String], !top.isEmpty {
                                    Text((r["summary"] as? String)?.components(separatedBy: " Strongest:").first ?? "")
                                        .font(.caption).foregroundStyle(.secondary)
                                    ForEach(top.prefix(5), id: \.self) { t in
                                        Text("• " + t).font(.caption2).foregroundStyle(.secondary)
                                    }
                                } else if let s = r["summary"] as? String {
                                    Text(s).font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        Spacer()
                        if busy == key + v { ProgressView() }
                    }
                }
                .disabled(busy != nil)
            }
        } header: {
            // the area first, so 41 labs read as groups (analysis, home, media...)
            Text(((lab["area"] as? String).map { $0.capitalized + " · " } ?? "") + (lab["title"] as? String ?? key))
        } footer: {
            if let n = lab["results_note"] as? String { Text(n) }
        }
    }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_labs")
            labs = (try JSONSerialization.jsonObject(with: d) as? [[String: Any]]) ?? []
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func set(_ key: String, _ value: String) async {
        busy = key + value
        defer { busy = nil }
        do {
            _ = try await API(creds: store.creds).rpc("app_lab_set", json: ["p_key": key, "p_value": value])
            if key == HeadMotion.labKey { await HeadMotion.shared.resume(store.creds) }   // start / stop capture now
            await load()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
