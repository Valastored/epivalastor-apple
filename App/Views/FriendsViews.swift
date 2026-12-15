import SwiftUI
import AppKit
import CoreImage.CIFilterBuiltins

// MARK: - Fonctions qu'on peut cacher

/// Fonctions de la barre d'outils que chacun peut cacher (Réglages › Fonctions). Rien n'est supprimé.
enum AppFeature: String, CaseIterable, Identifiable {
    case friends, freeRooms, stats, search, calendar
    var id: String { rawValue }

    var title: String {
        switch self {
        case .friends: return "Mes potes"
        case .freeRooms: return "Salles libres"
        case .stats: return "Statistiques"
        case .search: return "Recherche"
        case .calendar: return "Mini-calendrier"
        }
    }

    var desc: String {
        switch self {
        case .friends: return "Voir où sont tes potes et vos créneaux communs"
        case .freeRooms: return "Trouver une salle vide maintenant"
        case .stats: return "Heures de cours par matière"
        case .search: return "Chercher un cours, une salle, un prof"
        case .calendar: return "Sauter directement à une date"
        }
    }

    var icon: String {
        switch self {
        case .friends: return "person.2"
        case .freeRooms: return "door.left.hand.open"
        case .stats: return "chart.bar"
        case .search: return "magnifyingglass"
        case .calendar: return "calendar"
        }
    }

    static let storageKey = "hiddenFeatures"

    static func hidden(_ raw: String) -> Set<String> { Set(raw.split(separator: ",").map(String.init)) }
    static func isOn(_ f: AppFeature, raw: String) -> Bool { !hidden(raw).contains(f.rawValue) }
    static func set(_ f: AppFeature, on: Bool, raw: inout String) {
        var h = hidden(raw)
        if on { h.remove(f.rawValue) } else { h.insert(f.rawValue) }
        raw = AppFeature.allCases.filter { h.contains($0.rawValue) }.map(\.rawValue).joined(separator: ",")
    }
}

/// Onglet « Fonctions » des réglages.
struct FeaturesSettings: View {
    @EnvironmentObject private var store: ScheduleStore
    @AppStorage(AppFeature.storageKey) private var hiddenRaw = ""
    @AppStorage("showNextBanner") private var showNextBanner = true

