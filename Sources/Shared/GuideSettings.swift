import SwiftUI

struct GuideSettings: View {
    private let guide = ExtraGuide.shared
    @State private var search = ""

    private static func name(_ code: String) -> String {
        if code == "EN" { return "England" }
        if code == "AN" { return "Netherlands Antilles" }
        return Locale.current.localizedString(forRegionCode: code == "UK" ? "GB" : code) ?? code
    }

    private static let countries = ExtraGuide.codes.sorted { name($0).localizedStandardCompare(name($1)) == .orderedAscending }

    var body: some View {
        Form {
            Section {
                Text("Your provider’s guide comes first. Select countries to fill gaps from IPTV-EPG.org, including on M3U playlists. Guides are cached locally and refreshed every six hours while the app is open.")
                    .font(.callout).foregroundStyle(.secondary)
                #if os(macOS)
                Text("Right-click a channel and choose Match TV Guide to correct a match.").font(.caption)
                #else
                Text("Hold Select on a channel and choose Match TV Guide to correct a match.").font(.caption)
                #endif
                if !guide.selected.isEmpty {
                    Button("Refresh Now") { guide.restart(force: true) }.disabled(guide.loading != nil)
                }
            }
            if !guide.selected.isEmpty {
                Section("Selected Guides") {
                    ForEach(guide.selected.sorted(), id: \.self) { code in
                        country(code)
                    }
                }
            }
            Section("Add Countries") {
                TextField("Find country or code", text: $search)
                ForEach(Self.countries.filter {
                    !guide.selected.contains($0) && (search.isEmpty || Self.name($0).localizedStandardContains(search) || $0.localizedCaseInsensitiveContains(search))
                }, id: \.self) { code in
                    country(code)
                }
            }
        }
        #if os(macOS)
        .formStyle(.grouped)
        #else
        .navigationTitle("TV Guide")
        #endif
    }

    private func country(_ code: String) -> some View {
        Toggle(isOn: Binding(get: { guide.selected.contains(code) }, set: { guide.select(code, enabled: $0) })) {
            VStack(alignment: .leading) {
                Text("\(Self.name(code)) · \(code)")
                if guide.loading == code {
                    Text("Loading…").font(.caption)
                } else if let problem = guide.errors[code] {
                    Text(problem).font(.caption).foregroundStyle(.orange)
                }
                if let saved = guide.index.countries[code] {
                    Text("\(saved.listings.count) channels · \(saved.fetched.formatted(date: .abbreviated, time: .shortened))")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
    }
}

struct GuideMapping: View {
    let channel: Channel
    let source: Source.ID
    private let guide = ExtraGuide.shared
    @Environment(\.dismiss) private var dismiss
    @State private var search = ""

    var body: some View {
        let current = guide.index.station(channel, source: source)
        let manual = guide.index.overrides[GuideIndex.key(channel, source)] != nil
        VStack(alignment: .leading) {
            HStack {
                Text(channel.name).font(.headline).lineLimit(1)
                Spacer()
                Button("Done") { dismiss() }
            }
            Text("Fallback guide · \(current?.name ?? "No match")").foregroundStyle(.secondary)
            Button(manual ? "Reset to Automatic" : "Automatic Matching") {
                guide.assign(nil, to: channel, source: source)
                dismiss()
            }.disabled(!manual)
            TextField("Search by channel name or ID", text: $search)
            List {
                ForEach(guide.selected.sorted(), id: \.self) { code in
                    if let country = guide.index.countries[code] {
                        Section(code) {
                            ForEach(country.sortedStations.filter {
                                search.isEmpty || $0.name.localizedStandardContains(search) || $0.xmlID.localizedStandardContains(search)
                            }) { station in
                                Button {
                                    guide.assign(station, to: channel, source: source)
                                    dismiss()
                                } label: {
                                    HStack {
                                        Text(station.name)
                                        Text(station.xmlID).font(.caption).foregroundStyle(.secondary)
                                        Spacer()
                                        if current?.id == station.id { Image(systemName: "checkmark") }
                                    }
                                    .contentShape(Rectangle())
                                }
                                #if os(macOS)
                                .buttonStyle(.plain)
                                #endif
                            }
                        }
                    }
                }
            }
            .overlay {
                if guide.index.countries.isEmpty {
                    Text(guide.loading != nil ? "Loading guides…" : "Select countries in Settings → TV Guide.")
                }
            }
        }
        .padding()
        #if os(macOS)
        .frame(width: 480, height: 500)
        #endif
    }
}
