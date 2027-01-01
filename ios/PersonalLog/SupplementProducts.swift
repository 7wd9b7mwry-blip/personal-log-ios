import SwiftUI
import PhotosUI

/// My supplement products (phone request #268; replaced the per-supplement product watches): the exact products taken,
/// each with its label amounts per unit, units a day, the event it's taken with and its price. The ingredient doses come
/// from them (food.supplement_product_apply: the sum over active products), so does each ingredient's $ a day
/// (food.supplement_price, source 'product'). Added with just a name, the PC reads the label (scripts/
/// supplement_products.py); the label stays editable. Each core ingredient below its research dose says how many a day
/// reach it, vs the label's serving and the upper limits (food.supplement_product_advice).
/// RPCs: public.app_supplement_products, app_supplement_product_save.
enum SupplementProducts {
    struct Payload {
        var products: [[String: Any]] = []
        var events: [String] = []
        /// recipes with a supplement in them (Preworkout, Ninja Creami): a product taken in one counts on the days it's logged (#307)
        var foods: [String] = []
        var catalog: [[String: Any]] = []
    }

    static func load(_ creds: Credentials) async throws -> Payload {
        let d = try await API(creds: creds).rpc("app_supplement_products")
        let j = (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
        return Payload(products: j["products"] as? [[String: Any]] ?? [], events: j["events"] as? [String] ?? [],
                    foods: j["foods"] as? [String] ?? [], catalog: j["catalog"] as? [[String: Any]] ?? [])
    }

    static func save(_ p: [String: Any], _ creds: Credentials) async throws -> [String: Any] {
        let d = try await API(creds: creds).rpc("app_supplement_product_save", json: ["p": p])
        return (try JSONSerialization.jsonObject(with: d) as? [String: Any]) ?? [:]
    }

    /// "Taken with" for a product you have but don't take: no doses, no $ a day (#307)
    static let notTaking = "Not currently taking"

    static func num(_ v: Any?) -> Double? { (v as? NSNumber)?.doubleValue }

    static func fmt(_ v: Double?) -> String {
        guard let v else { return "" }
        return v == v.rounded() ? String(Int(v)) : String(format: v < 1 ? "%.3g" : "%.1f", v)
    }

    /// "Taken with": the events, the foods, and not taking it
    struct WithPicker: View {
        let data: Payload
        @Binding var with: String

        var body: some View {
            let foods = Set(data.foods)
            Picker("Taken with", selection: $with) {
                Section("With") {
                    ForEach(Array(Set(data.events + [with])).filter { !foods.contains($0) && $0 != SupplementProducts.notTaking }.sorted(), id: \.self) {
                        Text($0).tag($0)
                    }
                }
                if !data.foods.isEmpty {
                    Section("In a food") { ForEach(data.foods.sorted(), id: \.self) { Text($0).tag($0) } }
                }
                Text(SupplementProducts.notTaking).tag(SupplementProducts.notTaking)
            }
        }
    }

    /// "2 a day · $0.60 a day · Morning Supplements"
    static func line(_ p: [String: Any]) -> String {
        var parts = ["\(fmt(num(p["units"]))) \(p["form"] as? String ?? "") a day".replacingOccurrences(of: "  ", with: " ")]
        if let u = num(p["usd_per_day"]) { parts.append(String(format: "$%.2f a day", u)) }
        if let w = p["with_event"] as? String { parts.append(w) }
        return parts.joined(separator: " · ")
    }

    /// The ingredients below their research dose with a way to reach it.
    static func below(_ p: [String: Any]) -> Int {
        (p["ingredients"] as? [[String: Any]] ?? []).filter { ["more", "limit", "separate"].contains($0["advice"] as? String ?? "") }.count
    }

    /// "Research dose 300 mg: take 4 a day (0.7x the label serving), +$0.50 a day"
    static func advice(_ i: [String: Any], form: String?) -> String? {
        let unit = i["unit"] as? String ?? ""
        let std = (i["research_std"] as? String).map { " (\($0))" } ?? ""
        let rd = num(i["research_dose"]).map { "Research dose \(fmt($0)) \(unit)\(std)" }
        let n = fmt(num(i["units_for_research"]))
        switch i["advice"] as? String {
        case "ok": return (rd ?? "Research dose") + ": reached"
        case "filler": return "Filler: a token amount, no target"
        case "more":
            var t = (rd ?? "") + ": take \(n) a day"
            if let x = num(i["x_label"]) { t += x > 1.01 ? " (\(fmt(x))x the label serving)" : " (within the label serving)" }
            if let u = num(i["extra_usd_per_day"]), u > 0 { t += String(format: ", +$%.2f a day", u) }
            return t
        case "limit": return (rd ?? "") + ": \(n) a day would pass an upper limit (\(i["over_limit"] as? String ?? ""))"
        case "separate": return (rd ?? "") + ": would take \(n) a day of this, so a product of its own"
        default: return nil
        }
    }
}

/// Meds & supplements > My products: what you take, grouped by when, + to add one.
struct SupplementProductsView: View {
    @EnvironmentObject var store: Store
    @State private var data = SupplementProducts.Payload()
    @State private var audit: SupplementStackAudit?
    @State private var plan: [String: Any]?
    @State private var loaded = false
    @State private var error: String?
    @State private var describe = false

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red).font(.footnote) }
            if let audit, audit.hasFindings {
                Section {
                    NavigationLink { SupplementStackAuditView(audit: audit) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Label("Stack audit", systemImage: "exclamationmark.shield")
                                    .font(.headline)
                                if audit.issueCount > 0 {
                                    Pill(text: "\(audit.issueCount) flagged", kind: .warn)
                                }
                            }
                            if let h = audit.summary?.headline, !h.isEmpty {
                                Text(h).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            if let plan, let sum = plan["summary"] as? [String: Any], let h = sum["headline"] as? String {
                Section {   // #1503: the balanced day/night stack with only the top adds/drops applied
                    NavigationLink { RecommendedStackView(plan: plan, onMove: { await load() }) } label: {
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Label("Recommended stack", systemImage: "scale.3d").font(.headline)
                                let m = SupplementProducts.num(sum["n_moves"]) ?? 0
                                if m > 0 { Pill(text: "\(Int(m)) moves", kind: .info) }
                            }
                            Text(h).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            ForEach(groups, id: \.0) { g in
                Section(g.0) {
                    ForEach(Array(g.1.enumerated()), id: \.offset) { _, p in
                        NavigationLink { SupplementProductView(id: Self.id(p)) } label: { row(p) }
                    }
                }
            }
            Section {
                NavigationLink { SupplementProductAIView(data: data) } label: {
                    Label("Add one from several label photos", systemImage: "plus.viewfinder")
                }
            } footer: {
                Text("Your doses come from these: each ingredient is the sum over the products you take. Add every product "
                     + "(an ingredient also in a bottle not added here drops to what the added ones give). The sparkles "
                     + "take any changes in words, with a link, a photo or a file (adds, switches, stops, new amounts); + "
                     + "adds one by hand. The PC reads each new label; you can edit it. Switching products: open the "
                     + "old one > Switch to another product, and the doses change over on the day you pick. Taken in a "
                     + "food (Preworkout, Ninja Creami): its doses count on the days that food is logged; the powders "
                     + "the food log weighs (creatine, collagen, psyllium, citrulline, protein) keep the logged grams. "
                     + "Not currently taking: kept here, no doses or cost. Research doses are checked on each "
                     + "ingredient's total over every product taken that day (Morning / Night every day, the rest "
                     + "on the days they're logged), a standardized extract by its strength.")
            }
            if loaded && data.products.isEmpty {
                Text("No products yet: doses are still the ones set by hand (Dose page).").font(.footnote).foregroundStyle(.secondary)
            }
        }
        .navigationTitle("My supplement products")
        .toolbar {
            ToolbarItem(placement: .topBarTrailing) {
                Button { describe = true } label: { Image(systemName: "sparkles") }
            }
            ToolbarItem(placement: .topBarTrailing) {
                NavigationLink { SupplementProductEditView(product: nil, data: data) } label: { Image(systemName: "plus") }
            }
        }
        .sheet(isPresented: $describe) { AskAIView(kind: "supplement") { await load() } }
        .refreshable { await load() }
        .task { await load() }
    }

    /// by event, stopped ones last
    private var groups: [(String, [[String: Any]])] {
        var by: [String: [[String: Any]]] = [:]
        for p in data.products {
            let w = p["with_event"] as? String ?? "Other"
            let g = (p["status"] as? String) == "stopped" ? "Stopped" : data.foods.contains(w) ? "In " + w : w
            by[g, default: []].append(p)
        }
        let last = ["Stopped": 2, SupplementProducts.notTaking: 1]
        let keys: [String] = by.keys.sorted { a, b in (last[a] ?? 0, a) < (last[b] ?? 0, b) }
        return keys.map { ($0, by[$0] ?? []) }
    }

    static func id(_ p: [String: Any]) -> Int { SupplementProducts.num(p["id"]).map { Int($0) } ?? 0 }

    private func row(_ p: [String: Any]) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(p["name"] as? String ?? "").font(.headline)
                switch p["status"] as? String {
                case "reading": Pill(text: "reading label", kind: .info)
                case "failed": Pill(text: "label needed", kind: .warn)
                default: EmptyView()
                }
                let b = SupplementProducts.below(p)
                if b > 0 { Pill(text: "\(b) below research dose", kind: .warn) }
            }
            if let b = p["brand"] as? String { Text(b).font(.caption).foregroundStyle(.secondary) }
            Text(SupplementProducts.line(p)).font(.caption).foregroundStyle(.secondary)
        }
    }

    private func load() async {
        do { data = try await SupplementProducts.load(store.creds); error = nil } catch { self.error = APIError.describe(error) }
        if let raw = try? await API(creds: store.creds).rpc("app_supplement_stack_audit"),
           let decoded = try? JSONDecoder().decode(SupplementStackAudit.self, from: raw) {
            audit = decoded
        }
        if let raw = try? await API(creds: store.creds).rpc("app_supplement_recommended_stack"),
           let j = try? JSONSerialization.jsonObject(with: raw) as? [String: Any], j["summary"] != nil {
            plan = j
        }
        loaded = true
    }
}

