import 'package:convert_the_spire_reborn/src/services/podcast_library.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  test('remembers feeds, most recent first, without duplicates', () async {
    final lib = PodcastLibrary();
    await lib.saveFeed('https://a.example/feed', 'A');
    await lib.saveFeed('https://b.example/feed', 'B');
    await lib.saveFeed('https://a.example/feed', 'A again');
    final feeds = await lib.feeds();
    expect(feeds.map((f) => f.url),
        ['https://a.example/feed', 'https://b.example/feed']);
    expect(feeds.first.title, 'A again');
  });

  test('keeps only the newest ${PodcastLibrary.maxFeeds} feeds', () async {
    final lib = PodcastLibrary();
    for (var i = 0; i < PodcastLibrary.maxFeeds + 5; i++) {
      await lib.saveFeed('https://x.example/$i', '$i');
    }
    final feeds = await lib.feeds();
    expect(feeds, hasLength(PodcastLibrary.maxFeeds));
    expect(feeds.first.url, 'https://x.example/${PodcastLibrary.maxFeeds + 4}');
  });

  test('remembers what was queued per feed, and forgets with the feed',
      () async {
    final lib = PodcastLibrary();
    await lib.saveFeed('https://a.example/feed', 'A');
    await lib.markQueued('https://a.example/feed', ['1.mp3', '2.mp3']);
    await lib.markQueued('https://a.example/feed', ['2.mp3', '3.mp3']);
    await lib.markQueued('https://b.example/feed', ['9.mp3']);
    expect(await lib.queued('https://a.example/feed'),
        {'1.mp3', '2.mp3', '3.mp3'});
    expect(await lib.queued('https://b.example/feed'), {'9.mp3'});

    await lib.removeFeed('https://a.example/feed');
    expect(await lib.queued('https://a.example/feed'), isEmpty);
    expect(await lib.queued('https://b.example/feed'), {'9.mp3'});
    expect(await lib.feeds(), isEmpty);
  });

  test('changes made at the same time are all kept', () async {
    // The screen and the automatic downloader each have their own library.
    final screen = PodcastLibrary();
    final downloader = PodcastLibrary();
    const url = 'https://a.example/feed';
    await screen.saveFeed(url, 'A');
    await screen.setAuto(url, true);
    await Future.wait([
      downloader.markQueued(url, ['1.mp3']),
      screen.setAuto(url, false),
      downloader.markQueued(url, ['2.mp3']),
    ]);
    expect(await screen.isAuto(url), isFalse);
    expect(await screen.queued(url), {'1.mp3', '2.mp3'});
  });

  test('damaged stored data is treated as empty', () async {
    SharedPreferences.setMockInitialValues({'podcast_library_v1': '{not json'});
    final lib = PodcastLibrary();
    expect(await lib.feeds(), isEmpty);
    await lib.saveFeed('https://a.example/feed', 'A');
    expect((await lib.feeds()).single.url, 'https://a.example/feed');
  });
}
