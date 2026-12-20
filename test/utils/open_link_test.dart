import 'package:convert_the_spire_reborn/src/utils/open_link.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter/services.dart';

/// Stands in for the system: records what it was asked to open.
class _System {
  final opened = <String>[];

  Future<Object?> call(MethodCall call) async {
    if (call.method == 'launch') {
      opened.add((call.arguments as Map)['url'] as String);
      return true;
    }
    return null;
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final system = _System();
  final inApp = <String>[];
  Future<void> handler(String url) async => inApp.add(url);

  setUp(() {
    system.opened.clear();
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
            const MethodChannel('plugins.flutter.io/url_launcher'),
            system.call);
    inApp.clear();
    registerInAppLinkHandler(handler);
  });

  tearDown(() => unregisterInAppLinkHandler(handler));

  test('a web page opens in the app', () async {
    expect(await openLink(Uri.parse('https://quizthespire.com/guide')), isTrue);
    expect(inApp, ['https://quizthespire.com/guide']);
    expect(system.opened, isEmpty);
  });

  test('external: true goes to the system browser', () async {
    await openLink(Uri.parse('https://buymeacoffee.com/x'), external: true);
    expect(inApp, isEmpty);
    expect(system.opened, ['https://buymeacoffee.com/x']);
  });

  test('what is not a web page goes to the system', () async {
    for (final url in [
      'mailto:a@b.c',
      'file:///tmp/x',
      'market://details?id=a'
    ]) {
      await openLink(Uri.parse(url));
    }
    expect(inApp, isEmpty);
    expect(system.opened.length, 3);
  });

  test('without a browser to show it in, the system opens it', () async {
    unregisterInAppLinkHandler(handler);
    await openLink(Uri.parse('https://example.org/'));
    expect(system.opened, ['https://example.org/']);
  });

  test('a browser that fails does not lose the link', () async {
    unregisterInAppLinkHandler(handler);
    registerInAppLinkHandler((_) async => throw StateError('no webview'));
    expect(await openLink(Uri.parse('https://example.org/')), isTrue);
    expect(system.opened, ['https://example.org/']);
  });

  test('isWebLink wants a host', () {
    expect(isWebLink(Uri.parse('https://a.b')), isTrue);
    expect(isWebLink(Uri.parse('http://a.b/x')), isTrue);
    expect(isWebLink(Uri.parse('https:///x')), isFalse);
    expect(isWebLink(Uri.parse('ftp://a.b')), isFalse);
  });
}
