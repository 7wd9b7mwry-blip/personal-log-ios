import Foundation

// A port of the Pebble firmware's habit detector (PebbleOS custom branch, pebble/services/habit: habit_detect.c,
// habit_features.c, habit_negatives.c, habit_policy.c), kept integer for integer so both watches decide alike.
// Units as there: acceleration in mG, the direction gravity pulls (flat, screen up: z = -1000); rotation in 0.1 deg/s.
// Apple Watch axes on the left wrist, crown toward the hand, match the Pebble's: +x toward the hand, +y toward 12,
// +z out of the screen.

struct HVec: Codable, Equatable {
    var x: Int, y: Int, z: Int
    static let zero = HVec(x: 0, y: 0, z: 0)
    func axis(_ a: Int) -> Int { a == 0 ? x : (a == 1 ? y : z) }
}

enum HabitRegion: Int, Codable, CaseIterable {
    case none = 0, mouth, nose, face, hair
    var name: String { ["none", "mouth", "nose", "face", "hair"][rawValue] }
    var label: String { ["None", "Mouth (biting)", "Nose", "Face (picking)", "Hair"][rawValue] }
}

struct RegionProto: Codable, Equatable {
    var enabled = false
    var gravity = HVec.zero
    var cosMin = 1000   // x1000
}

struct HabitConfig: Codable, Equatable {
    var sampleHz = 25
    var regions: [RegionProto] = Array(repeating: RegionProto(), count: HabitRegion.allCases.count)
    var minDwellMs = 3000
    var releaseMs = 1500
    var minFineMg = 15
    var maxGrossMg = 450
    var minFineGyro = 150     // 0.1 dps
    var minGravityMg = 700
    var maxGravityMg = 1300
    var gyroRequired = true
    var gyroTauMs = 4000

    /// The Pebble's live settings (service.c, measured on the wearer's left wrist 2026-11-16) until calibrated here.
    static var pebbleDefaults: HabitConfig {
        var c = HabitConfig()
        c.regions[HabitRegion.mouth.rawValue] = RegionProto(enabled: true, gravity: HVec(x: -1000, y: 0, z: 0), cosMin: 643)
        c.regions[HabitRegion.face.rawValue] = RegionProto(enabled: true, gravity: HVec(x: -616, y: 212, z: 759), cosMin: 848)
        return c
    }
}

enum HabitEvent { case none, start, ongoing, end }

struct HabitEpisode {
    var region: HabitRegion
    var startMs: Int
    var durationMs: Int
    var confidence: Int
}

private let FX = 16
private let gravityTauMs = 400, noiseTauMs = 20, fineTauMs = 500, grossDecayTauMs = 1000, ongoingPeriodMs = 1000
let featHz = 10, featWindow = 30, featHop = 10

private func pdiv(_ tauMs: Int, _ hz: Int) -> Int { max(1, tauMs * hz / 1000) }
private func lp(_ y: Int, _ x: Int, _ n: Int) -> Int { y + (x - y) / n }

func isqrt(_ v: Int) -> Int {
    if v <= 0 { return 0 }
    var x = v, y = (x + 1) / 2
    while y < x { x = y; y = (x + v / x) / 2 }
    return x
}

final class HabitDetector {
    enum State { case idle, candidate, active }

    var cfg: HabitConfig
    var negatives: HabitNegatives?
    private(set) var state = State.idle
    private(set) var region = HabitRegion.none
    private var regionSinceMs = 0, lastMatchMs = 0, lastReportMs = 0
    private var confidenceSum = 0, confidenceN = 0
    private var grav = [0, 0, 0], fast = [0, 0, 0]
    private(set) var fine = 0, gross = 0, gyroFine = 0
    private var primed = false
    private(set) var haveGyro = false
    private var lastGyro = HVec.zero
    // the 10 Hz window
    private var binId = -1, binN = 0
    private var binAcc = [0, 0, 0], binGyro = [0, 0, 0]
    private var winAcc = Array(repeating: HVec.zero, count: featWindow)
    private var winGyro = Array(repeating: HVec.zero, count: featWindow)
    private var winHead = 0, winCount = 0, sinceScore = 0
    private(set) var features = Array(repeating: 0, count: HabitFeatures.count)
    private(set) var scored = false
    private var featuresFresh = false

