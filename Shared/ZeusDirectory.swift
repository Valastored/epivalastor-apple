import Foundation
import SwiftUI

/// Annuaire Zeus : profs, classes et salles.
///
/// Le lien ICS de Zeus (…/api/group/<id>/ics/<jeton>) marche aussi pour les salles (/api/room/<id>/ics/<jeton>)
/// et les profs (/api/teacher/<id>/ics/<jeton>). Chaque réservation a le même UID partout : en téléchargeant
/// les agendas des salles et des profs, on retrouve pour chaque cours ses profs et les classes présentes,
/// et on sait quelles salles sont libres.
@MainActor
final class ZeusDirectory: ObservableObject {
    static let shared = ZeusDirectory()

    struct Room: Identifiable, Hashable {
        let id: Int
        let name: String
        let campus: String
        let building: String
        let capacity: Int
        let type: Int
        var typeLabel: String { type == 2 ? "Amphi" : (type == 3 ? "Salle machine" : "Salle") }
        var icon: String { type == 2 ? "person.3.fill" : (type == 3 ? "desktopcomputer" : "door.left.hand.open") }
    }
    struct Busy: Codable { let start: Double; let end: Double; let title: String }
    struct Info: Codable { let teachers: [String]; let groups: [String] }
    struct FreeRoom: Identifiable { let room: Room; let freeUntil: Date?; let nextTitle: String?; var id: Int { room.id } }
    struct Teacher: Identifiable, Hashable { let id: Int; let name: String }
    struct Group: Identifiable, Hashable { let id: Int; let parentId: Int?; let name: String }

    enum Kind: String, CaseIterable, Identifiable {
        case group, teacher, room
        var id: String { rawValue }
        var label: String { self == .group ? "Classes" : (self == .teacher ? "Profs" : "Salles") }
    }

    /// Lieux de Paris (en haut du menu) puis campus en région
    static let parisZones = ["Voltaire", "Pasteur", "Paritalie", "Villejuif", "La Défense"]
    static let regionZones = ["Lyon", "Rennes", "Strasbourg", "Toulouse"]
    static let kbZones: Set<String> = ["Voltaire", "Pasteur", "Paritalie"]
    static var zones: [String] { parisZones + regionZones }

    @Published private(set) var version = 0
    @Published private(set) var syncing = false
    @Published private(set) var progress = 0.0

    private var info: [String: Info] = [:]
    private var busy: [Int: [Busy]] = [:]
    private var loaded = false

    private static let tokenKey = "zeusToken"
    private static let lastSyncKey = "zeusLastSync"
    nonisolated private static let paris = TimeZone(identifier: "Europe/Paris") ?? .current

    // MARK: - Données fournies avec l'app

    lazy var rooms: [Room] = {
        guard let raw = ZeusData.roomsJSON.data(using: .utf8),
              let arr = try? JSONSerialization.jsonObject(with: raw) as? [[String: Any]] else { return [] }
        return arr.compactMap { o in
            guard let id = o["id"] as? Int, let name = o["name"] as? String else { return nil }
            return Room(id: id, name: name, campus: o["campus"] as? String ?? "", building: o["building"] as? String ?? "",
                        capacity: o["capacity"] as? Int ?? 0, type: o["type"] as? Int ?? 1)
        }
    }()

    lazy var teachers: [Teacher] = {
        var seen = Set<String>()
        return ZeusData.teachers.split(separator: ";").compactMap { e -> (Int, String)? in
            let parts = e.split(separator: "|", maxSplits: 1)
            guard parts.count == 2, let id = Int(parts[0]) else { return nil }
            return (id, parts[1].trimmingCharacters(in: .whitespaces))
        }
        .filter { seen.insert($0.1).inserted }
        .sorted { $0.1.localizedCaseInsensitiveCompare($1.1) == .orderedAscending }
        .map { Teacher(id: $0.0, name: $0.1) }
    }()

    lazy var groups: [Group] = {
        ZeusData.groups.split(separator: ";").compactMap { e in
            let p = e.split(separator: "|", omittingEmptySubsequences: false)
            guard p.count >= 3, let id = Int(p[0]) else { return nil }
            return Group(id: id, parentId: Int(p[1]), name: String(p[2]).trimmingCharacters(in: .whitespaces))
        }
    }()

