import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

/// A podcast feed the user has opened before.
class SavedPodcast {
  const SavedPodcast({required this.url, required this.title});

  final String url;
  final String title;
}

/// Remembers the podcast feeds that were opened, and which of their episodes
/// were already put in the queue, so a feed can be reopened later and only
/// the new episodes added. Stored on the device only.
class PodcastLibrary {
  static const _key = 'podcast_library_v1';

  /// Feeds are kept most recent first, and only this many.
  static const maxFeeds = 30;

  /// Episode links remembered per feed (the newest are the ones that matter).
  static const maxQueuedPerFeed = 2000;

  Future<Map<String, dynamic>> _read() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_key);
      if (raw == null) return {};
      final decoded = jsonDecode(raw);
      return decoded is Map<String, dynamic> ? decoded : {};
    } catch (_) {
      return {};
    }
  }

  Future<void> _write(Map<String, dynamic> data) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_key, jsonEncode(data));
  }

  Future<List<SavedPodcast>> feeds() async {
    final list = (await _read())['feeds'];
    if (list is! List) return [];
    return [
      for (final e in list)
        if (e is Map && e['url'] is String && (e['url'] as String).isNotEmpty)
          SavedPodcast(
            url: e['url'] as String,
            title: e['title'] is String ? e['title'] as String : '',
          ),
    ];
  }

  Future<void> saveFeed(String url, String title) async {
    final data = await _read();
    final current = await feeds();
    final next = [
      SavedPodcast(url: url, title: title),
      ...current.where((f) => f.url != url),
    ].take(maxFeeds);
    data['feeds'] = [
      for (final f in next) {'url': f.url, 'title': f.title},
    ];
    await _write(data);
  }

  Future<void> removeFeed(String url) async {
    final data = await _read();
    final current = await feeds();
    data['feeds'] = [
      for (final f in current)
        if (f.url != url) {'url': f.url, 'title': f.title},
    ];
    final queued = data['queued'];
    if (queued is Map) queued.remove(url);
    await _write(data);
  }

  /// Episode links of [feedUrl] that were already put in the queue.
  Future<Set<String>> queued(String feedUrl) async {
    final queued = (await _read())['queued'];
    final list = queued is Map ? queued[feedUrl] : null;
    return list is List ? list.whereType<String>().toSet() : <String>{};
  }

  Future<void> markQueued(String feedUrl, Iterable<String> episodeUrls) async {
    final data = await _read();
    final queued = data['queued'] is Map
        ? Map<String, dynamic>.from(data['queued'] as Map)
        : <String, dynamic>{};
    final before = queued[feedUrl];
    final merged = <String>{
      if (before is List) ...before.whereType<String>(),
      ...episodeUrls,
    }.toList();
    // Keep the most recently added when the list gets long.
    queued[feedUrl] = merged.length > maxQueuedPerFeed
        ? merged.sublist(merged.length - maxQueuedPerFeed)
        : merged;
    data['queued'] = queued;
    await _write(data);
  }
}
