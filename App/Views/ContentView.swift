import SwiftUI

/// Fenêtre principale : planning semaine / jour, recherche, mini-calendrier, statistiques, changements.
struct ContentView: View {
    @EnvironmentObject private var store: ScheduleStore
    @AppStorage("viewMode") private var viewMode = "week"
    @AppStorage("showNextBanner") private var showNextBanner = true
    @Environment(\.openWindow) private var openWindow

    @State private var anchor = Calendar.current.startOfDay(for: Date())
    @State private var searchText = ""
    @State private var selected: Course?
    @State private var showStats = false
    @State private var showChanges = false
    @State private var showCalendar = false
    @State private var show67 = false
    @AppStorage(AppFeature.storageKey) private var hiddenFeatures = ""
    @ObservedObject private var friendsStore = FriendsStore.shared

    private func on(_ f: AppFeature) -> Bool { AppFeature.isOn(f, raw: hiddenFeatures) }
    @State private var centerRequest: CenterRequest? = CenterRequest(day: Calendar.current.startOfDay(for: Date()))

    var body: some View {
        Group {
            if !searchText.isEmpty {
                SearchResultsView(query: searchText) { course in
                    jump(to: course.day)
                    searchText = ""
                    selected = course
                }
            } else if store.data.links.isEmpty {
                EmptyStateView()
            } else if viewMode == "week" {
                WeekView(anchor: anchor, centerRequest: $centerRequest) { selected = $0 }
            } else {
                DayView(day: anchor) { selected = $0 }
            }
        }
        .safeAreaInset(edge: .bottom) {
            if showNextBanner && searchText.isEmpty {
                NextCourseBanner { selected = $0 }
                    .padding(.bottom, 10)
            }
        }
        .navigationTitle(title)
        .modifier(SearchIfEnabled(enabled: on(.search), text: $searchText))
        .toolbar { toolbar }
        .overlay {
            if show67 {
                SixSevenOverlay { withAnimation { show67 = false } }
            }
        }
        .sheet(item: $selected) { CourseDetailView(course: $0) }
        .sheet(isPresented: $showStats) { StatsView() }
        .sheet(isPresented: $showChanges) { ChangesView { course in showChanges = false; jump(to: course.day); selected = course } }
        .alert("Synchronisation", isPresented: Binding(get: { store.syncError != nil }, set: { if !$0 { store.syncError = nil } })) {
            Button("OK") { store.syncError = nil }
        } message: {
            Text(store.syncError ?? "")
        }
    }

    // MARK: - Navigation

    private var title: String {
        if viewMode == "week" {
            let monday = weekStart(anchor)
            let sunday = Calendar.current.date(byAdding: .day, value: 6, to: monday)!
            return "Semaine du \(Fmt.dayNum(monday)) au \(Fmt.dayNum(sunday))"
        }
        return Fmt.dayLong(anchor)
    }

    private func move(_ direction: Int) {
        let step = viewMode == "week" ? 7 : 1
        anchor = Calendar.current.date(byAdding: .day, value: direction * step, to: anchor) ?? anchor
    }

    private func goToday() {
        jump(to: Calendar.current.startOfDay(for: Date()))
    }

    private func jump(to day: Date) {
        anchor = day
        centerRequest = CenterRequest(day: day)
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .navigation) {
            Button { move(-1) } label: { Image(systemName: "chevron.left") }
                .help(viewMode == "week" ? "Semaine précédente" : "Jour précédent")
                .keyboardShortcut(.leftArrow, modifiers: .command)
            TodayButton(action: goToday) { withAnimation { show67 = true } }
                .background {
                    // Raccourci ⌘T (le bouton visible gère aussi l'appui long)
                    Button("") { goToday() }.keyboardShortcut("t", modifiers: .command).opacity(0)
                }
            Button { move(1) } label: { Image(systemName: "chevron.right") }
                .help(viewMode == "week" ? "Semaine suivante" : "Jour suivant")
                .keyboardShortcut(.rightArrow, modifiers: .command)
        }

