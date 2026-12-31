import 'dart:async';
import 'dart:convert';
import 'dart:io';

// 'dart:typed_data' is not required; Uint8List is available via flutter services import

import 'package:flutter/foundation.dart' show kDebugMode, kIsWeb;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import 'package:window_manager/window_manager.dart';

import '../browser/adblock/adblock_service.dart';
import '../browser/cast/cast_service.dart';
import '../browser/cast/unified_cast_service.dart';
import '../browser/extensions/content_scripts.dart'
    show extensionStorageHandler;
import '../browser/extensions/extension_hosts.dart';
import '../browser/js/js_bridge.dart';
import '../browser/js/scroll_bridge.dart';
import '../browser/platform/browser_webview_controller.dart';
import '../browser/platform/browser_webview_factory.dart';
import '../browser/tabs/tab_manager.dart';
import '../browser/userscripts/userscript.dart';
import '../browser/userscripts/userscript_service.dart';
import '../browser/video/video_detector_service.dart';
import '../browser/video/web_video_remote.dart';
import '../browser/video/web_video_script.dart';
import '../config/build_flags.dart';
import '../data/browser_db.dart';
import '../models/search_result.dart';
import '../services/download_service.dart';
import '../utils/l10n.dart';
import '../utils/screenshot_helper.dart';
import '../utils/snack.dart';
import '../utils/youtube_link.dart';
import '../vault/platform/desktop_window.dart';
import '../widgets/browser_shell.dart';
import '../widgets/global_cursor_overlay.dart';
import '../widgets/immersive.dart';
import '../widgets/video_or_playlist_dialog.dart';
import 'browser/browser_bottom_bar.dart';
import 'browser/browser_chrome.dart';
import 'browser/browser_settings_screen.dart';
import 'browser/browser_toolbar.dart';
import 'browser/cast/cast_picker_sheet.dart';
import 'browser/cast_mini_bar.dart';
import 'browser/extensions_screen.dart';
import 'browser/favourites_screen.dart';
import 'browser/history_screen.dart';
import 'browser/intent_url.dart';
import 'browser/mobile_addons_screen.dart';
import 'browser/new_tab_page.dart';
import 'browser/userscripts_screen.dart';
import 'browser/web_video_hud.dart';

/// Full-featured browser screen with ad-blocking, video detection, and casting.
class BrowserLocationState {
  final String url;
  final String title;

  const BrowserLocationState({
    required this.url,
    required this.title,
  });

  String get displayLabel {
    final trimmedTitle = title.trim();
    if (trimmedTitle.isNotEmpty) return trimmedTitle;
    return url.trim();
  }
}

class BrowserScreen extends StatefulWidget {
  final String? initialUrl;
  final void Function(SearchResult result) onAddToQueue;

  /// Opens a YouTube playlist in the Playlist Manager, which shows what is
  /// already downloaded before fetching the rest. Null hides the choice, and
  /// the download button then takes just the video.
  final void Function(String playlistUrl)? onDownloadPlaylist;

  /// Whether this is the tab on screen. Home keeps the tab built when
  /// another one is open (an IndexedStack does not pause what it hides), so
  /// only Home can say; the cursor's clicks and scrolling go to the page
  /// only while it is true.
  final bool isActive;

  const BrowserScreen({
    super.key,
    this.initialUrl,
    this.isActive = true,
    void Function(SearchResult result)? onAddToQueue,
    this.onDownloadPlaylist,
  }) : onAddToQueue = onAddToQueue ?? _noopOnAddToQueue;

  static void _noopOnAddToQueue(SearchResult result) {}

  static final GlobalKey<_BrowserScreenState> browserKey = GlobalKey();
  static String? pendingUrl;
  static final ValueNotifier<BrowserLocationState?> currentLocation =
      ValueNotifier<BrowserLocationState?>(null);

  static void navigate(String url) {
    pendingUrl = url;
    browserKey.currentState?._consumePendingUrl();
    // If the screen is not mounted yet, pendingUrl stays set and the
    // addPostFrameCallback in initState will consume it once the state exists.
  }

  static void focusAddressBar() => BrowserShell.requestAddressBarFocus();

  /// Builds the navigation target for a search or URL in [raw] using the
  /// given [engine]. Public + static so it is directly unit-testable.
  ///
  /// DuckDuckGo intentionally uses the static `html.` endpoint: the regular
  /// `duckduckgo.com/?q=` page is a JS app that renders an empty body inside
  /// embedded WebView2/iframes, and Google/Bing serve consent or bot-check
  /// walls to non-store browsers. The html. endpoint always returns
  /// server-rendered results on every platform.
  static String buildSearchUrl(String raw, {String engine = 'DuckDuckGo'}) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    if (trimmed.startsWith('http://') || trimmed.startsWith('https://')) {
      return trimmed;
    }
    // Torrent clients paste magnet: URIs into the address bar - never send
    // those to a search engine, open them as-is.
    if (trimmed.startsWith('magnet:?')) return trimmed;
    final domainPattern = RegExp(r'^[^\s]+\.[a-zA-Z]{2,}(:\d+)?([/?#].*)?$');
    if (domainPattern.hasMatch(trimmed)) return 'https://$trimmed';
    final ipPattern =
        RegExp(r'^\d{1,3}\.\d{1,3}\.\d{1,3}\.\d{1,3}(:\d+)?(/.*)?$');
    if (ipPattern.hasMatch(trimmed)) return 'https://$trimmed';
    if (trimmed.startsWith('localhost')) return 'http://$trimmed';

    final encoded = Uri.encodeComponent(trimmed);
    return switch (engine) {
      'Google' => 'https://www.google.com/search?q=$encoded',
      'Bing' => 'https://www.bing.com/search?q=$encoded',
      'Brave' => 'https://search.brave.com/search?q=$encoded',
      _ => 'https://html.duckduckgo.com/html/?q=$encoded',
    };
  }

  // Public hooks for external widgets (e.g. BrowserShell) to pause/resume
  // cursor mode on this screen.
  static void pauseCursor() => browserKey.currentState?._pauseCursor();
  static void resumeCursor() => browserKey.currentState?._resumeCursor();

  /// Reloads the page currently shown in the browser tab.
  ///
  /// Returns false when the browser is not mounted, so callers can fall back
  /// to refreshing the app instead. The toolbar refresh button sits next to
  /// Home in the browser shell, and people expect it to reload the page they
  /// are looking at (issue #7).
  static bool reloadPage() {
    final state = browserKey.currentState;
    if (state == null) return false;
    state._reload();
    return true;
  }

  /// The system's Back, while the browser is on screen: out of full screen,
  /// then a page back. False when there is nothing to go back to.
  static bool handleBack() => browserKey.currentState?._handleBack() ?? false;

  /// F11: the page without the app's bars, and back. False when no page is on
  /// screen.
  static bool toggleFullScreen() =>
      browserKey.currentState?._togglePageFullscreen() ?? false;

  @override
  State<BrowserScreen> createState() => _BrowserScreenState();
}

