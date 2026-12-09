import AppIntents
import SwiftUI

// Discreet medication logging (feature request 65, 2026-12-02). The iPhone Back Tap action ("Log Medication" App
// Intent) was removed on the user's request (phone request #153, 2026-12-09); by hand it's the watch's Control now
// (Watch/QuickIntents.swift LogMedicationIntent), automatic is the pill case tag. The queue below stays to send doses
// an older build saved offline (public.app_dose_log).

/// Doses waiting to be sent (dose_queue in UserDefaults), oldest first.
@MainActor
final class DoseQueue: ObservableObject {
    static let shared = DoseQueue()

    struct Item: Codable, Identifiable {
        var id = UUID()
        let name: String
        let at: Date
    }

    @Published private(set) var items: [Item] = []
    @Published var message: String?
    private var flushing = false
    private static let key = "dose_queue"

    init() {
        items = (UserDefaults.standard.data(forKey: Self.key))
            .flatMap { try? Lenient.array(Item.self, from: $0) } ?? []
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(items), forKey: Self.key)
    }

    func add(_ name: String, at: Date = Date()) {
        items.append(Item(name: name, at: at))
        save()
    }

    /// Sends what's waiting; a dose the server refuses (not a dose any more) is dropped with a message. The number left.
    @discardableResult
    func flush() async -> Int {
        let creds = Store.shared.creds
        guard !flushing, !items.isEmpty, creds.isComplete else { return items.count }
        flushing = true
        defer { flushing = false }
        let api = API(creds: creds)
        for it in items {
            do {
                _ = try await api.rpc("app_dose_log", json: ["p_name": it.name, "p_at": Fmt.iso(it.at),
                                                             "p_notes": "logged with the quick action"])
                items.removeAll { $0.id == it.id }
                message = nil
            } catch APIError.http(let code, let body) where (400..<500).contains(code) && code != 401 && code != 408 {
                items.removeAll { $0.id == it.id }
                message = "Dose refused (\(it.name)): \(APIError.friendly(code, body))"
            } catch {
                break   // offline or the server is busy: the rest wait too
            }
        }
        save()
        return items.count
    }
}

/// Doses > Quick log: what's waiting to send, the pill case tag and the watch control's setup.
struct QuickDoseSection: View {
    let names: [String]
    @ObservedObject private var q = DoseQueue.shared

    var body: some View {
        Section {
            if !q.items.isEmpty {
                HStack {
                    Text("Waiting to send: \(q.items.count)")
                    Spacer()
                    Button("Send") { Task { await q.flush() } }.buttonStyle(.bordered).controlSize(.small)
                }
            }
            if let m = q.message { Text(m).font(.footnote).foregroundStyle(.red) }
            NavigationLink {
                PillTagView(names: names)
            } label: {
                Label("Pill case tag (automatic)", systemImage: "sensor.tag.radiowaves.forward")
            }
            DisclosureGroup("Apple Watch") {
                Text("""
                Press the side button for Control Center > Edit (bottom) > Add a Control > "Log medication" (Habits). \
                One tap logs it with a tap on the wrist; no app opens. It can go in the Smart Stack too. \
                Which dose: Habits > Settings > Medication button. \
                Offline, it's saved and sent later.
                """)
                .font(.footnote)
            }
        } header: {
            Text("Quick log")
        } footer: {
            Text("Automatic: a tag in your pill case, heard by the watch. By hand: the watch's control. A second log within a few minutes isn't counted twice.")
        }
    }
}

/// Doses > Quick log > Pill case tag: a Minew E8 tag inside the pill case, heard by the Apple Watch while the habit
/// watch runs (public.app_pill_tag / app_pill_tag_set; the watch reads it within 5 min, or on opening Habits). Opens
/// it heard are listed with what was done (logged / already today / too far ...), to tune how loud counts as in hand.
struct PillTagView: View {
    @EnvironmentObject var store: Store
    let names: [String]
    @State private var enabled = false
    @State private var mac = ""
    @State private var dose = ""
    @State private var rssiMin = -62
    @State private var oncePerDay = true
    @State private var opens: [[String: Any]] = []
    @State private var error: String?
    @State private var saved = false
    @State private var busy = false