    init(cfg: HabitConfig) { self.cfg = cfg }

    var gravity: HVec { HVec(x: grav[0] / FX, y: grav[1] / FX, z: grav[2] / FX) }
    var fineMg: Int { fine / FX }
    var grossMg: Int { gross / FX }
    var gyroFineDps10: Int { gyroFine / FX }

    private func cosX1000(_ p: HVec) -> Int {
        let ng = isqrt(grav[0] * grav[0] + grav[1] * grav[1] + grav[2] * grav[2])
        let np = isqrt(p.x * p.x + p.y * p.y + p.z * p.z)
        if ng == 0 || np == 0 { return -1000 }
        return (grav[0] * p.x + grav[1] * p.y + grav[2] * p.z) * 1000 / (ng * np)
    }

    private func match() -> (HabitRegion, Int) {
        var best = HabitRegion.none, bestMargin = 0, bestCos = -1000
        for r in HabitRegion.allCases where r != .none {
            let p = cfg.regions[r.rawValue]
            guard p.enabled else { continue }
            let c = cosX1000(p.gravity), margin = c - p.cosMin
            if margin >= 0 && (best == .none || margin > bestMargin) { best = r; bestMargin = margin; bestCos = c }
        }
        return (best, bestCos)
    }

    private var gravitySane: Bool {
        let g = isqrt(grav[0] * grav[0] + grav[1] * grav[1] + grav[2] * grav[2]) / FX
        return g >= cfg.minGravityMg && g <= cfg.maxGravityMg
    }

    var currentRegion: HabitRegion { gravitySane ? match().0 : .none }

    private func motionOK(needFine: Bool) -> Bool {
        if gross / FX > cfg.maxGrossMg { return false }
        if !needFine { return true }
        if cfg.gyroRequired && cfg.minFineGyro > 0 { return haveGyro && gyroFine / FX >= cfg.minFineGyro }
        if fine / FX >= cfg.minFineMg { return true }
        return haveGyro && cfg.minFineGyro > 0 && gyroFine / FX >= cfg.minFineGyro
    }

    private func confidence(_ r: HabitRegion, _ c: Int) -> Int {
        let cmin = cfg.regions[r.rawValue].cosMin
        var orient = cmin >= 1000 ? 100 : (c - cmin) * 100 / (1000 - cmin)
        orient = min(100, max(0, orient))
        var motion = cfg.minFineMg != 0 ? (fine / FX) * 50 / cfg.minFineMg : 100
        if haveGyro && cfg.minFineGyro != 0 { motion = max(motion, (gyroFine / FX) * 50 / cfg.minFineGyro) }
        motion = min(motion, 100)
        return (orient * 60 + motion * 40) / 100
    }

    private func windowPush(_ tMs: Int, _ a: HVec) {
        let id = tMs / (1000 / featHz)
        if binN > 0 && id != binId {
            winAcc[winHead] = HVec(x: binAcc[0] / binN, y: binAcc[1] / binN, z: binAcc[2] / binN)
            winGyro[winHead] = HVec(x: binGyro[0] / binN, y: binGyro[1] / binN, z: binGyro[2] / binN)
            winHead = (winHead + 1) % featWindow
            winCount = min(winCount + 1, featWindow)
            sinceScore += 1
            binAcc = [0, 0, 0]; binGyro = [0, 0, 0]; binN = 0
        }
        binId = id
        binAcc[0] += a.x; binAcc[1] += a.y; binAcc[2] += a.z
        binGyro[0] += lastGyro.x; binGyro[1] += lastGyro.y; binGyro[2] += lastGyro.z
        binN += 1
    }

