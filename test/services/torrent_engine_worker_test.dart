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
  const deadline = Duration(seconds: 30);
  late Directory root;
  late TorrentEngineService engine;

  setUpAll(() async {
    root = await Directory.systemTemp.createTemp('torrent-worker-test');
    final paths = PathProviderPlatform.instance;
    PathProviderPlatform.instance = _TemporaryPaths(root.path);
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;
    SharedPreferences.setMockInitialValues({});
    await SettingsService.instance.setUseDht(false);
    engine = TorrentEngineService.instance;
    addTearDown(() async {
      await engine.closeForExit();
      engine.dispose();
      await AppDatabase.instance.close();
      PathProviderPlatform.instance = paths;
      await root.delete(recursive: true);
    });
  });

  test(
      'downloads from a local peer and accepts controls while discovering peers',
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
    const name = 'test-transfer.bin';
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
    final state =
        await dt.StateFileV2.getStateFile('${seedPath.path}/', metadata);
    for (var i = 0; i < pieceCount; i++) {
      await state.updateBitfield(i);
    }
    await state.close();
    final seeder = dt.TorrentTask.newTask(metadata, seedPath.path, false);
    final port = (await seeder.start())['tcp_socket'] as int;
    addTearDown(seeder.stop);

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
      request.response.add(encode({
        'interval': 60,
        'peers': Uint8List.fromList([...ip.rawAddress, port >> 8, port & 255]),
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
    final completed = engine.statusStream
        .firstWhere((s) => s.torrentId == id && s.state == 'seeding');
    var ticks = 0;
    final timer =
        Timer.periodic(const Duration(milliseconds: 20), (_) => ticks++);
    addTearDown(timer.cancel);
    reply.complete();
    await completed.timeout(deadline);
    expect(ticks, greaterThan(0));
    expect(engine.activeDownloadIds, isNot(contains(id)));
    final downloaded = File(p.join(output.path, name));
    expect(sha256.convert(await downloaded.readAsBytes()),
        sha256.convert(payload));
    await engine.stopTorrent(id).timeout(deadline);
    expect(engine.isRunning(id), isFalse);
    expect((await TorrentsDao.instance.getTorrentById(id))?.status, 'paused');
  }, timeout: const Timeout(Duration(minutes: 2)));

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
}
