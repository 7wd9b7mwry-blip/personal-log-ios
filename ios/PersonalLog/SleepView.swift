import SwiftUI

/// Sleep in one place (feature request #118): what was spread over three tabs on one screen.
///   Last night        hours vs the target, in bed / asleep / up, what the smart wake did (LastNight.swift).
///   Tonight's sleep   the projected hours, tomorrow's wake-up, the same-day forecast and what to do by when
///                     (TonightSleepSection as a card; public.app_tonight). It was the Log tab's first section.
///   Timing before bed every "x h before bed" lever of the report (it was a card on Report > Analysis).
///   Predictions       the risk forecasts with their track record (public.app_predictions; also on Analysis).
///   EEG headband      the Muse S Athena's live signal, sensor contact and past sessions (EEGView.swift).
///   Today's curves    link to Levels today (sleep pressure, caffeine, medications); Body clock (light model vs the
///                     heart-rate low point) and Bedroom (sleep-environment index) by night (ModelCharts.swift).
/// Reached from the Log tab's Today block (its Sleep row) and from Report > Analysis (the Sleep card, which keeps the
/// top 3 timing levers in place and links here). Route.sleep in both tabs' stacks.
struct SleepView: View {
    @EnvironmentObject var store: Store
    @State private var reload = 0

    var body: some View {
        ZStack {
            Theme.page.ignoresSafeArea()
            ScrollView {
                LazyVStack(spacing: 14) {
                    LastNightLinkCard().id(reload)   // last night vs the target, the smart wake's verdict (LastNight.swift)
                    TonightSleepSection(card: true).id(reload)
                    LevelsLinkCard()   // today's sleep pressure, caffeine and medication curves (ModelCharts.swift)
                    SleepModelCards().id(reload)   // body clock by night, bedroom index (public.app_sleep_models)
                    if let r = store.report {
                        TimingBeforeBedCard(r: r)
                    } else {
                        Card(title: "Timing before bed") {
                            Muted(text: store.reportError ?? "Loading the analysis…")
                        }
                    }
                    PredictionsCard().id(reload)
                    EEGLinkCard().id(reload)   // the Muse headband: live signal, contact, sessions (EEGView.swift)
                }
                .reportPage(pdf: "Sleep")
            }
            .refreshable {
                reload += 1
                await store.refreshReport()
            }
        }
        .navigationTitle("Sleep")
        .navigationBarTitleDisplayMode(.inline)
        .task { if store.report == nil { await store.refreshReport() } }
    }
}

/// The report's timing levers ("Coffee 6–8 h before bed: sleep score worse …"), strongest first; a tier most rows
/// share is said once over the list (Tier.common), the others keep theirs. Each row opens its outcome's metric page.
struct TimingBeforeBedCard: View {
    let r: ReportData
    var limit = 50

    var body: some View {
        let shown = Array(r.timing.prefix(limit)), ct = Tier.common(shown.map(\.tier))
        Card(title: "Timing before bed",
             intro: ct.map { c in Tier.header(c, count: shown.filter { $0.tier == c }.count, of: shown.count) }) {
            if shown.isEmpty {
                Muted(text: "No timing lever in this report yet: it needs the habit logged on enough nights at different times.")
            }
            ForEach(shown) { t in TimingBeforeBedRow(r: r, t: t, common: ct) }
            if r.timing.count > shown.count {
                Muted(text: "Strongest \(shown.count) of \(r.timing.count).").padding(.top, 6)
            }
        }
    }
}

/// One timing lever (as the Analysis card showed it before #118).
struct TimingBeforeBedRow: View {
    let r: ReportData
    let t: RTiming
    var common: String?

    var body: some View {
        CardRow(route: .metric(t.target)) {
            Text("\(t.habit) \(ReportHome.span(t))").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
            Muted(text: "\(r.name(t.target)) \(t.helps ? "better" : "worse"): "
                  + "\(Units.signed(t.typical_effect ?? 0, r.metric(t.target)?.unit, weightUnit: r.weightUnit))"
                  + " · typically \(t.typical_amount ?? "")"
                  + (t.tier.map { $0 == "likely" || $0 == common ? "" : " · \(Tier.words($0))" } ?? "")
                  + ReportHome.note(t))
        }
    }
}

/// Report > Analysis: the Sleep card (#118) in place of the Timing before bed card: its top 3 levers stay here, the
/// rest with tonight's sleep and the predictions on the Sleep screen.
struct SleepLinkCard: View {
    let r: ReportData

    var body: some View {
        let top = Array(r.timing.prefix(3)), ct = Tier.common(r.timing.prefix(10).map(\.tier))
        Card(title: "Sleep", intro: "Tonight's sleep, the timing levers before bed and the predictions, on one screen.") {
            ForEach(top) { t in TimingBeforeBedRow(r: r, t: t, common: ct) }
            CardRow(route: .sleep) {
                Text(r.timing.count > top.count
                     ? "Tonight's sleep, all \(r.timing.count) timing levers, predictions"
                     : "Tonight's sleep and predictions")
                    .font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.accent)
            }
        }
    }
}

/// Report routes pushed inside the Log tab's stack (the Sleep screen and its metric rows); the Report tab's stack has
/// its own destinations (ReportView).
struct LogRouteView: View {
    @EnvironmentObject var store: Store
    let route: Route

    var body: some View {
        switch route {
        case .sleep: SleepView()
        case .analysis: AnalysisView()
        case .weekChanges: WeekChangesView()
        default:
            ZStack {
                Theme.page.ignoresSafeArea()
                if let r = store.report {
                    switch route {
                    case let .metric(id): MetricView(r: r, id: id)
                    case let .pair(lever, target): PairView(r: r, lever: lever, target: target)
                    case let .suggestion(t): SuggestionView(r: r, t: t)
                    case .browse: BrowseView(r: r)
                    case let .entity(g): EntityView(r: r, g: g)
                    case let .focus(f): FocusReportView(r: r, focus: f)
                    case let .causal(f): CausalMapView(report: f)
                    default: EmptyView()
                    }
                } else {
                    Muted(text: store.reportError ?? "Loading the analysis…")
                }
            }
            .task { if store.report == nil { await store.refreshReport() } }
        }
    }
}