    /// « B2 (P ING1) » → « B2 »
    nonisolated static func cleanName(_ name: String) -> String {
        let cleaned = name.replacingOccurrences(of: "\\s*\\([^)]*\\)\\s*$", with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return cleaned.isEmpty ? name.trimmingCharacters(in: .whitespaces) : cleaned
    }

    static func zone(of room: Room) -> String { room.campus == "KB" ? room.building : room.campus }

    // MARK: - Jeton Zeus

    /// Jeton tiré d'un lien Zeus existant (mémorisé même si on supprime tous les agendas).
    func token(from links: [IcsLink]) -> String? {
        for l in links {
            if let r = l.url.range(of: "zeus\\.ionis-it\\.com/api/[a-z]+/\\d+/ics/[A-Za-z0-9]+", options: .regularExpression) {
                let token = String(l.url[r].split(separator: "/").last ?? "")
                if !token.isEmpty {
                    UserDefaults.standard.set(token, forKey: Self.tokenKey)
                    return token
                }
            }
        }
        if let saved = UserDefaults.standard.string(forKey: Self.tokenKey) { return saved }
        // Sinon le jeton fourni avec l'app (Secrets.xcconfig au moment de la compilation, jamais sur GitHub)
        let bundled = (Bundle.main.object(forInfoDictionaryKey: "ZeusToken") as? String)?.trimmingCharacters(in: .whitespaces) ?? ""
        return bundled.isEmpty || bundled.hasPrefix("$(") ? nil : bundled
    }

    /// Lien ICS d'une classe, d'un prof ou d'une salle, depuis la rentrée (15 août).
    func icsURL(kind: Kind, id: Int, token: String) -> String {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = Self.paris
        let now = Date()
        let y = cal.component(.year, from: now)
        let year = cal.component(.month, from: now) >= 8 ? y : y - 1
        return "https://zeus.ionis-it.com/api/\(kind.rawValue)/\(id)/ics/\(token)?startDate=\(year)-08-15"
    }

    var lastSync: Date? {
        let t = UserDefaults.standard.double(forKey: Self.lastSyncKey)
        return t > 0 ? Date(timeIntervalSince1970: t) : nil
    }

    var isReady: Bool { !busy.isEmpty }

    // MARK: - Lecture

    /// Profs et classes d'un cours (par son UID Zeus).
    func info(for course: Course) -> Info? {
        let uid = course.eventKey.components(separatedBy: "#").first ?? ""
        return uid.isEmpty ? nil : info[uid]
    }

    /// Salles libres à `from` pendant au moins `minMinutes`, les plus longtemps libres en premier.
    func freeRooms(zones: Set<String>, from: Date, minMinutes: Int) -> [FreeRoom] {
        let f = from.timeIntervalSince1970
        let to = f + Double(minMinutes * 60)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = Self.paris
        let endOfDay = cal.date(bySettingHour: 22, minute: 0, second: 0, of: from)?.timeIntervalSince1970 ?? (f + 86400)
        return rooms
            .filter { zones.contains(Self.zone(of: $0)) }
            .compactMap { room -> FreeRoom? in
                let events = busy[room.id] ?? []
                if events.contains(where: { $0.start < to && $0.end > f }) { return nil }
                let next = events.filter { $0.start >= to }.min { $0.start < $1.start }
                if let n = next, n.start < endOfDay {
                    return FreeRoom(room: room, freeUntil: Date(timeIntervalSince1970: n.start), nextTitle: n.title)
                }
                return FreeRoom(room: room, freeUntil: nil, nextTitle: nil)
            }
            .sorted {
                let a = $0.freeUntil ?? .distantFuture, b = $1.freeUntil ?? .distantFuture
                return a != b ? a > b : $0.room.name < $1.room.name
            }
    }

    // MARK: - Fichier local

    private struct Saved: Codable { var info: [String: Info]; var busy: [String: [Busy]] }
    private var fileURL: URL { SharedStore.directory.appendingPathComponent("zeus_directory.json") }

    func load() {
        guard !loaded else { return }
        loaded = true
        guard let raw = try? Data(contentsOf: fileURL), let s = try? JSONDecoder().decode(Saved.self, from: raw) else { return }
        info = s.info
        busy = Dictionary(uniqueKeysWithValues: s.busy.compactMap { k, v in Int(k).map { ($0, v) } })
        version += 1
    }

    private func save() {
        let s = Saved(info: info, busy: Dictionary(uniqueKeysWithValues: busy.map { (String($0.key), $0.value) }))
        if let raw = try? JSONEncoder().encode(s) { try? raw.write(to: fileURL, options: .atomic) }
    }

    // MARK: - Synchro

    /// Télécharge les agendas des salles et des profs. Ne fait rien si c'est récent (moins de 12 h), sauf `force`.
    func sync(links: [IcsLink], force: Bool = false) async {
        load()
        guard !syncing, let token = token(from: links) else { return }
        if !force, let last = lastSync, Date().timeIntervalSince(last) < 12 * 3600, isReady { return }

        syncing = true
        progress = 0
        defer { syncing = false }

        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = Self.paris
        let df = DateFormatter()
        df.calendar = cal
        df.timeZone = Self.paris
        df.dateFormat = "yyyy-MM-dd"
        let now = Date()
        let roomsFrom = df.string(from: now.addingTimeInterval(-86400))
        let teachersFrom = df.string(from: now.addingTimeInterval(-45 * 86400))
        let horizon = now.timeIntervalSince1970 + 120 * 86400

        enum Job: Sendable { case room(Int), teacher(String) }
        var jobs: [(Job, String)] = rooms.map { (Job.room($0.id), "https://zeus.ionis-it.com/api/room/\($0.id)/ics/\(token)?startDate=\(roomsFrom)") }
        jobs += teachers.map { (Job.teacher($0.name), "https://zeus.ionis-it.com/api/teacher/\($0.id)/ics/\(token)?startDate=\(teachersFrom)") }
        let total = Double(jobs.count)

        var newBusy: [Int: [Busy]] = [:]
        var infoTeachers: [String: [String]] = [:]
        var infoGroups: [String: [String]] = [:]
        var failures = 0
        var done = 0.0

        func addInfo(_ uid: String, teacher: String?, groups: [String]) {
            if let t = teacher, !(infoTeachers[uid] ?? []).contains(t) { infoTeachers[uid, default: []].append(t) }
            for g in groups where !(infoGroups[uid] ?? []).contains(g) { infoGroups[uid, default: []].append(g) }
        }

        await withTaskGroup(of: (Job, [ZeusEvent]?).self) { group in
            var iterator = jobs.makeIterator()
            // 8 téléchargements à la fois
            for _ in 0..<8 {
                if let next = iterator.next() {
                    let (job, url) = next
                    group.addTask { (job, await ZeusDirectory.fetch(url)) }
                }
            }
            while let result = await group.next() {
                let (job, fetched) = result
                done += 1
                progress = done / total
                if let next = iterator.next() {
                    let (j, url) = next
                    group.addTask { (j, await ZeusDirectory.fetch(url)) }
                }
                guard let events = fetched else { failures += 1; continue }
                switch job {
                case .room(let id):
                    let list = events.filter { $0.end > now.timeIntervalSince1970 - 86400 && $0.start < horizon }
                    newBusy[id] = list.map { Busy(start: $0.start, end: $0.end, title: $0.title) }.sorted { $0.start < $1.start }
                    for e in list { addInfo(e.uid, teacher: nil, groups: e.groups) }
                case .teacher(let name):
                    for e in events where e.start < horizon { addInfo(e.uid, teacher: name, groups: e.groups) }
                }
            }
        }

        // Trop d'échecs (pas de réseau, jeton expiré) : on garde l'ancien annuaire
        guard Double(failures) <= total / 2 else { return }
        var newInfo: [String: Info] = [:]
        for uid in Set(infoTeachers.keys).union(infoGroups.keys) {
            newInfo[uid] = Info(teachers: infoTeachers[uid] ?? [], groups: infoGroups[uid] ?? [])
        }
        info = newInfo
        busy = newBusy
        save()
        UserDefaults.standard.set(now.timeIntervalSince1970, forKey: Self.lastSyncKey)
        version += 1
    }

    // MARK: - Lecture ICS minimale

    struct ZeusEvent: Sendable { let uid: String; let start: Double; let end: Double; let title: String; let groups: [String] }

    nonisolated private static func fetch(_ urlString: String) async -> [ZeusEvent]? {
        guard let url = URL(string: urlString) else { return nil }
        var req = URLRequest(url: url)
        req.timeoutInterval = 30
        guard let (data, resp) = try? await URLSession.shared.data(for: req),
              let http = resp as? HTTPURLResponse, (200..<300).contains(http.statusCode),
              let text = String(data: data, encoding: .utf8) else { return nil }
        return parse(text)
    }

    nonisolated private static func parseDate(_ v: String) -> Double? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyyMMdd'T'HHmmss"
        if v.hasSuffix("Z") {
            f.timeZone = TimeZone(identifier: "UTC")
            return f.date(from: String(v.dropLast()))?.timeIntervalSince1970
        }
        f.timeZone = paris
        return f.date(from: v)?.timeIntervalSince1970
    }

