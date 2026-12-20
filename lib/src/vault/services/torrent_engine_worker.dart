part of 'torrent_engine_service.dart';

typedef _TorrentSettings = ({
  bool useDht,
  String downloadDestination,
  bool allowSeedingAfterComplete,
  double maxSeedingRatio,
});

_TorrentSettings _currentTorrentSettings() {
  final settings = SettingsService.instance;
  return (
    useDht: settings.useDht,
    downloadDestination: settings.downloadDestination,
    allowSeedingAfterComplete: settings.allowSeedingAfterComplete,
    maxSeedingRatio: settings.maxSeedingRatio,
  );
}

class _TorrentActivity {
  const _TorrentActivity(this.id, this.running, this.downloading,
      this.fetchingMetadata, this.metadataPeers);

  final String id;
  final bool running;
  final bool downloading;
  final bool fetchingMetadata;
  final int metadataPeers;
}

class _TrackerAnnounced {
  const _TrackerAnnounced(this.id, this.at);

  final String id;
  final DateTime at;
}

enum _TorrentCommand {
  start,
  stop,
  pause,
  resume,
  pauseAll,
  resumeAll,
  restartPolling,
  keepSeeding,
  refresh,
  reannounce,
  refreshDht,
  recover,
  redownload,
  recheck,
  logs,
  relativePaths,
  deleteContent,
  export,
  cacheSource,
  removeSource,
  hideFile,
  stopAll,
  close,
}

enum _TorrentHostCommand {
  getTorrent,
  updateTorrent,
  updateStatus,
  setSeedLimit,
  refreshStates,
  clearRuntimeStatus,
  invalidateDiskSnapshot,
  resetProgressTracking,
  proxyConfig,
  setDownloadDestination,
  documentsDirectory,
  sourceDirectory,
  showDownloadComplete,
}

typedef _WorkerCall = ({int id, Enum command, Object? data});
typedef _WorkerReply = ({int id, Object? value, Object? error, String? stack});

/// Both ends of the connection can make requests. Only plain data goes over
/// it, so no task, file handle, database connection or closure crosses isolates.
class _TorrentRpc {
  _TorrentRpc(this.port);

  final SendPort port;
  final _pending = <int, Completer<Object?>>{};
  int _nextId = 0;
  Object? _closedWith;

  Future<T> call<T>(Enum command, [Object? data]) async {
    if (_closedWith case final error?) throw error;
    final id = _nextId++;
    final reply = Completer<Object?>();
    _pending[id] = reply;
    try {
      port.send((id: id, command: command, data: data));
      return await reply.future as T;
    } finally {
      _pending.remove(id);
    }
  }

  void receive(_WorkerReply reply) {
    final pending = _pending.remove(reply.id);
    if (reply.error case final error?) {
      pending?.completeError(error, StackTrace.fromString(reply.stack ?? ''));
    } else {
      pending?.complete(reply.value);
    }
  }

  Future<void> respond(
      _WorkerCall call, FutureOr<Object?> Function() run) async {
    try {
      final value = await run();
      port.send((id: call.id, value: value, error: null, stack: null));
    } catch (error, stack) {
      try {
        // Preserve typed errors such as TimeoutException for metadata retry.
        port.send(
            (id: call.id, value: null, error: error, stack: stack.toString()));
      } on ArgumentError {
        port.send((
          id: call.id,
          value: null,
          error: RemoteError('$error', '$stack'),
          stack: '$stack'
        ));
      }
    }
  }

  void close(Object error) {
    _closedWith = error;
    for (final pending in _pending.values) {
      pending.completeError(error);
    }
    _pending.clear();
  }
}

class _TorrentWorker {
  _TorrentWorker(this._onEvent, this._onExit) {
    _messages.listen(_receive);
    SettingsService.torrentEngineChanges.addListener(_sendSettings);
    unawaited(_spawn());
  }

  final void Function(Object) _onEvent;
  final void Function(_TorrentWorker) _onExit;
  final _messages = ReceivePort('Torrent engine replies');
  final _ready = Completer<_TorrentRpc>();
  Isolate? _isolate;
  _TorrentRpc? _rpc;
  bool _closed = false;

  Future<void> _spawn() async {
    try {
      final isolate = await Isolate.spawn(
        _runTorrentWorker,
        (_messages.sendPort, _currentTorrentSettings()),
        onExit: _messages.sendPort,
        onError: _messages.sendPort,
        debugName: 'Torrent engine',
      );
      if (_closed) {
        isolate.kill(priority: Isolate.immediate);
      } else {
        _isolate = isolate;
      }
    } catch (error) {
      close(error);
    }
  }

