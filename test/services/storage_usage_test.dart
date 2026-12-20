import 'dart:io';

import 'package:convert_the_spire_reborn/src/services/storage_usage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  late Directory tmp;

  setUp(() => tmp = Directory.systemTemp.createTempSync('storage_usage_'));
  tearDown(() => tmp.deleteSync(recursive: true));

  void write(String rel, int bytes) {
    final f = File('${tmp.path}/$rel')..createSync(recursive: true);
    f.writeAsBytesSync(List.filled(bytes, 1));
  }

  test('adds up files in sub folders and lists the biggest first', () async {
    write('a.mp3', 100);
    write('sub/b.mp4', 5000);
    write('sub/deep/c.m4a', 700);
    final usage = await scanStorageUsage([tmp.path], largestCount: 2);
    expect(usage.totalBytes, 5800);
    expect(usage.fileCount, 3);
    expect(usage.largest.map((f) => f.name), ['b.mp4', 'c.m4a']);
  });

  test('a folder listed twice, or inside another, is counted once', () async {
    write('sub/a.mp3', 100);
    final usage =
        await scanStorageUsage([tmp.path, '${tmp.path}/sub', tmp.path]);
    expect(usage.totalBytes, 100);
    expect(usage.fileCount, 1);
  });

  test('missing and blank folders are skipped', () async {
    final usage = await scanStorageUsage(['', '  ', '${tmp.path}/nope']);
    expect(usage.totalBytes, 0);
    expect(usage.fileCount, 0);
    expect(usage.largest, isEmpty);
  });

  test('sizes are written with units', () {
    expect(formatStorageBytes(512), '512 B');
    expect(formatStorageBytes(1536), '1.5 KB');
    expect(formatStorageBytes(5 * 1024 * 1024), '5.0 MB');
    expect(formatStorageBytes(3 * 1024 * 1024 * 1024), '3.00 GB');
  });
}
