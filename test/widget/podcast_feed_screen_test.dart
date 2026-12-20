import 'package:convert_the_spire_reborn/src/screens/podcast_feed_screen.dart';
import 'package:convert_the_spire_reborn/src/services/podcast_feed.dart';
import 'package:convert_the_spire_reborn/src/utils/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const feed = PodcastFeed(title: 'The Show', episodes: [
    PodcastEpisode(
        title: 'Episode 2',
        url: 'https://cdn.example.com/2.mp3',
        duration: Duration(minutes: 62, seconds: 3)),
    PodcastEpisode(title: 'Episode 1', url: 'https://cdn.example.com/1.mp3'),
  ]);

  Future<void> pump(
    WidgetTester tester, {
    required PodcastFeedLoader loader,
    required Future<void> Function(List<PodcastEpisode>) onAdd,
    Size size = const Size(360, 740),
    Locale locale = const Locale('en'),
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(body: PodcastFeedScreen(loader: loader, onAdd: onAdd)),
    ));
  }

  testWidgets('loads a feed, lists episodes, adds one or all', (tester) async {
    Uri? asked;
    final added = <List<String>>[];
    await pump(
      tester,
      loader: (url) async {
        asked = url;
        return feed;
      },
      onAdd: (eps) async => added.add(eps.map((e) => e.title).toList()),
    );

    await tester.enterText(find.byType(TextField), 'example.com/feed.xml');
    await tester.tap(find.byIcon(Icons.search));
    await tester.pumpAndSettle();

    expect(asked.toString(), 'https://example.com/feed.xml');
    expect(find.text('The Show'), findsOneWidget);
    expect(find.text('Episode 2'), findsOneWidget);
    expect(find.text('1:02:03'), findsOneWidget);

    await tester.tap(find.byIcon(Icons.add).first);
    await tester.tap(find.text('Add all to queue'));
    expect(added, [
      ['Episode 2'],
      ['Episode 2', 'Episode 1'],
    ]);
  });

  testWidgets('a feed that fails says so', (tester) async {
    await pump(
      tester,
      loader: (_) async => throw const FormatException('nope'),
      onAdd: (_) async {},
    );
    await tester.enterText(find.byType(TextField), 'https://example.com/x');
    await tester.tap(find.byIcon(Icons.search));
    await tester.pumpAndSettle();
    expect(find.text('Could not load this feed'), findsOneWidget);
  });

  testWidgets('a feed without audio says so', (tester) async {
    await pump(
      tester,
      loader: (_) async => const PodcastFeed(title: 'Empty', episodes: []),
      onAdd: (_) async {},
    );
    await tester.enterText(find.byType(TextField), 'https://example.com/x');
    await tester.tap(find.byIcon(Icons.search));
    await tester.pumpAndSettle();
    expect(
        find.text('No episodes with audio found in this feed'), findsOneWidget);
  });

  for (final locale in AppLocalizations.supportedLocales) {
    testWidgets('fits a phone with large text in ${locale.languageCode}',
        (tester) async {
      await pump(
        tester,
        loader: (_) async => feed,
        onAdd: (_) async {},
        locale: locale,
      );
      await tester.enterText(find.byType(TextField), 'https://example.com/x');
      await tester.tap(find.byIcon(Icons.search));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
    });
  }
}
