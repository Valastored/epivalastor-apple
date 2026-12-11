import SwiftUI

// MARK: - Choix d'un agenda comme sur Zeus

struct ZeusChoice { let name: String; let url: String }

/// Choisir une classe, un prof ou une salle (comme sur Zeus) : ouvert directement sur ING1 PARIS.
struct ZeusPickerView: View {
    let token: String
    let onPick: (ZeusChoice) -> Void
    let onCancel: () -> Void

    @ObservedObject private var zeus = ZeusDirectory.shared
    @State private var kind: ZeusDirectory.Kind = .group
    @State private var query = ""
    @State private var stack: [ZeusDirectory.Group] = []

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("Choisir dans Zeus").font(.title3.bold())
                Spacer()
                Button("Annuler", action: onCancel).keyboardShortcut(.cancelAction)
            }
            .padding()

            Picker("", selection: $kind) {
                ForEach(ZeusDirectory.Kind.allCases) { Text($0.label).tag($0) }
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .padding(.horizontal)

            TextField("Rechercher", text: $query)
                .textFieldStyle(.roundedBorder)
                .padding()

            Divider()

            switch kind {
            case .group: groupsList
            case .teacher: teachersList
            case .room: roomsList
            }
        }
        .frame(width: 520, height: 560)
        .onAppear {
            // On démarre sur CYCLE INGENIEUR › ING1 PARIS ; la flèche permet de remonter
            if stack.isEmpty {
                let byId = Dictionary(uniqueKeysWithValues: zeus.groups.map { ($0.id, $0) })
                stack = [byId[31], byId[4]].compactMap { $0 }
            }
        }
    }

    private func pick(_ kind: ZeusDirectory.Kind, id: Int, name: String) {
        onPick(ZeusChoice(name: name, url: zeus.icsURL(kind: kind, id: id, token: token)))
    }

    // MARK: Classes (arborescence)

    private var groupsList: some View {
        let groups = zeus.groups
        let children = Dictionary(grouping: groups.filter { $0.parentId != nil }, by: { $0.parentId! })
        let byId = Dictionary(uniqueKeysWithValues: groups.map { ($0.id, $0) })
        let q = normalizeForSearch(query.trimmingCharacters(in: .whitespaces))

        return VStack(spacing: 0) {
            if q.isEmpty {
                // Fil d'Ariane + retour
                HStack(spacing: 8) {
                    Button { stack.removeLast() } label: { Image(systemName: "chevron.left") }
                        .disabled(stack.isEmpty)
                        .help("Revenir en arrière")
                    Text((["EPITA"] + stack.map { ZeusDirectory.cleanName($0.name) }).joined(separator: " › "))
                        .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.head)
                    Spacer()
                    if let current = stack.last {
                        Button("Choisir \(ZeusDirectory.cleanName(current.name))") {
                            pick(.group, id: current.id, name: ZeusDirectory.cleanName(current.name))
                        }
                    }
                }
                .padding(.horizontal)
                .padding(.vertical, 8)
                let parent = stack.last?.id ?? 1
                List(children[parent] ?? []) { g in
                    let hasChildren = !(children[g.id] ?? []).isEmpty
                    HStack {
                        Image(systemName: hasChildren ? "folder" : "person.2").foregroundStyle(Color.accentViolet)
                        Text(ZeusDirectory.cleanName(g.name))
                        Spacer()
                        Button("Choisir") { pick(.group, id: g.id, name: ZeusDirectory.cleanName(g.name)) }
                        if hasChildren {
                            Button { stack.append(g) } label: { Image(systemName: "chevron.right") }
                                .buttonStyle(.borderless)
                        }
                    }
                    .contentShape(Rectangle())
                    .onTapGesture(count: 2) { if hasChildren { stack.append(g) } }
                }
            } else {
                // Recherche à plat, avec le chemin de chaque groupe
                let matches = groups.filter { normalizeForSearch($0.name).contains(q) }.prefix(200)
                List(Array(matches)) { g in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(ZeusDirectory.cleanName(g.name))
                            Text(path(of: g, byId: byId)).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer()
                        Button("Choisir") { pick(.group, id: g.id, name: ZeusDirectory.cleanName(g.name)) }
                    }
                }
            }
        }
    }

    private func path(of g: ZeusDirectory.Group, byId: [Int: ZeusDirectory.Group]) -> String {
        var parts: [String] = []
        var p = g.parentId
        while let id = p, let node = byId[id] {
            parts.insert(ZeusDirectory.cleanName(node.name), at: 0)
            p = node.parentId
        }
        return parts.joined(separator: " › ")
    }

    // MARK: Profs

    private var teachersList: some View {
        let q = normalizeForSearch(query.trimmingCharacters(in: .whitespaces))
        let list = zeus.teachers.filter { q.isEmpty || normalizeForSearch($0.name).contains(q) }
        return List(list) { t in
            HStack {
                Image(systemName: "person").foregroundStyle(Color.accentViolet)
                Text(t.name)
                Spacer()
                Button("Choisir") { pick(.teacher, id: t.id, name: t.name) }
            }
        }
    }

    // MARK: Salles

    private var roomsList: some View {
        let q = normalizeForSearch(query.trimmingCharacters(in: .whitespaces))
        let list = zeus.rooms.filter { q.isEmpty || normalizeForSearch($0.name + " " + $0.campus + " " + $0.building).contains(q) }
            .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        return List(list) { r in
            HStack {
                Image(systemName: r.icon).foregroundStyle(Color.accentViolet)
                VStack(alignment: .leading) {
                    Text(r.name)
                    Text(([r.campus == "KB" ? "Kremlin-Bicêtre" : r.campus, r.building, r.typeLabel].filter { !$0.isEmpty }).joined(separator: " · "))
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Choisir") { pick(.room, id: r.id, name: r.name) }
            }
        }
    }
}

