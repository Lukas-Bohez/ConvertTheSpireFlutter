import 'package:convert_the_spire_reborn/src/screens/podcast_feed_screen.dart';
import 'package:convert_the_spire_reborn/src/services/podcast_feed.dart';
import 'package:convert_the_spire_reborn/src/services/podcast_library.dart';
import 'package:convert_the_spire_reborn/src/utils/l10n.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  const feedEpisodes = [
    PodcastEpisode(
        title: 'Episode 2',
        url: 'https://cdn.example.com/2.mp3',
        duration: Duration(minutes: 62, seconds: 3)),
    PodcastEpisode(title: 'Episode 1', url: 'https://cdn.example.com/1.mp3'),
  ];
  const feed = PodcastFeed(title: 'The Show', episodes: feedEpisodes);

  Future<void> pump(
    WidgetTester tester, {
    required PodcastFeedLoader loader,
    required Future<void> Function(List<PodcastEpisode>) onAdd,
    Size size = const Size(360, 740),
    Locale locale = const Locale('en'),
    PodcastLibrary? library,
  }) async {
    tester.view.physicalSize = size;
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
          body: PodcastFeedScreen(
              loader: loader, onAdd: onAdd, library: library)),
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

  testWidgets('a feed is remembered; reopening it adds only new episodes',
      (tester) async {
    final library = PodcastLibrary();
    final added = <List<String>>[];
    var current = feed;
    Future<void> openFeed() async {
      await pump(tester,
          loader: (_) async => current,
          onAdd: (eps) async => added.add(eps.map((e) => e.title).toList()),
          library: library);
      await tester.pumpAndSettle();
    }

    await openFeed();
    await tester.enterText(find.byType(TextField), 'https://example.com/f');
    await tester.tap(find.byIcon(Icons.search));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Add all to queue'));
    await tester.pumpAndSettle();
    expect(find.byIcon(Icons.check_circle), findsNWidgets(2));
    expect(find.byType(FilledButton), findsNothing);

    // A new episode appears in the feed; the page is opened again later.
    current = const PodcastFeed(title: 'The Show', episodes: [
      PodcastEpisode(title: 'Episode 3', url: 'https://cdn.example.com/3.mp3'),
      ...feedEpisodes,
    ]);
    await tester.pumpWidget(const SizedBox());
    await openFeed();
    expect(find.byType(InputChip), findsOneWidget);
    await tester.tap(find.byType(InputChip));
    await tester.pumpAndSettle();
    expect(find.text('Add 1 new episodes'), findsOneWidget);
    await tester.tap(find.text('Add 1 new episodes'));
    await tester.pumpAndSettle();
    expect(added.last, ['Episode 3']);
  });

  testWidgets('automatic download starts from the episodes there now',
      (tester) async {
    final library = PodcastLibrary();
    Future<void> openFeed() async {
      await pump(tester,
          loader: (_) async => feed, onAdd: (_) async {}, library: library);
      await tester.pumpAndSettle();
      await tester.enterText(find.byType(TextField), 'https://example.com/f');
      await tester.tap(find.byIcon(Icons.search));
      await tester.pumpAndSettle();
    }

    await openFeed();
    expect(tester.widget<Switch>(find.byType(Switch)).value, isFalse);
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();

    expect(await library.isAuto('https://example.com/f'), isTrue);
    // Nothing is downloaded for the episodes already in the feed.
    expect(await library.baseline('https://example.com/f'),
        {'https://cdn.example.com/2.mp3', 'https://cdn.example.com/1.mp3'});
    expect(await library.queued('https://example.com/f'), isEmpty);

    // Opened again later, the switch is still on; switching off is kept too.
    await tester.pumpWidget(const SizedBox());
    await openFeed();
    expect(tester.widget<Switch>(find.byType(Switch)).value, isTrue);
    await tester.tap(find.byType(Switch));
    await tester.pumpAndSettle();
    expect(await library.isAuto('https://example.com/f'), isFalse);
  });

  testWidgets('a saved feed shows how many episodes are new', (tester) async {
    final library = PodcastLibrary();
    await library.saveFeed('https://example.com/f', 'The Show');
    await library
        .markQueued('https://example.com/f', ['https://cdn.example.com/1.mp3']);
    await library.saveFeed('https://example.com/never', 'Never queued');
    var asked = <String>[];
    await pump(tester, loader: (url) async {
      asked.add(url.toString());
      return feed;
    }, onAdd: (_) async {}, library: library);
    await tester.pumpAndSettle();
    // Episode 2 is not queued, Episode 1 is.
    expect(find.textContaining('The Show  +1'), findsOneWidget);
    // A feed nothing was queued from is not counted, nor even fetched.
    expect(find.textContaining('Never queued  +'), findsNothing);
    expect(asked, ['https://example.com/f']);
  });

  testWidgets('a saved feed that does not answer is left without a number',
      (tester) async {
    final library = PodcastLibrary();
    await library.saveFeed('https://example.com/f', 'The Show');
    await library.markQueued('https://example.com/f', ['x']);
    await pump(tester,
        loader: (_) async => throw const FormatException('down'),
        onAdd: (_) async {},
        library: library);
    await tester.pumpAndSettle();
    expect(find.text('The Show'), findsOneWidget);
    expect(tester.takeException(), isNull);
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
