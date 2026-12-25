import Foundation

// ponytail: one self-check for the only tricky logic here — the M3U parser.
// Run with ./build.sh test

let sample = """
#EXTM3U
#EXTINF:-1 tvg-id="bbc1" tvg-logo="http://x/logo.png" group-title="News, Sports",BBC One HD
http://example.com/live/1.m3u8
#EXTINF:-1,No Attributes
relative/stream.m3u8
bare-url-without-extinf.m3u8
"""

let base = URL(fileURLWithPath: "/tmp/playlist.m3u")
let cs = parseM3U(sample, base: base)

assert(cs.count == 3, "expected 3 entries, got \(cs.count)")
assert(cs[0].name == "BBC One HD", cs[0].name)
assert(cs[0].group == "News, Sports", cs[0].group)   // comma inside quotes must not split
assert(cs[0].logo?.absoluteString == "http://x/logo.png")
assert(cs[0].url.absoluteString == "http://example.com/live/1.m3u8")
assert(cs[1].name == "No Attributes" && cs[1].group == "Playlist", cs[1].group)
assert(cs[1].url.path == "/tmp/relative/stream.m3u8", cs[1].url.path)  // relative to playlist
assert(cs[2].name == "bare-url-without-extinf.m3u8", cs[2].name)

var s = Server(host: "http://tv.example.com:8080/", username: "u", password: "p")
assert(Xtream.base(s) == "http://tv.example.com:8080", Xtream.base(s))
s.host = "tv.example.com"
assert(Xtream.base(s) == "http://tv.example.com", Xtream.base(s))
assert(Xtream.string(["stream_id": 42], "stream_id") == "42")

// EPG text: panels base64 it, inconsistently.
assert(decodeEPGText("UHJlbWllciBMZWFndWU=") == "Premier League", decodeEPGText("UHJlbWllciBMZWFndWU="))
assert(decodeEPGText("Premier League") == "Premier League")   // not base64 -> passed through
assert(decodeEPGText("News") == "News", decodeEPGText("News")) // 4 chars: valid base64, invalid UTF-8
assert(decodeEPGText("AAAA") == "AAAA", decodeEPGText("AAAA")) // control chars -> must not decode
assert(decodeEPGText("Live TV!") == "Live TV!")                // punctuation -> strict base64 rejects
assert(decodeEPGText("") == "")

