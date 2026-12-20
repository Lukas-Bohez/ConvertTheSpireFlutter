import 'dart:async';
import 'dart:io';

import 'package:dart_ipify/dart_ipify.dart';
import 'package:dtorrent_task_v2/src/torrent/torrent_model.dart';
import 'package:dtorrent_common/dtorrent_common.dart';
import 'package:dtorrent_task_v2/src/peer/protocol/peer_events.dart';
import 'package:dtorrent_task_v2/src/peer/swarm/peers_manager_events.dart';
import 'package:events_emitter2/events_emitter2.dart';
import 'package:logging/logging.dart';

import '../protocol/peer.dart';
import '../extensions/pex.dart';
import '../extensions/holepunch.dart';
import '../../torrent/torrent_version.dart';
import '../../filter/ip_filter.dart';
import '../../proxy/proxy_manager.dart';

const MAX_ACTIVE_PEERS = 50;

const MAX_WRITE_BUFFER_SIZE = 10 * 1024 * 1024;

const MAX_UPLOADED_NOTIFY_SIZE = 1024 * 1024; // 1 mb

var _log = Logger('PeersManager');

///
/// TODO:
/// - The external Suggest Piece/Fast Allow requests are not handled.
class PeersManager with Holepunch, PEX, EventsEmittable<PeerEvent> {
  final List<InternetAddress> IGNORE_IPS = [
    InternetAddress.tryParse('0.0.0.0')!,
    InternetAddress.tryParse('127.0.0.1')!
  ];

  bool _disposed = false;

  bool get isDisposed => _disposed;

  final Set<Peer> _activePeers = {};

  final Map<Peer, EventsListener<PeerEvent>> _peerListeners = {};

  final Set<CompactAddress> _peersAddress = {};

  final Set<InternetAddress> _incomingAddress = {};
  final _pending = <CompactAddress, (PeerSource, PeerType?)>{};
  final _recentFailures = <CompactAddress, DateTime>{};
  static const _maxConnecting = 8;
  static const _maxPending = 160;

  InternetAddress? localExternalIP;

  IPFilter? _ipFilter;

  ProxyManager? _proxyManager;

  final TorrentModel _metaInfo;

  int _uploaded = 0;

  int _downloaded = 0;

  int? _startedTime;

  int? _endTime;

  int _uploadedNotifySize = 0;

  final List<List> _remoteRequest = [];

  bool _paused = false;

  Timer? _keepAliveTimer;
  Timer? _retryTimer;

  final _pausedRequest = <Peer, int>{};

  final Map<String, List> _pausedRemoteRequest = {};

  final String _localPeerId;

  TorrentVersion? _torrentVersion;

  PeersManager(
    this._localPeerId,
    this._metaInfo, {
    IPFilter? ipFilter,
  }) {
    _ipFilter = ipFilter;
    _init();
    // Start pex interval
    startPEX();
  }

  /// Set torrent version for v2/hybrid support
  void setTorrentVersion(TorrentVersion version) {
    _torrentVersion = version;
    // Update existing peers
    for (var peer in _activePeers) {
      peer.setTorrentVersion(version);
    }
  }

  /// Set IP filter for blocking/allowing peers
  void setIPFilter(IPFilter? filter) {
    _ipFilter = filter;
    _log.info('IP filter ${filter != null ? "enabled" : "disabled"}');
  }

  /// Get current IP filter
  IPFilter? get ipFilter => _ipFilter;

  /// Set proxy manager for peer connections
  void setProxyManager(ProxyManager? manager) {
    _proxyManager = manager;
    _log.info('Proxy manager ${manager != null ? "enabled" : "disabled"}');
  }

  /// Get current proxy manager
  ProxyManager? get proxyManager => _proxyManager;

  Future<void> _init() async {
    try {
      localExternalIP = InternetAddress.tryParse(await Ipify.ipv4());
    } catch (e) {
      // Do nothing
    }
  }

  /// Task is paused
  bool get isPaused => _paused;

  /// All peers number. Include the connecting peer.
  int get peersNumber {
    if (_peersAddress.isEmpty) return 0;
    return _peersAddress.length;
  }

  /// All connected peers number. Include seeder.
  int get connectedPeersNumber {
    if (_activePeers.isEmpty) return 0;
    return _activePeers.length;
  }

