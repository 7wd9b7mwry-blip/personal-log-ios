import Combine
import SwiftUI

/// Undo for deletes (2026-12-06, "never delete without a way back"): every app delete of a food / meal, a logged event
/// (dose times, History, Day replay), a Hevy draft, a chore measurement, an idea, a dose added by mistake, a urine
/// reading (with its photo), a recipe, a food price or a supplement reason is kept on the server
/// (analysis.app_deleted, 60 days) and its RPC returns an `undo` id. The delete happens at once (no confirmation),
/// a toast offers Undo for 6 s, and each area's screen lists its recent deletes with Restore
/// (public.app_deleted_list / public.app_restore_deleted).
struct UndoOffer: Identifiable, Equatable {
    var ids: [Int]       // analysis.app_deleted ids (a session's start and stop: two, undone together)
    let label: String    // "Deleted Whole Milk"
    var at = Date()
    var id: Int { ids.first ?? 0 }
}

/// One deleted item (public.app_deleted_list).
struct DeletedItem: Decodable, Identifiable {
    let id: Int
    let kind: String
    let ref: String?
    let label: String
    let area: String?
    let key: String?     // what it belonged to (a supplement reason's supplement), when there is one
    let at: Date?
    let deleted_at: Date
}

extension Store {
    /// After a delete RPC: offer Undo when the server kept it (`undo` in the reply).
    func offerUndo(_ data: Data?, fallback: String) {
        guard let data, let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any],
              let id = (j["undo"] as? NSNumber)?.intValue else { return }
        let label = (j["label"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? fallback
        if var u = undo, Date().timeIntervalSince(u.at) < 3 {   // part of one delete (a session's two ends)
            u.ids.append(id)
            undo = u
        } else {
            undo = UndoOffer(ids: [id], label: "Deleted " + label)
        }
        deletedChange += 1
    }

    /// Put a delete back (public.app_restore_deleted); nil when restored, else the error in words.
    func restoreDeleted(_ id: Int) async -> String? {
        do {
            _ = try await API(creds: creds).rpc("app_restore_deleted", json: ["p_id": id])
            deletedChange += 1
            await loadFoodDay()
            await refresh()
            return nil
        } catch {
            return APIError.describe(error)
        }
    }

    /// The recent deletes of one area (food | event | training | chores | ideas), newest first.
    func deletedItems(area: String) async throws -> [DeletedItem] {
        let data = try await API(creds: creds).rpc("app_deleted_list", json: ["p_area": area])
        return try Lenient.array(DeletedItem.self, from: data, decoder: Self.isoDecoder)
    }
}

/// The Undo toast at the bottom of the screen (attached once at the root, and on sheets that delete).
struct UndoToast: View {
    @EnvironmentObject var store: Store
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        if let u = store.undo {
            HStack(spacing: 12) {
                Text(error ?? u.label).lineLimit(2).font(.subheadline)
                    .foregroundStyle(error == nil ? Color.white : Color.yellow)
                Spacer(minLength: 8)
                Button {
                    Task {
                        busy = true
                        for id in u.ids.reversed() {
                            if let e = await store.restoreDeleted(id) { error = e; break }
                        }
                        if error == nil { store.undo = nil }
                        busy = false
                        if error == nil {
                            UINotificationFeedbackGenerator().notificationOccurred(.success)
                        } else {   // the reason stays readable, then the toast goes (Recently deleted still has it)
                            try? await Task.sleep(nanoseconds: 5_000_000_000)
                            if store.undo?.id == u.id { store.undo = nil }
                        }
                    }
                } label: {
                    if busy { ProgressView().tint(.white) } else { Text("Undo").bold() }
                }
                .foregroundStyle(.yellow)
                .disabled(busy)
            }
            .padding(.horizontal, 16).padding(.vertical, 12)
            .background(Color.black.opacity(0.85), in: RoundedRectangle(cornerRadius: 12))
            .padding(.horizontal, 16).padding(.bottom, 60)
            .transition(.move(edge: .bottom).combined(with: .opacity))
            .task(id: u.id) {
                error = nil
                try? await Task.sleep(nanoseconds: 6_000_000_000)
                if store.undo?.id == u.id && !busy { withAnimation { store.undo = nil } }
            }
        }
    }
}

extension View {
    /// Shows the Undo toast over this view (the root has it; add it to a sheet whose deletes keep it open).
    @MainActor func undoToast() -> some View {
        overlay(alignment: .bottom) { UndoToast().environmentObject(Store.shared) }
    }
}

/// The recent deletes per area, shared: the screen loads its area (`.loadsRecentlyDeleted`), the section shows it. (A
/// section with no rows never appears, so it can't load itself.)
@MainActor
final class DeletedList: ObservableObject {
    static let shared = DeletedList()
    @Published var items: [String: [DeletedItem]] = [:]
    @Published var errors: [String: String] = [:]

    func load(_ area: String) async {
        do {
            items[area] = try await Store.shared.deletedItems(area: area)
            errors[area] = nil
        } catch {
            errors[area] = APIError.describe(error)
        }
    }
}

extension View {
    /// Loads this screen's "Recently deleted" (and again after each delete / restore).
    @MainActor func loadsRecentlyDeleted(_ area: String) -> some View {
        task { await DeletedList.shared.load(area) }
            .onReceive(Store.shared.$deletedChange.dropFirst()) { _ in Task { await DeletedList.shared.load(area) } }
    }
}

/// "Recently deleted" for one area: each delete kept (60 days) with Restore. `include` narrows it (e.g. the dose
/// screen shows only its own items' events). Hidden when there is nothing; the screen adds `.loadsRecentlyDeleted`.
struct RecentlyDeletedSection: View {
    @EnvironmentObject var store: Store
    @ObservedObject private var list = DeletedList.shared
    let area: String
    var include: ((DeletedItem) -> Bool)? = nil
    var limit = 10
    @State private var error: String?
    @State private var restoring: Int?

    private var shown: [DeletedItem] { Array((list.items[area] ?? []).filter { include?($0) ?? true }.prefix(limit)) }

    var body: some View {
        if !shown.isEmpty || error != nil {
            Section {
                ForEach(shown) { d in
                    HStack {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(d.label).lineLimit(2)
                            Text(subtitle(d)).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if restoring == d.id {
                            ProgressView()
                        } else {
                            Button("Restore") {
                                Task {
                                    restoring = d.id
                                    error = await store.restoreDeleted(d.id)   // bumps deletedChange: the list reloads
                                    restoring = nil
                                }
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }
                if let error { Text(error).font(.footnote).foregroundStyle(.red) }
            } header: {
                Text("Recently deleted")
            } footer: {
                Text("Kept 60 days. Restore puts it back with what it fed (day totals, metrics).")
            }
        }
    }

    private func subtitle(_ d: DeletedItem) -> String {
        var s = ""
        if let at = d.at { s = at.formatted(date: .abbreviated, time: .shortened) + " · " }
        return s + "deleted " + d.deleted_at.formatted(.relative(presentation: .named))
    }
}
