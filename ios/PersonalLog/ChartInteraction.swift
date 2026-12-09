import Charts
import SwiftUI

// Interactive charts, shared by every chart screen (MetricView's scrub was the first):
// - scrub to read: a finger on the chart shows a rule and a callout (when, each series' value with its unit), snapped to
//   the nearest point, with a selection tick when the snapped point changes (.chartXSelection + ScrubRule + .sensoryFeedback);
// - time ranges: charts over more than two weeks get a 1W / 1M / 3M / 1Y / All menu (never a segmented control), and a
//   shorter range scrolls sideways; a pinch steps the range in or out (ChartWindow, ChartSpanMenu);
// - full screen: ChartBox puts an expand button over a chart and opens the same chart full screen (with a sideways
//   button, as the app is portrait-only);
// - tap through: PickedDayLink opens the read day's replay, where a chart's x is a day.
// Small inline sparklines inside tappable rows stay plain so the row's tap still works.

/// One line of a scrub callout: the series, its value with the unit, and its color.
struct ScrubLine {
    let name: String
    let value: String
    var color: Color = Theme.accent
}

/// The callout over a scrubbed chart: when (or the x value), then one line per series.
struct ScrubTip: View {
    let title: String
    let lines: [ScrubLine]

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            if !title.isEmpty { Text(title).font(.system(size: 11)).foregroundStyle(Theme.muted) }
            ForEach(Array(lines.enumerated()), id: \.offset) { _, l in
                HStack(spacing: 5) {
                    Circle().fill(l.color).frame(width: 6, height: 6)
                    if !l.name.isEmpty { Text(l.name).font(.system(size: 11)).foregroundStyle(Theme.sub) }
                    Text(l.value).font(.system(size: 13, weight: .semibold).monospacedDigit()).foregroundStyle(Theme.text)
                }
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 4)
        .background(Theme.card, in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).stroke(Theme.line))
        .shadow(color: .black.opacity(0.08), radius: 2, y: 1)
    }
}

/// The scrub mark: a vertical rule at the snapped x with the callout, kept inside the chart.
struct ScrubRule<X: Plottable>: ChartContent {
    let x: X
    let title: String
    let lines: [ScrubLine]

    var body: some ChartContent {
        RuleMark(x: .value("Selected", x))
            .foregroundStyle(Theme.muted.opacity(0.55))
            .lineStyle(StrokeStyle(lineWidth: 1))
            .annotation(position: .top, spacing: 0, overflowResolution: .init(x: .fit(to: .chart), y: .fit(to: .chart))) {
                ScrubTip(title: title, lines: lines)
            }
    }
}

enum Scrub {
    /// The item nearest a selected date (nil without a selection).
    static func nearest<T>(_ items: [T], at x: Date?, by key: (T) -> Date) -> T? {
        guard let x else { return nil }
        return items.min { a, b in abs(key(a).timeIntervalSince(x)) < abs(key(b).timeIntervalSince(x)) }
    }

    /// The item nearest a selected number (nil without a selection).
    static func nearestX<T>(_ items: [T], at x: Double?, by key: (T) -> Double) -> T? {
        guard let x else { return nil }
        return items.min { a, b in abs(key(a) - x) < abs(key(b) - x) }
    }

    /// Another series' item at the snapped date: the nearest one within `within` seconds (nil when none is that close).
    static func at<T>(_ items: [T], _ x: Date, within: TimeInterval, by key: (T) -> Date) -> T? {
        guard let n = nearest(items, at: x, by: key), abs(key(n).timeIntervalSince(x)) <= within else { return nil }
        return n
    }

    /// "Wed, Dec 3" for a local day.
    static func day(_ d: Date) -> String { d.formatted(.dateTime.weekday(.abbreviated).month(.abbreviated).day()) }

    /// "Wed, Dec 3" for the report's day values (UTC-midnight dates: local formatting showed the day before in the US).
    static func utcDay(_ d: Date) -> String { utcFormatter.string(from: d) }

    /// "9:45 PM"
    static func time(_ d: Date) -> String { d.formatted(date: .omitted, time: .shortened) }

