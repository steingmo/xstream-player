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

// Series: a section of its own, the episodes in whatever shape the server sends, and where you are.
assert(partial.series, "older filters show series")
var noSeries = SourceFilter(); noSeries.series = false
assert(noSeries.apply(mixed + [ch("series-9", "Series · Drama")]) == mixed)
assert(!ch("series-9", "x").isLive && !ch("episode-9", "x").isLive && ch("live-1", "x").isLive && ch("m3u-0", "x").isLive)
let tv = Server(host: "tv.example", username: "u", password: "p")
let shows = Xtream.parseSeries(
    Data(#"[{"series_id":7,"name":"Dark","category_id":"3","cover":"http://x/d.jpg","plot":"A town."},{"name":"no id"},{"series_id":"8","name":"Lost","category_id":null}]"#.utf8),
    categories: Data(#"[{"category_id":3,"category_name":"Drama"}]"#.utf8), server: tv)!
assert(shows.map(\.id) == ["series-7", "series-8"] && shows.map(\.group) == ["Series · Drama", "Series · All"])
assert(shows[0].savedName != ch("vod-1", "x").savedName && shows[0].savedName == "Series · Dark")
assert(Xtream.parseSeries(Data("[]".utf8), categories: Data(), server: tv)! == [])
assert(Xtream.parseSeries(Data("<html>".utf8), categories: Data(), server: tv) == nil)
let byKey = Xtream.parseSeriesDetails(Data(#"{"info":{"plot":"P","releaseDate":"2017-12-01","rating":"0"},"episodes":{"0":[{"id":"50","episode_num":1,"title":"Special"}],"2":[{"id":"21","episode_num":"1","season":2,"title":"Dark - S02E01 - Beginnings","container_extension":"mkv","info":[]}],"1":[{"id":12,"episode_num":2,"title":"Dark S01E02"},{"id":11,"episode_num":1,"title":"Secrets","info":{"duration_secs":3000,"plot":"E"}}]}}"#.utf8), server: tv, name: "Dark")!
assert(byKey.episodes.map(\.id) == ["11", "12", "21", "50"] && byKey.seasons == [1, 2, 0], "specials last")
assert(byKey.episodes.map(\.title) == ["Secrets", "", "Beginnings", "Special"])
assert(byKey.episodes[2].url.absoluteString == "http://tv.example/series/u/p/21.mkv")
assert(byKey.episodes[0].length == 3000 && byKey.year == "2017" && byKey.rating == nil)
let byList = Xtream.parseSeriesDetails(Data(#"{"info":[],"episodes":[[{"id":"1","season":1,"episode_num":1,"title":"Episode 1"}],[{"id":"2","season":2,"episode_num":1,"title":""}]]}"#.utf8), server: tv, name: "Lost")!
assert(byList.seasons == [1, 2] && byList.episodes.allSatisfy { $0.title.isEmpty })
assert(Xtream.parseSeriesDetails(Data("[]".utf8), server: tv, name: "x") == nil)
assert(Xtream.episodeTitle("24 - 9:00 A.M.", series: "24") == "9:00 A.M.")
assert(byKey.episodes[0].channel(of: shows[0]).name == "Dark · S1 E1 · Secrets")
assert(byKey.episodes[0].channel(of: shows[0]).episodeParts! == ("Dark", "S1 E1 · Secrets"))
assert(byKey.episodes[1].channel(of: shows[0]).episodeParts! == ("Dark", "S1 E2") && shows[0].episodeParts == nil)

var seen = SeriesProgress()
let order = byKey.episodes.map(\.id)
assert(seen.next(in: byKey.episodes)?.id == "11")
seen.record("11", at: 600, of: 3000, in: order)
assert(seen.start(of: "11") == 595 && seen.start(of: "12") == 0 && seen.next(in: byKey.episodes)?.id == "11")
seen.record("11", at: 2900, of: 3000, in: order)
assert(seen.watched == ["11"] && seen.episode == "12" && seen.start(of: "12") == 0)
seen.record("50", at: 100, of: 100, in: order)
assert(seen.episode == nil && seen.next(in: byKey.episodes)?.id == "12", "goes on with what is left")
seen.watched = Set(order)
assert(seen.next(in: byKey.episodes) == nil)
seen.record("12", at: 40, of: 0, in: order)
assert(seen.position == 40 && !SeriesProgress.isFinished(at: 40, of: 0), "length not known yet")
let many = Dictionary(uniqueKeysWithValues: (0..<400).map { ("\($0)", SeriesProgress(updated: Date(timeIntervalSince1970: Double($0)))) })
let kept = SeriesProgressStore.trimmed(many)
assert(kept.count == SeriesProgressStore.most && kept["399"] != nil && kept["0"] == nil)
assert(try! JSONDecoder().decode(SeriesProgress.self, from: JSONEncoder().encode(seen)) == seen)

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

// gonna.mobi's schedule page: British time, codes from the channel list, no end times.
let codesXML = """
<items><item><title>Sky Sports Action</title><link>https://e.example.com/live/ssacthd/playlist.m3u8</link><channel>SSACT HD</channel></item>
<item><title>Sky Sports F1</title><link>https://e.example.com/live/ssf1hd/playlist.m3u8</link><channel>SSACT HD</channel></item>
<item><title>Sky Sports Main Event</title><link>https://e.example.com/live/ssmainhd/playlist.m3u8</link><channel>SSMAIN HD</channel></item></items>
"""
let coded = XMLPortal.parseXMLItems(codesXML, group: "Main")
assert(coded.map(\.epgID) == ["ssact", "ssf1", "ssmain"])
assert(xmlCh.allSatisfy { $0.epgID == nil })

let scheduleHTML = """
<h2><font>Trials</font></h2><h2><span style="x" open="" sans";"=""><b>Friday 1st January</b></span></h2>\r
<br>\r
<h4><span>12:00 Hearts vs. Hibernian * - SPFL - <a href="/live-tv/ssmain.html">SSMAIN</a> / <a href="/live-tv/epl1.html">EPL1</a></span></h4>
<h4>13:15 Man Utd vs. Brighton &amp; Hove Albion * - EPL Week 20 - <a>SSMAIN</a></h4><br>
<h4>18:00 New York Jets vs. New England Patriots * - NFL - <a>SSACT</a></h4>
<h4>23:30 India vs. Sri Lanka * - Cricket - <a>SSF1</a></h4>
<h4>01:15 Replay Night - RACUK</h4>
<h4>Note: Events marked with an asterisk may start with a delay - or not</h4>
<h2>Saturday 2nd January</h2><h4>15:00 World Championship - Darts - SSMAIN</h4>
"""
let utc = ISO8601DateFormatter()
let eventsPage = PortalSchedule(html: scheduleHTML, now: utc.date(from: "2026-12-31T23:00:00Z")!)
let ssmain = eventsPage.programmes["ssmain"]!
assert(ssmain.map(\.title) == ["Hearts vs. Hibernian", "Man Utd vs. Brighton & Hove Albion", "World Championship"])
assert(ssmain[0].start == utc.date(from: "2027-01-01T12:00:00Z")! && ssmain[0].stop == ssmain[1].start)
assert(eventsPage.programmes["epl1"]![0].stop == utc.date(from: "2027-01-01T14:00:00Z")!)
assert(ssmain[2].start == utc.date(from: "2027-01-02T15:00:00Z")!)
assert(eventsPage.programmes["ractv"]![0].start == utc.date(from: "2027-01-02T01:15:00Z")!)   // past midnight
assert(Set(eventsPage.broadcasts.filter { $0.sport == nil }.map(\.name)) == ["Hearts – Hibernian", "Man Utd – Brighton & Hove Albion"])   // no NFL, no cricket
assert(eventsPage.broadcasts.filter { $0.sport != nil }.map { "\($0.name) \($0.sport!)" } == ["World Championship darts"])
let summer = PortalSchedule(html: "<h2>Saturday 14th August</h2><h4>15:00 A vs. B - EPL - EPL1</h4>", now: utc.date(from: "2027-08-14T08:00:00Z")!)
assert(summer.programmes["epl1"]![0].start == utc.date(from: "2027-08-14T14:00:00Z")!)
let nextDay = PortalSchedule(html: "<h2>Saturday 2nd January</h2><h4>15:00 X vs. Y - EPL - EPL2</h4>", now: utc.date(from: "2027-01-02T01:00:00Z")!)
assert(nextDay.keeping(eventsPage, at: utc.date(from: "2027-01-02T01:00:00Z")!).programmes["ssf1"]!.count == 1)
assert(PortalSchedule.isLoginPage("<title>Please login</title>") && !PortalSchedule.isLoginPage(scheduleHTML))
assert(PortalSchedule.url(for: XMLPortalServer(baseURL: "https://gonna.mobi/")) != nil)
assert(PortalSchedule.url(for: XMLPortalServer(baseURL: "https://gonna.mobi.example.com")) == nil)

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
let page = String(decoding: try! JSONEncoder().encode([WebServer(portal, current: true, sports: true), WebServer(link, current: false, sports: true)]), as: UTF8.self)
assert(!page.contains("secret"), page)                              // credentials never reach the browser

var form = WebServerForm(id: nil, name: " ", type: "xtream", address: "http://c.example", username: "v")
form.movies = false
form.series = false
let edited = try! form.source(replacing: portal)
assert(edited.id == portal.id && edited.name == "c.example" && edited.filter?.movies == false && edited.filter?.series == false)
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

// The frame rate stays on screen while Apple's player measures it unevenly.
var steady = SteadyFPS()
for fps in [3.0, 14, 21, 24.9, 25.1, 24.95, 25] { steady.add(fps) }
assert(steady.value == 0)                                            // still climbing
for fps in [25.02, 25, 22, 0, 0, 0, 0, 0, 0, 24.8, 17, 25] { steady.add(fps); assert(steady.value == 25) }
for fps in [50.1, 49.9, 50, 50, 50] { steady.add(fps) }
assert(steady.value == 50)                                           // the stream really changed


// Apple TV: the guide's boxes and where left and right lead.
do {
    let eight = Date(timeIntervalSince1970: 1_798_315_200)               // on the hour
    func at(_ minutes: Double) -> Date { eight.addingTimeInterval(minutes * 60) }
    func show(_ from: Double, _ to: Double) -> Programme {
        Programme(id: "\(from)", title: "", summary: "", start: at(from), stop: at(to))
    }
    let evening = [show(-20, 45), show(40, 60), show(100, 220)]          // overlaps by five minutes, then a hole
    let cells = GuideGrid.cells(evening, from: at(0), to: at(150))
    assert(cells.map(\.start) == [0, 45, 60, 90, 100].map(at) && cells.last?.stop == at(150), "\(cells)")
    assert(cells.map { $0.programme != nil } == [true, true, false, false, true])
    assert(GuideGrid.cells([], from: at(0), to: at(150)).count == 5)

    var time = at(10), seen: [Date] = []
    for _ in 1...5 { time = GuideGrid.later(than: time, in: evening, latest: at(200)); seen.append(time) }
    assert(seen == [45, 60, 90, 100, 200].map(at), "\(seen)")           // stops at the end of the guide
    seen = []
    for _ in 1...5 { time = GuideGrid.earlier(than: time, in: evening, earliest: at(10)); seen.append(time) }
    assert(seen == [90, 60, 40, 10, 10].map(at), "\(seen)")             // never before now

    assert(GuideGrid.window(showing: at(100), from: at(0)) == at(0))
    assert(GuideGrid.window(showing: at(125), from: at(0)) == at(90))
    assert(GuideGrid.window(showing: at(40), from: at(90)) == at(30))
}

// Apple TV: finding football in a portal's guide.
let kickOff = XMLTV.date("20261226150000 +0000")!
assert(kickOff.timeIntervalSince1970 == 1_798_297_200)
assert(XMLTV.date("20261226170000 +0200") == kickOff && XMLTV.date("202612261500") == kickOff)
assert(XMLTV.date("20261226100000 -0500") == kickOff && XMLTV.date("nonsense") == nil)
assert(XMLTV.date("20280229000000")!.timeIntervalSince(XMLTV.date("20280228000000")!) == 86_400)
assert(XMLTV.decodeEntities("Brighton &amp; Hove &#233;&#xe9; R&D") == "Brighton & Hove éé R&D")

let xmltv = Data("""
<?xml version="1.0"?><tv><channel id="a"><display-name>A & B</display-name></channel>
<programme start="20261226145500 +0000" stop="20261226171500 +0000" channel="SkySports.uk"><title lang="en">Live: Arsenal v Brighton &amp; Hove Albion</title><desc>Premier League football.</desc></programme>
<programme start="20261226150000 +0000" stop="20261226153000 +0000" channel="SkySports.uk"><title>Too short</title></programme>
<programme start="20261220150000 +0000" stop="20261220180000 +0000" channel="SkySports.uk"><title>Over long ago</title></programme>
<programme channel='tv3.dk' stop='20261226180000 +0100' start='20261226153000 +0100'><title><![CDATA[Superligaen: FC København - Brøndby IF, 18. runde]]></title><category>Fodbold</category><broken>
<programme start="20261226150000 +0000" stop="20261226170000 +0000" channel="cut.off"><title>Old</title><previously-shown/>
""".utf8)
var guideItems: [XMLTV.Item] = []
XMLTV.scan(xmltv, from: kickOff, to: kickOff.addingTimeInterval(86_400), minimum: 5400) { guideItems.append($0) }
assert(guideItems.map(\.channel) == ["SkySports.uk", "tv3.dk", "cut.off"], "\(guideItems)")
assert(guideItems[0].title == "Live: Arsenal v Brighton & Hove Albion" && guideItems[1].categories == ["Fodbold"])
assert(guideItems[2].isRepeat && !guideItems[0].isRepeat)

func football(_ title: String, _ summary: String = "", category: String = "", on channel: String = "x") -> String? {
    FootballFinder.broadcast(channelKey: channel, start: kickOff, stop: kickOff.addingTimeInterval(7200), title: title,
                             summary: summary, categories: [category]).map { "\($0.name)/\($0.detail)" }
}
func check(_ found: String?, _ expected: String?) { assert(found == expected, "\(found ?? "nil") instead of \(expected ?? "nil")") }
check(football("Live: Arsenal v Brighton & Hove Albion", "Premier League football."), "Arsenal – Brighton & Hove Albion/Premier League")
check(football("Superligaen: FC København - Brøndby IF, 18. runde"), "FC København – Brøndby IF/Superligaen")
check(football("Bundesliga: FC Bayern München - FC St. Pauli"), "FC Bayern München – FC St. Pauli/Bundesliga")
check(football("Betri deildin: HB - KÍ"), "HB – KÍ/Betri deildin")
check(football("Live EPL Football", "Chelsea v Man Utd. Coverage from Stamford Bridge."), "Chelsea – Man Utd/")
check(football("Premier League Football", "Live action as Leeds United v Everton (kick-off 3pm)."), "Leeds United – Everton/Premier League")
check(football("Arsenal vs Chelsea", category: "Soccer"), "Arsenal – Chelsea/")
check(football("Arsenal vs Chelsea", on: "skysportsfootball.uk"), "Arsenal – Chelsea/")
check(football("Premier League 15:00 Schalke 04 v Hannover 96"), "Schalke 04 – Hannover 96/Premier League")
check(football("Live Premier League"), "Live Premier League/Premier League")
check(football("Premier League - Highlights"), nil)
check(football("Premier League Darts: Littler v Humphries", "Live"), nil)
check(football("Live NFL: Cowboys v Eagles", category: "Football"), nil)
check(football("Handball Champions League: Kiel v Barcelona"), nil)
check(football("Championship Rugby: Bath v Exeter"), nil)
check(football("Australia v England", "The Ashes, fourth Test.", category: "Cricket"), nil)
check(football("Kramer vs. Kramer", "Drama from 1979.", category: "Film"), nil)
check(football("Premier League: Liverpool v Chelsea"), "Liverpool – Chelsea/Premier League")   // not "Live"
check(football("Football Focus"), nil)
check(football("Arsenal v Chelsea Replay", "Premier League"), nil)

func live(_ id: String, _ name: String, group: String = "UK| SPORTS", epg: String? = nil) -> Channel {
    Channel(id: "live-\(id)", name: name, group: group, logo: nil, url: URL(string: "http://x/\(id).m3u8")!, streamID: id, epgID: epg)
}
let sports = [live("1", "UK: Sky Sports HD", epg: "sky"), live("2", "UK: Sky Sports FHD", epg: "sky"),
              live("3", "DK: TV3 Sport", epg: "tv3"), live("4", "EPL 01: Arsenal vs Brighton @ 15:00"),
              live("5", "EPL 02: Leeds vs Everton 15:00"), live("6", "PPV: Fury vs Joshua")]
func on(_ channel: String, _ name: String, after minutes: Double, detail: String = "", isLive: Bool = true) -> Broadcast {
    Broadcast(channelKey: channel, name: name, detail: detail, start: kickOff.addingTimeInterval(minutes * 60),
              stop: kickOff.addingTimeInterval(minutes * 60 + 7200), isLive: isLive)
}
let matches = FootballFinder.matches([on("tv3", "FC Arsenal – Brighton", after: 30, detail: "Premier League"),
                                      on("sky", "Arsenal – Brighton", after: 0), on("gone", "Leeds – Everton", after: 0),
                                      on("sky", "HB – KÍ", after: -60)], channels: sports)
assert(matches.map(\.name) == ["HB – KÍ", "Arsenal – Brighton", "Leeds – Everton"], "\(matches.map(\.name))")
assert(matches[1].channels.first?.id == "live-2")                    // best picture first
assert(Set(matches[1].channels.map(\.id)) == ["live-1", "live-2", "live-3", "live-4"] && matches[1].start == kickOff)
assert(matches[1].detail == "Premier League" && matches[1].isOn(at: kickOff) && matches[2].start == nil)

// Apple TV: fixtures from steingmo.github.io/pl, and the channels they name.
let seasonPage = #"""
const TEAMS = [ {n:"Man Utd", c:"MUN", bg:"#D"}, {n:"Nott'm Forest",  c:"NFO", bg:"#1"}, {n:"Leeds", c:"LEE", bg:"#2"} ];
const FIXTURES = [["2026-12-26T15:00Z",18,0,1],["2026-12-29T20:00Z",19,2,0],["2027-05-08T14:00Z",36,1,2],["bad",1,0,9]];
const OVERRIDES = {"MUN-NFO":"SKY","LEE-MUN":null};
"""#
let season = PremierLeaguePage.parse(seasonPage)
assert(season.count == 3 && season[0].kickOff == kickOff && season[0].home == "Man Utd" && season[0].away == "Nott'm Forest")
assert(season[0].channels.first == "Sky Sports Main Event" && season[1].channels.isEmpty)
assert(season[2].channels.isEmpty)                                   // Saturday 15:00 British summer time
assert(PremierLeaguePage.parse("<html>moved</html>").isEmpty)

let listed = ChannelMatcher([live("1", "UK: SKY SPORTS MAIN EVENT FHD"), live("2", "UK| Sky Sport Main Event ᴴᴰ"),
                             live("3", "Sky Sports Mix"), live("4", "TV 2 Sport - 1", group: "Sports"), live("5", "DK: TV2 Sport 1")])
assert(listed.channels(named: "Sky Sports Main Event HD").map(\.id) == ["live-1", "live-2"])
assert(listed.channels(named: "TV2 Sport 1").map(\.id) == ["live-4", "live-5"] && listed.channels(named: "HD").isEmpty)

assert(listed.channels(named: "TV2 Sport 1 Norge HD").map(\.id) == ["live-4"])   // the other one is Danish
let common = ChannelMatcher([live("1", "DE: Sky Sport 1 HD"), live("2", "Sky Sport 1", group: "Sports"), live("3", "TV3 Sport", group: "Denmark")])
assert(common.channels(named: "Sky Sport 1 Deutsch HD").map(\.id) == ["live-1"])
assert(common.channels(named: "TV3 Sport Dansk HD [$] 📺").map(\.id) == ["live-3"])

let liveOnSatPage = #"""
<h2 class = time_head>Saturday</h2><span class = comp_head>English Premier League - Week 18</span><div class = blockfix >
<div class = fLeft style="width:270px;color:#800000">Brighton &amp; Hove v Leeds United</div><div class=notes></div>
<div class="fLeft_time_live dynamic-time" data-timestamp="1798297200">ST: 07:00</div>
<a class = chan_live_free onmouseover="return overlib('x');" onmouseout="return nd();">Sky Sports Main Event HD </a>
<a class = chan_live_iptvcable onmouseout="return nd();">Prime Video Dansk [$]</a>
<span class = comp_head>Russian Premier League - Week 3</span><div class = blockfix >
<div class = fLeft style="x">Zenit v Spartak</div><div class=notes>POSTPONED</div><div data-timestamp="1798297200"></div>
<span class = comp_head>Israeli State Cup - Round of 32</span><div class = blockfix >
<div class = fLeft style="x">Hapoel v Maccabi</div><div class=notes></div><div data-timestamp="1798297200"></div>
"""#
let satellite = LiveOnSat.parse(liveOnSatPage, from: kickOff.addingTimeInterval(-60), to: kickOff.addingTimeInterval(60))
assert(satellite == [Fixture(home: "Brighton & Hove", away: "Leeds United", competition: "Premier League", kickOff: kickOff,
                             channels: ["Sky Sports Main Event HD", "Prime Video Dansk [$]"]),
                     Fixture(home: "Hapoel", away: "Maccabi", competition: "Israeli State Cup", kickOff: kickOff, channels: [])], "\(satellite)")
assert(LiveOnSat.parse(liveOnSatPage, from: kickOff.addingTimeInterval(60), to: .distantFuture).isEmpty)

// Fixture pages: a few at a time, today's first, and none for a while after a refusal.
actor Site {
    var asked: [String] = []
    let refusesAfter: Int
    init(refusesAfter: Int) { self.refusesAfter = refusesAfter }
    func answer(_ url: URL) -> FixtureStore.Answer {
        asked.append(url.lastPathComponent)
        return asked.count > refusesAfter ? .refused : .page("")
    }
}
let friendly = Site(refusesAfter: .max), strict = Site(refusesAfter: 2)
let politeStore = FixtureStore(file: nil, gap: .zero) { await friendly.answer($0) }
let refusedStore = FixtureStore(file: nil, gap: .zero) { await strict.answer($0) }
for _ in 1...3 { _ = await politeStore.update(); _ = await refusedStore.update() }
let friendlyAsked = await friendly.asked, strictAsked = await strict.asked
assert(friendlyAsked.count == FixtureStore.maxRequests && friendlyAsked.first == "2day.php", "\(friendlyAsked)")
assert(strictAsked.count == 3, "\(strictAsked)")
let stillDue = await politeStore.due().map(\.path), dueAfterRefusal = await refusedStore.due().count
assert(stillDue == LiveOnSat.pages.dropFirst(4).map(\.path) && dueAfterRefusal == LiveOnSat.pages.count - 2)
let dueNextDay = await politeStore.due(at: Date() + 23 * 3600).map(\.path)
assert(dueNextDay.first == "2day" && dueNextDay.count == stillDue.count + 1, "\(dueNextDay)")

func sameTeam(_ a: String, _ b: String) -> Bool { TeamNames.isSame(TeamNames.words(a), TeamNames.words(b)) }
assert(sameTeam("Man Utd", "Manchester United") && sameTeam("Nott'm Forest", "Nottingham Forest") && sameTeam("Spurs", "Tottenham Hotspur"))
assert(sameTeam("Brighton", "Brighton & Hove Albion") && sameTeam("FC København", "Copenhagen") && !sameTeam("Man City", "Man Utd"))

let clubURLs = PremierLeagueCrests.clubs.compactMap { PremierLeagueCrests.url(for: $0.name) }
assert(Set(clubURLs).count == 20)
for (team, code) in [("Man Utd", 1), ("Manchester City FC", 43), ("Spurs", 6), ("Nott’m Forest", 17),
                     ("Brighton", 36), ("Newcastle", 4), ("AFC Bournemouth", 91), ("Coventry", 9)] {
    assert(PremierLeagueCrests.url(for: team)?.lastPathComponent == "t\(code)@x2.png")
}
for team in ["United", "City", "Liverpool Montevideo", "Barcelona", "West Ham United", "KÍ"] {
    assert(PremierLeagueCrests.url(for: team) == nil)
}

let withFixtures = FootballFinder.matches(
    [on("sky", "Manchester United – Nottingham Forest", after: -45), on("tv3", "Live Premier League", after: -30)],
    fixtures: season, channels: [live("1", "UK: Sky Sports 5 HD", epg: "sky"), live("2", "Sky Sports Main Event"), live("3", "TV3", epg: "tv3")])
assert(withFixtures.count == 1 && withFixtures[0].start == kickOff && withFixtures[0].name == "Man Utd – Nott'm Forest")
assert(Set(withFixtures[0].channels.map(\.id)) == ["live-1", "live-2"], "\(withFixtures[0].channels)")

// Replays look like any other match in most guides, so only fixtures and what is marked live count.
func saysLive(_ title: String, _ subtitle: String = "", _ summary: String = "") -> Bool? {
    FootballFinder.broadcast(channelKey: "x", start: kickOff, stop: kickOff.addingTimeInterval(7200), title: title,
                             subtitle: subtitle, summary: summary, categories: ["Football"])?.isLive
}
assert(saysLive("Live: Arsenal v Chelsea") == true && saysLive("Arsenal v Chelsea") == false)
assert(saysLive("Premier League", "Arsenal v Chelsea ᴸᶦᵛᵉ") == true && saysLive("Arsenal - Chelsea, direkte") == true)
assert(saysLive("Premier League", "", "Live action as Leeds United v Everton meet.") == true)
assert(saysLive("Liverpool v Chelsea", "", "Relive the match.") == false)
check(football("EFL: Bolton Wanderers v Burnley ᴸᶦᵛᵉ"), "Bolton Wanderers – Burnley/EFL")
let replays = FootballFinder.matches(
    [on("sky", "Man Utd – Nottingham Forest", after: -15, isLive: false),       // the fixture itself
     on("tv3", "Man Utd – Nottingham Forest", after: 300, isLive: false),       // and shown again
     on("tv3", "Man Utd – Nottingham Forest", after: 900),                      // still called live
     on("sky", "Man Utd – Nottingham Forest", after: 890, isLive: false),       // beside one that isn't
     on("tv3", "HB – KÍ", after: 1200), on("tv3", "Lecce – Inter", after: 0, isLive: false), on("tv3", "HB – KÍ", after: 600)],
    fixtures: season, channels: [live("1", "Sport 1", epg: "sky"), live("2", "Sport 2", epg: "tv3")])
assert(replays.map(\.name) == ["Man Utd – Nott'm Forest", "HB – KÍ"], "\(replays.map(\.name))")
assert(replays[0].channels.map(\.id) == ["live-1"])

// Both fixture sites can contribute different channels even without a single guide entry.
let otherListing = Fixture(home: "Manchester United", away: "Nottingham Forest", competition: "Premier League",
                           kickOff: kickOff, channels: ["TV3+ Dansk HD", "Sky Sports Main Event HD"])
let noGuide = ["4K", "FHD", "HD", "SD"].map { quality in
    Channel(id: "m3u-\(quality)", name: "UK | Sky Sports Premier League \(quality)", group: "Sports",
            logo: nil, url: URL(string: "https://example.org/\(quality)")!)
} + [live("plus", "DK: TV3+ SD"), live("normal", "DK: TV3 HD"), live("sky", "UK: Sky Sports Main Event HD"),
     live("other", "SE: TV3+ HD"),
     Channel(id: "vod-film", name: "Sky Sports Premier League", group: "Movies", logo: nil, url: URL(string: "https://example.org/movie")!)]
for listings in [[otherListing, season[0]], [season[0], otherListing]] {
    for guide in [[], [on("unrelated", "Manchester United – Nottingham Forest", after: 0)]] {
        let result = FootballFinder.matches(guide, fixtures: listings, channels: noGuide)
        assert(result.count == 1)
        let ids = result[0].channels.map(\.id)
        assert(ids.count == 6 && Set(ids) == ["m3u-4K", "m3u-FHD", "m3u-HD", "m3u-SD", "live-plus", "live-sky"], "\(ids)")
    }
}

// IPTV-EPG.org fallback: channel IDs, country boundaries, variants, gaps and manual mapping.
assert(cs[0].epgID == "bbc1" && cs[1].epgID == nil)
let extraXML = """
<tv>
  <channel id="TV3Plus.dk"><display-name>DK - TV3+</display-name></channel>
  <channel id="TV3.dk"><display-name>DK - TV3</display-name></channel>
  <programme start="20261226150000 +0000" stop="20261226170000 +0000" channel="TV3Plus.dk">
    <title>Premier League: Arsenal v Chelsea</title><desc>Live &amp; direct</desc>
  </programme>
  <programme start="20261226170000 +0000" stop="20261226173000 +0000" channel="TV3Plus.dk"><title>News</title></programme>
</tv>
"""
let danishGuide = try CountryGuide(data: Data(extraXML.utf8), country: "DK", fetched: kickOff, now: kickOff)
let guideSource = UUID()
var extraIndex = GuideIndex(countries: ["DK": danishGuide])
let plus = live("plusDK", "DK | TV 3+ FHD", group: "Denmark")
let unlabelled = parseM3U("#EXTM3U\n#EXTINF:-1 tvg-id=\"TV3Plus.dk\",My channel\nhttps://example.com/stream")[0]
assert(extraIndex.station(unlabelled, source: guideSource)?.xmlID == "TV3Plus.dk")
assert(extraIndex.station(plus, source: guideSource)?.xmlID == "TV3Plus.dk")
assert(extraIndex.station(live("x", "SE: TV3+ HD"), source: guideSource) == nil)
assert(extraIndex.station(live("y", "DK: TV3 HD"), source: guideSource)?.xmlID == "TV3.dk")
let provider = Programme(id: "primary", title: "Provider", summary: "", start: kickOff, stop: kickOff+7200)
assert(extraIndex.programmes(plus, source: guideSource, primary: [provider], now: kickOff).map(\.title) == ["Provider", "News"])
assert(extraIndex.programmes(unlabelled, source: guideSource, primary: [], now: kickOff).first?.summary == "Live & direct")
// Posters, for the row of what is on now.
let posterXML = """
<tv><channel id="film.uk"><display-name>UK - Film4</display-name></channel><channel id="one.uk"><display-name>UK - BBC One</display-name></channel>
<channel id="two.uk"><display-name>UK - BBC Two</display-name></channel>
<programme start="20261226150000 +0000" stop="20261226170000 +0000" channel="film.uk"><title>Casablanca</title><icon src="https://x.org/a.jpg"/></programme>
<programme start="20261226150000 +0000" stop="20261226153000 +0000" channel="one.uk"><title>News</title><icon src="https://x.org/b.jpg"/></programme>
<programme start="20261226150000 +0000" stop="20261226170000 +0000" channel="two.uk"><title>Golf</title><icon src=""/></programme></tv>
"""
let posters = GuideIndex(countries: ["UK": try CountryGuide(data: Data(posterXML.utf8), country: "UK", fetched: kickOff, now: kickOff)])
let screens = [live("one", "UK: BBC One HD"), live("two", "UK: BBC Two"), live("filmSD", "UK: Film4 SD"), live("film", "UK: Film4 HD")]
func showing(own: Set<Channel.ID>, after minutes: Double = 5) -> [String] {
    posters.onNow(screens, own: own, source: guideSource, at: kickOff + minutes * 60).map { "\($0.programme.title) \($0.channel.id)" }
}
assert(showing(own: []) == ["Casablanca live-film", "News live-one"], "\(showing(own: []))")   // best quality, no Golf
assert(showing(own: ["live-one"]) == ["News live-one", "Casablanca live-film"])
assert(showing(own: [], after: 25) == ["Casablanca live-film"])                                // the news is nearly over
let casablanca = Programme(id: "p", title: "CASABLANCA", summary: "", start: kickOff + 300, stop: kickOff + 7000)
assert(posters.picture(casablanca, on: screens[3], source: guideSource)?.absoluteString == "https://x.org/a.jpg")
assert(posters.picture(provider, on: screens[3], source: guideSource) == nil)
// "F1" and "F1 UHD" are one station in two qualities; "F1 HD" and "F1 UHD" leave nothing to choose by.
func stations(_ names: [String]) throws -> GuideIndex {
    let list = names.enumerated().map { "<channel id=\"s\($0.offset)\"><display-name>UK - \($0.element)</display-name></channel>" }.joined()
    let xml = "<tv>\(list)<programme start=\"20261226150000 +0000\" stop=\"20261226170000 +0000\" channel=\"s0\"><title>Race</title></programme></tv>"
    return GuideIndex(countries: ["UK": try CountryGuide(data: Data(xml.utf8), country: "UK", fetched: kickOff, now: kickOff)])
}
let f1 = live("f1", "Sky Sports F1")
let plainStations = try stations(["Sky Sports F1 UHD", "Sky Sports F1"])
let tiedStations = try stations(["Sky Sports F1 UHD", "Sky Sports F1 HD"])
assert(plainStations.station(f1, source: guideSource)?.xmlID == "s1")
assert(tiedStations.station(f1, source: guideSource) == nil)
// Where the two overlap, the other guide still fills the time the provider leaves empty.
let match = extraIndex.programmes(plus, source: guideSource, primary: [], now: kickOff)[0]
let late = Programme(id: "late", title: "Provider", summary: "", start: match.start + 1800, stop: match.stop - 1800)
let filled = extraIndex.programmes(plus, source: guideSource, primary: [late], now: kickOff)
assert(filled.prefix(3).map(\.title) == [match.title, "Provider", match.title])
assert(filled[0].stop == late.start && filled[2].start == late.stop && filled[2].stop == match.stop)
assert(Set(filled.map(\.id)).count == filled.count)
assert(extraIndex.broadcasts(for: [plus], source: guideSource).first?.channelKey == Broadcast.key(for: plus))
let unknownStation = live("m", "Unknown")
extraIndex.overrides[GuideIndex.key(unknownStation, guideSource)] = "DK:tv3plus.dk"
assert(extraIndex.station(unknownStation, source: guideSource)?.xmlID == "TV3Plus.dk")
assert(extraIndex.station(unknownStation, source: UUID()) == nil)
assert((try? CountryGuide(data: Data("error".utf8), country: "DK", fetched: kickOff, now: kickOff)) == nil)
let guideTemp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
defer { try? FileManager.default.removeItem(at: guideTemp) }
if ProcessInfo.processInfo.environment["XSTREAM_TEST_LIVE_EPG"] == "1" {
    let guide = try await GuideFiles.download("DK", to: guideTemp)
    assert(guide.listings["dr1.dk"]?.isEmpty == false)
    print("IPTV-EPG.org DK: \(guide.stations.count) stations, \(guide.listings.values.reduce(0) { $0 + $1.count }) programmes")
} else {
    let time = DateFormatter()
    time.locale = Locale(identifier: "en_US_POSIX")
    time.timeZone = .gmt
    time.dateFormat = "yyyyMMddHHmmss"
    let current = extraXML.replacingOccurrences(of: "20261226150000", with: time.string(from: Date() - 60))
        .replacingOccurrences(of: "20261226170000", with: time.string(from: Date() + 3600))
    _ = try GuideFiles.store(Data(current.utf8), country: "DK", at: guideTemp)
}
let beforeFailure = try Data(contentsOf: guideTemp)
assert((try? GuideFiles.store(Data("<tv></tv>".utf8), country: "DK", at: guideTemp)) == nil)
let afterFailure = try Data(contentsOf: guideTemp)
assert(beforeFailure == afterFailure)
let restoredGuide = await GuideFiles.cached("DK", at: guideTemp)
assert(restoredGuide?.listings.isEmpty == false)

// Apple TV: another entry of a channel that froze.
let sameNames = [live("a", "UK: SKY SPORTS NEWS FHD"), live("b", "UK| Sky Sports News ᴴᴰ", group: "UK| SPORTS HD"),
                 live("c", "UK: Sky Sports News 4K HEVC"), live("d", "UK: Sky Sports News SD", group: "UK| BACKUP"),
                 live("e", "UK: Sky Sports News +1 HD"), live("f", "UK: Sky Sports News HD", group: "DE| SPORT")]
assert(BackupChannel.candidates(for: sameNames[0], in: sameNames).map(\.id) == ["live-b", "live-d", "live-c"])

var freeze = FreezeWatch()
func frozenAfter(_ second: Double, stuck: Bool, failed: Bool = false) -> Bool {
    freeze.isFrozen(stuck: stuck, failed: failed, at: kickOff.addingTimeInterval(second))
}
assert(!frozenAfter(0, stuck: true) && !frozenAfter(24, stuck: true) && frozenAfter(25, stuck: true))   // slow to start
assert(!frozenAfter(26, stuck: false) && !frozenAfter(30, stuck: true) && !frozenAfter(39, stuck: true) && frozenAfter(40, stuck: true))
assert(!frozenAfter(41, stuck: false) && !frozenAfter(50, stuck: true) && !frozenAfter(51, stuck: false))
assert(!frozenAfter(60, stuck: true) && !frozenAfter(61, stuck: false) && frozenAfter(70, stuck: true))  // fourth stall
assert(frozenAfter(300, stuck: false, failed: true))

await MainActor.run {
    let suite = "football-tests-\(UUID())"
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }
    let prefs = FootballPreferences(defaults: defaults)
    let fixture = Match(id: "test", name: "Man Utd – KÍ", detail: "", start: kickOff, stop: kickOff + 7200,
                        channels: [sports[1], sports[0], sports[2]])
    prefs.toggle("Manchester United")
    assert(prefs.follows(fixture) && !prefs.follows("Man City"))
    prefs.toggle("Man Utd")
    assert(!prefs.follows(fixture))
    for (typed, listed) in [("Newcastle", "Newcastle United"), ("Tottenham Hotspur", "Spurs"), ("Brighton", "Brighton H.A.")] {
        prefs.toggle(typed)
        assert(prefs.follows(listed) && !prefs.follows("Leeds United"), listed)
        prefs.toggle(listed)
        assert(prefs.teams.isEmpty, listed)
    }
    prefs.toggle("KI")
    prefs.country = "DK"
    let restored = FootballPreferences(defaults: defaults)
    assert(restored.follows(fixture) && restored.country == "DK")
    assert(restored.ranked(fixture, at: kickOff) { _ in false }.channels.first == sports[2])
    assert(restored.ranked(fixture, at: kickOff) { $0 == sports[0] }.channels.first == sports[0])
    restored.failed(sports[0], now: kickOff)
    assert(restored.ranked(fixture, at: kickOff + 299) { $0 == sports[0] }.channels.last == sports[0])
    assert(restored.ranked(fixture, at: kickOff + 300) { $0 == sports[0] }.channels.first == sports[0])
    for minutes in [5, 10, 15] {
        let reminder = MatchReminder(id: fixture.id, name: fixture.name, start: kickOff, minutes: minutes)
        let due = kickOff - Double(minutes * 60)
        assert(!reminder.isDue(at: due - 1) && reminder.isDue(at: due) && !reminder.isDue(at: kickOff))
    }
}

// Other sports, which only the guides know of.
func other(_ title: String, _ subtitle: String = "", _ summary: String = "", category: String = "Sport", minutes: Double = 120) -> String? {
    SportFinder.broadcast(channelKey: "x", start: kickOff, stop: kickOff + minutes * 60, title: title, subtitle: subtitle,
                          summary: summary, categories: category.components(separatedBy: "|")).map { "\($0.name)/\($0.detail)" }
}
check(other("Final 4: Sønderjyske-Viborg, semifinale (k)", category: "Håndbold|Sport", minutes: 45), "Sønderjyske – Viborg/Handball · Final 4")
check(other("Final 4: TBA-TBA, finale (k)", category: "Håndbold|Sport", minutes: 45), nil)
check(other("Ligahåndbold: Studiet", category: "Håndbold|Sport", minutes: 45), nil)
check(other("Kvindeligaen", category: "Håndbold|Sport", minutes: 45), "Kvindeligaen/Handball")
check(other("Live World Darts Championship"), "World Darts Championship/Darts")
check(other("World Darts Championship Hlts"), nil)
check(other("Darts Gold: Taylor v Barneveld"), nil)
check(other("NHL Hockey", "Edmonton Oilers at Pittsburgh Penguins", minutes: 180), "Edmonton Oilers – Pittsburgh Penguins/Ice Hockey · NHL Hockey")
check(other("NHL Hockey", "Edmonton Oilers at Pittsburgh Penguins"), nil)       // cut down, so a replay
check(other("Basketball: NBA - Denver Nuggets-Miami Heat", minutes: 150), "Denver Nuggets – Miami Heat/Basketball")
check(other("Ishockey: Junior-VM", minutes: 180), "Junior-VM/Ice Hockey")
check(other("World Darts Championship – Day 17 Session 1"), "World Darts Championship - Day 17 Session 1/Darts")
check(other("Bullseye", "", "Darts quiz.", category: "Entertainment"), nil)
check(other("Badminton: Danmark-Kina", category: "Tennis/badminton|Sport"), nil)

func event(_ channel: String, _ name: String, after minutes: Double, length: Double = 45, isLive: Bool = false, _ sport: Sport) -> Broadcast {
    Broadcast(channelKey: channel, name: name, detail: "", start: kickOff + minutes * 60, stop: kickOff + (minutes + length) * 60,
              isLive: isLive, sport: sport)
}
var universal = Calendar(identifier: .gregorian)
universal.timeZone = TimeZone(identifier: "UTC")!
let halves = SportFinder.matches([
    event("tv3", "Odense – Viborg", after: 0, .handball), event("tv3", "Odense – Viborg", after: 45, .handball),
    event("tv3", "Odense – Viborg", after: 300, .handball),                                         // shown again
    event("sky", "World Darts Championship", after: 180, length: 240, isLive: true, .darts),
    event("tv3", "PDC World Darts Championship", after: 210, length: 240, .darts),                  // the same evening
    event("sky", "World Darts Championship", after: 1000, length: 240, .darts),                     // the replay
    event("gone", "Kiel – Aalborg", after: 0, .handball)], channels: sports, calendar: universal)
assert(halves.map(\.name) == ["Odense – Viborg", "World Darts Championship"], "\(halves.map(\.name))")
assert(halves[0].start == kickOff && halves[0].stop == kickOff + 5400 && halves[0].sport == .handball)
assert(Set(halves[1].channels.map(\.id)) == ["live-1", "live-2", "live-3"])
assert(FootballFinder.matches([event("tv3", "Odense – Viborg", after: 0, .handball)], channels: sports).allSatisfy { !$0.name.contains("Odense") })

MainActor.assumeIsolated {
    let name = "xstream-sports-\(UUID())"
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    // What was saved before there were other sports has to survive.
    defaults.set(Data(#"{"teams":["HB"],"country":"DK","reminders":[]}"#.utf8), forKey: "footballPreferences.v1")
    let prefs = FootballPreferences(defaults: defaults)
    assert(prefs.teams == ["HB"] && prefs.sports == [.football])
    prefs.choose(.darts, true)
    prefs.onlySport = .darts
    prefs.choose(.handball, true)
    assert(FootballPreferences(defaults: defaults).sports == [.football, .handball, .darts])
    prefs.choose(.darts, false)
    assert(prefs.onlySport == nil)
    prefs.choose(.handball, false)
    prefs.choose(.football, false)
    assert(prefs.sports == [.football])                              // never none
}

// Several servers at once: both number their channels from 1 and have a category "News".
do {
    let (a, b) = (UUID(), UUID())
    func make(_ id: String, _ name: String, _ group: String, epg: String? = nil) -> Channel {
        Channel(id: id, name: name, group: group, logo: nil, url: URL(string: "http://x/\(id)")!, epgID: epg)
    }
    var first = SourceFilter(), second = SourceFilter()
    first.order = ["Sport", "News"]
    second.hidden = ["Sport"]
    second.order = ["Kids"]
    let both = ChannelIndex(servers: [
        (id: a, channels: [make("live-1", "BBC", "News"), make("live-2", "Sky", "Sport"), make("live-3", "Zoo", "Zebra")], filter: first),
        (id: b, channels: [make("live-1", "BBC", "News"), make("live-2", "TNT", "Sport"), make("series-9", "Dark", "Kids")], filter: second)])
    assert(both.categoryGroups == ["Sport", "News", "Kids", "Zebra"], "\(both.categoryGroups)")
    assert(both.byGroup["News"]?.map(\.source) == [a, b] && both.byGroup["Sport"]?.map(\.name) == ["Sky"])
    assert(both.byID.count == both.channels.count && both.channels.count == 5)      // no id twice
    let dark = both.byGroup["Kids"]![0]
    assert(dark.isSeries && dark.ownID == "series-9" && dark.on(a) == dark)
    // What was saved while only one server could be on is still found.
    assert(SeriesProgressStore.key(b, dark) == SeriesProgressStore.key(b, make("series-9", "Dark", "Kids")))
    assert(GuideIndex.key(both.byGroup["News"]![1], a) == GuideIndex.key(make("live-1", "BBC", "News"), b))
    let episode = Episode(id: "77", season: 1, number: 2, title: "", url: URL(string: "http://x/77")!).channel(of: dark)
    assert(episode.source == b && episode.ownID == "episode-77" && episode.isEpisode)
    // The server isn't written to the saved list, and lists from before still open.
    let copy = try JSONDecoder().decode(Channel.self, from: try JSONEncoder().encode(make("live-1", "BBC", "News", epg: "bbc.uk")))
    assert(copy == make("live-1", "BBC", "News", epg: "bbc.uk"))

    let name = "xstream-servers-\(UUID())"
    let defaults = UserDefaults(suiteName: name)!
    defer { defaults.removePersistentDomain(forName: name) }
    assert(ServerChoice.selected([a, b], from: defaults) == a && ServerChoice.selected([], from: defaults) == nil)
    assert(ServerChoice.sports([a, b], from: defaults) == [a] && ServerChoice.sports([], from: defaults).isEmpty)
    ServerChoice.save(selected: b, to: defaults)
    assert(ServerChoice.selected([a, b], from: defaults) == b && ServerChoice.selected([a], from: defaults) == a)
    assert(ServerChoice.sports([a, b], from: defaults) == [b])                       // follows until some are chosen
    ServerChoice.save(sports: [a, b], to: defaults)
    assert(ServerChoice.sports([a, b], from: defaults) == [a, b] && ServerChoice.sports([b], from: defaults) == [b])
    ServerChoice.save(selected: a, to: defaults)
    assert(ServerChoice.sports([a, b], from: defaults) == [a, b])                    // showing another leaves Sports alone
    ServerChoice.save(selected: nil, to: defaults)
    ServerChoice.save(sports: [b], to: defaults)
    assert(ServerChoice.selected([a, b], from: defaults) == b)                       // from build 24
    ServerChoice.save(sports: [], to: defaults)
    assert(ServerChoice.sports([a, b], from: defaults).isEmpty)                      // none is a choice
}

print("ok — \(cs.count) channels parsed, all checks passed")
