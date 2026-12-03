import SwiftUI
import WatchKit

/// One-tap symptom capture (feature request 139, 2026-12-03): Palpitations / Chest / Twitch / Other symptom, from the
/// home list or the Symptom control (Watch/QuickIntents.swift opens the app here). Each tap logs an event through
/// public.app_symptom_log with the time and the heart rate right now; the server adds the last 5 min of watch HR +
/// motion (applewatch.minute, so the waiting minutes are sent first), the time since the morning dose, the last lift
/// and a nearby ECG to its notes. Then the ECG prompt: watchOS has no link into Apple's ECG app, so it says how.
/// No network: kept with its time and sent on the next open.
@MainActor
final class SymptomLog: ObservableObject {
    static let shared = SymptomLog()
    static let names = ["Palpitations", "Chest", "Twitch", "Other symptom"]

    struct Pending: Codable { let name: String; let at: Date; let hr: Int? }

    @Published var result: String?
    private var sending = false
    private let key = "pdb.symptom_queue"

    private var queue: [Pending] {
        get { UserDefaults.standard.data(forKey: key).flatMap { try? JSONDecoder().decode([Pending].self, from: $0) } ?? [] }
        set { UserDefaults.standard.set(newValue.isEmpty ? nil : try? JSONEncoder().encode(newValue), forKey: key) }
    }

    static func icon(_ name: String) -> String {
        switch name {
        case "Palpitations": return "heart.fill"
        case "Chest": return "cross.case"
        case "Twitch": return "bolt"
        default: return "ellipsis.circle"
        }
    }

    func log(_ name: String) {
        queue = queue + [Pending(name: name, at: Date(), hr: Monitor.shared.heartRate)]
        result = nil
        WKInterfaceDevice.current().play(.click)
        Uploader.shared.flush()   // the last minutes of heart rate and motion go up first
        Task {
            try? await Task.sleep(for: .seconds(2))
            await send()
        }
    }

    /// Sends what's waiting, oldest first; stops at the first that can't go now.
    func send() async {
        guard !sending else { return }
        sending = true
        defer { sending = false }
        var q = queue
        while let p = q.first {
            var body: [String: Any] = ["name": p.name, "at": Uploader.iso(p.at), "source": "watch"]
            if let hr = p.hr { body["live_hr"] = hr }
            do {
                let d = try await Uploader.shared.rpc("app_symptom_log", ["p": body])
                q.removeFirst()
                queue = q
                let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any]
                result = "Logged \(p.name)" + ((j?["text"] as? String).map { ": " + $0 } ?? "")
                WKInterfaceDevice.current().play(.success)
            } catch let e as Uploader.HTTPError where e.code == 400 {
                q.removeFirst()   // not a symptom button any more: dropping beats retrying forever
                queue = q
                result = "Not logged: \(e.body.prefix(100))"
            } catch {
                result = "Saved \(p.name): sends when online"
                WKInterfaceDevice.current().play(.retry)
                return
            }
        }
    }
}

struct SymptomView: View {
    @ObservedObject var log = SymptomLog.shared
    @State private var picked: String?

    var body: some View {
        List {
            if let n = picked {
                Section {
                    Text("ECG now: open the ECG app, finger on the Digital Crown for 30 s").font(.headline)
                    Text(log.result ?? "Logging \(n)…").font(.footnote).foregroundStyle(.secondary)
                }
            }
            Section {
                ForEach(SymptomLog.names, id: \.self) { n in
                    Button {
                        picked = n
                        log.log(n)
                    } label: {
                        Label(n, systemImage: SymptomLog.icon(n))
                    }
                }
            }
        }
        .navigationTitle("Symptom")
        .task { await log.send() }   // anything saved offline
    }
}
