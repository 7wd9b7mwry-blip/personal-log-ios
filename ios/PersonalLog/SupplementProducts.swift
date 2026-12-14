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
    @State private var loaded = false
    @State private var error: String?
    @State private var describe = false

    var body: some View {
        List {
            if let error { Text(error).foregroundStyle(.red).font(.footnote) }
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
        do { data = try await SupplementProducts.load(store.creds); error = nil } catch { self.error = error.localizedDescription }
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
        catch { self.error = error.localizedDescription }
    }

    private func load() async {
        do { data = try await SupplementProducts.load(store.creds); error = nil } catch { self.error = error.localizedDescription }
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
        } catch { self.error = error.localizedDescription }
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
        } catch { self.error = error.localizedDescription }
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
