import 'dart:convert';
import 'dart:ui';

import 'package:convert_the_spire_reborn/src/browser/video/web_video_remote.dart';
import 'package:convert_the_spire_reborn/src/browser/video/web_video_script.dart';
import 'package:convert_the_spire_reborn/src/widgets/global_cursor_overlay.dart';
import 'package:flutter_test/flutter_test.dart';

/// The remote with a page that answers nothing: [sent] is what it was told.
class _Rig {
  _Rig() {
    remote = WebVideoRemote(
      send: (command, [value = 0]) => sent.add((command, value)),
      onToggleFill: () => fills++,
      onTap: () => taps++,
      clock: () => now,
    );
  }

  late final WebVideoRemote remote;
  final sent = <(String, num)>[];
  int fills = 0;
  int taps = 0;
  DateTime now = DateTime(2026, 1, 1);

  void page({
    bool playing = true,
    double at = 100,
    double length = 1440,
    bool started = true,
    bool siteFullscreen = false,
    bool filled = false,
  }) {
    remote.handleMessage(jsonEncode({
      'p': playing,
      'b': false,
      't': at,
      'd': length,
      'l': false,
      's': started,
      'x': 1,
      'w': 1920,
      'h': 1080,
      'r': [100, 50, 640, 360],
      'fs': siteFullscreen,
      'fl': filled,
    }));
  }

  CursorKeyUse key(CursorKey key,
          {bool down = true, bool cursor = false, bool onVideo = false}) =>
      remote.handleKey(key,
          isDown: down, cursorVisible: cursor, onVideo: onVideo);

  CursorKeyUse press(CursorKey k, {bool cursor = false, bool onVideo = false}) {
    final use = key(k, cursor: cursor, onVideo: onVideo);
    key(k, down: false, cursor: cursor, onVideo: onVideo);
    return use;
  }

  Future<void> pass(WidgetTester tester, Duration time) async {
    const step = Duration(milliseconds: 20);
    for (var t = Duration.zero; t < time; t += step) {
      now = now.add(step);
      await tester.pump(step);
    }
  }
}

void rigTest(String name, Future<void> Function(WidgetTester, _Rig) body) {
  testWidgets(name, (tester) async {
    final rig = _Rig();
    await body(tester, rig);
    rig.remote.dispose();
  });
}

