import 'dart:ffi';
import 'dart:io';
import 'dart:typed_data';

import 'package:convert_the_spire_reborn/main.dart' as app;
import 'package:convert_the_spire_reborn/src/screens/browser/browser_toolbar.dart';
import 'package:convert_the_spire_reborn/src/screens/browser/web_video_hud.dart';
import 'package:convert_the_spire_reborn/src/screens/browser_screen.dart';
import 'package:convert_the_spire_reborn/src/screens/home_screen.dart';
import 'package:convert_the_spire_reborn/src/widgets/immersive.dart';
import 'package:ffi/ffi.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:win32/win32.dart';
import 'package:window_manager/window_manager.dart';

/// Watching a video on a web page in the whole app, on Windows and Linux: a
/// player in an iframe of another site (as on most video sites) is found,
/// fills the window on its button, pauses on Space, and Esc brings the page
/// and the app's bars back; F11 shows the page alone; and the player's own
/// full-screen button takes the app along.
///
/// The player reports what happens to it to the test's own server. Keys are
/// given to the app or posted to its own focused window, never typed through
/// the system. Settings and data are a sandbox of their own.
///
///   flutter test -d windows integration_test/browser_video_test.dart
///   flutter test -d linux integration_test/browser_video_test.dart
void main() {
  if (!Platform.isWindows && !Platform.isLinux) return;
  final binding = IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  binding.framePolicy = LiveTestWidgetsFlutterBindingFramePolicy.fullyLive;

  testWidgets('a web video, full screen and back', (tester) async {
    final events = <String>[];
    final sound = _silence(60);
    // Two addresses, so two sites to the browser.
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    // It would forbid the page to show the player.
    server.defaultResponseHeaders.removeAll('x-frame-options');
    server.listen((req) async {
      switch (req.uri.path) {
        case '/log':
          events.add(req.uri.query.split('&t=').first);
          req.response.statusCode = 204;
        case '/sound.wav':
          req.response.headers.contentType = ContentType('audio', 'wav');
          req.response.add(sound);
        case '/player':
          req.response.headers.contentType = ContentType.html;
          req.response.write(_player);
        default:
          req.response.headers.contentType = ContentType.html;
          req.response.write(_page.replaceAll('PORT', '${server.port}'));
      }
      await req.response.close();
    });

    final sandbox = await Directory.systemTemp.createTemp('browser_app');
    PathProviderPlatform.instance = _SandboxPaths(sandbox.path);
    final version = (await PackageInfo.fromPlatform()).version;
    SharedPreferences.setMockInitialValues({
      'onboardingSeenVersion': version,
      'whats_new_last_shown_version': version,
      'onboarding_step': 4,
      'use_dht': false,
      'use_pex': false,
      'use_lpd': false,
    });

    Future<void> hold(int ms) async {
      final end = DateTime.now().add(Duration(milliseconds: ms));
      while (DateTime.now().isBefore(end)) {
        await tester.pump(const Duration(milliseconds: 16));
      }
    }

    Future<void> waitFor(bool Function() done, String what,
        {int seconds = 30}) async {
      final end = DateTime.now().add(Duration(seconds: seconds));
      while (!done()) {
        if (DateTime.now().isAfter(end)) {
          // ignore: avoid_print
          print('STEP TIMEOUT $what');
          fail('timed out waiting for $what; the page reported: $events');
        }
        await hold(100);
      }
    }

    bool has(int mark, String prefix) =>
        events.sublist(mark).any((e) => e.startsWith(prefix));
    void step(String what) {
      // ignore: avoid_print
      print('STEP $what');
    }

    // The app sets its own error handlers; the test binding needs its own
    // back at the end.
    final errorWidgetBuilder = ErrorWidget.builder;
    final onFlutterError = FlutterError.onError;
    try {
      await app.main();
      await waitFor(() => find.byType(HomeScreen).evaluate().isNotEmpty,
          'the home screen',
          seconds: 60);
      await hold(1500);
      tester
          .state<HomeScreenState>(find.byType(HomeScreen))
          .openPage('browser.tab');
      await hold(1500);
      // The first address right away, before the web view is up.
      BrowserScreen.navigate('http://127.0.0.1:${server.port}/page');
      await waitFor(() => has(0, 'ready'), 'the player to load');
      final fill = find.byIcon(Icons.smart_display_rounded);
      await waitFor(() => fill.evaluate().isNotEmpty, 'the video to be found');
      step('video found in the iframe');

      final view = tester.getRect(find.byType(WebVideoHud));
      final mouse = TestPointer(7, PointerDeviceKind.mouse);
      Future<void> click(Offset at) async {
        await tester.sendEventToBinding(mouse.hover(at));
        await hold(100);
        await tester.sendEventToBinding(mouse.down(at));
        await hold(60);
        await tester.sendEventToBinding(mouse.up());
      }

      Future<void> key(LogicalKeyboardKey key) async {
        final focus = Platform.isWindows ? _focusedWindowOfThisApp() : 0;
        if (focus != 0 && !_className(focus).startsWith('FLUTTER')) {
          final vk = switch (key) {
            LogicalKeyboardKey.escape => VK_ESCAPE,
            LogicalKeyboardKey.space => VK_SPACE,
            _ => VK_F11,
          };
          step('key goes to the page');
          _postKey(focus, vk, down: true);
          _postKey(focus, vk, down: false);
        } else {
          await tester.sendKeyEvent(key);
        }
        await hold(300);
      }

      // A click plays it.
      var mark = events.length;
      await click(view.topCenter + const Offset(0, 120));
      await waitFor(() => has(mark, 'playing'), 'a click to play the video');
      await hold(1500);
      expect(events.where((e) => e == 'click'), hasLength(1),
          reason: 'one click, not two');
      step('plays');

      // The app's button: the video fills the window.
      final small = tester.getSize(find.byType(WebVideoHud));
      mark = events.length;
      await tester.tap(fill);
      await waitFor(() => Immersive.browser.value, 'full screen');
      await waitFor(() => has(mark, 'size='), 'the player to grow');
      await hold(2500);
      expect(find.byType(BrowserToolbar), findsNothing);
      expect(await windowManager.isFullScreen(), isTrue);
      final whole = tester.getSize(find.byType(WebVideoHud));
      expect(whole.height, greaterThan(small.height));
      expect(whole, tester.view.physicalSize / tester.view.devicePixelRatio,
          reason: 'nothing of the app is left around the page');
      final size = events.lastWhere((e) => e.startsWith('size='));
      step('filled: $size in $whole');
      expect(double.parse(size.substring(5).split('x').last),
          closeTo(whole.height, 3),
          reason: 'the player is as high as the window');

      mark = events.length;
      await key(LogicalKeyboardKey.space);
      await waitFor(() => has(mark, 'pause'), 'Space to pause');
      mark = events.length;
      await key(LogicalKeyboardKey.space);
      await waitFor(() => has(mark, 'playing'), 'Space to play on');
      step('Space pauses and plays');

      mark = events.length;
      await key(LogicalKeyboardKey.escape);
      await waitFor(() => !Immersive.browser.value, 'Esc to leave');
      await hold(2500);
      expect(find.byType(BrowserToolbar), findsOneWidget);
      expect(await windowManager.isFullScreen(), isFalse);
      expect(tester.getSize(find.byType(WebVideoHud)), small);
      expect(has(mark, 'pause'), isFalse, reason: 'it plays on');
      expect(has(0, 'ready=2'), isFalse, reason: 'the page was not reloaded');
      step('Esc: page and bars are back');

      // The page alone.
      await key(LogicalKeyboardKey.f11);
      await waitFor(() => Immersive.browser.value, 'F11: page full screen');
      await hold(1500);
      expect(find.byType(BrowserToolbar), findsNothing);
      await key(LogicalKeyboardKey.f11);
      await waitFor(() => !Immersive.browser.value, 'F11 to leave');
      await hold(2000);
      step('F11 in and out');

      // The player's own full screen (its lower half, see _player).
      mark = events.length;
      await click(view.topCenter + const Offset(0, 320));
      await waitFor(
          () => has(mark, 'fullscreen=true'), "the site's full screen");
      await waitFor(() => Immersive.browser.value, 'the app to follow');
      await hold(2000);
      expect(find.byType(BrowserToolbar), findsNothing);
      step("the site's own full screen");
      await key(LogicalKeyboardKey.escape);
      await waitFor(() => has(mark, 'fullscreen=false'), 'to leave it');
      await waitFor(() => !Immersive.browser.value, 'the bars to return');
      await hold(2000);
      expect(find.byType(BrowserToolbar), findsOneWidget);
      expect(await windowManager.isFullScreen(), isFalse);
      step('and back');
    } finally {
      ErrorWidget.builder = errorWidgetBuilder;
      FlutterError.onError = onFlutterError;
      await server.close(force: true);
    }
  }, timeout: const Timeout(Duration(minutes: 4)));
}

