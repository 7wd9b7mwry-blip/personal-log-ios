import SwiftUI

/// Bristol stool form on each bowel movement (feature request #182). Optional, one tap:
/// - stopping the Bowel Movement session on the Log tab asks for the type (Skip closes it);
/// - a bowel movement that ended elsewhere (the watch's walking stop, the bathroom button) in the last 12 hours without
///   a type sits at the top of the Log tab until it gets one or is skipped (public.app_stool_pending);
/// - History: swipe a bowel movement's stop for "Stool type"; the type shows as "Type 4 · Smooth sausage".
/// Logged as an event "Stool Form" (kind val, 1-7, unit 'bristol') at the bowel movement's end; analysis/stool_form.py
/// turns it into the day's mean type and the share of types 3-5.
enum Bristol {
    static let event = "Stool Form"
    static let unit = "bristol"
    static let bowelMovement = "Bowel Movement"
    /// Ask for the type after a bowel movement (off by default: the user doesn't want the prompt; History's swipe still sets it)
    static var prompts: Bool { UserDefaults.standard.bool(forKey: "stoolPrompts") }

    struct Kind: Identifiable {
        let type: Int
        let short: String
        let detail: String
        var id: Int { type }
        var usual: Bool { type >= 3 && type <= 5 }
    }

    /// Lewis & Heaton 1997's seven forms, in the scale's usual short wording.
    static let kinds: [Kind] = [
        Kind(type: 1, short: "Hard lumps", detail: "Separate hard lumps, like nuts; hard to pass"),
        Kind(type: 2, short: "Lumpy sausage", detail: "Sausage-shaped but lumpy"),
        Kind(type: 3, short: "Cracked sausage", detail: "Like a sausage with cracks on the surface"),
        Kind(type: 4, short: "Smooth sausage", detail: "Like a sausage or snake, smooth and soft"),
        Kind(type: 5, short: "Soft blobs", detail: "Soft blobs with clear-cut edges"),
        Kind(type: 6, short: "Mushy", detail: "Fluffy pieces with ragged edges, mushy"),
        Kind(type: 7, short: "Watery", detail: "Watery, no solid pieces"),
    ]

    /// "Type 4 · Smooth sausage"
    static func label(_ v: Double) -> String {
        let t = Int(v.rounded())
        guard let k = kinds.first(where: { $0.type == t }) else { return Fmt.amount(v) }
        return "Type \(t) · \(k.short)"
    }

    /// Bowel movements of the last 12 hours that ended without a type (newest first).
    @MainActor
    static func pending(_ store: Store) async -> [Date] {
        struct Row: Decodable { let at: Date }
        guard prompts, store.creds.isComplete,
              let data = try? await API(creds: store.creds).rpc("app_stool_pending"),
              let rows = try? Lenient.array(Row.self, from: data, decoder: Store.isoDecoder)
        else { return [] }
        return rows.map(\.at)
    }
}

/// A bowel movement to type: its end time.
struct StoolPrompt: Identifiable {
    let id = UUID()
    let at: Date
}

/// The seven types as one list; a tap logs it at `at` and closes. Skip logs nothing.
struct StoolFormSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let at: Date
    var onDone: (() -> Void)? = nil

    var body: some View {
        NavigationStack {
            List {
                Section {
                    ForEach(Bristol.kinds) { k in
                        Button {
                            store.enqueue(OutEvent(name: Bristol.event, kind: "val", at: at, val: Double(k.type),
                                                   unit: Bristol.unit))
                            onDone?()
                            dismiss()
                        } label: {
                            HStack(spacing: 12) {
                                Text("\(k.type)")
                                    .font(.title3.weight(.semibold))
                                    .frame(width: 28)
                                    .foregroundStyle(k.usual ? Color.green : Color.orange)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(k.short).foregroundStyle(Color.primary)
                                    Text(k.detail).font(.caption).foregroundStyle(Color.secondary)
                                }
                            }
                        }
                    }
                } footer: {
                    Text("Bristol stool scale. Optional: Skip logs nothing.")
                }
            }
            .navigationTitle("Stool type · " + at.formatted(date: .omitted, time: .shortened))
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Skip") {
                        onDone?()
                        dismiss()
                    }
                }
            }
        }
        .presentationDetents([.medium, .large])
    }
}

/// The Log tab's rows for bowel movements still without a type; skipped ones are remembered on this phone.
struct StoolPendingRows: View {
    let pending: [Date]
    @Binding var prompt: StoolPrompt?
    @AppStorage("stoolSkipped") private var skipped = ""   // end times (Unix seconds) skipped, comma-separated

    static func key(_ d: Date) -> String { String(Int(d.timeIntervalSince1970)) }

    var body: some View {
        let done = Set(skipped.split(separator: ",").map(String.init))
        let shown = pending.filter { !done.contains(Self.key($0)) }
        if !shown.isEmpty {
            Section {
                ForEach(shown, id: \.self) { at in
                    Button {
                        prompt = StoolPrompt(at: at)
                    } label: {
                        Label("Stool type for the " + at.formatted(date: .omitted, time: .shortened) + " bowel movement",
                              systemImage: "list.number")
                    }
                    .swipeActions {
                        Button("Skip") {
                            let kept = skipped.split(separator: ",").suffix(20).map(String.init)
                            skipped = (kept + [Self.key(at)]).joined(separator: ",")
                        }
                    }
                }
            }
        }
    }
}