  /// All seeder number
  int get seederNumber {
    if (_activePeers.isEmpty) return 0;
    var c = 0;
    return _activePeers.fold(c, (previousValue, element) {
      if (element.isSeeder) {
        return previousValue + 1;
      }
      return previousValue;
    });
  }

  /// Since first peer connected to end time ,
  ///
  /// The end time is current, but once `dispose` this class
  /// the end time is when manager was disposed.
  int get liveTime {
    if (_startedTime == null) return 0;
    var passed = DateTime.now().millisecondsSinceEpoch - _startedTime!;
    if (_endTime != null) {
      passed = _endTime! - _startedTime!;
    }
    return passed;
  }

  /// Average download speed , b/ms
  ///
  /// This speed calculation : `total download content bytes` / [liveTime]
  double get averageDownloadSpeed {
    var live = liveTime;
    if (live == 0) return 0.0;
    return _downloaded / live;
  }

  /// Drops a request the task won't answer (see [Peer.rejectRemoteRequest]).
  void dropRemoteRequest(Peer peer, int index, int begin, int length) {
    final i = _remoteRequest.indexWhere((request) =>
        request[0] == index && request[1] == begin && request[2] == peer);
    if (i != -1) _remoteRequest.removeAt(i);
    peer.rejectRemoteRequest(index, begin, length);
  }

  /// Bytes sent to peers since this manager started.
  int get uploaded => _uploaded;

  /// Average upload speed , b/ms
  ///
  /// This speed calculation : `total upload content bytes` / [liveTime]
  double get averageUploadSpeed {
    var live = liveTime;
    if (live == 0) return 0.0;
    return _uploaded / live;
  }

  /// Current download speed , b/ms
  ///
  /// This speed calculation: sum(`active peer download speed`)
  double get currentDownloadSpeed {
    if (_activePeers.isEmpty) return 0.0;
    return _activePeers.fold(
        0.0, (p, element) => p + element.currentDownloadSpeed);
  }

  /// Current upload speed , b/ms
  ///
  /// This speed calculation: sum(`active peer upload speed`)
  double get uploadSpeed {
    if (_activePeers.isEmpty) return 0.0;
    return _activePeers.fold(
        0.0, (p, element) => p + element.averageUploadSpeed);
  }

  void _hookPeer(Peer peer) {
    if (peer.address.address == localExternalIP) return;
    if (_peerExist(peer)) return;
    _peerListeners[peer] = peer.createListener();
    // emit all peer events
    _peerListeners[peer]!.listen((event) => events.emit(event));
    _peerListeners[peer]!
      ..on<PeerDisposeEvent>(_processPeerDispose)
      ..on<PeerInterestedChanged>(_processInterestedChange)
      ..on<PeerConnected>(_peerConnected)
      ..on<PeerPieceEvent>(_processReceivePiece)
      ..on<PeerRequestEvent>(_processRemoteRequest)
      ..on<PeerSuggestPiece>(_processSuggestPiece)
      ..on<ExtendedEvent>((event) =>
          _processExtendedMessage(peer, event.eventName, event.data));
    _registerExtended(peer);
    peer.connect();
  }

  ///  Add supported extensions here
  void _registerExtended(Peer peer) {
    _log.fine('registering extensions for peer ${peer.address}');
    peer.registerExtend('ut_pex');
    peer.registerExtend('ut_holepunch');
  }

  void _unHookPeer(Peer peer) {
    peer.events.dispose();
    _peerListeners[peer]?.dispose();
    _peerListeners.remove(peer);
  }

  bool _peerExist(Peer id) {
    return _activePeers.contains(id);
  }

  void _processExtendedMessage(Peer source, String name, dynamic data) {
    _log.fine('Processing Extended Message $name');
    if (name == 'ut_holepunch') {
      parseHolepunchMessage(data);
    }
    if (name == 'ut_pex') {
      parsePEXDatas(source, data);
    }
    if (name == 'handshake') {
      if (localExternalIP != null &&
          data['yourip'] != null &&
          (data['yourip'].length == 4 || data['yourip'].length == 16)) {
        InternetAddress myIp;
        try {
          myIp = InternetAddress.fromRawAddress(data['yourip']);
        } catch (e) {
          return;
        }
        if (IGNORE_IPS.contains(myIp)) return;
        localExternalIP = InternetAddress.fromRawAddress(data['yourip']);
      }
    }
  }

