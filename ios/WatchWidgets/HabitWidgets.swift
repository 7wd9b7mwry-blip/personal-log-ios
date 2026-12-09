import SwiftUI
import WidgetKit

// The watch's complications and Smart Stack widgets (2026-12-01): what the watch app's time screen shows, on a real
// watch face. Today (rectangular: weather + room, the next chore or event, calories left + water), Next up
// (rectangular / inline), Water and Calories rings (circular / corner), Weather (circular / corner / inline). They read
// the face the watch app shares after each poll (SharedFace, a shared Keychain group); when it is over 10 min old
// they fetch it themselves (public.app_applewatch_face, with the login the app shares), so they keep up while the app
// isn't running. A timeline every 15 min (watchOS spaces reloads by its budget); the app also reloads them when what
// they show changes. Older than 2 h they show a dash, as the time screen does.

struct GlanceEntry: TimelineEntry {
    let date: Date
    let face: WatchFace?
    /// How much the Smart Stack should surface it now (GlanceRelevance; nil = no opinion)
    var relevance: TimelineEntryRelevance? = nil

    /// The face while fresh (2 h, as on the time screen)
    var fresh: WatchFace? {
        guard let f = face, let at = f.at, date.timeIntervalSince(at) < 7200 else { return nil }
        return f
    }
}

/// When each widget matters (Smart Stack ordering, 2026-12-01): Next up / Today in the 30 min before the next chore or
/// event (more as it nears); Calories in the usual meal hours with 300+ kcal left; Water when behind the day's pace
/// (the target spread over 8 AM - 10 PM) by 300+ ml. Otherwise a low score, so the stack keeps its own order.
enum GlanceRelevance {
    case none, next, calories, water

    func score(_ f: WatchFace?, at d: Date) -> TimelineEntryRelevance? {
        guard let f, let fAt = f.at, d.timeIntervalSince(fAt) < 7200 else { return nil }
        let cal = Calendar.current
        switch self {
        case .none:
            return nil
        case .next:
            guard let n = f.next else { return TimelineEntryRelevance(score: 1) }
            let due = Date(timeIntervalSince1970: n.at)
            let mins = due.timeIntervalSince(d) / 60
            if mins >= -5 && mins <= 30 {
                return TimelineEntryRelevance(score: Float(100 - max(0, mins) * 2), duration: max(60, due.timeIntervalSince(d) + 300))
            }
            return TimelineEntryRelevance(score: 1)
        case .calories:
            guard let k = f.kcal, let t = f.kcalTarget, t - k >= 300 else { return TimelineEntryRelevance(score: 1) }
            let h = cal.component(.hour, from: d)
            if (11..<14).contains(h) || (17..<21).contains(h) {
                let end = cal.date(bySettingHour: h < 14 ? 14 : 21, minute: 0, second: 0, of: d) ?? d.addingTimeInterval(3600)
                return TimelineEntryRelevance(score: 60, duration: end.timeIntervalSince(d))
            }
            return TimelineEntryRelevance(score: 1)
        case .water:
            guard let w = f.waterMl, let t = f.waterTarget, t > 0 else { return TimelineEntryRelevance(score: 1) }
            let start = cal.date(bySettingHour: 8, minute: 0, second: 0, of: d) ?? d
            let frac = min(1, max(0, d.timeIntervalSince(start) / (14 * 3600)))
            let behind = Double(t) * frac - Double(w)
            return behind >= 300 ? TimelineEntryRelevance(score: Float(min(80, 30 + behind / 50)), duration: 1800)
                                 : TimelineEntryRelevance(score: 1)
        }
    }
}

struct GlanceProvider: TimelineProvider {
    var relevance: GlanceRelevance = .none

    func placeholder(in context: Context) -> GlanceEntry { GlanceEntry(date: Date(), face: WatchFace.sample) }

    func getSnapshot(in context: Context, completion: @escaping (GlanceEntry) -> Void) {
        completion(GlanceEntry(date: Date(), face: SharedFace.load() ?? (context.isPreview ? WatchFace.sample : nil)))
    }

    // an entry now, one when the next item is due (its "in 5 min" becomes "now") and one when the face goes stale;
    // the next timeline in 15 min
    func getTimeline(in context: Context, completion: @escaping (Timeline<GlanceEntry>) -> Void) {
        Task {
            let now = Date()
            var face = SharedFace.load()
            if face?.at.map({ now.timeIntervalSince($0) > 600 }) ?? true, let f = await SharedFace.fetch() { face = f }
            var dates = [now]
            if let n = face?.next {
                let d = Date(timeIntervalSince1970: n.at)
                if d > now { dates.append(d) }
            }
            if let at = face?.at {
                let stale = at.addingTimeInterval(7200)
                if stale > now { dates.append(stale) }
            }
            let entries = dates.sorted().map { GlanceEntry(date: $0, face: face, relevance: relevance.score(face, at: $0)) }
            completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(900))))
        }
    }
}