/// [seconds] of silence: a media file every browser plays.
Uint8List _silence(int seconds) {
  const rate = 8000;
  final size = rate * seconds;
  final out = ByteData(44 + size);
  void text(int at, String s) {
    for (var i = 0; i < s.length; i++) {
      out.setUint8(at + i, s.codeUnitAt(i));
    }
  }

  text(0, 'RIFF');
  out.setUint32(4, 36 + size, Endian.little);
  text(8, 'WAVEfmt ');
  out.setUint32(16, 16, Endian.little);
  out.setUint16(20, 1, Endian.little);
  out.setUint16(22, 1, Endian.little);
  out.setUint32(24, rate, Endian.little);
  out.setUint32(28, rate, Endian.little);
  out.setUint16(32, 1, Endian.little);
  out.setUint16(34, 8, Endian.little);
  text(36, 'data');
  out.setUint32(40, size, Endian.little);
  final bytes = out.buffer.asUint8List();
  bytes.fillRange(44, bytes.length, 128);
  return bytes;
}

/// The player in a frame of another site, in a box that would hold back a
/// fixed element.
const _page = '''<!doctype html><title>Video test</title>
<style>body{margin:0;background:#223}div{transform:translateZ(0);overflow:hidden}
iframe{display:block;border:0;margin:0 auto;width:640px;height:400px}</style>
<div><iframe allowfullscreen allow="autoplay; fullscreen"
src="http://localhost:PORT/player"></iframe></div>''';

