# Changelog

## 16.5.0+1317 — Web videos with the remote, and full screen for pages

### New

- **Videos on web pages listen to your TV remote.** While a video fills the screen, OK plays or pauses, Left and Right skip 10 seconds (hold to go faster), Page or Channel up and down skip 85 seconds, Up and Down bring up the pointer for the site's own controls, and Back leaves full screen. A bar shows the time and where a skip will land. The remote's media keys work too, also while the video is still small on the page.
- **Have the video fill the screen, whatever the site.** When a page has a video, the browser's toolbar gets a button for it; on a TV, holding OK on the video or pressing Menu does the same. The next episode on the same site fills the screen again by itself.
- **Full screen for web pages.** A button in the browser's toolbar, or F11 on a computer, shows the page alone, without the bars above and below it: on a TV or a small screen those took up to 40% of the height. Esc, F11 or Back brings them back. On a phone both are in the browser's menu, and a wide video turns the screen.

### Fixed

- **Android TV: a video that went full screen took the remote with it.** It covered the app's pointer, and only Back still did something. The pointer and the controls now stay on top of it.
- **Android: the first page opened after starting the app could stay black**, and reloading did not help.
- **Back goes back.** In the browser it leaves full screen, then goes back a page, and only then to Home. Going to Home with Back did not work: the app returned to the tab it came from.
- **Android, from GitHub: no more offer to update to the version you already have.**
- The browser's home button shows the page and its address again when you press it a second time; the address used to stay empty.

### Improved

- The remote's pointer reaches the bars at the top and bottom of the window, and moves over a page as a mouse does, so players show their controls.
- Android: the screen stays on while a video on a web page plays.

## 16.4.6+1316 — A Linux crash fixed, steadier podcasts and fades

### Fixed

- **Linux: the app no longer closes by itself after using the in-app browser.** Once the app used more than 2 GB of memory, a memory check inside the browser's engine stopped the whole app without a message, and playback and downloads with it. That check now gets a number it can handle. Reported in [#69](https://github.com/Lukas-Bohez/ConvertTheSpireFlutter/issues/69).
- **Linux: browser tabs give their memory back when you close them.** Before, every closed tab kept some. Closing a tab while it is loading can no longer crash the app either.
- **Windows and Linux: a browser tab closed while it was still opening is really closed.** It could stay running in the background, out of sight.
- **Fade between tracks:** the next song could start with a short burst at full volume before its fade. It now fades in from the first moment.
- **Podcasts:** old episodes are no longer seen as new, and downloaded again, when a podcast changes the links to its audio. Accents in titles and file names are right for feeds that do not say how their text is written ("Café" came out as "CafÃ©"). Switching automatic download off just as the app was checking a feed now always sticks.
- **Songs with "temp" in their name** ("Room.Temp.Sessions.mp3") are no longer listed as unfinished downloads, in *Find loose files* and when comparing a playlist with a folder.

## 16.4.5+1315 — Fade between tracks, loose files and automatic podcasts

### New

- **Fade between tracks.** In the player's menu (the three dots), *Fade between tracks* lowers the volume towards the end of a song and raises it at the start of the next, so songs flow into each other. Tap it again to change the length: off, 3, 6 or 9 seconds. It is a fade on the one player, not an overlap of two songs, and a song is not cut short: the fade happens inside the song's own last and first seconds.
- **Loose files.** In the Statistics tab, the *Storage used* card has *Find loose files*. It lists what downloads leave behind: unfinished downloads (`.part`, `.ytdl`, `.temp`), the separate video and audio parts of a download that was never merged, info files (`.info.json`, `.description`), a cover image saved next to its song, and songs or videos with nothing in them. It only shows them. Nothing is ticked, and a file is deleted only when you tick it and confirm. Files changed in the last 10 minutes are left out, since a download may be writing them, and each file is checked again just before it is removed.
- **Podcasts download by themselves.** On a podcast's page there is a switch, *Download new episodes automatically*. When it is on, the app looks at the feed every 4 hours (and 2 minutes after it starts) and puts new episodes in the download queue, at most 5 per feed per check, oldest first. The episodes in the feed when you switch it on are not downloaded, only the ones that come after. This works while the app is open, minimized or in the tray, on every platform; it does not wake an app that is closed.

## 16.4.4+1314 — Podcasts, a Fedora fix and clearer controls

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

## 16.4.3+1313 — Torrent recovery and steadier playback volume

### Fixed

- Torrents keep their progress while waiting for the last pieces. When a peer reconnects or another peer has those pieces, the download continues without restarting the task.
- Tracker timeouts and peer connection limits keep background network activity in check during long downloads, especially on slower computers.
- DHT peer discovery limits its queue when many routing entries expire together, keeping long-running downloads responsive.
- Pausing, resuming, or stopping a torrent releases pending work cleanly. If the download folder stops accepting writes, the torrent pauses so you can resume it when the folder is writable again.
- A progress update that was still saving can no longer undo a pause or stop.

### Improved

- Volume leveling measures perceived loudness and true peaks in local files. Quiet songs with room to boost get closer to the loud ones while loud peaks keep their headroom.
- Video controls, titles, and seek times are easier to read over bright scenes.

## 16.4.2+1312 — The app stays responsive during torrent downloads

### Fixed

- Torrent downloads run in the background so you can keep using the app while they transfer and verify files, including on slower computers and Android devices.
- Starting a torrent file no longer waits for tracker retries before showing progress. Stopping a magnet also cancels its pending metadata lookup.

## 16.4.1+1311 — The mouse wheel and the arrow keys work in the browser, and a new icon

### Fixed

- **The mouse wheel scrolls web pages again (Windows).** In 16.4.0 turning the wheel over a page did nothing on current versions of Microsoft Edge WebView2, which quietly dropped the wheel turns the app passed on. The app now hands them to the page the way a real mouse does, so the page, and any panel or box under the mouse, scrolls.
- **The arrow keys stay the TV remote after you click a page (Windows).** Once a page had been clicked it kept the keyboard, and the arrow keys scrolled it instead of moving the remote cursor, so the TV controls could not be tried on a PC. The arrow keys now move the cursor, Enter clicks where it is, and Page Up and Page Down scroll a screen at a time, as on a TV. In a text field on a page the arrow keys move the text cursor as usual, and Enter sends.
- **The remote's OK clicks like a finger or a mouse (Android TV and Windows).** It used to be a click made by a script in the page, in the middle of whatever was under the cursor. Browsers do not count such a click as yours for starting a video, going full screen or opening a window, and many sites ignore it altogether. OK is now a real touch on Android TV and a real mouse click on Windows, exactly where the cursor is. On a text field it opens the typing box, on Windows now too; a field you click with the mouse you type into directly.
- **Pages no longer pick a text field by themselves.** A page focusing its own search box as it loads no longer opens the typing box, and on Android TV the first press of OK no longer jumps into the page's first field.
- **The first page waits until the browser is ready (Windows).** On a busy PC the first page could open before the browser had finished setting up: without the ad blocker, without the browser identity sites expect, and with Enter typing into the page instead of clicking.

### New

- **A new app icon:** a play button with a download arrow, riding two waves on a blue-to-green tile. It replaces both older icons, on every platform and in the Play Store and Microsoft Store listings.
- **Ready for Flathub.** The Linux app has its Flathub id (`io.github.Lukas_Bohez.ConvertTheSpireFlutter`), menu entry and AppStream description. A Linux install moves its settings and library to the new id by itself on first start.

## 16.4.0+1310 — Extensions on every device, and a browser that scrolls

### New

- **Chrome and Firefox extensions on Android, Android TV, Linux and macOS.** Install them from the Extensions screen (addons.mozilla.org) or from a .crx, .zip or .xpi file, as on Windows. On these devices an extension does what it adds to web pages: page themes and dark modes, site tweaks, YouTube and reading helpers, and it keeps its settings between pages and restarts. Extensions that work only through a toolbar popup, a background page or network blocking need a desktop browser engine; the app tells you before installing one of those, and ad blocking is built into the browser anyway. On Windows extensions run in full, as before.
- **The browser works on Linux.** It runs Chromium, drawn inside the app, so pages look as they do in Chrome, and the remote cursor, menus and dialogs stay on top of them. The Linux downloads are bigger because Chromium comes inside (about 290 MB).

### Fixed

- **Scrolling up with a TV remote works on every page.** On many sites the remote could scroll down but not back up: at the top edge the cursor sat over the site's fixed header, and the header does not scroll. Up and down now scroll whatever part of the page the cursor is over, the page itself when that part cannot move. Page Up and Page Down, and Channel Up and Down on a remote, scroll a screen at a time.
- **The mouse wheel scrolls where the mouse is (Windows).** The browser sent every wheel turn to the page's top-left corner, so chat boxes, comment panels and side menus never scrolled, and on some sites the page did not either.
- **Pages can reach the app again on Android, Android TV, iOS and macOS.** Since 13.0.10 nothing a page sent arrived: choosing a text field on a page, finding the video on a page and noticing that it plays all depend on it.

### Improved

- On Android phones and tablets a keyboard's or game controller's arrow keys and Enter go to the app as usual; only Android TV turns them into the remote cursor.