/// One product: its ingredients (a day, all products, research dose and how to reach it), edit / stop / read again.
struct SupplementProductView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let id: Int
    @State private var data = SupplementProducts.Payload()
    @State private var error: String?
    @State private var busy = false

    private var p: [String: Any]? { data.products.first { SupplementProducts.num($0["id"]).map { Int($0) } == id } }

    var body: some View {
        Form {
            if let error { Text(error).foregroundStyle(.red).font(.footnote) }
            if let p {
                Section {
                    Text(SupplementProducts.line(p))
                    if let s = SupplementProducts.num(p["label_serving"]) { LabeledContent("Label serving", value: SupplementProducts.fmt(s)) }
                    if let c = SupplementProducts.num(p["per_container"]), let pr = SupplementProducts.num(p["price_usd"]) {
                        LabeledContent("Container", value: String(format: "%@ for $%.2f", SupplementProducts.fmt(c), pr))
                    }
                    if let u = p["url"] as? String, let url = URL(string: u) { Link("Product page", destination: url) }
                    if let e = p["error"] as? String { Text(e).font(.caption).foregroundStyle(.red) }
                    if let n = p["label_note"] as? String { Text("Label read: " + n).font(.caption).foregroundStyle(.secondary) }
                    if let d = p["details"] as? String { Text("You wrote: " + d).font(.caption).foregroundStyle(.secondary) }
                    if let r = p["replaces_name"] as? String { Text("Replaces " + r).font(.caption).foregroundStyle(.secondary) }
                }
                let ing = p["ingredients"] as? [[String: Any]] ?? []
                if !ing.isEmpty {
                    Section("Ingredients a day") {
                        ForEach(Array(ing.enumerated()), id: \.offset) { _, i in ingredient(i, form: p["form"] as? String) }
                    }
                } else if p["status"] as? String == "reading" {
                    Text("The PC is reading the label (a few minutes).").foregroundStyle(.secondary)
                }
                Section {
                    NavigationLink { SupplementProductEditView(product: p, data: data) } label: { Label("Edit (label, units, price)", systemImage: "pencil") }
                    Button("Read the label again") { Task { await act(["reread": true]) } }.disabled(busy)
                    if p["status"] as? String == "active" {
                        NavigationLink { SupplementProductAIView(data: data, replaces: id) } label: {
                            Label("Switch to another product", systemImage: "arrow.left.arrow.right")
                        }
                    }
                    if p["status"] as? String == "stopped" {
                        Button("Taking it again from today") { Task { await act(["resume": true]) } }.disabled(busy)
                    } else if p["status"] as? String == "active" {
                        Button("Stopped taking it today", role: .destructive) { Task { await act(["stop": true]) } }.disabled(busy)
                    }
                    if ["reading", "failed"].contains(p["status"] as? String ?? "") {
                        Button("Delete", role: .destructive) { Task { await act(["delete": true]); dismiss() } }.disabled(busy)
                    }
                }
            }
        }
        .navigationTitle(p?["name"] as? String ?? "Product")
        .navigationBarTitleDisplayMode(.inline)
        .refreshable { await load() }
        .task { await load() }
    }

    private func ingredient(_ i: [String: Any], form: String?) -> some View {
        let unit = i["unit"] as? String ?? ""
        let mine = SupplementProducts.num(i["mine"]), total = SupplementProducts.num(i["total"])
        let avg = SupplementProducts.num(i["avg"])
        return VStack(alignment: .leading, spacing: 2) {
            HStack {
                Text(i["name"] as? String ?? "")
                Spacer()
                // a blend's part (a probiotic strain): the label gives only the blend's total, so this is an estimate (#316)
                Text("\(i["est"] as? Bool == true ? "≈ " : "")\(SupplementProducts.fmt(mine)) \(unit)").foregroundStyle(.secondary)
            }
            // the sum over every product taken that day (every-day ones + the ones taken with the same thing)
            if let t = total, let m = mine, abs(t - m) > 0.001 || avg != nil {
                Text("All products: \(SupplementProducts.fmt(t)) \(unit)"
                     + (avg.map { " on days you take this, \(SupplementProducts.fmt($0)) \(unit) a day on average" } ?? ""))
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let s = i["std_note"] as? String { Text(s).font(.caption).foregroundStyle(.secondary) }
            if let a = SupplementProducts.advice(i, form: form) {
                Text(a).font(.caption).foregroundStyle(["more", "limit", "separate"].contains(i["advice"] as? String ?? "") ? Theme.warn : .secondary)
            }
        }
    }

    private func act(_ extra: [String: Any]) async {
        busy = true
        defer { busy = false }
        var q = extra
        q["id"] = id
        do { _ = try await SupplementProducts.save(q, store.creds); await load() }
        catch { self.error = APIError.describe(error) }
    }

    private func load() async {
        do { data = try await SupplementProducts.load(store.creds); error = nil } catch { self.error = APIError.describe(error) }
    }
}

