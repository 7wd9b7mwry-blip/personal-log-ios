import CoreBluetooth
import SwiftUI
import UIKit

/// Find > Tagged items (feature request #148): where each tagged thing (the Minew tags on the controllers, the
/// Thermback, the massage gun..., and the AirPods) was last heard, by which of the home's Bluetooth proxies, and
/// when a tag last moved (app_find_items). Tapping one opens a search: the phone's own Bluetooth scan reads the tag's
/// signal live (warmer / colder, about once a second) and the proxies' readings refresh every 5 s (app_find_live).
struct FindItems: Decodable {
    struct Proxy: Decodable, Hashable {
        let proxy: String
        let area: String?
        let rssi: Double?
        let at: String?
    }
    struct Where: Decodable {
        let zone: String?
        let area: String?
        let proxy: String?
        let rssi: Double?
        @LossyOptionalArray var proxies: [Proxy]? = nil

        var place: String { zone ?? area ?? proxy ?? "somewhere at home" }
    }
    struct Item: Decodable, Identifiable, Hashable {
        let mac: String
        let name: String
        let kind: String?
        let last_heard: String?
        let last_moved: String?
        @LossyOptional var loc: Where? = nil

        enum CodingKeys: String, CodingKey { case mac, name, kind, last_heard, last_moved, loc = "where" }

        var id: String { mac }
        var isTag: Bool { kind != "airpods" }
        static func == (a: Item, b: Item) -> Bool { a.mac == b.mac }
        func hash(into h: inout Hasher) { h.combine(mac) }
    }
    @LossyOptionalArray var items: [Item]? = nil   // a malformed item is left out, not the list
    let error: String?
}

struct FindLive: Decodable {
    @LossyOptional var loc: FindItems.Where? = nil
    let error: String?

    enum CodingKeys: String, CodingKey { case loc = "where", error }
}

enum FindTime {
    static func parse(_ t: String?) -> Date? {
        guard let t else { return nil }
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: t) { return d }
        f.formatOptions = [.withInternetDateTime]
        return f.date(from: t)
    }

    /// "just now", "4 min ago", "3:05 PM", "Tue 3:05 PM"
    static func ago(_ t: String?) -> String {
        guard let d = parse(t) else { return "never" }
        let s = Date().timeIntervalSince(d)
        if s < 90 { return "just now" }
        if s < 3600 { return "\(Int(s / 60)) min ago" }
        let f = DateFormatter()
        f.dateFormat = Calendar.current.isDateInToday(d) ? "h:mm a" : "EEE h:mm a"
        return f.string(from: d)
    }
}

struct FindTagsCard: View {
    @EnvironmentObject var store: Store
    @State private var result: FindItems?
    @State private var failed: String?
    @State private var loading = false