## 16.3.1+1309 — No more sudden closing on Windows, and songs keep their volume

### Fixed

- **Windows:** the app no longer closes by itself while music plays. Windows apps tell screen readers and other window-reading tools (some come with Windows) what is on screen. When such a tool asked about something the page had just removed, Flutter, the toolkit the app is built with, crashed. The app now answers "that is gone" instead. The bug is still open in Flutter itself.
- A song no longer plays quieter the second time. Volume leveling measured a song while it played for the first time, and only the replay used the result.
- Clicking quickly through tracks always ends on the last one you picked. A click within a third of a second of the previous one showed the new track but kept playing the old one.
- The **Play Spire Museum** button on Home is as tall as the buttons beside it. So is every filled button in the app, which were shorter than the outlined and text buttons next to them.

### Improved

- Volume leveling is off unless you turn it on (the equalizer button at the top of the player). Turned on, a song plays at its leveled volume from the first second: playback waits the second or two the measurement takes. A long video that takes more than 10 seconds to measure starts anyway and fades to its level in two seconds instead of jumping.
- With volume leveling off, every file plays at the level it was made, ReplayGain tags included.
- Measuring a song's loudness stops FFmpeg when it takes too long, and file names with unusual characters no longer break it.

## 16.3.0+1308 — CachyOS startup and a faster way to queue music

### Fixed

- The Linux AppImage and tar.gz include the versioned libraries the player needs on CachyOS.
- The download preview uses the selected audio or video stream when estimating transfer size.

### New

- Choose **Play next** on a track to move it to the front of the playback queue.
- Open the multiplayer Spire Museum and Lukas Bohez’s portfolio from Home in Convert the Spire Reborn. Home also has a donation link and an app download link you can copy.
- Copy the Google Play listing directly from BitPlayer’s Home screen.

### Improved

- Linux opens web addresses in your default browser directly.
- Check for catalog extension updates on demand in the Windows browser.
- YouTube download metadata prefers the track title and artist when available.
- If a YouTube audio stream returns HTTP 403 during transfer, MP3 and M4A downloads retry once with a stereo AAC stream.
- Direct video downloads handle sources that omit the resolution and save them in the requested MP4 container.

## 16.2.0+1307 — Linux is back, and the Store version's desktop shortcut works

### New

- **Linux is back.** An AppImage, the whole app in one file with nothing else to install, and a tar.gz to extract and run. They run on 64-bit PCs with Ubuntu 22.04 or later, Linux Mint 21 or later, Debian 12, Fedora and other distributions of that age. The player's engine comes inside, and yt-dlp, FFmpeg and Deno download themselves on the first start, as on Windows. The app adds itself to the app menu (and the desktop), opens songs, videos, torrents and magnet links you open with it, brings its window forward when started again, and the AppImage updates itself.

### Fixed

- **The Microsoft Store version's desktop shortcut works.** It pointed at the app's exe inside the protected WindowsApps folder, which Windows does not let anyone start ("you do not have permission"), and which moves with every update. The shortcut now opens the app through Windows, like one dragged from the Start menu, and the app puts an old shortcut right on its first start.
- **A desktop shortcut you delete stays deleted.** The app made it again on every start.

## 16.1.0+1306 — Songs that no longer delete each other, and a lot that was broken now works

### New

- **Loop a part from the seek bar.** Press and hold the seek bar (or right-click it on a computer) to loop the part around that moment, or to start a part and end it somewhere else. The loop button no longer takes a sixth place in the controls: it is in the track menu and on the seek bar.
- **Picture-in-picture can be turned off** in Settings (phones).

### Fixed

- **Songs with the same title no longer replace or delete each other.** Two different videos with the same title (every upload of a band called "Sasaki", say) used to share one file, and the second one replaced the first or even deleted it. The second song is now saved as "Title [video id]", and the app never writes over a file it did not download. Playlists that follow a playlist with such songs stop downloading and deleting them over and over.
- **Multi-Search works again.** It found nothing or showed an error, on phones and computers. Each site is now searched on its own: a site that is slow or down says so in a chip, the others' results still show, and results appear as they come in. SoundCloud, Bilibili, Dailymotion and Odysee work (Rumble has no search and is gone), and YouTube has a second way to search when the first one fails. On phones only YouTube results can be downloaded, so the other sites say "on computers only".
- **Deleting a file in the player works on phones.** Delete always said "Could not delete file" for songs in the folder you picked. It deletes them now, asks Android's own "Allow deleting?" when the file was not made by this app, and says why when it can't.
- **Songs from the browser keep their name.** Downloading from YouTube in the browser saved "YouTube.mp3" without title or artist. They get the video's own title and channel now.
- **The mini window only appears for a playing video.** Leaving the app on a phone always shrank it into a small picture-in-picture window. It opens now only while a video plays, and shows just the video.
- **PDF to JPEG and PNG works.** It saved a text file with an error in it. A PDF page is now a picture (several pages become a zip of pictures), and a conversion that does not work says so instead of handing you a file that is not what you asked for. Every converted file is checked to be the format you chose.
- **"Start over" goes away.** The "Continued at ..." message after opening a long video stayed until you tapped it, and came back each time the video loaded. It disappears on its own now and shows once.
- **Torrents that finish no longer say "0.0%" and "Stalled".** A finished torrent that starts again shows 100% and Checking, then Seeding. The first seconds of a download say Starting, and "Stalled" is kept for downloads that are really stuck. Seeding shows the ratio and how much you have uploaded.
- **The yt-dlp engine check no longer fails on slower PCs.** It gave yt-dlp 5 seconds to answer and called a slower start "not available". It waits longer, remembers the version, and when yt-dlp does not answer it says the check was interrupted and tries again by itself.

## 16.0.1+1305 — Subtitles for every film, and a player for files you open

### New

- **Subtitles inside the video.** MKV and MP4 files with subtitles built in show them by themselves, English first, and the Subtitles sheet lists every track to choose from. On Windows, macOS and Linux.
- **A file you open from outside your library plays like one in it**: its subtitles or lyrics, looping parts, speed, the sleep timer, and long films open where you left off. A menu next to it has the rest.

### Changed

- **Calmer controls.** The play button is the biggest one; shuffle and repeat show they are on with their colour and a dot, not a big circle. With a video, the library's tools sit above it, not between the video and its controls.
- The new trailer replaces the old demo video.

### Fixed

- **Subtitles saved as UTF-16**, as subtitles made on Windows often are, showed nothing. They load now.
- **Covers no longer go grey** when your library loads again, as it does when a download lands in its folder, and they load without stalling the app.
- The play button showed play while a song you opened was playing.
- The large view showed a library song's title for a film opened from outside the library.

## 16.0.0+1304 — Subtitles and lyrics, a cleaner player, and only the part you want

### New

- **Download only the part you want.** Quick Download on Home asks whether you want the whole video or song, or only parts of it. Mark one part or several (from 1:05 to 2:30, say) and each becomes its own file.
- **Subtitles, for videos and songs.** An .srt or .vtt file next to the file, or in a Subs folder, loads by itself. Pick another one, turn them off with one tap (or C), or move them earlier or later when they are out of step.
- **Synced lyrics.** An .lrc file next to a song shows its lines as the song plays.
- **Loop the best part.** Mark one or more parts of a song or video and playback stays in them, from one part to the next.
- **Large view.** The video fills the window with nothing else around it. Esc brings the app back.
- **Playback speed and a sleep timer.** From 0.5× to 2×, and stop after 15 to 60 minutes or at the end of the song.
- **Long videos and podcasts open where you left off**, with Start over one tap away.
- **An ad blocker that blocks.** The browser uses the filter lists uBlock Origin uses (EasyList and EasyPrivacy), stops ads before they load on Windows, and hides what is left.

### Changed

- **One set of player controls.** No more second play button, seek bar, volume or full screen button under the video, no "Player" title, and the video gets the room it needs.
- **Home starts with the player**, and its tiles take the room they need instead of twice that.
- **Every colour is unlocked in the Microsoft Store version**, as in the GitHub version.
- Like the app? A small card now and then says how to support it. It never interrupts, and once you close it, it stays away for six weeks.

### Fixed

- **A program downloaded by torrent starts while it seeds.** Windows no longer says the file is in use.
- **A torrent of files you already have seeds at once**, instead of sitting at "Stalled 0%".
- **Videos in your library have thumbnails**, and a song you never played no longer says "0 plays".
- **Phones and tablets:** no more empty band at the top of every page, and the library's tabs and cards are no longer cut off.
- **The player no longer looks songs up online by itself.** It sent the titles of songs without an artist to MusicBrainz, often guessed wrong, and on Android wrote the guess into the file. Fix missing metadata still does it, when you ask.
- The player's scroll bar reaches the bottom of the list.
- A YouTube download no longer fails when the video page can't be read the first time.
- Android: the notification shows the song as soon as it starts, and the 30-second preview stops after 30 seconds.

## 15.3.1+1303 — No freezes during torrents, steady volume, and track list export

### New

- **Export your songs as a track list.** Playlists has a **Track lists** menu: save all your songs, or your favourites, as "Artist - Title" lines (.txt) or a spreadsheet (.csv), and import that list on another device to get the music back.

