import 'package:convert_the_spire_reborn/src/services/podcast_auto_downloader.dart';
import 'package:convert_the_spire_reborn/src/services/podcast_feed.dart';
import 'package:convert_the_spire_reborn/src/services/podcast_library.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

PodcastEpisode ep(int n) =>
    PodcastEpisode(title: 'Episode $n', url: 'https://x.example/$n.mp3');

// Feeds list the newest first.
PodcastFeed feedWith(List<int> numbers, {String title = 'Show'}) =>
    PodcastFeed(title: title, episodes: [for (final n in numbers) ep(n)]);

void main() {
  const url = 'https://x.example/feed.xml';
  late PodcastLibrary library;
  late List<List<String>> handed;

  setUp(() {
    SharedPreferences.resetStatic();
    SharedPreferences.setMockInitialValues({});
    library = PodcastLibrary();
    handed = [];
  });

  PodcastAutoDownloader make(
    Future<PodcastFeed> Function(Uri) loader, {
    int max = 5,
    Future<void> Function(String, List<PodcastEpisode>)? onNew,
  }) =>
      PodcastAutoDownloader(
        library: library,
        loader: loader,
        maxPerFeedPerCheck: max,
        onNewEpisodes: onNew ??
            (title, episodes) async => handed.add([
                  for (final e in episodes) e.title,
                ]),
      );

  test('does nothing for a feed that is not switched on', () async {
    await library.saveFeed(url, 'Show');
    var loaded = 0;
    final d = make((_) async {
      loaded++;
      return feedWith([3, 2, 1]);
    });
    expect(await d.checkAll(), 0);
    expect(loaded, 0);
    expect(handed, isEmpty);
  });

  test('switching on skips the episodes there already, takes later ones',
      () async {
    await library.saveFeed(url, 'Show');
    await library.setAuto(url, true,
        currentEpisodes: feedWith([3, 2, 1]).episodes.map((e) => e.url));

    var feed = feedWith([3, 2, 1]);
    final d = make((_) async => feed);
    expect(await d.checkAll(), 0);

    feed = feedWith([5, 4, 3, 2, 1]);
    expect(await d.checkAll(), 2);
    expect(handed, [
      ['Episode 4', 'Episode 5'], // oldest first
    ]);

    // Handled once; the next check finds nothing new.
    expect(await d.checkAll(), 0);
    expect(handed, hasLength(1));
  });

  test('a flood is spread over several checks', () async {
    await library.saveFeed(url, 'Show');
    await library.setAuto(url, true, currentEpisodes: const []);
    final d = make((_) async => feedWith([7, 6, 5, 4, 3, 2, 1]), max: 3);
    expect(await d.checkAll(), 3);
    expect(await d.checkAll(), 3);
    expect(await d.checkAll(), 1);
    expect(await d.checkAll(), 0);
    expect(handed.expand((b) => b).toList(), [
      for (var n = 1; n <= 7; n++) 'Episode $n',
    ]);
  });

  test('an episode is retried when handing it on failed', () async {
    await library.saveFeed(url, 'Show');
    await library.setAuto(url, true, currentEpisodes: const []);
    var fail = true;
    final d = make(
      (_) async => feedWith([1]),
      onNew: (title, episodes) async {
        if (fail) throw StateError('queue not ready');
        handed.add([for (final e in episodes) e.title]);
      },
    );
    expect(await d.checkAll(), 0);
    fail = false;
    expect(await d.checkAll(), 1);
    expect(handed, [
      ['Episode 1'],
    ]);
  });

  test('a broken feed does not stop the others', () async {
    const other = 'https://y.example/feed.xml';
    await library.saveFeed(url, 'Broken');
    await library.saveFeed(other, 'Fine');
    await library.setAuto(url, true);
    await library.setAuto(other, true);
    final d = make((u) async {
      if (u.toString() == url) throw Exception('down');
      return feedWith([1], title: 'Fine');
    });
    expect(await d.checkAll(), 1);
    expect(handed, [
      ['Episode 1'],
    ]);
  });

  test('two checks at once share one run', () async {
    await library.saveFeed(url, 'Show');
    await library.setAuto(url, true);
    var loads = 0;
    final d = make((_) async {
      loads++;
      await Future<void>.delayed(const Duration(milliseconds: 20));
      return feedWith([1]);
    });
    final results = await Future.wait([d.checkAll(), d.checkAll()]);
    expect(results, [1, 1]);
    expect(loads, 1);
  });

  test('removing a feed forgets its switch and starting point', () async {
    await library.saveFeed(url, 'Show');
    await library.setAuto(url, true, currentEpisodes: ['a']);
    expect(await library.isAuto(url), isTrue);
    expect(await library.baseline(url), {'a'});
    await library.removeFeed(url);
    expect(await library.isAuto(url), isFalse);
    expect(await library.baseline(url), isEmpty);
    expect(await library.autoFeeds(), isEmpty);
  });

  test('old episodes with a new audio link are not downloaded again', () async {
    PodcastFeed served(String token, List<int> numbers) =>
        PodcastFeed(title: 'Show', episodes: [
          for (final n in numbers)
            PodcastEpisode(
                title: 'Episode $n',
                url: 'https://x.example/$n.mp3?t=$token',
                guid: 'show-$n'),
        ]);
    await library.saveFeed(url, 'Show');
    // Remembered by link only, as 16.4.5 did.
    await library.setAuto(url, true,
        currentEpisodes: served('a', [2, 1]).episodes.map((e) => e.url));
    var feed = served('a', [2, 1]);
    final d = make((_) async => feed);
    expect(await d.checkAll(), 0);
    feed = served('b', [3, 2, 1]);
    expect(await d.checkAll(), 1);
    feed = served('c', [3, 2, 1]);
    expect(await d.checkAll(), 0);
    expect(handed, [
      ['Episode 3'],
    ]);
  });

  test('switching off stops the downloads', () async {
    await library.saveFeed(url, 'Show');
    await library.setAuto(url, true);
    await library.setAuto(url, false);
    final d = make((_) async => feedWith([1]));
    expect(await d.checkAll(), 0);
  });
}