// MARK: - Salles libres

/// Salles libres (d'après les réservations Zeus), rangées par lieu. Le bouton « Lieu » ouvre le menu des lieux.
struct FreeRoomsView: View {
    @EnvironmentObject private var store: ScheduleStore
    @ObservedObject private var zeus = ZeusDirectory.shared

    @AppStorage("freeRoomsZones") private var zonesRaw = "Voltaire"
    @AppStorage("freeRoomsCollapsed") private var collapsedRaw = ""
    @State private var expanded: Set<String> = []
    @State private var showPlaces = false
    @State private var useNow = true
    @State private var when = Date()
    @State private var minMinutes = 60

    private var zones: Set<String> { Set(zonesRaw.split(separator: ",").map(String.init)) }
    private var collapsed: Set<String> { Set(collapsedRaw.split(separator: ",").map(String.init)) }
    private func setZones(_ z: Set<String>) { zonesRaw = ZeusDirectory.zones.filter { z.contains($0) }.joined(separator: ",") }

    var body: some View {
        let from = useNow ? store.now : when
        let _ = zeus.version
        let all = Dictionary(grouping: zeus.freeRooms(zones: Set(ZeusDirectory.zones), from: from, minMinutes: minMinutes),
                             by: { ZeusDirectory.zone(of: $0.room) })
        let shown = ZeusDirectory.zones.filter { zones.contains($0) }
        let total = shown.reduce(0) { $0 + (all[$1]?.count ?? 0) }

        VStack(alignment: .leading, spacing: 0) {
            // Barre du haut : lieu, moment, durée
            HStack(spacing: 12) {
                Button { showPlaces.toggle() } label: {
                    HStack(spacing: 8) {
                        Image(systemName: "mappin.and.ellipse").foregroundStyle(Color.accentViolet)
                        VStack(alignment: .leading, spacing: 0) {
                            Text("Lieu").font(.caption2).foregroundStyle(Color.accentViolet)
                            Text(shown.isEmpty ? "Aucun lieu choisi" : shown.joined(separator: ", ")).lineLimit(1)
                        }
                        Image(systemName: "chevron.down").font(.caption)
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 5)
                    .frame(minWidth: 220, alignment: .leading)
                    .background(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.secondary.opacity(0.5)))
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .popover(isPresented: $showPlaces, arrowEdge: .bottom) {
                    PlacesMenu(zones: zones, counts: all.mapValues(\.count), onChange: setZones)
                }

                Toggle("Maintenant", isOn: $useNow).toggleStyle(.checkbox)
                if !useNow {
                    DatePicker("", selection: $when).labelsHidden()
                }

                Picker("Libre au moins", selection: $minMinutes) {
                    Text("30 min").tag(30)
                    Text("1 h").tag(60)
                    Text("2 h").tag(120)
                    Text("3 h").tag(180)
                }
                .frame(width: 200)

                Spacer()
                Button {
                    Task { await zeus.sync(links: store.data.links, force: true) }
                } label: {
                    if zeus.syncing { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") }
                }
                .help("Mettre à jour les salles")
                .disabled(zeus.syncing)
            }
            .padding()

            if zeus.syncing {
                ProgressView(value: zeus.progress) {
                    Text("Mise à jour des salles et des profs… \(Int(zeus.progress * 100)) %").font(.caption)
                }
                .padding(.horizontal)
                .padding(.bottom, 8)
            }
            Divider()

            if !zeus.isReady {
                VStack(spacing: 12) {
                    Text(zeus.token(from: store.data.links) == nil
                         ? "Il faut un lien ICS de Zeus dans tes agendas pour connaître les salles libres."
                         : "Les salles ne sont pas encore téléchargées.")
                        .foregroundStyle(.secondary)
                    if !zeus.syncing && zeus.token(from: store.data.links) != nil {
                        Button("Télécharger les salles") { Task { await zeus.sync(links: store.data.links, force: true) } }
                            .buttonStyle(.borderedProminent).tint(.accentViolet)
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if shown.isEmpty {
                Text("Choisis au moins un lieu avec le bouton « Lieu ».")
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 8) {
                        Text("\(total) salle\(total > 1 ? "s" : "") libre\(total > 1 ? "s" : "")").font(.headline)
                        ForEach(shown, id: \.self) { zone in
                            zoneSection(zone, list: all[zone] ?? [])
                        }
                        if let last = zeus.lastSync {
                            Text("D'après les réservations Zeus · mis à jour \(Fmt.full(last).lowercased())")
                                .font(.caption).foregroundStyle(.secondary).padding(.top, 8)
                        }
                    }
                    .padding()
                    .frame(maxWidth: 760, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
            }
        }
        .frame(minWidth: 560, minHeight: 460)
        .navigationTitle("Salles libres")
        .task { await zeus.sync(links: store.data.links) }
    }

    @ViewBuilder
    private func zoneSection(_ zone: String, list: [ZeusDirectory.FreeRoom]) -> some View {
        let isCollapsed = collapsed.contains(zone)
        // En-tête : nom du lieu, nombre de libres, flèche pour replier
        Button {
            var c = collapsed
            if isCollapsed { c.remove(zone) } else { c.insert(zone) }
            collapsedRaw = c.sorted().joined(separator: ",")
        } label: {
            HStack(spacing: 8) {
                Text(zone).font(.headline).foregroundStyle(Color.accentViolet)
                Text("\(list.count) libre\(list.count > 1 ? "s" : "")").font(.caption).foregroundStyle(.secondary)
                Spacer()
                Image(systemName: isCollapsed ? "chevron.down" : "chevron.up").foregroundStyle(.secondary)
            }
            .padding(.top, 10)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)

        if !isCollapsed {
            if list.isEmpty {
                Text("Aucune salle libre ici.").font(.caption).foregroundStyle(.secondary)
            }
            let showAll = expanded.contains(zone)
            ForEach(showAll ? list : Array(list.prefix(3))) { r in FreeRoomRow(room: r) }
            if list.count > 3 {
                Button(showAll ? "Voir moins" : "Voir les \(list.count - 3) autres") {
                    if showAll { expanded.remove(zone) } else { expanded.insert(zone) }
                }
                .buttonStyle(.link)
            }
        }
    }
}

private struct FreeRoomRow: View {
    let room: ZeusDirectory.FreeRoom

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: room.room.icon)
                .foregroundStyle(Color.accentViolet)
                .frame(width: 34, height: 34)
                .background(RoundedRectangle(cornerRadius: 9).fill(Color.accentViolet.opacity(0.15)))
            VStack(alignment: .leading, spacing: 2) {
                Text(room.room.name).bold()
                Text([room.room.typeLabel, room.room.capacity > 0 ? "\(room.room.capacity) places" : ""].filter { !$0.isEmpty }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
                if let next = room.nextTitle, room.freeUntil != nil {
                    Text("Ensuite : \(next)").font(.caption).foregroundStyle(.secondary).lineLimit(1)
                }
            }
            Spacer()
            Text(room.freeUntil.map { "jusqu'à \(Fmt.time($0))" } ?? "toute la soirée")
                .font(.callout.weight(.semibold))
                .foregroundStyle(Color.green)
                .padding(.horizontal, 10)
                .padding(.vertical, 4)
                .background(Capsule().fill(Color.green.opacity(0.16)))
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 12).fill(Color.accentViolet.opacity(0.07)))
    }
}

/// Menu « Où chercher ? » : Paris en haut (5 choix), campus en région repliés plus bas.
private struct PlacesMenu: View {
    let zones: Set<String>
    let counts: [String: Int]
    let onChange: (Set<String>) -> Void
    @State private var regionsOpen = false

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Où chercher ?").font(.title3.bold()).padding(.bottom, 6)

