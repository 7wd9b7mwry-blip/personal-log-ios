import SwiftUI

/// Add or edit a chore group (public.app_chore_group_save): its schedule and window, its tasks in order. Deleting it
/// keeps the tasks, each back on its own schedule.
struct ChoreGroupEditView: View {
    @ObservedObject private var chores = Chores.shared
    @Environment(\.dismiss) private var dismiss
    @State var group: ChoreGroup
    @State private var mode = "every"     // every | weekdays
    @State private var hasAfter = false
    @State private var hasBy = false
    @State private var confirmDelete = false

    private let weekdayNames = [(1, "M"), (2, "T"), (3, "W"), (4, "T"), (5, "F"), (6, "S"), (7, "S")]

    private var byId: [Int: Chore] {
        Dictionary(chores.chores.compactMap { c in c.id.map { ($0, c) } }, uniquingKeysWith: { a, _ in a })
    }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $group.name)
                    HStack {
                        TextField("Zone", text: $group.room)
                        Menu {
                            ForEach(chores.zones + Array(Set(chores.rooms).subtracting(chores.zones)).sorted(),
                                    id: \.self) { r in Button(r) { group.room = r } }
                        } label: { Image(systemName: "chevron.down.circle") }
                    }
                }
                Section {
                    Picker("Repeat", selection: $mode) {
                        Text("Every").tag("every")
                        Text("Weekdays").tag("weekdays")
                    }
                    .pickerStyle(.segmented)
                    if mode == "every" {
                        Stepper(group.everyDays.map { $0 == 1 ? "Daily" : "Every \(Fmt.amount($0)) days" } ?? "Every day",
                                value: Binding(get: { group.everyDays ?? 7 }, set: { group.everyDays = $0 }), in: 1...180, step: 1)
                    } else {
                        HStack {
                            ForEach(weekdayNames, id: \.0) { d in
                                let on = group.weekdays.contains(d.0)
                                Button(d.1) {
                                    if on { group.weekdays.removeAll { $0 == d.0 } } else { group.weekdays.append(d.0) }
                                }
                                .frame(maxWidth: .infinity)
                                .padding(.vertical, 6)
                                .background(on ? Color.accentColor : Color(.secondarySystemBackground), in: Circle())
                                .foregroundStyle(on ? Color.white : Color.primary)
                                .buttonStyle(.plain)
                            }
                        }
                        Toggle("Just one of these days a week", isOn: Binding(get: { (group.everyDays ?? 0) >= 2 },
                                                                              set: { group.everyDays = $0 ? 7 : nil }))
                    }
                } header: { Text("How often") } footer: {
                    Text("Its tasks are due together on this schedule; their own repeat is ignored while they're in the group.")
                }
                Section {
                    Toggle("After a time", isOn: $hasAfter)
                    if hasAfter {
                        DatePicker("After", selection: Binding(get: { ChoreTime.clock(group.afterTime ?? "05:00") },
                                                               set: { group.afterTime = ChoreTime.hhmm($0) }),
                                   displayedComponents: .hourAndMinute)
                    }
                    Toggle("By a time", isOn: $hasBy)
                    if hasBy {
                        DatePicker("By", selection: Binding(get: { ChoreTime.clock(group.byTime ?? "11:00") },
                                                            set: { group.byTime = ChoreTime.hhmm($0) }),
                                   displayedComponents: .hourAndMinute)
                    }
                } header: { Text("Window") } footer: {
                    Text("Tasks without a window of their own take this one.")
                }
                Section {
                    if group.members.isEmpty { Text("No tasks yet").foregroundStyle(.secondary) }
                    ForEach(Array(group.members.enumerated()), id: \.element) { i, cid in
                        HStack {
                            Text("\(i + 1).").foregroundStyle(.secondary).monospacedDigit()
                            VStack(alignment: .leading, spacing: 1) {
                                let member: Chore? = byId[cid]
                                let on: Bool = member?.active ?? true
                                Text(member?.name ?? "Task \(cid)").foregroundStyle(on ? Color.primary : Color.secondary)
                                Text(memberLine(byId[cid])).font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button { move(i, by: -1) } label: { Image(systemName: "chevron.up") }
                                .buttonStyle(.borderless).disabled(i == 0)
                            Button { move(i, by: 1) } label: { Image(systemName: "chevron.down") }
                                .buttonStyle(.borderless).disabled(i == group.members.count - 1)
                        }
                        .swipeActions {
                            Button("Remove", role: .destructive) { group.members.remove(at: i) }
                        }
                        .swipeActions(edge: .leading) {
                            if let m = byId[cid] {
                                Button(m.active ? "Turn off" : "Turn on") { setActive(m, !m.active) }.tint(m.active ? .gray : .green)
                            }
                        }
                        .contextMenu {
                            if let m = byId[cid] {
                                Button(m.active ? "Turn off" : "Turn on") { setActive(m, !m.active) }
                            }
                        }
                    }
                    let others = chores.chores.filter { c in c.id.map { !group.members.contains($0) } ?? false }
                        .sorted { $0.name < $1.name }
                    Menu {
                        ForEach(others) { c in
                            let moves: Bool = c.groupId != nil && c.groupId != group.id
                            Button(moves ? c.name + " (moves from its group)" : c.name) {
                                if let id = c.id { group.members.append(id) }
                            }
                        }
                    } label: { Label("Add a task", systemImage: "plus.circle") }
                } header: { Text("Tasks, in order") } footer: {
                    Text("Due on the same day, the first first. Each can be done on its own or by its own rule (a photo, a scan); the group is done when all its active tasks are. Swipe right to turn one on or off (saved at once), left to take it out (it stays as a task on its own).")
                }
                Section {
                    Toggle("Active", isOn: $group.active)
                    TextField("Notes", text: $group.notes, axis: .vertical)
                }
                if group.id != nil {
                    Section {
                        Button("Delete group", role: .destructive) { confirmDelete = true }
                    } footer: { Text("Its tasks stay, each back on its own schedule.") }
                }
            }
            .navigationTitle(group.id == nil ? "New group" : group.name)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        var g = group
                        if mode == "every" {
                            g.weekdays = []
                            if g.everyDays == nil { g.everyDays = 7 }
                        }
                        if !hasAfter { g.afterTime = nil }
                        if !hasBy { g.byTime = nil }
                        Task { await chores.saveGroup(g); dismiss() }
                    }
                    .disabled(group.name.trimmingCharacters(in: .whitespaces).isEmpty
                              || (mode == "weekdays" && group.weekdays.isEmpty))
                }
            }
            .confirmationDialog("Delete \(group.name)?", isPresented: $confirmDelete) {
                Button("Delete group", role: .destructive) { Task { await chores.deleteGroup(group); dismiss() } }
            }
            .onAppear {
                mode = group.weekdays.isEmpty ? "every" : "weekdays"
                hasAfter = group.afterTime != nil
                hasBy = group.byTime != nil
            }
        }
    }

    /// A member on or off right away (an "off" one stays in the group, not scheduled).
    private func setActive(_ c: Chore, _ on: Bool) {
        var x = c
        x.active = on
        Task { await chores.save(x) }
    }

    private func move(_ i: Int, by d: Int) {
        let j = i + d
        guard group.members.indices.contains(j) else { return }
        group.members.swapAt(i, j)
    }

    /// "4 min · done when Urine Strip photo taken" / "off"
    private func memberLine(_ c: Chore?) -> String {
        guard let c else { return "" }
        var parts = ["\(c.minutes) min"]
        if let d = c.done { parts.append("done when " + d.summary(chores.sensors)) }
        if c.hasMeasures { parts.append("\(c.measureCount) numbers") }
        if let l = c.lastDone { parts.append("last " + Fmt.ago(l)) }
        if !c.active { parts.append("off") }
        return parts.joined(separator: " · ")
    }
}
