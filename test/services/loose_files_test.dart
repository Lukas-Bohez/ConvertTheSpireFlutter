import 'dart:io';

import 'package:convert_the_spire_reborn/src/services/loose_files.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

void main() {
  group('looseReasonFor', () {
    LooseReason? r(String n, {int bytes = 100, Set<String> stems = const {}}) =>
        looseReasonFor(n, bytes, siblingMediaStems: stems);

    test('unfinished downloads', () {
      expect(r('Song.mp3.part'), LooseReason.unfinished);
      expect(r('Song.m4a.ytdl'), LooseReason.unfinished);
      expect(r('Song.temp.mp4'), LooseReason.unfinished);
      expect(r('Song.temp.audio.opus'), LooseReason.unfinished);
      expect(r('Song.TMP'), LooseReason.unfinished);
    });

    test('unmerged streams, info files', () {
      expect(r('Song.f137.mp4'), LooseReason.fragment);
      expect(r('Song.f251.webm'), LooseReason.fragment);
      expect(r('Song.info.json'), LooseReason.infoFile);
      expect(r('Song.description'), LooseReason.infoFile);
    });

    test('a cover image is loose only next to its own song', () {
      expect(r('Song.jpg', stems: {'Song'}), LooseReason.coverImage);
      expect(r('Song.webp', stems: {'Song'}), LooseReason.coverImage);
      expect(r('Song.jpg'), isNull);
      expect(r('cover.jpg', stems: {'Song'}), isNull);
      expect(r('folder.png', stems: {'Song'}), isNull);
    });

    test('empty media is loose, empty other things are not', () {
      expect(r('Song.mp3', bytes: 0), LooseReason.empty);
      expect(r('Song.mp3', bytes: 1), isNull);
      expect(r('notes.txt', bytes: 0), isNull);
    });

    test('hidden system files and normal songs are never loose', () {
      expect(r('.nomedia', bytes: 0), isNull);
      expect(r('.hidden.part'), isNull);
      expect(r('Song.mp3'), isNull);
      expect(r('Song.flac'), isNull);
      expect(r('Song.fx.mp4'), isNull);
      expect(r('Room.Temp.Sessions.mp3'), isNull);
      expect(r('Low.Temp.Live.2024.mkv'), isNull);
    });
  });

  group('findLooseFiles and deleteLooseFiles', () {
    late Directory root;
    final old = DateTime.now().subtract(const Duration(hours: 2));

    File make(String rel, {int bytes = 10, DateTime? modified}) {
      final f = File(p.join(root.path, rel))..createSync(recursive: true);
      f.writeAsBytesSync(List.filled(bytes, 1));
      f.setLastModifiedSync(modified ?? old);
      return f;
    }

    setUp(() => root = Directory.systemTemp.createTempSync('loose_test'));
    tearDown(() => root.deleteSync(recursive: true));

    test('finds leftovers, keeps songs, covers and recent files', () async {
      make('Song.mp3', bytes: 500);
      make('Song.jpg', bytes: 30);
      make('Other/cover.jpg');
      make('Other/Track.m4a');
      make('Old.mp3.part', bytes: 900);
      make('Sub/Clip.f137.mp4', bytes: 700);
      make('Sub/Clip.mp4', bytes: 4000);
      make('Zero.mp3', bytes: 0);
      make('Fresh.mp3.part', modified: DateTime.now());

      final found = await findLooseFiles([root.path]);
      final names = found.map((f) => f.name).toList();

      expect(names, ['Old.mp3.part', 'Clip.f137.mp4', 'Song.jpg', 'Zero.mp3']);
      expect(found.first.bytes, 900);
      expect(found.map((f) => f.reason), [
        LooseReason.unfinished,
        LooseReason.fragment,
        LooseReason.coverImage,
        LooseReason.empty,
      ]);
    });

    test('a missing, blank or doubled folder is no error', () async {
      make('Old.mp3.part');
      final found = await findLooseFiles(
          ['', '${root.path}/nope', root.path, root.path, '${root.path}/.']);
      expect(found, hasLength(1));
    });

    test('nothing is deleted by finding', () async {
      final f = make('Old.mp3.part');
      await findLooseFiles([root.path]);
      expect(f.existsSync(), isTrue);
    });

    test('deleting removes the listed files and counts them', () async {
      final a = make('Old.mp3.part');
      final b = make('Clip.f137.mp4');
      final keep = make('Song.mp3');
      final found = await findLooseFiles([root.path]);
      expect(await deleteLooseFiles(found), 2);
      expect(a.existsSync() || b.existsSync(), isFalse);
      expect(keep.existsSync(), isTrue);
    });

    test('a stale entry never removes a song or a fresh file', () async {
      final song = make('Song.mp3', bytes: 50);
      final fresh = make('New.mp3.part', modified: DateTime.now());
      final removed = await deleteLooseFiles([
        LooseFile(song.path, 50, LooseReason.unfinished),
        LooseFile(fresh.path, 10, LooseReason.unfinished),
        LooseFile(p.join(root.path, 'gone.part'), 1, LooseReason.unfinished),
      ]);
      expect(removed, 0);
      expect(song.existsSync(), isTrue);
      expect(fresh.existsSync(), isTrue);
    });

    test('a cover image whose song is gone is no longer deleted', () async {
      final song = make('Song.mp3');
      final cover = make('Song.jpg');
      final found = await findLooseFiles([root.path]);
      expect(found.map((f) => f.name), ['Song.jpg']);
      song.deleteSync();
      expect(await deleteLooseFiles(found), 0);
      expect(cover.existsSync(), isTrue);
    });
  });
}
