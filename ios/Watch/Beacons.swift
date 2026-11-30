import CoreBluetooth
import Foundation

/// The home's beacons (2026-11-29): the Apple Watch can't advertise (no peripheral role on watchOS), so it listens
/// instead. Each Atom Lite proxy broadcasts the service below with manufacturer data 0xFFFF 'P' 'D' <its number>
/// (home_assistant/esphome/components/pdb_beacon); while the habit watch runs, a 4 s scan every minute notes how loud
/// each one is, and the minute row carries the median per beacon (applewatch.minute beacons) for the watch's room
/// (analysis/current.py watch_room).
@MainActor
final class Beacons: NSObject, ObservableObject {
    static let shared = Beacons()
    static let service = CBUUID(string: "8C3F6A52-1D7E-4B9A-9F0E-5A2C7D41B6E3")

    @Published private(set) var lastHeard: [Int: Int] = [:]   // beacon -> dBm, the last scan
    @Published private(set) var state = "off"

    private var central: CBCentralManager?
    private var heard: [Int: [Int]] = [:]
    private var scan: [Int: [Int]] = [:]
    private var task: Task<Void, Never>?

    func start() {
        if central == nil { central = CBCentralManager(delegate: self, queue: nil) }
        task?.cancel()
        task = Task { [weak self] in
            while !Task.isCancelled {
                self?.burst()
                try? await Task.sleep(for: .seconds(4))
                self?.endBurst()
                try? await Task.sleep(for: .seconds(56))
            }
        }
    }

    func stop() {
        task?.cancel()
        task = nil
        central?.stopScan()
        state = "off"
    }

    /// The minute's median dBm per beacon (string keys for the JSON), then cleared.
    func take() -> [String: Int] {
        var out: [String: Int] = [:]
        for (id, v) in heard where !v.isEmpty { out[String(id)] = v.sorted()[v.count / 2] }
        heard = [:]
        return out
    }

    private func burst() {
        guard let c = central, c.state == .poweredOn else { return }
        scan = [:]
        c.scanForPeripherals(withServices: [Self.service], options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    }

    private func endBurst() {
        central?.stopScan()
        lastHeard = scan.mapValues { $0.sorted()[$0.count / 2] }
        state = scan.isEmpty ? "none heard" : "\(scan.count) heard"
    }

    fileprivate func discovered(id: Int, rssi: Int) {
        scan[id, default: []].append(rssi)
        heard[id, default: []].append(rssi)
    }

    fileprivate func stateChanged(_ s: CBManagerState) {
        state = switch s {
        case .poweredOn: "on"
        case .unauthorized: "Bluetooth not allowed"
        case .poweredOff: "Bluetooth off"
        default: "unavailable"
        }
    }
}

extension Beacons: CBCentralManagerDelegate {
    nonisolated func centralManagerDidUpdateState(_ c: CBCentralManager) {
        let s = c.state
        Task { @MainActor in self.stateChanged(s) }
    }

    nonisolated func centralManager(_ c: CBCentralManager, didDiscover p: CBPeripheral, advertisementData: [String: Any],
                                    rssi: NSNumber) {
        // the beacon's id: its manufacturer data (FFFF 'P' 'D' id), else its name ("atom-lite-proxy" 1,
        // "atom-lite-proxy-N" N): only the first Atom's broadcast carried the data, the others' had the service only
        // (too long for one advertisement, 2026-11-30), so the watch heard none of them
        var id: Int?
        if let d = advertisementData[CBAdvertisementDataManufacturerDataKey] as? Data, d.count >= 5,
           d[d.startIndex] == 0xFF, d[d.startIndex + 1] == 0xFF, d[d.startIndex + 2] == 0x50, d[d.startIndex + 3] == 0x44 {
            id = Int(d[d.startIndex + 4])
        } else if let name = (advertisementData[CBAdvertisementDataLocalNameKey] as? String) ?? p.name,
                  name.hasPrefix("atom-lite-proxy") {
            id = name == "atom-lite-proxy" ? 1 : Int(name.split(separator: "-").last ?? "")
        }
        guard let id else { return }
        let r = rssi.intValue
        guard r < 0 else { return }   // 127: not available
        Task { @MainActor in self.discovered(id: id, rssi: r) }
    }
}
