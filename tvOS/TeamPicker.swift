import SwiftUI

/// Pick teams by their badges. Typing narrows the grid, and any other name can be added too.
struct TeamPicker: View {
    let schedule: FootballSchedule
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""

    // Offer teams even before the first fixture download succeeds.
    private static let suggestions = [
        "Arsenal", "Barcelona", "Bayern Munich", "Chelsea", "Liverpool",
        "Manchester City", "Manchester United", "Real Madrid", "Tottenham",
    ]

    var body: some View {
        let preferences = schedule.preferences
        let name = query.trimmingCharacters(in: .whitespacesAndNewlines)
        // The lists write "Tottenham Hotspur" where a suggestion says "Tottenham". Show it once.
        let listed = Set(schedule.matches.flatMap(\.teams))
        let listedWords = listed.map(TeamNames.words)
        let names = listed.union((Self.suggestions + preferences.teams).filter { team in
            let words = TeamNames.words(team)
            return !listedWords.contains { TeamNames.isSame($0, words) }
        })
        let results = names.filter { name.isEmpty || $0.localizedStandardContains(name) }
            .sorted { $0.localizedStandardCompare($1) == .orderedAscending }
        VStack(alignment: .leading, spacing: 24) {
            HStack(spacing: 30) {
                Text("My Teams").font(.title2.bold())
                Text("\(preferences.teams.count) following").foregroundStyle(.secondary)
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(ChipStyle())
            }
            .focusSection()
            HStack(spacing: 30) {
                TextField("Search or enter a team name", text: $query)
                    .font(.body)
                    .autocorrectionDisabled()
                if !name.isEmpty { Button("Clear") { query = "" }.buttonStyle(ChipStyle()) }
            }
            .focusSection()
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.flexible(), spacing: 36), count: 5), spacing: 36) {
                    ForEach(results, id: \.self) { tile($0, preferences) }
                    if !TeamNames.words(name).isEmpty && !preferences.follows(name)
                        && !results.contains(where: { $0.localizedCaseInsensitiveCompare(name) == .orderedSame }) {
                        Button {
                            preferences.toggle(name)
                            query = ""
                        } label: {
                            VStack(spacing: 14) {
                                Image(systemName: "plus.circle.fill").font(.system(size: 72)).frame(height: 104)
                                Text("Add “\(name)”").font(.caption.weight(.semibold)).lineLimit(1)
                            }
                            .frame(maxWidth: .infinity).frame(height: 214)
                        }
                        .buttonStyle(CardStyle())
                    }
                }
                .padding(.vertical, 24)
                .padding(.horizontal, 30)
            }
            .focusSection()
        }
        .padding(.horizontal, 50)
        .padding(.top, 20)
        .background(Backdrop())
    }

    private func tile(_ team: String, _ preferences: FootballPreferences) -> some View {
        let followed = preferences.follows(team)
        return Button { preferences.toggle(team) } label: {
            VStack(spacing: 14) {
                TeamBadge(team: team, size: 104)
                Text(team).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.75)
            }
            .padding(.horizontal, 12)
            .frame(maxWidth: .infinity)
            .frame(height: 214)
            .background(followed ? AnyShapeStyle(Theme.brand.opacity(0.75)) : AnyShapeStyle(.clear))
            .overlay(alignment: .topTrailing) {
                Image(systemName: followed ? "star.fill" : "star")
                    .font(.callout)
                    .foregroundStyle(followed ? AnyShapeStyle(.yellow) : AnyShapeStyle(.white.opacity(0.4)))
                    .padding(16)
            }
        }
        .buttonStyle(CardStyle())
        .accessibilityLabel(followed ? "Unfollow \(team)" : "Follow \(team)")
    }
}
