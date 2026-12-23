# Release Notes - v16.4.6

## A Linux crash fixed, steadier podcasts and fades

### Fixed

- **Linux: the app no longer closes by itself after using the in-app browser.** Once the app used more than 2 GB of memory, a memory check inside the browser's engine stopped the whole app without a message, and playback and downloads with it. That check now gets a number it can handle. Reported in [#69](https://github.com/Lukas-Bohez/ConvertTheSpireFlutter/issues/69).
- **Linux: browser tabs give their memory back when you close them.** Before, every closed tab kept some. Closing a tab while it is loading can no longer crash the app either.
- **Windows and Linux: a browser tab closed while it was still opening is really closed.** It could stay running in the background, out of sight.
- **Fade between tracks:** the next song could start with a short burst at full volume before its fade. It now fades in from the first moment.
- **Podcasts:** old episodes are no longer seen as new, and downloaded again, when a podcast changes the links to its audio. Accents in titles and file names are right for feeds that do not say how their text is written ("Café" came out as "CafÃ©"). Switching automatic download off just as the app was checking a feed now always sticks.
- **Songs with "temp" in their name** ("Room.Temp.Sessions.mp3") are no longer listed as unfinished downloads, in *Find loose files* and when comparing a playlist with a folder.