extension WatchFace {
    static var sample: WatchFace {
        WatchFace(kcal: 1850, kcalTarget: 3364, waterMl: 1200, waterTarget: 2700, tempF: 41, weatherCode: 1,
                  weather: "Clear", isDay: true, room: "Living Room",
                  next: Next(kind: "chore", title: "Dry clothes", at: Date().addingTimeInterval(1500).timeIntervalSince1970),
                  at: Date())
    }
}

private func liters(_ ml: Int) -> String { String(format: "%.1f", Double(ml) / 1000) }
private func kilo(_ n: Int) -> String { n >= 1000 ? String(format: "%.1fk", Double(n) / 1000) : "\(n)" }

/// "now", "in 12 min" (live, no reload needed), "9:45 PM" or "tmrw 8:00 AM"
private func whenText(_ d: Date, now: Date) -> Text {
    if d <= now { return Text("now") }
    if d.timeIntervalSince(now) < 3600 { return Text("in ") + Text(d, style: .relative) }
    if Calendar.current.isDate(d, inSameDayAs: now) { return Text(d, style: .time) }
    return Text("tmrw ") + Text(d, style: .time)
}

private func nextSymbol(_ n: WatchFace.Next) -> String { n.kind == "event" ? "calendar" : "checklist" }

// MARK: - Next up (rectangular: also the Smart Stack; inline)

struct NextUpView: View {
    @Environment(\.widgetFamily) private var family
    let entry: GlanceEntry

    var body: some View {
        let f = entry.fresh
        Group {
            if family == .accessoryInline {
                if let n = f?.next {
                    Text(n.title) + Text(" · ") + whenText(Date(timeIntervalSince1970: n.at), now: entry.date)
                } else if let f, let w = f.waterMl {
                    Text("\(liters(w))" + (f.waterTarget.map { "/" + liters($0) } ?? "") + "L water")
                } else {
                    Text("Habits: no data")
                }
            } else {
                VStack(alignment: .leading, spacing: 0) {
                    if let n = f?.next {
                        HStack(spacing: 3) {
                            Image(systemName: nextSymbol(n))
                            Text(n.title).lineLimit(1)
                        }
                        .font(.headline)
                        .widgetAccentable()
                        whenText(Date(timeIntervalSince1970: n.at), now: entry.date)
                            .font(.caption)
                            .lineLimit(1)
                    } else {
                        Text(f == nil ? "No data yet" : "Nothing next").font(.headline)
                    }
                    HStack(spacing: 6) {
                        if let f, let k = f.kcal {
                            HStack(spacing: 1) {
                                Image(systemName: "flame.fill")
                                Text(kilo(k) + (f.kcalTarget.map { "/" + kilo($0) } ?? ""))
                            }
                        }
                        if let f, let w = f.waterMl {
                            HStack(spacing: 1) {
                                Image(systemName: "drop.fill")
                                Text(liters(w) + (f.waterTarget.map { "/" + liters($0) } ?? "") + "L")
                            }
                        }
                    }
                    .font(.caption2)
                    .lineLimit(1)
                    .minimumScaleFactor(0.6)
                    if let r = f?.room {
                        Text(r).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .containerBackground(.clear, for: .widget)
    }
}

struct NextUpWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "NextUp", provider: GlanceProvider(relevance: .next)) { NextUpView(entry: $0) }
            .configurationDisplayName("Next up")
            .description("The next chore or event, today's calories and water, and the room.")
            .supportedFamilies([.accessoryRectangular, .accessoryInline])
    }
}

// MARK: - Rings (circular / corner): water, calories

struct RingView: View {
    @Environment(\.widgetFamily) private var family
    let entry: GlanceEntry
    let symbol: String
    let tint: Color
    let value: (WatchFace) -> Int?
    let target: (WatchFace) -> Int?
    let label: (Int) -> String

    var body: some View {
        let f = entry.fresh
        let v = f.flatMap(value)
        let t = f.flatMap(target)
        Group {
            if family == .accessoryCorner {
                Image(systemName: symbol)
                    .font(.title3)
                    .foregroundStyle(tint)
                    .widgetLabel {
                        if let v, let t, t > 0 {
                            Gauge(value: Double(min(v, t)), in: 0...Double(t)) {
                                Text("")
                            } currentValueLabel: {
                                Text(label(v))
                            }
                            .tint(tint)
                        } else {
                            Text(v.map(label) ?? "–")
                        }
                    }
            } else if let v, let t, t > 0 {
                Gauge(value: Double(min(v, t)), in: 0...Double(t)) {
                    Image(systemName: symbol)
                } currentValueLabel: {
                    Text(label(v)).minimumScaleFactor(0.5)
                }
                .gaugeStyle(.accessoryCircularCapacity)
                .tint(tint)
            } else {
                VStack(spacing: 0) {
                    Image(systemName: symbol).foregroundStyle(tint)
                    Text(v.map(label) ?? "–").font(.caption2).minimumScaleFactor(0.5)
                }
            }
        }
        .containerBackground(.clear, for: .widget)
    }
}

struct WaterWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "Water", provider: GlanceProvider(relevance: .water)) { entry in
            RingView(entry: entry, symbol: "drop.fill", tint: .cyan, value: { $0.waterMl }, target: { $0.waterTarget },
                     label: { liters($0) })
        }
        .configurationDisplayName("Water")
        .description("Today's water (bottles and logs) against the target.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner])
    }
}