        ToolbarItem(placement: .principal) {
            Picker("Vue", selection: $viewMode) {
                Text("Semaine").tag("week")
                Text("Jour").tag("day")
            }
            .pickerStyle(.segmented)
            .frame(width: 170)
        }

        ToolbarItemGroup(placement: .primaryAction) {
            if on(.friends) {
                Button { openWindow(id: "friends") } label: {
                    Image(systemName: "person.2")
                        .overlay(alignment: .topTrailing) {
                            let n = friendsStore.inClassCount(at: store.now)
                            if n > 0 {
                                Text("\(n)")
                                    .font(.system(size: 9, weight: .bold))
                                    .foregroundStyle(.white)
                                    .padding(.horizontal, 3)
                                    .background(Capsule().fill(Color.accentViolet))
                                    .offset(x: 8, y: -6)
                            }
                        }
                }
                .help("Mes potes (⌥⌘P)")
            }

            if on(.calendar) {
                Button { showCalendar.toggle() } label: { Image(systemName: "calendar") }
                    .help("Mini-calendrier")
                    .popover(isPresented: $showCalendar, arrowEdge: .bottom) {
                        MiniCalendarView(selected: anchor) { day in
                            showCalendar = false
                            jump(to: day)
                        }
                    }
            }

            Button { showChanges = true } label: {
                Image(systemName: "bell")
                    .overlay(alignment: .topTrailing) {
                        if store.unseenChangesCount > 0 {
                            Text("\(min(store.unseenChangesCount, 99))")
                                .font(.system(size: 9, weight: .bold))
                                .foregroundStyle(.white)
                                .padding(.horizontal, 3)
                                .background(Capsule().fill(.red))
                                .offset(x: 8, y: -6)
                        }
                    }
            }
            .help("Changements récents")

            if on(.stats) {
                Button { showStats = true } label: { Image(systemName: "chart.bar") }
                    .help("Statistiques")
            }

            if on(.freeRooms) {
                Button { openWindow(id: "freeRooms") } label: { Image(systemName: "door.left.hand.open") }
                    .help("Salles libres (⇧⌘L)")
            }

            Button { Task { await store.sync() } } label: {
                if store.isSyncing {
                    ProgressView().controlSize(.small)
                } else {
                    Image(systemName: "arrow.clockwise")
                }
            }
            .help("Synchroniser (⌘R)")
            .disabled(store.isSyncing)
        }
    }
}

struct EmptyStateView: View {
    @EnvironmentObject private var store: ScheduleStore
    @Environment(\.openSettings) private var openSettings
    @State private var picking = false

    var body: some View {
        let token = ZeusDirectory.shared.token(from: store.data.links)
        VStack(spacing: 14) {
            Image(systemName: "calendar.badge.plus")
                .font(.system(size: 48))
                .foregroundStyle(Color.accentViolet)
            Text("Aucun agenda pour le moment").font(.title2.bold())
            if token != nil {
                Text("Choisis ta classe comme sur Zeus, ou colle le lien ICS d'un autre agenda dans les réglages.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Choisir mon emploi du temps") { picking = true }
                    .buttonStyle(.borderedProminent)
                    .tint(.accentViolet)
                Button("Ou coller un lien ICS") { openSettings() }
                    .buttonStyle(.link)
            } else {
                Text("Ajoute le lien ICS de ton emploi du temps (Zeus, Hyperplanning…) dans les réglages.")
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button("Ajouter un lien ICS") { openSettings() }
                    .buttonStyle(.borderedProminent)
                    .tint(.accentViolet)
            }
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .sheet(isPresented: $picking) {
            if let token {
                ZeusPickerView(token: token) { choice in
                    picking = false
                    store.addLink(url: choice.url, name: choice.name, colorHex: agendaPalette[0])
                } onCancel: { picking = false }
            }
        }
    }
}

/// La recherche n'apparaît dans la barre d'outils que si elle n'est pas cachée (Réglages › Fonctions).
private struct SearchIfEnabled: ViewModifier {
    let enabled: Bool
    @Binding var text: String

    func body(content: Content) -> some View {
        if enabled {
            content.searchable(text: $text, placement: .toolbar, prompt: "Matière, prof ou salle")
        } else {
            content
        }
    }
}