// Xtream account / subscription info parsing (strings, numbers, unlimited expiry, trial).
let accountJSON = #"""
{
  "user_info": {
    "status": "Active",
    "exp_date": "1800000000",
    "is_trial": "0",
    "active_cons": 1,
    "max_connections": "3",
    "allowed_output_formats": ["m3u8", "ts"]
  },
  "server_info": {
    "timezone": "Europe/London"
  }
}
"""#
let acc = Xtream.parseAccountInfo(Data(accountJSON.utf8))!
assert(acc.isActive && !acc.isTrial)
assert(acc.expiresAt == Date(timeIntervalSince1970: 1_800_000_000))
assert(acc.connectionsSummary == "1 / 3")
assert(acc.allowedFormats == ["m3u8", "ts"])
assert(acc.timezone == "Europe/London")
assert(acc.daysRemaining(from: Date(timeIntervalSince1970: 1_800_000_000 - 86_400 * 5)) == 5)

let unlimitedJSON = #"{"user_info":{"status":"Active","exp_date":null,"is_trial":"1","max_connections":"2"}}"#
let unlim = Xtream.parseAccountInfo(Data(unlimitedJSON.utf8))!
assert(unlim.expiresAt == nil && unlim.isTrial && unlim.connectionsSummary == "max 2")
assert(Xtream.parseAccountInfo(Data("{}".utf8)) == nil)

// Decodable EPG parsing (wrapped envelope + bare array, numeric & string timestamps).
let epgJSON = #"""
{
  "epg_listings": [
    {"id": 2, "title": "UHJlbWllciBMZWFndWU=", "description": "Match", "start_timestamp": "2000", "stop_timestamp": "3000"},
    {"id": "1", "title": "Warmup", "description": "", "start_timestamp": 1000, "stop_timestamp": 2000}
  ]
}
"""#
let progs = Xtream.parseEPG(Data(epgJSON.utf8))
assert(progs.count == 2 && progs[0].title == "Warmup" && progs[1].title == "Premier League")
assert(progs[0].start == Date(timeIntervalSince1970: 1000) && progs[1].id == "2")

// Export has to survive our own parser, or the file is no use to anyone else either.
let roundTripped = parseM3U(exportM3U(cs), base: base)
assert(roundTripped.count == cs.count, "\(roundTripped.count) != \(cs.count)")
for (a, b) in zip(cs, roundTripped) {
    assert(a.name == b.name, "\(a.name) != \(b.name)")
    assert(a.group == b.group, "\(a.group) != \(b.group)")
    assert(a.url == b.url, "\(a.url) != \(b.url)")
    assert(a.logo == b.logo, "\(String(describing: a.logo)) != \(String(describing: b.logo))")
}
assert(exportM3U([]).hasPrefix("#EXTM3U"))

// The header is informational; it must not confuse a parser reading the file back.
let headed = exportM3U(cs, note: "my portal (favorites)")
assert(headed.hasPrefix("#EXTM3U\n# Exported from Xstream"), String(headed.prefix(60)))
assert(headed.contains("# my portal (favorites)"))
assert(headed.contains("# 3 channels, "))
assert(exportM3U([Channel(id: "1", name: "One", group: "G", logo: nil,
                          url: URL(string: "http://x/1.ts")!)]).contains("# 1 channel, "))
assert(parseM3U(headed, base: base) == parseM3U(exportM3U(cs), base: base), "header changed parsing")

// Real portals carry quotes in group names and stray whitespace in channel names —
// both showed up in a 29k-channel export. Pin the documented normalisation.
let tricky = [Channel(id: "x", name: "Ch \" One ", group: "US | \"Big Four\" Locals",
                      logo: nil, url: URL(string: "http://example.com/live/1.ts")!)]
let trickyBack = parseM3U(exportM3U(tricky), base: nil)
assert(trickyBack[0].url == tricky[0].url, "url must survive exactly")
assert(trickyBack[0].group == "US | 'Big Four' Locals", trickyBack[0].group)
assert(trickyBack[0].name == "Ch \" One", trickyBack[0].name)   // parser trims the trailing space
// And stable from there — a second trip changes nothing.
assert(parseM3U(exportM3U(trickyBack), base: nil) == trickyBack)

// Per-source filter: sections, hidden categories, order.
func ch(_ id: String, _ group: String) -> Channel {
    Channel(id: id, name: id, group: group, logo: nil, url: URL(string: "http://x/\(id)")!)
}
let mixed = [ch("live-1", "News"), ch("live-2", "Sport"), ch("vod-3", "Movies · Action"), ch("m3u-0", "News")]
var f = SourceFilter()
assert(f.apply(mixed) == mixed, "default filter must show everything")
f.movies = false
assert(f.apply(mixed).map(\.id) == ["live-1", "live-2", "m3u-0"])
f.movies = true; f.live = false
assert(f.apply(mixed).map(\.id) == ["vod-3", "m3u-0"], "M3U entries are not a section")
f.live = true; f.hidden = ["Sport"]
assert(f.apply(mixed).map(\.id) == ["live-1", "vod-3", "m3u-0"])
// showNew off: a category added after the last save stays hidden.
f.known = ["News", "Sport", "Movies · Action"]; f.showNew = false
assert(f.isVisible(group: "News") && !f.isVisible(group: "Kids"))
f.showNew = true
assert(f.isVisible(group: "Kids"))

assert(SourceFilter().sorted(["b", "A", "c", "b"]) == ["A", "b", "c"], "A–Z, deduplicated")
f.order = ["Sport", "Gone", "News", "Sport"]
assert(f.sorted(["Arts", "News", "Sport", "Zoo"]) == ["Sport", "News", "Arts", "Zoo"],
       f.sorted(["Arts", "News", "Sport", "Zoo"]).joined(separator: ","))

// Older sources.json files have no filter, and older filters may lack newer keys.
let oldJSON = #"[{"id":"7D3F7A43-1A7C-4C1E-9C55-2B0E2F1E7A11","name":"p","kind":{"m3u":{"path":"/x"}}}]"#
let old = try! JSONDecoder().decode([Source].self, from: Data(oldJSON.utf8))
assert(old[0].filter == nil)
let partial = try! JSONDecoder().decode(SourceFilter.self, from: Data(#"{"movies":false}"#.utf8))
assert(!partial.movies && partial.live && partial.showNew && partial.hidden.isEmpty)
var withFilter = old[0]; withFilter.filter = f
let back = try! JSONDecoder().decode(Source.self, from: JSONEncoder().encode(withFilter))
assert(back == withFilter, "filter must round-trip")

// ChannelIndex: pre-indexed groups, O(1) lookup, category filtering, and search.
let idxFilter = {
    var sf = SourceFilter()
    sf.order = ["Sport", "News"]
    return sf
}()
let dup = Channel(id: "live-1", name: "Duplicate", group: "News", logo: nil, url: URL(string: "http://x/dup")!)
let idxChannels = [
    Channel(id: "live-1", name: "BBC News", group: "News", logo: nil, url: URL(string: "http://x/1")!),
    dup,
    Channel(id: "live-2", name: "Sky Sports HD", group: "Sport", logo: nil, url: URL(string: "http://x/2")!),
    Channel(id: "vod-3", name: "Movies · Action Hero", group: "Movies · Action", logo: nil, url: URL(string: "http://x/3")!),
]
let idx = ChannelIndex(channels: idxChannels, filter: idxFilter)
assert(idx.groups == [ChannelIndex.allGroup, ChannelIndex.favoritesGroup, "Sport", "News", "Movies · Action"],
       idx.groups.joined(separator: ","))
assert(idx.byID["live-1"]?.name == "BBC News", "first entry wins on duplicate id")
assert(idx.byID["missing"] == nil)
assert(idx.base(group: ChannelIndex.allGroup, favorites: []).count == 4)
assert(idx.base(group: "Sport", favorites: []).map(\.id) == ["live-2"])
assert(idx.base(group: "Unknown", favorites: []).isEmpty)
let favs = [idxChannels[0], idxChannels[2]]
assert(idx.base(group: ChannelIndex.favoritesGroup, favorites: favs).map(\.id) == ["live-1", "live-2"])
assert(idx.filter(group: ChannelIndex.allGroup, query: "  sports  ", favorites: favs).map(\.id) == ["live-2"])
assert(idx.filter(group: ChannelIndex.favoritesGroup, query: "bbc", favorites: favs).map(\.id) == ["live-1"])
assert(idx.filter(group: "News", query: "   ", favorites: favs).count == 2)

// Large-portal index & filter sanity check (30k channels).
let big: [Channel] = (0..<30_000).map { i in
    Channel(id: "live-\(i)", name: i == 19_999 ? "Kringvarp Føroya HD" : "Channel \(i)",
            group: "Group \(i % 50)", logo: nil, url: URL(string: "http://x/\(i)")!)
}
let bigIdx = ChannelIndex(channels: big, filter: SourceFilter())
assert(bigIdx.groups.count == 52)
assert(bigIdx.byID["live-19999"]?.name == "Kringvarp Føroya HD")
assert(bigIdx.byGroup["Group 49"]?.count == 600)
assert(bigIdx.filter(group: ChannelIndex.allGroup, query: "kringvarp", favorites: []).map(\.id) == ["live-19999"])
assert(bigIdx.filter(group: "Group 49", query: "føroya", favorites: []).map(\.id) == ["live-19999"])

// Recents tracking & resolution (newest first, deduplicated).
var recentStore: [String: [String]] = [:]
let sid = UUID()
Recents.record(sid, channelName: "BBC News", in: &recentStore)
Recents.record(sid, channelName: "Sky Sports HD", in: &recentStore)
Recents.record(sid, channelName: "BBC News", in: &recentStore)
let resolvedRecents = Recents.resolve(sid, from: recentStore, in: idxChannels)
assert(resolvedRecents.map(\.name) == ["BBC News", "Sky Sports HD"])
assert(idx.base(group: ChannelIndex.recentsGroup, favorites: [], recents: resolvedRecents).map(\.id) == ["live-1", "live-2"])
Recents.remove(sid, channelName: "BBC News", in: &recentStore)
assert(Recents.resolve(sid, from: recentStore, in: idxChannels).map(\.name) == ["Sky Sports HD"])
Recents.clear(sid, in: &recentStore)
assert(Recents.resolve(sid, from: recentStore, in: idxChannels).isEmpty)

// Quality badge parsing (ASCII, Unicode superscripts, precedence, no false positives).
assert(Channel.parseQuality("DK: DR1 RAW") == .raw)
assert(Channel.parseQuality("DK: DR1 ᴿᴬᵂ") == .raw)
assert(Channel.parseQuality("Sky Sports 4K UHD") == .uhd4K)
assert(Channel.parseQuality("Cinema ⁴ᴷ") == .uhd4K)
assert(Channel.parseQuality("TV2 ᶠᴴᴰ") == .fhd)
assert(Channel.parseQuality("HBO [1080p]") == .fhd)
assert(Channel.parseQuality("BBC One ᴴᴰ") == .hd)
assert(Channel.parseQuality("ESPN (SD)") == .sd)
assert(Channel.parseQuality("Sky 4K HD") == .uhd4K)
assert(Channel.parseQuality("Shadowhunters") == nil)
assert(Channel.parseQuality("Draw Together") == nil)
assert(Channel.parseQuality("USDA Channel") == nil)
assert(ChannelQuality.uhd4K.isHighDefinition && ChannelQuality.raw.isHighDefinition)
assert(ChannelQuality.fhd.isHighDefinition && ChannelQuality.hd.isHighDefinition)
assert(!ChannelQuality.sd.isHighDefinition)

// StreamProbe quality classification & HLS segment resolution.
let goodProbe = StreamProbeResult(channelName: "DR1", resolvedHost: "edge.tv", ttfbMs: 40, pingMs: 35, jitterMs: 5, throughputMbps: 18.5, sampledBytes: 4_000_000, testedAt: Date())
let fairProbe = StreamProbeResult(channelName: "DR1", resolvedHost: "edge.tv", ttfbMs: 210, pingMs: 200, jitterMs: 20, throughputMbps: 6.2, sampledBytes: 1_500_000, testedAt: Date())
let poorProbe = StreamProbeResult(channelName: "DR1", resolvedHost: "edge.tv", ttfbMs: 450, pingMs: 420, jitterMs: 80, throughputMbps: 1.8, sampledBytes: 400_000, testedAt: Date())
assert(goodProbe.quality == .good)
assert(fairProbe.quality == .fair)
assert(poorProbe.quality == .poor)
let hlsSample = "#EXTM3U\n#EXT-X-VERSION:3\n#EXTINF:6.0,\nseg001.ts\n"
let seg = StreamProbe.firstSegmentURL(in: hlsSample, base: URL(string: "http://cdn.example.com/live/index.m3u8")!)
assert(seg?.absoluteString == "http://cdn.example.com/live/seg001.ts", seg?.absoluteString ?? "nil")

// Generic XML Portal directory & XML item parsing + URL signing.
let dirHTML = """
<a href="?C=N;O=D">Name</a>
<a href="/xml/">Parent Directory</a>
<a href="recycle_bin/">recycle_bin/</a>
<a href="sports/">Sports/</a>
<a href="live_tv.xml">live_tv.xml</a>
"""
let dirLinks = XMLPortal.parseDirectoryLinks(dirHTML, baseURL: URL(string: "https://portal.example.com/xml/")!)
assert(dirLinks.count == 2)
assert(dirLinks[0].isDirectory && dirLinks[0].name == "Sports")
assert(!dirLinks[1].isDirectory && dirLinks[1].name == "live_tv.xml")

let portalXML = """
<items>
  <item>
    <title>Match 1 HD</title>
    <link>https://edge.example.com/live/m1.m3u8</link>
    <thumbnail>https://edge.example.com/logo.png</thumbnail>
    <epgdata>Team A vs Team B/NL/Kickoff 20:00</epgdata>
  </item>
  <item>
    <title>Match 2</title>
    <link>https://edge.example.com/live/m2a.m3u8</link>
    <link>https://edge.example.com/live/m2b.m3u8</link>
  </item>