  Future<T> call<T>(_TorrentCommand command, [Object? data]) async =>
      (await _ready.future).call<T>(command, data);

  void _sendSettings() => _rpc?.port.send(_currentTorrentSettings());

  void _receive(Object? message) {
    switch (message) {
      case SendPort():
        final rpc = _rpc = _TorrentRpc(message);
        _sendSettings();
        _ready.complete(rpc);
      case _WorkerReply():
        _rpc?.receive(message);
      case _WorkerCall():
        unawaited(_rpc!.respond(message, () => _runHostCommand(message)));
      case null:
        close(StateError('Torrent engine stopped unexpectedly'));
      case [final String error, final String stack]:
        debugPrint('Torrent engine failed: $error\n$stack');
        close(RemoteError(error, stack));
      default:
        _onEvent(message);
    }
  }

  void close([Object? error]) {
    if (_closed) return;
    _closed = true;
    final reason = error ?? StateError('Torrent engine closed');
    SettingsService.torrentEngineChanges.removeListener(_sendSettings);
    _messages.close();
    _isolate?.kill(priority: Isolate.immediate);
    _rpc?.close(reason);
    if (!_ready.isCompleted) _ready.completeError(reason);
    _onExit(this);
  }
}

void _runTorrentWorker((SendPort, _TorrentSettings) bootstrap) {
  // Network callbacks from the torrent libraries can fail after a peer or
  // tracker has closed. Keep those errors in the worker and keep the other
  // torrents running. Command failures still go back to their own caller.
  DateTime? lastError;
  runZonedGuarded(() {
    final (port, settings) = bootstrap;
    final rpc = _TorrentRpc(port);
    final runtime =
        _TorrentEngineRuntime(_TorrentEngineHost(rpc), port.send, settings);
    final commands = ReceivePort('Torrent engine commands');
    commands.listen((Object? message) {
      if (message is _WorkerCall) {
        unawaited(
            rpc.respond(message, () => _runTorrentCommand(runtime, message)));
      } else if (message is _WorkerReply) {
        rpc.receive(message);
      } else if (message is _TorrentSettings) {
        runtime.settings = message;
      }
    });
    port.send(commands.sendPort);
  }, (Object error, StackTrace stack) {
    final now = DateTime.now();
    final last = lastError;
    if (last == null || now.difference(last) >= const Duration(seconds: 30)) {
      lastError = now;
      debugPrint('Torrent background callback failed: $error\n$stack');
    }
  });
}

FutureOr<Object?> _runTorrentCommand(
    _TorrentEngineRuntime runtime, _WorkerCall call) {
  final data = call.data;
  switch (call.command as _TorrentCommand) {
    case _TorrentCommand.start:
      final (id, path) = data as (String, String?);
      return runtime.startTorrent(id, destinationPath: path);
    case _TorrentCommand.stop:
      return runtime.stopTorrent(data as String);
    case _TorrentCommand.pause:
      runtime.pauseTorrent(data as String);
    case _TorrentCommand.resume:
      runtime.resumeTorrent(data as String);
    case _TorrentCommand.pauseAll:
      runtime.pauseAll();
    case _TorrentCommand.resumeAll:
      runtime.resumeAll();
    case _TorrentCommand.restartPolling:
      runtime.restartAllPolling();
    case _TorrentCommand.keepSeeding:
      final (id, ownLimit, uploaded, size) =
          data as (String, double?, int, int);
      return runtime.keepSeedingIfLimitReached(id,
          ownLimit: ownLimit, uploaded: uploaded, size: size);
    case _TorrentCommand.refresh:
      return runtime.forceRefresh(data as String);
    case _TorrentCommand.reannounce:
      return runtime.forceTrackerReannounce(data as String);
    case _TorrentCommand.refreshDht:
      return runtime.forceDhtRefresh(data as String);
    case _TorrentCommand.recover:
      return runtime.forceStateRecovery(data as String);
    case _TorrentCommand.redownload:
      return runtime.forceRedownload(data as String);
    case _TorrentCommand.recheck:
      return runtime.recheckTorrent(data as String);
    case _TorrentCommand.logs:
      return runtime.getLogs(data as String);
    case _TorrentCommand.relativePaths:
      return runtime.getKnownRelativePaths(data as String);
    case _TorrentCommand.deleteContent:
      return runtime.deleteTorrentContent(data as String);
    case _TorrentCommand.export:
      return runtime.torrentFileFor(data as String);
    case _TorrentCommand.cacheSource:
      final (id, bytes) = data as (String, List<int>);
      return runtime.cacheTorrentSource(id, bytes);
    case _TorrentCommand.removeSource:
      return runtime.removeCachedTorrentSource(data as String);
    case _TorrentCommand.hideFile:
      runtime.markFileHiddenOnWindows(data as String);
    case _TorrentCommand.stopAll:
      return runtime.stopAll();
    case _TorrentCommand.close:
      return runtime.closeForExit();
  }
  return null;
}

