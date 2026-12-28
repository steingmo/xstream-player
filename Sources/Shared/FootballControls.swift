import SwiftUI

struct FootballOptions: View {
    @Bindable var preferences: FootballPreferences
    @Environment(\.dismiss) private var dismiss
    @State private var team = ""

    var body: some View {
        VStack {
            HStack {
                Text("Football").font(.title2.bold())
                Spacer()
                Button("Done") { dismiss() }
            }
            Form {
                #if os(macOS)
                Section("My Teams") {
                    HStack {
                        TextField("Team name", text: $team).onSubmit(add)
                        Button("Add", action: add).disabled(!canAdd)
                    }
                    ForEach(preferences.teams, id: \.self) { name in
                        Button { preferences.toggle(name) } label: {
                            HStack {
                                ClubCrest(team: name, size: 22) { EmptyView() }
                                Label("Unfollow \(name)", systemImage: "star.slash")
                            }
                        }
                    }
                }
                #endif
                Section {
                    Picker("Preferred broadcast region", selection: $preferences.country) {
                        Text("Automatic").tag("")
                        ForEach(ChannelMatcher.regions, id: \.self) { code in
                            Text(Locale.current.localizedString(forRegionCode: code == "UK" ? "GB" : code) ?? code).tag(code)
                        }
                    }
                } footer: {
                    Text("Favorites come first, then your region and picture quality. Channels with recent playback problems move down for five minutes.")
                }
                Section {
                    ForEach(preferences.reminders.filter { $0.start > Date() }) { item in
                        Button { preferences.cancel(item.id) } label: {
                            Label("Cancel · \(item.name) · \(item.start.formatted(date: .abbreviated, time: .shortened)) (\(item.minutes) min early)", systemImage: "bell.slash")
                        }.disabled(preferences.scheduling)
                    }
                } header: {
                    Text("Reminders")
                } footer: {
                    #if os(tvOS)
                    Text("Reminders appear while Zaplivo is open, including during playback.")
                    #else
                    Text("Xstream uses macOS notifications. Choose a reminder on an upcoming match.")
                    #endif
                }
            }
            #if os(macOS)
            .formStyle(.grouped)
            #endif
        }
        .padding()
        #if os(macOS)
        .frame(width: 480, height: 500)
        #endif
    }

    private var canAdd: Bool { !TeamNames.words(team).isEmpty && !preferences.follows(team) }
    private func add() {
        guard canAdd else { return }
        preferences.toggle(team)
        team = ""
    }
}

struct MatchActions: View {
    let match: Match
    let preferences: FootballPreferences
    let clock: Date

    var body: some View {
        ForEach(match.teams, id: \.self) { team in
            let followed = preferences.follows(team)
            Button { preferences.toggle(team) } label: {
                Label(followed ? "Unfollow \(team)" : "Follow \(team)", systemImage: followed ? "star.fill" : "star")
            }
        }
        if let start = match.start, start > clock {
            let current = preferences.reminders.first { $0.id == match.id }
            let choices = [5, 10, 15].filter { start.timeIntervalSince(clock) > Double($0 * 60) }
            if !choices.isEmpty || current != nil {
                Menu {
                    ForEach(choices, id: \.self) { minutes in
                        Button("\(minutes) minutes before") {
                            Task { await preferences.remind(match, minutes: minutes) }
                        }
                    }
                    if current != nil {
                        Button("Cancel Reminder") { preferences.cancel(match.id) }
                    }
                } label: {
                    Label(current.map { "Reminder · \($0.minutes) min" } ?? "Remind Me",
                          systemImage: current == nil ? "bell" : "bell.fill")
                }
                .disabled(preferences.scheduling)
            }
        }
    }
}

struct MatchBadges: View {
    let preferences: FootballPreferences
    let match: Match
    var body: some View {
        if preferences.follows(match) {
            Image(systemName: "star.fill").foregroundStyle(.yellow).accessibilityLabel("My Teams")
        }
        if preferences.reminders.contains(where: { $0.id == match.id && $0.start > Date() }) {
            Image(systemName: "bell.fill").accessibilityLabel("Reminder set")
        }
    }
}

#if os(macOS)
struct FootballToolbar: View {
    @Bindable var prefs: FootballPreferences
    @State private var options = false

    var body: some View {
        HStack {
            Picker("Matches", selection: $prefs.onlyMine) {
                Text("All").tag(false)
                Text("My Teams").tag(true)
            }
            .labelsHidden()
            .pickerStyle(.segmented)
            Button { options = true } label: {
                Label("Football Settings", systemImage: "slider.horizontal.3")
            }
            .labelStyle(.iconOnly)
            .help("Teams, region and reminders")
        }
        .padding(.horizontal)
        .padding(.vertical, 6)
        .sheet(isPresented: $options) { FootballOptions(preferences: prefs) }
    }
}
#endif
