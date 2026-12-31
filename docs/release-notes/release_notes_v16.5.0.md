# Convert the Spire Reborn v16.5.0

## Web videos with the remote, and full screen for pages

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

### Build Notes

- Version `16.5.0+1317`. No dependency changes.
- `lib/src/browser/video/web_video_script.dart` runs in every frame, so it finds a player in another site's iframe; the frames pass state up and commands down. `WebVideoRemote` decides what each key does, `WebVideoHud` draws the bar.
- `MainActivity.kt` moves the WebView's full-screen view into Flutter's own view on Android TV, below the app's overlay.
- `third_party/webview_cef`: a script for every frame (`setFrameScript`), and only the main frame counts as a page load. `third_party/webview_windows`: `hoverAt`.
- `integration_test/browser_video_test.dart` plays a video in the real app on Windows and Linux.
- The store listings' *What's new* texts were rewritten for this release in 18 languages.
