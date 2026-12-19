import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:isolate';
import 'dart:math' as math;

import 'package:b_encode_decode/b_encode_decode.dart';
import 'package:bittorrent_dht/bittorrent_dht.dart';
import 'package:convert_the_spire_reborn/src/services/app_data_location.dart';
import 'package:convert_the_spire_reborn/src/services/network_proxy_service.dart';
import 'package:convert_the_spire_reborn/src/vault/bittorrent/bencode.dart'
    as vault_bencode;
import 'package:convert_the_spire_reborn/src/vault/bittorrent/info_hash.dart';
import 'package:convert_the_spire_reborn/src/vault/bittorrent/magnet_link.dart';
import 'package:convert_the_spire_reborn/src/vault/bittorrent/torrent_file.dart';
import 'package:convert_the_spire_reborn/src/vault/models/torrent.dart';
import 'package:convert_the_spire_reborn/src/vault/services/notification_service.dart';
import 'package:convert_the_spire_reborn/src/vault/services/settings_service.dart';
import 'package:convert_the_spire_reborn/src/vault/services/torrent_content_deleter.dart';
import 'package:convert_the_spire_reborn/src/vault/services/torrent_existing_data.dart';
import 'package:convert_the_spire_reborn/src/vault/services/torrent_file_export.dart';
import 'package:convert_the_spire_reborn/src/vault/services/torrent_service.dart';
import 'package:dtorrent_common/dtorrent_common.dart';
import 'package:dtorrent_task_v2/dtorrent_task_v2.dart' as dt;
import 'package:dtorrent_task_v2/src/piece/piece.dart' as dt_piece;
import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

part 'torrent_engine_runtime.dart';
part 'torrent_engine_worker.dart';

class TorrentStartCancelled extends StateError {
  TorrentStartCancelled(String id) : super('Torrent start cancelled: $id');
}

class TorrentEngineStatus {
  final String torrentId;
  final int downloaded;
  final int uploaded;
  final double progress;
  final String state;
  final int peers;
  final int dhtNodes;
  final int trackers;
  final int seeders;
  final int leechers;
  final double downloadSpeed;
  final double uploadSpeed;
  final double seedingProgress;
  final String statusMessage;
  final String connectionMessage;

  const TorrentEngineStatus({
    required this.torrentId,
    required this.downloaded,
    required this.uploaded,
    required this.progress,
    required this.state,
    required this.peers,
    this.dhtNodes = 0,
    this.trackers = 0,
    required this.downloadSpeed,
    required this.uploadSpeed,
    this.seedingProgress = 0.0,
    this.seeders = 0,
    this.leechers = 0,
    this.statusMessage = '',
    this.connectionMessage = '',
  });
}

/// Owns the Flutter-side status cache and starts the worker on first use.
/// The worker owns sockets, pieces and download files. Preferences, the
/// database and notifications continue to be owned by the app isolate.
class TorrentEngineService {
  TorrentEngineService._();
  static TorrentEngineService? _instance;
  static TorrentEngineService get instance =>
      _instance ??= TorrentEngineService._();
  static TorrentEngineService? get existingInstance => _instance;

  final _status = StreamController<TorrentEngineStatus>.broadcast();
  final _activity = <String, _TorrentActivity>{};
  final _lastAnnounce = <String, DateTime>{};
  _TorrentWorker? _worker;
  Future<void>? _closing;
  bool _disposed = false;

  Stream<TorrentEngineStatus> get statusStream => _status.stream;
  bool isRunning(String id) => _activity[id]?.running ?? false;
  bool isFetchingMetadata(String id) =>
      _activity[id]?.fetchingMetadata ?? false;
  int metadataPeerCount(String id) => _activity[id]?.metadataPeers ?? 0;
  DateTime? lastAnnounceAt(String id) => _lastAnnounce[id];

  List<String> get activeDownloadIds => [
        for (final entry in _activity.values)
          if (entry.downloading) entry.id,
      ];

  Future<T> _call<T>(_TorrentCommand command, [Object? data]) async {
    if (_disposed || _closing != null) {
      throw StateError('Torrent engine is closing');
    }
    final worker = _worker ??= _TorrentWorker(_onEvent, _onWorkerExit);
    return worker.call<T>(command, data);
  }

  void _onEvent(Object event) {
    if (_disposed) return;
    switch (event) {
      case TorrentEngineStatus():
        _status.add(event);
      case _TorrentActivity():
        if (event.running || event.downloading || event.fetchingMetadata) {
          _activity[event.id] = event;
        } else {
          _activity.remove(event.id);
        }
      case _TrackerAnnounced():
        _lastAnnounce[event.id] = event.at;
    }
  }

