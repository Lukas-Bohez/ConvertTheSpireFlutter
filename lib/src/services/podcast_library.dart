import 'dart:async';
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

  /// Episode keys ([PodcastEpisode.keys], up to two each) remembered per feed
  /// (the newest are the ones that matter).
  static const maxQueuedPerFeed = 4000;

  /// Every change reads the whole store, changes it and writes it back, so
  /// they go one after the other: a check that finished just as a feed was
  /// switched off would otherwise switch it on again. Shared, as the screen
  /// and the automatic downloader each have their own library.
  static Completer<void>? _changing;

  Future<void> _change(
      FutureOr<void> Function(Map<String, dynamic> data) change) async {
    while (_changing != null) {
      await _changing!.future;
    }
    final done = _changing = Completer<void>();
    try {
      final data = await _read();
      await change(data);
      await _write(data);
    } finally {
      _changing = null;
      done.complete();
    }
  }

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
    await _change((data) async {
      final current = await feeds();
      final next = [
        SavedPodcast(url: url, title: title),
        ...current.where((f) => f.url != url),
      ].take(maxFeeds);
      data['feeds'] = [
        for (final f in next) {'url': f.url, 'title': f.title},
      ];
    });
  }

  Future<void> removeFeed(String url) async {
    await _change((data) async {
      final current = await feeds();
      data['feeds'] = [
        for (final f in current)
          if (f.url != url) {'url': f.url, 'title': f.title},
      ];
      final queued = data['queued'];
      if (queued is Map) queued.remove(url);
      for (final key in ['baseline', 'auto']) {
        final v = data[key];
        if (v is Map) v.remove(url);
      }
    });
  }

  /// Whether new episodes of [feedUrl] are downloaded without asking.
  Future<bool> isAuto(String feedUrl) async {
    final auto = (await _read())['auto'];
    return auto is Map && auto[feedUrl] == true;
  }

  /// Feeds whose new episodes are downloaded without asking.
  Future<List<SavedPodcast>> autoFeeds() async {
    final auto = (await _read())['auto'];
    if (auto is! Map) return [];
    return [
      for (final f in await feeds())
        if (auto[f.url] == true) f,
    ];
  }

  /// Switches automatic download for [feedUrl] on or off. Switching on takes
  /// [currentEpisodes] as the starting point: the episodes there now are not
  /// downloaded, only the ones that come after, so a feed with hundreds of
  /// old episodes does not fill the disk.
  Future<void> setAuto(
    String feedUrl,
    bool on, {
    Iterable<String> currentEpisodes = const [],
  }) async {
    await _change((data) async {
      final auto = data['auto'] is Map
          ? Map<String, dynamic>.from(data['auto'] as Map)
          : <String, dynamic>{};
      if (on) {
        auto[feedUrl] = true;
        final baseline = data['baseline'] is Map
            ? Map<String, dynamic>.from(data['baseline'] as Map)
            : <String, dynamic>{};
        final before = baseline[feedUrl];
        baseline[feedUrl] = <String>{
          if (before is List) ...before.whereType<String>(),
          ...currentEpisodes,
        }.toList();
        data['baseline'] = baseline;
      } else {
        auto.remove(feedUrl);
      }
      data['auto'] = auto;
    });
  }

  /// Also skips the episodes with these keys, as if they were there when
  /// automatic download was switched on.
  Future<void> addToBaseline(String feedUrl, Iterable<String> keys) async {
    await _change((data) {
      final baseline = data['baseline'] is Map
          ? Map<String, dynamic>.from(data['baseline'] as Map)
          : <String, dynamic>{};
      final before = baseline[feedUrl];
      baseline[feedUrl] = <String>{
        if (before is List) ...before.whereType<String>(),
        ...keys,
      }.toList();
      data['baseline'] = baseline;
    });
  }

  /// Episodes of [feedUrl] that were there when automatic download was
  /// switched on.
  Future<Set<String>> baseline(String feedUrl) async {
    final baseline = (await _read())['baseline'];
    final list = baseline is Map ? baseline[feedUrl] : null;
    return list is List ? list.whereType<String>().toSet() : <String>{};
  }

  /// Episode links of [feedUrl] that were already put in the queue.
  Future<Set<String>> queued(String feedUrl) async {
    final queued = (await _read())['queued'];
    final list = queued is Map ? queued[feedUrl] : null;
    return list is List ? list.whereType<String>().toSet() : <String>{};
  }

  Future<void> markQueued(String feedUrl, Iterable<String> episodeUrls) async {
    await _change((data) async {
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
    });
  }
}