void main() {
  rigTest('without a video every key stays with the cursor', (tester, rig) async {
    for (final key in CursorKey.values) {
      expect(rig.press(key, onVideo: true), CursorKeyUse.pass, reason: '$key');
    }
    expect(rig.sent, isEmpty);
  });

  rigTest('OK pauses and resumes a video that fills the screen',
      (tester, rig) async {
    rig.page(siteFullscreen: true);
    expect(rig.press(CursorKey.ok), CursorKeyUse.taken);
    expect(rig.sent.single.$1, 'pause');
    rig.press(CursorKey.ok);
    expect(rig.sent.last.$1, 'play', reason: 'before the page has answered');
    expect(rig.remote.hudVisible, isTrue);
    expect(rig.taps, 0);
  });

  rigTest('OK clicks when the cursor is on screen, also over a full screen',
      (tester, rig) async {
    rig.page(siteFullscreen: true);
    expect(rig.press(CursorKey.ok, cursor: true), CursorKeyUse.pass);
    expect(rig.sent, isEmpty);
  });

  rigTest('presses in a row are one jump', (tester, rig) async {
    rig.page(siteFullscreen: true, playing: false);
    rig.press(CursorKey.right);
    rig.press(CursorKey.right);
    rig.press(CursorKey.right);
    rig.press(CursorKey.left);
    expect(rig.remote.seekTarget, const Duration(seconds: 120));
    expect(rig.sent, isEmpty);
    await rig.pass(tester, const Duration(milliseconds: 600));
    expect(rig.sent, [('seekTo', 120.0)]);
    expect(rig.remote.seekTarget, isNull);
    expect(rig.remote.position, const Duration(seconds: 120));
  });

  rigTest('a report from before the jump does not undo it', (tester, rig) async {
    rig.page(siteFullscreen: true, playing: false);
    rig.press(CursorKey.right);
    await rig.pass(tester, const Duration(milliseconds: 500));
    rig.page(siteFullscreen: true, playing: false); // still says 100
    rig.press(CursorKey.right);
    await rig.pass(tester, const Duration(milliseconds: 500));
    expect(rig.sent.map((s) => s.$2), [110.0, 120.0]);
    await rig.pass(tester, const Duration(seconds: 3));
    rig.page(siteFullscreen: true, playing: false, at: 30);
    expect(rig.remote.position, const Duration(seconds: 30),
        reason: 'later on the page is believed again');
  });

  rigTest('holding a key skips on, faster, and jumps once', (tester, rig) async {
    rig.page(siteFullscreen: true, playing: false);
    rig.key(CursorKey.right);
    await rig.pass(tester, const Duration(seconds: 1));
    final first = rig.remote.seekTarget!;
    await rig.pass(tester, const Duration(seconds: 2));
    final second = rig.remote.seekTarget!;
    expect(first, greaterThan(const Duration(seconds: 120)));
    expect(second - first, greaterThan((first - const Duration(seconds: 100)) * 2));
    expect(rig.sent, isEmpty);
    rig.key(CursorKey.right, down: false);
    await rig.pass(tester, const Duration(milliseconds: 600));
    expect(rig.sent, hasLength(1));
  });

  rigTest('a skip stays within the video', (tester, rig) async {
    rig.page(siteFullscreen: true, playing: false, at: 5, length: 60);
    rig.press(CursorKey.left);
    expect(rig.remote.seekTarget, Duration.zero);
    rig.press(CursorKey.next);
    expect(rig.remote.seekTarget, const Duration(seconds: 60));
  });

  rigTest('a lost key-up does not skip to the end', (tester, rig) async {
    rig.page(siteFullscreen: true, playing: false, length: 100000);
    rig.key(CursorKey.right);
    await rig.pass(tester, const Duration(seconds: 25));
    expect(rig.sent, hasLength(1));
  });

  rigTest('up and down bring the cursor, which then has the arrows',
      (tester, rig) async {
    rig.page(siteFullscreen: true);
    expect(rig.press(CursorKey.up), CursorKeyUse.showCursor);
    expect(rig.press(CursorKey.down), CursorKeyUse.showCursorLow);
    for (final key in [
      CursorKey.up,
      CursorKey.down,
      CursorKey.left,
      CursorKey.right
    ]) {
      expect(rig.press(key, cursor: true), CursorKeyUse.pass);
    }
    expect(rig.remote.seekTarget, isNull);
  });

  rigTest('in the page the arrows are the cursor\'s', (tester, rig) async {
    rig.page();
    expect(rig.press(CursorKey.left), CursorKeyUse.pass);
    expect(rig.press(CursorKey.down), CursorKeyUse.pass);
    expect(rig.press(CursorKey.pageDown), CursorKeyUse.pass);
    expect(rig.press(CursorKey.ok), CursorKeyUse.pass,
        reason: 'the cursor is somewhere else');
  });

  rigTest('in the page OK on the video: hidden cursor pauses, seen one clicks',
      (tester, rig) async {
    rig.page();
    rig.press(CursorKey.ok, onVideo: true);
    expect(rig.sent.single.$1, 'pause');
    rig.press(CursorKey.ok, onVideo: true, cursor: true);
    expect(rig.taps, 1);
    expect(rig.sent, hasLength(1));
  });

  rigTest('a video that never played gets the click it waits for',
      (tester, rig) async {
    rig.page(playing: false, started: false, at: 0);
    rig.press(CursorKey.ok, onVideo: true);
    expect(rig.taps, 1);
    expect(rig.sent, isEmpty);
    expect(rig.press(CursorKey.playPause), CursorKeyUse.pass);
  });

  rigTest('holding OK on the video is full screen, not a click',
      (tester, rig) async {
    rig.page();
    rig.key(CursorKey.ok, onVideo: true);
    await rig.pass(tester, const Duration(milliseconds: 800));
    expect(rig.fills, 1);
    rig.key(CursorKey.ok, down: false, onVideo: true);
    expect(rig.sent, isEmpty);
    expect(rig.taps, 0);
  });

  rigTest('media keys work wherever the cursor is', (tester, rig) async {
    rig.page();
    expect(rig.press(CursorKey.playPause, cursor: true), CursorKeyUse.taken);
    expect(rig.press(CursorKey.play), CursorKeyUse.taken);
    expect(rig.press(CursorKey.stop), CursorKeyUse.taken);
    expect(rig.sent.map((s) => s.$1), ['pause', 'play', 'pause']);
    rig.press(CursorKey.fastForward);
    await rig.pass(tester, const Duration(milliseconds: 600));
    expect(rig.sent.last.$1, 'seekTo');
  });

  rigTest('the time runs on between the page\'s reports', (tester, rig) async {
    rig.page(at: 100);
    rig.now = rig.now.add(const Duration(seconds: 3));
    expect(rig.remote.position, const Duration(seconds: 103));
    rig.page(at: 103, playing: false);
    rig.now = rig.now.add(const Duration(seconds: 3));
    expect(rig.remote.position, const Duration(seconds: 103));
  });

  rigTest('another page forgets the video and a jump not made yet',
      (tester, rig) async {
    rig.page(siteFullscreen: true);
    rig.press(CursorKey.right);
    rig.remote.reset();
    await rig.pass(tester, const Duration(seconds: 1));
    expect(rig.sent, isEmpty);
    expect(rig.remote.fillsScreen, isFalse);
    expect(rig.remote.hudVisible, isFalse);
  });

  rigTest('messages that are not ours are harmless', (tester, rig) async {
    for (final text in ['', 'x', '[]', '{}', '{"r":[1]}', '{"r":"a","p":1}']) {
      expect(rig.remote.handleMessage(text), isNull);
      expect(rig.remote.state, isNull);
    }
    expect(rig.remote.handleMessage('{"event":"blocked"}'), 'blocked');
  });

  test('covers says whether a point is on the video', () {
    final rig = _Rig()..page();
    expect(rig.remote.covers(const Offset(200, 100)), isTrue);
    expect(rig.remote.covers(const Offset(10, 10)), isFalse);
    expect(rig.remote.covers(null), isFalse);
  });

  test('video times', () {
    expect(formatVideoTime(const Duration(seconds: 63)), '1:03');
    expect(formatVideoTime(const Duration(seconds: 3723)), '1:02:03');
    expect(
        formatVideoTime(const Duration(seconds: 63),
            longest: const Duration(hours: 2)),
        '0:01:03');
  });

  test('a command is one harmless expression where the script is missing', () {
    expect(webVideoCommand('seekTo', 12.5),
        'window.__bbVideo && window.__bbVideo("seekTo", 12.5);');
  });
}