class _BrowserScreenState extends State<BrowserScreen>
    with AutomaticKeepAliveClientMixin, TickerProviderStateMixin {
  static const MethodChannel _webviewInputChannel =
      MethodChannel('com.yourapp/webview_input');

  // -- Services --
  final BrowserRepository _repo = BrowserRepository();
  final AdBlockService _adBlock = AdBlockService();
  final UserScriptService _userScripts = UserScriptService();
  final UnifiedCastService _castService = UnifiedCastService();
  final TabManager _tabManager = TabManager();
  final VideoDetectorService _videoDetector = VideoDetectorService();

  BrowserWebviewController? _webViewController;
  final List<StreamSubscription> _webviewSubs = [];
  late final WebViewScroller _scroller = WebViewScroller((script) async {
    try {
      await _webViewController?.evaluateJs(withJsBridge(script));
    } catch (e) {
      debugPrint('injectScroll failed: $e');
    }
  });
  bool _cursorCallbacksRegistered = false;
  final GlobalKey _webViewBoxKey = GlobalKey(debugLabel: 'webView');
  FindInteractionController? _findInteractionController;
  final TextEditingController _addressController = TextEditingController();
  final TextEditingController _findController = TextEditingController();

  bool _isLoading = false;
  double _progress = 0;
  String _pageTitle = '';
  bool _canGoBack = false;
  bool _canGoForward = false;
  bool _isSecure = false;
  bool _desktopMode = false;
  bool _showNewTabPage = true;
  bool _isFavourited = false;
  String _searchEngine = 'DuckDuckGo';

  // Find-in-page state
  bool _showFindBar = false;
  int _findMatchCount = 0;
  int _findActiveIndex = 0;

  bool _typingOverlayVisible = false;

  // Pending URL - loaded once the WebView controller is ready.
  String? _pendingUrl;
  bool _dependenciesReady = false;
  /// When the remote cursor last clicked the page: a text field focused
  /// right after opens the typing box.
  DateTime? _cursorTapAt;

  // Timer used to throttle periodic screenshots while video is playing.
  Timer? _playbackScreenshotTimer;
  // Timer used while TabSwitcher is visible to refresh previews.
  Timer? _tabSwitcherScreenshotTimer;
  // Whether the Tab Switcher sheet is currently visible.
  bool _isTabSwitcherVisible = false;

  // -- The page's video and full screen --

  late final WebVideoRemote _video = WebVideoRemote(
    send: (command, [value = 0]) => unawaited(
        _webViewController?.evaluateJs(webVideoCommand(command, value))),
    onToggleFill: _toggleVideoFullscreen,
    onTap: GlobalCursorOverlay.click,
  );
  bool _isTv = false;
  bool _hadVideo = false;

  /// The page fills the window, without the app's bars.
  bool _immersive = false;

  /// It does so for a video, and stops when the video stops filling the page.
  bool _immersiveForVideo = false;
  bool _windowFullscreenIsOurs = false;
  bool _landscapeIsOurs = false;
  bool _exitButtonShown = false;
  Timer? _exitButtonTimer;
  DateTime? _leaveAskedAt;

  /// The next episode is a new page: its video fills the screen again.
  bool _fillNextVideo = false;
  Timer? _fillNextTimer;
  DateTime? _videoFullscreenLeftAt;

  /// Where the cursor was before full screen. It goes back there after, or
  /// the next OK would click whatever bar came up under it.
  Offset? _cursorBefore;
  Offset? _hoverPoint;
  Timer? _hoverTimer;
  ({bool mediaKeys, bool playing}) _toldAndroid =
      (mediaKeys: false, playing: false);

  // Cast badge animation
  late final AnimationController _castBadgeController;

  /// True when the platform supports an in-app WebView.
  /// Web is supported via flutter_inappwebview's iframe-based adapter.
  /// Linux runs Chromium through webview_cef (see BrowserCefWebViewAdapter).
  bool get _webViewSupported => true;

  @override
  void initState() {
    _playbackScreenshotTimer?.cancel();
    super.initState();
    _adBlock.addListener(_pushContentBlocking);
    _adBlock.init();
    unawaited(_userScripts.init());
    unawaited(ExtensionHosts.contentScripts?.warmUp());
    _castService.startDiscovery();
    _castBadgeController = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 600),
    );
    WidgetsBinding.instance.addPostFrameCallback((_) {
      // Consume a pending URL after the first frame so pre-mount navigation
      // requests still land once the browser state is ready.
      if (mounted) _consumePendingUrl();
    });
    _syncCursorCallbacks();
    _video.addListener(_onVideoChanged);
    HardwareKeyboard.instance.addHandler(_onKeyWhileFullscreen);
    if (!kIsWeb && Platform.isAndroid) {
      unawaited(_platformChannel
          .invokeMethod<bool>('isAndroidTV')
          .then((tv) => _isTv = tv ?? false, onError: (Object _) => false));
    }
  }

  static const MethodChannel _platformChannel =
      MethodChannel('convert_the_spire/saf');

  @override
  void didUpdateWidget(covariant BrowserScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    _consumePendingUrl();
    _syncCursorCallbacks();
    if (oldWidget.isActive != widget.isActive) {
      // Another tab of the app: its bars come back, and the media keys go to
      // the app's own player. After this build, which others listen in on.
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (!widget.isActive) _leaveFullscreen();
        _tellAndroidAboutVideo();
      });
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    // Re-register the WebView with the native bridge when the screen becomes
    // active again (e.g., after navigation back to this route).
    if (_webViewController != null) {
      Future.delayed(const Duration(milliseconds: 300), () {
        if (mounted) {
          _inputChannel('registerWebView');
        }
      });
    }
    // Once: this runs again whenever an inherited widget changes (the window
    // resizing, a dialog opening, the theme or language), and these must not
    // pile up (listeners added twice, but removed once in dispose) or undo
    // what the user did since (the new-tab page, the first URL).
    if (!_dependenciesReady) {
      _dependenciesReady = true;
      try {
        _findInteractionController = FindInteractionController(
          onFindResultReceived: (controller, activeMatchOrdinal,
              numberOfMatches, isDoneCounting) {
            if (isDoneCounting) {
              if (mounted) {
                setState(() {
                  _findMatchCount = numberOfMatches;
                  _findActiveIndex = activeMatchOrdinal;
                });
              }
            }
          },
        );
      } catch (e) {
        if (kDebugMode) {
          debugPrint('[BROWSER] FindInteractionController not supported: $e');
        }
        _findInteractionController = null;
      }
      _videoDetector.addListener(_onVideoDetectorChanged);
      _castService.addListener(_onCastChanged);
      _loadPrefs();
      if (widget.initialUrl != null && widget.initialUrl!.isNotEmpty) {
        _showNewTabPage = false;
        _pendingUrl = widget.initialUrl;
      }
    }
    // After this build: the location is shown by widgets elsewhere in the
    // app, which must not be marked dirty while the framework builds (a
    // dialog opening, the window resizing and the like land here mid-build).
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _publishBrowserLocation();
    });
  }

  Future<void> _loadPrefs() async {
    final prefs = await SharedPreferences.getInstance();
    if (!mounted) return;
    setState(() {
      _searchEngine = prefs.getString('browser_search_engine') ?? 'DuckDuckGo';
      _desktopMode = prefs.getBool('browser_desktop_mode') ?? false;
    });
  }

  void _onVideoDetectorChanged() {
    if (_videoDetector.hasVideos) {
      if (!_castBadgeController.isAnimating) {
        _castBadgeController.repeat(reverse: true);
      }
    } else {
      _castBadgeController.stop();
      _castBadgeController.value = 0;
    }
    if (mounted) setState(() {});
  }

  void _onCastChanged() {
    if (mounted) setState(() {});
  }

  void _consumePendingUrl() {
    final pending = BrowserScreen.pendingUrl;
    if (pending == null || pending.trim().isEmpty) return;
    BrowserScreen.pendingUrl = null;
    _navigateTo(pending);
  }

  void _publishBrowserLocation() {
    final url = _addressController.text.trim();
    if (_showNewTabPage || url.isEmpty || url == 'about:blank') {
      BrowserScreen.currentLocation.value = null;
      return;
    }
    BrowserScreen.currentLocation.value = BrowserLocationState(
      url: url,
      title: _pageTitle,
    );
  }

  Future<Uint8List?> _takeScreenshot() async {
    try {
      final bytes = await _webViewController?.takeScreenshot();
      return bytes is Uint8List && bytes.isNotEmpty ? bytes : null;
    } catch (_) {
      return null;
    }
  }

  @override
  void dispose() {
    _playbackScreenshotTimer?.cancel();
    HardwareKeyboard.instance.removeHandler(_onKeyWhileFullscreen);
    _exitButtonTimer?.cancel();
    _fillNextTimer?.cancel();
    _hoverTimer?.cancel();
    _video.removeListener(_onVideoChanged);
    if (_immersive) {
      _immersive = false;
      _restoreSystemScreen();
      WidgetsBinding.instance
          .addPostFrameCallback((_) => Immersive.browser.value = false);
    }
    _video.dispose();
    _castBadgeController.dispose();
    _videoDetector.removeListener(_onVideoDetectorChanged);
    _adBlock.removeListener(_pushContentBlocking);
    _adBlock.dispose();
    _castService.removeListener(_onCastChanged);
    _castService.stopDiscovery();
    _addressController.dispose();
    _findController.dispose();
    _castService.dispose();
    _videoDetector.dispose();
    for (final sub in _webviewSubs) {
      unawaited(sub.cancel());
    }
    _webviewSubs.clear();
    unawaited(_webViewController?.dispose());
    _webViewController = null;
    if (_cursorCallbacksRegistered) {
      GlobalCursorOverlay.registerWebViewCallbacks();
    }
    if (BrowserScreen.currentLocation.value != null) {
      BrowserScreen.currentLocation.value = null;
    }
    super.dispose();
  }

  @override
  void deactivate() {
    _pauseCursor();
    super.deactivate();
  }

  /// Dispose any active WebView controllers (used during app shutdown).
  Future<void>? disposeAllWebViewControllers() async {
    try {
      final controller = _webViewController;
      if (controller != null) {
        try {
          await controller.stop();
        } catch (_) {}
        try {
          await controller.loadUrl('about:blank');
        } catch (_) {}
      }
    } catch (_) {}
  }

  @override
  bool get wantKeepAlive => true;

  // -- URL helpers --

  String _normalizeInput(String raw) {
    return BrowserScreen.buildSearchUrl(raw, engine: _searchEngine);
  }

  void _navigateTo(String urlStr) {
    final normalized = _normalizeInput(urlStr);
    if (normalized.isEmpty) return;
    setState(() {
      _showNewTabPage = false;
      _isFavourited = false;
    });
    _addressController.text = normalized;
    _publishBrowserLocation();

    if (!_webViewSupported) {
      unawaited(_openInExternal());
    } else if (_webViewController != null) {
      _webViewController!.loadUrl(normalized);
    } else {
      debugPrint('[BROWSER] controller not ready, queueing URL: $normalized');
      _pendingUrl = normalized;
    }
  }

  void _onNewTabPageNavigate(String url) => _navigateTo(url);

  // -- Favourite state helper --

  Future<void> _checkFavouriteState() async {
    final url = _addressController.text.trim();
    if (url.isEmpty) {
      if (_isFavourited) setState(() => _isFavourited = false);
      return;
    }
    final fav = await _repo.isFavourite(url);
    if (mounted && fav != _isFavourited) {
      setState(() => _isFavourited = fav);
    }
  }

  // -- WebView callbacks --

  /// Creates the platform WebView adapter and wires its event streams.
  /// Replaces the previous `InAppWebView` callback registrations; both the
  /// Android (`flutter_inappwebview`) and Windows (`webview_windows`)
  /// backends surface the same events through the neutral adapter.
  void _createWebviewAdapter() {
    if (_webViewController != null) return;
    final adapter = BrowserWebviewFactory.create(
      findInteractionController: _findInteractionController,
      hooks: BrowserWebViewHooks()
        ..shouldAllowNavigation = _shouldAllowNavigation
        ..shouldBlockResource = _shouldBlockResource
        ..userScriptsFor = _userScriptsFor,
    );
    if (adapter == null) return;
    _webViewController = adapter;
    _webviewSubs.addAll([
      adapter.pageEvents.listen(_onPageEvent),
      adapter.progressEvents.listen((progress) {
        if (mounted) setState(() => _progress = progress);
      }),
      adapter.jsMessages.listen(_onJsMessage),
      adapter.urlEvents.listen(_onUrlChanged),
      adapter.titleEvents.listen(_onTitleChanged),
      adapter.consoleEvents.listen((message) {
        if (kDebugMode) debugPrint('WebView Console: $message');
      }),
      adapter.errorEvents.listen(_onErrorEvent),
      adapter.historyEvents.listen((state) {
        if (mounted) {
          setState(() {
            _canGoBack = state.canGoBack;
            _canGoForward = state.canGoForward;
          });
        }
      }),
      adapter.scrollEvents.listen((y) {
        // Keep video detection alive while the user scrolls (old
        // onScrollChanged behaviour).
        unawaited(_webViewController
            ?.evaluateJs(withJsBridge(VideoDetectorService.injectionJs)));
      }),
      if (adapter case final SiteFullscreenSupport site)
        site.fullscreenEvents.listen(_onSiteFullscreen),
    ]);

    _pushContentBlocking();

    Future.delayed(const Duration(milliseconds: 300), () {
      if (!mounted) return;
      _inputChannel('registerWebView');
    });

    unawaited(adapter.applySettings(
        desktopMode: _desktopMode,
        incognito: _tabManager.activeTab?.isIncognito ?? false));

    // Load any URL that was requested before the controller was ready.
    final urlToLoad = _pendingUrl;
    _pendingUrl = null;
    if (urlToLoad != null && urlToLoad.isNotEmpty) {
      unawaited(adapter.loadUrl(urlToLoad));
    }
  }

  void _onPageEvent(BrowserPageEvent event) {
    if (event.isStart) {
      _onLoadStart(event.url);
    } else {
      _onLoadStop(event.url);
    }
  }

  Future<void> _onJsMessage(BrowserJsMessage message) async {
    switch (message.handler) {
      case 'InputFocusChannel':
        final msg = message.payload;
        if (msg == '__blur__') {
          if (_typingOverlayVisible) return;
          _resumeCursor();
        } else {
          _pauseCursor();
          // The typing box is the remote's way to type: only for a field
          // the cursor's OK chose (on a TV every click is). A field clicked
          // with the mouse or tapped on a touchscreen takes the keyboard
          // itself, as in any browser.
          final tap = _cursorTapAt;
          if (tap != null &&
              DateTime.now().difference(tap) < const Duration(seconds: 1)) {
            _cursorTapAt = null;
            _handleInputFocusMessage(msg);
          }
        }
      case 'remoteKey':
        // "ArrowUp:down", "Enter:down", ...: a remote key the page handed
        // over (Windows; see BrowserWindowsWebViewAdapter).
        final parts = message.payload.split(':');
        final key = switch (parts.first) {
          'ArrowLeft' => LogicalKeyboardKey.arrowLeft,
          'ArrowRight' => LogicalKeyboardKey.arrowRight,
          'ArrowUp' => LogicalKeyboardKey.arrowUp,
          'ArrowDown' => LogicalKeyboardKey.arrowDown,
          'PageUp' => LogicalKeyboardKey.pageUp,
          'PageDown' => LogicalKeyboardKey.pageDown,
          'Enter' => LogicalKeyboardKey.enter,
          _ => null,
        };
        if (key != null) {
          GlobalCursorOverlay.handleRemoteKey(key,
              isDown: parts.length < 2 || parts[1] != 'up');
          // The page reports Enter once, as it goes down.
          if (key == LogicalKeyboardKey.enter) {
            GlobalCursorOverlay.handleRemoteKey(key, isDown: false);
          }
        } else if (parts.first == 'F11') {
          _togglePageFullscreen();
        } else if (parts.first == 'Escape') {
          _leaveFullscreen();
        } else if (parts.first == 'Space') {
          _video.toggle();
        }
      case webVideoHandler:
        _onVideoMessage(message.payload);
      case 'onVideoFound':
        if (message.payload.isNotEmpty) {
          _videoDetector.handleJsCallback(message.payload);
        }
      case 'onVideoPlayback':
        await _handleVideoPlaybackEvent(message.payload);
      case 'onCreateWindow':
        // Open new-window requests in the same WebView.
        if (message.payload.isNotEmpty) {
          _navigateTo(message.payload);
        }
      case extensionStorageHandler:
        ExtensionHosts.contentScripts?.handleStorageMessage(message.payload);
      case 'onDownloadStart':
        final url = message.payload;
        if (url.isNotEmpty) {
          try {
            await launchUrl(Uri.parse(url),
                mode: LaunchMode.externalApplication);
          } catch (_) {}
        }
      default:
        break;
    }
  }

  Future<void> _handleVideoPlaybackEvent(String event) async {
    try {
      final actualEvent = event.isEmpty ? 'play' : event;
      // Start/stop a throttled periodic screenshot while video plays.
      if (actualEvent == 'play') {
        // Only start background periodic captures when the tab switcher
        // is visible to avoid continuous disk writes.
        if (_isTabSwitcherVisible) {
          if (_playbackScreenshotTimer == null ||
              !_playbackScreenshotTimer!.isActive) {
            _playbackScreenshotTimer = Timer.periodic(
              const Duration(seconds: 2),
              (t) async {
                final activeTab = _tabManager.activeTab;
                if (activeTab == null || _webViewController == null) {
                  t.cancel();
                  return;
                }
                try {
                  final bytes = await _takeScreenshot();
                  if (bytes != null) {
                    await _tabManager.setScreenshot(activeTab.id, bytes);
                  }
                } catch (e) {
                  debugPrint(
                      '[BROWSER] periodic playback screenshot failed: $e');
                }
              },
            );
          }
        }
      } else if (actualEvent == 'pause' || actualEvent == 'ended') {
        _playbackScreenshotTimer?.cancel();
        _playbackScreenshotTimer = null;
      }
    } catch (_) {}
  }

  void _onLoadStart(String urlStr) {
    // Stop any ongoing playback screenshot timer when navigating.
    _playbackScreenshotTimer?.cancel();
    _playbackScreenshotTimer = null;
    debugPrint('[BROWSER] onLoadStart - $urlStr');
    _videoDetector.clearForPage();
    // Ignore about:blank navigations caused by WebView initialisation.
    if (urlStr == 'about:blank') return;
    _onVideoPageLeft(urlStr);
    setState(() {
      _isLoading = true;
      _addressController.text = urlStr;
      _isSecure = urlStr.startsWith('https://');
      _isFavourited = false;
      _pageTitle = '';
    });
    _publishBrowserLocation();
    final activeTab = _tabManager.activeTab;
    if (activeTab != null) {
      _tabManager.updateTab(activeTab.id, url: urlStr, isLoading: true);
    }
  }

  void _onLoadStop(String urlStr) async {
    debugPrint('[BROWSER] onLoadStop - $urlStr');
    // Ignore about:blank completions.
    if (urlStr == 'about:blank') return;
    if (mounted) {
      setState(() {
        _addressController.text = urlStr;
      });
    } else {
      _addressController.text = urlStr;
    }
    _publishBrowserLocation();

    final title = await _webViewController?.getTitle() ?? '';
    _canGoBack = await _webViewController?.canGoBack() ?? false;
    _canGoForward = await _webViewController?.canGoForward() ?? false;

    setState(() {
      _isLoading = false;
      _pageTitle = title;
    });
    _publishBrowserLocation();

    final activeTab = _tabManager.activeTab;
    if (activeTab != null) {
      _tabManager.updateTab(activeTab.id,
          url: urlStr, title: title, isLoading: false);
    }

    if (_immersive) _video.send('keys', 1);

    // Check favourite state.
    unawaited(_checkFavouriteState());

    // Record in history (unless incognito).
    if (!(_tabManager.activeTab?.isIncognito ?? false) && urlStr.isNotEmpty) {
      final domain = Uri.tryParse(urlStr)?.host ?? '';
      final faviconUrl = domain.isNotEmpty
          ? 'https://www.google.com/s2/favicons?sz=64&domain_url=$domain'
          : null;
      unawaited(_repo.addHistory(urlStr, title, faviconUrl));
      unawaited(_repo.upsertRecentSite(urlStr, title, faviconUrl));
    }

    // Inject video detection JS.
    unawaited(_webViewController
        ?.evaluateJs(withJsBridge(VideoDetectorService.injectionJs)));

    // Inject input focus listeners so we can pause the cursor when an input
    // gains focus and surface a native text field for TV remote typing.
    try {
      await _injectInputFocusListeners();
    } catch (_) {}

    // Inject popup blocker when ad-block is on.
    if (_adBlock.adBlockEnabled) {
      unawaited(_webViewController
          ?.evaluateJs(withJsBridge(VideoDetectorService.popupBlockerJs)));
    }

    // Attach playback event listeners so the page can notify us when a
    // video starts playing. The injected handler calls `onVideoPlayback`
    // which we handle above to update the tab preview.
    try {
      unawaited(_webViewController?.evaluateJs(withJsBridge(r"""
      (function(){
        try {
          if (window.__flutter_playback_injected) return; window.__flutter_playback_injected = true;
          function notify(e) {
            try { window.__bbCall('onVideoPlayback', e.type); } catch(ex){}
          }
          function attach(v){ try { if (!v.__flutter_playback_attached){ v.addEventListener('play', notify); v.addEventListener('pause', notify); v.addEventListener('ended', notify); v.__flutter_playback_attached = true; } } catch(ex){} }
          document.querySelectorAll('video').forEach(function(v){ attach(v); });
          new MutationObserver(function(){ document.querySelectorAll('video').forEach(function(v){ attach(v); }); }).observe(document.body||document.documentElement, {childList:true, subtree:true});
        } catch(e){}
      })();
      """)));
    } catch (_) {}

    // Try to capture a screenshot of the page for the tab preview. Not all
    // platforms/plugins implement this; guard against missing APIs.
    try {
      final activeTab2 = _tabManager.activeTab;
      if (activeTab2 != null) {
        try {
          final bytes = await _takeScreenshot();
          if (bytes != null) {
            await _tabManager.setScreenshot(activeTab2.id, bytes);
          }
        } catch (e) {
          debugPrint('[BROWSER] takeScreenshot not available: $e');
        }
      }
    } catch (_) {}
  }

  void _onUrlChanged(String urlStr) {
    if (urlStr.isEmpty || urlStr == 'about:blank') return;
    setState(() {
      _addressController.text = urlStr;
      _isSecure = urlStr.startsWith('https://');
    });
    final activeTab = _tabManager.activeTab;
    if (activeTab != null) {
      _tabManager.updateTab(activeTab.id, url: urlStr);
    }
    _checkFavouriteState();
    unawaited(_refreshHistoryState());
  }

  /// Sites that change page without loading one add to the history too, and
  /// Back and the arrows did not know.
  Future<void> _refreshHistoryState() async {
    final controller = _webViewController;
    if (controller == null) return;
    final back = await controller.canGoBack();
    final forward = await controller.canGoForward();
    if (!mounted || (back == _canGoBack && forward == _canGoForward)) return;
    setState(() {
      _canGoBack = back;
      _canGoForward = forward;
    });
  }

  /// Keeps the title up to date on sites that change page without loading
  /// a new one: on YouTube it stayed "YouTube" from video to video, and
  /// that is what downloads were named after (issue #45, fix 9).
  void _onTitleChanged(String title) {
    if (!mounted || title == _pageTitle) return;
    setState(() => _pageTitle = title);
    final activeTab = _tabManager.activeTab;
    if (activeTab != null) {
      _tabManager.updateTab(activeTab.id, title: title);
    }
  }

  void _onErrorEvent(BrowserErrorEvent event) {
    debugPrint(
        '[BROWSER] onReceivedError - ${event.url} | ${event.description}');
    if (event.isMainFrame) {
      setState(() => _isLoading = false);
    }
  }

  /// Returns false to cancel external-protocol navigations
  /// (tel:, mailto:, etc.).
  Future<bool> _shouldAllowNavigation(String url) async {
    // Clicking a .user.js link should offer to install it, the way a
    // userscript manager does, instead of dumping JavaScript on screen.
    if (_looksLikeUserScriptUrl(url)) {
      unawaited(_offerUserScriptInstall(url));
      return false;
    }
    // intent: URLs used to be launched externally with no prompt, which is
    // how a search result could silently throw the user into the YouTube app
    // (issue #7). Anything expressible as a web page stays in the browser.
    if (url.startsWith('intent:')) {
      final resolution = resolveIntentUrl(url);
      if (resolution.canOpenInBrowser) {
        unawaited(_webViewController?.loadUrl(resolution.webUrl!) ??
            Future<void>.value());
        return false;
      }
      unawaited(_confirmExternalApp(url, package: resolution.package));
      return false;
    }
    // Phone numbers, email addresses and store links are unambiguous and the
    // user tapped them on purpose, so they open straight away.
    if (url.startsWith('tel:') ||
        url.startsWith('mailto:') ||
        url.startsWith('market:')) {
      unawaited(_launchExternal(url));
      return false;
    }
    return true;
  }

  Future<void> _launchExternal(String url) async {
    try {
      await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    } catch (e) {
      debugPrint('external app launch failed: $e');
    }
  }

  /// Asks before handing a link to another app. Never launches on its own.
  Future<void> _confirmExternalApp(String url, {String? package}) async {
    if (!mounted) return;
    final target =
        package ?? Uri.tryParse(url)?.scheme ?? context.l10n.anotherApp;
    final open = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(context.l10n.openAnotherApp),
        content: Text(context.l10n.linkOpensOutsideBrowser(target)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(context.l10n.stayHere),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(context.l10n.actionOpen),
          ),
        ],
      ),
    );
    if (open != true) return;
    try {
      await launchUrl(Uri.parse(url), mode: LaunchMode.externalApplication);
    } catch (e) {
      debugPrint('external app launch failed: $e');
    }
  }

  /// Hands the webview the ad blocker's current lists, or none when it is
  /// off.
  void _pushContentBlocking() {
    unawaited(_webViewController?.setContentBlocking(_adBlock.contentBlocking));
  }

  /// Userscripts to run on [url]. Document-start scripts go in before the
  /// page's own code; everything else waits for the DOM. The ad blocker's
  /// hiding for the site goes with both and runs once.
  List<String> _userScriptsFor(String url, {required bool atDocumentStart}) => [
        if (_adBlock.siteHideScript(url) case final hide?) hide,
        ..._userScripts.injectionsFor(
          url,
          runAt: atDocumentStart
              ? UserScriptRunAt.documentStart
              : UserScriptRunAt.documentEnd,
        ),
        // Extensions where the engine cannot host them run their page
        // scripts this way (Android, TV, iOS, macOS, Linux).
        ...?ExtensionHosts.contentScripts
            ?.injectionsFor(url, atDocumentStart: atDocumentStart),
      ];

  static bool _looksLikeUserScriptUrl(String url) {
    final withoutQuery = url.split('?').first.split('#').first.toLowerCase();
    return withoutQuery.endsWith('.user.js');
  }

  Future<void> _offerUserScriptInstall(String url) async {
    if (!mounted) return;
    final install = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(context.l10n.installUserscript),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(url, style: Theme.of(ctx).textTheme.bodySmall),
            const SizedBox(height: 12),
            Text(
              context.l10n.userscriptsRunFullAccessPages,
            ),
          ],
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: Text(context.l10n.actionCancel)),
          FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(context.l10n.install)),
        ],
      ),
    );
    if (install != true || !mounted) return;

    final error = await _userScripts.installFromUrl(url);
    if (!mounted) return;
    Snack.show(context, error ?? context.l10n.userscriptInstalled,
        level: error == null ? SnackLevel.success : SnackLevel.error);
  }

  /// Tells the Android TV input bridge [method]. Other platforms have no
  /// such channel: the call fails there, and the failure, not awaited,
  /// escaped the try around it as an unhandled error.
  void _inputChannel(String method) {
    unawaited(_webviewInputChannel
        .invokeMethod<void>(method)
        .then<void>((_) {}, onError: (Object _) {}));
  }

  bool _shouldBlockResource(String url) {
    // YouTube's and Google's own pages are left alone (FilterSet.exemptPages).
    if (_adBlock.shouldBlock(url, pageUrl: _addressController.text)) {
      return true;
    }

    // Video detection via network sniffing.
    if (VideoDetectorService.isVideoUrl(url)) {
      _videoDetector.notifyVideoFound(url);
    }

    return false;
  }

  // ---------------- WebView input / cursor helpers ----------------

  Future<void> _injectInputFocusListeners() async {
    await _webViewController?.evaluateJs(withJsBridge("""
      if (!window.__cursorListenersInjected) {
        window.__cursorListenersInjected = true;
        // Only a field the user chose: focused right after a press (mouse,
        // touch, the remote's OK) or Tab. A page focusing its own search box
        // as it loads, or again after a search, is not reported: that would
        // open the typing box on its own, and on Windows take the arrow keys
        // from the remote cursor.
        window.__lastUserGestureAt = 0;
        var markGesture = function() { window.__lastUserGestureAt = Date.now(); };
        document.addEventListener('pointerdown', markGesture, true);
        document.addEventListener('mousedown', markGesture, true);
        document.addEventListener('touchstart', markGesture, true);
        document.addEventListener('keydown', function(e) {
          if (e.key === 'Tab') markGesture();
        }, true);
        document.addEventListener('focusin', function(e) {
          try {
            if (Date.now() - window.__lastUserGestureAt > 600) return;
            var tag = e.target && e.target.tagName ? e.target.tagName.toLowerCase() : '';
            var kind = 'input';
            if (tag === 'input' || tag === 'textarea' || (e.target && e.target.isContentEditable)) {
              if (tag === 'textarea') {
                kind = 'textarea';
              } else if (e.target && e.target.isContentEditable) {
                kind = 'contenteditable';
              }
              window.__flutterFocusedInput = e.target;
              window.__flutterFocusedInputKind = kind;
              var val = tag === 'textarea'
                ? (e.target.value || '')
                : (e.target.isContentEditable ? (e.target.innerText || '') : (e.target.value || ''));
              window.__bbCall('InputFocusChannel', JSON.stringify({ value: val, kind: kind }));
            }
        } catch(ex){}
      });
      document.addEventListener('focusout', function(e) {
        try {
          window.__bbCall('InputFocusChannel', '__blur__');
        } catch(ex){}
      });
      }
    """));
  }

  // The cursor belongs to GlobalCursorOverlay and is always on; it stands
  // aside by itself while a text field has focus. Pausing is therefore a
  // no-op, and resuming only closes the keyboard.
  void _pauseCursor() {}

  void _resumeCursor() {
    if (!mounted || _webViewController == null) return;
    _inputChannel('dismissIME');
  }

  /// Hands the page the cursor's clicks and scrolling while the browser tab
  /// is the one on screen. The tab stays built (in an IndexedStack) when
  /// another tab is open, and must not take the cursor's scrolling from that
  /// tab's own lists.
  void _syncCursorCallbacks() {
    final shown = widget.isActive;
    if (shown == _cursorCallbacksRegistered) return;
    _cursorCallbacksRegistered = shown;
    if (shown) {
      GlobalCursorOverlay.registerWebViewCallbacks(
        onTap: _injectTap,
        onScroll: _injectScroll,
        onMove: _onCursorMove,
        onKey: _onCursorKey,
      );
    } else {
      GlobalCursorOverlay.registerWebViewCallbacks();
    }
  }

  Future<void> _injectTap(Offset position) async {
    if (!_pageUnderCursor) return;
    final point = _pagePoint(position);
    if (point == null) return;
    _cursorTapAt = DateTime.now();
    if (_webViewController case final NativeTapSupport native) {
      try {
        if (await native.tapAt(point)) return;
      } catch (e) {
        debugPrint('tapAt failed: $e');
      }
    }
    try {
      await _webViewController?.evaluateJs(withJsBridge("""
        (function() {
          var x = ${point.dx};
          var y = ${point.dy};
          var el = document.elementFromPoint(x, y);
          if (!el) return;
          // Walk up to find the nearest clickable ancestor
          var target = el;
          while (target && target !== document.body) {
            var tag = target.tagName.toLowerCase();
            if (tag === 'a' || tag === 'button' || tag === 'input' ||
                tag === 'select' || tag === 'textarea' ||
                target.onclick || target.getAttribute('role') === 'button' ||
                target.getAttribute('tabindex') != null) {
              break;
            }
            target = target.parentElement;
          }
          if (!target || target === document.body) target = el;
          // The full pointer sequence, where the cursor is (the middle of a
          // large element, a video or a map, is somewhere else entirely).
          ['pointerdown','mousedown','pointerup','mouseup','click'].forEach(function(type) {
            var Ev = type.indexOf('pointer') === 0 && window.PointerEvent
              ? PointerEvent : MouseEvent;
            target.dispatchEvent(new Ev(type, {
              bubbles: true, cancelable: true, view: window,
              clientX: x, clientY: y, pointerType: 'mouse', isPrimary: true
            }));
          });
          // Special handling for inputs
          var tag = target.tagName.toLowerCase();
          if (tag === 'input' || tag === 'textarea' || target.isContentEditable) {
            var kind = target.isContentEditable ? 'contenteditable' : (tag === 'textarea' ? 'textarea' : 'input');
            window.__flutterFocusedInput = target;
            window.__flutterFocusedInputKind = kind;
            var value = tag === 'textarea'
              ? (target.value || '')
              : (target.isContentEditable ? (target.innerText || '') : (target.value || ''));
            window.__bbCall('InputFocusChannel', JSON.stringify({ value: value, kind: kind }));
          }
        })();
      """));
    } catch (e) {
      debugPrint('injectTap failed: $e');
    }
  }

  /// Whether the cursor is over the page: not the new-tab page, and not
  /// under a dialog or sheet opened from here.
  bool get _pageUnderCursor =>
      mounted &&
      !_showNewTabPage &&
      _webViewController != null &&
      (ModalRoute.of(context)?.isCurrent ?? true);

  Future<bool> _injectScroll(double deltaY, Offset cursorPosition) async {
    if (!_pageUnderCursor) return false;
    // Not the page behind a video that fills the screen.
    if (_video.fillsScreen) return true;
    // At the cursor's place in the page (the window's point would be off by
    // the toolbar above the page); the page itself when it is off the page.
    final point = _pagePoint(cursorPosition) ?? Offset.zero;
    await _scroller.scroll(deltaY, point);
    return true;
  }

  // ---------------- The page's video, full screen ----------------

  CursorKeyUse _onCursorKey(CursorKey key,
      {required bool isDown,
      required bool cursorVisible,
      required Offset position}) {
    // The end of a press goes with its start, even if a dialog opened.
    if (isDown && !_pageUnderCursor) return CursorKeyUse.pass;
    return _video.handleKey(key,
        isDown: isDown,
        cursorVisible: cursorVisible,
        onVideo: _video.covers(_pagePoint(position)));
  }

  /// The cursor as a mouse over the page, so a player shows its controls.
  void _onCursorMove(Offset position) {
    if (_immersive && !_video.fillsScreen && position.dy < 60) {
      _showExitButton();
    }
    if (!_pageUnderCursor) return;
    _hoverPoint = _pagePoint(position);
    if (_hoverPoint == null || _hoverTimer != null) return;
    _hoverTimer = Timer(const Duration(milliseconds: 60), () {
      _hoverTimer = null;
      final point = _hoverPoint;
      if (point == null || !mounted) return;
      if (_webViewController case final NativeHoverSupport native) {
        native.hoverAt(point).catchError(
            (Object e) => debugPrint('[BROWSER] hover failed: $e'));
      }
    });
  }

  void _onVideoMessage(String payload) {
    final wasSiteFullscreen = _video.siteFullscreen;
    final wasFilled = _video.filled;
    final event = _video.handleMessage(payload);
    if (event == 'blocked') {
      // The browser plays this one only after a real click.
      final rect = _video.state?.rect;
      if (_webViewController case final NativeTapSupport native
          when rect != null && _pageUnderCursor) {
        unawaited(native.tapAt(rect.center).then((_) {},
            onError: (Object e) => debugPrint('[BROWSER] play click: $e')));
      }
      return;
    }
    if (_webViewController is! SiteFullscreenSupport &&
        _video.siteFullscreen != wasSiteFullscreen) {
      unawaited(_onSiteFullscreen(_video.siteFullscreen));
    }
    if (_video.filled && !wasFilled) _video.showHud(hint: true);
    if (_fillNextVideo && _video.state != null && !_video.siteFullscreen) {
      _fillNextVideo = false;
      _fillNextTimer?.cancel();
      _video.send('fill', 1);
      _video.send('keys', 1);
    }
  }

  void _onVideoChanged() {
    _tellAndroidAboutVideo();
    final has = _video.state != null;
    if (has == _hadVideo || !mounted) return;
    setState(() => _hadVideo = has);
  }

  /// Which media keys are the page's, and that the screen stays on.
  void _tellAndroidAboutVideo() {
    if (kIsWeb || !Platform.isAndroid) return;
    final now = (
      mediaKeys: widget.isActive && !_showNewTabPage && _video.wantsMediaKeys,
      playing: widget.isActive && (_video.state?.playing ?? false),
    );
    if (now == _toldAndroid) return;
    _toldAndroid = now;
    unawaited(_webviewInputChannel.invokeMethod<void>('setWebVideo', {
      'mediaKeys': now.mediaKeys,
      'playing': now.playing,
    }).then<void>((_) {}, onError: (Object _) {}));
  }

  /// The site went to its own full screen, or left it.
  Future<void> _onSiteFullscreen(bool on) async {
    if (!kIsWeb && Platform.isAndroid) {
      var moved = false;
      try {
        moved = await _webviewInputChannel.invokeMethod<bool>(
                on ? 'enterWebFullscreen' : 'exitWebFullscreen') ??
            false;
      } catch (e) {
        debugPrint('[BROWSER] full screen: $e');
      }
      if (!mounted) return;
      if (!_isTv) {
        // The site's full screen covers the app here, and takes the touches.
        if (on) {
          _turnToLandscape();
        } else if (!_immersive) {
          _restoreOrientation();
        }
        return;
      }
      if (on && !moved) return;
    } else if (!kIsWeb && (Platform.isIOS || Platform.isMacOS)) {
      return; // The system shows it in a window of its own.
    }
    if (on) {
      _video.send('fill', 0);
      _enterFullscreen(forVideo: true);
      _video.showHud(hint: true);
    } else {
      _videoFullscreenLeftAt = DateTime.now();
      if (_immersiveForVideo && !_video.filled && !_fillNextVideo) {
        _leaveImmersive();
      }
    }
  }

  void _toggleVideoFullscreen() {
    if (_video.siteFullscreen || _video.filled || _immersiveForVideo) {
      _leaveFullscreen();
      return;
    }
    if (_video.state == null) return;
    _video.send('fill', 1);
    _enterFullscreen(forVideo: true);
  }

  bool _togglePageFullscreen() {
    if (!mounted || !widget.isActive) return false;
    if (_leaveFullscreen()) return true;
    if (_showNewTabPage || _webViewController == null) return false;
    _enterFullscreen(forVideo: false);
    return true;
  }

  void _enterFullscreen({required bool forVideo}) {
    if (!mounted) return;
    if (!_immersive) {
      setState(() {
        _immersive = true;
        _immersiveForVideo = forVideo;
      });
      _cursorBefore = GlobalCursorOverlay.position;
      Immersive.browser.value = true;
      GlobalCursorOverlay.hideDelay = const Duration(seconds: 4);
      if (!kIsWeb) {
        if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
          unawaited(_windowFullscreen(true));
        } else {
          unawaited(SystemChrome.setEnabledSystemUIMode(
              SystemUiMode.immersiveSticky));
        }
      }
    }
    if (forVideo) _turnToLandscape();
    _video.send('keys', 1);
    // On a TV the bar with the video's keys says how to leave.
    if (!(forVideo && _isTv)) _showExitButton();
  }

  /// One step out of full screen. False when nothing was full screen.
  bool _leaveFullscreen() {
    _fillNextVideo = false;
    _fillNextTimer?.cancel();
    if (_video.siteFullscreen) {
      final asked = _leaveAskedAt;
      _leaveAskedAt = DateTime.now();
      _videoFullscreenLeftAt = null;
      _video.send('leaveFullscreen');
      // A page that did not listen the first time is left all the same.
      if (asked == null ||
          DateTime.now().difference(asked) > const Duration(seconds: 4)) {
        return true;
      }
      _inputChannel('exitWebFullscreen');
      _video.reset();
    }
    if (!_immersive) return false;
    _leaveImmersive();
    return true;
  }

  void _leaveImmersive() {
    if (!_immersive) return;
    _immersive = false;
    _immersiveForVideo = false;
    _exitButtonShown = false;
    _exitButtonTimer?.cancel();
    if (_cursorBefore case final before?) GlobalCursorOverlay.moveTo(before);
    _cursorBefore = null;
    _video.send('fill', 0);
    _video.send('keys', 0);
    _video.hideHud();
    Immersive.browser.value = false;
    _restoreSystemScreen();
    if (mounted) setState(() {});
  }

  void _restoreSystemScreen() {
    GlobalCursorOverlay.hideDelay = GlobalCursorOverlay.defaultHideDelay;
    if (kIsWeb) return;
    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      unawaited(_windowFullscreen(false));
      return;
    }
    unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    _restoreOrientation();
  }

  /// The window along with the page; a window that was full screen already
  /// stays so.
  Future<void> _windowFullscreen(bool on) async {
    try {
      if (on) {
        if (await windowManager.isFullScreen()) return;
        _windowFullscreenIsOurs = true;
        await toggleDesktopFullScreen();
        // Left again before the window got there.
        if (!_immersive) await _windowFullscreen(false);
      } else if (_windowFullscreenIsOurs) {
        if (!await windowManager.isFullScreen()) return;
        _windowFullscreenIsOurs = false;
        await toggleDesktopFullScreen();
      }
    } catch (e) {
      debugPrint('[BROWSER] window full screen: $e');
    }
  }

  /// A wide video on an upright phone.
  void _turnToLandscape() {
    if (kIsWeb || _isTv || !(Platform.isAndroid || Platform.isIOS)) return;
    if (!(_video.state?.isLandscape ?? false)) return;
    _landscapeIsOurs = true;
    unawaited(SystemChrome.setPreferredOrientations([
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]));
  }

  void _restoreOrientation() {
    if (!_landscapeIsOurs) return;
    _landscapeIsOurs = false;
    unawaited(SystemChrome.setPreferredOrientations(DeviceOrientation.values));
  }

  /// A new page starts. When its predecessor's video filled the screen (the
  /// next episode, on most sites), so will this one's.
  void _onVideoPageLeft(String url) {
    final left = _videoFullscreenLeftAt;
    _videoFullscreenLeftAt = null;
    final justLeft = left != null &&
        DateTime.now().difference(left) < const Duration(milliseconds: 1500);
    final filled = _immersiveForVideo || justLeft;
    final sameSite =
        Uri.tryParse(url)?.host == Uri.tryParse(_addressController.text)?.host;
    _video.reset();
    if (!filled || (_isTv && !widget.isActive)) return;
    if (!sameSite) {
      _leaveImmersive();
      return;
    }
    _fillNextVideo = true;
    _fillNextTimer?.cancel();
    _fillNextTimer = Timer(const Duration(seconds: 20), () {
      // No video here after all: a page with its bars, as usual.
      if (_fillNextVideo) _leaveFullscreen();
    });
    if (!_immersive) _enterFullscreen(forVideo: true);
  }

  void _showExitButton() {
    if (!_immersive || !mounted) return;
    _exitButtonTimer?.cancel();
    _exitButtonTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _exitButtonShown = false);
    });
    if (!_exitButtonShown) setState(() => _exitButtonShown = true);
  }

  /// Esc and Space while the app has the keyboard; while the page has it,
  /// they come through [_onJsMessage].
  bool _onKeyWhileFullscreen(KeyEvent event) {
    if (!_immersive || event is! KeyDownEvent || !_pageUnderCursor) {
      return false;
    }
    if (event.logicalKey == LogicalKeyboardKey.escape) {
      return _leaveFullscreen();
    }
    if (event.logicalKey == LogicalKeyboardKey.space && _video.fillsScreen) {
      _video.toggle();
      return true;
    }
    return false;
  }

  bool _handleBack() {
    if (!mounted) return false;
    if (_leaveFullscreen()) return true;
    if (_showFindBar) {
      _closeFindInPage();
      return true;
    }
    if (_showNewTabPage || !_canGoBack) return false;
    _goBack();
    return true;
  }

  Widget _buildExitButton() {
    final desktop = !kIsWeb &&
        (Platform.isWindows || Platform.isLinux || Platform.isMacOS);
    return Align(
      alignment: Alignment.topRight,
      child: SafeArea(
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Tooltip(
            message: desktop ? context.l10n.leaveFullScreenHint : '',
            child: FilledButton.tonalIcon(
              onPressed: _leaveFullscreen,
              icon: const Icon(Icons.fullscreen_exit_rounded),
              label: Text(context.l10n.exitFullscreen),
            ),
          ),
        ),
      ),
    );
  }

  Future<void> _injectTextAndSubmit(String value) async {
    final escaped = value.replaceAll('\\', '\\\\').replaceAll("'", "\\'");
    try {
      await _webViewController?.evaluateJs(withJsBridge("""
        (function(){
          var el = window.__flutterFocusedInput || document.activeElement;
          if (!el) return;
          try {
            var value = '$escaped';
            var tag = el.tagName ? el.tagName.toLowerCase() : '';
            if (el.isContentEditable) {
              el.textContent = value;
              el.dispatchEvent(new InputEvent('input', {bubbles: true, inputType: 'insertText', data: value}));
            } else if (tag === 'textarea') {
              var nativeTextAreaSetter = Object.getOwnPropertyDescriptor(window.HTMLTextAreaElement.prototype, 'value')?.set;
              if (nativeTextAreaSetter) {
                nativeTextAreaSetter.call(el, value);
              } else {
                el.value = value;
              }
              el.dispatchEvent(new Event('input', {bubbles: true}));
              el.dispatchEvent(new Event('change', {bubbles: true}));
            } else if (tag === 'input') {
              var nativeInputSetter = Object.getOwnPropertyDescriptor(window.HTMLInputElement.prototype, 'value')?.set;
              if (nativeInputSetter) {
                nativeInputSetter.call(el, value);
              } else {
                el.value = value;
              }
              el.dispatchEvent(new Event('input', {bubbles: true}));
              el.dispatchEvent(new Event('change', {bubbles: true}));
            } else {
              el.value = value;
            }

            ['keydown','keypress','keyup'].forEach(function(type) {
              try {
                var ev = new KeyboardEvent(type, {
                  key: 'Enter',
                  code: 'Enter',
                  keyCode: 13,
                  which: 13,
                  bubbles: true,
                  cancelable: true,
                });
                el.dispatchEvent(ev);
              } catch(_) {}
            });

            var form = (el.form && typeof el.form === 'object') ? el.form : (el.closest ? el.closest('form') : null);
            if (form) {
              if (typeof form.requestSubmit === 'function') {
                form.requestSubmit();
              } else {
                var submitEvent = new Event('submit', {bubbles: true, cancelable: true});
                var notCancelled = form.dispatchEvent(submitEvent);
                if (notCancelled && typeof form.submit === 'function') {
                  form.submit();
                }
              }
            }

            el.blur();
            window.__flutterFocusedInput = null;
            window.__flutterFocusedInputKind = null;
          } catch(e){}
        })();
      """));
    } catch (e) {
      debugPrint('injectTextAndSubmit failed: $e');
    }
  }

  Future<void> _blurWebViewInput() async {
    try {
      await _webViewController?.evaluateJs(
          'if (document.activeElement) document.activeElement.blur();');
    } catch (_) {}
  }

  void _handleInputFocusMessage(String message) {
    String currentValue = message;
    var kind = _FocusedElementKind.input;
    try {
      final decoded = jsonDecode(message);
      if (decoded is Map) {
        currentValue = decoded['value']?.toString() ?? '';
        final kindValue = decoded['kind']?.toString() ?? 'input';
        kind = switch (kindValue) {
          'textarea' => _FocusedElementKind.textarea,
          'contenteditable' => _FocusedElementKind.contentEditable,
          _ => _FocusedElementKind.input,
        };
      }
    } catch (_) {}
    _showTextInputOverlay(currentValue: currentValue, kind: kind);
  }

  void _showTextInputOverlay({
    String currentValue = '',
    _FocusedElementKind kind = _FocusedElementKind.input,
  }) {
    if (_typingOverlayVisible) return;
    _typingOverlayVisible = true;
    showDialog(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        Future<void> submitInput(String value) async {
          await _injectTextAndSubmit(value);
          try {
            await _webviewInputChannel.invokeMethod('dismissIME');
          } catch (_) {}
          _typingOverlayVisible = false;
          if (dialogContext.mounted) Navigator.of(dialogContext).pop();
          _resumeCursor();
        }

        Future<void> cancel() async {
          await _blurWebViewInput();
          try {
            await _webviewInputChannel.invokeMethod('dismissIME');
          } catch (_) {}
          _typingOverlayVisible = false;
          if (dialogContext.mounted) Navigator.of(dialogContext).pop();
          _resumeCursor();
        }

        return _TypingDialog(
          initialValue: currentValue,
          onSubmit: submitInput,
          onCancel: cancel,
        );
      },
    );
  }

  // -- Actions --

  void _goBack() async {
    if (_webViewController != null && await _webViewController!.canGoBack()) {
      unawaited(_webViewController!.goBack());
    }
  }

  void _goForward() async {
    if (_webViewController != null &&
        await _webViewController!.canGoForward()) {
      unawaited(_webViewController!.goForward());
    }
  }

  void _reload() {
    if (_showNewTabPage) {
      // Refresh quick access / history tiles on the new-tab page.
      _repo.refresh();
      return;
    }
    final currentUrl = _addressController.text.trim();
    if (_isLoading) {
      _webViewController?.stop();
      setState(() => _isLoading = false);
    } else if (currentUrl.isNotEmpty && currentUrl != 'about:blank') {
      final ctrl = _webViewController;
      if (ctrl == null) return;
      // A real reload; fall back to re-loading the URL if the platform
      // controller can't reload yet.
      ctrl.reload().catchError((_) => ctrl.loadUrl(currentUrl));
    }
  }

  void _openCastSheet() {
    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (_) => CastPickerSheet(
        detectedUrls: _videoDetector.detectedUrls,
        castService: _castService,
        onCast: (device, url) {
          _castService.castUrl(device, url,
              title: _pageTitle.isNotEmpty ? _pageTitle : null);
          Navigator.pop(context);
        },
      ),
    );
  }

  void _goHome() {
    setState(() {
      final opening = !_showNewTabPage;
      _showNewTabPage = !_showNewTabPage;
      if (opening) {
        _isFavourited = false;
        _addressController.clear();
      } else {
        // Back to the page that was there all along, with its address.
        _addressController.text = _tabManager.activeTab?.url ?? '';
      }
    });
    if (!_showNewTabPage) unawaited(_checkFavouriteState());
    _tellAndroidAboutVideo();
    _publishBrowserLocation();
  }

  void _toggleIncognito() {
    final tab = _tabManager.activeTab;
    if (tab == null) return;
    _tabManager.addTab(incognito: !tab.isIncognito);
    setState(() => _showNewTabPage = true);
    _publishBrowserLocation();
  }

  void _toggleFavourite() async {
    final url = _addressController.text.trim();
    if (url.isEmpty || _showNewTabPage) return;
    // Ensure we have a useful title to save; prefer the page title, but
    // attempt to read it from the WebView controller if missing.
    var titleToSave = _pageTitle;
    if (titleToSave.isEmpty && _webViewController != null) {
      try {
        titleToSave = await _webViewController!.getTitle() ?? '';
      } catch (_) {}
    }

    if (_isFavourited) {
      await _repo.removeFavourite(url);
      setState(() => _isFavourited = false);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text(context.l10n.removedFromFavourites),
              duration: const Duration(seconds: 1)),
        );
      }
    } else {
      final domain = Uri.tryParse(url)?.host ?? '';
      final faviconUrl = domain.isNotEmpty
          ? 'https://www.google.com/s2/favicons?sz=64&domain_url=$domain'
          : null;
      await _repo.addFavourite(url, titleToSave, faviconUrl);
      setState(() => _isFavourited = true);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text(context.l10n.addedFavourites),
              duration: const Duration(seconds: 1)),
        );
      }
    }
  }

  Future<void> _addCurrentToQueue() async {
    final url = _addressController.text.trim();
    if (url.isEmpty) return;
    final uri = Uri.tryParse(url);
    final youtube = YouTubeLink.parse(url);

    if (youtube != null && !isYouTubeConversionEnabledInCurrentBuild) {
      // The queue drops YouTube links in this build; saying "Added to queue"
      // anyway left people waiting for a download that never came.
      Snack.show(
        context,
        context.l10n.youtubeDownloadsNotPartPlay,
        level: SnackLevel.warning,
      );
      return;
    }

    if (youtube != null &&
        youtube.hasDownloadablePlaylist &&
        widget.onDownloadPlaylist != null) {
      var choice = VideoOrPlaylist.playlist;
      if (youtube.hasVideo) {
        final asked =
            await askVideoOrPlaylist(context, videoTitle: _videoTitle());
        if (asked == null || !mounted) return;
        choice = asked;
      }
      if (choice == VideoOrPlaylist.playlist) {
        widget.onDownloadPlaylist!(youtube.playlistUrl);
        return;
      }
    }

    final id = youtube?.videoId;
    if (id != null) {
      final meta = await _youTubeMetadata(id);
      if (!mounted) return;
      widget.onAddToQueue(SearchResult(
        id: id,
        // Unknown title and artist are left for the download to read from
        // the video itself; "YouTube" used to stand in for both.
        title: meta.title ?? url,
        artist: meta.author ?? '',
        duration: Duration.zero,
        thumbnailUrl: 'https://img.youtube.com/vi/$id/default.jpg',
        source: 'youtube',
      ));
    } else {
      widget.onAddToQueue(SearchResult(
        id: url,
        title: _pageTitle.isNotEmpty ? _pageTitle : (uri?.host ?? url),
        artist: uri?.host ?? 'Web',
        duration: Duration.zero,
        thumbnailUrl: '',
        source: 'generic',
      ));
    }
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
            content: Text(context.l10n.addedQueue),
            duration: const Duration(seconds: 1)),
      );
    }
  }

  /// The page title without YouTube's " - YouTube" suffix, or null. Just
  /// "YouTube" is the site's own title before the video's is known.
  String? _videoTitle() {
    final title = _pageTitle
        .replaceFirst(RegExp(r'\s*[-–]\s*YouTube( Music)?\s*$'), '')
        .replaceFirst(RegExp(r'^\(\d+\)\s*'), '')
        .trim();
    return title.isEmpty || DownloadService.isPlaceholderName(title)
        ? null
        : title;
  }

  /// Title and channel of the YouTube video [id] (issue #45, fix 9). The
  /// page's own player knows them first; YouTube's oEmbed answers when the
  /// page has not got that far; the page title is the last resort. Null
  /// fields are filled from the video when it downloads.
  Future<({String? title, String? author})> _youTubeMetadata(String id) async {
    try {
      var data = await _webViewController?.evaluateJsExpression(_playerDataJs);
      for (var i = 0; i < 2 && data is String; i++) {
        data = jsonDecode(data);
      }
      if (data is Map && data['video_id'] == id) {
        final title = (data['title'] as String?)?.trim();
        final author = (data['author'] as String?)?.trim();
        if (title != null && title.isNotEmpty) {
          return (
            title: title,
            author: author == null || author.isEmpty ? null : author,
          );
        }
      }
    } catch (_) {}
    try {
      final response = await http
          .get(Uri.https('www.youtube.com', '/oembed', {
            'url': 'https://www.youtube.com/watch?v=$id',
            'format': 'json',
          }))
          .timeout(const Duration(seconds: 6));
      if (response.statusCode == 200) {
        final data = jsonDecode(response.body) as Map<String, dynamic>;
        final title = (data['title'] as String?)?.trim();
        if (title != null && title.isNotEmpty) {
          return (
            title: title,
            author: (data['author_name'] as String?)?.trim()
          );
        }
      }
    } catch (_) {}
    return (title: _videoTitle(), author: null);
  }

  /// The YouTube player's own idea of what is playing, as JSON.
  static const String _playerDataJs = r'''
(function() {
  try {
    var p = document.getElementById('movie_player') ||
        document.querySelector('.html5-video-player');
    var d = p && typeof p.getVideoData === 'function' ? p.getVideoData() : null;
    return JSON.stringify(d ? {video_id: d.video_id, title: d.title, author: d.author} : null);
  } catch (e) {
    return 'null';
  }
})();
''';

  Future<void> _openInExternal() async {
    final uri = Uri.tryParse(_addressController.text.trim());
    if (uri == null ||
        !{'https', 'http'}.contains(uri.scheme) ||
        uri.host.isEmpty) {
      return;
    }
    try {
      if (await launchUrl(uri, mode: LaunchMode.externalApplication)) return;
    } catch (e) {
      debugPrint('Could not launch external browser: $e');
    }
    if (mounted) {
      Snack.show(context, context.l10n.couldNotOpenBrowser,
          level: SnackLevel.error);
    }
  }

  void _toggleDesktopMode() async {
    _desktopMode = !_desktopMode;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool('browser_desktop_mode', _desktopMode);
    unawaited(_webViewController?.applySettings(
        desktopMode: _desktopMode, incognito: false));
    unawaited(_webViewController?.reload());
    setState(() {});
  }

  // -- Find-in-page --

  void _openFindInPage() {
    setState(() => _showFindBar = true);
    _findController.clear();
    _findMatchCount = 0;
    _findActiveIndex = 0;
  }

  void _openHistory() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => HistoryScreen(
          repo: _repo,
          onNavigate: (url) {
            Navigator.pop(context);
            _navigateTo(url);
          },
        ),
      ),
    );
  }

  void _openFavourites() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => FavouritesScreen(
          repo: _repo,
          onNavigate: (url) {
            Navigator.pop(context);
            _navigateTo(url);
          },
        ),
      ),
    );
  }

  void _openSettings() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => BrowserSettingsScreen(
          adBlockService: _adBlock,
          repo: _repo,
        ),
      ),
    );
  }

  void _closeFindInPage() {
    unawaited(_webViewController?.clearFind());
    setState(() {
      _showFindBar = false;
      _findMatchCount = 0;
      _findActiveIndex = 0;
    });
  }

  void _performFind(String query) async {
    if (query.isEmpty) {
      unawaited(_webViewController?.clearFind());
      setState(() {
        _findMatchCount = 0;
        _findActiveIndex = 0;
      });
      return;
    }
    final count = await _webViewController?.findInPage(query);
    // On Android the match count arrives asynchronously through the
    // FindInteractionController callback; -1 means "not reported here".
    if (count != null && count >= 0 && mounted) {
      setState(() => _findMatchCount = count);
    }
  }

  void _findNext() {
    unawaited(_webViewController?.findNext(forward: true));
    if (_findMatchCount > 0) {
      setState(() {
        _findActiveIndex = (_findActiveIndex + 1) % _findMatchCount;
      });
    }
  }

  void _findPrevious() {
    unawaited(_webViewController?.findNext(forward: false));
    if (_findMatchCount > 0) {
      setState(() {
        _findActiveIndex =
            (_findActiveIndex - 1 + _findMatchCount) % _findMatchCount;
      });
    }
  }

  // -- Build --

  @override
  Widget build(BuildContext context) {
    super.build(context);
    final isIncognito = _tabManager.activeTab?.isIncognito ?? false;
    final viewPadding = MediaQuery.of(context).viewPadding;

    return Scaffold(
        resizeToAvoidBottomInset: false,
        body: SafeArea(
          top: false,
          bottom: false,
          child: Stack(
            children: [
              Column(
                children: [
                  // -- Top toolbar --
                  if (!_immersive) BrowserToolbar(
                    isLoading: _isLoading,
                    isSecure: _isSecure,
                    isIncognito: isIncognito,
                    canGoBack: _canGoBack,
                    canGoForward: _canGoForward,
                    hasVideos: _videoDetector.hasVideos,
                    castBadgeAnimation: _castBadgeController,
                    desktopMode: _desktopMode,
                    adBlockEnabled: _adBlock.adBlockEnabled,
                    pageTitle: _pageTitle,
                    currentUrl: _addressController.text.trim(),
                    onBack: _goBack,
                    onForward: _goForward,
                    onReload: _reload,
                    onCastTap: _openCastSheet,
                    onMenuAction: _handleMenuAction,
                    onReleaseWebViewFocus: () {
                      FocusScope.of(context).unfocus();
                    },
                    onTabs: _showTabSwitcher,
                    tabCount: _tabManager.tabCount,
                    onDownload: _addCurrentToQueue,
                    downloadEnabled: !_showNewTabPage &&
                        _addressController.text.trim().isNotEmpty,
                    isKnownDifficultSite: DownloadService.isDifficultSite(
                        _addressController.text.trim()),
                    isFavourited: _isFavourited,
                    onFavouriteTap: _showNewTabPage ? null : _toggleFavourite,
                    onAddressBarTap: BrowserScreen.focusAddressBar,
                    onFullscreen: _showNewTabPage
                        ? null
                        : () => _enterFullscreen(forVideo: false),
                    onVideoFullscreen: _showNewTabPage || _video.state == null
                        ? null
                        : _toggleVideoFullscreen,
                  ),

                  // -- Progress bar --
                  if (_isLoading && !_immersive)
                    LinearProgressIndicator(
                      value: _progress > 0 ? _progress : null,
                      minHeight: 2,
                    ),

                  // -- WebView + NewTabPage (Stack: WebView persists) --
                  // The key keeps it one and the same as the bars around it
                  // come and go.
                  Expanded(
                    key: const ValueKey('page'),
                    child: Stack(
                      children: [
                        // WebView always in tree (texture-based on
                        // Windows - no HWND overlay issues). NewTabPage
                        // is placed on top when active.
                        if (_webViewSupported)
                          Positioned.fill(
                            child: _buildWebView(),
                          )
                        else
                          _buildPlatformUnavailable(),

                        // NewTabPage overlay.
                        if (_showNewTabPage)
                          Positioned.fill(
                            child: NewTabPage(
                              repo: _repo,
                              onNavigate: _onNewTabPageNavigate,
                            ),
                          ),

                        // Find-in-page bar.
                        if (_showFindBar)
                          Positioned(
                            top: 0,
                            left: 0,
                            right: 0,
                            child: _buildFindBar(),
                          ),

                        if (!_showNewTabPage)
                          Positioned.fill(
                            child: WebVideoHud(
                                remote: _video, showKeys: _isTv),
                          ),
                        if (_immersive)
                          // The mouse at the top edge brings up the way out.
                          Positioned(
                            top: 0,
                            left: 0,
                            right: 0,
                            height: 6,
                            child: MouseRegion(
                              opaque: false,
                              onEnter: (_) => _showExitButton(),
                            ),
                          ),
                        if (_immersive && _exitButtonShown)
                          Positioned.fill(child: _buildExitButton()),
                      ],
                    ),
                  ),

                  // -- Bottom bar --
                  if (!_immersive) BrowserBottomBar(
                    tabCount: _tabManager.tabCount,
                    isFavourited: _isFavourited,
                    onHome: _goHome,
                    onTabs: _showTabSwitcher,
                    onFavourite: _toggleFavourite,
                    bottomPadding: viewPadding.bottom,
                  ),
                ],
              ),

              // -- Cast mini bar --
              if (_castService.activeDevice != null && !_immersive)
                Positioned(
                  bottom: viewPadding.bottom + 56,
                  // overflow-fix: respect horizontal safe insets for notched/curved displays.
                  left: viewPadding.left,
                  right: viewPadding.right,
                  child: CastMiniBar(
                    deviceName: _castService.activeDevice!.name,
                    isPlaying:
                        _castService.playbackState == CastPlaybackState.playing,
                    onPlayPause: () {
                      if (_castService.playbackState ==
                          CastPlaybackState.playing) {
                        _castService.pause();
                      } else {
                        _castService.resume();
                      }
                    },
                    onStop: () => _castService.stop(),
                  ),
                ),

              // -- Extract & Download FAB for difficult sites --
              if (!_showNewTabPage &&
                  !_immersive &&
                  DownloadService.isDifficultSite(_addressController.text))
                Positioned(
                  bottom: viewPadding.bottom + 72,
                  // overflow-fix: keep floating action safely inside right display inset.
                  right: viewPadding.right + 16,
                  child: FloatingActionButton.extended(
                    heroTag: 'extract_download',
                    onPressed: _addCurrentToQueue,
                    icon: const Icon(Icons.download_rounded),
                    label: Text(context.l10n.extractDownload),
                  ),
                ),
            ],
          ),
        ),
    );
  }

  Widget _buildWebView() {
    _createWebviewAdapter();
    final controller = _webViewController;
    if (controller == null) return _buildPlatformUnavailable();
    return Listener(
      // A touch on the page brings back the way out of full screen.
      onPointerDown: (event) {
        if (_immersive && !_isTv && event.kind == PointerDeviceKind.touch) {
          _showExitButton();
        }
      },
      child:
          KeyedSubtree(key: _webViewBoxKey, child: controller.buildWidget()),
    );
  }

  /// Where [global] (a point of the app's window, as the TV-remote cursor
  /// gives it) is in the page: logical pixels from the web view's top-left
  /// corner, which are the page's CSS pixels (the browser never zooms).
  /// Null when the point is not over the web view.
  Offset? _pagePoint(Offset global) {
    final box = _webViewBoxKey.currentContext?.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return null;
    final local = box.globalToLocal(global);
    return (Offset.zero & box.size).contains(local) ? local : null;
  }

  Widget _buildPlatformUnavailable() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Icon(Icons.public,
                size: 64, color: Theme.of(context).colorScheme.primary),
            const SizedBox(height: 16),
            Text(
              context.l10n.appBrowserNotAvailablePlatform,
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 24),
            FilledButton.icon(
              onPressed: _openInExternal,
              icon: const Icon(Icons.open_in_browser),
              label: Text(context.l10n.openExternalBrowser),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildFindBar() {
    final cs = Theme.of(context).colorScheme;
    return Material(
      elevation: 4,
      color: cs.surface,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Row(
          children: [
            Expanded(
              child: TextField(
                controller: _findController,
                autofocus: true,
                style: const TextStyle(fontSize: 14),
                decoration: InputDecoration(
                  isDense: true,
                  hintText: context.l10n.findPage,
                  contentPadding:
                      const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  border: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(8),
                    borderSide: BorderSide.none,
                  ),
                  filled: true,
                  fillColor: cs.surfaceContainerHighest,
                  suffixIcon: IconButton(
                    icon: const Icon(Icons.arrow_forward, size: 18),
                    tooltip: context.l10n.findNext,
                    onPressed: _findNext,
                  ),
                  suffixIconConstraints:
                      const BoxConstraints(minHeight: 28, minWidth: 28),
                ),
                onChanged: _performFind,
                onSubmitted: (_) => _findNext(),
              ),
            ),
            if (_findMatchCount > 0)
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 8),
                child: Text(
                  '${_findActiveIndex + 1}/$_findMatchCount',
                  style: TextStyle(fontSize: 12, color: cs.onSurfaceVariant),
                ),
              ),
            IconButton(
              tooltip: context.l10n.previous,
              icon: const Icon(Icons.keyboard_arrow_up, size: 20),
              onPressed: _findPrevious,
              padding: EdgeInsets.zero,
              visualDensity: VisualDensity.compact,
            ),
            IconButton(
              tooltip: context.l10n.next,
              icon: const Icon(Icons.keyboard_arrow_down, size: 20),
              onPressed: _findNext,
              padding: EdgeInsets.zero,
              visualDensity: VisualDensity.compact,
            ),
            IconButton(
              tooltip: context.l10n.actionClose,
              icon: const Icon(Icons.close, size: 20),
              onPressed: _closeFindInPage,
              padding: EdgeInsets.zero,
              visualDensity: VisualDensity.compact,
            ),
          ],
        ),
      ),
    );
  }

  void _handleMenuAction(String action) async {
    if (action == 'fullscreen') {
      _enterFullscreen(forVideo: false);
      return;
    }
    if (action == 'video_fullscreen') {
      _toggleVideoFullscreen();
      return;
    }
    if (action == 'new_tab') {
      _tabManager.addTab();
      setState(() => _showNewTabPage = true);
      _publishBrowserLocation();
      return;
    }
    if (action == 'incognito') {
      _toggleIncognito();
      return;
    }
    if (action == 'add_favourite') {
      _toggleFavourite();
      return;
    }
    if (action == 'share') {
      final url = _addressController.text.trim();
      if (url.isNotEmpty) {
        // page title available in `_pageTitle` if needed in future
        try {
          // Share only the URL to avoid duplicate pastes in some targets.
          unawaited(SharePlus.instance.share(ShareParams(text: url)));
        } catch (e) {
          try {
            final existing = await Clipboard.getData('text/plain');
            if (existing?.text != url) {
              await Clipboard.setData(ClipboardData(text: url));
            }
            if (mounted) {
              ScaffoldMessenger.of(context).showSnackBar(
                SnackBar(content: Text(context.l10n.linkCopiedClipboard)),
              );
            }
          } catch (_) {}
        }
      }
      return;
    }
    if (action == 'desktop_mode') {
      _toggleDesktopMode();
      return;
    }
    if (action == 'adblock') {
      unawaited(_adBlock.toggleAdBlock());
      setState(() {});
      return;
    }
    if (action == 'download') {
      unawaited(_addCurrentToQueue());
      return;
    }
    if (action == 'openExternal' || action == 'external') {
      unawaited(_openInExternal());
      return;
    }
    if (action == 'copyLink') {
      final url = _addressController.text.trim();
      if (url.isNotEmpty) {
        try {
          await Clipboard.setData(ClipboardData(text: url));
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(content: Text(context.l10n.linkCopiedClipboard)),
            );
          }
        } catch (_) {}
      }
      return;
    }
    if (action == 'cast') {
      try {
        _openCastSheet();
      } catch (_) {}
      return;
    }
    if (action == 'addCookies') {
      // Guide user to settings where cookies can be added for downloads.
      _openSettings();
      return;
    }
    if (action == 'find') {
      _openFindInPage();
      return;
    }
    if (action == 'history') {
      _openHistory();
      return;
    }
    if (action == 'clear_session') {
      // Always wipe stored history + quick-access links, even when no page is
      // loaded (this used to require an open page and never touched them).
      try {
        await _repo.clearBrowsingData();
      } catch (e) {
        debugPrint('[BROWSER] clearBrowsingData failed: $e');
      }
      if (_webViewController != null) {
        try {
          await _webViewController!.clearSession();
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                  content: Text(context.l10n.browserDataCleared),
                  duration: const Duration(seconds: 3)),
            );
          }
        } catch (e) {
          debugPrint('[BROWSER] clear_session failed: $e');
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              SnackBar(
                  content: Text(context.l10n.couldNotClearBrowserData),
                  duration: const Duration(seconds: 4)),
            );
          }
        }
      } else {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(context.l10n.browsingHistoryQuickLinksCleared),
              duration: const Duration(seconds: 3),
            ),
          );
        }
      }
      return;
    }
    if (action == 'userscripts') {
      if (!mounted) return;
      await Navigator.of(context).push(MaterialPageRoute<void>(
        builder: (_) => UserScriptsScreen(service: _userScripts),
      ));
      return;
    }
    if (action == 'extensions') {
      if (!mounted) return;
      if (ExtensionHosts.available) {
        await Navigator.of(context).push(MaterialPageRoute<void>(
          builder: (_) => ExtensionsScreen(host: ExtensionHosts.current),
        ));
        return;
      }
      // No extension engine here (Android, older macOS): show what does run.
      final url = await Navigator.of(context).push<String>(MaterialPageRoute(
        builder: (_) => MobileAddonsScreen(
          userScripts: _userScripts,
          adBlock: _adBlock,
        ),
      ));
      if (url != null && mounted) _navigateTo(url);
      return;
    }
    if (action == 'favourites') {
      _openFavourites();
      return;
    }
    if (action == 'settings') {
      _openSettings();
      return;
    }
    if (action == 'menu_open') {
      try {
        final activeTab = _tabManager.activeTab;
        if (activeTab != null && _webViewController != null) {
          final bytes = await _takeScreenshot();
          if (bytes != null) {
            await _tabManager.setScreenshot(activeTab.id, bytes);
          }
        }
      } catch (e) {
        debugPrint('[BROWSER] menu_open screenshot failed: $e');
      }
      return;
    }
  }

  void _showTabSwitcher() {
    // Mark switcher visible and start a short-lived periodic capture to
    // refresh previews while the sheet is open.
    setState(() => _isTabSwitcherVisible = true);
    _tabSwitcherScreenshotTimer?.cancel();
    _tabSwitcherScreenshotTimer =
        Timer.periodic(const Duration(seconds: 2), (t) async {
      final activeTab = _tabManager.activeTab;
      if (activeTab == null || _webViewController == null) return;
      try {
        final bytes = await _takeScreenshot();
        if (bytes != null) {
          await _tabManager.setScreenshot(activeTab.id, bytes);
        }
      } catch (e) {
        debugPrint('[BROWSER] tab-switcher periodic screenshot failed: $e');
      }
    });
    // Attempt to capture an up-to-date screenshot for the active tab
    // before opening the sheet so previews reflect current playback.
    try {
      final activeTab = _tabManager.activeTab;
      if (activeTab != null && _webViewController != null) {
        _takeScreenshot().then((bytes) async {
          if (bytes != null) {
            await _tabManager.setScreenshot(activeTab.id, bytes);
          }
        }).catchError((e) {
          debugPrint('[BROWSER] pre-sheet screenshot failed: $e');
        });
      }
    } catch (_) {}

    showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (_) => _TabSwitcherSheet(
        tabManager: _tabManager,
        onSelectTab: (index) {
          _tabManager.switchToTab(index);
          final tab = _tabManager.activeTab;
          final showNew = tab?.url.isEmpty ?? true;
          setState(() => _showNewTabPage = showNew);
          _publishBrowserLocation();
          if (!showNew && tab != null && tab.url.isNotEmpty) {
            _webViewController?.loadUrl(tab.url);
          }
          Navigator.pop(context);
        },
        onCloseTab: (index) {
          _tabManager.closeTab(index);
          final tab = _tabManager.activeTab;
          final showNew = tab?.url.isEmpty ?? true;
          setState(() => _showNewTabPage = showNew);
          _publishBrowserLocation();
          if (!showNew && tab != null && tab.url.isNotEmpty) {
            _webViewController?.loadUrl(tab.url);
          }
        },
        onNewTab: () {
          _tabManager.addTab();
          setState(() => _showNewTabPage = true);
          _publishBrowserLocation();
          Navigator.pop(context);
        },
      ),
    ).whenComplete(() {
      // Sheet closed - stop tab-switcher periodic captures.
      _tabSwitcherScreenshotTimer?.cancel();
      _tabSwitcherScreenshotTimer = null;
      if (mounted) {
        setState(() => _isTabSwitcherVisible = false);
      }
    });
  }
}

