import 'dart:async';

import 'podcast_feed.dart';
import 'podcast_library.dart';

/// Looks at the podcast feeds that are set to download by themselves and
/// hands their new episodes on, a few per feed per check.
///
/// It runs inside the app, on a timer, so it works while the app is open
/// (minimized or in the tray too), on every platform. It does not wake a
/// closed app.
class PodcastAutoDownloader {
  PodcastAutoDownloader({
    required this.library,
    required this.onNewEpisodes,
    this.loader = _load,
    this.maxPerFeedPerCheck = 5,
  });

  final PodcastLibrary library;

  /// Receives the new episodes of one feed. It has to queue them; they count
  /// as handled once it returns without an error.
  final Future<void> Function(String feedTitle, List<PodcastEpisode> episodes)
      onNewEpisodes;
  final Future<PodcastFeed> Function(Uri url) loader;

  /// A feed that suddenly lists 40 new episodes gets them over several checks
  /// instead of at once.
  final int maxPerFeedPerCheck;

  static Future<PodcastFeed> _load(Uri url) => fetchPodcastFeed(url);

  Timer? _timer;
  Future<int>? _running;
  bool _disposed = false;

  /// Checks now, then every [interval]. The first check waits [firstDelay] so
  /// it does not compete with the app starting.
  void start({
    Duration interval = const Duration(hours: 4),
    Duration firstDelay = const Duration(minutes: 2),
  }) {
    _timer?.cancel();
    Timer(firstDelay, () {
      if (!_disposed) unawaited(checkAll());
    });
    _timer = Timer.periodic(interval, (_) {
      if (!_disposed) unawaited(checkAll());
    });
  }

  void dispose() {
    _disposed = true;
    _timer?.cancel();
    _timer = null;
  }

  /// Checks every automatic feed and returns how many episodes were handed on.
  /// A second call while one is running joins it.
  Future<int> checkAll() => _running ??= _checkAll().whenComplete(() {
        _running = null;
      });

  Future<int> _checkAll() async {
    var total = 0;
    for (final feed in await library.autoFeeds()) {
      if (_disposed) break;
      try {
        total += await _checkFeed(feed);
      } catch (_) {
        // One feed that is down or broken must not stop the others; it is
        // tried again at the next check.
      }
    }
    return total;
  }

  Future<int> _checkFeed(SavedPodcast saved) async {
    final feed = await loader(Uri.parse(saved.url));
    final known = {
      ...await library.queued(saved.url),
      ...await library.baseline(saved.url),
    };
    // Episodes remembered by their link alone (before ids were kept) get their
    // id too, for when the host changes that link.
    final missing = [
      for (final e in feed.episodes)
        if (e.isIn(known)) ...e.keys.where((k) => !known.contains(k)),
    ];
    if (missing.isNotEmpty) await library.addToBaseline(saved.url, missing);

    // Feeds list the newest first; hand them on oldest first, so they play
    // in the order they came out.
    final fresh = [
      for (final e in feed.episodes.reversed)
        if (!e.isIn(known)) e,
    ];
    if (fresh.isEmpty) return 0;
    final batch = fresh.take(maxPerFeedPerCheck).toList();
    await onNewEpisodes(feed.title.isEmpty ? saved.title : feed.title, batch);
    await library.markQueued(saved.url, batch.expand((e) => e.keys));
    return batch.length;
  }
}
