import 'dart:typed_data';

import 'package:flutter/widgets.dart';

import '../adblock/filter_list.dart';

/// Platform-neutral abstraction over the WebView backing the in-app browser.
///
/// Two implementations exist:
///  - `BrowserInAppWebViewAdapter` (Android/iOS/macOS) wrapping
///    `flutter_inappwebview`.
///  - `BrowserWindowsWebViewAdapter` (Windows) wrapping `webview_windows`
///    (WebView2). The Windows one exists because `flutter_inappwebview`'s
///    Windows plugin ships a binary containing BMI2 instructions that crash
///    with `EXCEPTION_ILLEGAL_INSTRUCTION` on older CPUs (see
///    todo/masterprompt_bitplayer_crash_root_cause.md). On Windows the
///    plugin's Dart API is therefore never touched at all.
///
/// The implementations are chosen at runtime by `BrowserWebviewFactory`;
/// no conditional imports are needed because merely *compiling* the
/// `flutter_inappwebview` Dart code on Windows is harmless - only calling
/// into it touches the native plugin.
abstract class BrowserWebviewController {
  /// The platform widget that renders the web content.
  Widget buildWidget();

  Future<void> loadUrl(String url);
  Future<void> reload();
  Future<void> stop();
  Future<void> goBack();
  Future<void> goForward();
  Future<bool> canGoBack();
  Future<bool> canGoForward();
  Future<String?> getTitle();

  /// Runs [js] in the page and returns the raw result (may be null).
  ///
  /// Where a platform cannot hand a result back for arbitrary code (Linux:
  /// CEF only answers a single expression), the result is null; use
  /// [evaluateJsExpression] when the value is needed.
  Future<Object?> evaluateJs(String js);

  /// Evaluates one JavaScript expression (an IIFE or a plain expression, no
  /// statements around it) and returns its value, or null when there is none.
  Future<Object?> evaluateJsExpression(String expression) => evaluateJs(expression);

  /// The ad blocker for this webview, or none when null: the filters'
  /// requests are blocked where the platform matches them itself (Windows;
  /// Android asks [BrowserWebViewHooks.shouldBlockResource] for each one),
  /// and the script runs in every page before its own scripts.
  Future<void> setContentBlocking(ContentBlocking? blocking);

  /// Applies user-agent / incognito style settings.
  Future<void> applySettings({required bool desktopMode, required bool incognito});

  /// Screenshot of the current page for tab previews, or null when the
  /// platform cannot capture one (Windows).
  Future<Uint8List?> takeScreenshot();

  /// Find-in-page support. Returns the number of matches where the
  /// platform can count them, otherwise -1.
  Future<int> findInPage(String query);
  Future<void> findNext({bool forward = true});
  Future<void> clearFind();

  // -- Event streams (broadcast-style; the screen subscribes once) --

  /// Page load lifecycle: [BrowserPageEvent.isStart] distinguishes
  /// start-of-load from completion.
  Stream<BrowserPageEvent> get pageEvents;

  /// Load progress from 0.0 to 1.0. Windows reports 0 on start and 1 on
  /// completion (WebView2 exposes no incremental progress).
  Stream<double> get progressEvents;

  /// Messages sent from page JS through the shared `__bbCall` bridge
  /// (see js_bridge.dart). [BrowserJsMessage.handler] is the handler name,
  /// [BrowserJsMessage.payload] the raw JSON/string payload.
  Stream<BrowserJsMessage> get jsMessages;

  /// Current URL after every navigation / history update.
  Stream<String> get urlEvents;

  /// The page title whenever it changes, also on sites that change page
  /// without loading a new one (YouTube). The title used to be read only
  /// when a page finished loading, so moving from video to video on YouTube
  /// kept the first one's, or just "YouTube" (issue #45, fix 9).
  Stream<String> get titleEvents;

  /// Console log lines (debug aid; may be empty on some platforms).
  Stream<String> get consoleEvents;

  /// Navigation errors for main-frame loads.
  Stream<BrowserErrorEvent> get errorEvents;

  /// Back/forward availability changes.
  Stream<BrowserHistoryState> get historyEvents;