    /// "Dec 3, 9:45 PM"
    static func dayTime(_ d: Date) -> String { d.formatted(.dateTime.month(.abbreviated).day().hour().minute()) }

    /// A UTC-midnight day value -> the same calendar day at local midnight (what DayReplayView takes).
    static func localDay(utc d: Date) -> Date { LogDay.date(DayParse.f.string(from: d)) }

    private static let utcFormatter: DateFormatter = {
        let f = DateFormatter()
        f.timeZone = TimeZone(identifier: "UTC")
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "EEE, MMM d"
        return f
    }()
}

// MARK: - Time ranges

/// A chart's visible span. All = the whole series (the chart as it always was); shorter spans scroll sideways.
enum ChartSpan: String, CaseIterable, Identifiable {
    case week = "1W", month = "1M", quarter = "3M", fourMonths = "4M", year = "1Y", all = "All"

    /// The usual menu (4M is for screens whose chart was 120 days).
    static let standard: [ChartSpan] = [.week, .month, .quarter, .year, .all]

    var id: String { rawValue }

    var days: Double? {
        switch self {
        case .week: return 7
        case .month: return 30
        case .quarter: return 91
        case .fourMonths: return 120
        case .year: return 365
        case .all: return nil
        }
    }

    var title: String {
        switch self {
        case .week: return "1 week"
        case .month: return "1 month"
        case .quarter: return "3 months"
        case .fourMonths: return "4 months"
        case .year: return "1 year"
        case .all: return "All"
        }
    }

    /// The spans worth offering for a series over these dates: each shorter than the data, then All; none when the data
    /// covers two weeks or less (nothing to scroll).
    static func options(_ dates: [Date], from: [ChartSpan] = ChartSpan.standard) -> [ChartSpan] {
        guard let a = dates.min(), let b = dates.max() else { return [] }
        let span = b.timeIntervalSince(a) / 86400
        guard span > 14 else { return [] }
        return from.filter { c in c.days.map { $0 < span } ?? true }
    }

    /// The span in effect: the chosen one when offered, else All (what ChartWindow shows).
    func shown(_ options: [ChartSpan]) -> ChartSpan { options.contains(self) ? self : .all }
}

/// The range menu: a small capsule button with the span's short name (a menu, not a segmented control).
struct ChartSpanMenu: View {
    @Binding var span: ChartSpan
    let options: [ChartSpan]

    var body: some View {
        Menu {
            Picker("Range", selection: $span) {
                ForEach(options) { o in Text(o.title).tag(o) }
            }
        } label: {
            HStack(spacing: 3) {
                Text(span.shown(options).rawValue).font(.system(size: 12, weight: .semibold).monospacedDigit())
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .semibold))
            }
            .foregroundStyle(Theme.accent)
            .padding(.horizontal, 8).padding(.vertical, 4)
            .background(Theme.infoBg, in: Capsule())
        }
        .accessibilityLabel("Chart range, \(span.shown(options).title)")
    }
}

/// A date-x chart's window: a span shorter than All scrolls sideways, starting at the newest data; a pinch steps the
/// span in (spread) or out (pinch). No options (two weeks of data or less): the chart as is.
struct ChartWindow: ViewModifier {
    @Binding var span: ChartSpan
    let options: [ChartSpan]
    let last: Date?

    @ViewBuilder
    func body(content: Content) -> some View {
        if options.isEmpty {
            content
        } else if let d = span.days, let last, options.contains(span) {
            content
                .chartScrollableAxes(.horizontal)
                .chartXVisibleDomain(length: d * 86400)
                .chartScrollPosition(initialX: last.addingTimeInterval(-d * 86400))
                .id(span)
                .simultaneousGesture(pinch)
        } else {
            content.simultaneousGesture(pinch)
        }
    }

    private var pinch: some Gesture {
        MagnifyGesture().onEnded { v in
            guard let i = options.firstIndex(of: span) else { return }
            if v.magnification > 1.25, i > 0 {
                span = options[i - 1]
            } else if v.magnification < 0.8, i < options.count - 1 {
                span = options[i + 1]
            }
        }
    }
}

