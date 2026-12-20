import 'package:convert_the_spire_reborn/src/utils/l10n.dart';
import 'package:convert_the_spire_reborn/src/widgets/track_lists_menu.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  Future<void> pump(WidgetTester tester, {VoidCallback? onPodcast}) =>
      tester.pumpWidget(MaterialApp(
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: Scaffold(
          body: TrackListsMenu(
              onImport: () {}, onExport: () {}, onPodcast: onPodcast),
        ),
      ));

  testWidgets('the podcast entry shows only when it has somewhere to go',
      (tester) async {
    await pump(tester);
    await tester.tap(find.byType(TrackListsMenu));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.podcasts), findsNothing);
  });

  testWidgets('the podcast entry opens the podcast page', (tester) async {
    var opened = 0;
    await pump(tester, onPodcast: () => opened++);
    await tester.tap(find.byType(TrackListsMenu));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.podcasts));
    await tester.pumpAndSettle();
    expect(opened, 1);
  });
}