  /// Scroll position updates (y in content pixels). May be empty on
  /// platforms that don't report scrolling.
  Stream<int> get scrollEvents;

  /// Clears the in-app WebView's internal session state: cookies,
  /// cached content, DOM storage / form data, and the back/forward
  /// navigation stack. After calling this the current page is reloaded
  /// so the user sees a clean slate rather than a detached blank frame.
  ///
  /// Non-fatal: if the underlying platform throws, the method still
  /// returns normally and the screen shows a snackbar.
  Future<void> clearSession();
  Future<void> dispose();
}

/// A web view that clicks with real input at a point of the page (the
/// TV-remote cursor's OK), rather than the page-script click every web view
/// can do: browsers ignore a script's click for whatever needs a person to
/// have clicked (playing a video, full screen, a popup), and many sites
/// ignore it altogether. [tapAt] takes logical pixels from the view's
/// top-left corner and returns false when the page-script click should be
/// used instead.
abstract class NativeTapSupport {
  Future<bool> tapAt(Offset position);
}

/// A web view that can have the mouse move over the page, without a click:
/// many video players show their controls only to a moving mouse. [hoverAt]
/// takes the same point [NativeTapSupport.tapAt] does.
abstract class NativeHoverSupport {
  Future<void> hoverAt(Offset position);
}

/// A web view that says when a page goes to or leaves its own full screen (a
/// video site's button).
abstract class SiteFullscreenSupport {
  Stream<bool> get fullscreenEvents;
}

/// What the ad blocker hands a webview.
class ContentBlocking {
  ContentBlocking({
    required this.id,
    required this.filters,
    required this.documentStartScript,
  });

  /// Changes with [filters], so a webview sends them on only once.
  final String id;
  final FilterSet filters;
  final String documentStartScript;

  /// The request rules as the Windows webview takes them.
  Map<String, Object?> toNativeRules() => {
        'id': id,
        'blockedHosts': filters.blockedHosts.toList(),
        'allowedHosts': filters.allowedHosts.toList(),
        'allowedPages': filters.allowedPages.toList(),
        'exemptPages': FilterSet.exemptPages,
        'rules': {
          for (final e in filters.rules.entries)
            e.key: [for (final r in e.value) r.toJson()],
        },
        'exceptions': {
          for (final e in filters.exceptions.entries)
            e.key: [for (final r in e.value) r.toJson()],
        },
      };
}

/// Page load lifecycle event.
class BrowserPageEvent {
  final bool isStart;
  final String url;
  const BrowserPageEvent({required this.isStart, required this.url});
}

/// Messages sent from page JS through the shared `__bbCall` bridge.
class BrowserJsMessage {
  final String handler;
  final String payload;
  const BrowserJsMessage({required this.handler, required this.payload});
}

/// Navigation errors for main-frame loads.
class BrowserErrorEvent {
  final String url;
  final String description;
  final bool isMainFrame;
  const BrowserErrorEvent({
    required this.url,
    required this.description,
    required this.isMainFrame,
  });
}

/// Back/forward availability changes.
class BrowserHistoryState {
  final bool canGoBack;
  final bool canGoForward;
  const BrowserHistoryState({required this.canGoBack, required this.canGoForward});
}

/// Optional navigation hooks. Only honoured by platforms that can
/// intercept requests (Android). Used for external-protocol handling and
/// per-request ad blocking / video sniffing.
class BrowserWebViewHooks {
  /// Return false to cancel a main-frame navigation (e.g. external
  /// `tel:`/`mailto:` schemes).
  Future<bool> Function(String url)? shouldAllowNavigation;

  /// Returns the JavaScript to inject for [url] at the given moment.
  ///
  /// `atDocumentStart` runs before the page's own scripts; otherwise it runs
  /// once the DOM is parsed. Used for userscripts.
  List<String> Function(String url, {required bool atDocumentStart})?
      userScriptsFor;

  /// Return true to block a resource request (ad-block, video sniffing
  /// side effects happen inside the callback).
  bool Function(String url)? shouldBlockResource;
}

// Keep `Offset` referenced so the dart:ui import stays meaningful for
// implementers that need it (cursor tap coordinates are injected via JS).
typedef BrowserOffset = Offset;