/// Add / edit a product: name and brand (the PC reads the label from them), units a day, when, price; the label rows.
struct SupplementProductEditView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let product: [String: Any]?
    let data: SupplementProducts.Payload

    /// `loaded` / `shown`: the full-precision amount and its rounded text, so an untouched row saves the exact value (#959).
    struct Row: Identifiable {
        let id = UUID(); var key: String?; var name: String; var amount: String; var unit: String
        var loaded: Double? = nil; var shown: String? = nil
    }

    @State private var name = ""
    @State private var brand = ""
    @State private var url = ""
    @State private var form = ""
    @State private var units = "1"
    @State private var serving = ""
    @State private var count = ""
    @State private var price = ""
    @State private var with = "Morning Supplements"
    @State private var rows: [Row] = []
    @State private var loadedRows: [UUID] = []
    @State private var from = Date()
    @State private var editLabel = false
    @State private var newKey = ""
    @State private var error: String?
    @State private var result: String?
    @State private var busy = false

    var body: some View {
        Form {
            if let error { Text(error).foregroundStyle(.red).font(.footnote) }
            if let result { Text(result).font(.footnote).foregroundStyle(.secondary) }
            Section {
                TextField("Product name (as on the label)", text: $name)
                TextField("Brand", text: $brand)
                TextField("Product page link (optional)", text: $url).textInputAutocapitalization(.never).keyboardType(.URL)
            } footer: {
                if product == nil { Text("Leave the label empty and the PC reads it from the name / link.") }
            }
            Section("How you take it") {
                HStack { Text("Units a day"); TextField("1", text: $units).keyboardType(.decimalPad).multilineTextAlignment(.trailing) }
                TextField("Form (capsule, tablet, softgel, scoop)", text: $form)
                SupplementProducts.WithPicker(data: data, with: $with)
                DatePicker(product == nil ? "Taking it since" : "Changes from", selection: $from, displayedComponents: .date)
            }
            Section("Label and price") {
                HStack { Text("Label serving (units)"); TextField("", text: $serving).keyboardType(.decimalPad).multilineTextAlignment(.trailing) }
                HStack { Text("Units in a container"); TextField("", text: $count).keyboardType(.decimalPad).multilineTextAlignment(.trailing) }
                HStack { Text("Price of a container ($)"); TextField("", text: $price).keyboardType(.decimalPad).multilineTextAlignment(.trailing) }
            }
            Section {
                Toggle("Edit the label myself", isOn: $editLabel)
                if editLabel || !rows.isEmpty {
                    ForEach($rows) { $r in
                        HStack {
                            Text(r.name).lineLimit(1)
                            Spacer()
                            TextField("0", text: $r.amount).keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(width: 80)
                            Text(r.unit).foregroundStyle(.secondary).frame(width: 36, alignment: .leading)
                        }
                    }
                    .onDelete { rows.remove(atOffsets: $0) }
                    if editLabel {
                        Picker("Add an ingredient", selection: $newKey) {
                            Text("Choose…").tag("")
                            ForEach(Array(data.catalog.enumerated()), id: \.offset) { _, c in
                                Text(c["name"] as? String ?? "").tag(c["key"] as? String ?? "")
                            }
                        }
                        .onChange(of: newKey) { _, k in
                            guard let c = data.catalog.first(where: { $0["key"] as? String == k }) else { return }
                            rows.append(Row(key: k, name: c["name"] as? String ?? k, amount: "", unit: c["unit"] as? String ?? "mg"))
                            newKey = ""
                        }
                    }
                }
            } header: {
                Text("Label: amount in one unit")
            } footer: {
                Text("Per capsule / scoop, not per serving. Swipe to remove one.")
            }
        }
        .navigationTitle(product == nil ? "Add a product" : "Edit product")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .confirmationAction) { Button(busy ? "Saving…" : "Save") { Task { await save() } }.disabled(busy) } }
        .onAppear(perform: fill)
    }

    private func fill() {
        guard let p = product, name.isEmpty else { return }
        let f = SupplementProducts.fmt
        name = p["name"] as? String ?? ""; brand = p["brand"] as? String ?? ""; url = p["url"] as? String ?? ""
        form = p["form"] as? String ?? ""; with = p["with_event"] as? String ?? with
        units = f(SupplementProducts.num(p["units"])); serving = f(SupplementProducts.num(p["label_serving"]))
        count = f(SupplementProducts.num(p["per_container"])); price = SupplementProducts.num(p["price_usd"]).map { String(format: "%.2f", $0) } ?? ""
        rows = (p["ingredients"] as? [[String: Any]] ?? []).map {
            let v = SupplementProducts.num($0["per_unit"])
            return Row(key: $0["key"] as? String, name: $0["name"] as? String ?? "", amount: f(v), unit: $0["unit"] as? String ?? "mg",
                       loaded: v, shown: f(v))
        }
        loadedRows = rows.map(\.id)
    }

    private func dbl(_ s: String) -> Double? { Double(s.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)) }

    private func save() async {
        guard !name.trimmingCharacters(in: .whitespaces).isEmpty else { error = "A product name is needed"; return }
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        var p: [String: Any] = ["name": name, "brand": brand, "url": url, "form": form, "with": with, "from": df.string(from: from),
                                "units": dbl(units) ?? 1]
        p["label_serving"] = dbl(serving) ?? NSNull()
        p["per_container"] = dbl(count) ?? NSNull()
        p["price_usd"] = dbl(price) ?? NSNull()
        if let id = product?["id"] { p["id"] = id }
        // The label goes only when it changed (a row edited, added or removed), so changing units / price keeps the
        // read label and its source; untouched rows keep their full-precision amount (#959).
        let labelChanged = rows.map(\.id) != loadedRows || rows.contains { $0.amount != $0.shown }
        if product == nil ? (editLabel || !rows.isEmpty) : labelChanged {
            p["label"] = rows.compactMap { r -> [String: Any]? in
                guard let a = r.amount == r.shown ? r.loaded : dbl(r.amount), a > 0 else { return nil }
                return ["key": r.key ?? "", "name": r.name, "amount": a, "unit": r.unit]
            }
        }
        busy = true
        defer { busy = false }
        do {
            let r = try await SupplementProducts.save(p, store.creds)
            let changed = r["changed"] as? [[String: Any]] ?? []
            if changed.isEmpty { dismiss(); return }
            error = nil
            result = "Doses now: " + changed.map { c in
                let name = data.catalog.first { $0["key"] as? String == c["key"] as? String }?["name"] as? String ?? (c["key"] as? String ?? "")
                return "\(name) \(SupplementProducts.fmt(SupplementProducts.num(c["dose"])))"
            }.joined(separator: ", ")
        } catch { self.error = APIError.describe(error) }
    }
}

