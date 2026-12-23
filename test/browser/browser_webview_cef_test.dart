import 'dart:async';

import 'package:convert_the_spire_reborn/src/browser/platform/browser_webview_cef.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// The Linux browser's Dart side, with the native plugin played by the test.
void main() {
  final binding = TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('webview_cef');
  final calls = <MethodCall>[];
  Completer<void>? holdInit;
  var nextBrowser = 1;

  setUp(() {
    calls.clear();
    holdInit = null;
    binding.defaultBinaryMessenger.setMockMethodCallHandler(channel,
        (call) async {
      calls.add(call);
      if (call.method == 'init') await holdInit?.future;
      if (call.method != 'create') return null;
      final id = nextBrowser++;
      return <int>[id, 1000 + id];
    });
  });

  tearDown(() => binding.defaultBinaryMessenger
      .setMockMethodCallHandler(channel, null));

  Iterable<Object?> closed() =>
      calls.where((c) => c.method == 'close').map((c) => c.arguments);

  /// Throws what the handler threw.
  Future<void> fromPlugin(String method, Map<String, Object?> arguments) async {
    ByteData? reply;
    await binding.defaultBinaryMessenger.handlePlatformMessage(
        channel.name,
        channel.codec.encodeMethodCall(MethodCall(method, arguments)),
        (data) => reply = data);
    if (reply != null) channel.codec.decodeEnvelope(reply!);
  }

  // First: CEF starts once per process, with the first tab.
  test('a tab closed while CEF starts leaves no browser behind', () async {
    holdInit = Completer<void>();
    final tab = BrowserCefWebViewAdapter();
    unawaited(tab.loadUrl('https://example.com/').catchError((_) {}));
    while (!calls.any((c) => c.method == 'init')) {
      await Future<void>.delayed(const Duration(milliseconds: 20));
    }

    final disposing = tab.dispose();
    holdInit!.complete();
    await disposing;
    // CEF gets 300 ms to start, and only then the browser is made.
    await Future<void>.delayed(const Duration(milliseconds: 600));

    final created = calls.where((c) => c.method == 'create').length;
    expect(closed(), hasLength(created));
  });

  test('a page event for a closed tab is ignored', () async {
    final id = nextBrowser;
    final tab = BrowserCefWebViewAdapter();
    final events = <Object>[];
    tab.pageEvents.listen(events.add);
    await tab.loadUrl('https://example.com/');
    await tab.dispose();
    expect(closed(), [id]);

    // The page was still loading: CEF reports it after the tab is gone.
    for (final method in ['onLoadStart', 'onLoadEnd']) {
      await fromPlugin(method, {'browserId': id, 'urlId': 'https://a.example/'});
    }
    expect(events, isEmpty);
  });
}
