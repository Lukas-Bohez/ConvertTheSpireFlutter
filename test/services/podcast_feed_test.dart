import 'package:convert_the_spire_reborn/src/services/podcast_feed.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

const _rss = '''<?xml version="1.0" encoding="UTF-8"?>
<rss version="2.0" xmlns:itunes="http://www.itunes.com/dtds/podcast-1.0.dtd">
  <channel>
    <title>The Show</title>
    <item>
      <title>Episode 2</title>
      <pubDate>Mon, 02 Jan 2023 00:00:00 GMT</pubDate>
      <itunes:duration>1:02:03</itunes:duration>
      <enclosure url="https://cdn.example.com/2.mp3" type="audio/mpeg" length="1"/>
    </item>
    <item>
      <title>Episode 1</title>
      <itunes:duration>754</itunes:duration>
      <enclosure url="http://cdn.example.com/1.mp3" type="audio/mpeg"/>
    </item>
    <item><title>Text only post</title></item>
    <item>
      <title>Odd link</title>
      <enclosure url="file:///etc/passwd"/>
    </item>
  </channel>
</rss>''';

void main() {
  test('reads title, episodes, durations and dates from an RSS feed', () {
    final feed = parsePodcastFeed(_rss);
    expect(feed.title, 'The Show');
    expect(feed.episodes.map((e) => e.title), ['Episode 2', 'Episode 1']);
    expect(feed.episodes[0].url, 'https://cdn.example.com/2.mp3');
    expect(feed.episodes[0].duration,
        const Duration(hours: 1, minutes: 2, seconds: 3));
    expect(feed.episodes[0].published, 'Mon, 02 Jan 2023 00:00:00 GMT');
    expect(feed.episodes[1].duration, const Duration(seconds: 754));
  });

  test('posts without audio and non-web links are left out', () {
    final feed = parsePodcastFeed(_rss);
    expect(feed.episodes.any((e) => e.title == 'Text only post'), isFalse);
    expect(feed.episodes.any((e) => e.url.startsWith('file:')), isFalse);
  });

  test('reads an Atom feed with enclosure links', () {
    final feed = parsePodcastFeed('''<feed xmlns="http://www.w3.org/2005/Atom">
      <title>Atom show</title>
      <entry><title>One</title><updated>2023-01-01</updated>
        <link rel="alternate" href="https://example.com/one"/>
        <link rel="enclosure" href="https://cdn.example.com/one.mp3"/></entry>
      <entry><title>No audio</title><link rel="alternate" href="https://example.com/x"/></entry>
    </feed>''');
    expect(feed.title, 'Atom show');
    expect(feed.episodes, hasLength(1));
    expect(feed.episodes.single.url, 'https://cdn.example.com/one.mp3');
    expect(feed.episodes.single.published, '2023-01-01');
  });

  test('something that is not a feed is a FormatException', () {
    expect(
        () => parsePodcastFeed('<html><body/></html>'), throwsFormatException);
    expect(() => parsePodcastFeed('not xml at all'), throwsFormatException);
    expect(
        () => parsePodcastFeed('<rss version="2.0"/>'), throwsFormatException);
  });

  test('fetch downloads and parses, and refuses other schemes and errors',
      () async {
    final ok = MockClient((_) async => http.Response(_rss, 200));
    final feed = await fetchPodcastFeed(Uri.parse('https://example.com/feed'),
        client: ok);
    expect(feed.episodes, hasLength(2));

    await expectLater(
        fetchPodcastFeed(Uri.parse('ftp://example.com/feed'), client: ok),
        throwsFormatException);
    final notFound = MockClient((_) async => http.Response('', 404));
    await expectLater(
        fetchPodcastFeed(Uri.parse('https://example.com/feed'),
            client: notFound),
        throwsA(isA<http.ClientException>()));
  });
}