            HStack {
                Text("PARIS").font(.caption.bold()).foregroundStyle(Color.accentViolet)
                Spacer()
                let all = ZeusDirectory.parisZones.allSatisfy { zones.contains($0) }
                Button(all ? "Tout décocher" : "Tout cocher") {
                    onChange(all ? zones.subtracting(ZeusDirectory.parisZones) : zones.union(ZeusDirectory.parisZones))
                }
                .buttonStyle(.link)
                .font(.caption)
            }
            ForEach(ZeusDirectory.parisZones, id: \.self) { z in
                option(z, sub: ZeusDirectory.kbZones.contains(z) ? "Kremlin-Bicêtre" : nil, indent: false)
            }

            Divider().padding(.vertical, 6)

            Button { withAnimation { regionsOpen.toggle() } } label: {
                HStack(spacing: 10) {
                    Image(systemName: "map").foregroundStyle(Color.accentViolet)
                    VStack(alignment: .leading, spacing: 0) {
                        Text("Autres campus (régions)")
                        Text(ZeusDirectory.regionZones.joined(separator: ", ")).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    Image(systemName: regionsOpen ? "chevron.up" : "chevron.down").foregroundStyle(.secondary)
                }
                .padding(.vertical, 6)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            if regionsOpen {
                ForEach(ZeusDirectory.regionZones, id: \.self) { z in option(z, sub: nil, indent: true) }
            }
        }
        .padding(16)
        .frame(width: 320)
        .onAppear { regionsOpen = zones.contains { ZeusDirectory.regionZones.contains($0) } }
    }

    private func option(_ name: String, sub: String?, indent: Bool) -> some View {
        let on = zones.contains(name)
        let count = counts[name] ?? 0
        return Button {
            onChange(on ? zones.subtracting([name]) : zones.union([name]))
        } label: {
            HStack(spacing: 10) {
                Image(systemName: on ? "checkmark.square.fill" : "square")
                    .foregroundStyle(on ? Color.accentViolet : .secondary)
                    .font(.title3)
                VStack(alignment: .leading, spacing: 0) {
                    Text(name).fontWeight(.medium)
                    if let sub { Text(sub).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer()
                Text("\(count) libre\(count > 1 ? "s" : "")").font(.caption.weight(.semibold))
                    .foregroundStyle(count > 0 ? Color.green : .secondary)
            }
            .padding(.vertical, 5)
            .padding(.horizontal, 8)
            .padding(.leading, indent ? 16 : 0)
            .background(RoundedRectangle(cornerRadius: 8).fill(on ? Color.accentViolet.opacity(0.14) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }
}
