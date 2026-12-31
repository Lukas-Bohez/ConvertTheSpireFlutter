import 'dart:convert';

import 'package:convert_the_spire_reborn/l10n/app_localizations.dart';
import 'package:convert_the_spire_reborn/src/browser/video/web_video_remote.dart';
import 'package:convert_the_spire_reborn/src/screens/browser/web_video_hud.dart';
import 'package:convert_the_spire_reborn/src/widgets/global_cursor_overlay.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('shows the time and the keys, takes no clicks, goes away again',
      (tester) async {
    final remote = WebVideoRemote(
        send: (_, [__ = 0]) {}, onToggleFill: () {}, onTap: () {});
    var clicks = 0;
    await tester.pumpWidget(MaterialApp(
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Stack(children: [
        Positioned.fill(
            child: GestureDetector(
                behavior: HitTestBehavior.opaque, onTap: () => clicks++)),
        Positioned.fill(child: WebVideoHud(remote: remote, showKeys: true)),
      ]),
    ));
    remote.handleMessage(jsonEncode({
      'p': false, 'b': false, 't': 65, 'd': 3700, 'l': false, 's': true, //
      'x': 1, 'w': 16, 'h': 9, 'r': [0, 0, 800, 600], 'fs': true, 'fl': false,
    }));
    await tester.pump();
    expect(find.textContaining('OK:'), findsNothing);

    remote.showHud(hint: true);
    await tester.pumpAndSettle();
    expect(find.text('0:01:05'), findsOneWidget);
    expect(find.text('1:01:40'), findsOneWidget);
    expect(find.byIcon(Icons.pause_rounded), findsOneWidget);
    expect(find.textContaining('OK:'), findsOneWidget);
    await tester.tapAt(const Offset(400, 580));
    expect(clicks, 1);

    remote.handleKey(CursorKey.right,
        isDown: true, cursorVisible: false, onVideo: false);
    await tester.pump();
    expect(find.text('0:01:15'), findsOneWidget);
    expect(find.byIcon(Icons.fast_forward_rounded), findsOneWidget);
    remote.handleKey(CursorKey.right,
        isDown: false, cursorVisible: false, onVideo: false);

    await tester.pump(const Duration(seconds: 12));
    await tester.pumpAndSettle();
    expect(find.text('1:01:40'), findsNothing);
    await tester.pumpWidget(const SizedBox());
    remote.dispose();
  });
}
