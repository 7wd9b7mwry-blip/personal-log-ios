import SwiftUI

/// Edit a recipe by hand (public.app_recipe_get / app_recipe_foods / app_recipe_save; idea 12): each item's amount,
/// its order, remove one; add a food any recipe already uses (with a serving the logging knows), another recipe or
/// water; the category and the servings question. Habit markers (a caffeine dose with a drink) stay as they are.
struct RecipeEditView: View {
    @EnvironmentObject var store: Store
    @Environment(\.dismiss) private var dismiss
    let name: String
    var isNew = false   // a new recipe: named here, created on Save (public.app_recipe_create)
    @State private var newName = ""
    @State private var confirmDelete = false
    @State private var items: [[String: Any]] = []
    @State private var category = ""
    @State private var askServings = true
    @State private var prompt = ""
    @State private var foods: [[String: Any]] = []
    @State private var recipes: [String] = []
    @State private var adding = false
    @State private var search = ""
    @State private var error: String?
    @State private var saving = false

    var body: some View {
        Form {
            if let error { Text(error).foregroundStyle(.red).font(.footnote) }
            Section("Items") {
                ForEach(Array(items.enumerated()), id: \.offset) { i, it in row(i, it) }
                    .onDelete { items.remove(atOffsets: $0) }
                    .onMove { items.move(fromOffsets: $0, toOffset: $1) }
                Button("Add an item") { adding = true }
            }
            Section("Recipe") {
                if isNew { TextField("Name", text: $newName) }
                TextField("Category", text: $category)
                Toggle("Ask how many servings", isOn: $askServings)
                if askServings { TextField("Question", text: $prompt) }
            }
            if !isNew {
                Section {
                    Button("Delete recipe", role: .destructive) { confirmDelete = true }
                } footer: {
                    Text("What you logged with it stays logged.")
                }
            }
        }
        .confirmationDialog("Delete \(name)?", isPresented: $confirmDelete, titleVisibility: .visible) {
            Button("Delete", role: .destructive) { Task { await delete() } }
        }
        .navigationTitle(isNew ? "New recipe" : "Edit \(name)")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .topBarLeading) { EditButton() }
            ToolbarItem(placement: .confirmationAction) { Button(saving ? "Saving…" : "Save") { Task { await save() } }.disabled(saving) }
        }
        .sheet(isPresented: $adding) { addSheet }
        .task { await load() }
    }

    private func row(_ i: Int, _ it: [String: Any]) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(label(it))
                if let s = it["serving"] as? String { Text(s).font(.caption).foregroundStyle(.secondary) }
            }
            Spacer()
            if it["habit_prefix"] == nil {
                TextField("Amount", value: Binding(get: { amount(it) }, set: { setAmount(i, $0) }), format: .number)
                    .keyboardType(.decimalPad).multilineTextAlignment(.trailing).frame(width: 70)
                Text(it["water_fl_oz"] != nil ? "fl oz" : "×").foregroundStyle(.secondary)
            }
        }
    }

    private func label(_ it: [String: Any]) -> String {
        if let r = it["sub_recipe"] as? String { return "Recipe: \(r)" }
        if it["water_fl_oz"] != nil { return "Water" }
        if let h = it["habit_prefix"] as? String { return "Logs \(h) \((it["habit_value"] as? NSNumber)?.stringValue ?? "") \(it["habit_unit"] as? String ?? "")" }
        return it["title"] as? String ?? "?"
    }

    private func amount(_ it: [String: Any]) -> Double {
        ((it["water_fl_oz"] ?? it["count"]) as? NSNumber)?.doubleValue ?? 1
    }

    private func setAmount(_ i: Int, _ v: Double) {
        guard i < items.count else { return }
        if items[i]["water_fl_oz"] != nil { items[i]["water_fl_oz"] = v } else { items[i]["count"] = v }
    }

    private var addSheet: some View {
        NavigationStack {
            List {
                Section {
                    Button("Water (8 fl oz)") { items.append(["water_fl_oz": 8]); adding = false }
                }
                Section("Foods in your recipes") {
                    ForEach(Array(foods.filter { search.isEmpty || ($0["title"] as? String ?? "").localizedCaseInsensitiveContains(search) }.enumerated()),
                            id: \.offset) { _, f in
                        Button {
                            items.append(["food_id": f["food_id"] ?? "", "title": f["title"] ?? "", "serving": f["serving"] ?? NSNull(), "count": 1])
                            adding = false
                        } label: {
                            VStack(alignment: .leading) {
                                Text(f["title"] as? String ?? "?")
                                Text(f["serving"] as? String ?? "").font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                }
                Section("Other recipes") {
                    ForEach(recipes.filter { $0 != name && (search.isEmpty || $0.localizedCaseInsensitiveContains(search)) }, id: \.self) { r in
                        Button(r) { items.append(["sub_recipe": r, "count": 1]); adding = false }
                    }
                }
            }
            .searchable(text: $search)
            .navigationTitle("Add")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { adding = false } } }
        }
    }

    private func load() async {
        do {
            let api = API(creds: store.creds)
            if !isNew {
                let d = try await api.rpc("app_recipe_get", json: ["p_name": name])
                if let r = try JSONSerialization.jsonObject(with: d) as? [String: Any] {
                    items = r["items"] as? [[String: Any]] ?? []
                    category = r["category"] as? String ?? ""
                    askServings = r["ask_servings"] as? Bool ?? true
                    prompt = r["servings_prompt"] as? String ?? ""
                }
            }
            let f = try await api.rpc("app_recipe_foods")
            if let j = try JSONSerialization.jsonObject(with: f) as? [String: Any] {
                foods = j["foods"] as? [[String: Any]] ?? []
                recipes = j["recipes"] as? [String] ?? []
            }
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func delete() async {
        do {
            _ = try await API(creds: store.creds).rpc("app_recipe_delete", json: ["p_name": name])
            await store.refresh()
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }

    private func save() async {
        saving = true
        defer { saving = false }
        do {
            var p: [String: Any] = ["name": isNew ? newName : name, "items": items.map { $0.filter { !($0.value is NSNull) } },
                                    "ask_servings": askServings]
            if !category.isEmpty { p["category"] = category }
            if askServings { p["servings_prompt"] = prompt.isEmpty ? "How many?" : prompt }
            _ = try await API(creds: store.creds).rpc(isNew ? "app_recipe_create" : "app_recipe_save", json: ["p": p])
            await store.refresh()   // the recipe list the Log tab uses
            dismiss()
        } catch {
            self.error = error.localizedDescription
        }
    }
}
