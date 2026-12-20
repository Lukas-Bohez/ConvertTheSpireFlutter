part of 'torrent_engine_service.dart';

/// Metadata from the swarm, plus the peers that served it.
typedef _FetchedMetadata = ({
  dt.TorrentModel model,
  Uint8List bytes,
  List<dt.Peer> peers,
});

class _TorrentEngineRuntime {
  _TorrentEngineRuntime(this._app, this._send, this.settings);

  final _TorrentEngineHost _app;
  final void Function(Object) _send;
  _TorrentSettings settings;
  static const List<String> _defaultDhtBootstrapNodes = [
    'router.bittorrent.com:6881',
    'dht.transmissionbt.com:6881',
    'router.utorrent.com:6881',
    'dht.aelitis.com:6881',
    'router.bitcomet.com:6881',
    'dht.libtorrent.org:25401',
  ];

  static const List<String> _fallbackTrackers = [
    // Tier 1: highest-reliability UDP trackers
    'udp://tracker.opentrackr.org:1337/announce',
    'udp://open.stealth.si:80/announce',
    'udp://tracker.torrent.eu.org:451/announce',
    'udp://tracker.openbittorrent.com:6969/announce',
    'udp://exodus.desync.com:6969/announce',
    'udp://tracker.moeking.me:6969/announce',
    'udp://tracker.dler.com:6969/announce',
    'udp://tracker.tiny-vps.com:6969/announce',
    'udp://tracker.altrosky.cc:451/announce',
    'udp://tracker-udp.gbitt.info:80/announce',
    'udp://uploads.gamecoast.net:6969/announce',
    'udp://tracker.leechshack.com:6969/announce',
    // Tier 2: HTTP/HTTPS fallbacks for restrictive networks
    'https://tracker.opentrackr.org:443/announce',
    'https://tracker.tamersunion.org:443/announce',
    'https://opentracker.i2p.rocks:443/announce',
    'http://tracker.openbittorrent.com:80/announce',
    'http://tracker.gbitt.info:80/announce',
    'https://tracker1.520.jp:443/announce',
    'https://tracker2.ctix.cn:443/announce',
  ];

  final Map<String, dt.TorrentTask> _tasks = {};
  final Map<String, Timer> _pollTimers = {};
  final Map<String, Timer> _scrapeTimers = {};
  final Map<String, Timer> _progressTimers = {};
  final Set<String> _startingTorrentIds = <String>{};
  final _startFinished = <String, Completer<void>>{};
  final _startCancellation = <String, Completer<void>>{};
  final _stopping = <String, Future<void>>{};
  final _rechecking = <String, Future<Map<String, dynamic>>>{};
  final _stopAfterRecheck = <String>{};
  final _scraping = <dt.TorrentTask>{};
  final _lastDiscovery = <String, DateTime>{};
  bool _closing = false;

  /// Each torrent's own seeding limit (TorrentModel.maxSeedRatio): null for
  /// the one in Settings, 0 for none.
  final Map<String, double?> _seedRatioByTorrent = <String, double?>{};
  final Map<String, List<Uri>> _torrentTrackers = {};
  final Map<String, List<String>> _connectionLogs = {};
  final Map<String, double> _lastReportedProgressByTorrent = {};
  final Map<String, DateTime> _lastProgressChangeAtByTorrent = {};
  final Set<String> _pausedTorrentIds = <String>{};
  final Map<String, int> _uploadedBytesByTorrent = {};

  /// What the app had stored as seeded beyond the task's own count when the
  /// task started (see [_uploadedTotal]).
  final Map<String, int> _uploadedOffsetByTorrent = {};
  final Map<String, int> _scrapedSeedersByTorrent = {};
  final Map<String, int> _scrapedLeechersByTorrent = {};
  final Set<String> _forceRedownloadInFlight = <String>{};
  DateTime _lastPollingRestartAt = DateTime.fromMillisecondsSinceEpoch(0);

  void _log(String torrentId, String message) {
    final logs = _connectionLogs.putIfAbsent(torrentId, () => []);
    logs.add('[${DateTime.now().toIso8601String()}] $message');
    if (logs.length > 200) {
      logs.removeRange(0, logs.length - 200);
    }
  }

  void _debugLog(String message) {
    if (kDebugMode) {
      debugPrint(message);
    }
  }

  void _recordProgressSample(String torrentId, double progress) {
    final previous = _lastReportedProgressByTorrent[torrentId];
    _lastReportedProgressByTorrent[torrentId] = progress;
    if (previous == null || progress != previous) {
      _lastProgressChangeAtByTorrent[torrentId] = DateTime.now();
    }
  }

  /// Bytes seeded for [torrentId], over every session: the task's own count,
  /// which its state file keeps, plus what the app had stored beyond that
  /// from before the count was kept whole.
  ///
  /// The seeded total used to start from the state file's number, which only
  /// held the last session's count (and on Windows stopped being saved), and
  /// then grew by upload speed times time: after a restart it showed 0 B.
  int _uploadedTotal(String torrentId, dt.TorrentTask task) {
    var counted = 0;
    try {
      counted = task.uploaded;
    } catch (_) {
      // A task that has not started has nothing counted yet.
    }
    final total = counted + (_uploadedOffsetByTorrent[torrentId] ?? 0);
    _uploadedBytesByTorrent[torrentId] = total;
    return total;
  }

  /// Called when [task] starts for [torrent], with what its state file had.
  void _startUploadCount(TorrentModel torrent, int? stateUploaded) {
    final counted = stateUploaded ?? 0;
    _uploadedOffsetByTorrent[torrent.id] =
        math.max(0, torrent.bytesUp - counted);
    _uploadedBytesByTorrent[torrent.id] =
        counted + _uploadedOffsetByTorrent[torrent.id]!;
  }

  List<String> getLogs(String torrentId) {
    return List.unmodifiable(_connectionLogs[torrentId] ?? []);
  }

  Future<void> _configureTask(dt.TorrentTask task) async {
    task.setDhtEnabled(settings.useDht);
    try {
      final proxy = await _app.proxyConfig();
      if (proxy != null) task.setProxyConfig(proxy);
    } catch (e) {
      _debugLog('Proxy configuration skipped for torrent task: $e');
    }
  }

  void _addDhtBootstrapNodes(dt.TorrentTask task) {
    if (!settings.useDht || task.dht == null) return;
    final nodes = <Uri>{
      ...task.metaInfo.nodes.take(8),
      ..._defaultDhtBootstrapNodes
          .map((endpoint) => Uri.parse('udp://$endpoint')),
    };
    for (final node in nodes) {
      task.addDHTNode(node);
    }
  }

  /// The `stream` argument for TorrentTask.newTask: false picks pieces
  /// rarest-first, true picks them in file order.
  ///
  /// In-order picking was on for every torrent, but nothing in the app plays
  /// a torrent while it downloads, and dtorrent_task_v2's in-order selector
  /// (AdvancedSequentialPieceSelector) is slow: for every 16 KiB block it
  /// walks the piece list from the start and checks each piece with a linear
  /// search of the peer's piece list. That runs on the UI isolate, next to
  /// all peer traffic. Measured on an 8000-piece torrent (2 GB): about 0.2 ms
  /// per block on average, and 48 ms whenever a peer has nothing new for us,
  /// which the library checks on every HAVE message. The rarest-first
  /// selector needs 0.04 ms and 0.13 ms for the same work.
  ///
  /// Piece order does not matter for writes: every file queues its own
  /// writes, and pieces finish concurrently in either order.
  static const bool _streamPieceOrder = false;

  /// [model] with TorrentModel.length set to the total size.
  ///
  /// dtorrent_task_v2's parser sets length only for single-file torrents, but
  /// the task reads it as the total size. For a multi-file torrent (a season
  /// pack, an album, a game) the task therefore reported progress 0, told
  /// trackers it had 0 bytes left (a finished download; negative once
  /// anything had arrived), and threw in its file flush just before emitting
  /// the download-complete event.
  static dt.TorrentModel withTotalLength(dt.TorrentModel model) {
    if (model.length != null) return model;
    return dt.TorrentModel(
      name: model.name,
      files: model.files,
      infoHashBuffer: model.infoHashBuffer,
      pieceLength: model.pieceLength,
      pieces: model.pieces,
      announces: model.announces,
      nodes: model.nodes,
      length: model.totalSize,
      version: model.version,
      metaVersion: model.metaVersion,
      fileTree: model.fileTree,
      pieceLayers: model.pieceLayers,
      rootHash: model.rootHash,
      infoDictBytes: model.infoDictBytes,
      rawData: model.rawData,
    );
  }

  void _announceTrackers(String id, dt.TorrentTask task) {
    if (!_isCurrentTask(id, task)) return;
    final declared = _torrentTrackers[id]?.toSet() ?? const <Uri>{};
    final urls = <Uri>{
      ...declared,
      ..._fallbackTrackers.map(Uri.parse),
    }.where((uri) =>
        uri.host.isNotEmpty &&
        (uri.isScheme('http') || uri.isScheme('https') || uri.isScheme('udp')));
    for (final url in urls.take(dt.TorrentTask.maxTrackers)) {
      // The tracker client owns retries and the server's announce interval.
      task.startAnnounceUrl(url, task.metaInfo.infoHashBuffer,
          preferred: declared.contains(url) &&
              !_fallbackTrackers.contains(url.toString()));
    }
  }

  bool _isCurrentTask(String id, dt.TorrentTask task) =>
      !_closing && !_stopping.containsKey(id) && identical(_tasks[id], task);

  void _discoverPeers(String id, dt.TorrentTask task) {
    if (!_isCurrentTask(id, task) || _pausedTorrentIds.contains(id)) return;
    final now = DateTime.now();
    final last = _lastDiscovery[id];
    if (last != null && now.difference(last) < const Duration(seconds: 90)) {
      return;
    }
    _lastDiscovery[id] = now;
    task.refreshPeerSlots();
    if (settings.useDht) task.requestPeersFromDHT();
    _announceTrackers(id, task);
  }

  String _bytesToHex(Uint8List bytes) =>
      bytes.map((byte) => byte.toRadixString(16).padLeft(2, '0')).join();

  bool isRunning(String torrentId) => _tasks.containsKey(torrentId);