/// A click on its upper half plays or pauses, on its lower half goes to full
/// screen and back.
const _player = '''<!doctype html><style>body{margin:0;background:#000}
#p,video{width:100%;height:100vh;display:block}</style>
<div id="p"><video src="/sound.wav"></video></div><script>
function log(s){new Image().src='/log?'+s+'&t='+Date.now()+Math.random();}
var v=document.querySelector('video'),p=document.getElementById('p');
['playing','pause','seeked'].forEach(function(n){v.addEventListener(n,function(){log(n);});});
addEventListener('resize',function(){log('size='+innerWidth+'x'+innerHeight);});
document.addEventListener('fullscreenchange',function(){log('fullscreen='+!!document.fullscreenElement);});
p.addEventListener('click',function(e){log('click');
if(e.clientY>innerHeight/2){document.fullscreenElement?document.exitFullscreen():p.requestFullscreen();}
else{v.paused?v.play():v.pause();}});
addEventListener('load',function(){log('ready');});
</script>''';

/// The window of this process that has the keyboard: the web view's own
/// window once the page is clicked.
int _focusedWindowOfThisApp() {
  final pid = GetCurrentProcessId();
  final cls = 'FLUTTER_RUNNER_WIN32_WINDOW'.toNativeUtf16();
  final pidOut = calloc<Uint32>();
  final info = calloc<GUITHREADINFO>()..ref.cbSize = sizeOf<GUITHREADINFO>();
  try {
    var hwnd = 0;
    while (true) {
      hwnd = FindWindowEx(0, hwnd, cls, nullptr);
      if (hwnd == 0) return 0;
      final tid = GetWindowThreadProcessId(hwnd, pidOut);
      if (pidOut.value != pid) continue;
      if (GetGUIThreadInfo(tid, info) == 0) return 0;
      return info.ref.hwndFocus;
    }
  } finally {
    calloc.free(cls);
    calloc.free(pidOut);
    calloc.free(info);
  }
}

void _postKey(int hwnd, int vk, {required bool down}) {
  final scan = MapVirtualKey(vk, MAPVK_VK_TO_VSC);
  final extended = vk != VK_RETURN;
  var lParam = 1 | (scan << 16) | (extended ? 1 << 24 : 0);
  if (!down) lParam |= (1 << 30) | (1 << 31);
  // The app's message loop makes the WM_CHAR of Enter itself.
  PostMessage(hwnd, down ? WM_KEYDOWN : WM_KEYUP, vk, lParam);
}

String _className(int hwnd) {
  final buf = wsalloc(256);
  try {
    GetClassName(hwnd, buf, 256);
    return buf.toDartString();
  } finally {
    free(buf);
  }
}

class _SandboxPaths extends PathProviderPlatform {
  _SandboxPaths(this.root);

  final String root;

  String _dir(String name) {
    final dir = Directory(p.join(root, name))..createSync(recursive: true);
    return dir.path;
  }

  @override
  Future<String?> getTemporaryPath() async => _dir('temp');
  @override
  Future<String?> getApplicationSupportPath() async => _dir('support');
  @override
  Future<String?> getLibraryPath() async => _dir('library');
  @override
  Future<String?> getApplicationDocumentsPath() async => _dir('documents');
  @override
  Future<String?> getApplicationCachePath() async => _dir('cache');
  @override
  Future<String?> getDownloadsPath() async => _dir('downloads');
}
