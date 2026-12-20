# Release Notes - v16.4.5

## Fade between tracks, loose files and automatic podcasts

### New

- **Fade between tracks.** In the player's menu (the three dots), *Fade between tracks* lowers the volume towards the end of a song and raises it at the start of the next, so songs flow into each other. Tap it again to change the length: off, 3, 6 or 9 seconds. It is a fade on the one player, not an overlap of two songs, and a song is not cut short: the fade happens inside the song's own last and first seconds.
- **Loose files.** In the Statistics tab, the *Storage used* card has *Find loose files*. It lists what downloads leave behind: unfinished downloads (`.part`, `.ytdl`, `.temp`), the separate video and audio parts of a download that was never merged, info files (`.info.json`, `.description`), a cover image saved next to its song, and songs or videos with nothing in them. It only shows them. Nothing is ticked, and a file is deleted only when you tick it and confirm. Files changed in the last 10 minutes are left out, since a download may be writing them, and each file is checked again just before it is removed.
- **Podcasts download by themselves.** On a podcast's page there is a switch, *Download new episodes automatically*. When it is on, the app looks at the feed every 4 hours (and 2 minutes after it starts) and puts new episodes in the download queue, at most 5 per feed per check, oldest first. The episodes in the feed when you switch it on are not downloaded, only the ones that come after. This works while the app is open, minimized or in the tray, on every platform; it does not wake an app that is closed.