  /// Add a new peer [address] , the default [type] is `PeerType.TCP`,
  /// [socket] is null.
  ///
  /// Usually [socket] is null , unless this peer was incoming connection, but
  /// this type peer was managed by [TorrentTask] , user don't need to know that.
  ///
  /// Returns whether a peer was made for it. A [socket] (an incoming
  /// connection) that is not taken is left to the caller to close.
  bool addNewPeerAddress(CompactAddress? address, PeerSource source,
      {PeerType? type, dynamic socket}) {
    if (address == null || isDisposed) return false;
    if (IGNORE_IPS.contains(address.address)) return false;
    if (address.address == localExternalIP) return false;

    // Check IP filter
    if (_ipFilter != null && _ipFilter!.isBlocked(address.address)) {
      _log.fine('Peer ${address.address} blocked by IP filter');
      return false;
    }
    if (_peersAddress.contains(address)) return false;
    if (socket == null) {
      final retryAt = _recentFailures[address];
      if (retryAt != null && DateTime.now().isBefore(retryAt)) return false;
      if (_pending.containsKey(address) || _pending.length >= _maxPending) {
        return false;
      }
      _pending[address] = (source, type);
      _connectPending();
      return true;
    }
    if (_peerListeners.length >= MAX_ACTIVE_PEERS) return false;
    return _connect(address, source, type: type, socket: socket);
  }

  void _connectPending() {
    _retryTimer?.cancel();
    while (!isDisposed &&
        !_paused &&
        _pending.isNotEmpty &&
        _peerListeners.length < MAX_ACTIVE_PEERS &&
        _peerListeners.length - _activePeers.length < _maxConnecting) {
      final now = DateTime.now();
      CompactAddress? next;
      DateTime? earliestRetry;
      for (final address in _pending.keys) {
        final retryAt = _recentFailures[address];
        if (retryAt == null || !now.isBefore(retryAt)) {
          next = address;
          break;
        }
        if (earliestRetry == null || retryAt.isBefore(earliestRetry)) {
          earliestRetry = retryAt;
        }
      }
      if (next == null) {
        if (earliestRetry != null) {
          _retryTimer = Timer(earliestRetry.difference(now), _connectPending);
        }
        return;
      }
      final (source, type) = _pending.remove(next)!;
      if (!_peersAddress.contains(next)) {
        _connect(next, source, type: type);
      }
    }
  }

  void replaceIdlePeer(bool Function(int) localHave) {
    if (_pending.isEmpty || _peerListeners.length < MAX_ACTIVE_PEERS) return;
    for (final peer in _activePeers) {
      if (peer.isDisposed || !peer.isSleeping) continue;
      if (peer.chokeMe || peer.remoteCompletePieces.every(localHave)) {
        unawaited(peer.dispose('Making room for a different peer'));
        return;
      }
    }
  }

  bool _connect(CompactAddress address, PeerSource source,
      {PeerType? type, dynamic socket}) {
    if (socket != null) {
      // Indicates that it is an actively connected peer, and currently, only one IP address is allowed to connect at a time.
      if (!_incomingAddress.add(address.address)) {
        _log.warning(
            'Incoming connection from ${address.address} is ignored, already connected, multiple connections from the same IP are not allowed.');
        return false;
      }
    }
    // TODO: should we allow reconnects?
    // _activePeers.removeWhere((p) => p.address == address);
    // _peersAddress.remove(address);
    if (!_peersAddress.add(address)) {
      if (socket != null) _incomingAddress.remove(address.address);
      return false;
    }
    Peer? peer;
    if (_metaInfo.pieces == null) {
      _log.warning(
          'Cannot create peer: torrent has no pieces (v2-only torrent?)');
    } else if (type == null || type == PeerType.TCP) {
      peer = Peer.newTCPPeer(
        address,
        _metaInfo.infoHashBuffer,
        _metaInfo.pieces!.length,
        socket,
        source,
        proxyManager: _proxyManager,
      );
    } else if (type == PeerType.UTP) {
      peer = Peer.newUTPPeer(address, _metaInfo.infoHashBuffer,
          _metaInfo.pieces!.length, socket, source);
    }
    if (peer != null) {
      // Set torrent version for v2/hybrid support in handshake
      if (_torrentVersion != null) {
        peer.setTorrentVersion(_torrentVersion!);
      }
      _hookPeer(peer);
      return true;
    }
    _peersAddress.remove(address);
    if (socket != null) _incomingAddress.remove(address.address);
    return false;
  }