FutureOr<Object?> _runHostCommand(_WorkerCall call) async {
  final torrents = TorrentService.instance;
  final data = call.data;
  switch (call.command as _TorrentHostCommand) {
    case _TorrentHostCommand.getTorrent:
      return torrents.getTorrentById(data as String);
    case _TorrentHostCommand.updateTorrent:
      await torrents.updateTorrent(data as TorrentModel);
    case _TorrentHostCommand.updateStatus:
      final (id, status) = data as (String, String);
      await torrents.updateTorrentStatus(id, status);
    case _TorrentHostCommand.setSeedLimit:
      final (id, limit) = data as (String, double);
      await torrents.setSeedRatioLimit(id, limit);
    case _TorrentHostCommand.refreshStates:
      await torrents.refreshTorrentStates();
    case _TorrentHostCommand.clearRuntimeStatus:
      torrents.clearRuntimeStatus(data as String);
    case _TorrentHostCommand.invalidateDiskSnapshot:
      torrents.invalidateDiskSnapshot(data as String);
    case _TorrentHostCommand.resetProgressTracking:
      torrents.resetProgressTracking(data as String);
    case _TorrentHostCommand.proxyConfig:
      return NetworkProxyService.torrentProxyConfig();
    case _TorrentHostCommand.setDownloadDestination:
      await SettingsService.instance.setDownloadDestination(data as String);
    case _TorrentHostCommand.documentsDirectory:
      return (await getApplicationDocumentsDirectory()).path;
    case _TorrentHostCommand.sourceDirectory:
      return AppDataLocation.pathOf('torrent_sources');
    case _TorrentHostCommand.showDownloadComplete:
      await NotificationService.instance.showDownloadComplete(data as String);
  }
  return null;
}

class _TorrentEngineHost {
  _TorrentEngineHost(this._rpc);

  final _TorrentRpc _rpc;

  Future<TorrentModel?> getTorrentById(String id) =>
      _rpc.call(_TorrentHostCommand.getTorrent, id);
  Future<void> updateTorrent(TorrentModel torrent) =>
      _rpc.call(_TorrentHostCommand.updateTorrent, torrent);
  Future<void> updateTorrentStatus(String id, String status) =>
      _rpc.call(_TorrentHostCommand.updateStatus, (id, status));
  Future<void> setSeedRatioLimit(String id, double limit) =>
      _rpc.call(_TorrentHostCommand.setSeedLimit, (id, limit));
  Future<void> refreshTorrentStates() =>
      _rpc.call(_TorrentHostCommand.refreshStates);
  Future<void> clearRuntimeStatus(String id) =>
      _rpc.call(_TorrentHostCommand.clearRuntimeStatus, id);
  Future<void> invalidateDiskSnapshot(String id) =>
      _rpc.call(_TorrentHostCommand.invalidateDiskSnapshot, id);
  Future<void> resetProgressTracking(String id) =>
      _rpc.call(_TorrentHostCommand.resetProgressTracking, id);
  Future<dt.ProxyConfig?> proxyConfig() =>
      _rpc.call(_TorrentHostCommand.proxyConfig);
  Future<void> setDownloadDestination(String path) =>
      _rpc.call(_TorrentHostCommand.setDownloadDestination, path);
  Future<String> documentsDirectory() =>
      _rpc.call(_TorrentHostCommand.documentsDirectory);
  Future<String> sourceDirectory() =>
      _rpc.call(_TorrentHostCommand.sourceDirectory);
  Future<void> showDownloadComplete(String name) =>
      _rpc.call(_TorrentHostCommand.showDownloadComplete, name);
}