enum _FocusedElementKind {
  input,
  textarea,
  contentEditable,
}

// -- Tab Switcher Sheet --

class _TabSwitcherSheet extends StatefulWidget {
  final TabManager tabManager;
  final ValueChanged<int> onSelectTab;
  final ValueChanged<int> onCloseTab;
  final VoidCallback onNewTab;

  const _TabSwitcherSheet({
    required this.tabManager,
    required this.onSelectTab,
    required this.onCloseTab,
    required this.onNewTab,
  });

  @override
  State<_TabSwitcherSheet> createState() => _TabSwitcherSheetState();
}

class _TabSwitcherSheetState extends State<_TabSwitcherSheet> {
  final GlobalKey _repaintKey = GlobalKey();
  void _onTabManagerChange() {
    if (!mounted) return;
    setState(() {});
  }

  @override
  void initState() {
    super.initState();
    // Rebuild when the TabManager emits changes (e.g., new screenshot path).
    widget.tabManager.addListener(_onTabManagerChange);

    WidgetsBinding.instance.addPostFrameCallback((_) async {
      try {
        await Future.delayed(const Duration(milliseconds: 200));
        await ScreenshotHelper.captureToFile(
            _repaintKey, 'results/screenshots/tab_switcher.png');
      } catch (_) {}
    });
  }