    var body: some View {
        Card(title: "Tagged items", intro: "Where each tagged thing was last heard by the home's Bluetooth receivers. Tap one to search with a live signal readout.") {
            VStack(alignment: .leading, spacing: 10) {
                if loading && result == nil { ProgressView().frame(maxWidth: .infinity) }
                if let failed { Muted(text: failed) }
                if let e = result?.error { Muted(text: e) }
                ForEach(result?.items ?? []) { item in
                    NavigationLink(value: item) {
                        HStack(alignment: .top) {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(item.name).font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.text)
                                    .lineLimit(1)
                                Text(Self.line(item)).font(.system(size: 13)).foregroundStyle(Theme.muted)
                            }
                            Spacer()
                            Image(systemName: "chevron.right").font(.system(size: 12)).foregroundStyle(Theme.muted)
                                .padding(.top, 4)
                        }
                        .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .navigationDestination(for: FindItems.Item.self) { TagSearchView(item: $0) }
        .task { await load() }
    }

    static func line(_ i: FindItems.Item) -> String {
        guard i.last_heard != nil else {
            return i.isTag ? "Not heard in 30 days" : "Not heard in 30 days (heard only out of the case or with the lid open)"
        }
        var parts = [i.loc?.place ?? "heard, place unknown", "heard " + FindTime.ago(i.last_heard)]
        if let p = i.loc?.proxy, let r = i.loc?.rssi { parts.append("loudest \(p) \(Int(r)) dBm") }
        if i.isTag { parts.append(i.last_moved == nil ? "not moved in 14 days" : "moved " + FindTime.ago(i.last_moved)) }
        return parts.joined(separator: " · ")
    }

    private func load() async {
        loading = true
        defer { loading = false }
        do {
            let data = try await API(creds: store.creds).rpc("app_find_items")
            result = try JSONDecoder().decode(FindItems.self, from: data)
            failed = nil
        } catch {
            failed = "Couldn't load the tagged items: \(APIError.describe(error))"
        }
    }
}

/// One item's search: the phone's live signal (tags) and the proxies' readings (every 5 s while open).
struct TagSearchView: View {
    @EnvironmentObject var store: Store
    let item: FindItems.Item
    @StateObject private var scanner = PhoneTagScanner()
    @State private var live: FindItems.Where?
    @State private var liveError: String?

    var body: some View {
        ZStack {
            Theme.page.ignoresSafeArea()
            ScrollView {
                VStack(spacing: 14) {
                    if item.isTag {
                        phoneCard
                    } else {
                        Card(title: "Your phone") {
                            Muted(text: "iPhones can't read the AirPods' own Bluetooth status (iOS hides it from apps), so the search uses the home's receivers below. They hear the AirPods only out of the case or with the lid open: open the case, or play a sound from Find My.")
                        }
                    }
                    proxiesCard
                }
                .reportPage(pdf: nil)
            }
        }
        .navigationTitle(item.name)
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { if item.isTag { scanner.start(mac: item.mac) } }
        .onDisappear { scanner.stop() }
        .task { await poll() }
    }

    private var phoneCard: some View {
        Card(title: "Your phone's signal", intro: "Walk around slowly: the number rises (less negative) as you get closer. About -50 dBm or more is within a metre or two.") {
            VStack(alignment: .leading, spacing: 10) {
                if let r = scanner.smoothed {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text("\(Int(r.rounded()))").font(.system(size: 44, weight: .semibold)).foregroundStyle(Theme.text)
                        Text("dBm").font(.system(size: 15)).foregroundStyle(Theme.muted)
                        Spacer()
                        Text(scanner.trend.label).font(.system(size: 20, weight: .semibold))
                            .foregroundStyle(scanner.trend.color)
                    }
                    ProgressView(value: min(max((r + 100) / 60, 0), 1)).tint(scanner.trend.color)
                    Muted(text: scanner.heardAgo)
                } else {
                    HStack { ProgressView(); Muted(text: scanner.status) }
                }
            }
        }
    }

    private var proxiesCard: some View {
        Card(title: "The home's receivers", intro: "Which receivers hear it now (refreshed every 5 s; their readings reach the database 30-60 s late).") {
            VStack(alignment: .leading, spacing: 6) {
                if let e = liveError { Muted(text: e) }
                if let w = live, let ps = w.proxies, !ps.isEmpty {
                    Text("Likely: \(w.place)").font(.system(size: 15, weight: .medium)).foregroundStyle(Theme.text)
                    ForEach(ps.prefix(5), id: \.self) { p in
                        HStack {
                            Text(p.proxy + (p.area.map { " (\($0))" } ?? "")).font(.system(size: 14)).foregroundStyle(Theme.sub)
                            Spacer()
                            Text(p.rssi.map { "\(Int($0)) dBm" } ?? "").font(.system(size: 14).monospacedDigit())
                                .foregroundStyle(Theme.sub)
                        }
                    }
                } else if liveError == nil {
                    Muted(text: "No receiver has heard it in the last 2 minutes. Last heard: \(FindTagsCard.line(item)).")
                }
            }
        }
    }

    private func poll() async {
        while !Task.isCancelled {
            do {
                let data = try await API(creds: store.creds).rpc("app_find_live", json: ["p_mac": item.mac])
                let r = try JSONDecoder().decode(FindLive.self, from: data)
                live = r.loc
                liveError = r.error
            } catch {
                if !Task.isCancelled { liveError = "Couldn't reach the database: \(APIError.describe(error))" }
            }
            try? await Task.sleep(nanoseconds: 5_000_000_000)
        }
    }
}

/// The phone's own Bluetooth scan for one Minew tag: its accelerometer frames (service data FFE1, frame A1 03, the
/// tag's MAC reversed at the end) carry the MAC, so the tag is recognised even though iOS hides Bluetooth addresses.
/// Only while the search screen is open.
@MainActor
final class PhoneTagScanner: NSObject, ObservableObject {
    enum Trend {
        case warmer, colder, same, none
        var label: String {
            switch self {
            case .warmer: "Warmer"
            case .colder: "Colder"
            case .same: "Same"
            case .none: ""
            }
        }
        var color: Color {
            switch self {
            case .warmer: Theme.good
            case .colder: Color(red: 0.2, green: 0.4, blue: 0.8)
            default: Theme.muted
            }
        }
    }

