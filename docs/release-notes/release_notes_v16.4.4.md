# Convert the Spire Reborn v16.4.4

## Podcasts, a Fedora fix and clearer controls

### New

- **Podcast feeds.** Playlists, Track lists, Podcast feed: paste a podcast's RSS address, see its episodes and add one or all of them to the download queue. The feeds you open are remembered. When you come back, a feed with new episodes shows how many (+3), and the button adds only the new ones.
- **Storage used.** The Statistics tab shows how much room your downloads take, how many files that is and the five biggest, counting the main download folder and the MP3, M4A and MP4 folders once each.

### Fixed

- **The Linux app starts on Fedora again.** It needed a library only Debian and Ubuntu have under that name. The Linux packages now carry their own copy of it, and of two others that differ between distributions (WebP and OpenSSL 3, which Fedora 45 no longer has). Every Linux package is now started on Ubuntu, CachyOS and Fedora before it goes out.
- A torrent peer that disconnects in the middle of a transfer no longer causes an uncaught error.

### Improved

- **Links in the app open in the app's own browser** instead of your default browser: the website, the project page, the extension pages, the quick links and the videos on the Support page. The links that need your browser stay there: reporting a bug, the update installer, signing in to YouTube, and Buy Me a Coffee and GitHub Sponsors.
- **Easier to read.** Orange warnings and grey secondary text were too faint on light backgrounds (the playlist screens, the Home status dot, the text of ads, the hint in the browser's address prompt, and the error text in Bulk Import). They now reach the contrast that is recommended for text, in both the light and the dark theme.
- **Screen readers and mouse hints.** Thirty icon buttons had no name, so a screen reader said nothing and the mouse showed no hint: the browser's tabs, home and favourite buttons, find on page, the cast controls, previous and next in the player, the folder pickers in Settings and the close buttons. They all have one now, in all 18 languages.

### Build Notes

- Version `16.4.4+1314`. No dependency changes besides `xml`, which was already in the lock file and is now a direct dependency (podcast feeds).
- `scripts/package_linux.sh` ships `libjpeg.so.8`, `libwebp.so.7`, `libssl.so.3` and `libcrypto.so.3` under private names (`libcts_*`) and fails the build when a library with a distribution-specific name is left to the system. CI and the release workflow also start the package on `fedora:latest`.
- New tests: the icon-button label scan, the contrast of the warning colour, and the podcast and storage code. `third_party/dtorrent_task_v2` fix 15 (`sendByteMessage`).
