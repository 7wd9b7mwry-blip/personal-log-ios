import SwiftUI

/// Log > Symptoms, under the buttons (feature request 139): every symptom logged in the last 90 days with what was
/// going on (public.app_symptoms -> analysis.symptom_context, computed fresh so watch minutes that arrived later count):
/// watch heart rate + motion over the 5 min before vs the usual at that hour, hours since the morning dose, the last
/// lift (and whether it came after a break), an ECG within 30 min. The buttons log through public.app_symptom_log
/// (SymptomLogSheet), which also stores that context and prompts an ECG.
struct SymptomHistory: View {
    @EnvironmentObject var store: Store
    @State private var items: [[String: Any]] = []
    @State private var error: String?
    @State private var loaded = false
    @State private var editing: LoggedEvent?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Recent symptoms").font(.headline)
            Text("Tap one to change its time or note, or delete it.").font(.caption).foregroundStyle(.secondary)
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            if loaded && items.isEmpty && error == nil {
                Text("None logged in the last 90 days.").font(.footnote).foregroundStyle(.secondary)
            }
            ForEach(Array(items.enumerated()), id: \.offset) { _, s in
                VStack(alignment: .leading, spacing: 4) {
                    HStack {
                        Text(s["name"] as? String ?? "").font(.subheadline.weight(.semibold))
                        Spacer()
                        Text(ECGText.when((s["at"] as? String).flatMap(DevicesView.date)))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let c = s["context_text"] as? String, !c.isEmpty {
                        Text(c).font(.caption)
                    }
                    if let hr = ((s["context"] as? [String: Any])?["live_hr"] as? NSNumber)?.intValue {
                        Text("Heart rate when logged: \(hr) bpm").font(.caption).foregroundStyle(.secondary)
                    }
                    if let n = detail(s), !n.isEmpty {
                        Text(n).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(Color(.secondarySystemBackground), in: RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
                .onTapGesture { editing = event(s) }   // the app is the hub: change or delete a symptom here too
            }
        }
        .task(id: store.last.values.max()) { await load() }   // again after a new log
        .sheet(item: $editing, onDismiss: { Task { await load() } }) { e in EventEditView(event: e) }
    }

    /// The symptom as a logged event (public.app_symptoms gives its events.event id), for History's edit sheet.
    private func event(_ s: [String: Any]) -> LoggedEvent? {
        guard let id = (s["id"] as? NSNumber)?.intValue, let name = s["name"] as? String,
              let at = (s["at"] as? String).flatMap(DevicesView.date) else { return nil }
        return LoggedEvent(id: id, name: name, kind: "log", at: at, value: nil, unit: nil, editable: true, from: "app",
                           guava: false, notes: s["notes"] as? String, source: nil)
    }

    /// The notes before the context the server appended (that part shows above, fresh).
    private func detail(_ s: [String: Any]) -> String? {
        guard let n = s["notes"] as? String else { return nil }
        return n.components(separatedBy: " | ").filter {
            !$0.hasPrefix("watch HR") && !$0.hasPrefix("HR now") && !$0.hasPrefix("logged on the") && !$0.hasPrefix("lift ")
                && !$0.contains(" h after ")
        }.joined(separator: " · ")
    }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_symptoms", json: ["p_days": 90])
            items = (try JSONSerialization.jsonObject(with: d) as? [[String: Any]]) ?? []
            error = nil
        } catch {
            self.error = "Symptoms: \(error.localizedDescription)"
        }
        loaded = true
    }
}