### Changed

- Bulk Import moved from Home into that menu, and an import now starts its downloads straight away.

### Fixed

- **Torrents no longer freeze the app** when a file finishes or starts seeding.
- **Songs keep their volume** when you play them again on Windows, Mac and Linux.
- Full screen (F11) stays on when you open another page.
- **Every Convert format works**: text from PDFs, real WebP images, and songs with cover art to video.
- Share on Android sends the song itself, not a link.

## 15.3.0+1302 — Seeding that works, a faster start, and a Microsoft Store version

### New

- **A Microsoft Store version is on its way**, with FFmpeg and yt-dlp built in and updates through the Store.
- Home shows which version you have.

### Fixed

- **Seeding works and keeps going**, about 20 times faster, and each torrent remembers how much it has seeded. Torrents no longer freeze the app or flood the log.
- **The app starts at once** and uses no CPU while it sits idle.
- Songs opened from outside the app play like the ones in your library.
- Smaller fixes: decimal commas are read right, the welcome pages fit a laptop screen, and Enter no longer clicks something you cannot see.

## 15.2.0+1301 — Double-click install on Windows, smoother torrents

### New

- **Double-click install on Windows.** `ConvertTheSpireReborn-Setup.exe` installs the app for your account, with a Start menu entry and an uninstaller. No admin rights.
- **Updates itself on Windows.** **Update now** in the update banner downloads the new version, checks it and restarts the app.
- **A .dmg for Mac**, to drag the app into Applications.

### Fixed

- **Torrents no longer freeze the app** or fill up memory on slower PCs.
- The update banner shows the release notes as plain text.

## 15.1.0+1300 — Safe torrent deletes, magnets that fetch, one-line Windows install

### Fixed

- **Deleting a torrent's files no longer empties your download folder.** "Remove torrent" with "Also delete downloaded files" deleted the whole folder the torrent was saved in, which for most torrents was the download folder itself, so other downloads and your own files went with it. It now deletes only the torrent's own files, one by one, and only the folders that end up empty. When it cannot tell which files are the torrent's, it deletes nothing and says so.
- **Magnet links get their file list again.** Magnets waited at "No metadata" until the app gave up, because qBittorrent, Deluge and other clients built on libtorrent dropped the connection. They now answer in under a second.
- **The Android icon looks right.** On phones and Android TV the icon shows the whole logo on white and fills its square, and the GitHub version's icon is no longer cut off at the edges.

### New

- **One-line Windows install.** Paste one line into Win+R and the app installs itself: it downloads the latest release, checks it, adds a Start menu entry and starts, without the "Windows protected your PC" screen. Run it again to update. The zip is still there if you prefer it.
- **Share a torrent as a .torrent file.** Each torrent's menu has Share .torrent file on a phone and Save .torrent file on a computer, next to Copy magnet link.

### Improved

- **Torrents is one screen.** Its settings are in Settings under Torrents, and its guide is part of the app's Guide. The AI copilot and chat, and the second browser inside Torrents, are gone.
- **The Search page is gone.** Quick Download on Home and the Playlist Manager do everything it did. Multi-Search stays.
- The Play Store version no longer calls its pages "Vault" and "Vault Guide".

## 15.0.0+1299 — Open files and magnet links with the app, faster torrents, copy song titles

### New

- **Open your songs, videos, torrents and magnet links with the app.** Windows, Android and macOS now list the app when you open a song, a video or a .torrent file: in "Open with" on Windows, in Open With in the Finder, and in the "Open with" choice on a phone. Songs and videos start playing in the player straight away, without being added to your library; .torrent files and magnet links go straight to Torrents. It works for mp3, m4a, flac, wav, ogg, opus, aac, wma, mp4, mkv, avi, webm, mov, wmv, flv and m4v.
- **Magnet links from your browser.** Click a magnet link in Chrome, Firefox, Edge or any other browser and it opens in the app. The app never takes magnet links away from a torrent app you already use: on Windows it only picks them up when no other app handles them, and you can choose it yourself under Settings › Apps › Default apps.
- **One window.** Opening a file, a link or the app itself while it is already running brings the open window to the front, also when it is hidden in the tray, instead of starting a second copy. On Android, a file opened from another app goes to the app that is already open.
- **Copy a song's title.** Press and hold a title in the player, or right-click it on a computer, and it is copied, ready to paste into a search or a message. Every track's ⋮ menu has Copy title too, which also works with a TV remote. The player looks just as it did.

### Fixed

- **Torrents download faster.** The app asked for every torrent's pieces strictly in order, and finding the next one took longer the bigger the torrent and the further along it was, on the same thread that draws the screen. On a 2 GB torrent that came to nearly 50 ms every time a peer had nothing new to send. Pieces now come rarest-first, the way other torrent apps fetch them, which takes a small fraction of that time, so downloads go faster and the app stays responsive while they run.
- **Downloads no longer stall just short of 100%.** A peer that ran out of pieces to send was never asked again, so once every peer had gone quiet the torrent stopped, often near the end. The app now checks every few seconds and asks idle peers for the pieces that are still missing.
- **Torrents with several files finish.** A season pack, an album or a game never reported that it was done, showed 0% to the torrent engine's own checks, and told trackers it had nothing left to download.
- **The ad-free half hour says so (Play Store version).** After you watched an ad for 30 minutes without ads, the app said "No reward recorded, ads stay on", although the break had started. It now waits until the ad is closed and tells you the break is on.
- **No ads without your consent (Play Store version).** When the privacy consent check failed at startup, ads were loaded anyway. They now stay off until consent is confirmed, at the latest on the next start.
- **The ad break lasts 30 minutes, not longer (Play Store version).** Full-screen ads only came back after the app had been in the background once.
- **The Play Store version's home screen no longer asks you to paste a link** it cannot download. It says what the app does instead: torrents, music, videos and file conversion.
- **Remove Ads no longer reads "Remove Ads — Remove Ads"** while the Play Store has not given its price yet (Play Store version).

### Improved

- **Ads that fit in (Play Store version).** One small banner under the home screen, and now and then a full-screen ad when you finish something, such as a conversion, or come back to Home: never in your first two minutes, at most one every three minutes, and never while music or a video is playing. Android TV shows no ads at all. The banner takes no room until an ad has loaded, fits the width of the screen, and goes away during your ad-free half hour.
- Watch an ad for a colour says so when there is no ad to watch, instead of doing nothing. On Android TV the colour spins straight away (Play Store version). Where there are no ads, on Android TV and in the GitHub builds, the Support screen no longer shows Remove Ads or an ad counter.
- The app no longer loads an ad it never shows, and no longer loads two full-screen ads at once.
- When a torrent moves on from a peer that stopped sending, the pieces it was waiting for are picked up by the others right away.

## 14.5.0+1298 — Every screen in your language, magnets that start, Compare on phones

### Fixed

- **The app speaks your language, all of it.** Choosing a language in Settings used to change little more than the tab names; almost every screen, dialog and message stayed in English. All 18 languages now cover the whole app: Arabic, Dutch, English, French, German, Hindi, Indonesian, Italian, Japanese, Korean, Polish, Portuguese, Russian, Simplified Chinese, Spanish, Turkish, Ukrainian and Vietnamese. A check in the build now fails if a screen slips back into English.
- **Magnet links no longer sit at "Stalled 0.0%".** A magnet first has to get its file list from other people before anything can download, and three things kept that from happening. The app threw away the trackers listed in the link and asked only its own backup list, so a nyaa release never reached the tracker most of its swarm uses. One peer that stopped answering could hold up the file list for good. And links with a base32 hash, which nyaa uses, were saved in a form that broke resuming. The app now uses the link's own trackers, moves on to fresh peers when the file list stops coming, and saves every magnet under its standard hash. If nobody sends the file list within ten minutes, the torrent waits and tries again by itself instead of staying stuck.
- **Your settings stay put on Android.** Every setting, the download folder included, was forgotten each time the app closed: the app asked Android where to keep its settings and never got an answer. It keeps them now, so you choose a download folder once.
- **Compare works on phones.** A folder picked on a phone is an Android document address that the scan could not open, so every song showed as missing. The app now reads those folders, and asks Android for a whole folder at a time instead of file by file, so big music folders also open quicker in the player.
- **Compare no longer calls different songs a match.** A title check compared each title with itself, so almost any song "matched" whatever file was left over, on every platform, and the Missing tab came up short. Exact matches are strict now; anything less certain shows its real confidence in the Matched tab.
- **A half-finished download no longer counts as downloaded.** Files like `Song.temp.mp4` and yt-dlp's `.part` files are listed under Extras as incomplete, ready to delete, instead of hiding the song from Missing.
- **Export missing list and Export as M3U work on Android.** Both did nothing on phones.
- **Saving a converted file tells you where it went,** or why it could not be saved. The Save button used to give no sign either way.
- **Compare fits a phone.** The confidence filters, the Missing tab buttons and the Extras headings ran off the edge of the screen; they wrap now. The Quick Download card no longer overflows with larger text.
- **A full-size tile on Android TV.** The app's banner and icon now come in the sizes Android TV asks for, and the banner shows just the logo and the name, big enough to read from the couch, instead of a tagline too small to read. Google Play's TV review had flagged the old ones.

