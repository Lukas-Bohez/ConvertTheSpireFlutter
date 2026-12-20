import 'package:flutter/foundation.dart';
import 'package:url_launcher/url_launcher.dart';

/// Where a web link opens: the app's own browser when there is one to show
/// it in, the system's browser otherwise.
///
/// Set by the home screen while it is on screen. Dialogs and pages pushed on
/// the navigator are not below the home screen in the widget tree, so they
/// cannot find it by looking up; a callback they can always reach is what
/// lets a link in any of them open in the app.
typedef InAppLinkHandler = Future<void> Function(String url);

InAppLinkHandler? _inAppLinkHandler;

/// Called by the home screen: [handler] opens [openLink]'s web links.
void registerInAppLinkHandler(InAppLinkHandler handler) {
  _inAppLinkHandler = handler;
}

/// Called by the home screen when it goes away, if [handler] is still the
/// one registered.
void unregisterInAppLinkHandler(InAppLinkHandler handler) {
  if (_inAppLinkHandler == handler) _inAppLinkHandler = null;
}

/// Whether [url] is a page the in-app browser can show.
bool isWebLink(Uri url) =>
    (url.scheme == 'http' || url.scheme == 'https') && url.host.isNotEmpty;

/// Opens [url] in the app's own browser, so reading a page does not take the
/// user out of the app. Anything that is not a web page (mailto:, a file, a
/// store address) and any web link while the app has no browser to show it
/// in goes to the system, as does one with [external] set, which is for what
/// the user's own browser does better: payments with their saved cards,
/// signing in, and downloading an installer.
///
/// Returns false if nothing could open it.
Future<bool> openLink(Uri url, {bool external = false}) async {
  final handler = _inAppLinkHandler;
  if (!external && handler != null && isWebLink(url)) {
    try {
      await handler(url.toString());
      return true;
    } catch (e) {
      debugPrint('openLink: in-app browser failed for $url: $e');
    }
  }
  try {
    return await launchUrl(url, mode: LaunchMode.externalApplication);
  } catch (e) {
    debugPrint('openLink: could not open $url: $e');
    return false;
  }
}
