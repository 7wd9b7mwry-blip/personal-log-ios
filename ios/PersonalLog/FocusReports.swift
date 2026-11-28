import SwiftUI
import UIKit

/// A focused report (analysis.report_focus): one question or audience ("for my trainer", "for my doctor", "is caffeine
/// hurting my sleep?") that the AI writes its own report for (app-insight page "focus"), from the same findings as the
/// overview, rewritten with each daily report.
struct FocusReport: Codable, Hashable, Identifiable {
    let id: Int
    var title: String
    var question: String
}

/// The Report tab's list of focused reports, under the overview's AI look.
struct FocusListCard: View {
    @EnvironmentObject var store: Store
    @State private var adding = false

    var body: some View {
        Card(title: "Your reports", intro: "A report written for one question or person (a trainer, a doctor). Each new daily report rewrites them.") {
            ForEach(store.focusReports) { f in
                CardRow(route: .focus(f)) {
                    Text(f.title).font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.text)
                    Muted(text: f.question).font(.system(size: 12)).lineLimit(2)
                }
            }
            Button { adding = true } label: {
                Label("New report from a question", systemImage: "plus.bubble").font(.system(size: 14, weight: .medium))
            }
            .padding(.top, 8)
        }
        .sheet(isPresented: $adding) { FocusEditSheet(focus: nil) }
        .task { await store.loadFocusReports() }
    }
}

/// One focused report: its question, the AI's report for it (headline and sections, as on the overview), edit, delete
/// and a PDF.
struct FocusReportView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let r: ReportData
    let focus: FocusReport
    @State private var editing = false
    @State private var confirmDelete = false

    private var current: FocusReport { store.focusReports.first { $0.id == focus.id } ?? focus }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 14) {
                Muted(text: current.question).font(.system(size: 13))
                InsightCard(page: .focus(current.id), auto: true, title: current.title)
                    .id(current.question)   // a changed question loads its new report
                Card(title: "Explore") {
                    CardRow(route: .causal(current.id)) {
                        Text("Causal map of this report's metrics").font(.system(size: 14)).foregroundStyle(Theme.text)
                    }
                }
            }
            .reportPage()
        }
        .navigationTitle(current.title)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Menu {
                    Button("Edit the question") { editing = true }
                    Button("Delete", role: .destructive) { confirmDelete = true }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .sheet(isPresented: $editing) { FocusEditSheet(focus: current) }
        .confirmationDialog("Delete this report?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) {
                Task { if await store.deleteFocus(current.id) == nil { dismiss() } }
            }
        }
    }
}

/// Add or change a focused report: a short name and the question or audience.
struct FocusEditSheet: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let focus: FocusReport?
    @State private var title = ""
    @State private var question = ""
    @State private var error: String?
    @State private var saving = false

    static let examples = [
        ("For my trainer", "What would my personal trainer want to know at a high level: training load, recovery, sleep, body composition and what to adjust?"),
        ("For my doctor", "What would my doctor want to know: sleep, heart rate and HRV, weight, symptoms and medications, and anything trending the wrong way?"),
        ("Caffeine and sleep", "How do the amount and timing of caffeine go with my sleep and recovery?"),
    ]

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name (e.g. For my trainer)", text: $title)
                    TextField("The question, or who it's for and what they care about", text: $question, axis: .vertical)
                        .lineLimit(3...8)
                } footer: {
                    Text("The AI writes a report just for this from your latest daily report: a headline and the sections that matter for it.")
                }
                if focus == nil {
                    Section("Examples") {
                        ForEach(Self.examples, id: \.0) { ex in
                            Button { title = ex.0; question = ex.1 } label: {
                                VStack(alignment: .leading) {
                                    Text(ex.0)
                                    Text(ex.1).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                }
                            }
                        }
                    }
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle(focus == nil ? "New report" : "Edit report")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button(focus == nil ? "Create" : "Save") {
                        saving = true
                        Task {
                            let e = await store.saveFocus(id: focus?.id, title: title, question: question)
                            saving = false
                            if let e { error = e } else { dismiss() }
                        }
                    }
                    .disabled(question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || saving)
                }
            }
            .onAppear { title = focus?.title ?? ""; question = focus?.question ?? "" }
        }
    }
}

// MARK: PDF

/// A PDF of any report page as it is on screen (its cards, charts and text, laid out at the page's width), then the
/// share sheet. Parts of the page that load their own data on appear print as they first show (e.g. loading).
struct PagePDFButton: View {
    @EnvironmentObject var store: Store
    let name: String
    let content: AnyView
    @State private var file: SharedFile?

    var body: some View {
        Button {
            let stamp = Date().formatted(.iso8601.year().month().day())
            file = ReportPDF.render(content.environmentObject(store).background(Theme.page), name: "\(name) \(stamp)",
                                    margin: 24, width: ReportPDF.pageSize.width - 48)
        } label: { Image(systemName: "doc.richtext") }
        .accessibilityLabel("PDF")
        .sheet(item: $file) { f in ActivityView(items: [f.url]) }
    }
}

struct SharedFile: Identifiable {
    let url: URL
    var id: String { url.path }
}

struct ActivityView: UIViewControllerRepresentable {
    let items: [Any]
    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }
    func updateUIViewController(_ vc: UIActivityViewController, context: Context) {}
}

enum ReportPDF {
    static let pageSize = CGSize(width: 612, height: 792)   // US Letter, points

    /// Any view, laid out at width, cut into Letter pages (margin on every side).
    @MainActor
    static func render<V: View>(_ view: V, name: String, margin: CGFloat, width: CGFloat) -> SharedFile? {
        let content = view.frame(width: width, alignment: .leading)
        let renderer = ImageRenderer(content: content)
        renderer.proposedSize = ProposedViewSize(width: width, height: nil)
        let safe = name.replacingOccurrences(of: "/", with: "-").trimmingCharacters(in: .whitespaces)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(safe + ".pdf")
        var ok = false
        renderer.render { size, draw in
            var box = CGRect(origin: .zero, size: pageSize)
            guard let ctx = CGContext(url as CFURL, mediaBox: &box, nil) else { return }
            let usable = pageSize.height - 2 * margin
            let pages = max(1, Int(ceil(size.height / usable)))
            for p in 0..<pages {
                ctx.beginPDFPage(nil)
                ctx.saveGState()
                // clip to the page's band of the content, then shift the content up by the pages before
                ctx.clip(to: CGRect(x: margin, y: margin, width: width, height: usable))
                ctx.translateBy(x: margin, y: pageSize.height - margin - size.height + CGFloat(p) * usable)
                draw(ctx)
                ctx.restoreGState()
                ctx.endPDFPage()
            }
            ctx.closePDF()
            ok = true
        }
        return ok ? SharedFile(url: url) : nil
    }
}