  @override
  void dispose() {
    widget.tabManager.removeListener(_onTabManagerChange);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return DraggableScrollableSheet(
      initialChildSize: 0.6,
      maxChildSize: 0.9,
      minChildSize: 0.3,
      expand: false,
      builder: (context, scrollController) {
        return Material(
          color: Theme.of(context).colorScheme.surface,
          shape: const RoundedRectangleBorder(
            borderRadius: BorderRadius.vertical(top: Radius.circular(16)),
          ),
          child: RepaintBoundary(
            key: _repaintKey,
            child: Column(
              children: [
                Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                  child: Row(
                    children: [
                      Text(context.l10n.tabs2(widget.tabManager.tabCount),
                          style: Theme.of(context).textTheme.titleMedium),
                      const Spacer(),
                      IconButton(
                        tooltip: context.l10n.newTab,
                        icon: const Icon(Icons.add),
                        onPressed: widget.onNewTab,
                      ),
                      IconButton(
                        tooltip: context.l10n.actionClose,
                        icon: const Icon(Icons.close),
                        onPressed: () => Navigator.pop(context),
                      ),
                    ],
                  ),
                ),
                const Divider(height: 1),
                Expanded(
                  child: GridView.builder(
                    controller: scrollController,
                    padding: const EdgeInsets.all(12),
                    gridDelegate:
                        const SliverGridDelegateWithFixedCrossAxisCount(
                      crossAxisCount: 2,
                      // Make tiles wider relative to their height so the 16:9
                      // preview occupies most of the tile and leaves less
                      // whitespace below. 1.6 is a good compromise across sizes.
                      childAspectRatio: 1.6,
                      mainAxisSpacing: 12,
                      crossAxisSpacing: 12,
                    ),
                    itemCount: widget.tabManager.tabCount,
                    itemBuilder: (context, index) {
                      final tab = widget.tabManager.tabs[index];
                      final isActive = index == widget.tabManager.activeIndex;
                      return Material(
                        color: Colors.transparent,
                        child: InkWell(
                          borderRadius: BorderRadius.circular(12),
                          onTap: () => widget.onSelectTab(index),
                          child: Container(
                            decoration: BoxDecoration(
                              borderRadius: BorderRadius.circular(12),
                              border: Border.all(
                                color:
                                    isActive ? cs.primary : cs.outlineVariant,
                                width: isActive ? 2 : 1,
                              ),
                              color: tab.isIncognito
                                  ? incognitoSurface(cs)
                                  : cs.surfaceContainerLow,
                            ),
                            child: ClipRRect(
                              borderRadius: BorderRadius.circular(12),
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  // Preview fills the tile; screenshot aspect
                                  // ratios vary, so cover-fit without a fixed
                                  // 16:9 wrapper to avoid horizontal squashing.
                                  Positioned.fill(
                                    child: Padding(
                                      padding: const EdgeInsets.all(6.0),
                                      child: ClipRRect(
                                        borderRadius: BorderRadius.circular(8),
                                        child: () {
                                          final bytes = widget.tabManager
                                              .getScreenshotBytes(tab.id);
                                          if (bytes != null &&
                                              bytes.isNotEmpty) {
                                            return Image.memory(
                                              bytes,
                                              key: ValueKey(widget.tabManager
                                                      .getScreenshotBytes(
                                                          tab.id) ??
                                                  tab.screenshotPath),
                                              cacheHeight: 360,
                                              filterQuality: FilterQuality.low,
                                              fit: BoxFit.cover,
                                              width: double.infinity,
                                              height: double.infinity,
                                            );
                                          }
                                          if (tab.screenshotPath != null) {
                                            return Image.file(
                                              File(tab.screenshotPath!),
                                              key: ValueKey(tab.screenshotPath),
                                              cacheHeight: 360,
                                              filterQuality: FilterQuality.low,
                                              fit: BoxFit.cover,
                                              width: double.infinity,
                                              height: double.infinity,
                                            );
                                          }
                                          return Container(
                                            width: double.infinity,
                                            height: double.infinity,
                                            color: cs.surfaceContainerHighest,
                                            child: Center(
                                              child: Icon(Icons.web,
                                                  size: 28,
                                                  color: cs.outlineVariant),
                                            ),
                                          );
                                        }(),
                                      ),
                                    ),
                                  ),
                                  // Title / close overlay at top.
                                  Positioned(
                                    left: 8,
                                    right: 8,
                                    top: 8,
                                    child: Row(
                                      children: [
                                        if (tab.isIncognito)
                                          const Icon(Icons.visibility_off,
                                              size: 14, color: Colors.white70),
                                        const SizedBox(width: 6),
                                        Expanded(
                                          child: Text(
                                            tab.title,
                                            maxLines: 1,
                                            overflow: TextOverflow.ellipsis,
                                            style: TextStyle(
                                              fontSize: 12,
                                              color: tab.isIncognito
                                                  ? Colors.white70
                                                  : null,
                                            ),
                                          ),
                                        ),
                                        IconButton(
                                          onPressed: () =>
                                              widget.onCloseTab(index),
                                          icon: Icon(
                                            Icons.close,
                                            size: 18,
                                            color: tab.isIncognito
                                                ? Colors.white70
                                                : cs.onSurfaceVariant,
                                          ),
                                          splashRadius: 16,
                                          constraints: const BoxConstraints(
                                            minHeight: 28,
                                            minWidth: 28,
                                          ),
                                          padding: EdgeInsets.zero,
                                          tooltip: context.l10n.closeTab,
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }
}

/// The TV typing box for a text field in the page. It owns its text
/// controller, so the controller lives until the box has finished closing
/// (disposing it when the dialog's future completes is too early: the box is
/// still on screen, animating out, and uses it).
class _TypingDialog extends StatefulWidget {
  const _TypingDialog({
    required this.initialValue,
    required this.onSubmit,
    required this.onCancel,
  });

  final String initialValue;
  final Future<void> Function(String value) onSubmit;
  final Future<void> Function() onCancel;

  @override
  State<_TypingDialog> createState() => _TypingDialogState();
}

class _TypingDialogState extends State<_TypingDialog> {
  late final TextEditingController _controller = TextEditingController(
    text: widget.initialValue,
  )..selection = TextSelection(
      baseOffset: 0,
      extentOffset: widget.initialValue.length,
    );

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      backgroundColor: Colors.black87,
      content: TextField(
        controller: _controller,
        autofocus: true,
        style: const TextStyle(color: Colors.white),
        decoration: InputDecoration(
          hintText: context.l10n.typeHere,
          hintStyle: const TextStyle(color: Colors.white54),
          suffixIcon: IconButton(
            tooltip: context.l10n.go,
            icon: const Icon(Icons.arrow_forward, size: 18),
            onPressed: () => widget.onSubmit(_controller.text),
          ),
        ),
        onSubmitted: widget.onSubmit,
      ),
      actions: [
        ElevatedButton.icon(
          onPressed: () => widget.onSubmit(_controller.text),
          icon: const Icon(Icons.arrow_forward),
          label: Text(context.l10n.submit),
        ),
        TextButton(
          onPressed: widget.onCancel,
          child: Text(
            context.l10n.actionCancel,
            style: const TextStyle(color: Colors.white70),
          ),
        ),
      ],
    );
  }
}
