import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_inappwebview/flutter_inappwebview.dart';

import '../js/js_bridge.dart';
import '../video/web_video_script.dart';
import 'browser_webview_controller.dart';

/// Android/iOS/macOS implementation backed by `flutter_inappwebview`.
class BrowserInAppWebViewAdapter
    implements
        BrowserWebviewController,
        NativeTapSupport,
        NativeHoverSupport,
        SiteFullscreenSupport {
  BrowserInAppWebViewAdapter({
    FindInteractionController? findInteractionController,
    BrowserWebViewHooks? hooks,
  })  : _findInteractionController = findInteractionController,
        _hooks = hooks ?? BrowserWebViewHooks();

  final FindInteractionController? _findInteractionController;
  // ignore: unused_field
  final BrowserWebViewHooks _hooks;

  InAppWebViewController? _controller;
  ContentBlocking? _blocking;
  bool _desktopMode = false;
  bool _incognito = false;
  String? _lastUrl;

  /// The address asked for before the web view existed.
  String? _urlWhenReady;

  final _pageEvents = StreamController<BrowserPageEvent>.broadcast();
  final _progressEvents = StreamController<double>.broadcast();
  final _jsMessages = StreamController<BrowserJsMessage>.broadcast();
  final _urlEvents = StreamController<String>.broadcast();
  final _consoleEvents = StreamController<String>.broadcast();
  final _titleEvents = StreamController<String>.broadcast();
  final _errorEvents = StreamController<BrowserErrorEvent>.broadcast();
  final _historyEvents = StreamController<BrowserHistoryState>.broadcast();
  final _scrollEvents = StreamController<int>.broadcast();
  final _fullscreenEvents = StreamController<bool>.broadcast();

  @override
  Stream<bool> get fullscreenEvents => _fullscreenEvents.stream;

  @override
  Stream<BrowserPageEvent> get pageEvents => _pageEvents.stream;
  @override
  Stream<double> get progressEvents => _progressEvents.stream;
  @override
  Stream<BrowserJsMessage> get jsMessages => _jsMessages.stream;
  @override
  Stream<String> get urlEvents => _urlEvents.stream;
  @override
  Stream<String> get titleEvents => _titleEvents.stream;
  @override
  Stream<String> get consoleEvents => _consoleEvents.stream;
  @override
  Stream<BrowserErrorEvent> get errorEvents => _errorEvents.stream;
  @override
  Stream<BrowserHistoryState> get historyEvents => _historyEvents.stream;
  @override
  Stream<int> get scrollEvents => _scrollEvents.stream;

  @override
  Widget buildWidget() {
    return InAppWebView(
      key: const ValueKey('browser_webview'),
      initialSettings: _buildSettings(),
      findInteractionController: _findInteractionController,
      onWebViewCreated: (controller) {
        _controller = controller;
        // Without a handler registered under its name, a page's
        // `callHandler` goes nowhere: the input focus, video detection and
        // extension storage messages all depend on these.
        for (final name in jsBridgeHandlerNames) {
          controller.addJavaScriptHandler(
            handlerName: name,
            callback: (args) {
              final first = args.isEmpty ? null : args.first;
              _jsMessages.add(BrowserJsMessage(
                handler: name,
                payload: first == null
                    ? ''
                    : first is String
                        ? first
                        : jsonEncode(first),
              ));
              return null;
            },
          );
        }
        unawaited(_start(controller));
      },
      onEnterFullscreen: (_) => _fullscreenEvents.add(true),
      onExitFullscreen: (_) => _fullscreenEvents.add(false),
      onLoadStart: _handleLoadStart,
      onLoadStop: _handleLoadStop,
      onProgressChanged: (controller, progress) =>
          _progressEvents.add(progress / 100.0),
      shouldOverrideUrlLoading: _shouldOverrideUrlLoading,
      shouldInterceptRequest: _shouldInterceptRequest,
      onConsoleMessage: (controller, message) =>
          _consoleEvents.add(message.message),
      onReceivedError: (controller, request, error) => _errorEvents.add(
        BrowserErrorEvent(
          url: request.url.toString(),
          description: error.description,
          isMainFrame: request.isForMainFrame ?? false,
        ),
      ),
      onScrollChanged: (controller, x, y) => _scrollEvents.add(y),
      onTitleChanged: (controller, title) {
        if (title != null) _titleEvents.add(title);
      },
      onUpdateVisitedHistory: (controller, url, androidIsReload) {
        final urlStr = url?.toString() ?? '';
        if (urlStr.isEmpty || urlStr == 'about:blank') return;
        _urlEvents.add(urlStr);
      },
      onDownloadStartRequest: (controller, request) {
        _jsMessages.add(BrowserJsMessage(
            handler: 'onDownloadStart', payload: request.url.toString()));
      },
      onCreateWindow: (controller, createWindowAction) async {
        // Open new-window requests in the same WebView (previous behaviour).
        final url = createWindowAction.request.url;
        if (url != null) {
          _jsMessages.add(BrowserJsMessage(
              handler: 'onCreateWindow', payload: url.toString()));
        }
        return false;
      },
    );
  }

  /// The scripts every page gets, then the first page.
  Future<void> _start(InAppWebViewController controller) async {
    try {
      await controller.addUserScript(
        userScript: UserScript(
          groupName: 'cts-video',
          source: withJsBridge(webVideoScript()),
          injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
          forMainFrameOnly: false,
        ),
      );
    } catch (e) {
      debugPrint('video script failed: $e');
    }
    if (_blocking != null) await _applyContentBlocking();
    final url = _urlWhenReady;
    _urlWhenReady = null;
    if (url != null) await loadUrl(url);
  }

  InAppWebViewSettings _buildSettings() {
    return InAppWebViewSettings(
      javaScriptEnabled: true,
      // Android: when the web view takes the focus outside touch mode (a TV,
      // the remote's OK), it would focus the page's first field, a search
      // box say, and that opens the typing box. A field is focused when it
      // is clicked, nothing else.
      needInitialFocus: false,
      domStorageEnabled: true,
      databaseEnabled: true,
      cacheEnabled: true,
      mediaPlaybackRequiresUserGesture: false,
      allowsInlineMediaPlayback: true,
      useHybridComposition: true,
      transparentBackground: false,
      useShouldInterceptRequest: true,
      supportZoom: true,
      builtInZoomControls: true,
      displayZoomControls: false,
      useWideViewPort: true,
      loadWithOverviewMode: true,
      allowContentAccess: true,
      allowFileAccess: true,
      mixedContentMode: MixedContentMode.MIXED_CONTENT_COMPATIBILITY_MODE,
      incognito: _incognito,
      userAgent: _desktopMode
          ? 'Mozilla/5.0 (Windows NT 10.0; Win64; x64) AppleWebKit/537.36 '
              '(KHTML, like Gecko) Chrome/124.0.0.0 Safari/537.36'
          : null,
    );
  }

  void _handleLoadStart(InAppWebViewController controller, WebUri? url) {
    final urlStr = url?.toString() ?? '';
    _lastUrl = urlStr;
    _pageEvents.add(BrowserPageEvent(isStart: true, url: urlStr));
    unawaited(_injectUserScripts(controller, urlStr, atDocumentStart: true));
  }

  Future<void> _handleLoadStop(
      InAppWebViewController controller, WebUri? url) async {
    final urlStr = url?.toString() ?? _lastUrl ?? '';
    _pageEvents.add(BrowserPageEvent(isStart: false, url: urlStr));
    await _injectUserScripts(controller, urlStr, atDocumentStart: false);
  }

  /// Runs each matching userscript in its own evaluate call, so one script
  /// throwing cannot stop the rest from running.
  Future<void> _injectUserScripts(
      InAppWebViewController controller, String url,
      {required bool atDocumentStart}) async {
    final provider = _hooks.userScriptsFor;
    if (provider == null || url.isEmpty) return;
    List<String> sources;
    try {
      sources = provider(url, atDocumentStart: atDocumentStart);
    } catch (e) {
      debugPrint('userscript lookup failed: $e');
      return;
    }
    for (final source in sources) {
      try {
        await controller.evaluateJavascript(source: source);
      } catch (e) {
        debugPrint('userscript injection failed: $e');
      }
    }
  }

  Future<NavigationActionPolicy?> _shouldOverrideUrlLoading(
      InAppWebViewController controller, NavigationAction action) async {
    final url = action.request.url?.toString() ?? '';
    // An iframe - usually an ad - must never open another app or take over
    // the page with an intent: redirect. Only the page itself may leave the
    // web; iframes keep ordinary web navigation.
    if (!action.isForMainFrame && !_isWebNavigation(url)) {
      return NavigationActionPolicy.CANCEL;
    }
    final hook = _hooks.shouldAllowNavigation;
    if (hook != null) {
      final allowed = await hook(url);
      if (!allowed) return NavigationActionPolicy.CANCEL;
    }
    return NavigationActionPolicy.ALLOW;
  }

  static bool _isWebNavigation(String url) {
    final lower = url.toLowerCase();
    return lower.startsWith('http://') ||
        lower.startsWith('https://') ||
        lower.startsWith('about:') ||
        lower.startsWith('data:') ||
        lower.startsWith('blob:');
  }

  Future<WebResourceResponse?> _shouldInterceptRequest(
      InAppWebViewController controller, WebResourceRequest request) async {
    final hook = _hooks.shouldBlockResource;
    // The page itself is never blocked, only what it loads.
    if (hook != null &&
        hook(request.url.toString()) &&
        request.isForMainFrame != true) {
      return WebResourceResponse(data: Uint8List(0));
    }
    return null;
  }

  static const _blockingGroup = 'cts-adblock';

  @override
  Future<void> setContentBlocking(ContentBlocking? blocking) async {
    _blocking = blocking;
    if (_controller != null) await _applyContentBlocking();
  }

  Future<void> _applyContentBlocking() async {
    final controller = _controller;
    if (controller == null) return;
    try {
      await controller.removeUserScriptsByGroupName(groupName: _blockingGroup);
      final blocking = _blocking;
      if (blocking == null) return;
      await controller.addUserScript(
        userScript: UserScript(
          groupName: _blockingGroup,
          source: blocking.documentStartScript,
          injectionTime: UserScriptInjectionTime.AT_DOCUMENT_START,
          forMainFrameOnly: false,
        ),
      );
    } catch (e) {
      debugPrint('content blocking script failed: $e');
    }
  }

  @override
  Future<void> loadUrl(String url) async {
    final controller = _controller;
    if (controller == null) {
      // Not created yet: the first address after opening the browser used to
      // be lost here, and the page stayed black.
      _urlWhenReady = url;
      return;
    }
    await controller.loadUrl(urlRequest: URLRequest(url: WebUri(url)));
  }

  @override
  Future<void> reload() async => _controller?.reload();

  @override
  Future<void> stop() async => _controller?.stopLoading();

  @override
  Future<void> goBack() async => _controller?.goBack();

  @override
  Future<void> goForward() async => _controller?.goForward();

  @override
  Future<bool> canGoBack() async => await _controller?.canGoBack() ?? false;

  @override
  Future<bool> canGoForward() async =>
      await _controller?.canGoForward() ?? false;

  @override
  Future<String?> getTitle() async => await _controller?.getTitle();

  @override
  Future<Object?> evaluateJsExpression(String expression) =>
      evaluateJs(expression);

  static const _webviewInput = MethodChannel('com.yourapp/webview_input');

  static double get _pixelRatio =>
      WidgetsBinding
          .instance.platformDispatcher.implicitView?.devicePixelRatio ??
      1.0;

  @override
  Future<void> hoverAt(Offset position) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) return;
    final ratio = _pixelRatio;
    await _webviewInput.invokeMethod('injectHover', {
      'x': position.dx * ratio,
      'y': position.dy * ratio,
    });
  }

  /// On Android, a real touch at [position] (MainActivity's injectTap, in
  /// the web view's own physical pixels), so the TV remote's OK is a click
  /// like a finger's. Not on a text field: the page-script path focuses it
  /// and opens the app's typing box, where a touch would also bring up the
  /// system keyboard over it.
  @override
  Future<bool> tapAt(Offset position) async {
    if (kIsWeb || defaultTargetPlatform != TargetPlatform.android) {
      return false;
    }
    final controller = _controller;
    if (controller == null) return false;
    try {
      final typing = await controller.evaluateJavascript(source: '''
        (function() {
          var e = document.elementFromPoint(${position.dx}, ${position.dy});
          if (!e) return false;
          if (e.isContentEditable || e.tagName === 'TEXTAREA') return true;
          if (e.tagName !== 'INPUT') return false;
          var t = (e.type || 'text').toLowerCase();
          return ['button', 'checkbox', 'color', 'file', 'image', 'radio',
                  'range', 'reset', 'submit'].indexOf(t) < 0;
        })()
      ''');
      if (typing == true) return false;
      final ratio = _pixelRatio;
      await _webviewInput.invokeMethod('injectTap', {
        'x': position.dx * ratio,
        'y': position.dy * ratio,
      });
      return true;
    } catch (e) {
      debugPrint('native tap failed, using the page-script click: $e');
      return false;
    }
  }

  @override
  Future<Object?> evaluateJs(String js) async =>
      await _controller?.evaluateJavascript(source: js);

  @override
  Future<void> applySettings(
      {required bool desktopMode, required bool incognito}) async {
    _desktopMode = desktopMode;
    _incognito = incognito;
    await _controller?.setSettings(settings: _buildSettings());
  }

  @override
  Future<Uint8List?> takeScreenshot() async {
    try {
      final bytes = await _controller?.takeScreenshot();
      return bytes is Uint8List && bytes.isNotEmpty ? bytes : null;
    } catch (_) {
      return null;
    }
  }

  @override
  Future<int> findInPage(String query) async {
    final find = _findInteractionController;
    if (find == null) return -1;
    await find.findAll(find: query);
    // Match count arrives asynchronously via the FindInteractionController
    // callback owned by the screen.
    return -1;
  }

  @override
  Future<void> findNext({bool forward = true}) async =>
      _findInteractionController?.findNext(forward: forward);

  @override
  Future<void> clearFind() async =>
      _findInteractionController?.clearMatches();

  @override
  Future<void> clearSession() async {
    try {
      // Clear cookies via JS bridge - works across all flutter_inappwebview
      // platforms (Android, iOS, macOS). The web version also uses this approach.
      await _controller?.evaluateJavascript(source: '''
        InAppWebView.clearCookies(true);
      ''');
    } catch (_) {}
    try {
      await InAppWebViewController.clearAllCache();
    } catch (_) {}
    try {
      // Force a reload so the page is served from a clean session once
      // the clears above have taken effect rather than leaving the user on
      // a stale in-memory DOM.
      await _controller?.reload();
    } catch (_) {}
  }

  /// Exposed so the screen can keep its match-count callback wired up.
  FindInteractionController? get findInteractionController =>
      _findInteractionController;

  @override
  Future<void> dispose() async {
    try {
      await _controller?.stopLoading();
    } catch (_) {}
    for (final c in [
      _pageEvents,
      _progressEvents,
      _jsMessages,
      _urlEvents,
      _titleEvents,
      _consoleEvents,
      _errorEvents,
      _historyEvents,
      _scrollEvents,
      _fullscreenEvents,
    ]) {
      await c.close();
    }
  }
}
