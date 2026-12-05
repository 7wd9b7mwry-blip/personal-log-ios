import SwiftUI

/// Guest mode (someone else wears the Muse): public.app_eeg_guest_save starts a guest span ('Guest session': ends
/// after 3 h; 'Guest night': ends when that night's session ends, the band off in the morning), or ends it. While it
/// is on, everything the receiver records and every game played is tagged guest (eeg.guest_span): the games run and
/// show their results as usual, none of it joins my data, and the weekly brain check / tasks / coffee experiment
/// don't start. Guest results (public.app_eeg_guest) stay until deleted here; nothing deletes them automatically.
/// The live payload's "guest" (public.app_eeg_live) drives the badge on the EEG page, the Sleep screen's EEG card and
/// the Fun lab, so guest mode isn't left on by accident.

/// The purple "Guest" capsule.
struct GuestBadge: View {
    var text = "Guest"
    var body: some View {
        Label(text, systemImage: "person.badge.clock")
            .font(.system(size: 12, weight: .bold))
            .foregroundStyle(.white)
            .padding(.horizontal, 8).padding(.vertical, 3)
            .background(Color.purple, in: Capsule())
    }
}

enum EEGGuest {
    static let purple = Color.purple

    /// "Guest session · since 14:05 · ends 17:05" / "Guest night · since 23:10 · ends when the band comes off"
    static func line(_ g: [String: Any]) -> String {
        let night = (g["kind"] as? String) == "night"
        var parts = [night ? "Guest night" : "Guest session"]
        if let l = g["label"] as? String, !l.isEmpty { parts[0] += " (" + l + ")" }
        if let s = (g["started_at"] as? String).flatMap({ DevicesView.date($0) }) {
            parts.append("since " + s.formatted(date: .omitted, time: .shortened))
        }
        if night {
            parts.append("ends when the band comes off")
        } else if let e = (g["ends_by"] as? String).flatMap({ DevicesView.date($0) }) {
            parts.append("ends " + e.formatted(date: .omitted, time: .shortened) + " at the latest")
        }
        return parts.joined(separator: " · ")
    }

    static func save(_ store: Store, _ p: [String: Any]) async throws -> [String: Any] {
        let d = try await API(creds: store.creds).rpc("app_eeg_guest_save", json: ["p": p])
        return (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
    }
}

/// On the EEG page: the guest switch (a menu: session or night), the badge and End while it's on, and the way to the
/// Guest results.
struct EEGGuestCard: View {
    @EnvironmentObject var store: Store
    let guest: [String: Any]?
    var changed: () async -> Void = {}
    @State private var error: String?
    @State private var busy = false
    @State private var askEnd = false

    var body: some View {
        Card(title: guest == nil ? "Guest mode" : nil,
             intro: guest == nil ? "Someone else wearing the headband: games and a night work as usual, nothing joins your data." : nil) {
            if let g = guest {
                HStack(spacing: 8) {
                    GuestBadge()
                    Text("Someone else is wearing the headband").font(.system(size: 15, weight: .semibold))
                }
                Muted(text: EEGGuest.line(g)).padding(.top, 4)
                Muted(text: "Recordings and games are hers: not in your metrics, models or reports. The brain check, tasks and coffee experiment wait until it ends.")
                    .padding(.top, 2)
                Button(role: .destructive) { askEnd = true } label: {
                    Label("End guest mode", systemImage: "stop.circle").font(.system(size: 14, weight: .semibold))
                }
                .buttonStyle(.bordered)
                .disabled(busy)
                .padding(.top, 6)
            } else {
                Menu {
                    Button { Task { await start("session") } } label: {
                        Label("Guest session (ends after 3 h)", systemImage: "gamecontroller")
                    }
                    Button { Task { await start("night") } } label: {
                        Label("Guest night (ends when the band comes off)", systemImage: "moon.zzz")
                    }
                } label: {
                    Label("Start guest mode", systemImage: "person.badge.clock").font(.system(size: 14, weight: .semibold))
                }
                .buttonStyle(.bordered)
                .disabled(busy)
            }
            if let error { Text(error).font(.footnote).foregroundStyle(.red).padding(.top, 4) }
            NavigationLink { EEGGuestResultsView() } label: {
                HStack {
                    Text("Guest results").font(.system(size: 14))
                    Spacer()
                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.muted.opacity(0.6))
                }
                .padding(.top, 10)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
        }
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(guest == nil ? Color.clear : EEGGuest.purple, lineWidth: 2))
        .confirmationDialog("End guest mode? From now on the headband records you again.", isPresented: $askEnd,
                            titleVisibility: .visible) {
            Button("End guest mode", role: .destructive) { Task { await end() } }
        }
    }