    var body: some View {
        Form {
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            Section {
                Toggle("Log when the case is opened", isOn: $enabled)
                TextField("Tag MAC (C3:00:00:…)", text: $mac)
                    .textInputAutocapitalization(.characters).autocorrectionDisabled().font(.body.monospaced())
                Picker("Logs", selection: $dose) {
                    ForEach(names.contains(dose) ? names : names + [dose], id: \.self) { Text($0).tag($0) }
                }
                .pickerStyle(.menu)
                Stepper("In hand: \(rssiMin) dBm or louder", value: $rssiMin, in: -95...(-30))
                Toggle("Tag: once a day", isOn: $oncePerDay)
                Button(saved ? "Saved" : "Save") { Task { await save() } }.disabled(busy || dose.isEmpty)   // not loaded yet
            } footer: {
                Text("""
                A Minew E8 tag (the home's spares work) inside the pill case. The watch scans for it every 20 s while                 the habit watch runs; when the case starts moving and the watch hears it loud (in your hand, next to                 the watch, not in the backpack on your back) it logs a dose (on top of the morning pack's: a second dose adds to the day). Opens within 30 min are one; "once a day" stops a second tag dose that day. Offline, it's sent later.                 Check the loudness: hold the case and see Habits > Settings > Pill case tag on the watch.
                """)
            }
            Section("Heard opening") {
                if opens.isEmpty { Text("Nothing yet").foregroundStyle(.secondary) }
                ForEach(Array(opens.prefix(30).enumerated()), id: \.offset) { _, o in
                    HStack {
                        Text(Self.time(o["at"] as? String))
                        Spacer()
                        Text("\((o["rssi"] as? NSNumber)?.intValue ?? 0) dBm · \(o["reason"] as? String ?? "")")
                            .foregroundStyle((o["logged"] as? Bool) == true ? .green : .secondary)
                    }
                    .font(.subheadline)
                }
            }
        }
        .navigationTitle("Pill case tag")
        .navigationBarTitleDisplayMode(.inline)
        .task { await load() }
        .refreshable { await load() }
    }

    static func time(_ iso: String?) -> String {
        guard let iso else { return "" }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        guard let d = f.date(from: iso) ?? ISO8601DateFormatter().date(from: iso) else { return iso }
        return d.formatted(date: .abbreviated, time: .shortened)
    }

    private func apply(_ d: Data) {
        guard let j = (try? JSONSerialization.jsonObject(with: d)) as? [String: Any] else { return }
        let s = j["setting"] as? [String: Any] ?? [:]
        enabled = s["enabled"] as? Bool ?? false
        mac = s["mac"] as? String ?? ""
        dose = s["dose"] as? String ?? ""
        rssiMin = (s["rssi_min"] as? NSNumber)?.intValue ?? -62
        oncePerDay = s["once_per_day"] as? Bool ?? false
        opens = j["opens"] as? [[String: Any]] ?? []
    }

    private func load() async {
        do {
            apply(try await API(creds: store.creds).rpc("app_pill_tag"))
            error = nil
        } catch { self.error = APIError.describe(error) }
    }

    private func save() async {
        busy = true
        defer { busy = false }
        let m = mac.trimmingCharacters(in: .whitespaces)
        let p: [String: Any] = ["enabled": enabled, "mac": m.isEmpty ? NSNull() : m, "dose": dose,
                                "rssi_min": rssiMin, "once_per_day": oncePerDay]
        do {
            apply(try await API(creds: store.creds).rpc("app_pill_tag_set", json: ["p": p]))
            error = nil
            saved = true
        } catch { self.error = APIError.describe(error) }
    }
}
