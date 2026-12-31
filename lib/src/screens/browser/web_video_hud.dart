import 'dart:async';

import 'package:flutter/material.dart';

import '../../browser/video/web_video_remote.dart';
import '../../utils/l10n.dart';

/// What the remote is doing to the page's video: whether it plays, where it
/// is, where a skip will land, and at first which keys do what.
///
/// Drawn over the page and never in the way of a click.
class WebVideoHud extends StatefulWidget {
  const WebVideoHud({super.key, required this.remote, required this.showKeys});

  final WebVideoRemote remote;

  /// Whether to explain the remote's keys (on a TV).
  final bool showKeys;

  @override
  State<WebVideoHud> createState() => _WebVideoHudState();
}

class _WebVideoHudState extends State<WebVideoHud> {
  Timer? _clock;

  @override
  void initState() {
    super.initState();
    widget.remote.addListener(_changed);
    _changed();
  }

  @override
  void didUpdateWidget(WebVideoHud old) {
    super.didUpdateWidget(old);
    if (old.remote == widget.remote) return;
    old.remote.removeListener(_changed);
    widget.remote.addListener(_changed);
  }

  @override
  void dispose() {
    widget.remote.removeListener(_changed);
    _clock?.cancel();
    super.dispose();
  }

  void _changed() {
    // The time runs only while it is seen.
    if (widget.remote.hudVisible) {
      _clock ??= Timer.periodic(const Duration(milliseconds: 500), (_) {
        if (mounted) setState(() {});
      });
    } else {
      _clock?.cancel();
      _clock = null;
    }
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final remote = widget.remote;
    final state = remote.state;
    return IgnorePointer(
      child: AnimatedSwitcher(
        duration: const Duration(milliseconds: 180),
        child: !remote.hudVisible || state == null
            ? const SizedBox.shrink()
            : _bar(context, remote, state),
      ),
    );
  }

  Widget _bar(
      BuildContext context, WebVideoRemote remote, WebVideoState state) {
    final target = remote.seekTarget;
    final at = target ?? remote.position;
    final length = state.duration;
    final skipped = target == null ? null : target - remote.position;
    const shadow = [Shadow(blurRadius: 4, color: Colors.black)];
    const style = TextStyle(
        color: Colors.white,
        fontSize: 15,
        fontWeight: FontWeight.w600,
        fontFeatures: [FontFeature.tabularFigures()],
        shadows: shadow);
    return Align(
      key: const ValueKey('webVideoHud'),
      alignment: Alignment.bottomCenter,
      child: Container(
        width: double.infinity,
        padding: const EdgeInsets.fromLTRB(28, 40, 28, 22),
        decoration: BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Colors.transparent, Colors.black.withValues(alpha: 0.8)],
          ),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // Left to right whatever the language: time runs that way.
            Directionality(
              textDirection: TextDirection.ltr,
              child: Row(
                children: [
                  if (state.buffering)
                    const SizedBox(
                      width: 30,
                      height: 30,
                      child: Padding(
                        padding: EdgeInsets.all(4),
                        child: CircularProgressIndicator(
                            strokeWidth: 2.5, color: Colors.white),
                      ),
                    )
                  else
                    Icon(
                      skipped != null
                          ? (skipped.isNegative
                              ? Icons.fast_rewind_rounded
                              : Icons.fast_forward_rounded)
                          : state.playing
                              ? Icons.play_arrow_rounded
                              : Icons.pause_rounded,
                      size: 30,
                      color: Colors.white,
                      shadows: shadow,
                    ),
                  const SizedBox(width: 12),
                  Text(formatVideoTime(at, longest: length), style: style),
                  const SizedBox(width: 14),
                  Expanded(
                    child: length > Duration.zero && !state.live
                        ? ClipRRect(
                            borderRadius: BorderRadius.circular(3),
                            child: LinearProgressIndicator(
                              minHeight: 5,
                              value: (at.inMilliseconds / length.inMilliseconds)
                                  .clamp(0.0, 1.0),
                              backgroundColor: Colors.white30,
                              color: Theme.of(context).colorScheme.primary,
                            ),
                          )
                        : const SizedBox.shrink(),
                  ),
                  if (length > Duration.zero && !state.live) ...[
                    const SizedBox(width: 14),
                    Text(formatVideoTime(length), style: style),
                  ],
                ],
              ),
            ),
            if (widget.showKeys && remote.hintVisible)
              Padding(
                padding: const EdgeInsets.only(top: 10),
                child: Text(
                  context.l10n.webVideoKeysHint,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                      color: Colors.white, fontSize: 13, shadows: shadow),
                ),
              ),
          ],
        ),
      ),
    );
  }
}