  Future<void> cacheTorrentSource(
      String torrentId, List<int> torrentBytes) async {
    if (torrentId.trim().isEmpty || torrentBytes.isEmpty) return;
    try {
      final normalized = _normalizeTorrentSourceBytes(torrentBytes);
      if (normalized == null) {
        debugPrint(
          'cacheTorrentSource skipped for $torrentId: bytes are not a valid torrent metainfo payload',
        );
        return;
      }
      final sourceFile = await _managedTorrentSourceFile(torrentId);
      await sourceFile.parent.create(recursive: true);
      await sourceFile.writeAsBytes(normalized, flush: true);
    } catch (e) {
      debugPrint('cacheTorrentSource failed for $torrentId: $e');
    }
  }

  Uint8List? _normalizeTorrentSourceBytes(List<int> sourceBytes) {
    final raw = Uint8List.fromList(sourceBytes);
    if (_isValidTorrentSourceBytes(raw)) {
      return raw;
    }

    try {
      final decoded = _decodeTorrentBencode(raw);
      if (decoded is! Map) return null;

      final hasInfoKey = decoded.keys.any((key) {
        if (key == 'info') return true;
        if (key is Uint8List) {
          try {
            return utf8.decode(key, allowMalformed: true) == 'info';
          } catch (_) {
            return false;
          }
        }
        return false;
      });
      final normalizedMap = hasInfoKey
          ? decoded
          : <String, dynamic>{
              'announce': _fallbackTrackers.first,
              'info': decoded,
            };
      final normalizedBytes = vault_bencode.bencode(normalizedMap);

      if (_isValidTorrentSourceBytes(normalizedBytes)) {
        return normalizedBytes;
      }
    } catch (_) {
      // Ignore parse failures; caller handles null result.
    }

    return null;
  }

  dynamic _decodeTorrentBencode(Uint8List bytes) {
    try {
      return vault_bencode.bdecode(bytes);
    } catch (_) {
      return decode(bytes);
    }
  }