    var body: some View {
        Form {
            Section {
                Text("Cache ce qui ne te sert pas. Une fonction cachée disparaît de la barre d'outils, rien n'est supprimé.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Section("Barre d'outils") {
                ForEach(AppFeature.allCases) { f in
                    row(f.icon, f.title, f.desc, isOn: Binding(
                        get: { AppFeature.isOn(f, raw: hiddenRaw) },
                        set: { AppFeature.set(f, on: $0, raw: &hiddenRaw) }))
                }
            }
            Section("Affichage") {
                row("paintpalette", "Couleurs par jour", "Chaque jour de la semaine a sa couleur",
                    isOn: Binding(get: { store.data.colorByDay }, set: { store.setColorByDay($0) }))
                row("rectangle.bottomthird.inset.filled", "Bandeau du prochain cours", "La pastille en bas de la fenêtre",
                    isOn: $showNextBanner)
            }
            Section {
                Button {
                    hiddenRaw = ""
                    showNextBanner = true
                    if !store.data.colorByDay { store.setColorByDay(true) }
                } label: {
                    Label("Tout réafficher", systemImage: "eye")
                }
                .disabled(hiddenRaw.isEmpty && showNextBanner && store.data.colorByDay)
            }
        }
        .formStyle(.grouped)
    }

    private func row(_ icon: String, _ title: String, _ desc: String, isOn: Binding<Bool>) -> some View {
        Toggle(isOn: isOn) {
            HStack(spacing: 10) {
                Image(systemName: icon)
                    .frame(width: 22)
                    .foregroundStyle(isOn.wrappedValue ? Color.accentViolet : .secondary)
                VStack(alignment: .leading, spacing: 1) {
                    Text(title).fontWeight(.semibold)
                    Text(desc).font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .toggleStyle(.switch)
    }
}

// MARK: - Mes potes : données

struct Friend: Codable, Identifiable, Hashable {
    var id = UUID()
    var name: String
    var className: String
    var url: String
}

/// Potes + cache de leurs cours (pour voir où ils sont même sans réseau).
@MainActor
final class FriendsStore: ObservableObject {
    static let shared = FriendsStore()

    @Published private(set) var friends: [Friend] = []
    @Published private(set) var events: [UUID: [Course]] = [:]
    @Published private(set) var refreshing = false

    static let qrPrefix = "EPIVALASTOR-POTE"
    private static let friendsKey = "friends"
    private static let myNameKey = "friendsMyName"

    private var cacheURL: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("EpiValastor", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent("friends_cache.json")
    }

    private init() {
        if let raw = UserDefaults.standard.data(forKey: Self.friendsKey),
           let list = try? JSONDecoder().decode([Friend].self, from: raw) {
            friends = list
        }
        if let raw = try? Data(contentsOf: cacheURL),
           let cache = try? JSONDecoder().decode([UUID: [Course]].self, from: raw) {
            events = cache
        }
    }

    var myName: String {
        get { UserDefaults.standard.string(forKey: Self.myNameKey) ?? "" }
        set { UserDefaults.standard.set(newValue, forKey: Self.myNameKey); objectWillChange.send() }
    }

    private func saveFriends() {
        if let raw = try? JSONEncoder().encode(friends) { UserDefaults.standard.set(raw, forKey: Self.friendsKey) }
    }

    private func saveCache() {
        if let raw = try? JSONEncoder().encode(events) { try? raw.write(to: cacheURL) }
    }

    func add(name: String, className: String, url: String) {
        let f = Friend(name: name.trimmingCharacters(in: .whitespaces), className: className, url: url)
        friends.append(f)
        saveFriends()
        Task { await refresh(only: f) }
    }

    func remove(_ f: Friend) {
        friends.removeAll { $0.id == f.id }
        events[f.id] = nil
        saveFriends()
        saveCache()
    }

    /// Texte du QR code (le même que sur Android) : préfixe | prénom | classe | lien ICS.
    static func qrPayload(name: String, className: String, url: String) -> String {
        [qrPrefix, name, className, url].joined(separator: "|")
    }

    static func parse(_ text: String) -> (name: String, className: String, url: String)? {
        let p = text.trimmingCharacters(in: .whitespacesAndNewlines).components(separatedBy: "|")
        guard p.count >= 4, p[0] == qrPrefix else { return nil }
        return (p[1], p[2], p[3...].joined(separator: "|"))
    }

    func refresh(only: Friend? = nil) async {
        refreshing = true
        defer { refreshing = false }
        let targets = only.map { [$0] } ?? friends
        await withTaskGroup(of: (UUID, [Course]?).self) { group in
            for f in targets {
                group.addTask { (f.id, await Self.fetch(f)) }
            }
            for await (id, list) in group {
                if let list { events[id] = list }
            }
        }
        saveCache()
    }

    nonisolated private static func fetch(_ f: Friend) async -> [Course]? {
        guard let url = URL(string: f.url.replacingOccurrences(of: "webcal://", with: "https://")) else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 30
        guard let (raw, response) = try? await URLSession.shared.data(for: request),
              let http = response as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let text = String(data: raw, encoding: .utf8) ?? String(data: raw, encoding: .isoLatin1),
              text.contains("BEGIN:VCALENDAR")
        else { return nil }
        return ICSParser.parse(text).map {
            Course(title: $0.title, details: $0.details, location: $0.location, start: $0.start, end: $0.end,
                   colorHex: "", calendarName: f.name, eventKey: $0.key)
        }
        .filter { !$0.isHoliday }
        .sorted { $0.start < $1.start }
    }

    enum State { case inClass, free, noClass }
    struct Status { let state: State; let current: Course?; let next: Course? }

    func status(_ f: Friend, at now: Date) -> Status {
        let list = events[f.id] ?? []
        let current = list.first { $0.start <= now && now < $0.end }
        let next = list.first { $0.start > now }
        if let current { return Status(state: .inClass, current: current, next: next) }
        if let next, Calendar.current.isDate(next.start, inSameDayAs: now) { return Status(state: .free, current: nil, next: next) }
        return Status(state: .noClass, current: nil, next: next)
    }

    func inClassCount(at now: Date) -> Int { friends.filter { status($0, at: now).state == .inClass }.count }

    /// Créneaux d'au moins `minMinutes` où tout le monde est libre, en semaine de 8 h à 19 h, sur 7 jours.
    static func commonSlots(busy: [(Date, Date)], now: Date, minMinutes: Double = 60) -> [(start: Date, end: Date)] {
        var out: [(start: Date, end: Date)] = []
        let cal = Calendar.current
        let today = cal.startOfDay(for: now)
        for d in 0..<7 {
            guard let day = cal.date(byAdding: .day, value: d, to: today) else { continue }
            let wd = cal.component(.weekday, from: day)
            if wd == 1 || wd == 7 { continue }
            guard let open = cal.date(bySettingHour: 8, minute: 0, second: 0, of: day),
                  let close = cal.date(bySettingHour: 19, minute: 0, second: 0, of: day) else { continue }
            var from = max(open, now)
            if from >= close { continue }
            let dayBusy = busy.filter { $0.0 < close && $0.1 > from }.sorted { $0.0 < $1.0 }
            for (s, e) in dayBusy {
                if s.timeIntervalSince(from) >= minMinutes * 60 { out.append((from, s)) }
                if e > from { from = e }
            }
            if close.timeIntervalSince(from) >= minMinutes * 60 { out.append((from, close)) }
        }
        return out
    }
}

// MARK: - Mes potes : fenêtre

struct FriendsView: View {
    @EnvironmentObject private var store: ScheduleStore
    @ObservedObject private var friendsStore = FriendsStore.shared
    @State private var tab = 0
    @State private var showAdd = false
    @State private var showQR = false
    @State private var opened: Friend?

    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) {
                Text("Maintenant").tag(0)
                Text("Créneaux communs").tag(1)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            .frame(width: 320)
            .padding(12)
            Divider()

            if friendsStore.friends.isEmpty {
                empty
            } else if tab == 0 {
                NowList(now: store.now) { opened = $0 }
            } else {
                CommonSlotsList()
            }
        }
        .frame(minWidth: 460, minHeight: 480)
        .navigationTitle("Mes potes")
        .toolbar {
            ToolbarItemGroup(placement: .primaryAction) {
                Button { showQR = true } label: { Image(systemName: "qrcode") }
                    .help("Mon QR code")
                Button { Task { await friendsStore.refresh() } } label: {
                    if friendsStore.refreshing { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") }
                }
                .help("Actualiser")
                .disabled(friendsStore.refreshing)
                Button { showAdd = true } label: { Image(systemName: "person.badge.plus") }
                    .help("Ajouter un pote")
            }
        }
        .sheet(isPresented: $showAdd) { AddFriendSheet { showAdd = false } }
        .sheet(isPresented: $showQR) { MyQRSheet { showQR = false } }
        .sheet(item: $opened) { f in FriendTimetableSheet(friend: f) { opened = nil } }
        .task { if !friendsStore.friends.isEmpty { await friendsStore.refresh() } }
    }

    private var empty: some View {
        VStack(spacing: 12) {
            Image(systemName: "person.2").font(.system(size: 44)).foregroundStyle(Color.accentViolet)
            Text("Aucun pote pour l'instant").font(.title3.bold())
            Text("Ajoute un pote avec son prénom et sa classe, ou colle le code de son QR.")
                .foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button("Ajouter un pote") { showAdd = true }
                .buttonStyle(.borderedProminent).tint(.accentViolet)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

private struct NowList: View {
    @ObservedObject private var friendsStore = FriendsStore.shared
    let now: Date
    let onOpen: (Friend) -> Void

    var body: some View {
        let statuses = friendsStore.friends.map { ($0, friendsStore.status($0, at: now)) }
        let groups: [(FriendsStore.State, String, Color)] = [(.inClass, "En cours", .red), (.free, "Libres", .green), (.noClass, "Pas cours", .gray)]
        List {
            ForEach(groups, id: \.1) { group in
                let (state, label, color) = group
                let list = statuses.filter { $0.1.state == state }
                if !list.isEmpty {
                    Section {
                        ForEach(list, id: \.0.id) { item in
                            FriendRow(friend: item.0, status: item.1, color: color)
                                .contentShape(Rectangle())
                                .onTapGesture { onOpen(item.0) }
                        }
                    } header: {
                        HStack(spacing: 6) {
                            Circle().fill(color).frame(width: 8, height: 8)
                            Text("\(label) · \(list.count)").font(.caption.bold()).foregroundStyle(color)
                        }
                    }
                }
            }
        }
    }
}

private struct FriendRow: View {
    let friend: Friend
    let status: FriendsStore.Status
    let color: Color

    var body: some View {
        HStack(spacing: 12) {
            Text(String(friend.name.prefix(2)).uppercased())
                .font(.callout.bold())
                .foregroundStyle(color)
                .frame(width: 38, height: 38)
                .background(Circle().fill(color.opacity(0.18)))
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(friend.name).fontWeight(.semibold)
                    if !friend.className.isEmpty { Text(friend.className).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
                }
                line.font(.callout).lineLimit(1)
                if let badge { Text(badge).font(.caption).foregroundStyle(color).lineLimit(1) }
            }
            Spacer()
            Image(systemName: "chevron.right").foregroundStyle(.tertiary)
        }
        .padding(.vertical, 3)
    }

    private var line: Text {
        switch status.state {
        case .inClass:
            let c = status.current!
            return c.displayLocation.isEmpty ? Text(c.title)
                : Text("\(Image(systemName: "door.left.hand.closed")) \(c.title) · \(c.displayLocation)")
        case .free:
            return Text("\(Image(systemName: "clock")) Libre jusqu'à \(Fmt.time(status.next!.start))")
        case .noClass:
            guard let n = status.next else { return Text("Rien de prévu") }
            return Text("\(Image(systemName: "calendar")) Prochain cours \(Fmt.dayShort(n.start)) à \(Fmt.time(n.start))")
        }
    }

    private var badge: String? {
        switch status.state {
        case .inClass: return "jusqu'à \(Fmt.time(status.current!.end))"
        case .free: return "puis \(status.next!.title)"
        case .noClass: return nil
        }
    }
}

private struct CommonSlotsList: View {
    @EnvironmentObject private var store: ScheduleStore
    @ObservedObject private var friendsStore = FriendsStore.shared
    @ObservedObject private var zeus = ZeusDirectory.shared
    @AppStorage("freeRoomsZones") private var zonesRaw = "Voltaire"
    @State private var excluded: Set<UUID> = []

    var body: some View {
        let now = store.now
        let selected = friendsStore.friends.filter { !excluded.contains($0.id) }
        let busy = store.visible.filter { !$0.isHoliday }.map { ($0.start, $0.end) }
            + selected.flatMap { (friendsStore.events[$0.id] ?? []).map { ($0.start, $0.end) } }
        let slots = FriendsStore.commonSlots(busy: busy, now: now)
        let zones = Set(zonesRaw.split(separator: ",").map(String.init))

        VStack(spacing: 0) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 6) {
                    Label("Moi", systemImage: "person").font(.callout)
                        .padding(.horizontal, 10).padding(.vertical, 4)
                        .background(Capsule().fill(Color.accentViolet.opacity(0.2)))
                    ForEach(friendsStore.friends) { f in
                        let on = !excluded.contains(f.id)
                        Button {
                            if on { excluded.insert(f.id) } else { excluded.remove(f.id) }
                        } label: {
                            Text(f.name).font(.callout)
                                .padding(.horizontal, 10).padding(.vertical, 4)
                                .background(Capsule().fill(on ? Color.accentViolet.opacity(0.2) : Color.secondary.opacity(0.1)))
                                .foregroundStyle(on ? .primary : .secondary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
            }
            Divider()
            if slots.isEmpty {
                Text("Aucun créneau d'au moins une heure en commun cette semaine.")
                    .foregroundStyle(.secondary).padding(30)
                Spacer()
            } else {
                List {
                    ForEach(Dictionary(grouping: slots) { Calendar.current.startOfDay(for: $0.start) }.sorted { $0.key < $1.key }, id: \.key) { entry in
                        Section(Fmt.dayLong(entry.key)) {
                            ForEach(entry.value, id: \.start) { s in
                                let mins = Int(s.end.timeIntervalSince(s.start) / 60)
                                let room = zeus.freeRooms(zones: zones, from: s.start, minMinutes: min(mins, 120)).first?.room.name
                                HStack {
                                    Image(systemName: "clock").foregroundStyle(.green)
                                    Text("\(Fmt.time(s.start)) – \(Fmt.time(s.end))").fontWeight(.semibold)
                                    Text(mins >= 120 ? "\(mins / 60) h libres" : "\(mins) min libres").foregroundStyle(.secondary)
                                    Spacer()
                                    if let room {
                                        Text("\(Image(systemName: "door.left.hand.closed")) \(room)").foregroundStyle(.secondary).lineLimit(1)
                                    }
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

// MARK: - Ajouter un pote

private struct AddFriendSheet: View {
    @EnvironmentObject private var store: ScheduleStore
    let onClose: () -> Void
    @State private var name = ""
    @State private var choice: ZeusChoice?
    @State private var picking = false
    @State private var code = ""

    var body: some View {
        let token = ZeusDirectory.shared.token(from: store.data.links)
        let parsed = FriendsStore.parse(code)
        VStack(alignment: .leading, spacing: 14) {
            Label("Ajouter un pote", systemImage: "person.badge.plus").font(.title3.bold())
            TextField("Prénom", text: $name).textFieldStyle(.roundedBorder)
            Button {
                picking = true
            } label: {
                Label(choice?.name ?? "Choisir sa classe…", systemImage: "graduationcap")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .disabled(token == nil)
            if token == nil {
                Text("Ajoute d'abord ton emploi du temps Zeus pour pouvoir choisir une classe.").font(.caption).foregroundStyle(.secondary)
            }
            Divider()
            Text("Ou colle le code de son QR (sur Android : Mes potes › QR code)").font(.caption).foregroundStyle(.secondary)
            TextField("EPIVALASTOR-POTE|…", text: $code).textFieldStyle(.roundedBorder)
            if !code.isEmpty && parsed == nil {
                Text("Ce code ne vient pas d'EpiValastor.").font(.caption).foregroundStyle(.red)
            }
            HStack {
                Spacer()
                Button("Annuler", action: onClose).keyboardShortcut(.cancelAction)
                Button("Ajouter") {
                    if let p = parsed {
                        FriendsStore.shared.add(name: name.isEmpty ? p.name : name, className: p.className, url: p.url)
                    } else if let c = choice {
                        FriendsStore.shared.add(name: name, className: c.name, url: c.url)
                    }
                    onClose()
                }
                .keyboardShortcut(.defaultAction)
                .disabled(parsed == nil && (name.trimmingCharacters(in: .whitespaces).isEmpty || choice == nil))
            }
        }
        .padding(20)
        .frame(width: 420)
        .sheet(isPresented: $picking) {
            if let token {
                ZeusPickerView(token: token) { c in choice = c; picking = false } onCancel: { picking = false }
            }
        }
    }
}

// MARK: - Mon QR code

private struct MyQRSheet: View {
    @EnvironmentObject private var store: ScheduleStore
    let onClose: () -> Void
    @State private var name = FriendsStore.shared.myName

    var body: some View {
        let link = store.data.links.first
        let payload = link.map { FriendsStore.qrPayload(name: name.trimmingCharacters(in: .whitespaces), className: $0.name, url: $0.url) }
        VStack(spacing: 14) {
            Text("Mon QR code").font(.title3.bold())
            TextField("Ton prénom", text: $name).textFieldStyle(.roundedBorder)
            if link == nil {
                Text("Ajoute d'abord ton emploi du temps.").foregroundStyle(.secondary)
            } else if name.trimmingCharacters(in: .whitespaces).isEmpty {
                Text("Entre ton prénom pour afficher le QR code.").foregroundStyle(.secondary)
            } else if let payload, let image = Self.qr(payload) {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
                    .frame(width: 220, height: 220)
                    .padding(10)
                    .background(RoundedRectangle(cornerRadius: 12).fill(.white))
                Text("Ton pote le scanne depuis Mes potes › Ajouter sur Android.").font(.caption).foregroundStyle(.secondary)
                Button {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(payload, forType: .string)
                } label: {
                    Label("Copier le code (pour un Mac)", systemImage: "doc.on.doc")
                }
            }
            HStack {
                Spacer()
                Button("Fermer") { FriendsStore.shared.myName = name; onClose() }.keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 360)
    }

    static func qr(_ text: String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 8, y: 8)) else { return nil }
        let rep = NSCIImageRep(ciImage: output)
        let image = NSImage(size: rep.size)
        image.addRepresentation(rep)
        return image
    }
}

// MARK: - Emploi du temps d'un pote

private struct FriendTimetableSheet: View {
    @EnvironmentObject private var store: ScheduleStore
    @ObservedObject private var friendsStore = FriendsStore.shared
    let friend: Friend
    let onClose: () -> Void
    @State private var confirm = false

    var body: some View {
        let now = store.now
        let today = Calendar.current.startOfDay(for: now)
        let limit = Calendar.current.date(byAdding: .day, value: 7, to: today)!
        let week = (friendsStore.events[friend.id] ?? []).filter { $0.start >= today && $0.start < limit }
        let byDay = Dictionary(grouping: week) { Calendar.current.startOfDay(for: $0.start) }.sorted { $0.key < $1.key }

        VStack(spacing: 0) {
            HStack {
                VStack(alignment: .leading) {
                    Text(friend.name).font(.title2.bold())
                    if !friend.className.isEmpty { Text(friend.className).foregroundStyle(.secondary) }
                }
                Spacer()
                Button(role: .destructive) { confirm = true } label: { Label("Retirer", systemImage: "person.badge.minus") }
                Button("Fermer", action: onClose).keyboardShortcut(.cancelAction)
            }
            .padding()
            Divider()
            if week.isEmpty {
                Text("Pas de cours dans les 7 prochains jours.").foregroundStyle(.secondary).padding(30)
                Spacer()
            } else {
                List {
                    ForEach(byDay, id: \.key) { entry in
                        Section(Fmt.dayLong(entry.key)) {
                            ForEach(entry.value) { c in
                                let live = c.start <= now && now < c.end
                                HStack(spacing: 10) {
                                    RoundedRectangle(cornerRadius: 2).fill(live ? Color.red : Color.accentViolet).frame(width: 5)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text("\(Fmt.time(c.start)) – \(Fmt.time(c.end))").font(.caption.bold())
                                        Text(c.title).fontWeight(.semibold).lineLimit(2)
                                        if !c.displayLocation.isEmpty {
                                            Text("\(Image(systemName: "door.left.hand.closed")) \(c.displayLocation)").font(.caption).foregroundStyle(.secondary)
                                        }
                                    }
                                }
                                .padding(.vertical, 2)
                            }
                        }
                    }
                }
            }
        }
        .frame(width: 460, height: 560)
        .confirmationDialog("Retirer \(friend.name) ?", isPresented: $confirm) {
            Button("Retirer", role: .destructive) { friendsStore.remove(friend); onClose() }
        } message: {
            Text("Tu pourras le rajouter plus tard.")
        }
    }
}

// MARK: - Easter egg « 67 »

/// Bouton « Aujourd'hui » : clic = retour à aujourd'hui, appui long = petit easter egg « 67 ».
struct TodayButton: View {
    let action: () -> Void
    let onLongPress: () -> Void
    @State private var pressed = false

    var body: some View {
        Text("Aujourd'hui")
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(pressed ? 0.15 : 0.0001)))
            .contentShape(Rectangle())
            .onLongPressGesture(minimumDuration: 0.6) {
                onLongPress()
            } onPressingChanged: { pressed = $0 }
            .simultaneousGesture(TapGesture().onEnded { action() })
            .help("Aujourd'hui (⌘T)")
    }
}

/// Main ouverte (même dessin que sur Android, repère 100 × 120).
struct HandShape: Shape {
    func path(in rect: CGRect) -> Path {
        let sx = rect.width / 100, sy = rect.height / 120
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * sx, y: rect.minY + y * sy) }
        var path = Path()
        path.move(to: p(30, 110))
        path.addCurve(to: p(14, 72), control1: p(18, 100), control2: p(14, 86))
        path.addLine(to: p(14, 52))
        path.addCurve(to: p(25, 51), control1: p(14, 45), control2: p(23, 44))
        path.addLine(to: p(27, 63))
        path.addLine(to: p(27, 22))
        path.addCurve(to: p(37, 22), control1: p(27, 15), control2: p(37, 15))
        path.addLine(to: p(37, 58))
        path.addLine(to: p(38, 14))
        path.addCurve(to: p(48, 14), control1: p(38, 7), control2: p(48, 7))
        path.addLine(to: p(48, 58))
        path.addLine(to: p(50, 18))
        path.addCurve(to: p(60, 18), control1: p(50, 11), control2: p(60, 11))
        path.addLine(to: p(60, 60))
        path.addLine(to: p(62, 28))
        path.addCurve(to: p(72, 28), control1: p(62, 21), control2: p(72, 21))
        path.addLine(to: p(72, 76))
        path.addCurve(to: p(48, 112), control1: p(72, 96), control2: p(62, 110))
        path.closeSubpath()
        return path
    }
}

struct HandView: View {
    var body: some View {
        ZStack {
            HandShape().fill(Color(red: 0.96, green: 0.76, blue: 0.60))
            HandShape().stroke(Color(red: 0.73, green: 0.47, blue: 0.29), style: StrokeStyle(lineWidth: 3, lineJoin: .round))
        }
        .frame(width: 96, height: 116)
    }
}

/// Le « 67 » avec les deux mains qui montent et descendent en alterné (~3 s, un clic pour fermer).
struct SixSevenOverlay: View {
    let onDismiss: () -> Void
    @State private var up = false

    var body: some View {
        let phase: CGFloat = up ? 1 : -1
        ZStack {
            Color.black.opacity(0.72).ignoresSafeArea()
            VStack(spacing: 28) {
                HStack(spacing: 0) {
                    Text("6").foregroundStyle(.white)
                        .offset(y: -phase * 14).rotationEffect(.degrees(-phase * 4))
                    Text("7").foregroundStyle(Color.accentViolet)
                        .offset(y: phase * 14).rotationEffect(.degrees(phase * 4))
                }
                .font(.system(size: 140, weight: .black, design: .rounded))
                HStack(spacing: 36) {
                    HandView().scaleEffect(x: -1, y: 1)
                        .offset(y: -phase * 36).rotationEffect(.degrees(phase * 6))
                    HandView()
                        .offset(y: phase * 36).rotationEffect(.degrees(phase * 6))
                }
            }
        }
        .contentShape(Rectangle())
        .onTapGesture { onDismiss() }
        .task {
            // Les mains changent de côté toutes les 0,32 s, avec un petit retour haptique (trackpad)
            for _ in 0..<9 {
                withAnimation(.easeInOut(duration: 0.32)) { up.toggle() }
                NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
                try? await Task.sleep(nanoseconds: 320_000_000)
            }
            onDismiss()
        }
        .transition(.opacity)
    }
}
