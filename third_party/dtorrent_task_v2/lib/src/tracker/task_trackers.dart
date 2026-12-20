import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:dtorrent_common/dtorrent_common.dart';
import 'package:dtorrent_tracker/dtorrent_tracker.dart';
import 'package:logging/logging.dart';

/// Schedules tracker requests for one torrent. A slow tracker holds one slot
/// until its deadline, while other trackers can still supply peers.
class TaskTrackers {
  TaskTrackers(this._options, this._onPeers);

  static const maxUrls = 32;
  static const _maxRequests = 4;
  static const _timeout = Duration(seconds: 12);
  static final _log = Logger('TaskTrackers');
  final Future<Map<String, dynamic>> Function(Uri, String) _options;
  final void Function(PeerEvent) _onPeers;
  final _trackers = <Uri, _TrackerRequest>{};
  final _busy = <_TrackerRequest>{};
  final _clock = Stopwatch()..start();
  Timer? _timer;
  bool _closed = false;

  void add(Uri url, Uint8List hash) {
    if (_closed ||
        _trackers.length >= maxUrls ||
        _trackers.containsKey(url) ||
        url.host.isEmpty ||
        !const {'http', 'https', 'udp'}.contains(url.scheme) ||
        hash.length != 20) {
      return;
    }
    _trackers[url] = _TrackerRequest(url, hash, _clock.elapsed);
    _schedule();
  }

  void complete() {
    for (final request in _trackers.values) {
      if (request.started) {
        request.completed = true;
        request.due = _clock.elapsed;
      }
    }
    _schedule();
  }

  void _schedule() {
    _timer?.cancel();
    if (_closed) return;
    while (_busy.length < _maxRequests) {
      _TrackerRequest? next;
      for (final request in _trackers.values) {
        if (_busy.contains(request)) continue;
        if (next == null || request.due < next.due) next = request;
      }
      if (next == null) return;
      final delay = next.due - _clock.elapsed;
      if (delay > Duration.zero) {
        _timer = Timer(delay, _schedule);
        return;
      }
      _busy.add(next);
      unawaited(_announce(next));
    }
  }

  Future<void> _announce(_TrackerRequest request) async {
    final tracker = request.tracker ??= request.createTracker();
    final event = request.completed ? EVENT_COMPLETED : EVENT_STARTED;
    request.completed = false;
    try {
      final options = await _options(request.url, tracker.infoHash);
      if (_closed) return;
      final response = await tracker.announce(event, options).timeout(_timeout);
      if (_closed) return;
      if (response == null) throw StateError('Empty tracker response');
      request.started = true;
      request.failures = 0;
      final interval =
          math.max(response.interval ?? 300, response.minInterval ?? 0);
      request.due = _clock.elapsed +
          Duration(seconds: request.completed ? 0 : math.max(10, interval));
      // UDP closes its transport after each announce. Keep HTTP instances so
      // their tracker IDs carry forward to the next announce.
      if (tracker is UDPTracker) {
        request.tracker = null;
        await _dispose(tracker);
      }
      if (!_closed) _onPeers(response);
    } catch (error) {
      request.tracker = null;
      request.failures = math.min(request.failures + 1, 5);
      request.due =
          _clock.elapsed + Duration(seconds: 15 << (request.failures - 1));
      await _dispose(tracker);
      if (!_closed) _log.fine('Tracker announce failed: $error');
    } finally {
      _busy.remove(request);
      _schedule();
    }
  }

  Future<void> close({required bool notify}) async {
    if (_closed) return;
    _closed = true;
    _timer?.cancel();
    final requests = _trackers.values.toList();
    _trackers.clear();
    await Future.wait(requests.map((request) async {
      final tracker = request.tracker;
      if (tracker == null) return;
      if (notify && request.started && !_busy.contains(request)) {
        try {
          final options = await _options(request.url, tracker.infoHash);
          await tracker.announce(EVENT_STOPPED, options).timeout(_timeout);
        } catch (_) {
          // Tracker notification is best effort during shutdown.
        }
      }
      await _dispose(tracker);
    }));
  }

  Future<void> _dispose(Tracker tracker) async {
    try {
      await tracker.dispose();
    } catch (error) {
      _log.fine('Tracker cleanup failed: $error');
    }
  }
}

class _TrackerRequest {
  _TrackerRequest(this.url, this.hash, this.due);

  final Uri url;
  final Uint8List hash;
  Tracker? tracker;
  Duration due;
  var failures = 0;
  var started = false;
  var completed = false;

  Tracker createTracker() =>
      url.isScheme('udp') ? _UdpTracker(url, hash) : HttpTracker(url, hash);
}

class _UdpTracker extends UDPTracker {
  _UdpTracker(super.uri, super.infoHashBuffer);

  @override
  Future<List<CompactAddress>?> get addresses async {
    final result = await super.addresses.timeout(const Duration(seconds: 8));
    return isClosed ? null : result;
  }
}
