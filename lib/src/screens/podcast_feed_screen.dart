import 'package:flutter/material.dart';

import '../services/podcast_feed.dart';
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
  });

  final PodcastFeedLoader loader;
  final Future<void> Function(List<PodcastEpisode> episodes) onAdd;

  static Future<PodcastFeed> _defaultLoader(Uri url) => fetchPodcastFeed(url);

  @override
  State<PodcastFeedScreen> createState() => _PodcastFeedScreenState();
}

class _PodcastFeedScreenState extends State<PodcastFeedScreen> {
  final _controller = TextEditingController();
  PodcastFeed? _feed;
  bool _loading = false;
  bool _failed = false;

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
      if (!mounted) return;
      setState(() => _feed = feed);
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
                FilledButton.icon(
                  onPressed: () => widget.onAdd(feed.episodes),
                  icon: const Icon(Icons.playlist_add),
                  label: Text(l10n.podcastAddAll),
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
                  trailing: IconButton(
                    tooltip: l10n.addQueue,
                    icon: const Icon(Icons.add),
                    onPressed: () => widget.onAdd([e]),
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