    private func windowScore() {
        guard winCount >= featWindow, sinceScore >= featHop else { return }
        sinceScore = 0
        var acc = [HVec](), gyro = [HVec]()
        for i in 0..<featWindow {
            let j = (winHead + i) % featWindow
            acc.append(winAcc[j]); gyro.append(winGyro[j])
        }
        features = HabitFeatures.compute(acc: acc, gyro: haveGyro ? gyro : nil)
        scored = true
        featuresFresh = true
    }

    /// The window's features once per new window (for logging), else nil.
    func takeWindow() -> [Int]? {
        guard featuresFresh else { return nil }
        featuresFresh = false
        return features
    }

    /// Without a trained model on this watch: an episode may start unless the region has marked false alarms and this
    /// window looks like one of them.
    private var modelAllows: Bool {
        if let n = negatives, n.bias(region) > 0 {
            if !scored || n.matches(region, features) { return false }
        }
        return true
    }

    private func fill(_ tMs: Int) -> HabitEpisode {
        HabitEpisode(region: region, startMs: regionSinceMs, durationMs: tMs - regionSinceMs,
                     confidence: confidenceN > 0 ? confidenceSum / confidenceN : 0)
    }

    func feed(tMs: Int, accel: HVec, gyro: HVec?, vibrating: Bool) -> (HabitEvent, HabitEpisode?) {
        let hz = cfg.sampleHz
        let a = [accel.x * FX, accel.y * FX, accel.z * FX]
        if !primed { grav = a; fast = a; primed = true }
        if !vibrating {
            let ng = pdiv(gravityTauMs, hz), nn = pdiv(noiseTauMs, hz)
            var dyn = 0
            for i in 0..<3 {
                grav[i] = lp(grav[i], a[i], ng)
                fast[i] = lp(fast[i], a[i], nn)
                dyn += abs(fast[i] - grav[i])
            }
            fine = lp(fine, dyn, pdiv(fineTauMs, hz))
            let decayed = gross - gross / pdiv(grossDecayTauMs, hz)
            gross = max(dyn, decayed)
            if let g = gyro {
                lastGyro = g
                let gmag = (abs(g.x) + abs(g.y) + abs(g.z)) * FX
                gyroFine = lp(gyroFine, gmag, pdiv(cfg.gyroTauMs > 0 ? cfg.gyroTauMs : fineTauMs, hz))
                haveGyro = true
            }
        }
        var c = -1000
        var r = HabitRegion.none
        if gravitySane { (r, c) = match() }
        if !vibrating { windowPush(tMs, accel) }
        if r != .none || state != .idle { windowScore() } else { scored = false }

        switch state {
        case .idle:
            if r != .none && motionOK(needFine: true) {
                state = .candidate; region = r; regionSinceMs = tMs; lastMatchMs = tMs
                confidenceSum = confidence(r, c); confidenceN = 1
            }
            return (.none, nil)
        case .candidate:
            if r == region && motionOK(needFine: true) {
                lastMatchMs = tMs
                confidenceSum += confidence(r, c); confidenceN += 1
                if tMs - regionSinceMs >= cfg.minDwellMs && modelAllows {
                    state = .active; lastReportMs = tMs
                    return (.start, fill(tMs))
                }
            } else if r != .none && r != region && motionOK(needFine: true) {
                region = r; regionSinceMs = tMs; lastMatchMs = tMs
                confidenceSum = confidence(r, c); confidenceN = 1
            } else if tMs - lastMatchMs > cfg.releaseMs {
                state = .idle
            }
            return (.none, nil)
        case .active:
            if r != .none && motionOK(needFine: false) {
                lastMatchMs = tMs
                if r == region { confidenceSum += confidence(r, c); confidenceN += 1 }
            } else if tMs - lastMatchMs > cfg.releaseMs {
                state = .idle
                return (.end, fill(lastMatchMs))
            }
            if tMs - lastReportMs >= ongoingPeriodMs {
                lastReportMs = tMs
                return (.ongoing, fill(tMs))
            }
            return (.none, nil)
        }
    }

