import SwiftUI

/// Réglages (⌘,) : plusieurs onglets, comme sur Android.
struct SettingsView: View {
    var body: some View {
        TabView {
            CalendarsSettings().tabItem { Label("Agendas", systemImage: "calendar") }
            AppearanceSettings().tabItem { Label("Apparence", systemImage: "paintpalette") }
            HiddenSubjectsSettings().tabItem { Label("Matières masquées", systemImage: "eye.slash") }
            FeaturesSettings().tabItem { Label("Fonctions", systemImage: "switch.2") }
            SyncSettings().tabItem { Label("Synchronisation", systemImage: "arrow.triangle.2.circlepath") }
            CalendarAppSettings().tabItem { Label("Calendrier", systemImage: "calendar.badge.plus") }
            AboutSettings().tabItem { Label("À propos", systemImage: "info.circle") }
        }
        .frame(width: 600, height: 540)
    }
}

// MARK: - Agendas

private struct CalendarsSettings: View {
    @EnvironmentObject private var store: ScheduleStore
    @State private var name = ""
    @State private var url = ""
    @State private var colorHex = agendaPalette[0]
    @State private var editing: IcsLink?
    @State private var showPicker = false

    var body: some View {
        let token = ZeusDirectory.shared.token(from: store.data.links)
        Form {
            Section(editing == nil ? "Ajouter un agenda" : "Modifier l'agenda") {
                if let token {
                    // Choix comme sur Zeus : classe, prof ou salle
                    HStack {
                        Button {
                            showPicker = true
                        } label: {
                            Label("Choisir dans Zeus (classe, prof, salle)…", systemImage: "list.bullet.indent")
                        }
                        Spacer()
                    }
                    .sheet(isPresented: $showPicker) {
                        ZeusPickerView(token: token) { choice in
                            showPicker = false
                            name = choice.name
                            url = choice.url
                        } onCancel: { showPicker = false }
                    }
                }
                TextField("Nom (ex : EPITA, GDG)", text: $name)
                TextField(token == nil ? "Lien ICS" : "Lien ICS (rempli par Zeus, ou un autre agenda)", text: $url)
                if token == nil {
                    Text("Colle une première fois un lien ICS de Zeus (« Générer un lien ICS ») : ensuite tu pourras choisir directement les classes, profs et salles.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack(spacing: 10) {
                    Text("Couleur")
                    Spacer()
                    ForEach(agendaPalette, id: \.self) { hex in
                        Circle()
                            .fill(Color(hex: hex))
                            .frame(width: 22, height: 22)
                            .overlay(Circle().strokeBorder(Color.primary, lineWidth: colorHex == hex ? 2.5 : 0))
                            .onTapGesture { colorHex = hex }
                    }
                }
                HStack {
                    if editing != nil {
                        Button("Annuler") { reset() }
                    }
                    Spacer()
                    Button(editing == nil ? "Ajouter le lien" : "Enregistrer") {
                        if let link = editing {
                            store.updateLink(link, url: url, name: name, colorHex: colorHex)
                        } else {
                            store.addLink(url: url, name: name, colorHex: colorHex)
                        }
                        reset()
                    }
                    .buttonStyle(.borderedProminent)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || url.trimmingCharacters(in: .whitespaces).isEmpty)
                }
            }

            Section("Agendas actifs") {
                if store.data.links.isEmpty {
                    Text("Aucun agenda pour le moment.").foregroundStyle(.secondary)
                }
                ForEach(store.data.links) { link in
                    HStack {
                        // Activer / désactiver l'agenda sans le supprimer
                        Toggle("", isOn: Binding(get: { store.isEnabled(link) }, set: { store.setAgenda(link, enabled: $0) }))
                            .toggleStyle(.switch)
                            .labelsHidden()
                            .controlSize(.small)
                            .help(store.isEnabled(link) ? "Désactiver cet agenda" : "Activer cet agenda")
                        Circle().fill(Color(hex: link.colorHex)).frame(width: 12, height: 12)
                        VStack(alignment: .leading) {
                            Text(link.name).bold()
                            Text(link.url).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                        }
                        Spacer()
                        Button { edit(link) } label: { Image(systemName: "pencil") }.buttonStyle(.borderless)
                        Button(role: .destructive) { store.removeLink(link) } label: { Image(systemName: "trash") }.buttonStyle(.borderless)
                    }
                }
            }
        }
        .formStyle(.grouped)
    }

    private func edit(_ link: IcsLink) {
        editing = link
        name = link.name
        url = link.url
        colorHex = link.colorHex
    }

    private func reset() {
        editing = nil
        name = ""
        url = ""
        colorHex = agendaPalette[0]
    }
}

// MARK: - Apparence

private struct AppearanceSettings: View {
    @EnvironmentObject private var store: ScheduleStore
    @AppStorage("theme") private var theme = "system"
    @AppStorage("viewMode") private var viewMode = "week"
    @AppStorage("showNextBanner") private var showNextBanner = true
    @AppStorage("menuBarStyle") private var menuBarStyle = "full"

