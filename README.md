# Xstream

A native macOS player for Xtream Codes IPTV portals and M3U playlists — your
channel list and built-in libmpv video player in a real Mac app, with one-click
handoff to VLC whenever you want it.

- **Xtream portals** — add a server with host, username, and password; live
  channels and the VOD catalogue load with their categories
- **M3U playlists** — open any `.m3u`/`.m3u8` file, with `tvg-id`, `group-title` and
  `tvg-logo` honoured
- **Favorites** — star any channel (right-click) and filter the list to just those
- **EPG** — the current programme under every channel in the list, plus now/next
  with progress for the one playing. Rows fetch their own guide as they scroll
  into view and cache it, so a 5000-channel portal costs a few requests, not 5000
- **Search and category filter** across the whole channel list
- **Trim the list per source** — when adding or editing a server (right-click it,
  or the filter button above the list), switch Live TV or Movies off entirely,
  untick the categories you never watch, and drag the rest into your own order.
  Turned-off sections aren't even downloaded. TV series are only in the Apple TV
  app so far
- **Built-in MPV player + VLC option** — double-click a channel (or press Return)
  to watch right inside Xstream with hardware-accelerated libmpv playback (HLS,
  MPEG-TS, MKV, audio/subtitle track switching, VOD scrubbing, and Theater Mode),
  or hand any stream off to VLC with one click — or set VLC as your default player
  from the toolbar