/// Add with AI (#289): a link, name / brand, anything about how you take it, and label photos; the PC reads the
/// label from the photos first, then the web, and fills in the name / units a day left empty. With `replaces` (or
/// "Replaces" picked), the old product stops on the new one's first day once its label is read, so the doses switch over.
struct SupplementProductAIView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let data: SupplementProducts.Payload
    var replaces: Int? = nil

    @State private var text = ""
    @State private var images: [UIImage] = []
    @State private var picks: [PhotosPickerItem] = []
    @State private var camera = false
    @State private var units = ""
    @State private var with = ""
    @State private var replacing = 0
    @State private var from = Date()
    @State private var error: String?
    @State private var busy = false
    static let maxPhotos = 4

    private var active: [[String: Any]] { data.products.filter { ($0["status"] as? String) == "active" } }

    var body: some View {
        Form {
            if let error { Text(error).foregroundStyle(.red).font(.footnote) }
            whatSection
            howSection
        }
        .navigationTitle(replaces == nil ? "Add with AI" : "Switch product")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .confirmationAction) {
                Button(busy ? "Adding…" : "Add") { Task { await save() } }
                    .disabled(busy || (text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && images.isEmpty))
            }
        }
        .onAppear {
            guard with.isEmpty else { return }
            let old = replaces.flatMap { r in active.first { SupplementProductsView.id($0) == r } }
            with = old?["with_event"] as? String ?? "Morning Supplements"
            replacing = replaces ?? 0
        }
        .onChange(of: picks) { _, items in
            Task {
                for item in items where images.count < Self.maxPhotos {
                    if let d = try? await item.loadTransferable(type: Data.self), let img = UIImage(data: d) { images.append(img) }
                }
                picks = []
            }
        }
        .fullScreenCover(isPresented: $camera) {
            CameraPicker(front: false, flash: .auto) { img in
                if let img { images.append(img) }
                camera = false
            }
            .ignoresSafeArea()
        }
    }

    private var footerText: String {
        "A photo of the Supplement Facts panel reads best; the front of the bottle or a store link works too. "
            + "Write how many you take (\"2 caps a day\") or fill in units below."
    }

    private var whatSection: some View {
        Section {
            TextField("Link, name and brand, or anything about it", text: $text, axis: .vertical)
                .lineLimit(3...8)
                .textInputAutocapitalization(.never)
            HStack {
                PhotosPicker(selection: $picks, maxSelectionCount: Self.maxPhotos, matching: .images) {
                    Label("Photos", systemImage: "photo")
                }
                Spacer()
                Button { camera = true } label: { Label("Camera", systemImage: "camera") }
                    .disabled(images.count >= Self.maxPhotos)
            }
            .buttonStyle(.borderless)
            if !images.isEmpty {
                ScrollView(.horizontal) {
                    HStack { ForEach(images.indices, id: \.self) { i in thumb(i) } }
                }
            }
        } footer: {
            Text(footerText)
        }
    }

    private var replaceChoices: [(Int, String)] { active.map { (SupplementProductsView.id($0), $0["name"] as? String ?? "") } }

    private var howSection: some View {
        Section {
            HStack {
                Text("Units a day")
                TextField("from the label", text: $units).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
            }
            SupplementProducts.WithPicker(data: data, with: $with)
            Picker("Replaces", selection: $replacing) {
                Text("Nothing (an extra product)").tag(0)
                ForEach(replaceChoices, id: \.0) { c in Text(c.1).tag(c.0) }
            }
            DatePicker("Taking it since", selection: $from, displayedComponents: .date)
        } header: {
            Text("How you take it")
        } footer: {
            Text(replacing != 0 ? "The replaced product stops on this day once the new label is read; until then its doses stay." : "")
        }
    }

    private func thumb(_ i: Int) -> some View {
        let img: UIImage = images[i]
        return Image(uiImage: img)
            .resizable()
            .scaledToFill()
            .frame(width: 72, height: 72)
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay(alignment: .topTrailing) {
                Button { images.remove(at: i) } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Color.white) }
                    .buttonStyle(.borderless)
            }
    }

    private func save() async {
        busy = true
        defer { busy = false }
        let df = DateFormatter()
        df.dateFormat = "yyyy-MM-dd"
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        // a bare link goes in the url too, so the product page shows it
        let words: [Substring] = t.split(whereSeparator: { $0.isWhitespace })
        let link: String? = words.first(where: { $0.hasPrefix("http") }).map { String($0) }
        // ~1280 px is plenty to read a label
        let photos: [String] = images.compactMap { $0.resized(width: 1280).jpegData(compressionQuality: 0.75)?.base64EncodedString() }
        var p: [String: Any] = ["details": t, "with": with, "from": df.string(from: from), "photos": photos]
        if let link { p["url"] = link }
        if let u = Double(units.replacingOccurrences(of: ",", with: ".").trimmingCharacters(in: .whitespaces)), u > 0 { p["units"] = u }
        if replacing != 0 { p["replaces"] = replacing }
        do {
            _ = try await SupplementProducts.save(p, store.creds)
            dismiss()
        } catch { self.error = APIError.describe(error) }
    }
}

