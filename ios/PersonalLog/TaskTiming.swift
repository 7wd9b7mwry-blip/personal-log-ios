import Foundation
import QuartzCore

/// Timing shared by the weekly behavior tasks (BehaviorTaskView.swift) and the games: the phone's offset to the
/// database clock and a seeded random generator.
///
/// Clocks: stimulus onsets (CADisplayLink.targetTimestamp), touch-downs (UITouch.timestamp) and CACurrentMediaTime()
/// share the phone's monotonic clock (seconds since boot), so reaction times are exact up to the frame / touch scan.
/// To the database clock: media time + (wall - media, sampled back to back) + (database - wall, the fastest of a few
/// public.app_eeg_clock round trips; error <= half that round trip, constant within a session).
struct DBClock {
    var offset: Double = 0          // database - wall clock, s
    var rtt: Double = 9             // that measurement's round trip, s
    var mediaToWall: Double = 0     // wall - media, s

    /// database epoch seconds for a media time
    func epoch(_ media: CFTimeInterval) -> Double { media + mediaToWall + offset }

    static func sampleMediaToWall() -> Double {
        var best = 0.0
        var spread = Double.infinity
        for _ in 0..<5 {
            let a = CACurrentMediaTime()
            let w = Date().timeIntervalSince1970
            let b = CACurrentMediaTime()
            if b - a < spread {
                spread = b - a
                best = w - (a + b) / 2
            }
        }
        return best
    }

    /// The fastest of n round trips to public.app_eeg_clock; nil when none answered.
    static func measure(_ api: API, n: Int = 8) async -> DBClock? {
        var best: DBClock?
        for _ in 0..<n {
            let t0 = Date().timeIntervalSince1970
            guard let d = try? await api.rpc("app_eeg_clock"),
                  let srv = (try? JSONSerialization.jsonObject(with: d, options: .fragmentsAllowed)) as? NSNumber else { continue }
            let t1 = Date().timeIntervalSince1970
            let rtt = t1 - t0
            if best == nil || rtt < best!.rtt {
                best = DBClock(offset: srv.doubleValue - (t0 + t1) / 2, rtt: rtt, mediaToWall: sampleMediaToWall())
            }
        }
        return best
    }
}

/// SplitMix64: the same sequence for the same seed (the seed is logged with every session).
struct SeededRNG: RandomNumberGenerator {
    var state: UInt64

    init(seed: UInt64) { state = seed &+ 0x9E3779B97F4A7C15 }

    mutating func next() -> UInt64 {
        state = state &+ 0x9E3779B97F4A7C15
        var z = state
        z = (z ^ (z >> 30)) &* 0xBF58476D1CE4E5B9
        z = (z ^ (z >> 27)) &* 0x94D049BB133111EB
        return z ^ (z >> 31)
    }

    mutating func uniform(_ lo: Double, _ hi: Double) -> Double {
        lo + (hi - lo) * Double(next() >> 11) / Double(1 << 53)
    }

    mutating func coin() -> Bool { next() & 1 == 1 }
}

enum TaskMath {
    /// value at fraction p (0-1) of the sorted values (linear interpolation)
    static func percentile(_ xs: [Double], _ p: Double) -> Double? {
        if xs.isEmpty { return nil }
        let s = xs.sorted()
        let pos = p * Double(s.count - 1)
        let lo = Int(pos.rounded(.down))
        let hi = min(lo + 1, s.count - 1)
        let f = pos - Double(lo)
        return s[lo] * (1 - f) + s[hi] * f
    }

    /// true / false list with `rare` trues among `rare + common`, none in the first `clear`, at most `maxRun` in a row
    static func sequence(rare: Int, common: Int, clear: Int, maxRun: Int, rng: inout SeededRNG) -> [Bool] {
        var out: [Bool] = []
        for _ in 0..<200 {
            var s = [Bool](repeating: true, count: rare) + [Bool](repeating: false, count: common)
            s.shuffle(using: &rng)
            if s.prefix(clear).contains(true) { continue }
            var run = 0
            var ok = true
            for v in s {
                run = v ? run + 1 : 0
                if run > maxRun { ok = false; break }
            }
            out = s
            if ok { return s }
        }
        return out
    }
}