### New

- **This video or the whole playlist?** Press download while a video plays from a playlist, in the browser or in Quick Download, and the app asks which one you meant. On a playlist page, download takes the playlist. Either way the playlist opens in the Playlist Manager, which first shows the songs you already have. Before, you got only the video, and a playlist page failed. Mixes, Watch Later and Liked videos still download just the video.
- **Open folder is back on the phone player's top bar,** where Watch Together was. Watch Together moves into the ⋮ menu, and returns to the bar while you are in a room. An empty library has its own Open folder button.
- **The player remembers your library.** The folder you open comes back by itself the next time you start the app.
- **The file converter is on Android,** in the Play version too. It was hidden on every Android phone and TV, but the Android app carries FFmpeg, so audio, video, image, document and archive conversions all work there. Converted files go to Downloads/Converted unless you picked a download folder.
- **Extensions on phones.** The browser menu has Extensions on Android too. Full Chrome and Firefox extensions still need the Windows app, so on a phone it shows what does run: the built-in ad blocker, your userscripts, and one-tap searches for popular userscripts such as dark mode, Return YouTube Dislike and SponsorBlock.

### Improved

- While a magnet is getting its file list, it says "Fetching metadata" instead of "Stalled". Torrent statuses are now in your language too.
- Adding a magnet from the browser or a link opens the Torrents tab right away, instead of after the file list arrives. When the app starts, other torrents no longer wait behind a magnet that is still getting its file list.
- Converting shows that it is working, and says why when a conversion fails, instead of leaving the reason in the log.
- Compare remembers the last folder, starts from your download folder, and asks for a folder instead of doing nothing when none is set. Phone folders read "Phone storage/Music" instead of a content:// address, in Compare and in Settings.
- Downloading the missing songs saves them into the folder you compared, next to the rest of the playlist.
- In the Missing tab, tap anywhere on a row to select it.
- A playlist sent from Quick Download keeps the format you chose there.
- A folder with no music in it says so, instead of listing every song as missing.
- Compare skips folders it is not allowed to read, such as Android/data, instead of stopping.
- The Play Store version says that YouTube downloads are not part of it, instead of "Added to queue".

## 14.4.1+1297 — Startup fix and a smaller Windows download

### Fixed

