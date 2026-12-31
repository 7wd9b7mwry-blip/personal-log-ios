import SwiftUI

/// Work sessions > "Needs you · one list" (#592 step 4): every question still waiting on you, once, however many
/// requests / shifts asked it (public.app_open_questions over analysis.open_question). Answering a row answers its
/// newest copy, which settles every copy; rows whose session isn't in the loaded list show the question only.
struct OpenQuestionsView: View {
    @EnvironmentObject var store: Store
    @ObservedObject var model: DevRequests
    @State private var rows: [[String: Any]] = []
    @State private var loaded = false
    @State private var error: String?

    private var open: [[String: Any]] { rows.filter { ($0["status"] as? String) != "parked" } }
    private var parked: [[String: Any]] { rows.filter { ($0["status"] as? String) == "parked" } }

    var body: some View {
        List {
            if let e = error {
                Text("Couldn't load questions: \(e)").font(.footnote).foregroundStyle(.secondary)
                Button("Retry") { Task { await load() } }
            } else if !loaded {
                ProgressView()
            } else if rows.isEmpty {
                Text("Nothing is waiting on you.").foregroundStyle(.secondary)
            }
            if !open.isEmpty {
                Section {
                    ForEach(open.indices, id: \.self) { i in row(open[i]) }
                } header: { Text("Open · \(open.count)") } footer: {
                    Text("Near-identical questions from different sessions show once; an answer here settles every copy.")
                }
            }
            if !parked.isEmpty {
                Section("Parked · \(parked.count)") {
                    ForEach(parked.indices, id: \.self) { i in row(parked[i]) }
                }
            }
        }
        .navigationTitle("Needs you")
        .navigationBarTitleDisplayMode(.inline)
        .trackScreen("Open questions")
        .refreshable { await load() }
        .task { await load() }
    }

    @ViewBuilder private func row(_ q: [String: Any]) -> some View {
        let question = q["question"] as? String ?? ""
        let id = DevRequest.num(q["source_id"]).map(Int.init) ?? 0
        let index = DevRequest.num(q["index"]).map(Int.init) ?? 0
        let r = (q["kind"] as? String) == "request" ? model.request(id) : model.session(id)
        // #1412: answer by the server's index only while the app's copy holds the same question there; else find it
        // by text, else read-only (an answer must never land on another question)
        let at = r.flatMap { r in r.needsYou.indices.contains(index) && r.needsYou[index] == question ? index : r.needsYou.firstIndex(of: question) }
        VStack(alignment: .leading, spacing: 4) {
            if let r, let at {
                NeedsYouItem(r: r, index: at, question: question, model: model)
                NavigationLink { DevRequestDetail(key: r.id, model: model) } label: { Text(source(q)).font(.caption) }
            } else {
                Label(question, systemImage: "person.fill.questionmark").font(.callout)
                Text(source(q)).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func source(_ q: [String: Any]) -> String {
        let id = DevRequest.num(q["source_id"]).map(Int.init) ?? 0
        let n = DevRequest.num(q["n_copies"]).map(Int.init) ?? 1
        var parts = [((q["kind"] as? String) == "request" ? "Request #" : "Session #") + "\(id)"]
        if n > 1 { parts.append("asked \(n)×") }
        if let t = DevRequest.date(q["last_asked"]) { parts.append(ShiftScheduleView.when(t)) }
        return parts.joined(separator: " · ")
    }

    private func load() async {
        defer { loaded = true }
        do {
            let d = try await API(creds: store.creds).rpc("app_open_questions")
            rows = (try JSONSerialization.jsonObject(with: d) as? [[String: Any]]) ?? []
            error = nil
            if model.requests.isEmpty { await model.load(store.creds) }
        } catch { self.error = APIError.describe(error) }
    }
}
