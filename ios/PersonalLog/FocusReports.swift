import SwiftUI
import UIKit

/// A focused report (analysis.report_focus): one question or audience ("for my trainer", "for my doctor", "is caffeine
/// hurting my sleep?") that the AI writes its own report for (app-insight page "focus"), from the same findings as the
/// overview, rewritten with each daily report.
struct FocusReport: Codable, Hashable, Identifiable {
    let id: Int
    var title: String
    var question: String
    var panel: String? = nil   // cards the page shows below the AI's report ("cognition": the Muse, CognitionPanel)
}

/// A hub page's AI summary (#333): the matching focused report's stored AI look (rewritten with each daily report),
/// so Training, Meds & supplements, Food and EEG lead with the shared card without a new AI call. Nothing shows when
/// no focused report has that title.
struct HubInsightCard: View {
    @EnvironmentObject var store: Store
    let report: String   // the focused report's title ("Strength", "Nutrition"...)
    var starters: [String] = []

    private var focus: FocusReport? {
        store.focusReports.first { $0.title.caseInsensitiveCompare(report) == .orderedSame }
    }

    var body: some View {
        Group {
            if let f = focus {
                InsightCard(page: .focus(f.id), auto: false, starters: starters)
            } else {
                Color.clear.frame(height: 0)
            }
        }
        .task { if store.focusReports.isEmpty { await store.loadFocusReports() } }
    }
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
                // with the questions about the whole section (its outcomes, area, the panel; the PC looks up the rest)
                InsightCard(page: .focus(current.id), auto: true,
                            starters: current.panel == "cognition"
                                ? ["When is my EEG focus highest, and what comes before it?",
                                   "Does last night's sleep show in my waking EEG?"]
                                : current.panel == "labs"
                                ? ["Which lab results moved most, and what went with it?",
                                   "Does my home urine strip agree with the clinic's urinalysis?"]
                                : ["What changed most here lately, and why?", "What's most worth trying next?"])
                    .id(current.question)   // a changed question loads its new report
                // the AI's summary first, then the section's own cards (the user, 2026-12-06)
                if current.panel == "cognition" {
                    BrainReportCard(title: "From the headband")
                    BrainHealthCard()
                }
                if current.panel == "labs" { LabPanelCard() }   // Medical: blood / urine labs + the home strip (LabResultsView.swift)
                Card(title: "Explore") {
                    CardRow(route: .causal(current.id)) {
                        Text("Causal map of this report's metrics").font(.system(size: 14)).foregroundStyle(Theme.text)
                    }
                }
            }
            .reportPage(pdf: current.title)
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
        OwnStack {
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

/// A PDF of any report page as it is on screen (its cards, charts and text, laid out at the paper's width), then the
/// share sheet. Parts of the page that load their own data on appear print as they first show (e.g. loading).
struct PagePDFButton: View {
    @EnvironmentObject var store: Store
    let name: String
    let content: AnyView
    @State private var file: SharedFile?

    var body: some View {
        Button {
            file = ReportPDF.render(content.environmentObject(store).background(Theme.page), name: name)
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
    static let margin: CGFloat = 36
    static let header: CGFloat = 34   // the page's name and date, on the first page
    static let footer: CGFloat = 22   // page numbers
    static let scale = 2              // pixels per point when looking for where to break

    /// The page laid out at the paper's width and cut into Letter pages between cards (else between lines of text,
    /// else at the page's end), never a page under half full; its name and date on top, page numbers below.
    @MainActor
    static func render<V: View>(_ view: V, name: String) -> SharedFile? {
        let width = pageSize.width - 2 * margin
        let renderer = ImageRenderer(content: view.frame(width: width, alignment: .leading))
        renderer.proposedSize = ProposedViewSize(width: width, height: nil)
        renderer.scale = CGFloat(scale)
        guard let image = renderer.cgImage else { return nil }
        let first = pageSize.height - 2 * margin - header - footer, rest = pageSize.height - 2 * margin - footer
        let parts = bands(rowKinds(image), first: first, rest: rest)
        let date = Date().formatted(date: .abbreviated, time: .shortened)
        let safe = (name + " " + Date().formatted(.iso8601.year().month().day()))
            .replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            .trimmingCharacters(in: .whitespaces)
        let url = FileManager.default.temporaryDirectory.appendingPathComponent(safe + ".pdf")
        let pdf = UIGraphicsPDFRenderer(bounds: CGRect(origin: .zero, size: pageSize))
        do {
            try pdf.writePDF(to: url) { ctx in
                renderer.render { size, draw in
                    for (i, part) in parts.enumerated() {
                        ctx.beginPage()
                        var top = margin
                        if i == 0 {
                            NSAttributedString(string: name, attributes: [.font: UIFont.boldSystemFont(ofSize: 16),
                                                                          .foregroundColor: UIColor(Theme.text)])
                                .draw(at: CGPoint(x: margin, y: margin))
                            NSAttributedString(string: date, attributes: [.font: UIFont.systemFont(ofSize: 9),
                                                                          .foregroundColor: UIColor.gray])
                                .draw(at: CGPoint(x: margin, y: margin + 19))
                            top += header
                        }
                        let num = NSAttributedString(string: "\(i + 1) of \(parts.count)",
                                                     attributes: [.font: UIFont.systemFont(ofSize: 9), .foregroundColor: UIColor.gray])
                        num.draw(at: CGPoint(x: (pageSize.width - num.size().width) / 2, y: pageSize.height - margin - 10))
                        let cg = ctx.cgContext
                        cg.saveGState()
                        cg.clip(to: CGRect(x: margin, y: top, width: width, height: part.upperBound - part.lowerBound))
                        // this context is y-down; the renderer draws y-up with the content's top at size.height
                        cg.translateBy(x: margin, y: top - part.lowerBound + size.height)
                        cg.scaleBy(x: 1, y: -1)
                        draw(cg)
                        cg.restoreGState()
                    }
                }
            }
        } catch {
            return nil
        }
        return SharedFile(url: url)
    }

    /// Per pixel row of the image: 2 = the page's background across (a gap between cards), 1 = one colour across the
    /// inside (a gap between lines in a card; the outer 12 px, a card's edge or shadow, not looked at), 0 = content.
    static func rowKinds(_ img: CGImage) -> [UInt8] {
        let w = img.width, h = img.height
        guard w > 48, h > 0 else { return [] }
        var r: CGFloat = 0, g: CGFloat = 0, b: CGFloat = 0, a: CGFloat = 0
        UIColor(Theme.page).getRed(&r, green: &g, blue: &b, alpha: &a)
        let bgc = [Int(r * 255), Int(g * 255), Int(b * 255)]
        var px = [UInt8](repeating: 0, count: w * h * 4)
        return px.withUnsafeMutableBytes { buf -> [UInt8] in
            guard let c = CGContext(data: buf.baseAddress, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                    space: CGColorSpaceCreateDeviceRGB(),
                                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return [] }
            c.draw(img, in: CGRect(x: 0, y: 0, width: w, height: h))
            let p = buf.bindMemory(to: UInt8.self)
            var out = [UInt8](repeating: 0, count: h)
            for y in 0..<h {   // memory row 0 is the image's top
                let row = y * w * 4, first = row + 12 * 4
                let ref = [Int(p[first]), Int(p[first + 1]), Int(p[first + 2])]
                var same = true
                for x in 12..<(w - 12) {
                    let i = row + x * 4
                    if abs(Int(p[i]) - ref[0]) > 6 || abs(Int(p[i + 1]) - ref[1]) > 6 || abs(Int(p[i + 2]) - ref[2]) > 6 {
                        same = false
                        break
                    }
                }
                if same {
                    let edge = row + 2 * 4   // the page background reaches the edges too
                    let isBg = (0..<3).allSatisfy { abs(ref[$0] - bgc[$0]) <= 6 && abs(Int(p[edge + $0]) - bgc[$0]) <= 6 }
                    out[y] = isBg ? 2 : 1
                }
            }
            return out
        }
    }

    /// The content's rows (points) on each page: first / rest points of room; a break at the last gap between cards
    /// in the page's lower half, else between lines, else where the room ends; blank rows at a page's top skipped.
    static func bands(_ kind: [UInt8], first: CGFloat, rest: CGFloat) -> [Range<CGFloat>] {
        let h = kind.count
        var out: [Range<CGFloat>] = []
        var start = 0
        while start < h {
            let room = Int((out.isEmpty ? first : rest) * CGFloat(scale))
            let end = start + room
            if end >= h {
                out.append(CGFloat(start) / CGFloat(scale)..<CGFloat(h) / CGFloat(scale))
                break
            }
            let low = start + room / 2
            let cut = (low..<end).reversed().first { kind[$0] == 2 } ?? (low..<end).reversed().first { kind[$0] == 1 } ?? end
            out.append(CGFloat(start) / CGFloat(scale)..<CGFloat(cut) / CGFloat(scale))
            start = cut
            while start < h && kind[start] == 2 { start += 1 }
        }
        return out.isEmpty ? [0..<1] : out
    }
}
