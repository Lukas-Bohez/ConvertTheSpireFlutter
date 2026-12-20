import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:b_encode_decode/b_encode_decode.dart';
import 'package:convert_the_spire_reborn/src/vault/db/database.dart';
import 'package:convert_the_spire_reborn/src/vault/db/torrents_dao.dart';
import 'package:convert_the_spire_reborn/src/vault/models/torrent.dart';
import 'package:convert_the_spire_reborn/src/vault/services/settings_service.dart';
import 'package:convert_the_spire_reborn/src/vault/services/torrent_engine_service.dart';
import 'package:crypto/crypto.dart';
import 'package:dtorrent_task_v2/dtorrent_task_v2.dart' as dt;
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider_platform_interface/path_provider_platform_interface.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';

class _TemporaryPaths extends PathProviderPlatform {
  _TemporaryPaths(this.path);
  final String path;

  @override
  Future<String?> getApplicationDocumentsPath() async => path;

  @override
  Future<String?> getApplicationSupportPath() async => path;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const deadline = Duration(seconds: 60);
  final soakMinutes =
      int.tryParse(Platform.environment['SPIRE_TORRENT_SOAK_MINUTES'] ?? '') ??
          0;
  final stalledFor = soakMinutes > 0
      ? Duration(minutes: soakMinutes)
      : const Duration(seconds: 6);
  late Directory root;
  late TorrentEngineService engine;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('torrent-worker-test');
    final paths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TemporaryPaths(root.path);
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    SharedPreferences.setMockInitialValues({});
    await SettingsService.instance
        .setUseDht(Platform.environment['SPIRE_TORRENT_SOAK_DHT'] == 'true');
    engine = TorrentEngineService.instance;
    addTearDown(() async {
      await engine.closeForExit();
      engine.dispose();
      await AppDatabase.instance.close();
      PathProviderPlatform.instance = paths;
      await root.delete(recursive: true);
    });
  });

  test('continues the same torrent after its last piece becomes available',
      () async {
    // The torrent library rejects incoming peer connections from loopback.
    final addresses =
        (await NetworkInterface.list(type: InternetAddressType.IPv4))
            .expand((interface) => interface.addresses);
    if (addresses.isEmpty) {
      markTestSkipped('No non-loopback IPv4 interface');
      return;
    }
    final ip = addresses.first;
    final seedPath = await Directory(p.join(root.path, 'seed')).create();
    final output = await Directory(p.join(root.path, 'output')).create();
    const pieceLength = 64 * 1024;
    const pieceCount = 256;
    final name = 'test-transfer-${p.basename(root.path)}.bin';
    final payload = Uint8List(pieceCount * pieceLength);
    for (var i = 0; i < payload.length; i++) {
      payload[i] = (i ^ (i >> 7) ^ (i >> 16)) & 255;
    }
    await File(p.join(seedPath.path, name)).writeAsBytes(payload);
    final info = {
      'length': payload.length,
      'name': name,
      'piece length': pieceLength,
      'pieces': Uint8List.fromList([
        for (var i = 0; i < pieceCount; i++)
          ...sha1
              .convert(Uint8List.sublistView(
                  payload, i * pieceLength, (i + 1) * pieceLength))
              .bytes,
      ]),
    };
    final source = File(p.join(root.path, 'transfer.torrent'));
    await source.writeAsBytes(encode({'info': info}));
    final metadata = await dt.TorrentModel.parse(source.path);
    Future<dt.TorrentTask> startSeed(int availablePieces) async {
      final state = await dt.StateFileV2.getStateFile(seedPath.path, metadata);
      for (var i = 0; i < availablePieces; i++) {
        await state.updateBitfield(i);
      }
      await state.close();
      final task = dt.TorrentTask.newTask(metadata, seedPath.path, false);
      task.setDhtEnabled(false);
      addTearDown(() => task.stop(true));
      return task;
    }

    final incompleteSeed = await startSeed(pieceCount - 1);
    var port = (await incompleteSeed.start())['tcp_socket'] as int?;
    final downloadPorts = <String>{};

    final tracker = await HttpServer.bind(ip, 0);
    final announced = Completer<void>();
    final reply = Completer<void>();
    addTearDown(() async {
      if (!reply.isCompleted) reply.complete();
      await tracker.close(force: true);
    });
    tracker.listen((request) async {
      if (!announced.isCompleted) announced.complete();
      await reply.future;
      final downloadPort = RegExp(r'(?:^|&)port=([0-9]+)')
          .firstMatch(request.uri.query)
          ?.group(1);
      if (downloadPort != null) downloadPorts.add(downloadPort);
      final availablePort = port;
      request.response.add(encode({
        'interval': 2,
        'peers': Uint8List.fromList([
          if (availablePort != null) ...[
            ...ip.rawAddress,
            availablePort >> 8,
            availablePort & 255
          ],
        ]),
      }));
      await request.response.close();
    });
    await source.writeAsBytes(encode({
      'announce': 'http://${ip.address}:${tracker.port}/announce',
      'info': info,
    }));

    final id = metadata.infoHash;
    await TorrentsDao.instance.insertTorrent(TorrentModel(
      id: id,
      name: name,
      type: 'torrent_file',
      filePath: output.path,
      vaultLink: source.path,
      totalSize: payload.length,
      totalPieces: pieceCount,
      status: 'downloading',
    ));
    await engine.startTorrent(id).timeout(const Duration(seconds: 10));
    await announced.future.timeout(deadline);
    expect(engine.isRunning(id), isTrue);
    expect(engine.activeDownloadIds, contains(id));

    final paused = engine.statusStream
        .firstWhere((s) => s.torrentId == id && s.state == 'paused');
    engine.pauseTorrent(id);
    await paused.timeout(deadline);
    expect(engine.activeDownloadIds, isNot(contains(id)));
    final resumed = engine.statusStream
        .firstWhere((s) => s.torrentId == id && s.state == 'downloading');
    engine.resumeTorrent(id);
    await resumed.timeout(deadline);
    final nearComplete = engine.statusStream.firstWhere((s) =>
        s.torrentId == id && s.downloaded == payload.length - pieceLength);
    var ticks = 0;
    final timer =
        Timer.periodic(const Duration(milliseconds: 20), (_) => ticks++);
    addTearDown(timer.cancel);
    reply.complete();
    await nearComplete.timeout(deadline);
    expect(downloadPorts, hasLength(1));

    final originalPort = downloadPorts.single;
    final stallTimer = Stopwatch()..start();
    final initialRss = ProcessInfo.currentRss;
    var peakRss = initialRss;
    // Keep an incomplete peer connected past the old hard-restart threshold
    // when running the soak. It can never supply the last piece.
    while (stallTimer.elapsed < stalledFor) {
      await Future<void>.delayed(const Duration(seconds: 2));
      expect(engine.isRunning(id), isTrue);
      expect(engine.activeDownloadIds, contains(id));
      await engine.getLogs(id).timeout(const Duration(seconds: 5));
      expect(downloadPorts, {originalPort});
      final rss = ProcessInfo.currentRss;
      if (rss > peakRss) peakRss = rss;
    }
    if (soakMinutes > 0) {
      // Printed for long runs so the elapsed stall is visible in the log.
      // ignore: avoid_print
      print(
          'Held the torrent one piece short for ${stallTimer.elapsed.inSeconds}s with peak RSS growth of ${(peakRss - initialRss) ~/ (1024 * 1024)} MiB');
    }
    port = null;
    await incompleteSeed.stop(true);
    final disconnected = engine.statusStream
        .firstWhere((s) => s.torrentId == id && s.peers == 0);
    await disconnected.timeout(deadline);
    final completed = engine.statusStream
        .firstWhere((s) => s.torrentId == id && s.state == 'seeding');
    final completeSeed = await startSeed(pieceCount);
    port = (await completeSeed.start())['tcp_socket'] as int;
    await completed.timeout(deadline);
    expect(downloadPorts, {originalPort});
    expect(ticks, greaterThan(0));
    expect(engine.activeDownloadIds, isNot(contains(id)));
    final downloaded = File(p.join(output.path, name));
    expect(sha256.convert(await downloaded.readAsBytes()),
        sha256.convert(payload));
    await engine.stopTorrent(id).timeout(deadline);
    expect(engine.isRunning(id), isFalse);
    expect((await TorrentsDao.instance.getTorrentById(id))?.status, 'paused');
  }, timeout: Timeout(stalledFor + const Duration(minutes: 4)));

  test('stopping a magnet cancels its pending metadata lookup', () async {
    const id = '0123456789abcdef0123456789abcdef01234567';
    await TorrentsDao.instance.insertTorrent(TorrentModel(
      id: id,
      name: 'Pending metadata',
      type: 'magnet',
      status: 'downloading',
      magnetLink: 'magnet:?xt=urn:btih:$id',
    ));
    final started = engine.startTorrent(id);
    final cancelled = expectLater(started, throwsStateError);
    final waiting = Stopwatch()..start();
    while (!engine.isFetchingMetadata(id) && waiting.elapsed < deadline) {
      await Future<void>.delayed(const Duration(milliseconds: 25));
    }
    expect(engine.isFetchingMetadata(id), isTrue);
    await engine.stopTorrent(id).timeout(const Duration(seconds: 5));
    await cancelled;
    expect(engine.isFetchingMetadata(id), isFalse);
    expect(engine.activeDownloadIds, isNot(contains(id)));
    expect((await TorrentsDao.instance.getTorrentById(id))?.status, 'paused');
  });

  test('an outdated progress snapshot cannot resume a paused torrent', () async {
    const id = 'fedcba9876543210fedcba9876543210fedcba98';
    final dao = TorrentsDao.instance;
    await dao.insertTorrent(TorrentModel(
      id: id,
      name: 'Paused download',
      type: 'torrent_file',
      status: 'downloading',
    ));
    final observed = await dao.getTorrentById(id);
    await dao.updateFields(id, {'status': 'paused'});

    await dao.updateFieldsIfStatus(id, observed!.status, {
      'status': 'downloading',
      'bytes_down': 1048576,
    });

    final persisted = await dao.getTorrentById(id);
    expect(persisted?.status, 'paused');
    expect(persisted?.bytesDown, 0);
  });
}
