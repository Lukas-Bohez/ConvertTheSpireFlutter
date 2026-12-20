import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:b_encode_decode/b_encode_decode.dart';
import 'package:dtorrent_task_v2/src/tracker/task_trackers.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('unresponsive trackers release their slots for other trackers',
      () async {
    final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    addTearDown(() => server.close(force: true));
    final slow = <String>[];
    final healthyArrived = Completer<void>();
    server.listen((request) async {
      if (request.uri.path != '/working') {
        slow.add(request.uri.path);
        return;
      }
      request.response.add(encode({'interval': 60, 'peers': Uint8List(0)}));
      await request.response.close();
    });
    final trackers = TaskTrackers(
      (_, __) async => {
        'compact': 1,
        'downloaded': 0,
        'uploaded': 0,
        'left': 1024,
        'numwant': 30,
        'peerId': 'test-peer-0123456789',
        'port': 6881,
      },
      (_) => healthyArrived.complete(),
    );
    addTearDown(() => trackers.close(notify: false));
    final hash = Uint8List(20);
    for (var i = 0; i < 4; i++) {
      trackers.add(Uri.parse('http://127.0.0.1:${server.port}/slow-$i'), hash);
    }
    trackers.add(Uri.parse('http://127.0.0.1:${server.port}/working'), hash);

    await healthyArrived.future.timeout(const Duration(seconds: 25));
    expect(slow.toSet(), {'/slow-0', '/slow-1', '/slow-2', '/slow-3'});
  });
}
