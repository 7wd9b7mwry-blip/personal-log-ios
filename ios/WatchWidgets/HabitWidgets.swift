import SwiftUI
import WidgetKit

// The watch's complications and Smart Stack widgets (2026-12-01): the next chore or calendar event, today's water and
// calories against their targets, and the room. They show what the watch app last got from its poll
// (public.app_applewatch_poll's face), shared through the App Group (SharedFace); no network of their own. The app
// reloads them when what they show changes (or hourly); older than 2 h they show a dash, as the time screen does.

struct GlanceEntry: TimelineEntry {
    let date: Date
    let face: WatchFace?

    /// The face while fresh (2 h, as on the time screen)
    var fresh: WatchFace? {
        guard let f = face, let at = f.at, date.timeIntervalSince(at) < 7200 else { return nil }
        return f
    }
}

struct GlanceProvider: TimelineProvider {
    func placeholder(in context: Context) -> GlanceEntry { GlanceEntry(date: Date(), face: WatchFace.sample) }

    func getSnapshot(in context: Context, completion: @escaping (GlanceEntry) -> Void) {
        completion(GlanceEntry(date: Date(), face: SharedFace.load() ?? (context.isPreview ? WatchFace.sample : nil)))
    }

    // an entry now, one when the next item is due (its "in 5 min" becomes "now") and one when the face goes stale
    func getTimeline(in context: Context, completion: @escaping (Timeline<GlanceEntry>) -> Void) {
        let now = Date()
        let face = SharedFace.load()
        var dates = [now]
        if let n = face?.next {
            let d = Date(timeIntervalSince1970: n.at)
            if d > now { dates.append(d) }
        }
        if let at = face?.at {
            let stale = at.addingTimeInterval(7200)
            if stale > now { dates.append(stale) }
        }
        let entries = dates.sorted().map { GlanceEntry(date: $0, face: face) }
        completion(Timeline(entries: entries, policy: .after(now.addingTimeInterval(1800))))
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
        StaticConfiguration(kind: "NextUp", provider: GlanceProvider()) { NextUpView(entry: $0) }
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
        StaticConfiguration(kind: "Water", provider: GlanceProvider()) { entry in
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
        StaticConfiguration(kind: "Calories", provider: GlanceProvider()) { entry in
            RingView(entry: entry, symbol: "flame.fill", tint: .orange, value: { $0.kcal }, target: { $0.kcalTarget },
                     label: { kilo($0) })
        }
        .configurationDisplayName("Calories")
        .description("Today's calories against the target.")
        .supportedFamilies([.accessoryCircular, .accessoryCorner])
    }
}

@main
struct HabitWidgets: WidgetBundle {
    var body: some Widget {
        NextUpWidget()
        WaterWidget()
        CaloriesWidget()
    }
}
