# Convert the Spire Reborn v16.4.6

## A Linux crash fixed, steadier podcasts and fades

### Fixed

- **Linux: the app no longer closes by itself after using the in-app browser.** Once the app used more than 2 GB of memory, a memory check inside the browser's engine stopped the whole app without a message, and playback and downloads with it. That check now gets a number it can handle. Reported in [#69](https://github.com/Lukas-Bohez/ConvertTheSpireFlutter/issues/69).
- **Linux: browser tabs give their memory back when you close them.** Before, every closed tab kept some. Closing a tab while it is loading can no longer crash the app either.
- **Windows and Linux: a browser tab closed while it was still opening is really closed.** It could stay running in the background, out of sight.
- **Fade between tracks:** the next song could start with a short burst at full volume before its fade. It now fades in from the first moment.
- **Podcasts:** old episodes are no longer seen as new, and downloaded again, when a podcast changes the links to its audio. Accents in titles and file names are right for feeds that do not say how their text is written ("Café" came out as "CafÃ©"). Switching automatic download off just as the app was checking a feed now always sticks.
- **Songs with "temp" in their name** ("Room.Temp.Sessions.mp3") are no longer listed as unfinished downloads, in *Find loose files* and when comparing a playlist with a folder.

### Build Notes

- Version `16.4.6+1316`. No dependency changes.
- Linux, #69: `linux/runner/cef_mallinfo.cc` exports `mallinfo` from the program itself, so libcef's memory reporter gets that one. It asks `mallinfo2` and caps each field; glibc's own `mallinfo` overflows above 2 GiB, and Chromium aborts on the negative number. `scripts/package_linux.sh` refuses a build that does not export it.
- `third_party/webview_cef`: a locked, reused frame buffer between CEF's and Flutter's threads, textures of closed tabs are reused, closed browsers are forgotten, and scripts waiting for a closed tab get an answer. CEF has its own cache folder and an error when it does not start.
- `scripts/test_linux_native.sh` tests the Linux C++ (also with the thread and address sanitizers) and runs in CI.
- Podcast episodes are remembered by their `guid` as well as their link (`PodcastEpisode.keys`); what 16.4.5 remembered still counts. Changes to the podcast store go one after the other.
- The store listings' *What's new* texts were rewritten for this release in 18 languages.