/// A supplement's page: the products you take it in, with its research-dose advice (#268).
struct SupplementProductSection: View {
    @EnvironmentObject var store: Store
    let key: String
    @State private var items: [([String: Any], [String: Any])] = []

    var body: some View {
        Section {
            ForEach(Array(items.enumerated()), id: \.offset) { _, x in
                let (p, i) = x
                NavigationLink { SupplementProductView(id: SupplementProducts.num(p["id"]).map { Int($0) } ?? 0) } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(p["name"] as? String ?? "")
                        Text("\(SupplementProducts.fmt(SupplementProducts.num(i["mine"]))) \(i["unit"] as? String ?? "") a day · " + SupplementProducts.line(p))
                            .font(.caption).foregroundStyle(.secondary)
                        if let a = SupplementProducts.advice(i, form: p["form"] as? String) { Text(a).font(.caption).foregroundStyle(.secondary) }
                    }
                }
            }
            NavigationLink { SupplementProductsView() } label: { Label("My supplement products", systemImage: "pills") }
        } header: {
            Text("Products")
        }
        .task {
            guard let d = try? await SupplementProducts.load(store.creds) else { return }
            items = d.products.filter { ($0["status"] as? String) == "active" }.compactMap { p in
                (p["ingredients"] as? [[String: Any]] ?? []).first { $0["key"] as? String == key }.map { (p, $0) }
            }
        }
    }
}

