import 'package:convert_the_spire_reborn/src/widgets/global_cursor_overlay.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

const _keys = MethodChannel('com.yourapp/cursor_keys');
const _platform = MethodChannel('convert_the_spire/saf');

Future<void> _key(WidgetTester tester, int code, String action,
    {int repeat = 0}) async {
  await tester.binding.defaultBinaryMessenger.handlePlatformMessage(
    _keys.name,
    _keys.codec.encodeMethodCall(MethodCall('onDpadKey',
        {'keyCode': code, 'action': action, 'repeat': repeat})),
    (_) {},
  );
}

void _tvTest(String name, Future<void> Function(WidgetTester tester) body) {
  testWidgets(name, (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(_platform,
        (call) async => call.method == 'isAndroidTV' ? true : null);
    try {
      await tester.pumpWidget(const MaterialApp(
          home: GlobalCursorOverlay(child: Scaffold(body: SizedBox.expand()))));
      await tester.pump();
      await body(tester);
      await tester.pump(const Duration(seconds: 5));
    } finally {
      debugDefaultTargetPlatformOverride = null;
      GlobalCursorOverlay.registerWebViewCallbacks();
    }
  });
}

void main() {
  _tvTest('the page is offered a key first and can keep it', (tester) async {
    final offered = <(CursorKey, bool)>[];
    final taps = <Offset>[];
    var use = CursorKeyUse.taken;
    GlobalCursorOverlay.registerWebViewCallbacks(
      onTap: (p) async => taps.add(p),
      onKey: (key, {required isDown, required cursorVisible, required position}) {
        offered.add((key, isDown));
        return use;
      },
    );
    await _key(tester, 23, 'down');
    await _key(tester, 23, 'up');
    await _key(tester, 85, 'down');
    expect(offered, [
      (CursorKey.ok, true),
      (CursorKey.ok, false),
      (CursorKey.playPause, true),
    ]);
    expect(taps, isEmpty);

    use = CursorKeyUse.pass;
    await _key(tester, 23, 'down');
    expect(taps, hasLength(1));
    await tester.pump(const Duration(milliseconds: 100));
  });

  _tvTest('a held OK is one click', (tester) async {
    final taps = <Offset>[];
    GlobalCursorOverlay.registerWebViewCallbacks(
        onTap: (p) async => taps.add(p));
    await _key(tester, 23, 'down');
    for (var i = 1; i < 10; i++) {
      await _key(tester, 23, 'down', repeat: i);
    }
    await _key(tester, 23, 'up');
    await tester.pump(const Duration(milliseconds: 100));
    expect(taps, hasLength(1));
  });

  _tvTest('the cursor reaches the bars at the edges', (tester) async {
    var last = Offset.zero;
    GlobalCursorOverlay.registerWebViewCallbacks(
      onMove: (p) => last = p,
      onScroll: (dy, _) async => true,
    );
    final height =
        tester.view.physicalSize.height / tester.view.devicePixelRatio;
    await _key(tester, 20, 'down');
    for (var i = 0; i < 140; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(last.dy, greaterThan(height - 8));
    await _key(tester, 20, 'up');
    await _key(tester, 19, 'down');
    for (var i = 0; i < 140; i++) {
      await tester.pump(const Duration(milliseconds: 16));
    }
    expect(last.dy, lessThan(8));
    await _key(tester, 19, 'up');
    await tester.pumpAndSettle();
  });

  _tvTest('the page can call up the cursor at a video\'s controls',
      (tester) async {
    final moves = <Offset>[];
    final taps = <Offset>[];
    GlobalCursorOverlay.registerWebViewCallbacks(
      onMove: moves.add,
      onTap: (p) async => taps.add(p),
      onKey: (key, {required isDown, required cursorVisible, required position}) =>
          key == CursorKey.down && !cursorVisible && isDown
              ? CursorKeyUse.showCursorLow
              : CursorKeyUse.pass,
    );
    final size = tester.view.physicalSize / tester.view.devicePixelRatio;
    await _key(tester, 20, 'down');
    await _key(tester, 20, 'up');
    await tester.pump();
    expect(moves.single, Offset(size.width / 2, size.height - 36));
    await _key(tester, 23, 'down');
    expect(taps.single, moves.single);
    await tester.pump(const Duration(milliseconds: 100));
  });
}