    @Published private(set) var smoothed: Double?
    @Published private(set) var trend: Trend = .none
    @Published private(set) var status = "Listening for the tag…"
    @Published private(set) var lastHeard: Date?

    private var central: CBCentralManager?
    nonisolated(unsafe) private var mac: String?
    private var history: [(Date, Double)] = []
    private var ticker: Task<Void, Never>?
    private let haptic = UIImpactFeedbackGenerator(style: .light)

    var heardAgo: String {
        guard let t = lastHeard else { return "" }
        let s = Int(Date().timeIntervalSince(t))
        return s <= 2 ? "Heard just now" : "Last heard \(s) s ago: out of range or blocked?"
    }

    func start(mac: String) {
        self.mac = mac.uppercased()
        if central == nil { central = CBCentralManager(delegate: self, queue: nil) } else { scan() }
        ticker?.cancel()
        ticker = Task { [weak self] in   // keeps "heard N s ago" current when the tag goes quiet
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                self?.objectWillChange.send()
            }
        }
    }

    func stop() {
        central?.stopScan()
        ticker?.cancel()
        ticker = nil
    }

    private func scan() {
        guard let c = central, c.state == .poweredOn else { return }
        c.scanForPeripherals(withServices: [CBUUID(string: "FFE1")],
                             options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
        status = "Listening for the tag…"
    }

    fileprivate func stateChanged(_ s: CBManagerState) {
        switch s {
        case .poweredOn: scan()
        case .unauthorized: status = "Bluetooth isn't allowed for Log: Settings > Log > Bluetooth."
        case .poweredOff: status = "Bluetooth is off."
        default: status = "Bluetooth unavailable."
        }
    }

    /// One frame: an exponential average (single readings swing 5-10 dB), and the trend against 3 s ago with a 2 dB
    /// dead band; a light tap on the way to warmer.
    fileprivate func heard(rssi: Int) {
        let now = Date()
        lastHeard = now
        let s = smoothed.map { 0.75 * $0 + 0.25 * Double(rssi) } ?? Double(rssi)
        smoothed = s
        history.append((now, s))
        history.removeAll { now.timeIntervalSince($0.0) > 10 }
        if let past = history.last(where: { now.timeIntervalSince($0.0) >= 3 })?.1 {
            let next: Trend = s - past >= 2 ? .warmer : past - s >= 2 ? .colder : .same
            if next == .warmer && trend != .warmer { haptic.impactOccurred() }
            trend = next
        }
    }

    nonisolated static func macOf(_ d: Data) -> String? {
        let b = [UInt8](d)
        guard b.count >= 15, b[0] == 0xA1, b[1] == 0x03 else { return nil }
        return b[9..<15].reversed().map { String(format: "%02X", $0) }.joined(separator: ":")
    }
}

extension PhoneTagScanner: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ c: CBCentralManager) {
        let s = c.state
        Task { @MainActor in self.stateChanged(s) }
    }

    nonisolated func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData: [String: Any],
                                    rssi: NSNumber) {
        guard let want = mac, let sd = advertisementData[CBAdvertisementDataServiceDataKey] as? [CBUUID: Data],
              let frame = sd[CBUUID(string: "FFE1")], Self.macOf(frame) == want else { return }
        let r = rssi.intValue
        guard r < 0 else { return }   // 127: not available
        Task { @MainActor in self.heard(rssi: r) }
    }
}