  bool _isValidTorrentSourceBytes(Uint8List bytes) {
    try {
      TorrentFileParser.parse(bytes);
      return true;
    } catch (_) {}

    try {
      dt.TorrentParser.parseBytes(bytes);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> removeCachedTorrentSource(String torrentId) async {
    try {
      final sourceFile = await _managedTorrentSourceFile(torrentId);
      if (await sourceFile.exists()) {
        await sourceFile.delete();
      }
    } catch (e) {
      debugPrint('removeCachedTorrentSource failed for $torrentId: $e');
    }
  }

  Future<void> forceRefresh(String torrentId) async {
    final task = _tasks[torrentId];
    if (task == null) return;
    _discoverPeers(torrentId, task);
    _wakeIdlePeers(torrentId, task);
  }

  Future<void> forceTrackerReannounce(String torrentId) async {
    final task = _tasks[torrentId];
    if (task == null) throw StateError('Torrent not active: $torrentId');
    _announceTrackers(torrentId, task);
  }

  Future<void> forceDhtRefresh(String torrentId) async {
    final task = _tasks[torrentId];
    if (task == null) throw StateError('Torrent not active: $torrentId');
    _discoverPeers(torrentId, task);
  }

  /// Verifies all downloaded pieces against their SHA-1 hashes.
  /// Marks corrupted pieces for re-download without deleting good data.
  /// Checks files already on disk before a torrent first starts (see
  /// adoptExistingTorrentData).
  Future<void> _adoptExistingData(
      String torrentId, dt.TorrentModel model, String saveDir) async {
    try {
      final found = await adoptExistingTorrentData(model, saveDir);
      if (found != null) {
        _log(torrentId, '${found.$1} / ${found.$2} pieces already on disk.');
      }
    } catch (e) {
      _log(torrentId, 'Checking the files on disk failed (non-fatal): $e');
    }
  }

  Future<Map<String, dynamic>> recheckTorrent(String id) =>
      _rechecking.putIfAbsent(
          id,
          () => _recheckTorrent(id).whenComplete(() {
                _rechecking.remove(id);
                _stopAfterRecheck.remove(id);
              }));

  Future<Map<String, dynamic>> _recheckTorrent(String id) async {
    final torrent = await _app.getTorrentById(id);
    if (torrent == null) throw StateError('Torrent not found: $id');
    final task = _tasks[id];
    final wasPaused = _pausedTorrentIds.contains(id);
    final model = task?.metaInfo ?? await _loadModelForDelete(torrent);
    final savePath = task?.savePath ?? _storedDownloadDirForResume(torrent);
    if (model == null || savePath == null) {
      throw StateError('Torrent has no saved metadata or download directory');
    }
    if (task != null) await _stopTask(id);
    await _app.updateTorrentStatus(id, 'rechecking');
    try {
      final pieces = verifiablePieces(model);
      final dir = savePath.endsWith(Platform.pathSeparator)
          ? savePath
          : '$savePath${Platform.pathSeparator}';
      final validator = dt.FileValidator(model, pieces, dir);
      final result = await validator.validateAll();
      if (result.error != null) throw StateError(result.error!);
      final invalid = result.invalidPieces.toSet();
      final state = await dt.StateFileV2.getStateFile(savePath, model);
      try {
        for (var i = 0; i < pieces.length; i++) {
          await state.updateBitfield(i, !invalid.contains(i));
        }
      } finally {
        await state.close();
      }
      await _app.invalidateDiskSnapshot(id);
      await _app.resetProgressTracking(id);
      if (task != null && !wasPaused && !_stopAfterRecheck.contains(id)) {
        await _startTorrent(id, destinationPath: savePath);
      } else {
        await _app.updateTorrentStatus(id, 'paused');
      }
      return {
        'validPieces': pieces.length - invalid.length,
        'invalidPieces': invalid.length,
        'isValid': result.isValid
      };
    } catch (e) {
      await _app.updateTorrentStatus(id, 'error_recheck_failed');
      rethrow;
    }
  }

  Future<void> startTorrent(String torrentId, {String? destinationPath}) async {
    final recheck = _rechecking[torrentId];
    if (recheck != null) await recheck;
    await _startTorrent(torrentId, destinationPath: destinationPath);
  }

  Future<void> _startTorrent(String torrentId,
      {String? destinationPath}) async {
    final stopping = _stopping[torrentId];
    if (stopping != null) await stopping;
    if (_closing) throw StateError('Torrent engine is closing');
    // If already running, do nothing
    if (isRunning(torrentId)) return;
    if (_startingTorrentIds.contains(torrentId)) {
      // Resumed while still fetching metadata: let that start carry on
      // instead of pausing the task once the file list arrives.
      _pausedTorrentIds.remove(torrentId);
      _publishActivity(torrentId);
      return;
    }

    _startingTorrentIds.add(torrentId);
    final finished = _startFinished[torrentId] = Completer<void>();
    _startCancellation[torrentId] = Completer<void>();
    try {
      _pausedTorrentIds.remove(torrentId);
      _publishActivity(torrentId);

      final torrent = await _app.getTorrentById(torrentId);
      if (torrent == null) throw StateError('Torrent not found: $torrentId');
      _seedRatioByTorrent[torrentId] = torrent.maxSeedRatio;

      final sourceTorrentPath = _sourceTorrentPath(torrent);
      final hasTorrentFileSource =
          torrent.type == 'torrent_file' && sourceTorrentPath != null;
      final managedSourceFile = await _tryGetManagedTorrentSource(torrent.id);
      final hasMagnetSource = torrent.magnetLink?.trim().isNotEmpty == true;

      if (hasTorrentFileSource) {
        try {
          await _startFromFile(
            torrent,
            sourceTorrentPath: sourceTorrentPath,
            destinationPath: destinationPath,
          );
          return;
        } catch (e) {
          _checkStarting(torrentId);
          final missingSource = _isMissingTorrentSourceError(e);
          _log(
            torrent.id,
            'Primary torrent file source failed${missingSource ? ' (missing file)' : ''}: $e',
          );
        }
      }

      if (managedSourceFile != null) {
        try {
          await _startFromFile(
            torrent,
            sourceTorrentPath: managedSourceFile.path,
            destinationPath: destinationPath,
          );
          return;
        } catch (e) {
          _checkStarting(torrentId);
          // Managed source can be stale/corrupt after app upgrades.
          // Delete it and fall back to magnet discovery instead of hard-failing resume.
          debugPrint(
            'Managed torrent source failed for $torrentId, falling back to magnet: $e',
          );
          await removeCachedTorrentSource(torrent.id);
        }
      }

      if (hasMagnetSource) {
        await _startFromMagnet(torrent, destinationPath: destinationPath);
        return;
      }

      throw StateError('Torrent has no usable source');
    } finally {
      _startingTorrentIds.remove(torrentId);
      _startFinished.remove(torrentId);
      _startCancellation.remove(torrentId);
      _publishActivity(torrentId);
      finished.complete();
    }
  }

  void _checkStarting(String id) {
    if (_closing || _startCancellation[id]?.isCompleted == true) {
      throw TorrentStartCancelled(id);
    }
  }

  Future<void> _startFromFile(
    TorrentModel torrent, {
    required String sourceTorrentPath,
    String? destinationPath,
  }) async {
    final sourcePath = sourceTorrentPath.trim();
    final sourceFile = File(sourcePath);
    if (!await sourceFile.exists()) {
      throw FileSystemException(
          'Torrent source file does not exist', sourcePath);
    }

    if (_isTorrentFilePath(sourcePath)) {
      try {
        final bytes = await sourceFile.readAsBytes();
        await cacheTorrentSource(torrent.id, bytes);
      } catch (e) {
        debugPrint(
            'Managed torrent source cache write failed for ${torrent.id}: $e');
      }
    }

    dt.TorrentModel dtModel;
    try {
      dtModel = await dt.TorrentModel.parse(sourcePath);
    } catch (e) {
      final bytes = await sourceFile.readAsBytes();
      final decoded = _decodeTorrentBencode(bytes);
      dtModel = await _parseTorrentModelFromRawBencode(decoded);
      _log(
        torrent.id,
        'Fell back to in-app torrent parser for source file: $e',
      );
    }

    final expectedInfoHash = InfoHash.bytesOf(torrent.id);
    if (expectedInfoHash != null && expectedInfoHash.length == 20) {
      final parsedInfoHash = Uint8List.fromList(dtModel.infoHashBuffer);
      if (!listEquals(parsedInfoHash, expectedInfoHash)) {
        _log(
          torrent.id,
          'Parsed .torrent info-hash mismatch (${_bytesToHex(parsedInfoHash)}); forcing runtime hash to persisted ID ${torrent.id}.',
        );
        dtModel = dt.TorrentModel(
          name: dtModel.name,
          files: dtModel.files,
          infoHashBuffer: expectedInfoHash,
          pieceLength: dtModel.pieceLength,
          pieces: dtModel.pieces,
          announces: dtModel.announces,
          nodes: dtModel.nodes,
          length: dtModel.length,
          version: dtModel.version,
          metaVersion: dtModel.metaVersion,
          fileTree: dtModel.fileTree,
          pieceLayers: dtModel.pieceLayers,
          rootHash: dtModel.rootHash,
          infoDictBytes: dtModel.infoDictBytes,
          rawData: dtModel.rawData,
        );
      }
    }
    final preferredDownloadPath = destinationPath?.trim().isNotEmpty == true
        ? destinationPath
        : _storedDownloadDirForResume(torrent);
    final saveDir = await _resolveWritableDownloadDir(preferredDownloadPath);

    final totalBytes = dtModel.files.fold<int>(0, (s, f) => s + f.length);
    if (totalBytes > 0 && (torrent.totalSize ?? 0) != totalBytes) {
      await _app.updateTorrent(
        torrent.copyWith(totalSize: totalBytes),
      );
    } else {
      await _app.updateTorrent(torrent);
    }

    await _adoptExistingData(torrent.id, dtModel, saveDir);
    _checkStarting(torrent.id);

    // stream=false: rarest-first piece selection. See _streamPieceOrder.
    final task = dt.TorrentTask.newTask(
      withTotalLength(dtModel),
      saveDir,
      _streamPieceOrder,
    );
    _tasks[torrent.id] = task;
    _publishActivity(torrent.id);
    _wireEvents(torrent.id, task);
    await _configureTask(task);
    // A magnet resumed from its cached metadata has no announce list of its
    // own: the trackers only exist in the magnet link.
    _torrentTrackers[torrent.id] = <Uri>{
      ...dtModel.announces.map<Uri>((u) => Uri.parse(u.toString())),
      ...InfoHash.magnetTrackers(torrent.magnetLink ?? '').map(Uri.parse),
    }.toList();

    late final Map<dynamic, dynamic> startup;
    try {
      startup = await task.start();
    } catch (e, st) {
      _log(
        torrent.id,
        'task.start() failed: $e\n${st.toString().split('\n').take(5).join('\n')}',
      );
      debugPrint('[TorrentEngine] startFromFile failed for ${torrent.id}: $e');
      try {
        await task.stop(true);
      } catch (cleanupError) {
        _log(torrent.id, 'Cleanup after failed start: $cleanupError');
      }
      _cleanup(torrent.id);
      await _app.updateTorrentStatus(
        torrent.id,
        'error_start_failed',
      );
      rethrow;
    }
    _forceAllFilesNormalPriority(task);
    unawaited(_hideBtStateFilesOnWindows(saveDir, torrentId: torrent.id));
    _startUploadCount(torrent, startup['uploaded'] as int?);

    if (_pausedTorrentIds.contains(torrent.id)) {
      task.pause();
    }

    _startProgressTimer(torrent.id, task);
    _announceTrackers(torrent.id, task);
    _addDhtBootstrapNodes(task);

    _startPollTimer(torrent.id, task);
    _startScrapeTimer(torrent.id, task);

    final status = _pausedTorrentIds.contains(torrent.id)
        ? 'paused'
        : (_isTaskComplete(task) ? 'seeding' : 'downloading');
    await _app.updateTorrentStatus(torrent.id, status);
  }

  void _startProgressTimer(String id, dt.TorrentTask task) {
    _progressTimers[id]?.cancel();
    _lastProgressChangeAtByTorrent[id] = DateTime.now();
    _progressTimers[id] = Timer.periodic(const Duration(seconds: 5), (_) {
      if (!_isCurrentTask(id, task) ||
          _pausedTorrentIds.contains(id) ||
          _isTaskComplete(task)) {
        return;
      }
      _wakeIdlePeers(id, task);
      final idleFor =
          DateTime.now().difference(_lastProgressChangeAtByTorrent[id]!);
      if (task.connectedPeersNumber == 0 ||
          idleFor >= const Duration(seconds: 30)) {
        _discoverPeers(id, task);
      }
    });
  }

  /// How long one metadata downloader may go without receiving a piece
  /// before a fresh one takes over, asking the trackers and the DHT for
  /// peers again.
  ///
  /// The downloader itself used to stall for good on one dead peer; that is
  /// fixed in third_party/dtorrent_task_v2, and this stays as a safety net.
  static const Duration metadataRoundLength = Duration(seconds: 90);

  /// Total time spent asking for metadata before the torrent is parked as
  /// pending_metadata, which TorrentService retries with backoff.
  static const Duration metadataBudget = Duration(minutes: 10);

  final Map<String, int> _metadataPeers = {};
  final Set<String> _fetchingMetadataIds = {};

  Future<_FetchedMetadata> _fetchMetadata(
    String torrentId,
    String magnetUri, {
    List<CompactAddress> explicitPeers = const [],
  }) async {
    final deadline = DateTime.now().add(metadataBudget);
    Object? lastError;
    var round = 0;
    _fetchingMetadataIds.add(torrentId);
    _publishActivity(torrentId);
    try {
      while (DateTime.now().isBefore(deadline)) {
        _checkStarting(torrentId);
        round++;
        final downloader = dt.MetadataDownloader.fromMagnet(magnetUri);
        // A magnet's x.pe peers have the torrent, and may be the only ones
        // that do when no tracker or DHT node knows it yet.
        explicitPeers.forEach(downloader.addKnownPeer);
        final result = Completer<_FetchedMetadata>();
        // Handled here so a failure after the round has moved on is not an
        // unhandled error.
        final settled = result.future.then<void>((_) {}, onError: (_) {});
        var lastPieceAt = DateTime.now();

        final listener = downloader.createListener()
          ..on<dt.MetaDataDownloadProgress>((_) {
            lastPieceAt = DateTime.now();
          })
          ..on<dt.MetaDataDownloadComplete>((event) async {
            if (result.isCompleted) return;
            try {
              final bytes = Uint8List.fromList(event.data);
              final model = await _parseTorrentModelFromRawBencode(
                _decodeTorrentBencode(bytes),
              );
              if (!result.isCompleted) {
                // The peers that just served the metadata have the torrent;
                // they are handed to the download so it starts straight away.
                result.complete((
                  model: model,
                  bytes: bytes,
                  peers: downloader.activePeers.toList(),
                ));
              }
            } catch (e) {
              if (!result.isCompleted) result.completeError(e);
            }
          })
          ..on<dt.MetaDataDownloadFailed>((event) {
            if (!result.isCompleted) {
              result.completeError(StateError(event.error));
            }
          });

        unawaited(
            downloader.startDownload().then<void>((_) {}, onError: (Object e) {
          if (!result.isCompleted) result.completeError(e);
        }));

        try {
          while (!result.isCompleted) {
            await Future.any<void>([
              settled,
              _startCancellation[torrentId]!.future,
              Future<void>.delayed(const Duration(seconds: 3)),
            ]);
            _checkStarting(torrentId);
            if (result.isCompleted) break;
            _metadataPeers[torrentId] = downloader.activePeers.length;
            _publishActivity(torrentId);
            final now = DateTime.now();
            if (now.difference(lastPieceAt) >= metadataRoundLength ||
                now.isAfter(deadline)) {
              break;
            }
          }
          if (result.isCompleted) {
            final fetched = await result.future;
            _log(torrentId, 'Metadata downloaded (round $round).');
            return fetched;
          }
          _log(
            torrentId,
            'No metadata after round $round; retrying with fresh peers.',
          );
        } catch (e) {
          _checkStarting(torrentId);
          lastError = e;
          _log(torrentId, 'Metadata round $round failed: $e');
          await Future<void>.delayed(const Duration(seconds: 2));
        } finally {
          unawaited(listener.dispose().catchError((_) => false));
          unawaited(downloader.stop().catchError((_) {}));
        }
      }
    } finally {
      _fetchingMetadataIds.remove(torrentId);
      _metadataPeers.remove(torrentId);
      _publishActivity(torrentId);
    }
    throw TimeoutException(
      'Failed to fetch metadata for $torrentId after $round round(s)'
      '${lastError == null ? '' : ': $lastError'}',
    );
  }

  Future<void> _startFromMagnet(
    TorrentModel torrent, {
    String? destinationPath,
  }) async {
    final sourceMagnet = _resolveMagnetLinkForStart(torrent);
    if (sourceMagnet.isEmpty) {
      throw const FormatException('Invalid magnet link');
    }
    if ((torrent.magnetLink?.trim() ?? '') != sourceMagnet) {
      // Self-heal malformed persisted magnet links for future resumes.
      await _app.updateTorrent(
        torrent.copyWith(magnetLink: sourceMagnet),
      );
    }
    final parserMagnet = _canonicalMagnetForDtParser(sourceMagnet, torrent.id);
    final effectiveMagnet = _augmentMagnetWithFallbackTrackers(parserMagnet);
    final magnet = dt.MagnetParser.parse(parserMagnet) ??
        dt.MagnetParser.parse(effectiveMagnet);
    if (magnet == null) {
      String clip(String input) =>
          input.length <= 180 ? input : '${input.substring(0, 180)}...';
      throw FormatException(
        'Invalid magnet link '
        '[id=${torrent.id}, source=${clip(sourceMagnet)}, parser=${clip(parserMagnet)}, effective=${clip(effectiveMagnet)}]',
      );
    }

    // Step 1: fetch metadata from the swarm with caching and retry logic.
    dt.TorrentModel? dtModel;
    Uint8List? downloadedMetadataBytes;

    // First, try to load from cache (fastest path for resuming torrents)
    try {
      final infoHashString = _bytesToHex(Uint8List.fromList(magnet.infoHash));
      final cachedMetadata = await dt.MetadataDownloader.loadFromCache(
        infoHashString,
      );
      if (cachedMetadata != null) {
        _log(torrent.id, 'Using cached metadata from previous download');
        downloadedMetadataBytes = Uint8List.fromList(cachedMetadata);
        final msg = _decodeTorrentBencode(downloadedMetadataBytes);
        dtModel = await _parseTorrentModelFromRawBencode(msg);
      }
    } catch (e) {
      _log(torrent.id, 'Cache lookup failed (this is OK): $e');
    }

    // Cache miss: ask the swarm.
    var metadataPeers = const <dt.Peer>[];
    if (dtModel == null) {
      final fetched = await _fetchMetadata(torrent.id, effectiveMagnet,
          explicitPeers: _explicitMagnetPeers(sourceMagnet));
      dtModel = fetched.model;
      downloadedMetadataBytes = fetched.bytes;
      metadataPeers = fetched.peers;
    }

    if (downloadedMetadataBytes != null && downloadedMetadataBytes.isNotEmpty) {
      await cacheTorrentSource(torrent.id, downloadedMetadataBytes);
    }

    final resolvedName = dtModel.name.trim();
    final updatedName = resolvedName.isNotEmpty &&
            !resolvedName.toLowerCase().startsWith('magnet:')
        ? resolvedName
        : torrent.name;

    // Metadata reconstruction can normalize fields and alter encoded info bytes.
    // Keep swarm identity anchored to the magnet info-hash.
    if (!listEquals(dtModel.infoHashBuffer, magnet.infoHash) &&
        magnet.infoHash.length == 20) {
      dtModel = dt.TorrentModel(
        name: dtModel.name,
        files: dtModel.files,
        infoHashBuffer: Uint8List.fromList(magnet.infoHash),
        pieceLength: dtModel.pieceLength,
        pieces: dtModel.pieces,
        announces: dtModel.announces,
        nodes: dtModel.nodes,
        length: dtModel.length,
        version: dtModel.version,
        metaVersion: dtModel.metaVersion,
        fileTree: dtModel.fileTree,
        pieceLayers: dtModel.pieceLayers,
        rootHash: dtModel.rootHash,
        infoDictBytes: dtModel.infoDictBytes,
        rawData: dtModel.rawData,
      );
      _log(torrent.id, 'Adjusted torrent model info-hash to magnet xt hash.');
    }

    final preferredDownloadPath = destinationPath?.trim().isNotEmpty == true
        ? destinationPath
        : _storedDownloadDirForResume(torrent);
    final saveDir = await _resolveWritableDownloadDir(preferredDownloadPath);

    final totalBytes = dtModel.files.fold<int>(0, (s, f) => s + f.length);
    if (totalBytes > 0) {
      await _app.updateTorrent(
        torrent.copyWith(
          name: updatedName,
          totalSize: totalBytes,
        ),
      );
    } else {
      await _app.updateTorrent(
        torrent.copyWith(name: updatedName),
      );
    }

    await _adoptExistingData(torrent.id, dtModel, saveDir);
    _checkStarting(torrent.id);

    // stream=false: rarest-first piece selection. See _streamPieceOrder.
    final task = dt.TorrentTask.newTask(
      withTotalLength(dtModel),
      saveDir,
      _streamPieceOrder,
      magnet.webSeeds.isNotEmpty ? magnet.webSeeds : null,
      magnet.acceptableSources.isNotEmpty ? magnet.acceptableSources : null,
    );

    // Do not auto-apply magnet `so` file selection hints.
    // Many public magnets include `so` for partial/preview downloads, which can
    // make full-torrent progress appear hard-stuck at a fixed percent.
    // Keep default behavior aligned with mainstream clients: download full content
    // unless the user explicitly changes file priorities in-app.
    if (magnet.selectedFileIndices?.isNotEmpty == true) {
      _log(
        torrent.id,
        'Ignoring magnet so= file-selection hint to avoid implicit partial downloads.',
      );
    }

    _tasks[torrent.id] = task;
    _publishActivity(torrent.id);
    _wireEvents(torrent.id, task);
    await _configureTask(task);
    _torrentTrackers[torrent.id] = [
      ...magnet.trackers
          .map<Uri>((s) => Uri.parse(s.toString()))
          .where((u) => u.toString().isNotEmpty),
      ...dtModel.announces.map<Uri>((u) => Uri.parse(u.toString())),
    ];

    // Start task in background without blocking UI
    try {
      final startup = await task.start();
      _forceAllFilesNormalPriority(task);
      unawaited(_hideBtStateFilesOnWindows(saveDir, torrentId: torrent.id));
      _startUploadCount(torrent, startup['uploaded'] as int?);
    } catch (e, st) {
      _log(
        torrent.id,
        'task.start() failed: $e\n${st.toString().split('\n').take(5).join('\n')}',
      );
      debugPrint(
          '[TorrentEngine] startFromMagnet failed for ${torrent.id}: $e');
      try {
        await task.stop(true);
      } catch (cleanupError) {
        _log(torrent.id, 'Cleanup after failed start: $cleanupError');
      }
      _cleanup(torrent.id);
      await _app.updateTorrentStatus(
        torrent.id,
        'error_start_failed',
      );
      rethrow;
    }

    if (_pausedTorrentIds.contains(torrent.id)) {
      // Paused while the file list was still being fetched: keep the
      // metadata, but do not start downloading behind the user's back.
      task.pause();
      await _app.updateTorrentStatus(torrent.id, 'paused');
    }

    _startProgressTimer(torrent.id, task);
    _announceTrackers(torrent.id, task);
    _addDhtBootstrapNodes(task);

    // Hand off peers from the metadata fetch so the download starts at once.
    for (final peer in metadataPeers) {
      try {
        task.addPeer(peer.address, dt.PeerSource.manual, type: peer.type);
      } catch (e) {
        debugPrint('Peer add error: ${peer.address} $e');
      }
    }

    // Also add explicit peers declared in x.pe magnet params when available.
    _addExplicitMagnetPeers(sourceMagnet, task);

    final status = _pausedTorrentIds.contains(torrent.id)
        ? 'paused'
        : (_isTaskComplete(task) ? 'seeding' : 'downloading');
    await _app.updateTorrentStatus(torrent.id, status);
    _startPollTimer(torrent.id, task);
    _startScrapeTimer(torrent.id, task);
  }

  void _addExplicitMagnetPeers(String magnetUri, dt.TorrentTask task) {
    for (final compact in _explicitMagnetPeers(magnetUri)) {
      try {
        task.addPeer(compact, dt.PeerSource.manual, type: dt.PeerType.TCP);
      } catch (_) {}
      try {
        task.addPeer(compact, dt.PeerSource.manual, type: dt.PeerType.UTP);
      } catch (_) {}
    }
  }

  /// The peers a magnet link names in its x.pe parameters.
  List<CompactAddress> _explicitMagnetPeers(String magnetUri) {
    try {
      return MagnetLink.parse(magnetUri)
          .peers
          .map(_parseExplicitPeerEntry)
          .whereType<CompactAddress>()
          .toList();
    } catch (_) {
      // Invalid or absent x.pe entries are non-fatal.
      return const [];
    }
  }

  CompactAddress? _parseExplicitPeerEntry(String entry) {
    final value = entry.trim();
    if (value.isEmpty) return null;

    String host;
    String portPart;

    if (value.startsWith('[')) {
      final endBracket = value.indexOf(']');
      if (endBracket <= 1 || endBracket + 2 > value.length) return null;
      host = value.substring(1, endBracket);
      if (value[endBracket + 1] != ':') return null;
      portPart = value.substring(endBracket + 2);
    } else {
      final lastColon = value.lastIndexOf(':');
      if (lastColon <= 0 || lastColon == value.length - 1) return null;
      host = value.substring(0, lastColon);
      portPart = value.substring(lastColon + 1);
    }

    final port = int.tryParse(portPart);
    if (port == null || port <= 0 || port > 65535) return null;

    final ip = InternetAddress.tryParse(host);
    if (ip == null) return null;
    return CompactAddress(ip, port);
  }

  Future<dt.TorrentModel> _parseTorrentModelFromRawBencode(
    dynamic rawMetadata,
  ) async {
    if (rawMetadata is! Map) {
      throw const FormatException(
          'Invalid metadata: expected bencoded dictionary');
    }

    final normalizedRoot = _normalizeBencodeMap(rawMetadata);
    if (normalizedRoot is! Map<String, dynamic>) {
      throw const FormatException('Invalid metadata after normalization');
    }

    final dynamic nestedInfo = normalizedRoot['info'];
    final infoMap = nestedInfo is Map
        ? Map<String, dynamic>.from(_normalizeBencodeMap(nestedInfo) as Map)
        : Map<String, dynamic>.from(normalizedRoot);

    if (infoMap.isEmpty) {
      throw const FormatException(
          'Invalid torrent metadata: info dictionary is empty');
    }

    _ensureInfoNameIsString(infoMap);
    _ensureFilePathsAreString(infoMap);
    _normalizePiecesField(infoMap);

    final torrentMap = <String, dynamic>{};
    if (nestedInfo is Map) {
      torrentMap.addAll(normalizedRoot);
    }
    torrentMap['info'] = infoMap;
    _ensureAnnounceFieldsAreString(torrentMap);

    return dt.TorrentParser.parseFromMap(torrentMap);
  }

  void _normalizePiecesField(Map<String, dynamic> info) {
    final piecesValue = info['pieces'];
    if (piecesValue is List) {
      // Some decoders can return piece bytes as List<int> segments, assemble to Uint8List.
      try {
        final bytes = <int>[];
        for (final segment in piecesValue) {
          if (segment is int) {
            bytes.add(segment);
          } else if (segment is Uint8List) {
            bytes.addAll(segment);
          } else if (segment is List<int>) {
            bytes.addAll(segment);
          }
        }
        info['pieces'] = Uint8List.fromList(bytes);
      } catch (_) {
        // If conversion fails, leave as-is and allow parser to report a better error.
      }
    }
  }

  void _ensureInfoNameIsString(Map<String, dynamic> info) {
    final decoded = _decodeBencodeString(name: info['name']);
    if (decoded != null && decoded.isNotEmpty) {
      info['name'] = decoded;
    }
  }

  void _ensureAnnounceFieldsAreString(Map<String, dynamic> info) {
    final announce = _decodeBencodeString(name: info['announce']);
    if (announce != null && announce.isNotEmpty) {
      info['announce'] = announce;
    }

    if (info['announce-list'] is List) {
      info['announce-list'] = (info['announce-list'] as List).map((tier) {
        if (tier is List) {
          return tier.map((url) {
            final decoded = _decodeBencodeString(name: url);
            return decoded ?? url;
          }).toList();
        }
        return tier;
      }).toList();
    }
  }

  void _ensureFilePathsAreString(Map<String, dynamic> info) {
    if (info['files'] is List) {
      for (final entry in (info['files'] as List)) {
        if (entry is Map && entry.containsKey('path')) {
          final pathList = entry['path'];
          if (pathList is List) {
            entry['path'] = pathList.map((component) {
              final decoded = _decodeBencodeString(name: component);
              return decoded ?? component.toString();
            }).toList();
          }
        }
      }
    }

    if (info['file tree'] is Map) {
      // Convert file tree keys and names from Uint8List to String if needed.
      info['file tree'] = _normalizeFileTreeKeys(info['file tree']);
    }
  }

  Map<String, dynamic> _normalizeFileTreeKeys(dynamic treeData) {
    if (treeData is! Map) return {};
    final result = <String, dynamic>{};
    for (final entry in treeData.entries) {
      final key = _decodeBencodeString(name: entry.key) ?? entry.key.toString();
      final value = entry.value;
      if (value is Map) {
        if (value.containsKey('')) {
          final subentry = value[''];
          if (subentry is Map) {
            final lengthValue = subentry['length'];
            final piecesRoot = subentry['pieces root'];
            final resSub = <String, dynamic>{};
            if (lengthValue is int) resSub['length'] = lengthValue;
            if (piecesRoot is Uint8List) resSub['pieces root'] = piecesRoot;
            result[key] = {'': resSub};
          } else {
            result[key] = value;
          }
        } else {
          result[key] = _normalizeFileTreeKeys(value);
        }
      } else {
        result[key] = value;
      }
    }
    return result;
  }

  dynamic _normalizeBencodeMap(dynamic value) {
    if (value is Map) {
      return Map<String, dynamic>.fromEntries(
        value.entries.map((entry) {
          final key =
              _decodeBencodeString(name: entry.key) ?? entry.key.toString();
          return MapEntry(key, _normalizeBencodeMap(entry.value));
        }),
      );
    }

    if (value is List) {
      return value.map((item) => _normalizeBencodeMap(item)).toList();
    }

    if (value is Uint8List) {
      // Keep raw bytes for binary fields (pieces, roots etc), decode names separately.
      return value;
    }

    return value;
  }

  String? _decodeBencodeString({required dynamic name}) {
    if (name is String) {
      return name;
    }
    if (name is Uint8List) {
      try {
        return utf8.decode(name, allowMalformed: true);
      } catch (_) {
        return null;
      }
    }
    if (name is List<int>) {
      try {
        return utf8.decode(name, allowMalformed: true);
      } catch (_) {
        return null;
      }
    }
    if (name is List) {
      final bytes = <int>[];
      for (final item in name) {
        if (item is int) {
          bytes.add(item);
        } else {
          return null;
        }
      }
      try {
        return utf8.decode(bytes, allowMalformed: true);
      } catch (_) {
        return null;
      }
    }
    return null;
  }

  /// Asks every idle peer for blocks again.
  ///
  /// dtorrent_task_v2 only asks a peer for more blocks when something happens
  /// on that peer's connection: a block arrives, it unchokes us, or it
  /// announces a new piece. A peer that found nothing left to ask for goes
  /// idle, and blocks that are freed later (a peer disconnected with requests
  /// open, or a piece failed its hash check) are not offered to it again. A
  /// seeder never announces new pieces, so it stays idle for good, and once
  /// every connected peer is idle the download stalls, often just short of
  /// 100 %.
  ///
  /// This replaces a call to TorrentTask.requestPiece, which does not exist:
  /// it threw (and was ignored) once for every missing piece.
  void _wakeIdlePeers(String torrentId, dt.TorrentTask task) {
    if (!_isCurrentTask(torrentId, task) ||
        _pausedTorrentIds.contains(torrentId)) {
      return;
    }
    if (_isTaskComplete(task)) return;
    final peers = task.activePeers?.toList();
    if (peers == null || peers.isEmpty) return;
    for (final peer in peers) {
      // A peer that is choking us refuses requests, and a busy one asks for
      // more by itself as its blocks arrive.
      if (peer.isDisposed || peer.chokeMe || !peer.isSleeping) continue;
      task.requestPieces(peer);
    }
  }

  void _wireEvents(String torrentId, dt.TorrentTask task) {
    task.createListener()
      ..on<dt.StateFileUpdated>((_) {
        _emitStats(torrentId, task);
      })
      ..on<dt.TaskTrackerAnnounced>((_) {
        if (_isCurrentTask(torrentId, task)) {
          _send(_TrackerAnnounced(torrentId, DateTime.now()));
        }
      })
      ..on<dt.TaskWriteFailed>((_) {
        if (_isCurrentTask(torrentId, task)) {
          _log(torrentId,
              'Download paused because a piece could not be written.');
          pauseTorrent(torrentId);
        }
      })
      ..on<dt.TaskCompleted>((_) => _finishDownload(torrentId, task));
  }

  Future<void> _finishDownload(String id, dt.TorrentTask task) async {
    if (!_isCurrentTask(id, task)) return;
    try {
      final hasOutput = await _verifyOutputExists(task);
      if (!_isCurrentTask(id, task)) return;
      if (!hasOutput) {
        await _app.updateTorrentStatus(id, 'error_missing_output');
        return;
      }
      _emitStats(id, task);
      await _app.updateTorrentStatus(
          id, _pausedTorrentIds.contains(id) ? 'paused' : 'seeding');
      await _app.invalidateDiskSnapshot(id);
      final torrent = await _app.getTorrentById(id);
      if (torrent != null && _isCurrentTask(id, task)) {
        await _app.showDownloadComplete(torrent.name);
      }
    } catch (e) {
      _log(id, 'Completion update failed: $e');
    }
  }

  Future<bool> _verifyOutputExists(dt.TorrentTask task) async {
    for (final file in task.metaInfo.files) {
      if (file.length == 0) continue;
      final path = p.join(
          task.savePath, file.path.replaceAll('/', Platform.pathSeparator));
      try {
        if (await FileSystemEntity.type(path, followLinks: false) !=
                FileSystemEntityType.file ||
            await File(path).length() < file.length) {
          return false;
        }
      } on FileSystemException {
        return false;
      }
    }
    return task.metaInfo.files.isNotEmpty;
  }

  void _startPollTimer(String torrentId, dt.TorrentTask task) {
    _pollTimers[torrentId]?.cancel();
    _pollTimers[torrentId] = Timer.periodic(const Duration(seconds: 2), (_) {
      if (!_tasks.containsKey(torrentId)) {
        _pollTimers.remove(torrentId)?.cancel();
        return;
      }
      _emitStats(torrentId, task);
    });
  }

  /// Restart the poll loop for all active tasks.
  /// Called after window restore to fix frozen progress displays.
  void restartAllPolling() {
    final now = DateTime.now();
    if (now.difference(_lastPollingRestartAt).inSeconds < 10) {
      return;
    }
    _lastPollingRestartAt = now;

    for (final entry in _tasks.entries.toList()) {
      _pollTimers[entry.key]?.cancel();
      _startPollTimer(entry.key, entry.value);
    }
    unawaited(_app.refreshTorrentStates());
  }

  void _publishActivity(String id, {bool? complete}) {
    final task = _tasks[id];
    final starting = _startingTorrentIds.contains(id);
    final downloading = _startCancellation[id]?.isCompleted != true &&
        !_pausedTorrentIds.contains(id) &&
        (task == null ? starting : !(complete ?? _isTaskComplete(task)));
    _send(_TorrentActivity(id, task != null, downloading,
        _fetchingMetadataIds.contains(id), _metadataPeers[id] ?? 0));
  }

  void _emitStats(String torrentId, dt.TorrentTask task) {
    if (!_isCurrentTask(torrentId, task)) return;
    final isPaused = _pausedTorrentIds.contains(torrentId);
    final downloaded = task.downloaded ?? 0;
    final uploaded = _uploadedTotal(torrentId, task);
    final dlSpeed = task.currentDownloadSpeed * 1000; // bytes/ms → bytes/s
    final ulSpeed = task.uploadSpeed * 1000;
    final peers = task.connectedPeersNumber;

    int seeders = task.seederNumber;
    int leechers = (peers - seeders).clamp(0, peers);

    if (task.activePeers != null) {
      seeders = task.activePeers!.where((p) => p.isSeeder).length;
      leechers = task.activePeers!.where((p) => !p.isSeeder).length;
    }

    final scrapedSeeders = _scrapedSeedersByTorrent[torrentId] ?? 0;
    final scrapedLeechers = _scrapedLeechersByTorrent[torrentId] ?? 0;
    if (scrapedSeeders > seeders) seeders = scrapedSeeders;
    if (scrapedLeechers > leechers) leechers = scrapedLeechers;

    final progress = task.progress;
    _recordProgressSample(torrentId, progress);
    final totalLength = task.metaInfo.length ?? task.metaInfo.totalSize;
    final complete = _isTaskComplete(task);
    final state = isPaused ? 'paused' : (complete ? 'seeding' : 'downloading');

    final seededRatio = totalLength > 0 ? (uploaded / totalLength) : 0.0;
    if (!isPaused &&
        complete &&
        _enforceSeedingPolicyIfNeeded(torrentId, seededRatio)) {
      return;
    }
    _publishActivity(torrentId, complete: complete);
    final stalledNearCompletion = progress >= 0.95 &&
        ((_lastProgressChangeAtByTorrent[torrentId] == null)
            ? false
            : DateTime.now()
                        .difference(
                          _lastProgressChangeAtByTorrent[torrentId]!,
                        )
                        .inSeconds >=
                    90 &&
                state != 'seeding');
    final msg = state == 'paused'
        ? 'Paused • ${(progress * 100).toStringAsFixed(1)}%'
        : state == 'seeding'
            // The ratio, not a percentage: "0.0% shared back" next to a
            // finished download read as if the download had been lost.
            ? 'Seeding • ratio ${seededRatio.toStringAsFixed(2)} • ${_formatByteCount(uploaded)} uploaded • ${peers == 0 ? 'waiting for peers' : '$peers peer${peers == 1 ? '' : 's'} connected'}'
            : peers == 0
                ? 'Searching for peers...'
                : stalledNearCompletion
                    ? 'Stalled near completion • ${(progress * 100).toStringAsFixed(1)}% • $peers peer${peers == 1 ? '' : 's'}'
                    : downloaded == 0
                        ? 'Connected to $peers peer${peers == 1 ? '' : 's'}, waiting for pieces...'
                        : '${(progress * 100).toStringAsFixed(1)}% - $peers peer${peers == 1 ? '' : 's'}';

    int dhtNodes = 0;
    int trackers = 0;
    String connectionMsg;

    try {
      dhtNodes = (task as dynamic).dhtNodeCount ?? dhtNodes;
    } catch (_) {
      // ignore - no available field
    }
    try {
      trackers = (task as dynamic).trackerPeersNumber ?? trackers;
    } catch (_) {
      // ignore if unavailable
    }

    if (peers > 0) {
      connectionMsg =
          'Connected to $peers peers (DHT: $dhtNodes, Trackers: $trackers)';
    } else if (dhtNodes == 0) {
      connectionMsg =
          'No DHT nodes yet. Continuing bootstrap and tracker retries.';
    } else if (trackers == 0) {
      connectionMsg =
          'DHT active, trackers quiet. Continuing long-lived peer discovery.';
    } else {
      connectionMsg =
          'No peers discovered yet. Continuing DHT/tracker discovery.';
    }

    _send(
      TorrentEngineStatus(
        torrentId: torrentId,
        downloaded: downloaded,
        uploaded: uploaded,
        progress: progress,
        state: state,
        peers: peers,
        dhtNodes: dhtNodes,
        trackers: trackers,
        seeders: seeders,
        leechers: leechers,
        downloadSpeed: isPaused ? 0.0 : dlSpeed,
        uploadSpeed: isPaused ? 0.0 : ulSpeed,
        seedingProgress: seededRatio.clamp(0.0, 1.0),
        statusMessage: msg,
        connectionMessage: connectionMsg,
      ),
    );
  }

  /// Stops a finished torrent's seeding when Settings says to: seeding off,
  /// or the seeding ratio reached. Only for finished torrents; it used to
  /// pause downloads too, all of them when seeding was switched off.
  bool _enforceSeedingPolicyIfNeeded(String torrentId, double seededRatio) {
    final reason = _seedingStopReason(
        settings, _seedRatioByTorrent[torrentId], seededRatio);
    if (reason == null) return false;
    _log(torrentId, 'Auto-pausing seeding: $reason.');
    pauseTorrent(torrentId);
    return true;
  }

  /// Why seeding should stop at [seededRatio] (uploaded / size), or null.
  /// [ownCap] is the torrent's own limit: null for the one in Settings, 0
  /// for none.
  static String? _seedingStopReason(
      _TorrentSettings settings, double? ownCap, double seededRatio) {
    if (ownCap != null && ownCap <= 0) return null;
    if (!settings.allowSeedingAfterComplete) {
      return 'seeding is disabled in settings';
    }
    final cap = ownCap ?? settings.maxSeedingRatio;
    if (cap > 0 && seededRatio >= cap) {
      return 'ratio ${seededRatio.toStringAsFixed(2)} reached the cap '
          '${cap.toStringAsFixed(2)}';
    }
    return null;
  }

  String _formatByteCount(int bytes) {
    if (bytes <= 0) return '0 B';
    const units = ['B', 'KB', 'MB', 'GB', 'TB'];
    var value = bytes.toDouble();
    var unit = 0;
    while (value >= 1024 && unit < units.length - 1) {
      value /= 1024;
      unit++;
    }
    return '${value.toStringAsFixed(unit == 0 ? 0 : 1)} ${units[unit]}';
  }

  void _startScrapeTimer(String torrentId, dt.TorrentTask task) {
    _scrapeTimers[torrentId]?.cancel();
    _scrapeTimers[torrentId] = Timer.periodic(const Duration(seconds: 30), (_) {
      _doScrape(torrentId, task);
    });
    _doScrape(torrentId, task);
  }

  Future<void> _doScrape(String torrentId, dt.TorrentTask task) async {
    if (!_isCurrentTask(torrentId, task) || !_scraping.add(task)) return;
    try {
      final result = await task.scrapeTracker();
      if (!result.isSuccess || !_isCurrentTask(torrentId, task)) return;
      final stats = result.getStatsForInfoHash(task.metaInfo.infoHash);
      if (stats == null) return;
      final existing = await _app.getTorrentById(torrentId);
      if (existing == null) return;
      await _app.updateTorrent(
        existing.copyWith(seeders: stats.complete, leechers: stats.incomplete),
      );
      _scrapedSeedersByTorrent[torrentId] = stats.complete;
      _scrapedLeechersByTorrent[torrentId] = stats.incomplete;
    } catch (_) {
      // Best-effort  -  scrape must never crash the engine.
    } finally {
      _scraping.remove(task);
    }
  }

  // ─────────────────────────────────────────────────────────────────────────
  // Disk-based state recovery
  // ─────────────────────────────────────────────────────────────────────────

  /// Mark a file as hidden on Windows so .bt.state files don't confuse users.
  /// Safe no-op on non-Windows platforms.
  /// Mark a file as hidden so .bt.state files don't clutter Explorer.
  /// Uses the `attrib` shell command  -  no win32 FFI import needed,
  /// so this compiles cleanly on Android too. Fire-and-forget.
  void markFileHiddenOnWindows(String filePath) {
    if (!Platform.isWindows) return;
    Process.run('attrib', [
      '+h',
      filePath,
    ]).catchError((_) => ProcessResult(0, 1, '', ''));
  }

  /// Explicit file verification closes the writer before changing resume data.
  Future<void> forceStateRecovery(String torrentId) async {
    await recheckTorrent(torrentId);
  }

  Future<void> _hideBtStateFilesOnWindows(
    String directoryPath, {
    String? torrentId,
  }) async {
    if (!Platform.isWindows) return;

    final dir = Directory(directoryPath);
    if (!await dir.exists()) return;

    final normalizedId = torrentId?.trim().toLowerCase();

    await for (final entity in dir.list(recursive: false, followLinks: false)) {
      if (entity is! File) continue;

      final name = p.basename(entity.path).toLowerCase();
      final isStateFile = name.endsWith('.bt.state');
      final isStateBackup =
          name.contains('.bt.state.backup.') || name.contains('.bt.state.bak');
      if (!isStateFile && !isStateBackup) continue;

      if (normalizedId != null && normalizedId.isNotEmpty) {
        final belongsToTorrent = name == '$normalizedId.bt.state' ||
            name.startsWith('$normalizedId.bt.state.backup.') ||
            name.startsWith('$normalizedId.bt.state.bak');
        if (!belongsToTorrent) continue;
      }

      markFileHiddenOnWindows(entity.path);
    }
  }

  Future<dt.TorrentModel?> _loadCachedModelForRedownload(
    TorrentModel torrent,
  ) async {
    try {
      final cacheKey = torrent.id.trim().toLowerCase();
      if (cacheKey.isEmpty) return null;
      final cachedMetadata = await dt.MetadataDownloader.loadFromCache(
        cacheKey,
      );
      if (cachedMetadata == null) return null;
      final decoded = _decodeTorrentBencode(
        Uint8List.fromList(cachedMetadata),
      );
      return _parseTorrentModelFromRawBencode(decoded);
    } catch (e) {
      debugPrint('forceRedownload: metadata cache unavailable: $e');
      return null;
    }
  }

  Future<dt.TorrentModel?> _loadModelFromTorrentFileForRedownload(
    TorrentModel torrent,
  ) async {
    try {
      final path = torrent.filePath?.trim() ?? '';
      if (torrent.type != 'torrent_file' || !_isTorrentFilePath(path)) {
        return null;
      }
      try {
        return dt.TorrentModel.parse(path);
      } catch (_) {
        final bytes = await File(path).readAsBytes();
        final decoded = _decodeTorrentBencode(bytes);
        return _parseTorrentModelFromRawBencode(decoded);
      }
    } catch (e) {
      debugPrint('forceRedownload: torrent file parse failed: $e');
      return null;
    }
  }

  Set<String> _relativeFilePathsFromModel(dt.TorrentModel model) {
    return model.files
        .map((f) => f.path.replaceAll('\\', '/').trim())
        .where((s) => s.isNotEmpty)
        .toSet();
  }

  /// Deletes the files [torrentId] downloaded, and only those; see
  /// [TorrentContentDeleter]. Stops the torrent first so none is open.
  ///
  /// Returns null, and deletes nothing, when the torrent's file list is not
  /// known, such as a magnet that never got its metadata.
  Future<TorrentContentDeletion?> deleteTorrentContent(String torrentId) async {
    final torrent = await _app.getTorrentById(torrentId);
    if (torrent == null) return null;
    // The running task has the file list for sure; read it before stopping.
    final model =
        _tasks[torrentId]?.metaInfo ?? await _loadModelForDelete(torrent);
    await stopTorrent(torrentId);
    if (model == null) {
      _log(torrentId, 'Delete files: file list unknown, nothing deleted.');
      return null;
    }
    // The folder the download went to: the same choice startTorrent makes.
    final saveDir = await _resolveWritableDownloadDir(
      _storedDownloadDirForResume(torrent),
    );
    final result = await TorrentContentDeleter.delete(
      saveDir: saveDir,
      relativeFiles: _relativeFilePathsFromModel(model),
      stateFileName: '${model.infoHash}.bt.state',
    );
    _log(
      torrentId,
      'Delete files in $saveDir: ${result.deleted.length} deleted, '
      '${result.missing.length} already gone, ${result.failed.length} in use, '
      '${result.skipped.length} skipped.',
    );
    return result;
  }

  /// A .torrent file of [torrentId] to share, or null while its metadata is
  /// not known (a magnet that has not got its file list yet).
  ///
  /// Taken from the copy the engine keeps or the .torrent it was added from,
  /// or built around the metadata a magnet fetched. Whatever the source, its
  /// info dictionary must hash to the torrent's own info-hash.
  Future<Uint8List?> torrentFileFor(String torrentId) async {
    final torrent = await _app.getTorrentById(torrentId);
    if (torrent == null) return null;
    final hash = torrent.id.trim().toLowerCase();
    bool isThisTorrent(Uint8List info) =>
        !RegExp(r'^[0-9a-f]{40}$').hasMatch(hash) ||
        TorrentFileExport.matches(info, hash);

    final files = [
      (await _tryGetManagedTorrentSource(torrent.id))?.path,
      _sourceTorrentPath(torrent),
    ];
    for (final path in files) {
      if (path == null) continue;
      try {
        final bytes = await File(path).readAsBytes();
        final info = TorrentFileExport.infoOf(bytes);
        if (info != null && isThisTorrent(info)) return bytes;
      } catch (e) {
        debugPrint('torrentFileFor: could not read $path: $e');
      }
    }
    final cached = await dt.MetadataDownloader.loadFromCache(hash);
    if (cached != null) {
      final info = Uint8List.fromList(cached);
      if (isThisTorrent(info)) {
        return TorrentFileExport.build(
          info,
          trackers: TorrentFileExport.trackersOf(torrent.magnetLink),
        );
      }
    }
    return null;
  }

  /// The torrent's file list from what is kept on disk: the .torrent it was
  /// added from, the copy the engine keeps, or the metadata cache.
  Future<dt.TorrentModel?> _loadModelForDelete(TorrentModel torrent) async {
    final sources = [
      _sourceTorrentPath(torrent),
      (await _tryGetManagedTorrentSource(torrent.id))?.path,
    ];
    for (final path in sources) {
      if (path == null) continue;
      try {
        final bytes = await File(path).readAsBytes();
        return await _parseTorrentModelFromRawBencode(
          _decodeTorrentBencode(bytes),
        );
      } catch (e) {
        debugPrint('Delete files: could not read $path: $e');
      }
    }
    return _loadCachedModelForRedownload(torrent);
  }

  Future<void> forceRedownload(String torrentId) async {
    if (_forceRedownloadInFlight.contains(torrentId)) {
      debugPrint(
        'forceRedownload: request ignored because another force-redownload is already running for $torrentId',
      );
      return;
    }
    _forceRedownloadInFlight.add(torrentId);
    try {
      final runningModel = _tasks[torrentId]?.metaInfo;
      await stopTorrent(torrentId);
      await Future.delayed(const Duration(milliseconds: 200));

      final torrent = await _app.getTorrentById(torrentId);
      if (torrent == null) throw StateError('Torrent not found: $torrentId');

      final filePath = torrent.filePath?.trim() ?? '';
      final configuredDir = settings.downloadDestination.trim();
      final preferredPath = configuredDir.isNotEmpty
          ? configuredDir
          : (filePath.isNotEmpty && !_isTorrentFilePath(filePath)
              ? filePath
              : null);
      final saveDir = await _resolveWritableDownloadDir(preferredPath);

      final relativePaths = <String>{};
      if (runningModel != null) {
        relativePaths.addAll(_relativeFilePathsFromModel(runningModel));
      }

      if (relativePaths.isEmpty) {
        final fileModel = await _loadModelFromTorrentFileForRedownload(torrent);
        if (fileModel != null) {
          relativePaths.addAll(_relativeFilePathsFromModel(fileModel));
        }
      }

      if (relativePaths.isEmpty) {
        final cachedModel = await _loadCachedModelForRedownload(torrent);
        if (cachedModel != null) {
          relativePaths.addAll(_relativeFilePathsFromModel(cachedModel));
        }
      }

      if (relativePaths.isEmpty) {
        throw StateError(
          'Redownload requires file paths for ${torrent.id}; close the torrent and retry after metadata is available.',
        );
      }

      final lockedPaths = (await TorrentContentDeleter.delete(
        saveDir: saveDir,
        relativeFiles: relativePaths,
      ))
          .failed;

      if (lockedPaths.isNotEmpty) {
        final sample = lockedPaths.take(3).join(', ');
        throw StateError(
          'Redownload blocked because these files are in use: $sample',
        );
      }

      // Reset visible state immediately so UI drops to 0% before restart.
      await _app.updateTorrent(
        torrent.copyWith(
          status: 'downloading',
          bytesDown: 0,
          bytesUp: 0,
          completedAt: null,
          seeders: 0,
          leechers: 0,
        ),
      );
      await _app.resetProgressTracking(torrentId);
      unawaited(_app.refreshTorrentStates());
      await startTorrent(torrentId, destinationPath: saveDir);
    } finally {
      _forceRedownloadInFlight.remove(torrentId);
    }
  }

  void _cleanup(String torrentId) {
    _pollTimers.remove(torrentId)?.cancel();
    _scrapeTimers.remove(torrentId)?.cancel();
    _progressTimers.remove(torrentId)?.cancel();
    _lastDiscovery.remove(torrentId);
    _torrentTrackers.remove(torrentId);
    _uploadedBytesByTorrent.remove(torrentId);
    _uploadedOffsetByTorrent.remove(torrentId);
    _scrapedSeedersByTorrent.remove(torrentId);
    _scrapedLeechersByTorrent.remove(torrentId);
    _lastReportedProgressByTorrent.remove(torrentId);
    _lastProgressChangeAtByTorrent.remove(torrentId);
    _pausedTorrentIds.remove(torrentId);
    _tasks.remove(torrentId);
    _publishActivity(torrentId);
  }

  Future<void> stopTorrent(String id) async {
    final recheck = _rechecking[id];
    if (recheck != null) {
      _stopAfterRecheck.add(id);
      try {
        await recheck;
      } catch (_) {
        // Stop the task even if verification failed.
      }
    }
    await _stopTask(id);
  }

  Future<void> _stopTask(String torrentId) => _stopping.putIfAbsent(
        torrentId,
        () => _stopTorrent(torrentId).whenComplete(() {
          _stopping.remove(torrentId);
        }),
      );

  Future<void> _stopTorrent(String torrentId) async {
    final start = _startFinished[torrentId];
    final cancellation = _startCancellation[torrentId];
    if (cancellation != null && !cancellation.isCompleted) {
      cancellation.complete();
    }
    if (start != null) {
      _publishActivity(torrentId);
      await start.future;
    }
    final task = _tasks[torrentId];
    if (task != null) {
      try {
        await task.stop(true);
      } catch (e) {
        debugPrint('stopTorrent: task stop failed (non-fatal): $e');
      }
    }
    _cleanup(torrentId);
    await _app.clearRuntimeStatus(torrentId);
    try {
      await _app.updateTorrentStatus(torrentId, 'paused');
    } catch (e) {
      debugPrint('stopTorrent: status update failed (non-fatal): $e');
    }
  }

  /// Returns relative file paths from the running task's torrent model.
  /// Used by disk scan to stat specific files instead of recursive scans.
  List<String> getKnownRelativePaths(String torrentId) {
    try {
      final task = _tasks[torrentId];
      if (task == null) return const [];
      final files = task.metaInfo.files;
      return files.map((f) => f.path).toList();
    } catch (_) {
      return const [];
    }
  }

  void pauseTorrent(String torrentId) {
    final task = _tasks[torrentId];
    _pausedTorrentIds.add(torrentId);
    _publishActivity(torrentId);
    task?.pause();
    if (task != null) {
      _emitStats(torrentId, task);
    }
    unawaited(
      _app.updateTorrentStatus(torrentId, 'paused').catchError(
            (Object e) => debugPrint('pauseTorrent status write failed: $e'),
          ),
    );
  }

  /// For a finished torrent the user resumes: when the seeding limit is what
  /// stopped it, it keeps seeding from now on, also after a restart. The
  /// limit used to pause it again at once, so Resume did nothing.
  Future<void> keepSeedingIfLimitReached(
    String torrentId, {
    required double? ownLimit,
    required int uploaded,
    required int size,
  }) async {
    final ratio = size > 0 ? uploaded / size : 0.0;
    if (_seedingStopReason(settings, ownLimit, ratio) == null) return;
    _seedRatioByTorrent[torrentId] = 0;
    await _app.setSeedRatioLimit(torrentId, 0);
  }

  void resumeTorrent(String torrentId) {
    final task = _tasks[torrentId];
    if (task != null && _isTaskComplete(task)) {
      unawaited(keepSeedingIfLimitReached(
        torrentId,
        ownLimit: _seedRatioByTorrent[torrentId],
        uploaded: _uploadedTotal(torrentId, task),
        size: task.metaInfo.length ?? task.metaInfo.totalSize,
      ).catchError(
          (Object e) => debugPrint('resumeTorrent limit write failed: $e')));
    }
    _pausedTorrentIds.remove(torrentId);
    _publishActivity(torrentId);
    task?.resume();
    if (task != null) _wakeIdlePeers(torrentId, task);
    if (task != null) {
      _emitStats(torrentId, task);
    }
    final status =
        task != null && _isTaskComplete(task) ? 'seeding' : 'downloading';
    unawaited(
      _app.updateTorrentStatus(torrentId, status).catchError(
            (Object e) => debugPrint('resumeTorrent status write failed: $e'),
          ),
    );
  }

  bool _isTorrentFilePath(String? path) {
    if (path == null) return false;
    final normalized = path.trim().toLowerCase();
    return normalized.isNotEmpty && normalized.endsWith('.torrent');
  }

  bool _isMissingTorrentSourceError(Object error) {
    if (error is FileSystemException) {
      final message = error.message.toLowerCase();
      if (message.contains('does not exist') ||
          message.contains('cannot open file')) {
        return true;
      }
    }
    if (error is PathNotFoundException) {
      return true;
    }
    final text = error.toString().toLowerCase();
    return text.contains('pathnotfoundexception') ||
        text.contains('cannot open file');
  }

  String? _sourceTorrentPath(TorrentModel torrent) {
    final explicit = torrent.vaultLink?.trim();
    if (_isTorrentFilePath(explicit)) {
      return explicit;
    }
    final legacy = torrent.filePath?.trim();
    if (_isTorrentFilePath(legacy)) {
      return legacy;
    }
    return null;
  }

  void _forceAllFilesNormalPriority(dt.TorrentTask task) {
    try {
      final files = task.metaInfo.files;
      if (files.isEmpty) return;
      final priorities = <int, dt.FilePriority>{
        for (var i = 0; i < files.length; i++) i: dt.FilePriority.normal,
      };
      task.setFilePriorities(priorities);
    } catch (e) {
      debugPrint('Could not normalize file priorities (non-fatal): $e');
    }
  }

  String? _storedDownloadDirForResume(TorrentModel torrent) {
    final path = torrent.filePath?.trim();
    if (path == null || path.isEmpty) return null;
    if (_isTorrentFilePath(path)) {
      final configured = settings.downloadDestination.trim();
      if (configured.isNotEmpty) {
        return configured;
      }
      try {
        return File(path).parent.path;
      } catch (_) {
        return null;
      }
    }
    return path;
  }

  bool _isTaskComplete(dt.TorrentTask task) =>
      (task.metaInfo.length ?? task.metaInfo.totalSize) > 0 &&
      (task.fileManager?.isAllComplete ?? false);

  void pauseAll() {
    for (final id in {..._tasks.keys, ..._startingTorrentIds}) {
      pauseTorrent(id);
    }
  }

  void resumeAll() {
    for (final id in {..._tasks.keys, ..._startingTorrentIds}) {
      resumeTorrent(id);
    }
  }

  Future<void> stopAll() async {
    final ids = {..._tasks.keys, ..._startingTorrentIds};
    for (final id in ids) {
      await stopTorrent(id);
    }
  }

  /// Closes every running torrent before the app quits, without pausing it,
  /// so it carries on at the next launch. A running torrent saves what it
  /// has done every two seconds; this saves the rest and closes its files.
  /// Gives up after [timeout] so quitting never hangs on a torrent.
  Future<void> closeForExit({
    Duration timeout = const Duration(seconds: 3),
  }) async {
    _closing = true;
    for (final cancellation in _startCancellation.values) {
      if (!cancellation.isCompleted) cancellation.complete();
    }
    final tasks = _tasks.values.toList();
    await Future.wait(tasks.map((task) async {
      try {
        await task.stop(true);
      } catch (e) {
        debugPrint('closeForExit: a torrent did not close cleanly: $e');
      }
    })).timeout(timeout, onTimeout: () => const []);
  }

  Future<File> _managedTorrentSourceFile(String torrentId) async {
    final dir = await _app.sourceDirectory();
    return File(p.join(dir, '${torrentId.toLowerCase()}.torrent'));
  }

  Future<File?> _tryGetManagedTorrentSource(String torrentId) async {
    try {
      final file = await _managedTorrentSourceFile(torrentId);
      if (await file.exists()) return file;
      return null;
    } catch (_) {
      return null;
    }
  }

  String _augmentMagnetWithFallbackTrackers(String magnetLink) {
    if (!magnetLink.toLowerCase().startsWith('magnet:')) {
      return magnetLink;
    }

    final existing = RegExp(r'[?&]tr=([^&]+)', caseSensitive: false)
        .allMatches(magnetLink)
        .map((m) {
      try {
        return Uri.decodeComponent(m.group(1)!);
      } catch (_) {
        return m.group(1)!;
      }
    }).toSet();

    final additions = <String>[];
    for (final tracker in _fallbackTrackers) {
      if (existing.add(tracker)) {
        additions.add('tr=${Uri.encodeComponent(tracker)}');
      }
    }
    if (additions.isEmpty) return magnetLink;

    final separator = magnetLink.contains('?') ? '&' : '?';
    return '$magnetLink$separator${additions.join('&')}';
  }

  String _resolveMagnetLinkForStart(TorrentModel torrent) {
    final normalizedStored = _normalizeMagnetUri(torrent.magnetLink ?? '');
    if (_canParseMagnet(normalizedStored)) {
      return normalizedStored;
    }

    // Recovery path for legacy/dirty DB entries: extract btih from either the
    // torrent id or the stored magnet text and rebuild a canonical magnet URI.
    final candidate = _extractInfoHashCandidate(torrent.id) ??
        _extractInfoHashCandidate(normalizedStored) ??
        _extractInfoHashCandidate(torrent.magnetLink ?? '');
    if (candidate != null) {
      final dn = Uri.encodeComponent(torrent.name.trim());
      final isBtmh = RegExp(r'^[A-Fa-f0-9]{62}$|^[A-Fa-f0-9]{64}$').hasMatch(
        candidate,
      );
      final xt = isBtmh
          ? 'xt=urn:btmh:1220${candidate.toLowerCase()}'
          : 'xt=urn:btih:$candidate';
      final fallback = 'magnet:?$xt${dn.isEmpty ? '' : '&dn=$dn'}';
      return fallback;
    }
    return '';
  }

  /// The magnet the engine runs: the info-hash plus the link's own trackers
  /// and web seeds. The display name is left out so an odd character in it
  /// cannot make the parser reject the link.
  ///
  /// This used to drop the trackers as well, so a torrent only ever asked
  /// the built-in fallback list and DHT for peers. For nyaa releases the
  /// tracker in the link is where most of the swarm is.
  String _canonicalMagnetForDtParser(String sourceMagnet, String fallbackId) {
    final btih = _extractBtihCandidate(sourceMagnet) ??
        _extractBtihCandidate(fallbackId);
    if (btih != null) {
      return InfoHash.engineMagnet(btih, sourceMagnet: sourceMagnet);
    }
    final btmh = _extractBtmhCandidate(sourceMagnet) ??
        _extractBtmhCandidate(fallbackId);
    if (btmh != null) {
      final trackers = InfoHash.magnetTrackers(sourceMagnet)
          .map((t) => '&tr=${Uri.encodeComponent(t)}')
          .join();
      return 'magnet:?xt=urn:btmh:1220$btmh$trackers';
    }
    return sourceMagnet;
  }

  String _normalizeMagnetUri(String value) {
    var magnet = value.trim();
    if (magnet.isEmpty) return '';

    magnet = magnet.replaceAll('&amp;', '&');

    if ((magnet.startsWith('"') && magnet.endsWith('"')) ||
        (magnet.startsWith("'") && magnet.endsWith("'"))) {
      magnet = magnet.substring(1, magnet.length - 1).trim();
    }

    // Handle encoded clipboard payloads like magnet%3A%3Fxt%3D...
    final loweredEncoded = magnet.toLowerCase();
    if (loweredEncoded.startsWith('magnet%3a') ||
        loweredEncoded.startsWith('magnet%3a%3f')) {
      try {
        magnet = Uri.decodeFull(magnet).trim();
      } catch (_) {
        // Keep original if decoding fails.
      }
    }

    // Handle links copied without the scheme.
    if (!magnet.toLowerCase().startsWith('magnet:') &&
        magnet.contains('xt=urn:')) {
      magnet = magnet.startsWith('?') ? 'magnet:$magnet' : 'magnet:?$magnet';
    }

    // Canonicalize scheme casing for strict parsers.
    final lowered = magnet.toLowerCase();
    if (lowered.startsWith('magnet:?') && !magnet.startsWith('magnet:?')) {
      magnet = 'magnet:?${magnet.substring(8)}';
    }

    return magnet;
  }

  String? _extractBtihCandidate(String value) {
    final source = value.trim();
    if (source.isEmpty) return null;

    final exactHex = RegExp(r'^[a-fA-F0-9]{40}$').firstMatch(source);
    if (exactHex != null) {
      return source.toLowerCase();
    }

    // Base32 hashes (and ids saved from them by older versions) come back
    // as hex, which is what the engine and the metadata cache use.
    final exactBase32 = RegExp(r'^[A-Za-z2-7]{32}$').firstMatch(source);
    if (exactBase32 != null) {
      return InfoHash.normalizeBtih(source);
    }

    final urnMatch = RegExp(
      r'urn:btih:([A-Za-z0-9]{32}|[A-Fa-f0-9]{40})',
      caseSensitive: false,
    ).firstMatch(source);
    if (urnMatch != null) {
      final normalized = InfoHash.normalizeBtih(urnMatch.group(1)!);
      if (normalized != null) return normalized;
    }

    final hexInText = RegExp(r'([A-Fa-f0-9]{40})').firstMatch(source);
    if (hexInText != null) {
      return hexInText.group(1)!.toLowerCase();
    }

    final base32InText = RegExp(r'([A-Za-z2-7]{32})').firstMatch(source);
    if (base32InText != null) {
      return InfoHash.normalizeBtih(base32InText.group(1)!);
    }

    return null;
  }

  String? _extractBtmhCandidate(String value) {
    final source = value.trim();
    if (source.isEmpty) return null;

    final exactHex = RegExp(
      r'^[A-Fa-f0-9]{62}$|^[A-Fa-f0-9]{64}$',
    ).firstMatch(source);
    if (exactHex != null) {
      return source.toLowerCase();
    }

    final urnMatch = RegExp(
      r'urn:btmh:(?:1220)?([A-Fa-f0-9]{62}|[A-Fa-f0-9]{64})',
      caseSensitive: false,
    ).firstMatch(source);
    if (urnMatch != null) {
      return urnMatch.group(1)!.toLowerCase();
    }

    final hexInText = RegExp(r'([A-Fa-f0-9]{62}|[A-Fa-f0-9]{64})').firstMatch(
      source,
    );
    if (hexInText != null) {
      return hexInText.group(1)!.toLowerCase();
    }
    return null;
  }

  String? _extractInfoHashCandidate(String value) {
    return _extractBtihCandidate(value) ?? _extractBtmhCandidate(value);
  }

  bool _canParseMagnet(String magnet) {
    if (magnet.isEmpty) return false;
    try {
      return dt.MagnetParser.parse(magnet) != null;
    } catch (_) {
      return false;
    }
  }

  Future<String> _resolveWritableDownloadDir(String? preferredPath) async {
    final candidates = <String>[];
    if (preferredPath != null && preferredPath.trim().isNotEmpty) {
      candidates.add(preferredPath.trim());
    }

    final configured = settings.downloadDestination.trim();
    if (configured.isNotEmpty && !candidates.contains(configured)) {
      candidates.add(configured);
    }

    final docs = await _app.documentsDirectory();
    final appPrivate = p.join(docs, 'TorrentSpireAI');
    if (!candidates.contains(appPrivate)) {
      candidates.add(appPrivate);
    }

    for (final path in candidates) {
      if (await _canWriteToDirectory(path)) {
        if (Platform.isAndroid &&
            preferredPath != null &&
            preferredPath.trim().isNotEmpty &&
            path != preferredPath.trim()) {
          debugPrint(
            '[Android] Download path "$preferredPath" is not writable. Falling back to "$path".',
          );
        }
        if (Platform.isAndroid && settings.downloadDestination.trim() != path) {
          await _app.setDownloadDestination(path);
        }
        return path;
      }
    }

    // Last-resort fallback should always be app-private docs.
    final fallback = Directory(appPrivate);
    if (!await fallback.exists()) {
      await fallback.create(recursive: true);
    }
    if (Platform.isAndroid) {
      debugPrint(
        '[Android] All configured download paths failed write test. Using app-private "$fallback".',
      );
      await _app.setDownloadDestination(fallback.path);
    }
    return fallback.path;
  }

  Future<bool> _canWriteToDirectory(String path) async {
    try {
      final dir = Directory(path);
      if (!await dir.exists()) {
        await dir.create(recursive: true);
      }
      final probe = File(
        '${dir.path}${Platform.pathSeparator}.vts_write_probe_${DateTime.now().microsecondsSinceEpoch}',
      );
      await probe.writeAsString('ok', flush: true);
      if (await probe.exists()) {
        await probe.delete();
      }
      return true;
    } catch (e) {
      return false;
    }
  }
}