extension View {
    /// See ChartWindow.
    func chartWindow(_ span: Binding<ChartSpan>, options: [ChartSpan], last: Date?) -> some View {
        modifier(ChartWindow(span: span, options: options, last: last))
    }
}

// MARK: - Full screen

/// A chart with an expand button (and the range menu when given) above it; the button opens the same chart full
/// screen. The content gets `true` when full screen: give it no fixed height there (`.frame(height: big ? nil : 170)`).
struct ChartBox<Content: View>: View {
    let title: String
    let span: Binding<ChartSpan>?
    let options: [ChartSpan]
    let content: (Bool) -> Content
    @State private var open = false

    init(_ title: String, span: Binding<ChartSpan>? = nil, options: [ChartSpan] = [],
         @ViewBuilder content: @escaping (Bool) -> Content) {
        self.title = title
        self.span = span
        self.options = options
        self.content = content
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 8) {
                Spacer(minLength: 0)
                if let span, options.count > 1 { ChartSpanMenu(span: span, options: options) }
                Button { open = true } label: {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(Theme.muted)
                        .padding(6)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.borderless)
                .accessibilityLabel("Full screen")
            }
            content(false)
        }
        .fullScreenCover(isPresented: $open) {
            ChartFullScreen(title: title, span: span, options: options) { content(true) }
        }
    }
}

/// The full-screen chart: Done, the range menu, and a sideways toggle that turns the chart 90° to use the screen's
/// length (the app itself stays portrait).
struct ChartFullScreen<Content: View>: View {
    let title: String
    let span: Binding<ChartSpan>?
    let options: [ChartSpan]
    let content: () -> Content
    @Environment(\.dismiss) private var dismiss
    @State private var sideways = false

    init(title: String, span: Binding<ChartSpan>?, options: [ChartSpan], @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.span = span
        self.options = options
        self.content = content
    }

    var body: some View {
        NavigationStack {
            GeometryReader { g in
                let w = sideways ? g.size.height : g.size.width
                let h = sideways ? g.size.width : g.size.height
                VStack(alignment: .leading, spacing: 8) { content() }
                    .padding(16)
                    .frame(width: w, height: h, alignment: .top)
                    .rotationEffect(.degrees(sideways ? 90 : 0))
                    .frame(width: g.size.width, height: g.size.height)
            }
            .background(Theme.card.ignoresSafeArea())
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .topBarLeading) {
                    Button("Done") { dismiss() }
                }
                ToolbarItemGroup(placement: .topBarTrailing) {
                    if let span, options.count > 1 { ChartSpanMenu(span: span, options: options) }
                    Button {
                        withAnimation(.easeInOut(duration: 0.25)) { sideways.toggle() }
                    } label: {
                        Image(systemName: sideways ? "rectangle.portrait" : "rectangle.landscape.rotate")
                    }
                    .accessibilityLabel(sideways ? "Upright" : "Sideways")
                }
            }
        }
    }
}

// MARK: - Tap through

/// Under a chart whose x is a day: the last day read by the scrub, and a link to that day's replay.
struct PickedDayLink: View {
    let day: Date   // local midnight
    let text: String

    var body: some View {
        // by value (EntityRoute.day, registered in every stack these charts sit in): a view push under the Log tab's
        // path stack misrouted the value links after it
        NavigationLink(value: EntityRoute.day(day)) {
            HStack(spacing: 6) {
                Image(systemName: "film").font(.system(size: 12)).foregroundStyle(Theme.muted)
                Text(text).font(.system(size: 13).monospacedDigit()).foregroundStyle(Theme.text).lineLimit(1)
                Spacer(minLength: 4)
                Text("Open day").font(.system(size: 13, weight: .semibold)).foregroundStyle(Theme.accent)
                Image(systemName: "chevron.right").font(.system(size: 11, weight: .semibold)).foregroundStyle(Theme.muted.opacity(0.6))
            }
            .padding(.vertical, 6)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