- **The app opens again.** 14.4.0 stayed on its loading spinner and never got any further, on every platform. Nothing you had was touched: your library, downloads and settings are all there once it opens.
- **Windows Defender no longer flags the Windows download** (issue #12). The Windows version carried about a hundred conversion libraries that only the Android and iOS versions use, and Defender flagged one of them, avdevice. They are gone from Windows, which also halves the download, from about 86 MB to about 41 MB. Converting on Windows works as before. When you update, extract into a new folder rather than over the old one, so the flagged file does not stay behind.
- **Closing the app on Windows no longer crashes it** on the way out.

### Improved

- **What's new shows what you missed.** If you skipped a release, as nearly everyone did with 14.4.0, its notes now follow this one's.

## 14.4.0+1296 — Mobile fixes and browser extensions

### New

- **Browser extensions on Windows.** Install Chrome extensions, and add-ons from addons.mozilla.org that also support Chromium, from Extensions in the browser menu or in Browser Settings. Search the add-ons catalog inside the app, see what an extension will be able to do before anything installs, switch extensions on and off, and open their popups and options, update or remove them. Downloads from addons.mozilla.org are checked against the checksum it publishes. Tested with Dark Reader and uBlock Origin Lite. Windows only for now.

### Fixed

- **Downloads keep going when the phone is locked.** Android was freezing the app shortly after the screen went off, so downloads and torrents stalled until you opened it again. While anything is downloading, the app now keeps itself running with a notification that shows progress, and its Stop button pauses everything.
- **Watch Together no longer opens to a grey screen.** The room sheet could not reach the player, which showed up as a blank grey box on every platform.
- **Searching from the browser searches the web.** The address bar now uses your chosen search engine, the same as the new tab page, and links that used to throw you into the YouTube app open in the browser instead. Anything that really needs another app asks first.
- **Refresh no longer spins forever on Windows.** It finishes within a few seconds; checking your watched playlists now happens in the background.
- **Your support colour now reaches the whole app,** including the player bar, sliders, progress indicators and the incognito toolbar.
- **Userscripts now run in the Windows browser.** Since they arrived in 14.3.0 they installed and showed up in the list on Windows, but never actually ran on the page.
- **The browser toolbar fits larger text.** With a bigger system text size the address bar was cut off on every screen size; it now grows to fit, and long menu entries wrap instead of spilling over.

### Improved

- **A less crowded player on phones.** Watch Together and the queue stay in the header, and open folder, organize, fix metadata and volume leveling move into a menu with proper labels. The video takes a sensible share of the screen instead of a fixed height, and the track title gets more room.
- **Watch Together without the file.** A guest that does not have the host's file, like a TV, now streams it from the host over your network, seeking included.
- **Choose the app language in Settings.** Any of the 18 translations, or automatic.
- **Report a bug** from Settings opens a GitHub issue with your app version, platform and recent log already filled in. You see all of it before anything is sent.
- **What's new** appears once after each update. The intro tour now only runs on a first install instead of after every update.
- If a screen ever fails to load, you get a readable message with Copy details and Report buttons instead of an empty grey box.
- A smaller download: several libraries the app no longer used have been removed.

## 14.3.1+1295 — Watch Together polish

### Fixed

- **Seeking now reaches the room immediately.** A scrub was only picked up by the once-a-second state broadcast, so everyone else stayed up to a second behind after the host dragged the scrubber. The new position is sent the moment it changes.
- **"The room is watching something you do not have" is now actually shown.** When the room moves to a file that is not in your library, the player produced that message but nothing displayed it, so the screen just sat there looking stuck. It now appears as a warning.
- Local build logs no longer clutter the repository root.

## 14.3.0+1294 — Userscripts in the browser

### Added

- **Userscript support.** The browser now runs Greasemonkey/Tampermonkey userscripts. Install one by URL from somewhere like Greasy Fork, or paste the code in, and manage everything under **Browser menu → Userscripts**. Scripts can be switched on and off individually, updated in place, and there is a master switch for all of them.

  The `// ==UserScript==` header is parsed the way Tampermonkey parses it: `@match`, `@include`, `@exclude`, `@run-at`, `@grant`, `@name`, `@version`, `@description` and `@downloadURL`. Chrome-style match patterns are supported, including `*://*.example.com/*`, as are `@include` globs and `/regular expressions/`. `@run-at document-start` runs before the page's own scripts; everything else runs once the DOM is ready.

  A `GM_*` shim is provided so most scripts run unmodified: `GM_addStyle`, `GM_getValue`, `GM_setValue`, `GM_deleteValue`, `GM_listValues`, `GM_log`, `GM_info`, `GM_openInTab`, `GM_setClipboard`, `GM_xmlhttpRequest` and `unsafeWindow`, plus the promise-based `GM.*` equivalents. Stored values are namespaced per script so two scripts cannot tread on each other, and every script runs inside its own try/catch so a broken one logs an error instead of breaking the page.

- **Install by clicking a link.** Navigating to any `.user.js` URL now offers to install it, the way a userscript manager does, instead of showing you a wall of JavaScript. The prompt states plainly that userscripts run with full access to the pages they match, so only install from a source you trust.

- **`@require` and `@noframes`.** Libraries listed with `@require` (jQuery and friends) are downloaded at install time, cached, and inlined ahead of the script body — so a page load never waits on the network and the script keeps working offline. A library that fails to download is skipped rather than blocking the install. `@noframes` scripts run only in the top-level page, never inside iframes.

### A note on Chrome and Firefox extensions

This is **not** extension support, and it cannot become it. Extensions need the browser shell to implement the WebExtensions API — background workers, isolated content-script worlds, `declarativeNetRequest`, the tabs and permissions model, CRX/XPI loading. The app renders pages with the platform WebView (WebView2 on Windows, the system WebView on Android), which exposes no extension host at all; the binding has a `UserScript` type and no extension API whatsoever. Shipping real extension support would mean shipping a browser engine, which is a different project.

Userscripts cover a good share of what people actually install extensions for — site tweaks, layout fixes, quality-of-life patches — and ad and tracker blocking is already built in separately.

### Fixed

- **Release builds were failing to compile.** `flutter pub get` writes a plugin registrant that registers every plugin including dev-only ones (`integration_test`), while Gradle correctly leaves those off the release classpath — so the generated Java referenced a package that did not exist. Release builds now strip dev-dependency registrations before compiling, using Flutter's own `dev_dependency` flag as the source of truth. Debug builds are untouched, so integration tests still run.

### Improved

- The ad blocker's matching rules are now covered by tests, including the guard that stops a bare TLD from ever being blocked and the case where a lookalike domain merely ends with a blocked name.


## 14.2.0+1293 — Watch Together

### Added

- **Watch Together.** Start a room on one device, share the six-character code, and everyone watches in step: play, pause and seek all propagate. Phone, PC, Mac and the TV, in any combination.

  It runs entirely on your own network. There is no server, no account and no sign-up — the host device *is* the server, and guests find it automatically over the LAN, so the code is the only thing anyone has to type. If a network blocks discovery (guest wifi often does), you can join with the host's address instead.

  Keeping devices in step across a network is not as simple as "send play" — the clocks disagree and messages take time to arrive. The host stamps every update with its own clock; each guest measures the round-trip delay the way NTP does, keeping the fastest sample so one slow packet cannot skew it, then works out where playback *should* be right now. Drift under ¾ of a second is left alone, because correcting it is more jarring than living with it. Someone joining halfway through gets the current position immediately instead of a black screen.

### Improved

- **The ad blocker is now covered by tests.** It had none. The rules that matter most are now pinned down: subdomains of a blocked domain are blocked, a bare TLD never is (a single bad list entry could otherwise have taken down every `.com` site), and a lookalike domain such as `nottracker.net` is not blocked just because it ends with a blocked name.

## 14.1.2+1292 — Full playlists on Android (200 -> 855), Play Data Safety fix

### Fixed

- **Large playlists stopped at 200 entries on Android.** v14.1.0 fixed the first half of this (the parser only knew one of YouTube's continuation-token shapes, which capped it at 100). Testing an 863-entry playlist showed the real remaining cause: YouTube's plain WEB API **stops issuing continuation tokens after two pages**. Page 2 comes back with 100 videos and no continuation marker anywhere in the response, so there was nothing left to follow — no parser change could have gone further.

  The app now falls back to the YouTube Music (`WEB_REMIX`) client, which pages through the same playlist to the end, and merges the results by video id. Measured on the 863-entry playlist used to reproduce this: **200 entries before, 855 after.** The handful still missing are private, deleted or region-locked videos, which no client can enumerate.

- **The ad-free GitHub build no longer requests the advertising-ID permission.** The Google Mobile Ads library merges `AD_ID` and `ACCESS_ADSERVICES_AD_ID` into every build from its own manifest, even though ads are Play-only and never initialise here. Both are now explicitly stripped from the GitHub flavor, verified against the merged manifest.

- **In-app privacy text is now accurate per build.** The Play build previously showed "No advertising or analytics" under a heading literally called "Data Safety", while serving AdMob. It now states plainly that ads use the device advertising ID. The GitHub build keeps the stronger claim, because there it is true.

### Improved

- The playlist parser reads all three item layouts YouTube serves (`lockupViewModel`, `playlistVideoRenderer` and the Music client's `musicResponsiveListItemRenderer`), so a layout switch on any page no longer silently yields zero videos.
- `docs/publishing/play-data-safety.md` records exactly what each SDK collects and the precise Play Console answers, guarded by tests so the declaration cannot drift out of sync with the code again.


## 14.1.0+1290 — Playlists past 100 videos on Android, app in 18 languages

### Fixed

- **Playlists stopped at 100 videos on Android.** This is the big one. Android has no yt-dlp fallback, so every playlist is enumerated by the in-app page parser, which walks YouTube page by page using a "continuation token". YouTube emits that token in several different shapes and switches between them without notice — the parser only recognised one of them, so on any playlist whose page used a different shape pagination stopped dead after the first page, at exactly 100 entries. All known token shapes are now recognised, so an 800-item playlist enumerates fully on a phone.
- **Continuation pages that used the classic item format parsed to zero videos.** YouTube mixes two item layouts (`lockupViewModel` and `playlistVideoRenderer`) and can return a different one on page 2 than on page 1. Only the first was parsed, so some playlists paged forever while adding nothing. Both layouts are now read, and pages are merged by video id so nothing is counted twice.
- **Pagination could stall or spin.** Each continuation token is now spent once, and entries are de-duplicated by video id, so a repeated token can no longer loop forever re-fetching the same page.

### Added

- **The app now speaks 18 languages.** It follows your device language automatically, with English as the fallback: Arabic, Dutch, English, French, German, Hindi, Indonesian, Italian, Japanese, Korean, Polish, Portuguese, Russian, Simplified Chinese, Spanish, Turkish, Ukrainian and Vietnamese. Right-to-left layout works for Arabic. This first pass covers the navigation and the common actions and states; the longer screens are still English and will be translated as native speakers review them. Contributions are very welcome — the files are plain `.arb` under `lib/l10n/`.

### Improved

- The playlist parser is covered by offline tests for every token shape and both item layouts, so a future YouTube change fails a test instead of silently capping playlists again.
- Every translation file is checked in CI against the English template — a missing or blank translation fails the build rather than showing a blank label.

## 14.0.1+1289 — Tidy Windows download, fixed Android icon, demo video

### Fixed

- **The Windows download is no longer a wall of DLLs.** The zip root now contains just `convert_the_spire_reborn.exe`, a `data/` folder and a `dll/` folder holding every library, so the exe is easy to find. This works by delay-loading the engine and plugin DLLs and pointing the loader at `dll/` before they are first used (the earlier attempt crashed at launch because those imports were resolved before the app started). The exe now links the C runtime statically, so it needs no runtime DLLs beside it.
- **Android launcher icon was cut off and had see-through parts.** The icon is rebuilt from the real logo with an opaque background and the whole logo (including the music note) kept inside the adaptive-icon safe zone, so it is no longer zoomed in or cropped by round/squircle masks. A matching legacy icon is included for older Android versions.
- **Old AI-generated logo removed from the Android TV banner and Play TV images.** The TV banner, the two TV screenshots and the promo image now use the proper logo and real app screenshots.
- **Windows builds no longer fail on machines using a non-UTF-8 system code page** (for example Japanese code page 932): sources are now compiled as UTF-8.

### Added

- **Demo video.** Watch the tour on YouTube: https://youtu.be/66Rx8PDY_r0. It is linked from the README, at the top of every GitHub release and from the in-app Support screen.
- **Store assets folder.** `store/google-play/` holds every Play Console graphic plus one script that regenerates all of them (and the Android launcher icons) from the real logo and screenshots.

### Improved

- The release workflow now fails if any loose DLL ends up in the Windows zip root.
- Unit tests for the volume-leveling gain calculation.

## 14.0.0+1288 — Reliable play stats, simpler video playback, volume leveling, friendlier errors


### Fixed


- **Play counts and time played now stay in sync.** Listening time was added as the track's *absolute* position on every app-lifecycle/select event (so it double counted), while the play count was only recorded after several awaited steps that could be skipped. Time is now committed as a delta since the last commit (also saved every 30 s and on track completion), the play count is refreshed in the UI immediately, and per-track stats are re-baselined on each new play.
- **Videos no longer restart from the start after you leave the app.** Videos are now treated differently from songs: the glitchy video-to-audio "background mode" hand-off has been removed. A video simply pauses when the app goes to the background (Android) and keeps its position; on desktop, losing window focus no longer touches playback.
- **Browser "Clear browsing data" now really clears everything.** It previously wiped history only and needed an open page; quick-access links (recent sites) were never cleared. Both are cleared now, and the new-tab page refreshes right away.
- **Browser Refresh button** now performs a real reload and refreshes the quick-access tiles on the new-tab page (it used to do nothing there).

### Improved

- **Volume leveling (new, on by default).** Every track/video is measured once (FFmpeg `volumedetect`, cached) and played at a common target loudness, so a very quiet track and a very loud one sound equally loud. Toggle it with the equaliser icon in the player toolbar.
- **Errors are impossible to miss.** Error messages now have a red border, a bug icon, a longer display time and a light-hearted headline above the real message.
- **Releases now include screenshots and a README link** automatically (appended by the release workflow).

### Removed

- **Linux builds are discontinued.** The release workflow no longer builds or publishes Linux artifacts.


## 13.2.1+1287 — yt-dlp SABR/player_client fix, browser tab thumbnails, decode fix, live Missing tab

### Fixed
- **YouTube downloads failing with \"the page needs to be reloaded\" — root cause found and fixed: the app was forcing `--extractor-args youtube:player_client=tv,web` on every download.** The verbose run the note below called for was executed on the affected Windows machine using the app's own provisioned binary (`Roaming\Oroka Conner\Convert the Spire Reborn\yt-dlp\yt-dlp.exe`, yt-dlp 2026.08.19, Deno 2.9.6 — the Deno fix is confirmed working: `JS runtimes: deno-2.9.6`, provider `deno` available). The app's exact argument set reproduced the failure outside the app, and bisection isolated it: with `player_client=tv,web` the `tv` player response returns **UNPLAYABLE** and the `web` client's https formats are skipped as \"missing a URL\" (YouTube is forcing SABR streaming for that client, yt-dlp#12482) → `ERROR: [youtube] <id>: The page needs to be reloaded.` The plain invocation of the *same binary* on the *same video* succeeds. The in-code comment claiming the tv client \"doesn't trigger SABR\" no longer matched reality — YouTube moved. The override is removed from `yt_dlp_service.download()`; downloads now use yt-dlp's default client order. Verified post-fix: the full app argument set (Node + Deno runtimes, both the mp4 `bestvideo[height<=H]+bestaudio/best[height<=H]` and the audio `bestaudio/best` specs) extracts the target video cleanly — exit 0, no SABR/UNPLAYABLE warnings in the verbose log. Independently confirmed against yt-dlp#12482 and an Arch Linux forum thread — the `tv` client specifically is affected, not just `web`.
- **Browser tab-switcher screenshot thumbnails stretched to 16:9 at decode time.** The tab-switcher's `Image.memory` and `Image.file` in `browser_screen.dart` passed paired `cacheWidth: 640, cacheHeight: 360` decode hints. A browser page's rendered viewport has no guaranteed aspect, so non-16:9 pages (portrait docs, tall articles) were pre-stretched at decode time — the same bug class as the now-player hero fix below. Dropped `cacheWidth`, kept `cacheHeight: 360` (aspect-preserving), so the true page aspect is now respected.
- **Thumbnail stretching in the now-playing hero card and the mini-player bar.** All four `Image.memory` thumbnail sites (the hero expand path, `thumbnailForItem`'s grid path, `_TrackThumbnail`, and the mini-player's `_buildArtwork`) passed *paired* `cacheWidth`+`cacheHeight` decode hints sized to the display box. `instantiateImageCodec` scales to exactly those dimensions **without preserving the source image's own aspect**, so square (album-art) or portrait thumbnails were pre-stretched to 16:9 *at decode time* — and `BoxFit.cover` crops, it cannot un-distort an already-stretched bitmap. The cards that looked correct (`quick_download_card`) simply had no decode hints. The home screen's download-list `Image.network` tile (4:3 hint) and the search-results list tile (square 112×112 hint) had the same bug class and were fixed the same way. Decode hints are now height-only (aspect-preserving) at every site, so `BoxFit.cover` crops the true aspect correctly everywhere.
- **Playlist "Missing" tab went stale after downloading missing tracks.** `Download Selected` only *queues* downloads — it returns immediately — and nothing ever re-ran the folder compare afterwards, so a track the queue panel showed as completed stayed on the Missing list (the track really did download; the tab just never looked again). The playlist screen now listens to `AppController` and, when a previously-missing track's queue item reaches `completed`, moves it Missing → Matched in memory immediately (queue `outputPath` as ground truth, no folder re-scan); the Compare button still does a full re-scan.
- **Misleading "self-update failed" error from yt-dlp reload-error recovery.** The catch block wrapped both the self-update call *and* the post-update retried download, so when yt-dlp updated fine and the fresh binary *still* failed the same `[youtube]` extraction way, the app reported "self-update failed" with the download's error text — hiding the important fact that a current yt-dlp still can't extract the video. The two outcomes are now reported distinctly: "self-updated successfully, but the retried download still failed (a live YouTube extraction problem — run `yt-dlp -v <url>` outside the app)" vs "the self-update itself failed and a plain retry with the existing binary also failed". Also removes the accidental third attempt of the same fresh binary on that path.
## 13.0.18+1281 — Web browser support, player tab icons, low-end PC safety

### Added
- **Web browser support.** The in-app browser now works on web platform via `flutter_inappwebview`'s iframe-based adapter. Browser screen renders and functions correctly in web browsers.

### Fixed
- **Player tab icons replaced emoji with proper Material Icons.** The player tabs now use `Icons.library_music`, `Icons.music_note`, `Icons.video_library`, and `Icons.favorite` instead of emoji characters (♪, ▶, ☁) that rendered inconsistently across platforms.
- **Favourites tab renamed from "EFav" to "Fav".** Cleaner, more professional label.

### Safety
- **Web browser adapter is safe for low-end PCs.** The web adapter uses pure HTML/JS iframe rendering with no native code, no BMI2 instructions. Windows continues to use WebView2 (`webview_windows`) which is also BMI2-safe. The factory correctly selects the right adapter per platform.

## 13.0.17+1280 — Defensive pinned-header clipping + review pass

### Fixed
- **Home screen search header could paint over the scrollable body.** The search bar sits in a fixed-height pinned `SliverPersistentHeader` (`_SearchHeaderDelegate`) whose `build` returned the child with no clip — the same latent overflow class already fixed in the player's pinned header (v13.0.15). Wrapped the delegate's child in a `ClipRect` so any content exceeding the fixed extent is clipped instead of drawn over the body below.

### Review (no functional change)
- Verified the v13.0.16 metadata_god → pure-Dart `audio_metadata_reader` Windows fix: the duck-typed `dynamic` metadata consumption in `resolveArtist`, `_extractGenre` and `_extractReplayGainTrackGain` is safe (every access is try/catch-wrapped with `.toString()`; the replay-gain extractor falls through gracefully on non-matching types), and both `audio_metadata_reader` and `metadata_god` are present in `pubspec.yaml`.
- Confirmed the v13.0.15 player fixes (single-row scrollable genre chips, player pinned-header `ClipRect`, corrected header heights, and the unified-button `maximumSize` cap removal) are all intact after the v13.0.16 changes.
- `flutter analyze` clean; all 30 tests pass.

## 13.0.16+1279 — Folder-load crash fix on low-end Windows (no BMI2) + 811-video playlist install

### Fixed
- **Loading a folder into the player crashed the entire app on older Windows CPUs without BMI2/AVX2 (e.g. the Ivy Bridge i3-3220 low-end QA box).** Folder load (`PlayerState.setLibrary`) kicked off background metadata enrichment (`_enrichArtistsInBackground` / `_enrichMetadataFast`) and playlist/local matching (`PlaylistService._labelsFromMetadata`), all of which called `metadata_god` — a Rust library loaded via `flutter_rust_bridge`. That native lib can contain instructions the old CPU doesn't support, and a native illegal-instruction crash cannot be caught by any Dart handler (the `runZonedGuarded` shell in `main.dart` only catches Dart exceptions — the same failure mode already documented for the `flutter_inappwebview` Windows plugin). Pinning `flutter_rust_bridge` to 2.11.1 (v13.0.13) fixed the Dart-level `ZONE ERROR` storm but unmasked the *native* calls.
  The read paths now go through a platform-gated helper (`_readLocalTag`) that uses `metadata_god` on Android only (where it is known to work and is the only writable tag path) and the pure-Dart `audio_metadata_reader` on Windows / iOS / web, with a session-disable flag that falls back to the pure-Dart reader on any native failure (so a future frb version skew degrades instead of crashing). The three tag-write paths (`_writeArtistTagIfPossible`, `fixSongMetadata`, `bulkFixArtistMetadata`) no-op gracefully where `metadata_god` is unavailable. Folder load no longer touches the native lib on Windows, so it cannot crash on low-end CPUs. Android behaviour is unchanged.


## 13.0.15+1278 — Player tag glitch + button-height clamp fixes

### Fixed
- **Player — genre filter chips overflowing the pinned header into the grid (the "people / blogs / music tags glitch").** The genre chips lived in a `Wrap` inside the search bar, which is in a **fixed-height pinned `SliverPersistentHeader`**. When the library had many genres (e.g. People, Blogs, Music, …) the wrapped chips exceeded the header's fixed height and — because nothing clipped them — painted *over* the media grid below. The chips are now a single horizontally-scrollable row (every genre stays reachable, none overflow), the pinned header child is wrapped in a `ClipRect` so any overflow is clipped instead of drawn over the body, and the header height was corrected to actually fit one search row + one chip row (mobile tightened from 128 → 72, desktop raised from 88 → 112).
- **Button-height cap clipping intentional taller buttons (regression from v13.0.12).** The unified button theme capped every button at 40 px tall with `maximumSize`, which clamped any button that deliberately sets a larger size via `styleFrom`: the circular play/pause button (`minimumSize 48` was clipped to 40) and the full-width Search / Preview + Download buttons (`padding 16` was clipped to 40, cropping their labels). Removed the `maximumSize` cap — keeping only the 40 *floor* — so sibling buttons stay consistent while genuinely taller buttons render at their real height again. The v13.0.14 empty-state buttons stay even because they're now all `OutlinedButton.icon` with 18 px icons.

### Confirmed (live run on the main PC)
- `deno-runtime: using provisioned Deno at …\deno.exe` — the v13.0.13 Deno lookup fix finds the existing binary (no re-download) on a real launch.
- No `metadata_god` `ZONE ERROR` on startup/library access — the `flutter_rust_bridge` 2.11.1 pin holds at runtime.

## 13.0.14+1277 — Player / empty-state UI fixes (Add Magnet, overlap, share)

### Fixed
- **Torrents empty state — Add Magnet is now an `OutlinedButton.icon`** matching its three siblings (was the emphasized `FilledButton.icon`), and all four empty-state action buttons plus "Go to Settings" now use 18 px icons so they sit cleanly inside the 40-tall unified button theme with no height clamp/glitch.
- **Player — first row / scrollbar hidden behind the pinned TabBar + search bar.** The `NestedScrollView` pinned headers overlapped the grid body, so the first media row and the scrollbar's top drew behind them (the classic `NestedScrollView` overlap gotcha). Added the canonical `SliverOverlapAbsorber` / `SliverOverlapInjector` pair and consolidated the TabBar + search bar into a single pinned sliver, so the grid (and its scrollbar) now render below the pinned header.
- **Player — Share button crowding the now-playing row on phones.** The inline Share `IconButton` is now hidden on phones (`width < 600`); Share is instead the first action in the existing 3-dot track menu — freeing the tight thumbnail / title / favourite / dislike / overflow row and removing the overlap glitch. Tablet/desktop keep the inline Share button.
- **Player empty tabs** (no library / no results) now also align below the pinned header via the same overlap-injector scroll view.

## 13.0.13+1276 窶・Low-End CPU Stability Fixes

### Fixed
- **metadata_god / flutter_rust_bridge codegen mismatch (library refresh crash).** metadata_god 1.1.0's shipped Rust library was built with frb codegen 2.11.1 while pub resolved frb runtime 2.12.0, so every library refresh / folder pick threw `ZONE ERROR: Bad state: metadata_god's codegen version (2.11.1) should be the same as runtime version (2.12.0)`. `flutter_rust_bridge` is now pinned to 2.11.1 as a direct dependency.
- **Deno provisioning could never succeed (yt-dlp "page needs to be reloaded").** `DenoRuntimeService.resolveOrDownload()` computed the destination as `deno-x86_64-pc-windows-msvc` (no `.exe`) while the official Windows zip extracts `deno.exe`, so download+extract succeeded but lookup failed and the whole zip was re-downloaded on every attempt. The provisioned-binary lookup now checks `deno.exe` / `deno` / `$destBase.exe` / `destBase` before and after extraction, and all outcomes (success and each failure mode) are surfaced via `SessionLogService.markOnce` keys (`deno-ok`, `deno-not_on_path`, `deno-download_failed_http_*`, `deno-verify_failed_*`, `deno-binary_not_found`, …).
- **Burst-pause log spam.** `downloadAll()` workers each logged "Pausing downloads — YouTube may be rate-limiting…" every 15 s for the whole pause (a 7-minute pause with 3 workers ≈ 84 identical entries). Pause/resume is now logged once per pause window with a single worker, and a "Burst pause over — resuming downloads" line follows.
- **Add Magnet button sizing.** The torrents empty state's `Add Magnet` button (kept as the emphasized primary `FilledButton.icon` action) is height-pinned via the unified button theme's `maximumSize`, fixing the mismatched/overflowing appearance.

## 13.0.12+1275 — Single Close Path & Ship Fixes

### Changed
- **Window-close handling consolidated into a single path.** `TrayService` no longer reacts to `onWindowClose` — `_MyAppState` in `app.dart` is the sole close path. This eliminates the v13.0.11 race at its root (previously `onTrayQuit`'s `exit(0)` could kill the process before app.dart's slower teardown flushed the session log; now there is only one teardown sequence). Geometry is saved explicitly on close, the tray icon is destroyed on quit so it doesn't linger, and a failed hide-to-tray now falls through to full teardown instead of leaving the window stuck open.

## 13.0.11+1274 — QA Fixes & yt-dlp Diagnostics

### Fixed
- **Share button now shares the actual audio file.** Was `Share.share(text)`, which only ever shared an app-store link and the song title. Now shares the real file via `SharePlus.instance.share(ShareParams(files: [XFile(item.path)]))` (matching the pattern in `home_screen.dart`), falling back to a text-only share only if the file isn't on disk (e.g. streamed).
- **Missing session logs on normal close — found the actual cause.** Two independent `WindowListener`s (`app.dart` and `TrayService`) both fire `onWindowClose`. `TrayService`'s `onTrayQuit` calls `exit(0)` immediately, which kills the process before `app.dart`'s slower `onWindowClose` (which poll for WebView2 teardown before flushing) ever reaches its flush line. Fixed by flushing the session log first in the `onTrayQuit` path, so whichever path wins the race, the log is already on disk.
- **Inconsistent button sizing — unified at the theme level.** No `FilledButtonTheme`/`OutlinedButtonTheme`/`ElevatedButtonTheme` existed, so different button types fell back to Material 3's per-type defaults (not guaranteed identical once icons are involved). One shared `_unifiedButtonStyle` applied to all three in both light and dark themes fixes it everywhere at once.
- **Mobile share-icon-over-badge glitch.** The now-playing card's track-info `Row` overflows on real phone widths; `Row`'s default `clipBehavior: Clip.none` paints overflowing children at their out-of-bounds position, landing the share icon on top of the type badge. Wrapped the `Row` in `ClipRect(clipBehavior: Clip.hardEdge)` (clean crop instead of overlap) and added `visualDensity: VisualDensity.compact` on the three icon buttons (share/favourite/dislike) to shrink their footprint.

### Added
- **Deno binary verification.** `DenoRuntimeService.resolveOrDownload()` now runs `deno --version` on every resolved binary (cached, system-found, and newly-downloaded) instead of only checking file existence. Logs which failure mode a low-end PC hits — "not found", "download failed (HTTP N)", or "exists but won't run" — so the next round can fix the specific cause rather than guessing.
- **yt-dlp Deno-unavailable warning.** When the Deno JS runtime can't be resolved (the silent failure path), a debugPrint now fires pointing to the deno-runtime logs, making "page needs to be reloaded" failures debuggable.

### Internal
- Node.js detection path (`_tryApplyNodeRuntime`) now logs when Node isn't found, so the Deno fallback is observable rather than silent.



### Fixed
- **Windows startup crash on older CPUs (root cause found via crash dumps).** `flutter_inappwebview`'s Windows plugin ships a binary containing BMI2 instructions (confirmed: `EXCEPTION_ILLEGAL_INSTRUCTION` at a fixed offset in `flutter_inappwebview_windows_plugin.dll`), and the app eagerly created a `WebViewEnvironment` at startup, crashing pre-2013/2015 CPUs instantly. The in-app browser on Windows now runs on WebView2 (`webview_windows`) via a platform adapter; `flutter_inappwebview` remains for Android/iOS only. Android behaviour is unchanged.
- **Headless WebView JS solver race.** `WebViewEJSSolver._ensureReady()` now memoizes its initialization as a single in-flight Future (same pattern as the v13.0.8 database fix), so concurrent YouTube metadata calls can't race two headless WebView inits.

### Changed
- **All player thumbnails are 16:9** (same width as before, height derived from it): track-list rows were square, library grid cards filled the whole card; both are now 16:9, with the grid card shape retuned to match.

### Added
- **Session diagnostics for slow starts.** Timestamped startup breadcrumbs (flavor init, permissions, ads, media kit, window ready, first frame) are written to `session_log_<timestamp>.log` in the documents folder on every normal app close - not only on crashes - so slow-start reports come with real phase timings. Crash/error paths now flush the same log.

## 13.0.8+1271 — Low-End Stability & Playlist Reliability

### Fixed
- **Crash entering Torrents tab on low-end PCs.** Memoized the vault DB open as a single in-flight Future so concurrent first callers don't race two opens; `TorrentsScreen` now awaits `VaultBootstrap.ensureInitialized()` before its first DB access.
- **yt-dlp self-update hard-failing on slow machines.** The Windows binary-replace in `updateYtDlp` now retries with backoff on transient file locks; a self-update failure falls back to one plain retry with the existing binary before surfacing an error.
- **Android playlist import returning 0 of ~790.** Added per-video logging, raised the inter-page idle timeout to 180s, and retry stops when an attempt makes no net progress.

### Internal
- CI release workflow verifies the built APK is not debug-signed and hard-fails if signing secrets are absent.

## 13.0.6+1269 — Reliability Pass v2 Completion + Monetization Wiring

### Fixed
- **Android playlist loading** — headless WebView JS challenge solver (`WebViewEJSSolver`) replaces Deno on mobile; Deno stays desktop-only.
- **Orphaned downloads on cancel** — cancelling no longer leaves behind the intermediate `.mp4`/`.webm` yt-dlp was writing; cleanup now scans for all files sharing the output stem.
- **Reload errors during update cooldown** — a "page needs to be reloaded" failure now gets a plain retry even while the 2-hour self-update cooldown is active, instead of failing with zero retries.
- **Reload-error bursts** — 3+ reload errors within 5 minutes are treated as a YouTube-side throttle: the queue pauses for 7 minutes with a visible message instead of hammering into it.
- **AdMob** — native ads are now theme-aware; new placements in Watched Playlists and the Support screen.
- **Torrent background survival** — the Android torrent service runs in foreground mode so the OS won't kill it in the background.

### Added
- **Vault** — database encryption key is now provisioned via `flutter_secure_storage` and wired into both bootstrap paths.
- **Ollama (Android)** — clearer connectivity UX: desktop-only buttons hidden, network panel with `OLLAMA_HOST=0.0.0.0` guidance, actionable error messages.
- **Play build** — "Advanced build on GitHub" link added to the Support screen.
- **Motion tokens** adopted across onboarding; shared `EmptyState` widget reused in the vault torrents screen.

## 13.0.5+1268 — yt-dlp / youtube_explode_dart Reliability Pass v2

### Added
- **DenoRuntimeService** — shared Deno provisioning for both yt-dlp's `--js-runtimes` and youtube_explode_dart's `DenoEJSSolver`, so a single provisioned binary serves both.
- **Bigram similarity fallback** in `_titlesMatch` for CJK and other non-space-delimited scripts.

### Fixed
- **Android playlist loading** — wired `DenoEJSSolver` into the `YoutubeExplode` instance serving playlist loads; raised inactivity timeout 25s → 60s and made the retry loop continuation-aware.
- **CJK title matching** — character-bigram Dice-coefficient fallback so Japanese/Chinese titles no longer lose all matching tolerance.
- **Japanese author names** — broadened `_artistFromFilename` to recognize `/`, `_`, `／`, and `【】` tag prefixes; switched local-library tag read from `audio_metadata_reader` to `MetadataGod` for consistency.
- **"Could not check for updates"** — cached the latest-release check for an hour (SharedPreferences) and branched on HTTP 403 with a rate-limit-specific message.
- **"yt-dlp missing" during downloads** — status indicator now distinguishes checking / transient error / genuinely not configured.
- **Dead code** — deleted `yt_dlp_updater.dart` and `yt_dlp_update_controller.dart` (never called).

## 13.0.4+1267 — yt-dlp "page needs to be reloaded" Fix

### Fixed
- **Self-updating yt-dlp on "page needs to be reloaded" / UNPLAYABLE failures.** When a download fails with YouTube's "The page needs to be reloaded", `UNPLAYABLE`, or bot/age-check errors, the app now automatically updates the yt-dlp binary (throttled to once per 2 hours per session) and retries the download once. YouTube-side extractor/player (nsig/SABR) changes are patched on stable releases within days, so a refresh routinely restores downloads that a pinned binary was failing.
- **Bundled a JavaScript runtime (Deno) for yt-dlp.** Modern yt-dlp needs an external JS interpreter to evaluate YouTube's signature code; without one it emits "page needs to be reloaded" / UNPLAYABLE errors. The app now detects a system Deno/Node install or lazily downloads a standalone Deno binary (into the app support dir) and passes it to yt-dlp via `--js-runtimes deno:...`.
- **Kept the existing non-fatal fallback updater** (best-effort on boot) and made the download-path auto-update cooldown-aware so a failed burst doesn't hammer the GitHub API.

### Notes
- Also includes the v13.0.3 changes: cinematic view (and its ambient shader) fully removed.

## 13.0.3+1266 — Remove Cinematic View

### Removed
- **Cinematic view and all related code removed.** Deleted the ambient shader, the cinematic view screen, the ambient-scene widget, and the cinematic thumbnail renderer. The player now opens the standard fullscreen album/song view instead of the ambient shader. Removing it simplifies the player and avoids GPU/driver-specific rendering artifacts on a range of desktop hardware.

## 13.0.2+1265 — DLL Linking & Download Fix Release

### Fixed
- **Windows launch crash**: Removed the `SetDllDirectoryW`-based DLL subfolder mechanism that moved plugin DLLs into `dlls/` at packaging time. The Windows loader loads the executable's direct import dependencies before `wWinMain` runs, so `SetDllDirectoryW` — called inside `wWinMain` — could not resolve DLLs the loader needed during process startup, preventing the app from launching. All plugin DLLs now ship flat in the release root directory.
- **YouTube `androidVr` PO-token regression**: Replaced `androidVr` with `tv` in every youtube_explode_dart client list and in the yt-dlp `--extractor-args` passed to yt-dlp. YouTube now requires a GVS PO token for `androidVr` on anything above 360p, which was silently blocking HD downloads on all platforms. The `tv` client returns playable streams without PO tokens and works on desktop, Android, and iOS.
- **Windows release packaging**: Removed the `organize_dlls.ps1` invocation from the CI release workflow so DLLs are never moved into a subfolder that the Windows loader can't see at startup.

### Notes
- See [docs/releases/latest.md](docs/releases/latest.md) for the current release summary.

## 13.0.1 — Regression Fix Release

### Fixed
- **Cinematic view** rebuilt with a new deterministic ambient shader and a non-blurred transport overlay. This fixes the solid white/grey layer that appeared when the controls faded in, the black top bar, and the overly flickering starfield.
- **Windows playback failures** caused by the YouTube `androidVr` client being selected on desktop. The fallback client list now avoids `androidVr` on Windows and prefers `tv`/`safari`/`ios`/`web` instead.
- **Windows release clutter:** plugin DLLs are now moved into a `dlls/` subfolder next to the executable, while the executable and its direct runtime dependencies remain in the root.

### Notes
- See [docs/releases/latest.md](docs/releases/latest.md) for the current release summary.

## 13.0.0 — Linux Download Fix & Target API 36

### Fixed
- Linux and macOS builds now download the correct self-contained yt-dlp binary instead of a variant that silently required a system Python 3.11+ interpreter. This was the cause of "can't download playlists" and similar reports from Linux Mint users.
- `targetSdkVersion` raised to 36 (Android 16) for Play Store compliance.
- `build_release.sh` no longer hardcodes a stale version/build number; it now reads the version from `pubspec.yaml` like every other part of the build does, and sets the `GITHUB_RELEASE` build flag correctly for both flavors.

### Notes
- See [docs/releases/latest.md](docs/releases/latest.md) for the current release summary.

## 10.7.1 — Fixed Windows Crash

### Highlights
- Fixed a crash where the Windows exe would not launch properly.

### Notes
- See [docs/releases/latest.md](docs/releases/latest.md) for the current release summary.

## 5.2.0 — Bug Fix & Stability Release

### Fixed
- Android Share button now works with content:// URIs
- "Open Folder" button visible on Android queue items
- Browser shows WebView2 download link on older Windows PCs
- Linux AppImage for better compatibility on older distros

### Notes
- Bumped version to 5.2.0; see [docs/releases/latest.md](docs/releases/latest.md) for the current release notes.

## 5.0.0 — Production Polish Release

### New Features
- **Chromecast & AirPlay discovery** — mDNS-based scanning discovers Google Cast and AirPlay devices alongside DLNA renderers
- **Desktop window management** — window size, position, and geometry persist across sessions; minimum size enforced
- **Desktop media keys** — play/pause, next, previous, and Ctrl+Space shortcuts via CallbackShortcuts
- **Directory watcher** — media library auto-refreshes when files are added or removed on desktop
- **Download progress banner** — Android foreground notification shows remaining downloads during batch operations
- **Browser tab** — re-added as a first-class quick-link entry
- **HiAnime extraction** — difficult-site headers, cookies, and force-generic-extractor retry for yt-dlp

### Improvements
- **Virtualised player lists** — All and Favourites tabs use `ListView.builder` for large libraries
- **SafeArea audit** — all major screens respect system insets (notch, status bar, nav bar)
- **Accessibility** — player controls now have Semantics labels and Tooltips
- **Centralised strings** — `Strings` constants class for UI text
- **Code quality** — null-safe Range header parsing, race-condition-safe local media server, kIsWeb guards
- **Mobile nav labels** — shortened to fit 5-tab layout ("Search+", "Import")
- **URL bar** — single-line with ellipsis overflow, tap navigates to tab switcher
- **Miner auto-resume** — mining state persists across app restarts via SharedPreferences
- **Battery guard** — now pauses and resumes the native miner subprocess, not just isolate tasks
- **Error recovery** — exponential backoff on miner restarts (3 s → 6 s → 12 s), manual Retry button after max attempts
- **First-run consent dialog** — one-time prompt explaining mining before it can be enabled
- **Wallet constants** — extracted to `wallet_constants.dart` for single-source-of-truth

### Fixes
- `.gitignore` rewritten from corrupted UTF-16LE encoding
- Force-unwrap crashes in local_media_server.dart eliminated
- BrowserScreen widget test removed (requires platform InAppWebView)

### Internal
- Added `multicast_dns: ^0.3.2+1` dependency
- Added `FOREGROUND_SERVICE_DATA_SYNC` and `POST_NOTIFICATIONS` Android permissions
- Unit tests for QueueItem model and Strings constants

## 4.0.0 — Browser Overhaul

### Breaking Changes
- Removed Screencast tab entirely (replaced by in-browser video casting)
- Browser module completely rebuilt with `flutter_inappwebview`

### New Features
- **In-App Browser** rebuilt with full-featured WebView (JavaScript, DOM storage, caching)
- **Ad-Block Engine** — fetches EasyList, blocks ads and popups
- **Video Detection** — detects video streams (M3U8, MP4, MPD) via JS injection + network interception
- **Cast to TV** — cast detected videos to Chromecast and DLNA devices
- **Favourites** — full bookmarks manager with folders, drag-to-reorder, search, bulk operations
- **History** — date-grouped browsing history with search and swipe-to-delete
- **Incognito Mode** — separate WebView with no history/cookies persistence
- **New Tab Page** — premium home page with quick access, favourites, and recent history
- **Browser Settings** — search engine, ad-block, text size, dark mode, casting preferences
- **Multi-Tab Support** — tab manager with screenshots and smooth transitions
- **Cast Mini Bar** — persistent playback controls while casting

### Removed
- Screencast tab and all associated native code (MpegTsMuxer, ScreenCaptureService)
- Screencast-related Android permissions (RECORD_AUDIO, FOREGROUND_SERVICE_MEDIA_PROJECTION)