    nonisolated private static func unescape(_ s: String) -> String {
        s.replacingOccurrences(of: "\\n", with: "\n").replacingOccurrences(of: "\\N", with: "\n")
            .replacingOccurrences(of: "\\,", with: ",").replacingOccurrences(of: "\\;", with: ";")
            .replacingOccurrences(of: "\\\\", with: "\\")
    }

    nonisolated private static func parse(_ raw: String) -> [ZeusEvent] {
        let text = raw.replacingOccurrences(of: "\r\n", with: "\n").replacingOccurrences(of: "\n ", with: "").replacingOccurrences(of: "\n\t", with: "")
        return text.components(separatedBy: "BEGIN:VEVENT").dropFirst().compactMap { block in
            var uid = "", title = "", desc = ""
            var start: Double?, end: Double?
            for line in block.split(separator: "\n") {
                guard let colon = line.firstIndex(of: ":") else { continue }
                let key = line[..<colon].split(separator: ";").first.map(String.init) ?? ""
                let value = String(line[line.index(after: colon)...])
                switch key {
                case "UID": uid = value.trimmingCharacters(in: .whitespaces)
                case "DTSTART": start = parseDate(value.trimmingCharacters(in: .whitespaces))
                case "DTEND": end = parseDate(value.trimmingCharacters(in: .whitespaces))
                case "SUMMARY": title = unescape(value).trimmingCharacters(in: .whitespaces)
                case "DESCRIPTION": desc = unescape(value)
                default: break
                }
            }
            guard let s = start, !uid.isEmpty else { return nil }
            // La description Zeus contient les classes (« B2, B3 ») puis éventuellement « Séance : 1/4 »
            var groups: [String] = []
            for l in desc.components(separatedBy: "\n") where !l.trimmingCharacters(in: .whitespaces).isEmpty && !l.contains(":") {
                for g in l.split(separator: ",") {
                    let n = cleanName(String(g))
                    if !n.isEmpty && !groups.contains(n) { groups.append(n) }
                }
            }
            return ZeusEvent(uid: uid, start: s, end: end ?? s + 3600, title: title, groups: groups)
        }
    }
}

// MARK: - Profs et classes d'un cours

@MainActor
extension Course {
    /// Profs : ligne « Enseignant » de la description, sinon l'annuaire Zeus.
    var teachers: [String] {
        if !teacher.isEmpty { return [teacher] }
        return ZeusDirectory.shared.info(for: self)?.teachers ?? []
    }

    /// Classes présentes à ce cours (annuaire Zeus).
    var groups: [String] {
        var seen = Set<String>()
        return (ZeusDirectory.shared.info(for: self)?.groups ?? []).map(ZeusDirectory.cleanName).filter { seen.insert($0).inserted }
    }
}
