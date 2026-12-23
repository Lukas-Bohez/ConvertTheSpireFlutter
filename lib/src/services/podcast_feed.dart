import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:xml/xml.dart';

/// One episode of a podcast feed.
class PodcastEpisode {
  const PodcastEpisode({
    required this.title,
    required this.url,
    this.guid,
    this.duration,
    this.published,
  });

  final String title;

  /// Where the audio file is (the enclosure), always http or https.
  final String url;

  /// The feed's own id for the episode, or null when it gives none that sets
  /// this episode apart.
  final String? guid;
  final Duration? duration;
  final String? published;

  /// What to remember an episode by. Many hosts put a date or a token in the
  /// audio link and change it later, which would make every old episode look
  /// new; the id stays. The link is remembered too, for feeds without ids and
  /// for what was remembered before ids were.
  Iterable<String> get keys => [url, if (guid != null) 'id:$guid'];

  /// Whether this episode is among the remembered [keys].
  bool isIn(Set<String> remembered) => keys.any(remembered.contains);
}

class PodcastFeed {
  const PodcastFeed({required this.title, required this.episodes});

  final String title;
  final List<PodcastEpisode> episodes;
}

/// Reads an RSS 2.0 podcast feed (`<item>` with an `<enclosure>`), or an Atom
/// feed whose entries link to their audio with `rel="enclosure"`. Entries
/// without a usable http(s) audio link are left out. Throws
/// [FormatException] for something that is not a feed at all.
PodcastFeed parsePodcastFeed(String source) {
  final XmlDocument doc;
  try {
    doc = XmlDocument.parse(source);
  } on XmlException catch (e) {
    throw FormatException('Not an XML feed: ${e.message}');
  }

  String? text(XmlElement parent, String name) {
    for (final child in parent.childElements) {
      if (child.name.local == name) {
        final value = child.innerText.trim();
        return value.isEmpty ? null : value;
      }
    }
    return null;
  }

  // An id that several episodes share does not tell them apart.
  Set<String> uniqueIds(Iterable<XmlElement> items, String name) {
    final seen = <String>{};
    final twice = <String>{};
    for (final item in items) {
      final id = text(item, name);
      if (id != null && !seen.add(id)) twice.add(id);
    }
    return seen.difference(twice);
  }

  final root = doc.rootElement;
  final episodes = <PodcastEpisode>[];
  String? title;

  if (root.name.local == 'rss') {
    final channel =
        root.childElements.where((e) => e.name.local == 'channel').firstOrNull;
    if (channel == null) throw const FormatException('The feed has no channel');
    title = text(channel, 'title');
    final items =
        channel.childElements.where((e) => e.name.local == 'item').toList();
    final ids = uniqueIds(items, 'guid');
    for (final item in items) {
      final guid = text(item, 'guid');
      final enclosure = item.childElements
          .where((e) => e.name.local == 'enclosure')
          .firstOrNull;
      final url = _audioUrl(enclosure?.getAttribute('url'));
      if (url == null) continue;
      episodes.add(PodcastEpisode(
        title: text(item, 'title') ?? url,
        url: url,
        guid: ids.contains(guid) ? guid : null,
        duration: _parseDuration(text(item, 'duration')),
        published: text(item, 'pubDate'),
      ));
    }
  } else if (root.name.local == 'feed') {
    title = text(root, 'title');
    final entries =
        root.childElements.where((e) => e.name.local == 'entry').toList();
    final ids = uniqueIds(entries, 'id');
    for (final entry in entries) {
      final id = text(entry, 'id');
      final link = entry.childElements
          .where((e) =>
              e.name.local == 'link' && e.getAttribute('rel') == 'enclosure')
          .firstOrNull;
      final url = _audioUrl(link?.getAttribute('href'));
      if (url == null) continue;
      episodes.add(PodcastEpisode(
        title: text(entry, 'title') ?? url,
        url: url,
        guid: ids.contains(id) ? id : null,
        published: text(entry, 'published') ?? text(entry, 'updated'),
      ));
    }
  } else {
    throw const FormatException('This is not an RSS or Atom feed');
  }

  return PodcastFeed(title: title ?? '', episodes: episodes);
}

String? _audioUrl(String? raw) {
  final url = raw?.trim();
  if (url == null || url.isEmpty) return null;
  final uri = Uri.tryParse(url);
  if (uri == null || !uri.hasAuthority) return null;
  if (uri.scheme != 'http' && uri.scheme != 'https') return null;
  return url;
}

/// "3600", "12:30" or "1:02:03" (the iTunes duration tag).
Duration? _parseDuration(String? raw) {
  if (raw == null) return null;
  final parts = raw.split(':').map((p) => int.tryParse(p.trim())).toList();
  if (parts.isEmpty ||
      parts.length > 3 ||
      parts.any((p) => p == null || p < 0)) {
    return null;
  }
  var seconds = 0;
  for (final p in parts) {
    seconds = seconds * 60 + p!;
  }
  return Duration(seconds: seconds);
}

/// The text of a feed. Most servers do not say which encoding it has, and
/// `response.body` then takes Latin-1, which turns "Café" into "CafÃ©" in the
/// titles and the file names. XML says it itself, and is UTF-8 when it does not.
String decodeFeed(http.Response response) {
  final bytes = response.bodyBytes;
  final header = RegExp(r'charset="?([\w-]+)', caseSensitive: false)
      .firstMatch(response.headers['content-type'] ?? '')
      ?.group(1);
  final declared = RegExp(r'''^[^<]*<\?xml[^>]*encoding=["']([\w-]+)''')
      .firstMatch(latin1.decode(bytes.take(200).toList()))
      ?.group(1);
  final name = (header ?? declared ?? 'utf-8').toLowerCase();
  if (name.startsWith('iso-8859') || name.startsWith('windows-125')) {
    return latin1.decode(bytes);
  }
  return utf8.decode(bytes, allowMalformed: true);
}

/// Downloads and parses the feed at [url].
Future<PodcastFeed> fetchPodcastFeed(Uri url, {http.Client? client}) async {
  if (url.scheme != 'http' && url.scheme != 'https') {
    throw const FormatException(
        'A feed address starts with http:// or https://');
  }
  final c = client ?? http.Client();
  try {
    final response = await c.get(url).timeout(const Duration(seconds: 20));
    if (response.statusCode != 200) {
      throw http.ClientException(
          'The feed answered ${response.statusCode}', url);
    }
    return parsePodcastFeed(decodeFeed(response));
  } finally {
    if (client == null) c.close();
  }
}