// MARK: - Supplement stack audit (#1585, public.app_supplement_stack_audit)

struct SupplementStackAudit: Decodable, Hashable {
    struct Summary: Decodable, Hashable {
        var headline: String?
        var n_ul_nih: Int?
        var n_ul_efsa: Int?
        var n_timing_conflicts: Int?
        var n_lab_gaps: Int?
        var n_probiotic_products: Int?
        var n_duplicate_ingredients: Int?
        var active_products: Int?
        var priced_products: Int?
        var known_monthly_usd: Double?
        var highlights: [String]?
    }
    struct SourceProduct: Decodable, Hashable {
        var product_id: Int?
        var product: String?
        var amount: Double?
        var unit: String?
        var with_event: String?
        var monthly_usd: Double?
    }
    struct ULBreach: Decodable, Hashable {
        var nutrient: String?
        var unit: String?
        var severity: String?
        var total_daily: Double?
        var supplement_daily: Double?
        var nih_ul: Double?
        var efsa_ul: Double?
        var pct_of_limit: Double?
        var action: String?
        var products: [SourceProduct]?
    }
    struct LabGap: Decodable, Hashable {
        var lab: String?
        var flag: String?
        var value: Double?
        var unit: String?
        var ref_low: Double?
        var ref_high: Double?
        var product: String?
        var with_event: String?
        var last_logged: String?
        var days_since_logged: Int?
        var action: String?
    }
    struct TimingConflict: Decodable, Hashable {
        var kind: String?
        var severity: String?
        var with_event: String?
        var action: String?
        var n_products: Int?
        var products: [String]?
    }
    struct ProbioticOverlap: Decodable, Hashable {
        var n_products: Int?
        var known_monthly_usd: Double?
        var action: String?
        var products: [SourceProduct]?
    }
    struct DuplicateIngredient: Decodable, Hashable {
        var key: String?
        var unit: String?
        var n_products: Int?
        var max_day_total: Double?
        var min_monthly_usd: Double?
        var products: [SourceProduct]?
    }

    var computed_at: String?
    var summary: Summary?
    var ul_breaches: [ULBreach]?
    var lab_gaps: [LabGap]?
    var timing_conflicts: [TimingConflict]?
    var probiotic_overlap: ProbioticOverlap?
    var duplicate_ingredients: [DuplicateIngredient]?

    var issueCount: Int {
        (ul_breaches?.count ?? 0) + (lab_gaps?.count ?? 0) + (timing_conflicts?.count ?? 0)
    }

    var hasFindings: Bool {
        summary?.headline != nil || issueCount > 0 || (probiotic_overlap?.n_products ?? 0) > 1
    }
}

struct SupplementStackAuditView: View {
    let audit: SupplementStackAudit