- **Football** — the ball above the channel list shows the matches on now and in the next two
  days, each with the channels in your list that show it. Replays are left out: a match has to be
  in a fixture list or marked as live in the guide. Fixtures come from
  [liveonsat.com](https://liveonsat.com), [steingmo.github.io/pl](https://steingmo.github.io/pl/)
  and your portal's guide. Open a match to follow either team, set a macOS notification
  5, 10 or 15 minutes before kick-off, or play the first ranked channel with *Watch*.
  Use *My Teams* to filter matches and the sliders to manage teams, reminders and region.
- **Export to M3U** — hand your channels to anything that reads a playlist. The
  list's own search and category filters are the picker: export what's visible,
  just your favorites, or the whole source. Exported URLs contain your portal
  username and password, so treat the file like a password
- **Updates itself** — Sparkle checks the appcast and installs new versions in
  place; also available on demand from *Xstream ▸ Check for Updates…*
- Real error messages when a stream fails, not a black rectangle

## gonna.mobi schedule

An XML portal at gonna.mobi gets its TV guide from the site's schedule page, read with the same
login as the channels and refreshed every half hour. The page has no end times, so programmes end
after the usual length of the sport or when the channel's next event starts.

## Optional TV guide on Mac and Apple TV

In **Settings → TV Guide**, select countries to fill gaps in the provider’s schedule
from [IPTV-EPG.org](https://iptv-epg.org/guides). No countries are enabled by default.
Each device downloads the selected country files, stores a local copy and refreshes
them every six hours while running. **Refresh Now** forces an update. Large countries
can require substantial bandwidth and storage. If an update fails, the last usable
file remains available while it still covers upcoming programmes.

Xstream and Zaplivo match a channel by XMLTV ID (including M3U `tvg-id`) or by
name and country. For a missing or incorrect match, right-click the channel on Mac
or hold Select on Apple TV, choose **Match TV Guide** and search by name or ID.
**Reset to Automatic** removes that source’s manual assignment. The provider’s
programmes retain priority. The Football page also looks for matches in the
additional guides. Channels from fixture sites still appear without guide data.

## Install

With [Homebrew](https://brew.sh):

```sh
brew install --cask steingmo/tap/xstream-player
```

### Or install manually

Download the notarized universal build and drop it in `/Applications`:

```sh
curl -L https://github.com/steingmo/xstream-player/releases/latest/download/Xstream.zip \
  -o ~/Downloads/Xstream.zip
ditto -x -k ~/Downloads/Xstream.zip /Applications
```

Or grab `Xstream.zip` from the [releases page](https://github.com/steingmo/xstream-player/releases/latest),
double-click it, and drag `Xstream.app` to Applications. The build is signed and
notarized, so it opens without a Gatekeeper prompt.

### Or build it yourself

```sh
git clone https://github.com/steingmo/xstream-player.git
cd xstream-player
./build.sh install
```

That needs Xcode's command-line tools and nothing else. Your own build is
ad-hoc signed rather than notarized — fine locally, since macOS only quarantines
what it downloaded. Pick one install method: `./build.sh install` overwrites
`/Applications/Xstream.app`, including a copy Homebrew is managing.

## Why VLC

Most Xtream panels serve raw MPEG-TS and sit behind a CDN that redirects
`https://` stream URLs to a plain-`http` edge node. AVFoundation refuses both —
it has no TS demuxer, and it reports the redirect downgrade as *"A TLS error
caused the secure connection to fail"*. VLC handles both without complaint, so
Xstream hands it the URL and stays out of the way. Xstream is the channel list,
the search, the favorites and the guide; VLC is the player.

Install it with `brew install --cask vlc` if you don't have it — Xstream will say
so if it's missing.

## Build from source

Needs Xcode's command-line tools. One dependency (Sparkle, for updates), no
`.xcodeproj`:

```sh
./build.sh          # build build/Xstream.app
./build.sh run      # build and launch it
./build.sh install  # build and copy to /Applications
./build.sh test     # run the M3U parser self-check
./release.sh        # signed, notarized, universal build for distribution
```

The icon is generated, not checked in as artwork alone — edit
`Resources/make-icon.swift` and run `Resources/make-icon.sh`.

## Apple TV

The Apple TV app is called **Zaplivo**, because other apps on the App Store already use
names like Xstream. It has the same channel lists, guide and mpv playback, redesigned for
the Siri Remote. Needs tvOS 17 or later, and Xcode 26 on the Mac that builds it.

1. Open `XstreamTV.xcodeproj` and let it fetch MPVKit.
2. Select the **XstreamTV** target ▸ *Signing & Capabilities*. It is set to the
   maintainer's team; pick your own if you are building a copy.
3. Choose your Apple TV (or an Apple TV simulator) at the top and press Run.
   To pair a real one: on the Apple TV open *Settings ▸ Remotes and Devices ▸ Remote App
   and Devices*, then in Xcode open *Window ▸ Devices and Simulators*.

In the player: clicking up/down changes channel, swiping down shows the stream's details
(codec, bitrate, buffer and so on), left opens the channel list on live TV, clicking right
goes back to the last channel, left/right skips in a film, select shows the controls, back
closes them.

The *Guide* page is a table of channels and times, two days ahead. Left and right move
through time; select plays the channel, and holding select adds it to your favorites.

With Zaplivo in the top row of the Home Screen, the matches of your teams and the next ones
on show above it. Choosing one plays it, or lists its channels before it is on. The list is
as new as the last time the app was open.

The *Football* page lists the matches that are on now and in the next two days, each with the
channels in your list that show it. Fixtures come from [liveonsat.com](https://liveonsat.com),
which names the channels of every country, and [steingmo.github.io/pl](https://steingmo.github.io/pl/).
Matches found in an Xtream portal's own guide, or on gonna.mobi's schedule page, are added to them. Both sites are read at most
every six hours, and only when the page is open.

*Settings ▸ Look* in Zaplivo chooses between *Classic* and *Simple*. Simple has a black background,
a menu at the side and a Home page led by your team's match, the last channel and what is on now.
Its posters come from the TV guides of the countries chosen under *TV Guide*, where they have
any.
Channels has the categories across the top, a list of channels and the highlighted one beside it, and
Back goes from deep in the list up to the categories. Sports opens with the matches that are on.
Search shows its results as cards, and Settings is a short list of topics with a page each.

TV series from an Xtream server are in Channels as *Series ·* and the category, next to the movies.
Choosing one opens its page with the seasons and episodes. The next episode starts by itself, and
*Continue* goes on where you stopped. That is remembered on this Apple TV only. Series can be
switched off for each server like Live TV and Movies. M3U playlists don't say what is a series, so
their episodes stay ordinary entries in the list.

*Settings ▸ Sports* in Zaplivo adds handball, darts, ice hockey, basketball and tennis to the
page, which then shows a button for each. These come only from the guides: your provider's own
and the countries chosen under *TV Guide*. Few of those say what is live, so replays are left
out by time of day, length and what has been shown before, and one can slip through.

On both platforms, open a match to follow teams or set a reminder for the listed
kick-off time. Zaplivo shows reminders while the app is active, including during
playback, and again at kick-off; Play/Pause goes straight to the match. If you reopen
it after the reminder time but before kick-off, it shows the reminder then. Teams, reminders and preferred region are local to each device.
In *Football Settings*, add a team by name or choose a broadcast region. *Watch*
prioritizes favorite channels, then region and advertised quality. Recent playback
failures lower a channel's priority for five minutes. All channels remain selectable.

When a live channel freezes or won't start, Zaplivo moves to the same channel in another
quality, from the same country. *Settings ▸ Automatic Backup Channel* turns that off.

*Settings ▸ Player Engine* chooses between Apple's own player (HLS and MP4 only), mpv, and
Automatic, which tries Apple's first and moves to mpv when a stream won't start or lacks
sound or picture. *Match Frame Rate* switches the TV to the stream's frame rate, if the same
setting is on in the Apple TV's own Settings. With mpv, *Audio* in the player can also shift
the sound earlier or later.

Several servers can be on at the same time in Zaplivo: choose them under *Settings ▸ Servers* or
beside the categories. Their channels become one list, categories of the same name are joined, and
each channel shows which server it is from. Every server keeps its own hidden categories, favorites
and recent channels, and one that doesn't answer leaves the others working. The Mac app shows one
server at a time.

Servers can also be typed in from a computer or phone: *Settings ▸ Manage from a Computer or
Phone* shows an address and a code. The page runs only while that screen is open, and never
sends saved passwords to the browser. *Settings ▸ iCloud Backup* keeps the servers and
favorites in your iCloud account, so another or a reset Apple TV can restore them.

It shares `Sources/Shared` with the Mac app; everything else lives in `tvOS/`, and the Home
Screen matches in `TopShelf/` and `TopShelfKit/`. Differences
from the Mac: playlists are added by link rather than file, servers are kept in the Apple
TV's Keychain, and there is no VLC handoff, M3U export or sync with the Mac. mpv shows
HDR streams in SDR.

## Note

Xstream is a channel browser, not a player. It ships with no channels, no playlists, and no provider —
you bring your own subscription, exactly as you would with VLC.

## License

MIT