    var body: some View {
        Form {
            Picker("Thème", selection: $theme) {
                Text("Système").tag("system")
                Text("Clair").tag("light")
                Text("Sombre").tag("dark")
            }
            .pickerStyle(.radioGroup)
            .onChange(of: theme) { _, newValue in applyTheme(newValue) }

            Picker("Vue par défaut", selection: $viewMode) {
                Text("Semaine (un bloc par jour)").tag("week")
                Text("Jour").tag("day")
            }
            .pickerStyle(.radioGroup)

            Toggle("Pastille « prochain cours » en bas du planning", isOn: $showNextBanner)

            Section("Couleurs des cours") {
                Toggle("Une couleur par jour de la semaine", isOn: Binding(get: { store.data.colorByDay }, set: { store.setColorByDay($0) }))
                Text(store.data.colorByDay ? "Les cours prennent la couleur de leur jour (aussi dans le widget et la barre des menus)." : "Les cours prennent la couleur de leur agenda.")
                    .font(.caption).foregroundStyle(.secondary)
                if store.data.colorByDay {
                    ForEach(0..<7, id: \.self) { i in
                        HStack(spacing: 6) {
                            Text(dayNames[i]).frame(width: 80, alignment: .leading)
                            Spacer()
                            ForEach(dayPalette, id: \.self) { hex in
                                Circle()
                                    .fill(Color(hex: hex))
                                    .frame(width: 16, height: 16)
                                    .overlay(Circle().strokeBorder(Color.primary, lineWidth: store.data.dayColors[i] == hex ? 2 : 0))
                                    .onTapGesture { store.setDayColor(i, hex: hex) }
                            }
                        }
                    }
                    HStack {
                        Spacer()
                        Button("Couleurs par défaut") { store.resetDayColors() }
                    }
                }
            }

            Picker("Barre des menus", selection: $menuBarStyle) {
                Text("Cours + temps restant").tag("full")
                Text("Temps restant seulement").tag("compact")
                Text("Icône seulement").tag("icon")
            }
            .pickerStyle(.radioGroup)
        }
        .formStyle(.grouped)
    }
}

// MARK: - Matières masquées

private struct HiddenSubjectsSettings: View {
    @EnvironmentObject private var store: ScheduleStore

    var body: some View {
        let hidden = store.data.hiddenSubjects.sorted()
        Form {
            if hidden.isEmpty {
                Text("Aucune matière masquée.\nClique sur un cours puis « Cacher cette matière ».")
                    .foregroundStyle(.secondary)
            }
            ForEach(hidden, id: \.self) { subject in
                HStack {
                    Text(subject)
                    Spacer()
                    Button("Réafficher") { store.unhideSubject(subject) }
                }
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - Synchronisation

private struct SyncSettings: View {
    @EnvironmentObject private var store: ScheduleStore

    var body: some View {
        Form {
            LabeledContent("Dernière synchronisation", value: store.data.lastSync.map { Fmt.full($0) } ?? "jamais")
            LabeledContent("Automatique", value: "Au lancement, puis toutes les heures")
            Text("L'app reste active dans la barre des menus même quand la fenêtre est fermée.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                VStack(alignment: .leading) {
                    Text("Widget")
                    Text("Si le widget est figé ou vide, recharge-le ici.").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Recharger le widget") { store.refreshWidget() }
            }
            HStack {
                Spacer()
                Button {
                    Task { await store.sync() }
                } label: {
                    if store.isSyncing { ProgressView().controlSize(.small) } else { Text("Synchroniser maintenant") }
                }
                .disabled(store.isSyncing)
            }
        }
        .formStyle(.grouped)
    }
}

// MARK: - App Calendrier

private struct CalendarAppSettings: View {
    @EnvironmentObject private var store: ScheduleStore
    @ObservedObject private var calendarSync = CalendarSync.shared
    @AppStorage(CalendarSync.enabledKey) private var enabled = false
    @State private var confirmDelete = false

    var body: some View {
        Form {
            Section {
                Toggle("Copier mes cours dans l'app Calendrier", isOn: $enabled)
                    .onChange(of: enabled) { _, on in
                        if on { Task { await calendarSync.sync(store.visible, force: true) } }
                    }
                Text("Les cours sont ajoutés dans un calendrier « EpiValastor » (iCloud si possible, donc visible aussi sur ton iPhone) et mis à jour à chaque synchronisation : cours ajoutés, déplacés ou annulés. Les matières masquées n'y sont pas, les fériés et vacances sont mis en journée entière.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if enabled {
                Section("État") {
                    if calendarSync.isWorking {
                        HStack { ProgressView().controlSize(.small); Text("Mise à jour…") }
                    } else {
                        Text(calendarSync.status.isEmpty ? "En attente de la prochaine synchronisation." : calendarSync.status)
                            .foregroundStyle(.secondary)
                    }
                    HStack {
                        Button("Mettre à jour maintenant") {
                            Task { await calendarSync.sync(store.visible, force: true) }
                        }
                        .disabled(calendarSync.isWorking)
                        Spacer()
                    }
                }
            }
            Section {
                HStack {
                    Text("Retirer le calendrier « EpiValastor » de l'app Calendrier")
                    Spacer()
                    Button("Supprimer…", role: .destructive) { confirmDelete = true }
                }
            }
        }
        .formStyle(.grouped)
        .confirmationDialog("Supprimer le calendrier « EpiValastor » et tous ses événements de l'app Calendrier ?",
                            isPresented: $confirmDelete) {
            Button("Supprimer", role: .destructive) {
                enabled = false
                calendarSync.removeCalendar()
            }
        } message: {
            Text("Tes cours restent dans EpiValastor. Tu pourras réactiver la copie plus tard.")
        }
    }
}

// MARK: - À propos

private struct AboutSettings: View {
    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "calendar")
                .font(.system(size: 44))
                .foregroundStyle(Color.accentViolet)
                .padding(18)
                .background(RoundedRectangle(cornerRadius: 22).fill(Color.accentViolet.opacity(0.15)))
            Text("EpiValastor").font(.title.bold())
            Text("Version \(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "?")")
                .foregroundStyle(.secondary)
            Text("Développé par Valastor").font(.headline)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}