    private func start(_ kind: String) async {
        busy = true
        defer { busy = false }
        do {
            let r = try await EEGGuest.save(store, ["start": kind])
            error = r["error"] as? String
        } catch {
            self.error = APIError.describe(error)
        }
        await changed()
    }

    private func end() async {
        busy = true
        defer { busy = false }
        do {
            _ = try await EEGGuest.save(store, ["end": true])
            error = nil
        } catch {
            self.error = APIError.describe(error)
        }
        await changed()
    }
}

/// A banner for other EEG screens (the Fun lab): shows only while guest mode is on; reads public.app_eeg_guest itself.
struct EEGGuestBanner: View {
    @EnvironmentObject var store: Store
    @State private var guest: [String: Any]?

    var body: some View {
        Group {
            if let g = guest {
                HStack(spacing: 8) {
                    GuestBadge()
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Guest mode: games here are hers").font(.system(size: 14, weight: .semibold))
                        Muted(text: EEGGuest.line(g) + ". End it on the EEG page.")
                    }
                }
                .padding(12)
                .frame(maxWidth: .infinity, alignment: .leading)
                .background(EEGGuest.purple.opacity(0.10), in: RoundedRectangle(cornerRadius: 12))
                .overlay(RoundedRectangle(cornerRadius: 12).stroke(EEGGuest.purple, lineWidth: 1.5))
            }
        }
        .task {
            while !Task.isCancelled {
                if let d = try? await API(creds: store.creds).rpc("app_eeg_guest"),
                   let o = try? JSONSerialization.jsonObject(with: d) as? [String: Any] {
                    guest = o["active"] as? [String: Any]
                }
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }
}

/// Guest results: one row per guest span (its games, its night), each with a delete button. Deleting removes the span
/// and everything recorded under it (epochs, games, answers). Nothing is deleted automatically.
struct EEGGuestResultsView: View {
    @EnvironmentObject var store: Store
    @State private var results: [[String: Any]] = []
    @State private var error: String?
    @State private var loaded = false
    @State private var deleting: Int?

