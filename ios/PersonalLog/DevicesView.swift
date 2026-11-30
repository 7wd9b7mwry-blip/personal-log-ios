import SwiftUI

/// Devices and tags (public.app_devices / app_device_set; idea 13): what's tracked as "in use" (the desk chair, the
/// TV, the controllers' and wearables' tags, the toilet seat, a plug), its last use, this week's sessions and, for a
/// tag, battery and when it was last heard. Tap one to change its area, whether it's always me (a wearable), whether
/// its sessions become events, its session minutes and its threshold.
struct DevicesView: View {
    @EnvironmentObject var store: Store
    @State private var devices: [[String: Any]] = []
    @State private var editing: String?
    @State private var error: String?

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red).font(.footnote) }
            ForEach(Array(devices.enumerated()), id: \.offset) { _, d in
                Button { editing = d["name"] as? String } label: { row(d) }
            }
        }
        .navigationTitle("Devices")
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: Binding(get: { editing.map { Name(id: $0) } }, set: { editing = $0?.id }), onDismiss: { Task { await load() } }) { n in
            if let d = devices.first(where: { $0["name"] as? String == n.id }) { DeviceEdit(device: d) }
        }
        .refreshable { await load() }
        .task { await load() }
    }

    struct Name: Identifiable { let id: String }

    private func row(_ d: [String: Any]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(d["name"] as? String ?? "?").foregroundStyle(.primary)
            Text([d["area"] as? String ?? ((d["assume_me"] as? Bool) == true ? "worn (always me)" : nil),
                  ((d["week_sessions"] as? NSNumber)?.intValue).map { "\($0) this week" },
                  (d["last_use"] as? String).flatMap(Self.date).map { "last \(Fmt.ago($0))" },
                  ((d["battery"] as? NSNumber)?.intValue).map { "battery \($0)%" },
                  (d["heard"] as? String).flatMap(Self.date).flatMap { Date().timeIntervalSince($0) > 3600 ? "not heard \(Fmt.ago($0))" : nil }]
                    .compactMap { $0 }.joined(separator: " · "))
                .font(.caption).foregroundStyle(.secondary)
        }
    }

    static func date(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f.date(from: s) ?? ISO8601DateFormatter().date(from: s)
    }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_devices")
            devices = (try JSONSerialization.jsonObject(with: d) as? [[String: Any]]) ?? []
            error = nil
        } catch {
            self.error = error.localizedDescription
        }
    }
}

struct DeviceEdit: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let device: [String: Any]
    @State private var area = ""
    @State private var events = true
    @State private var assumeMe = false
    @State private var minMinutes = 0.0
    @State private var mergeMinutes = 0.0
    @State private var threshold = ""
    @State private var error: String?

    private var name: String { device["name"] as? String ?? "" }

    var body: some View {
        NavigationStack {
            Form {
                if let error { Text(error).foregroundStyle(.red).font(.footnote) }
                Section {
                    TextField("Area (Desk, Living Room, Bed...)", text: $area)
                    Toggle("Always me (a wearable)", isOn: $assumeMe)
                    Toggle("Sessions become events", isOn: $events)
                } footer: {
                    Text("Otherwise a session counts as mine when the room model has me in its area.")
                }
                Section("Sessions") {
                    Stepper("Shortest: \(Int(minMinutes)) min", value: $minMinutes, in: 0...60)
                    Stepper("Join gaps up to: \(Int(mergeMinutes)) min", value: $mergeMinutes, in: 0...60)
                }
                if device["threshold"] != nil {
                    Section {
                        TextField("Threshold", text: $threshold).keyboardType(.decimalPad)
                    } header: {
                        Text("On above (\(device["threshold_unit"] as? String ?? ""))")
                    } footer: {
                        Text(device["mode"] as? String == "motion" ? "A tag's motion: lower catches gentler use, higher ignores bumps."
                             : device["mode"] as? String == "tilt" ? "How far the tag turns from its resting position."
                             : "A plug's power draw.")
                    }
                }
                if let mac = device["mac"] as? String { LabeledContent("Tag", value: mac) }
                if let e = device["entity"] as? String { LabeledContent("Entity", value: e) }
            }
            .navigationTitle(name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { Task { await save() } } }
            }
            .onAppear {
                area = device["area"] as? String ?? ""
                events = device["events"] as? Bool ?? true
                assumeMe = device["assume_me"] as? Bool ?? false
                minMinutes = (device["min_minutes"] as? NSNumber)?.doubleValue ?? 0
                mergeMinutes = (device["merge_minutes"] as? NSNumber)?.doubleValue ?? 0
                threshold = (device["threshold"] as? NSNumber)?.stringValue ?? ""
            }
        }
    }

    private func save() async {
        var p: [String: Any] = ["name": name, "area": area, "events": events, "assume_me": assumeMe,
                                "min_minutes": minMinutes, "merge_minutes": mergeMinutes]
        if device["threshold"] != nil, let t = Double(threshold.replacingOccurrences(of: ",", with: ".")) { p["threshold"] = t }
        do {
            _ = try await API(creds: store.creds).rpc("app_device_set", json: ["p": p])
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
