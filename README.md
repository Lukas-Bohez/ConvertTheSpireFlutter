# Convert the Spire Reborn

**Your music and videos in one free app: a player with subtitles, loops and a large view, and every way to fill it: downloads from 1,800+ sites (whole playlists, or only the part you want), torrents, a converter and a browser that blocks ads. Nothing else to install.**

[![Latest release](https://img.shields.io/github/v/release/Lukas-Bohez/ConvertTheSpireFlutter?label=latest%20release)](https://github.com/Lukas-Bohez/ConvertTheSpireFlutter/releases/latest)
[![Downloads](https://img.shields.io/github/downloads/Lukas-Bohez/ConvertTheSpireFlutter/total)](https://github.com/Lukas-Bohez/ConvertTheSpireFlutter/releases)
[![License: GPL v3](https://img.shields.io/badge/license-GPLv3-blue)](LICENSE)

Windows · Linux · Android · Android TV · macOS · 18 languages · no installer · no account · no ads in the GitHub builds

## 📥 Install in a minute

One file, then it runs. No admin rights, no Python, no account.

| | Download from the [latest release](https://github.com/Lukas-Bohez/ConvertTheSpireFlutter/releases/latest) | Then |
|---|---|---|
| **Windows** | `ConvertTheSpireReborn-Setup.exe` | Double-click it. It installs for your account, adds a Start menu entry, and the app updates itself from then on. |
| **Android phone or TV** | `ConvertTheSpireReborn.apk` | Open it and allow the install. |
| **macOS** | `ConvertTheSpireReborn-macOS.dmg` | Open it and drag the app into Applications. |
| **Linux** | `ConvertTheSpireReborn-linux-x86_64.AppImage` | Allow it to run (right-click › Properties › "Allow executing", or `chmod +x`) and open it. It adds itself to your app menu and updates itself. [More on Linux](#on-linux) |
| **Microsoft Store** | [Get it from the Store](https://apps.microsoft.com/detail/9MT834RPF8ZP) | The full Windows app. The Store installs it and keeps it up to date. |
| **Google Play** | [The Play Store version](https://play.google.com/store/apps/details?id=com.torrentspire.ai) | A limited version: no YouTube downloads (Google Play does not allow them), and Multi-Search and the playlist tools are left out. |

Rather not install? Take `ConvertTheSpireReborn-windows-x64.zip`, extract it and run `convert_the_spire_reborn.exe`, the Linux `.tar.gz` (run `convert_the_spire_reborn` in it), or the Mac zip.

**"Windows protected your PC"?** Windows shows this once for programs without a paid signature: choose **More info**, then **Run anyway**. Updates from inside the app never show it. On a Mac that says it cannot open the app, right-click it and choose **Open** once.

[Media tools and portfolio](https://quizthespire.com/) · [Play Spire Museum](https://quizthespire.com/museum/walk)

---

## Why installing it is the easy part

Most tools that download from YouTube and other sites expect you to do some assembly first: install Python, put FFmpeg on your PATH, learn command-line flags, or keep a browser tab of a converter site open, one song at a time. This app skips all of that.

| Getting set up | The usual way | Convert the Spire Reborn |
|---|---|---|
| The downloader | Install Python, then `pip install yt-dlp` | Built into the Android app. On Windows, Linux and macOS the app fetches a self-contained yt-dlp on first start and keeps it up to date |
| The converter | Download FFmpeg and add it to your PATH | Built into the Android app, fetched by itself on Windows and Linux |
| Installing on Windows | An installer that wants administrator rights | Double-click Setup.exe: no admin rights, and it updates itself |
| Your first playlist | Learn command-line flags, or a converter site one song at a time | Paste the link and press download |
| Removing it | Hunt down leftover files | Settings › Apps, like any other app (or delete the zip's folder) |

* **One download, then it just runs.** On Windows, Setup.exe needs no administrator rights and nothing to configure. On first start the app fetches [yt-dlp](https://github.com/yt-dlp/yt-dlp) and FFmpeg by itself and keeps yt-dlp up to date in the background, so sites that change their pages keep working.
* **Nothing extra on Android.** FFmpeg is built into the APK. No root, no Termux, no Google account, no separate player. The same APK runs on phones, tablets and Android TV.
* **Updates itself on Windows.** Setup.exe installs to `%LOCALAPPDATA%\Programs\ConvertTheSpireReborn` for your account only. When a new version is out, **Update now** downloads it, checks it and restarts the app. It adds itself to "Open with" for your songs, videos, torrents and magnet links, and Settings › Apps removes all of it again.
* **Updates tell you what changed.** After an update the app shows what is new, including anything from releases you skipped.
* **Native, not a web page in a box.** It is written in Flutter and compiled for each platform, so it starts quickly and stays light on memory next to Electron apps.

> **macOS note:** yt-dlp installs itself on a Mac too. Converting to MP3 and M4A needs FFmpeg, which you add once with `brew install ffmpeg`.

## Why it replaces a whole folder of apps

Downloading is only the first step. Usually you then need something to check what you already have, a player, a converter, a way to get it onto the TV, and a browser that does not drown you in ads. Here it is all one app:

| You want to… | The usual way | In Convert the Spire |
|---|---|---|
| Grab a 1,000-song playlist | A command-line tool and a script, or a converter site one song at a time | Paste the link. Large playlists load in full, on phones too. |
| Know which songs you are still missing | Compare file names by hand | **Compare** lists what is in your folder, what is missing and what does not belong, then downloads only the missing songs. |
| Keep a playlist up to date | Redo it every time the playlist grows | **Watched playlists** check for new songs and fetch them. |
| Download while watching | Copy the link into another program | Press download in the built-in browser. Playing from a playlist? It asks whether you want the song or the whole playlist. |
| Play your music and videos | A separate player app | Built-in player with subtitles, loops, a large view, speed and a sleep timer, plus queue, shuffle, favourites, statistics and volume leveling. |
| Convert files | An upload-and-wait website | 27+ formats (audio, video, images, documents, archives), offline. |
| Watch together | A service that needs everyone to sign up | Share a six-character code. Runs on your own Wi-Fi, no server, no account. |
| Get it on the TV | Another casting app | DLNA/UPnP casting, and an Android TV version you can use with the remote. |
| Browse without ads | A browser plus an ad-blocking extension | Built-in browser with ad and tracker blocking, userscripts, and Chrome and Firefox extensions. |
| Torrents | A separate torrent client | Built in, with its own queue and settings. |

It works with YouTube and with every site yt-dlp supports, more than 1,800 of them, through the same pipeline.

---

## ▶ Watch the trailer

[![Convert the Spire Reborn in 50 seconds](https://img.youtube.com/vi/JfT052dU5mg/maxresdefault.jpg)](https://youtu.be/JfT052dU5mg)

*The app in 50 seconds: [watch on YouTube](https://youtu.be/JfT052dU5mg).*

---

## What is this?

Hey everyone! If you remember the old web-based Convert the Spire downloader, you probably know that YouTube eventually blocked our server's IP. To keep the project alive and better than ever, I built **Convert the Spire Reborn**.

It is a fully native Flutter app that handles media downloading, playlist importing, torrents and playback right on your own device. It started out as a simple, ad-free tool to bulk-download massive playlists, and it has grown into a full media suite. Because everything runs on your device, there is no server in the middle to get blocked, and nothing you download passes through anyone else.

## Features

### Playing

* **One player for music and video**: queue, shuffle, repeat, favourites, sorting and filters, play statistics. It remembers your library and reopens it on the next start.
* **Subtitles for videos and songs.** An `.srt` or `.vtt` file next to the file, or in a `Subs` folder, loads by itself. Pick another, turn them off with one tap (or `C`), or move them earlier or later.
* **Loop the best part.** Mark one or more parts of a song or video and playback stays in them.
* **Large view**: the video fills the window with nothing around it, and one set of controls, not two.
* **Playback speed** (0.5× to 2×), a **sleep timer**, and long videos and podcasts that **open where you left off**.
* **Volume leveling** so every track plays at the same loudness.
* **Fix metadata** and **organize media** tools for messy folders, and **copy a song's title** with a long press or a right click.
* **Watch Together** across phone, PC, Mac and TV. A guest without the file streams it from the host.
* **DLNA/UPnP casting** to smart TVs and speakers.

### Downloading

* **Whole playlists**, including very large ones, on desktop and on phones.
* **Compare with a folder:** see Matched, Missing and Extras (half-finished downloads, files in the wrong format, songs that are not in the playlist), fix the extras in one tap, and download only what is missing, straight into that folder. Export the missing list or an M3U playlist.
* **Watched playlists** that download new additions automatically.
* **MP3, M4A and MP4**, with quality and bitrate settings, SponsorBlock, and per-format download folders.
* **Only the part you want**: Quick Download asks whether you want the whole video or song, or only parts of it (from 1:05 to 2:30, say), each its own file.
* **1,800+ sites** through yt-dlp, not only YouTube.
* **Keeps going with the screen off** on Android, with progress in the notification.

### Browsing

* **Built-in browser** (Windows, macOS, Linux and Android) that blocks ads and trackers with the filter lists uBlock Origin uses (EasyList and EasyPrivacy), with tabs, incognito, history and favourites.
* **Userscripts** (Tampermonkey/Greasemonkey compatible) on every platform, with one-tap searches for popular ones such as dark mode, Return YouTube Dislike and SponsorBlock.
* **Browser extensions:** Chrome extensions and add-ons from addons.mozilla.org, with a catalog and permission prompts. On Windows they run in full, popups and options pages included; tested with uBlock Origin Lite and Dark Reader. On Android, Android TV, Linux and macOS an extension runs the scripts and styles it adds to web pages and keeps its settings; popups, background pages and network blocking need the Windows engine, and the app says so before installing an extension that depends on them.

### Everything else

* **File converter** for 27+ formats.
* **Torrents** with a full settings page.
* **18 languages on every screen**, following your device or chosen in Settings: Arabic, Dutch, English, French, German, Hindi, Indonesian, Italian, Japanese, Korean, Polish, Portuguese, Russian, Simplified Chinese, Spanish, Turkish, Ukrainian, Vietnamese. Translations live in [`lib/l10n/`](lib/l10n/) and PRs are welcome.
* **Report a bug** from Settings opens a GitHub issue with the app version, platform and recent log filled in. You see all of it before anything is sent.

## On phones and TVs

The Android app is the full app, not a cut-down companion: downloads, Compare, the player, the file converter, Watch Together, casting, torrents and the browser all work there. Some things differ because of Android itself:

* **Folders:** pick a download folder once in Settings and the app keeps it. Without one, downloads go to your phone's Downloads folder, where every music player can find them.
* **Extensions:** Android's web view has no extension engine, so the app runs the part of a Chrome or Firefox extension that changes web pages (its scripts and styles) itself, settings included. Toolbar popups, background pages and network blocking do not run on Android; the built-in ad blocker covers the last.
* **Android TV:** the same APK, laid out for a TV and its remote, with a file browser made for the D-pad. In the browser, videos listen to the remote: OK plays or pauses, Left and Right skip.

## Privacy

No account, no sign-up, and the app does not track what you download. The GitHub builds have no ads and no advertising ID. The Play Store build shows ads, and its [data safety details](docs/publishing/play-data-safety.md) say exactly what that involves. The [privacy policy](PRIVACY.md) lists everything the app connects to.

## Code signing policy

Windows releases will get free code signing provided by SignPath.io, certificate by SignPath Foundation. The project has applied to the [SignPath Foundation](https://signpath.org/); until the application is approved, the Windows downloads are not signed yet.

* **Committers and reviewers:** [Lukas-Bohez](https://github.com/Lukas-Bohez)
* **Approvers:** [Lukas-Bohez](https://github.com/Lukas-Bohez)

Committers may change the source code directly. Changes from anyone else come in as pull requests, and a committer reviews them before they are merged. Only files that this repository's [release workflow](.github/workflows/release.yml) builds from its own source code are signed, and an approver approves each release before it is signed.

**Privacy:** see the [privacy policy](PRIVACY.md) for what the app sends and to whom.

## Screenshots

![The player with its library](docs/screenshots/store/2-player.png)
![A video with its subtitles](docs/screenshots/store/3-video-subtitles.png)
![The large view](docs/screenshots/store/4-large-view.png)
![Looping the best part of a song](docs/screenshots/store/5-loop-parts.png)
![Home, with a link pasted in](docs/screenshots/store/1-home.png)
![A torrent seeding](docs/screenshots/store/6-torrents.png)
![The player in dark mode](docs/screenshots/store/7-player-dark.png)

Older screenshots of the other pages:

![Media player with volume boosting and full audio control](screenshots/media-player-audio-controls.webp)
![Search songs and download them](screenshots/search-and-download-songs.webp)
![Convert files between the supported media types](screenshots/convert-files-between-supported-media-types.webp)
![Match playlists to folders to see which songs you are missing](screenshots/match-playlists-to-folders.webp)
![Watch playlists auto-install](screenshots/watch-playlists-auto-install.webp)
![A custom file explorer, so it also works on your TV](screenshots/custom-file-explorer-tv.webp)
![Settings that let you customize how you use the app](screenshots/customize-how-you-use-the-app.webp)
![Customizable appearance in the support tab](screenshots/customizable-appearance-support-tab.webp)
![Includes a guide on how to use the app](screenshots/built-in-guide.webp)
![Full logs so you know what's happening](screenshots/full-logs.webp)
![Full torrent settings](screenshots/full-torrent-settings.webp)
![Podcast feeds: remembered, new episodes counted, optional automatic download](screenshots/podcast-feed.webp)
![Storage used, with the largest files](screenshots/statistics-storage.webp)
![Loose files: only listed, deleted only when you tick them and confirm](screenshots/loose-files.webp)

## On Linux

Linux gets the same app as Windows: the player, downloads from every site yt-dlp supports, Compare, the converter, torrents, Watch Together and casting.

* **The AppImage** is the whole app in one file, with nothing else to install: the player's engine (libmpv) is inside it, and on first start the app downloads yt-dlp, FFmpeg and Deno by itself, as on Windows. Allow it to run as a program and open it.
* **The tar.gz** is the same app as a folder: extract it anywhere and run `convert_the_spire_reborn`.
* **Where it runs:** 64-bit PCs with Ubuntu 22.04 or later, Linux Mint 21 or later, Debian 12, Fedora and CachyOS. The release workflow starts both packages in Ubuntu 22.04, Ubuntu 24.04 and CachyOS containers before publishing.
* **Menu entry and "Open with":** on its first start the app adds itself to your app menu and, if your desktop shows icons, puts a shortcut there (on Ubuntu, right-click it once and choose **Allow Launching**). Songs, videos, .torrent files and magnet links can then be opened with it. Starting it again brings the open window forward instead of a second copy.
* **Updates:** the AppImage updates itself with **Update now**. With the tar.gz, the update banner opens the release page.
* **Browsing:** the Browser tab runs Chromium inside the app, with the ad blocker, userscripts and extensions' page scripts. Pasting text into a web page needs `xclip` (`sudo apt install xclip`). Paste media links into Quick Download to choose MP3, M4A or MP4.
* **The tray icon** shows on most desktops. On GNOME it needs the AppIndicator extension, which Ubuntu has on.
* **No FFmpeg download?** Install it yourself with `sudo apt install ffmpeg` (Ubuntu, Debian, Mint), `sudo dnf install ffmpeg` (Fedora), or your system package manager on CachyOS.

## Questions

**Windows shows a blue "Windows protected your PC" screen.** That screen is SmartScreen checking a program your browser downloaded that is not signed with a paid certificate. Install with the [one line above](#-install-in-a-minute) instead and it does not appear; to update, run the same line again. With the zip, choose **More info**, then **Run anyway**, and when updating, extract into a new folder rather than over the old one.

**How do I start the Microsoft Store version, or make a shortcut to it?** From the Start menu, or the desktop shortcut the app makes on its first start. Do not point a shortcut at the app's exe in `C:\Program Files\WindowsApps`: Windows does not let anyone start a Store app from there ("you do not have permission"), and that folder changes with every update. To make your own shortcut, drag the app from the Start menu to the desktop, or point the shortcut at `explorer.exe shell:AppsFolder\OrokaConner.ConvertTheSpireReborn_zbvcx9hwcv0q2!convertthespirereborn`. Versions before 16.2.0 made their desktop shortcut to that exe; 16.2.0 puts it right on its first start. Please do not change the permissions of the WindowsApps folder.

**Android says the app is from an unknown source.** Android asks this for any app that does not come from the Play Store. Allow it for the app you opened the APK from (your browser or file manager).

**Is this just a front end for yt-dlp?** No. yt-dlp is one of the ways it gets media in, and the app installs it and keeps it up to date for you. Everything around it is the app's own: the player (subtitles, loops, large view, speed, sleep timer, picking up where you left off), the library and Compare, the converter, Watch Together, casting, a torrent client and a browser with an ad blocker. The Google Play version has no YouTube downloads at all and is still a complete player.

**Can YouTube ban my account or my IP for this?** The app never signs in to YouTube or Google, so there is no account to ban. (Only if you hand it your browser's cookies yourself, for age-restricted or private videos, does a download use your account.) Downloads come from your own connection, like watching in a browser. Downloading hundreds of videos in one go can make YouTube ask for a sign-in or slow you down for a while, as with any downloader; everyday use doesn't.

**Why does the Play Store version have no YouTube downloads?** Google Play does not allow them. The APK and desktop builds here have everything.

**Where do my downloads go?** Wherever you set in Settings. On a phone with nothing set, into `Download/mp3`, `Download/m4a` or `Download/mp4`.

**Something broke.** Use **Report a bug** in Settings, or [open an issue](https://github.com/Lukas-Bohez/ConvertTheSpireFlutter/issues).

## For developers

The main code lives in `lib/`; platform configuration is under `android/`, `windows/`, `macos/`, `linux/`, `ios/` and `web/`; documentation is in [`docs/`](docs/README.md). Start with the [documentation index](docs/README.md), [how a release goes out](docs/releases/how-to-release.md), the [Play AAB build guide](docs/build/play-store-aab.md) and the [latest release notes](docs/releases/latest.md).

* **UI:** Flutter, with `HomeScreen` hosting the main screens (Home, Multi-Search, Player, Browser, Playlists, Torrents and more).
* **State:** `AppController` (a `ChangeNotifier`) wired through `Provider`.
* **Services:** `YtDlpService`, `DownloadService`, `ConvertService`, `PlaylistService`, `DlnaDiscovery`, `WatchPartyService` and friends.
* **Platform:** `dart:io`, `media_kit`, native WebView bindings (WebView2 on Windows), raw sockets for DLNA and Watch Together, and isolates for background work.

**Building for Linux:** on Ubuntu 22.04 or later, `bash scripts/linux_build_deps.sh` installs the packages the build needs (`libgtk-3-dev`, `libmpv-dev` and the rest); add [Rust](https://rustup.rs) for one plugin. Then `flutter build linux --release` builds the app, and `bash scripts/package_linux.sh` turns it into the tar.gz and the AppImage in `dist/`, with libmpv and its libraries inside. From Windows, `wsl -d Ubuntu -- bash scripts/build_linux_wsl.sh` does all of it in WSL. Running a build from source needs libmpv on the system: `sudo apt install libmpv2` (Ubuntu 24.04) or `libmpv1` (22.04).

### Contributing

I would love your help! Open an issue or a pull request.

1. Fork the repo and create a feature branch.
2. Make sure `flutter analyze` and `flutter test` pass.
3. Open a PR.

## Support & license

This project is licensed under the GNU General Public License v3.0.

If this app has saved you time, the easiest way to support it is a one-time donation or a sponsorship:

* Buy me a coffee: [Oroka Conner](https://buymeacoffee.com/orokaconner)
* Become a GitHub Sponsor
* Website: [Convert the Spire](https://quizthespire.com/)

## Acknowledgements

The translations of the app into its 18 languages were made with the help of [Claude](https://www.anthropic.com/claude) by Anthropic.