    /// Calibrate a region to where the forearm points now (a ~20 deg cone, as on the Pebble).
    func calibrate(_ r: HabitRegion, cosMin: Int = 940) {
        cfg.regions[r.rawValue] = RegionProto(enabled: true, gravity: gravity, cosMin: cosMin)
    }
}

enum HabitFeatures {
    static let count = 16
    static let names = ["hp_mag_mean", "hp_mag_std", "hp_mag_max", "slow_motion", "jerk", "gyro_mag_mean",
                        "gyro_mag_std", "gyro_mag_max", "gyro_hp_mean", "grav_turn", "grav_path", "hp_zcr",
                        "gyro_zcr", "repetition", "gyro_to_acc", "gravity_error"]
    private static let smooth = 3, edge = 4, pathStep = 2, lagMin = 2, lagMax = 6

    private static func mag(_ x: Int, _ y: Int, _ z: Int) -> Int { isqrt(x * x + y * y + z * z) }

    private static func turn(_ a: [Int], _ b: [Int]) -> Int {
        let na = isqrt(a[0] * a[0] + a[1] * a[1] + a[2] * a[2]), nb = isqrt(b[0] * b[0] + b[1] * b[1] + b[2] * b[2])
        if na == 0 || nb == 0 { return 0 }
        return 1000 - (a[0] * b[0] + a[1] * b[1] + a[2] * b[2]) * 1000 / (na * nb)
    }

    private static func sm(_ src: [HVec], _ i: Int, _ axis: Int) -> Int {
        var sum = 0, cnt = 0
        for k in -(smooth / 2)...(smooth / 2) {
            let j = i + k
            if j >= 0 && j < src.count { sum += src[j].axis(axis); cnt += 1 }
        }
        return sum / cnt
    }

    private static func std(_ x: [Int], _ mean: Int) -> Int {
        isqrt(x.reduce(0) { $0 + ($1 - mean) * ($1 - mean) } / x.count)
    }

    static func compute(acc: [HVec], gyro: [HVec]?) -> [Int] {
        var out = Array(repeating: 0, count: count)
        let n = acc.count
        guard n >= lagMax + 2, n <= featWindow else { return out }
        var hpMag = Array(repeating: 0, count: n)
        var hp = Array(repeating: Array(repeating: 0, count: n), count: 3)
        var lpPrev = [0, 0, 0]
        var sumHp = 0, slow = 0, jerk = 0, amag = 0, hpMax = 0
        for i in 0..<n {
            var l = [0, 0, 0]
            for a in 0..<3 {
                l[a] = sm(acc, i, a)
                hp[a][i] = acc[i].axis(a) - l[a]
                if i > 0 {
                    slow += abs(l[a] - lpPrev[a]) * 10
                    jerk += abs(acc[i].axis(a) - acc[i - 1].axis(a))
                }
                lpPrev[a] = l[a]
            }
            hpMag[i] = mag(hp[0][i], hp[1][i], hp[2][i])
            sumHp += hpMag[i]
            hpMax = max(hpMax, hpMag[i])
            amag += mag(acc[i].x, acc[i].y, acc[i].z)
        }
        let hpMean = sumHp / n
        out[0] = hpMean
        out[1] = std(hpMag, hpMean)
        out[2] = hpMax
        out[3] = slow / (n - 1)
        out[4] = jerk / (n - 1)
        out[15] = abs(amag / n - 1000)
        var first = [0, 0, 0], last = [0, 0, 0]
        for i in 0..<edge {
            for a in 0..<3 { first[a] += acc[i].axis(a); last[a] += acc[n - edge + i].axis(a) }
        }
        out[9] = turn(first, last)
        var path = 0
        var i = pathStep
        while i < n {
            path += turn((0..<3).map { sm(acc, i - pathStep, $0) }, (0..<3).map { sm(acc, i, $0) })
            i += pathStep
        }
        out[10] = path
        var zcr = 0
        for a in 0..<3 { for i in 1..<n where (hp[a][i - 1] < 0) != (hp[a][i] < 0) { zcr += 1 } }
        out[11] = zcr
        var v = 0
        for i in 0..<n { v += (hpMag[i] - hpMean) * (hpMag[i] - hpMean) }
        var rep = 0
        if v > 0 {
            for lag in lagMin...lagMax {
                var c = 0
                for i in lag..<n { c += (hpMag[i] - hpMean) * (hpMag[i - lag] - hpMean) }
                rep = max(rep, c * 1000 * n / (v * (n - lag)))
            }
        }
        out[13] = rep
        guard let gyro else { return out }
        var gMag = Array(repeating: 0, count: n)
        var gsum = 0, ghp = 0, gmax = 0
        var gmeanAxis = [0, 0, 0]
        for i in 0..<n {
            gMag[i] = mag(gyro[i].x, gyro[i].y, gyro[i].z)
            gsum += gMag[i]
            gmax = max(gmax, gMag[i])
            for a in 0..<3 {
                ghp += abs(gyro[i].axis(a) - sm(gyro, i, a))
                gmeanAxis[a] += gyro[i].axis(a)
            }
        }
        let gmean = gsum / n
        out[5] = gmean
        out[6] = std(gMag, gmean)
        out[7] = gmax
        out[8] = ghp / n
        var gz = 0
        for a in 0..<3 {
            let m = gmeanAxis[a] / n
            for i in 1..<n where (gyro[i - 1].axis(a) < m) != (gyro[i].axis(a) < m) { gz += 1 }
        }
        out[12] = gz
        out[14] = out[8] * 1000 / (hpMean + 1)
        return out
    }
}