  /// When read the resource content complete , invoke this method to notify
  /// this class to send it to related peer.
  ///
  /// [pieceIndex] is the index of the piece, [begin] is the byte index of the whole
  /// contents , [block] should be uint8 list, it's the sub-piece contents bytes.
  ///
  /// An empty [block] means the read failed: whoever asked for it is turned
  /// down instead of left waiting.
  void readSubPieceComplete(int pieceIndex, int begin, List<int> block) {
    if (block.isEmpty) {
      _remoteRequest.removeWhere((request) {
        if (request[0] != pieceIndex || request[1] != begin) return false;
        final peer = request[2] as Peer;
        final pending = peer.remoteRequestBuffer
            .where((r) => r[0] == pieceIndex && r[1] == begin);
        for (final r in pending.toList()) {
          peer.rejectRemoteRequest(r[0], r[1], r[2]);
        }
        return true;
      });
      return;
    }
    var dindex = [];
    for (var i = 0; i < _remoteRequest.length; i++) {
      var request = _remoteRequest[i];
      if (request[0] == pieceIndex && request[1] == begin) {
        dindex.add(i);
        var peer = request[2] as Peer;
        if (!peer.isDisposed) {
          if (peer.sendPiece(pieceIndex, begin, block)) {
            _uploaded += block.length;
            _uploadedNotifySize += block.length;
          }
        }
        break;
      }
    }
    if (dindex.isNotEmpty) {
      for (var i in dindex) {
        _remoteRequest.removeAt(i);
      }
      if (_uploadedNotifySize >= MAX_UPLOADED_NOTIFY_SIZE) {
        _uploadedNotifySize = 0;
        events.emit(UpdateUploaded(_uploaded));
      }
    }
  }

  void _processSuggestPiece(PeerSuggestPiece event) {}

  void _processPeerDispose(PeerDisposeEvent event) {
    final peer = event.peer;
    _peerListeners.remove(peer);
    _remoteRequest.removeWhere((request) => identical(request[2], peer));
    _peersAddress.remove(peer.address);
    if (peer.source == PeerSource.incoming) {
      _incomingAddress.remove(peer.address.address);
    } else {
      _recentFailures[peer.address] =
          DateTime.now().add(const Duration(seconds: 30));
      if (_recentFailures.length > _maxPending) {
        _recentFailures.remove(_recentFailures.keys.first);
      }
    }
    if (!isDisposed &&
        peer.source != PeerSource.incoming &&
        peer.remotePeerId != null &&
        _pending.length < _maxPending &&
        event.reason != 'Making room for a different peer') {
      _pending[peer.address] = (peer.source, peer.type);
    }
    _activePeers.remove(peer);
    _pausedRemoteRequest.remove(peer.id);
    _pausedRequest.remove(peer);
    _connectPending();
  }

  void _peerConnected(PeerConnected event) {
    _startedTime ??= DateTime.now().millisecondsSinceEpoch;
    _endTime = null;
    _activePeers.add(event.peer);
    event.peer.sendHandShake(_localPeerId);
    _connectPending();
  }

  bool addPausedRequest(Peer peer, int pieceIndex) {
    if (isPaused) {
      _pausedRequest[peer] = pieceIndex;
      return true;
    }
    return false;
  }

  void _processReceivePiece(PeerPieceEvent event) {
    _downloaded += event.block.length;
  }

  void _processRemoteRequest(PeerRequestEvent event) {
    if (isPaused) {
      _pausedRemoteRequest[event.peer.id] ??= [];
      var pausedRequest = _pausedRemoteRequest[event.peer.id];
      pausedRequest?.add([event.peer, event.index, event.begin, event.length]);
      return;
    }
    _remoteRequest.add([event.index, event.begin, event.peer]);
  }

  void _processInterestedChange(PeerInterestedChanged event) {
    if (event.interested) {
      event.peer.sendChoke(false);
    } else {
      event.peer.sendChoke(true); // Choke it if not interested.
    }
  }

  void _sendKeepAliveToAll() {
    for (var peer in _activePeers) {
      Timer.run(() => _keepAlive(peer));
    }
  }

  void _keepAlive(Peer peer) {
    peer.sendKeepAlive();
  }

  void sendHaveToAll(int index) {
    for (var peer in _activePeers) {
      Timer.run(() => peer.sendHave(index));
    }
  }