</items>
"""
let xmlCh = XMLPortal.parseXMLItems(portalXML, group: "Live")
assert(xmlCh.count == 3)
assert(xmlCh[0].name == "Match 1 HD" && xmlCh[0].notes == "Team A vs Team B\nKickoff 20:00")
assert(xmlCh[1].name == "1) Match 2" && xmlCh[2].name == "2) Match 2")
let signed = XMLPortal.signedURL(xmlCh[0].url, hash: "abc123")
assert(signed.absoluteString == "https://edge.example.com/live/m1.m3u8?wmsAuthSign=abc123")

// iCloud Drive SyncBundle merge & credential preservation.
let s1 = Source(name: "Portal A", kind: .xtream(Server(host: "http://a.example.com", username: "u1", password: "secret1")))
let s2 = Source(name: "Portal B", kind: .xtream(Server(host: "http://b.example.com", username: "u2", password: "secret2")))
let localB = SyncBundle(
    updatedAt: Date(timeIntervalSince1970: 500),
    sources: [s1],
    favorites: ["\(s1.id.uuidString)|DR1"],
    recents: [s1.id.uuidString: ["DR1", "TV2"]],
    preferences: SyncedPreferences(defaultPlayer: "builtin", autoSubtitles: false, bufferProfile: "fast")
)
let remoteB = SyncBundle(
    updatedAt: Date(timeIntervalSince1970: 200),
    sources: [s2],
    favorites: ["\(s2.id.uuidString)|BBC"],
    recents: [s1.id.uuidString: ["TV2", "NRK"]],
    preferences: SyncedPreferences(defaultPlayer: "vlc", bufferProfile: "smooth")
)
let mergedB = CloudSync.merge(local: localB, remote: remoteB)
assert(mergedB.sources.count == 2)
assert(mergedB.favorites.count == 2)
assert(mergedB.recents[s1.id.uuidString] == ["TV2", "NRK", "DR1"])
assert(mergedB.preferences.bufferProfile == "smooth")
assert(mergedB.preferences.defaultPlayer == "vlc")
assert(mergedB.preferences.autoSubtitles == false) // fallback when nil in remote
let encodedSync = try! JSONEncoder().encode(mergedB)
let decodedSync = try! JSONDecoder().decode(SyncBundle.self, from: encodedSync)
assert(decodedSync == mergedB)
if case .xtream(let srv) = decodedSync.sources.first(where: { $0.id == s1.id })?.kind {
    assert(srv.password == "secret1")
} else {
    assertionFailure("expected xtream source with preserved password")
}

// Playlist links (the only kind of playlist Apple TV can use) versus file paths
assert(remotePlaylistURL("http://x.example/get.php?type=m3u_plus")?.host == "x.example")
assert(remotePlaylistURL(" https://x.example/list.m3u \n") != nil)
assert(remotePlaylistURL("/Users/me/list.m3u") == nil)
assert(remotePlaylistURL("http://") == nil)

// Apple TV: the management page's requests, and the iCloud backup.
let post = Data("POST /api/login?x=1 HTTP/1.1\r\nHost: tv\r\nContent-Length: 4\r\n\r\nabcd".utf8)
if case .ready(let request) = WebRequest.parse(post) {
    assert(request.method == "POST" && request.path == "/api/login", request.path)
    assert(request.headers["host"] == "tv" && request.body == Data("abcd".utf8))
} else { assertionFailure("complete request not recognised") }
assert(WebRequest.parse(post.dropLast()) == .incomplete)            // body still arriving
assert(WebRequest.parse(Data("GET / HT".utf8)) == .incomplete)
assert(WebRequest.parse(Data("nonsense\r\n\r\n".utf8)) == .invalid)
assert(WebRequest.parse(Data("POST / HTTP/1.1\r\nContent-Length: -1\r\n\r\n".utf8)) == .invalid)
assert(WebRequest.parse(Data("POST / HTTP/1.1\r\nContent-Length: 99999999\r\n\r\n".utf8)) == .invalid)
assert(WebRequest.parse(Data(repeating: 65, count: WebRequest.maxHeader + 1)) == .invalid)

let portal = Source(name: "Home", kind: .xtream(Server(host: "http://a.example", username: "u", password: "secret")))
let link = Source(name: "List", kind: .m3u(path: "http://b.example/get?password=secret"))
let page = String(decoding: try! JSONEncoder().encode([WebServer(portal, current: true), WebServer(link, current: false)]), as: UTF8.self)
assert(!page.contains("secret"), page)                              // credentials never reach the browser

var form = WebServerForm(id: nil, name: " ", type: "xtream", address: "http://c.example", username: "v")
form.movies = false
let edited = try! form.source(replacing: portal)
assert(edited.id == portal.id && edited.name == "c.example" && edited.filter?.movies == false)
assert(edited.kind == .xtream(Server(host: "http://c.example", username: "v", password: "secret")))  // blank keeps it
assert((try? form.source(replacing: nil)) == nil)                   // a new server needs a password
assert((try? form.source(replacing: link)) == nil)                  // and so does another type
assert(try! WebServerForm(type: "m3u").source(replacing: link).kind == link.kind)
assert((try? WebServerForm(type: "m3u", address: "file:///etc/passwd").source(replacing: nil)) == nil)

var renamed = portal
renamed.name = "Old name"
let backup = ServerBackup(servers: [portal], favorites: [])
assert(backup.missing(from: [link]) == [portal] && backup.missing(from: [renamed]).isEmpty)
assert(backup.restored(into: [link, renamed]) == [link, portal])    // the backup wins, extras stay
assert(try! JSONDecoder().decode(ServerBackup.self, from: JSONEncoder().encode(backup)).servers == [portal])

// Apple TV: which mode the TV should switch to for a stream.
assert(refreshRate(forFPS: 25) == 50 && refreshRate(forFPS: 49.95) == 50)   // no switch between these
assert(refreshRate(forFPS: 23.98) == 23.976 && refreshRate(forFPS: 29.97) == 59.94)
assert(refreshRate(forFPS: 0) == nil && refreshRate(forFPS: 37) == nil && refreshRate(forFPS: 90_000) == nil)

print("ok — \(cs.count) channels parsed, all checks passed")