    var body: some View {
        List {
            if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            if loaded && results.isEmpty {
                Text("No guest results yet. Start guest mode on the EEG page when someone else wears the headband.")
                    .foregroundStyle(.secondary)
            }
            ForEach(results.indices, id: \.self) { i in
                let r = results[i]
                Section {
                    GuestResultRows(r: r)
                    Button(role: .destructive) { deleting = EEGView.int(r["id"]) } label: {
                        Label("Delete this guest result", systemImage: "trash")
                    }
                } header: {
                    HStack {
                        Text(header(r))
                        if r["on"] as? Bool == true { GuestBadge(text: "On now") }
                    }
                }
            }
            Section {
                Text("Guest results are kept until you delete them; nothing deletes them automatically. They are not part of your data: no metrics, models, reports, recommendations or calibrations.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("Guest results")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
        .confirmationDialog("Delete this guest result and everything recorded under it?",
                            isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            titleVisibility: .visible) {
            Button("Delete", role: .destructive) {
                if let id = deleting { Task { await delete(id) } }
            }
        }
    }

    private func header(_ r: [String: Any]) -> String {
        let night = (r["kind"] as? String) == "night"
        var s = night ? "Guest night" : "Guest session"
        if let l = r["label"] as? String, !l.isEmpty { s += " · " + l }
        if let d = (r["started_at"] as? String).flatMap({ DevicesView.date($0) }) {
            s += " · " + d.formatted(date: .abbreviated, time: .shortened)
        }
        return s
    }

    private func load() async {
        do {
            let d = try await API(creds: store.creds).rpc("app_eeg_guest")
            let o = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
            results = o["results"] as? [[String: Any]] ?? []
            error = nil
        } catch {
            self.error = APIError.describe(error)
        }
        loaded = true
    }

    private func delete(_ id: Int) async {
        do {
            _ = try await EEGGuest.save(store, ["delete": id])
            error = nil
        } catch {
            self.error = APIError.describe(error)
        }
        deleting = nil
        await load()
    }
}

/// One guest span's results: time worn, each game, the night.
private struct GuestResultRows: View {
    let r: [String: Any]

    var body: some View {
        let mins = EEGView.num(r["minutes"]) ?? 0
        Text(mins > 0 ? "Worn \(EEGView.minutes(mins))"
             + (EEGView.num(r["usable"]).map { " · \(Int(($0 * 100).rounded()))% usable" } ?? "")
             : "No recording yet")
            .font(.subheadline)
        if let n = r["night"] as? [String: Any] { night(n) }
        ForEach(lines(), id: \.self) { l in Text(l).font(.subheadline) }
    }

    @ViewBuilder private func night(_ n: [String: Any]) -> some View {
        let y = n["yasa_min"] as? [String: Any] ?? [:]
        let ex = n["extras"] as? [String: Any] ?? [:]
        let asleep = EEGView.num(n["asleep_min"]) ?? 0
        VStack(alignment: .leading, spacing: 3) {
            Text(n["not_a_sleep"] as? Bool == true ? "Night: not enough sleep to score" : "Night")
                .font(.subheadline.weight(.semibold))
            Text("\(EEGView.minutes(asleep)) asleep of \(String(format: "%.1f", EEGView.num(n["recorded_h"]) ?? 0)) h recorded")
                .font(.subheadline)
            Text("Deep \(Int(EEGView.num(y["N3"]) ?? 0)) min · REM \(Int(EEGView.num(y["R"]) ?? 0)) · light "
                 + "\(Int((EEGView.num(y["N1"]) ?? 0) + (EEGView.num(y["N2"]) ?? 0))) · awake \(Int(EEGView.num(y["W"]) ?? 0))")
                .font(.subheadline)
            if let sol = EEGView.num(ex["sol_min"]) {
                Text("Fell asleep in \(Int(sol.rounded())) min").font(.subheadline)
            }
            if let ba = EEGView.num(ex["brain_age"]) {
                Text("Sleep brain age about \(Int(ba.rounded()))"
                     + (EEGView.num(ex["brain_age_index"]).map { String(format: " (%+.0f vs her age)", $0) } ?? ""))
                    .font(.subheadline)
            }
            if let a = EEGView.num(n["artifact_pct"]) {
                Text("Artifact \(Int(a.rounded()))% of epochs").font(.subheadline)
            }
            if let note = n["brain_age_note"] as? String {
                Text(note).font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func lines() -> [String] {
        var out: [String] = []
        for g in r["lie"] as? [[String: Any]] ?? [] {
            let b = g["board"] as? [String: Any] ?? [:]
            var s = "Lie detector (\(g["mode"] as? String ?? "game"))"
            s += ": \(EEGView.int(b["answers"])) answers"
            let judged = EEGView.int(b["judged"])
            if judged > 0 {
                let right = EEGView.int(b["caught"]) + EEGView.int(b["cleared"])
                s += ", \(right) of \(judged) called right (\(EEGView.int(b["caught"])) of \(EEGView.int(b["lies"])) lies caught)"
            }
            out.append(s)
        }
        for g in r["mind"] as? [[String: Any]] ?? [] {
            let kind = g["kind"] as? String ?? "game"
            let name = ["cit": "Card trick", "hotcold": "Hot and cold", "twenty": "20 questions"][kind] ?? kind
            var s = name
            if let c = g["correct"] as? Bool { s += c ? ": read her mind" : ": missed" }
            else if let st = g["status"] as? String { s += ": " + st }
            if let gn = g["guess_name"] as? String { s += " (" + gn + ")" }
            out.append(s)
        }
        for t in r["trailers"] as? [[String: Any]] ?? [] {
            let items = t["items"] as? [[String: Any]] ?? []
            let liked = items.filter { (EEGView.num($0["p_like"]) ?? 0) >= 0.5 }.compactMap { $0["name"] as? String }
            out.append("Trailer test: \(items.count) trailers" + (liked.isEmpty ? "" : ", her brain liked " + liked.prefix(3).joined(separator: ", ")))
        }
        for s in r["scare"] as? [[String: Any]] ?? [] {
            let st = s["stats"] as? [String: Any] ?? [:]
            out.append("Scare meter" + ((s["label"] as? String).map { " (" + $0 + ")" } ?? "")
                       + (EEGView.num(st["startles"]).map { ": \(Int($0)) startles" } ?? "")
                       + (EEGView.num(st["max_score"]).map { String(format: ", top %.0f", $0) } ?? ""))
        }
        for z in r["zen"] as? [[String: Any]] ?? [] {
            out.append("Zen: score \(EEGView.fmt(z["score"], "%.0f"))" + ((z["rank"] as? String).map { " · " + $0 } ?? ""))
        }
        for n in r["neuro"] as? [[String: Any]] ?? [] {
            out.append("\((n["kind"] as? String ?? "game").capitalized): score \(EEGView.fmt(n["score"], "%.0f"))")
        }
        for g in r["gestures"] as? [[String: Any]] ?? [] {
            out.append("Gesture calibration \((g["gesture"] as? String ?? "").replacingOccurrences(of: "_", with: " ")): \(g["status"] as? String ?? "")")
        }
        return out
    }
}