  void _onWorkerExit(_TorrentWorker worker) {
    if (!identical(_worker, worker)) return;
    _worker = null;
    if (_closing == null && !_disposed) {
      for (final id in _activity.keys) {
        TorrentService.instance.clearRuntimeStatus(id);
      }
    }
    _activity.clear();
    _lastAnnounce.clear();
  }

  void _send(_TorrentCommand command, [String? id]) {
    unawaited(_call<void>(command, id).catchError((Object error) {
      debugPrint('Torrent ${command.name} failed: $error');
    }));
  }

  Future<void> startTorrent(String id, {String? destinationPath}) =>
      _call(_TorrentCommand.start, (id, destinationPath));
  Future<void> stopTorrent(String id) => _call(_TorrentCommand.stop, id);
  void pauseTorrent(String id) => _send(_TorrentCommand.pause, id);
  void resumeTorrent(String id) => _send(_TorrentCommand.resume, id);
  void pauseAll() => _send(_TorrentCommand.pauseAll);
  void resumeAll() => _send(_TorrentCommand.resumeAll);
  void restartAllPolling() {
    if (_worker != null) _send(_TorrentCommand.restartPolling);
  }

  int pauseActiveDownloads() {
    final ids = activeDownloadIds;
    for (final id in ids) {
      pauseTorrent(id);
    }
    return ids.length;
  }

  Future<void> keepSeedingIfLimitReached(String id,
          {required double? ownLimit,
          required int uploaded,
          required int size}) =>
      _call(_TorrentCommand.keepSeeding, (id, ownLimit, uploaded, size));
  Future<void> forceRefresh(String id) => _call(_TorrentCommand.refresh, id);
  Future<void> forceTrackerReannounce(String id) =>
      _call(_TorrentCommand.reannounce, id);
  Future<void> forceDhtRefresh(String id) =>
      _call(_TorrentCommand.refreshDht, id);
  Future<void> forceStateRecovery(String id) =>
      _call(_TorrentCommand.recover, id);
  Future<void> forceRedownload(String id) =>
      _call(_TorrentCommand.redownload, id);
  Future<Map<String, dynamic>> recheckTorrent(String id) =>
      _call(_TorrentCommand.recheck, id);
  Future<List<String>> getLogs(String id) => _call(_TorrentCommand.logs, id);
  Future<List<String>> getKnownRelativePaths(String id) async {
    if (!isRunning(id)) return const [];
    return _call(_TorrentCommand.relativePaths, id);
  }
  Future<TorrentContentDeletion?> deleteTorrentContent(String id) =>
      _call(_TorrentCommand.deleteContent, id);
  Future<Uint8List?> torrentFileFor(String id) =>
      _call(_TorrentCommand.export, id);
  Future<void> cacheTorrentSource(String id, List<int> bytes) =>
      _call(_TorrentCommand.cacheSource, (id, bytes));
  Future<void> removeCachedTorrentSource(String id) =>
      _call(_TorrentCommand.removeSource, id);
  void markFileHiddenOnWindows(String path) {
    if (Platform.isWindows) _send(_TorrentCommand.hideFile, path);
  }

  Future<void> stopAll() async {
    if (_worker != null) await _call<void>(_TorrentCommand.stopAll);
  }

  /// Flush download state before quitting, bounded even if the worker is busy.
  Future<void> closeForExit({Duration timeout = const Duration(seconds: 3)}) =>
      _closing ??= _shutdown(timeout);

  Future<void> _shutdown(Duration timeout) async {
    final worker = _worker;
    if (worker == null) return;
    try {
      await worker.call<void>(_TorrentCommand.close).timeout(timeout);
    } catch (error) {
      debugPrint('Torrent engine shutdown: $error');
    } finally {
      worker.close();
    }
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    unawaited(closeForExit());
    unawaited(_status.close());
    if (identical(_instance, this)) _instance = null;
  }

  @visibleForTesting
  static dt.TorrentModel withTotalLength(dt.TorrentModel model) =>
      _TorrentEngineRuntime.withTotalLength(model);

  @visibleForTesting
  static String? seedingStopReasonForTesting(double? ownCap, double ratio) =>
      _TorrentEngineRuntime._seedingStopReason(
          _currentTorrentSettings(), ownCap, ratio);
}
