import 'dart:async';

import 'package:flutter/material.dart';

import '../services/podcast_feed.dart';
import '../services/podcast_library.dart';
import '../utils/l10n.dart';

/// Loads the feed at an address.
typedef PodcastFeedLoader = Future<PodcastFeed> Function(Uri url);

/// Paste a podcast's RSS address, see its episodes, and put them in the
/// download queue. [onAdd] returns how many were new.
class PodcastFeedScreen extends StatefulWidget {
  const PodcastFeedScreen({
    super.key,
    required this.onAdd,
    this.loader = _defaultLoader,
    this.library,
  });

  /// Remembers opened feeds and what was queued from them. Without it the
  /// page still works, it just forgets.
  final PodcastLibrary? library;

  final PodcastFeedLoader loader;
  final Future<void> Function(List<PodcastEpisode> episodes) onAdd;

  static Future<PodcastFeed> _defaultLoader(Uri url) => fetchPodcastFeed(url);

  @override
  State<PodcastFeedScreen> createState() => _PodcastFeedScreenState();
}

class _PodcastFeedScreenState extends State<PodcastFeedScreen> {
  final _controller = TextEditingController();
  PodcastFeed? _feed;
  String _feedUrl = '';
  List<SavedPodcast> _saved = const [];
  Set<String> _queued = {};
  bool _loading = false;
  bool _failed = false;
  bool _auto = false;

  @override
  void initState() {
    super.initState();
    _refreshSaved().then((_) => _checkSavedFeeds());
  }

  Future<void> _refreshSaved() async {
    final saved = await widget.library?.feeds() ?? const <SavedPodcast>[];
    if (mounted) setState(() => _saved = saved);
  }

  /// New episodes per saved feed, shown as "+3" on its chip.
  final Map<String, int> _newCounts = {};

  /// Looks at the feeds opened before (a few at a time, the newest first)
  /// for episodes that were not queued yet. Only feeds something was queued
  /// from count: for the others everything would be "new". Nothing is
  /// downloaded; a feed that does not answer is just left without a number.
  Future<void> _checkSavedFeeds() async {
    final library = widget.library;
    if (library == null) return;
    for (final feed in _saved.take(8)) {
      if (!mounted) return;
      try {
        final queued = await library.queued(feed.url);
        if (queued.isEmpty) continue;
        final loaded = await widget.loader(Uri.parse(feed.url));
        final fresh =
            loaded.episodes.where((e) => !queued.contains(e.url)).length;
        if (!mounted) return;
        setState(() => _newCounts[feed.url] = fresh);
      } catch (_) {
        // Offline or a dead feed: no number.
      }
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final text = _controller.text.trim();
    if (text.isEmpty || _loading) return;
    setState(() {
      _loading = true;
      _failed = false;
    });
    try {
      final uri = Uri.parse(text.contains('://') ? text : 'https://$text');
      final feed = await widget.loader(uri);
      final library = widget.library;
      final url = uri.toString();
      final queued = await library?.queued(url) ?? <String>{};
      if (library != null) await library.saveFeed(url, feed.title);
      final auto = await library?.isAuto(url) ?? false;
      if (!mounted) return;
      setState(() {
        _feed = feed;
        _feedUrl = url;
        _queued = queued;
        _auto = auto;
      });
      unawaited(_refreshSaved());
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _feed = null;
        _failed = true;
      });
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _setAuto(bool on) async {
    final library = widget.library;
    final feed = _feed;
    if (library == null || feed == null) return;
    setState(() => _auto = on);
    await library.setAuto(_feedUrl, on,
        currentEpisodes: feed.episodes.map((e) => e.url));
  }

  Future<void> _add(List<PodcastEpisode> episodes) async {
    await widget.onAdd(episodes);
    await widget.library?.markQueued(_feedUrl, episodes.map((e) => e.url));
    if (!mounted) return;
    setState(() => _queued = {..._queued, ...episodes.map((e) => e.url)});
  }

  static String _duration(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '${d.inMinutes}:$s';
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final theme = Theme.of(context);
    final feed = _feed;
    final fresh = [
      for (final e in feed?.episodes ?? const <PodcastEpisode>[])
        if (!_queued.contains(e.url)) e,
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.all(16),
          child: TextField(
            controller: _controller,
            keyboardType: TextInputType.url,
            textInputAction: TextInputAction.go,
            onSubmitted: (_) => _load(),
            decoration: InputDecoration(
              labelText: l10n.podcastFeedUrlHint,
              border: const OutlineInputBorder(),
              suffixIcon: IconButton(
                tooltip: l10n.podcastLoadEpisodes,
                icon: const Icon(Icons.search),
                onPressed: _loading ? null : _load,
              ),
            ),
          ),
        ),
        if (_saved.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
            child: Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                for (final f in _saved)
                  InputChip(
                    label: ConstrainedBox(
                      constraints: const BoxConstraints(maxWidth: 220),
                      child: Text(
                          '${f.title.isEmpty ? f.url : f.title}'
                          '${(_newCounts[f.url] ?? 0) > 0 ? '  +${_newCounts[f.url]}' : ''}',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis),
                    ),
                    onPressed: () {
                      _controller.text = f.url;
                      _load();
                    },
                    onDeleted: () async {
                      await widget.library?.removeFeed(f.url);
                      await _refreshSaved();
                    },
                  ),
              ],
            ),
          ),
        if (_loading) const LinearProgressIndicator(),
        if (_failed)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(l10n.podcastCouldNotLoad,
                style: TextStyle(color: theme.colorScheme.error)),
          ),
        if (feed != null && feed.episodes.isEmpty)
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            child: Text(l10n.podcastNoEpisodes),
          ),
        if (feed != null && feed.episodes.isNotEmpty) ...[
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(feed.title,
                    maxLines: 2,
                    overflow: TextOverflow.ellipsis,
                    style: theme.textTheme.titleMedium),
                const SizedBox(height: 8),
                if (fresh.isNotEmpty)
                  FilledButton.icon(
                    onPressed: () => _add(fresh),
                    icon: const Icon(Icons.playlist_add),
                    label: Text(_queued.isEmpty
                        ? l10n.podcastAddAll
                        : l10n.podcastAddNew(fresh.length)),
                  ),
                if (widget.library != null)
                  SwitchListTile(
                    contentPadding: EdgeInsets.zero,
                    value: _auto,
                    onChanged: _setAuto,
                    title: Text(l10n.podcastAutoDownload),
                    subtitle: Text(l10n.podcastAutoDownloadHint),
                  ),
              ],
            ),
          ),
          Expanded(
            child: ListView.builder(
              itemCount: feed.episodes.length,
              itemBuilder: (context, i) {
                final e = feed.episodes[i];
                final detail = [
                  if (e.duration != null) _duration(e.duration!),
                  if (e.published != null) e.published!,
                ].join(' · ');
                return ListTile(
                  title: Text(e.title,
                      maxLines: 2, overflow: TextOverflow.ellipsis),
                  subtitle: detail.isEmpty
                      ? null
                      : Text(detail,
                          maxLines: 1, overflow: TextOverflow.ellipsis),
                  trailing: _queued.contains(e.url)
                      ? Icon(Icons.check_circle,
                          color: theme.colorScheme.primary)
                      : IconButton(
                          tooltip: l10n.addQueue,
                          icon: const Icon(Icons.add),
                          onPressed: () => _add([e]),
                        ),
                );
              },
            ),
          ),
        ],
      ],
    );
  }
}