    var body: some View {
        List {
            if let s = audit.summary {
                Section("Summary") {
                    if let h = s.headline, !h.isEmpty {
                        Text(h).font(.callout)
                    }
                    if let usd = s.known_monthly_usd {
                        LabeledContent("Active stack cost",
                                       value: String(format: "$%.0f/mo (%d/%d priced)",
                                                     usd, s.priced_products ?? 0, s.active_products ?? 0))
                    }
                }
            }
            if let uls = audit.ul_breaches, !uls.isEmpty {
                Section("Upper-limit breaches") {
                    ForEach(Array(uls.enumerated()), id: \.offset) { _, b in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(Self.prettyKey(b.nutrient)).font(.callout.weight(.medium))
                                Pill(text: (b.severity ?? "ul").uppercased(), kind: .warn)
                                Spacer()
                                if let pct = b.pct_of_limit {
                                    Text("\(Int(pct.rounded()))% of UL")
                                        .font(.caption.monospacedDigit()).foregroundStyle(.orange)
                                }
                            }
                            if let a = b.action, !a.isEmpty {
                                Text(a).font(.caption).foregroundStyle(.secondary)
                            }
                            if let ps = b.products, !ps.isEmpty {
                                Text(ps.map { Self.sourceLine($0, fallbackUnit: b.unit) }.joined(separator: " · "))
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            if let gaps = audit.lab_gaps, !gaps.isEmpty {
                Section("Lab adherence gaps") {
                    ForEach(Array(gaps.enumerated()), id: \.offset) { _, g in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(g.lab ?? "Lab").font(.callout.weight(.medium))
                                if let f = g.flag, !f.isEmpty { Pill(text: f, kind: .warn) }
                                Spacer()
                                if let v = g.value {
                                    Text("\(SupplementProducts.fmt(v)) \(g.unit ?? "")")
                                        .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                }
                            }
                            if let a = g.action, !a.isEmpty {
                                Text(a).font(.caption).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            if let conflicts = audit.timing_conflicts, !conflicts.isEmpty {
                Section("Timing & absorption conflicts") {
                    ForEach(Array(conflicts.enumerated()), id: \.offset) { _, c in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack(spacing: 6) {
                                Text(c.with_event ?? Self.prettyKey(c.kind)).font(.callout.weight(.medium))
                                if let sev = c.severity, !sev.isEmpty {
                                    Pill(text: sev, kind: sev == "high" ? .warn : .info)
                                }
                            }
                            if let a = c.action, !a.isEmpty {
                                Text(a).font(.caption).foregroundStyle(.secondary)
                            }
                            if let ps = c.products, !ps.isEmpty {
                                Text(ps.joined(separator: ", ")).font(.caption2).foregroundStyle(.secondary)
                            }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            if let prob = audit.probiotic_overlap, (prob.n_products ?? 0) > 1 {
                Section("Overlapping probiotics") {
                    if let a = prob.action, !a.isEmpty {
                        Text(a).font(.callout)
                    }
                    ForEach(Array((prob.products ?? []).enumerated()), id: \.offset) { _, p in
                        LabeledContent(p.product ?? "") {
                            if let m = p.monthly_usd {
                                Text(String(format: "$%.0f/mo", m)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                        }
                        .font(.caption)
                    }
                }
            }
            if let dups = audit.duplicate_ingredients, !dups.isEmpty {
                Section("Duplicate ingredients (\(dups.count))") {
                    DisclosureGroup("Show duplicates across products") {
                        ForEach(Array(dups.enumerated()), id: \.offset) { _, d in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    Text(Self.prettyKey(d.key)).font(.caption.weight(.medium))
                                    Spacer()
                                    Text("\(d.n_products ?? 0) products")
                                        .font(.caption2).foregroundStyle(.secondary)
                                }
                                if let ps = d.products, !ps.isEmpty {
                                    Text(ps.compactMap(\.product).joined(separator: " · "))
                                        .font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Stack audit")
        .navigationBarTitleDisplayMode(.inline)
        .trackScreen("Supplement stack audit")
    }

    private static func prettyKey(_ raw: String?) -> String {
        let s = (raw ?? "").replacingOccurrences(of: "supplement_", with: "").replacingOccurrences(of: "_", with: " ")
        return s.isEmpty ? "Ingredient" : s.prefix(1).uppercased() + s.dropFirst()
    }

    private static func sourceLine(_ p: SupplementStackAudit.SourceProduct, fallbackUnit: String?) -> String {
        let name = p.product ?? ""
        if let amt = p.amount {
            return "\(name) (\(SupplementProducts.fmt(amt)) \(p.unit ?? fallbackUnit ?? ""))"
        }
        return name
    }
}

// MARK: - Recommended stack (#1503, public.app_supplement_recommended_stack)

/// The balanced day/night stack: current products with only the top adds/drops applied, split to even out the
/// pills (analysis/supplement_balance.py, recomputed daily). A move applies only when tapped (the product's
/// "taken with" changes from today); adds are shown, never applied here. A drop row shows its reason and
/// opens the change's full evidence (DiscoverySheet: per-outcome effects, own data, papers) (#1511).
struct RecommendedStackView: View {
    @EnvironmentObject var store: Store
    let plan: [String: Any]
    var onMove: () async -> Void = {}   // #4294: the products list reloads after a move (its counts were stale)
    @State private var applied = Set<Int>()
    @State private var error: String?

    private func arr(_ k: String) -> [[String: Any]] { plan[k] as? [[String: Any]] ?? [] }
    private func num(_ d: [String: Any], _ k: String) -> Double? { SupplementProducts.num(d[k]) }
    private func str(_ d: [String: Any], _ k: String) -> String { d[k] as? String ?? "" }
    private func pills(_ d: [String: Any]?, _ ev: String) -> String {
        guard let slot = d?[ev] as? [String: Any], let p = num(slot, "pills"), let n = num(slot, "products")
        else { return "–" }
        return "\(SupplementProducts.fmt(p)) pills · \(Int(n)) products"
    }

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red).font(.footnote) }
            if let sum = plan["summary"] as? [String: Any] {
                Section("Day / night balance") {
                    if let h = sum["headline"] as? String { Text(h).font(.callout) }
                    LabeledContent("Morning now", value: pills(sum["now"] as? [String: Any], "Morning Supplements"))
                    LabeledContent("Night now", value: pills(sum["now"] as? [String: Any], "Night Supplements"))
                    LabeledContent("Morning recommended", value: pills(sum["recommended"] as? [String: Any], "Morning Supplements"))
                    LabeledContent("Night recommended", value: pills(sum["recommended"] as? [String: Any], "Night Supplements"))
                    if let f = sum["formula"] as? String { Text(f).font(.caption).foregroundStyle(.secondary) }
                    if let a = sum["audit_headline"] as? String {
                        Text("Stack audit: " + a).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
            if !arr("moves").isEmpty {
                Section("Moves to balance it") {
                    ForEach(Array(arr("moves").enumerated()), id: \.offset) { _, m in moveRow(m) }
                }
            }
            slotSection("Recommended morning", arr("morning"))
            slotSection("Recommended night", arr("night"))
            if !arr("adds").isEmpty {
                Section("Worth adding (top picks only)") {
                    ForEach(Array(arr("adds").enumerated()), id: \.offset) { _, a in
                        VStack(alignment: .leading, spacing: 2) {
                            HStack {
                                Text(str(a, "name")).font(.callout.weight(.medium))
                                Spacer()
                                if let e = num(a, "expected") {
                                    Text(String(format: "%+.3f", e)).font(.caption.monospacedDigit()).foregroundStyle(Theme.good)
                                }
                            }
                            Text([str(a, "dose"), str(a, "slot"),
                                  num(a, "usd_per_day").map { String(format: "$%.2f a day", $0) } ?? ""]
                                .filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                            if !str(a, "reason").isEmpty { Text(str(a, "reason")).font(.caption2).foregroundStyle(.secondary) }
                        }
                        .padding(.vertical, 2)
                    }
                }
            }
            if !arr("drops").isEmpty {
                Section("Worth dropping") {
                    ForEach(Array(arr("drops").enumerated()), id: \.offset) { _, d in
                        NavigationLink { DiscoverySheet(item: DiscoveryItem(raw: d, change: true)) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(str(d, "product")).font(.callout.weight(.medium))
                                    Pill(text: str(d, "grade"), kind: .warn)
                                }
                                Text(str(d, "suggestion")).font(.caption).foregroundStyle(.secondary)
                                if !str(d, "reason").isEmpty {
                                    Text(str(d, "reason")).font(.caption2).foregroundStyle(.secondary)
                                }
                                if let m = num(d, "usd_per_month"), m != 0 {
                                    Text(m < 0 ? String(format: "Saves $%.0f/mo", -m) : String(format: "+$%.0f/mo", m))
                                        .font(.caption2).foregroundStyle(.secondary)
                                }
                                Text("Tap for the evidence: per-outcome effects, your data, papers")
                                    .font(.caption2).foregroundStyle(Theme.accent)
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
            }
            if !arr("drop_notes").isEmpty {
                Section("Drop ideas kept for now") {
                    ForEach(Array(arr("drop_notes").enumerated()), id: \.offset) { _, d in
                        NavigationLink { DiscoverySheet(item: DiscoveryItem(raw: d, change: true)) } label: {
                            VStack(alignment: .leading, spacing: 2) {
                                HStack(spacing: 6) {
                                    Text(str(d, "name")).font(.callout.weight(.medium))
                                    Pill(text: str(d, "grade"), kind: .info)
                                }
                                Text(str(d, "suggestion")).font(.caption).foregroundStyle(.secondary)
                                if !str(d, "reason").isEmpty {
                                    Text(str(d, "reason")).font(.caption2).foregroundStyle(.secondary)
                                }
                                if !str(d, "why_not").isEmpty {
                                    Text("Kept: " + str(d, "why_not")).font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            .padding(.vertical, 2)
                        }
                    }
                }
            }
            if !arr("held_back").isEmpty {
                Section("Left out: would not help, or could hurt") {
                    ForEach(Array(arr("held_back").enumerated()), id: \.offset) { _, h in
                        VStack(alignment: .leading, spacing: 2) {
                            Text(str(h, "name")).font(.caption.weight(.medium))
                            Text(str(h, "reason")).font(.caption2).foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if !arr("kept_other").isEmpty {
                Section("Outside morning / night (unchanged)") {
                    ForEach(Array(arr("kept_other").enumerated()), id: \.offset) { _, p in
                        LabeledContent(str(p, "product"), value: str(p, "with_event")).font(.caption)
                    }
                }
            }
        }
        .navigationTitle("Recommended stack")
        .navigationBarTitleDisplayMode(.inline)
        .trackScreen("Supplement recommended stack")
    }

    private func slotSection(_ title: String, _ rows: [[String: Any]]) -> some View {
        Section(title) {
            ForEach(Array(rows.enumerated()), id: \.offset) { _, r in
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(str(r, "product")).font(.caption.weight(.medium))
                        if r["moved"] as? Bool == true { Pill(text: "move from " + str(r, "from").replacingOccurrences(of: " Supplements", with: ""), kind: .info) }
                        Spacer()
                        Text("\(SupplementProducts.fmt(num(r, "units"))) \(str(r, "form"))".trimmingCharacters(in: .whitespaces))
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    ForEach(Array(((r["reasons"] as? [String]) ?? []).enumerated()), id: \.offset) { _, x in
                        Text(x).font(.caption2).foregroundStyle(.secondary)
                    }
                    ForEach(Array(((r["notes"] as? [String]) ?? []).enumerated()), id: \.offset) { _, x in
                        Text(x).font(.caption2).foregroundStyle(Theme.warn)
                    }
                }
            }
        }
    }

    private func moveRow(_ m: [String: Any]) -> some View {
        let id = Int(num(m, "product_id") ?? 0)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(str(m, "product")).font(.callout.weight(.medium))
                Spacer()
                if applied.contains(id) {
                    Pill(text: "moved", kind: .good)
                } else {
                    Button("Move to " + str(m, "to").replacingOccurrences(of: " Supplements", with: "")) {
                        Task { await apply(id: id, to: str(m, "to")) }
                    }
                    .font(.caption.weight(.semibold))
                }
            }
            Text(str(m, "from") + " → " + str(m, "to")).font(.caption).foregroundStyle(.secondary)
            ForEach(Array(((m["reasons"] as? [String]) ?? []).enumerated()), id: \.offset) { _, x in
                Text(x).font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 2)
    }

    private func apply(id: Int, to: String) async {
        do {
            _ = try await SupplementProducts.save(["id": id, "with": to], store.creds)
            applied.insert(id)
            error = nil
            await onMove()
        } catch {
            self.error = APIError.describe(error)
        }
    }
}
