<div align="center">

<img src="docs/icon.png" width="128" alt="OpenStream icon">

# OpenStream for Mac

**Movies, series and anime in a native Mac app.**

Browse what's trending, pick up where you left off, and watch in Apple's own player:
Picture in Picture, AirPlay, subtitles, audio languages and full screen.

![macOS 26+](https://img.shields.io/badge/macOS-26%2B-black?logo=apple)
![Swift](https://img.shields.io/badge/Swift-SwiftUI-F05138?logo=swift&logoColor=white)
[![License: GPL v3](https://img.shields.io/badge/license-GPLv3-blue)](LICENSE)

</div>

<p align="center">
  <img src="docs/screenshots/home.jpg" width="49%" alt="Home">
  <img src="docs/screenshots/title.jpg" width="49%" alt="A series page">
</p>
<p align="center">
  <img src="docs/screenshots/anime.jpg" width="98%" alt="Anime">
</p>

OpenStream for Mac is the Apple sibling of [OpenStream for Android](https://github.com/Ivorisnoob/OpenStream), built for the Mac in SwiftUI rather than ported to it. It shares Android's source catalog and ideas, not its design.

### On iPhone

<table>
  <tr>
    <td align="center"><img src="docs/screenshots/iphone/anime.png" width="200" alt="Anime"><br><sub>Anime</sub></td>
    <td align="center"><img src="docs/screenshots/iphone/series.png" width="200" alt="A series, ready to resume"><br><sub>A series, ready to resume</sub></td>
    <td align="center"><img src="docs/screenshots/iphone/episodes.png" width="200" alt="Episodes"><br><sub>Episodes</sub></td>
    <td align="center"><img src="docs/screenshots/iphone/film.png" width="200" alt="A film"><br><sub>A film</sub></td>
  </tr>
  <tr>
    <td align="center"><img src="docs/screenshots/iphone/tonight.png" width="200" alt="Tonight: what fits your evening"><br><sub>Tonight: what fits your evening</sub></td>
    <td align="center"><img src="docs/screenshots/iphone/library.png" width="200" alt="Library"><br><sub>Library</sub></td>
    <td align="center"><img src="docs/screenshots/iphone/watchlist.png" width="200" alt="Watchlist"><br><sub>Watchlist</sub></td>
    <td align="center"><img src="docs/screenshots/iphone/list.png" width="200" alt="Your own lists"><br><sub>Your own lists</sub></td>
  </tr>
  <tr>
    <td align="center"><img src="docs/screenshots/iphone/light.png" width="200" alt="Light mode"><br><sub>Light mode</sub></td>
    <td align="center"><img src="docs/screenshots/iphone/live-action.png" width="200" alt="Films beyond anime"><br><sub>Films beyond anime</sub></td>
    <td align="center"><img src="docs/screenshots/iphone/search.png" width="200" alt="Search"><br><sub>Search</sub></td>
    <td align="center"><img src="docs/screenshots/iphone/dns.png" width="200" alt="Encrypted DNS"><br><sub>Encrypted DNS</sub></td>
  </tr>
</table>

## Features

**Discover**
- Home, Movies, TV Shows and Anime, each with featured titles and shelves of what's trending, popular, new and top rated
- Title pages with seasons and episodes, cast and crew, trailers, and more like it
- Tonight: turn a dial to the time you have, and get films, episodes or unfinished titles that fit
- Upcoming: new episodes of the series you watch and films on your Watchlist, day by day
- Search as you type, for films, series and people, with genres to browse

**Watch**
- Apple's player in its own window: Picture in Picture, AirPlay, full screen, speed, media keys and Now Playing
- Every enabled source searched at once, the best stream first; a stream that fails hands over to the next at the same spot
- The source that last played a title is asked first next time
- Subtitles from OpenSubtitles and the sources, with size, colour and background of your choosing
- Audio languages: the stream's own tracks, and other languages found across sources (anime sub and dub)
- Skip Intro and Skip Recap for anime, and the next episode lined up when the credits roll
- MKV files and DASH streams play too, rewritten as HLS on the device
- A sleep timer

**Get connected**
- Encrypted DNS on by default (AdGuard, Cloudflare, Google or the system's own), as some internet providers block TMDB

**Keep track**
- Continue Watching, Watchlist, History and your own lists
- Back up your library to a file and restore it on another Mac

## Download

### Mac

Download `OpenStream.dmg` from [Releases](../../releases/latest), open it and drag OpenStream into Applications. It needs macOS 26 or later and runs on Apple silicon and Intel.

OpenStream isn't notarized by Apple, so the first time macOS says it can't check it. Open **System Settings → Privacy & Security**, scroll down and click **Open Anyway**. Or, in Terminal:

```sh
xattr -dr com.apple.quarantine /Applications/OpenStream.app
```

### iPhone and iPad

Needs iOS or iPadOS 26.1 or later, and [SideStore](https://sidestore.io) or AltStore. Add this source there, then install OpenStream from it; new versions show up as updates:

```
https://raw.githubusercontent.com/Ivorisnoob/openstream-apple/main/source.json
```

Or download `OpenStream-iOS.ipa` from [Releases](../../releases/latest) and install it with the sideloading app you use.

## Building

Needs Xcode 26 and a free [TMDB API key](https://www.themoviedb.org/settings/api).

1. Copy `Config/Secrets.example.xcconfig` to `Config/Secrets.xcconfig` and put your key in it. That file stays out of git.
2. Open `OpenStream.xcodeproj` and run the **OpenStreamMac** scheme, or:

```sh
xcodebuild -project OpenStream.xcodeproj -scheme OpenStreamMac -configuration Debug \
  -destination 'platform=macOS' -derivedDataPath build/debug build
```

Tests for everything below the interface live in the `OpenStreamCore` package:

```sh
cd OpenStreamCore && swift test
```

`CLAUDE.md` maps the code: where everything lives, how each feature works, and why.

## Contributing

Issues and pull requests are welcome; see [CONTRIBUTING.md](CONTRIBUTING.md). Sources live in the shared catalog in the [Android repository](https://github.com/Ivorisnoob/OpenStream/tree/main/extensions), so a new or fixed source helps both apps.

## Disclaimer

OpenStream doesn't host, upload or store any video. It finds streams that third-party sites and add-ons publish, the way a web browser would, and plays them. Whether those streams are lawful where you live is for you to decide; use it for content you have the right to watch.

## Credits

- Film and series information and images from [TMDB](https://www.themoviedb.org). *This product uses the TMDB API but is not endorsed or certified by TMDB.*
- Subtitles from [OpenSubtitles](https://www.opensubtitles.org); anime episode mapping from [ani.zip](https://api.ani.zip) and [AniList](https://anilist.co); skip times from [AniSkip](https://aniskip.com).

## License

OpenStream for Mac is free software under the [GNU General Public License v3.0](LICENSE).