struct CaloriesWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "Calories", provider: GlanceProvider(relevance: .calories)) { entry in
            RingView(entry: entry, symbol: "flame.fill", tint: .orange, value: { $0.kcal }, target: { $0.kcalTarget },
                     label: { kilo($0) })
        }
        .configurationDisplayName("Calories")
        .description("Today's calories against the target.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner])
    }
}

// MARK: - Today (rectangular): the time screen's lines under the clock

struct TodayView: View {
    let entry: GlanceEntry

    var body: some View {
        let f = entry.fresh
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 3) {
                if let f, let t = f.tempF {
                    Image(systemName: f.weatherSymbol).symbolRenderingMode(.multicolor)
                    Text("\(t)°")
                }
                if let r = f?.room { Text(r).foregroundStyle(.secondary) }
                if f == nil { Text("No data yet") }
            }
            .font(.caption2)
            .lineLimit(1)
            if let n = f?.next {
                HStack(spacing: 2) {
                    Image(systemName: nextSymbol(n))
                    Text(n.title).lineLimit(1)
                }
                .font(.headline)
                .widgetAccentable()
                whenText(Date(timeIntervalSince1970: n.at), now: entry.date).font(.caption2).lineLimit(1)
            }
            HStack(spacing: 6) {
                if let f, let k = f.kcal {
                    HStack(spacing: 1) {
                        Image(systemName: "flame.fill").foregroundStyle(.orange)
                        if let t = f.kcalTarget { Text(t > k ? kilo(t - k) + " left" : "done") } else { Text(kilo(k)) }
                    }
                }
                if let f, let w = f.waterMl {
                    HStack(spacing: 1) {
                        Image(systemName: "drop.fill").foregroundStyle(.cyan)
                        Text(liters(w) + (f.waterTarget.map { "/" + liters($0) } ?? "") + "L")
                    }
                }
            }
            .font(.caption2)
            .lineLimit(1)
            .minimumScaleFactor(0.6)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .containerBackground(.clear, for: .widget)
    }
}

struct TodayWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "Today", provider: GlanceProvider(relevance: .next)) { TodayView(entry: $0) }
            .configurationDisplayName("Today")
            .description("As on the watch app's time screen: weather and room, the next chore or event, calories left and water.")
            .supportedFamilies([.accessoryRectangular])
    }
}

// MARK: - Weather (circular / corner / inline)

struct WeatherView: View {
    @Environment(\.widgetFamily) private var family
    let entry: GlanceEntry

    var body: some View {
        let f = entry.fresh
        let temp = f?.tempF.map { "\($0)°" } ?? "–"
        Group {
            switch family {
            case .accessoryInline:
                Text(temp + (f?.weather.map { " " + $0 } ?? ""))
            case .accessoryCorner:
                Image(systemName: f?.weatherSymbol ?? "thermometer.medium")
                    .font(.title3)
                    .symbolRenderingMode(.multicolor)
                    .widgetLabel { Text(temp + (f?.weather.map { " " + $0 } ?? "")) }
            default:
                VStack(spacing: 0) {
                    Image(systemName: f?.weatherSymbol ?? "thermometer.medium").symbolRenderingMode(.multicolor)
                    Text(temp).font(.caption).minimumScaleFactor(0.5)
                }
            }
        }
        .containerBackground(.clear, for: .widget)
    }
}

struct WeatherWidget: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: "Weather", provider: GlanceProvider()) { WeatherView(entry: $0) }
            .configurationDisplayName("Weather")
            .description("The weather now, as on the time screen.")
            .supportedFamilies([.accessoryCircular, .accessoryCorner, .accessoryInline])
    }
}

@main
struct HabitWidgets: WidgetBundle {
    var body: some Widget {
        TodayWidget()
        WeatherWidget()
        NextUpWidget()
        WaterWidget()
        CaloriesWidget()
        if #available(watchOS 26.0, *) {   // Controls (WatchWidgets/Controls.swift)
            WaterControl()
            BowelMovementControl()
            NotAHabitControl()
            StartHabitWatchControl()
            MedicationControl()
            SymptomControl()
        }
    }
}