  /// Pause the task
  ///
  /// All the incoming request message will be received but they will be stored
  /// in buffer and no response to remote.
  ///
  /// All out message/incoming connection will be processed even task is paused.
  void pause() {
    if (_paused) return;
    _paused = true;
    _keepAliveTimer?.cancel();
    _keepAliveTimer = Timer(Duration(seconds: 110), _sendKeepAliveToAll);
  }

  /// Resume the task
  void resume() {
    if (!_paused) return;
    _paused = false;
    _keepAliveTimer?.cancel();
    _keepAliveTimer = null;
    final requests = Map.of(_pausedRequest);
    _pausedRequest.clear();
    for (final entry in requests.entries) {
      final peer = entry.key;
      final index = entry.value;
      if (!peer.isDisposed) {
        events.emit(PieceRequest(
          peer,
          index,
        ));
      }
    }
    _connectPending();

    _pausedRemoteRequest.forEach((key, value) {
      for (var element in value) {
        var peer = element[0] as Peer;
        var index = element[1];
        var begin = element[2];
        var length = element[3];
        if (!peer.isDisposed) {
          Timer.run(() {
            final request = PeerRequestEvent(peer, index, begin, length);
            _processRemoteRequest(request);
            // The task reads the block when it hears of the request; it
            // never did for requests held while paused.
            events.emit(request);
          });
        }
      }
    });
    _pausedRemoteRequest.clear();
  }

  Future disposeAllSeeder([dynamic reason]) async {
    for (var peer in [..._activePeers]) {
      if (peer.isSeeder) {
        await peer.dispose(reason);
      }
    }
    return;
  }

  Future dispose() async {
    if (isDisposed) return;
    _disposed = true;
    _keepAliveTimer?.cancel();
    _retryTimer?.cancel();
    events.dispose();
    clearHolepunch();
    clearPEX();
    _endTime = DateTime.now().millisecondsSinceEpoch;

    _remoteRequest.clear();
    _pausedRequest.clear();
    _pausedRemoteRequest.clear();
    _pending.clear();
    _recentFailures.clear();
    final peers = _peerListeners.keys.toList();
    await Future.wait(peers.map((peer) async {
      _unHookPeer(peer);
      await peer.dispose('Peer Manager disposed');
    }));
    _activePeers.clear();
    _peersAddress.clear();
    _incomingAddress.clear();
  }

  //TODO: test

  @override
  void addPEXPeer(dynamic source, CompactAddress address, Map options) {
    // addNewPeerAddress(address);
    // return;
    // if (options['reachable'] != null) {
    //   if (options['utp'] != null) {
    //     print('UTP/TCP reachable');
    //   }
    //   addNewPeerAddress(address);
    //   return;
    // }
    if ((options['utp'] != null || options['ut_holepunch'] != null) &&
        options['reachable'] == null) {
      var peer = source as Peer;
      var message = getRendezvousMessage(address);
      peer.sendExtendMessage('ut_holepunch', message);
      return;
    }
    addNewPeerAddress(address, PeerSource.pex);
  }

  @override
  Iterable<Peer> get activePeers => _activePeers;

  @override
  void holePunchConnect(CompactAddress ip) {
    _log.info("holePunch connect $ip");
    addNewPeerAddress(ip, PeerSource.holepunch, type: PeerType.UTP);
  }

  int get utpPeerCount {
    return _activePeers.fold(0, (previousValue, element) {
      if (element.type == PeerType.UTP) {
        previousValue += 1;
      }
      return previousValue;
    });
  }

  double get utpDownloadSpeed {
    return _activePeers.fold(0.0, (previousValue, element) {
      if (element.type == PeerType.UTP) {
        previousValue += element.currentDownloadSpeed;
      }
      return previousValue;
    });
  }

  double get utpUploadSpeed {
    return _activePeers.fold(0.0, (previousValue, element) {
      if (element.type == PeerType.UTP) {
        previousValue += element.averageUploadSpeed;
      }
      return previousValue;
    });
  }

  @override
  void holePunchError(String err, CompactAddress ip) {
    _log.info('holepunch error - $err');
  }

  @override
  void holePunchRendezvous(CompactAddress ip) {
    // TODO: implement holePunchRendezvous
    _log.info('Received holePunch Rendezvous from $ip');
  }
}