/// False alarms the wearer marked: a later window of the same region this close to one doesn't start an episode.
struct HabitNegatives: Codable {
    static let maxN = 8, matchPct = 15, biasStep = 64, biasMax = 512
    var region: [Int] = []
    var feat: [[Int]] = []
    var biasBy = Array(repeating: 0, count: HabitRegion.allCases.count)

    private static func sat(_ v: Int) -> Int { min(Int(Int16.max), max(Int(Int16.min), v)) }

    mutating func add(_ r: HabitRegion, _ f: [Int]) {
        guard r != .none else { return }
        region.append(r.rawValue)
        feat.append(f.map(Self.sat))
        if region.count > Self.maxN { region.removeFirst(); feat.removeFirst() }
        biasBy[r.rawValue] = min(Self.biasMax, biasBy[r.rawValue] + Self.biasStep)
    }

    func matches(_ r: HabitRegion, _ f: [Int]) -> Bool {
        for (i, reg) in region.enumerated() where reg == r.rawValue {
            var dist = 0, size = 0
            for k in 0..<HabitFeatures.count {
                let x = Self.sat(f[k])
                dist += abs(x - feat[i][k])
                size += abs(x) + abs(feat[i][k])
            }
            if size > 0 && dist * 100 < size * Self.matchPct { return true }
        }
        return false
    }

    func bias(_ r: HabitRegion) -> Int { r == .none ? 0 : biasBy[r.rawValue] }
}

/// The Pebble's escalation: a first alert at the start, then a stronger one every 4 s while it goes on, for 45 s.
struct HabitResponse {
    var escalateAfterMs = 4000, maxAlertMs = 45000
    var enabled = true
    private(set) var level = 0
    private var lastAlertMs = 0, episodeStartMs = 0

    /// The alert level (1-3) to play now, or nil.
    mutating func on(_ e: HabitEvent, tMs: Int, episode: HabitEpisode?) -> Int? {
        switch e {
        case .start:
            level = 0
            episodeStartMs = episode?.startMs ?? tMs
            return enabled ? alert(tMs) : nil
        case .ongoing:
            guard enabled, level > 0, tMs - episodeStartMs <= maxAlertMs else { return nil }
            return tMs - lastAlertMs >= escalateAfterMs ? alert(tMs) : nil
        case .end:
            level = 0
            return nil
        case .none:
            return nil
        }
    }

    private mutating func alert(_ tMs: Int) -> Int {
        level = min(3, level + 1)
        lastAlertMs = tMs
        return level
    }
}
