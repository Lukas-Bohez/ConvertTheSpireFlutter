import 'dart:io';

import 'package:path/path.dart' as p;

/// Why a file in a download folder counts as loose.
enum LooseReason {
  /// An unfinished download: `.part`, `.ytdl`, `.temp`, `.tmp`, or the app's
  /// own `Song.temp.mp4`.
  unfinished,

  /// One stream of a download that was never merged: `Song.f137.mp4`.
  fragment,

  /// An info file next to a download: `.info.json`, `.description`.
  infoFile,

  /// A cover image saved next to the song it belongs to.
  coverImage,

  /// A song or video with nothing in it.
  empty,
}

/// A file [findLooseFiles] suggests removing.
class LooseFile {
  const LooseFile(this.path, this.bytes, this.reason);
  final String path;
  final int bytes;
  final LooseReason reason;

  String get name => p.basename(path);
}

const Set<String> _mediaExtensions = {
  '.mp3', '.m4a', '.mp4', '.webm', '.mkv', '.opus', '.ogg', '.flac', //
  '.wav', '.aac', '.mov', '.avi', '.m4v', '.wma',
};
const Set<String> _imageExtensions = {'.jpg', '.jpeg', '.png', '.webp'};
const Set<String> _unfinishedExtensions = {'.part', '.ytdl', '.temp', '.tmp'};

final RegExp _tempMedia = RegExp(
    r'\.temp(\.(video|audio))?\.(mp3|m4a|mp4|webm|mkv|opus|ogg|flac|wav|aac|mov|avi|m4v|wma)$');

/// Whether [name] is what the app and yt-dlp call a file they are still
/// working on: `Song.temp.mp4`, `Song.temp.audio.opus`. Only at the end of the
/// name, as "Room.Temp.Sessions.mp3" is a song.
bool isTempMediaName(String name) => _tempMedia.hasMatch(name.toLowerCase());

final RegExp _fragment = RegExp(r'\.f\d{2,4}\.(mp4|webm|m4a|opus|mkv)$');

/// Why [name] is loose, or null when it is not.
///
/// [siblingMediaStems] are the names, without extension, of the songs and
/// videos in the same folder: an image only counts as a loose cover when it
/// is named after one of them, so a `cover.jpg` or `folder.jpg` is left alone.
/// This only looks at the name and size; a file that is being downloaded right
/// now is kept out by [findLooseFiles], which skips recent files.
LooseReason? looseReasonFor(
  String name,
  int bytes, {
  Set<String> siblingMediaStems = const {},
}) {
  // Hidden files (.nomedia, .gitkeep) are the system's, not leftovers.
  if (name.startsWith('.')) return null;
  final lower = name.toLowerCase();
  final ext = p.extension(lower);

  if (_unfinishedExtensions.contains(ext) || isTempMediaName(lower)) {
    return LooseReason.unfinished;
  }
  if (_fragment.hasMatch(lower)) return LooseReason.fragment;
  if (lower.endsWith('.info.json') || lower.endsWith('.description')) {
    return LooseReason.infoFile;
  }
  if (_imageExtensions.contains(ext)) {
    final stem = p.basenameWithoutExtension(name);
    if (siblingMediaStems.contains(stem)) return LooseReason.coverImage;
    return null;
  }
  if (_mediaExtensions.contains(ext) && bytes == 0) return LooseReason.empty;
  return null;
}

/// The loose files below [dirs], biggest first. Nothing is changed.
///
/// Files touched in the last [minAge] are skipped: a download in progress
/// writes them right now. Folders that are missing or unreadable are skipped.
Future<List<LooseFile>> findLooseFiles(
  Iterable<String> dirs, {
  Duration minAge = const Duration(minutes: 10),
  DateTime? now,
}) async {
  final clock = now ?? DateTime.now();
  final roots = <String>{};
  for (final raw in dirs) {
    final dir = raw.trim();
    if (dir.isEmpty) continue;
    roots.add(p.normalize(Directory(dir).absolute.path));
  }

  final found = <LooseFile>[];
  final seen = <String>{};
  for (final root in roots) {
    final dir = Directory(root);
    if (!await dir.exists()) continue;

    // Group the files by folder first: a cover image is judged against the
    // songs next to it.
    final byFolder = <String, List<File>>{};
    try {
      await for (final e in dir.list(recursive: true, followLinks: false)) {
        if (e is File && seen.add(p.normalize(e.path))) {
          byFolder.putIfAbsent(p.dirname(e.path), () => []).add(e);
        }
      }
    } on FileSystemException {
      // What was read before the error still counts.
    }

    for (final files in byFolder.values) {
      final stems = <String>{
        for (final f in files)
          if (_mediaExtensions.contains(p.extension(f.path).toLowerCase()))
            p.basenameWithoutExtension(f.path),
      };
      for (final file in files) {
        try {
          final stat = await file.stat();
          if (clock.difference(stat.modified) < minAge) continue;
          final reason = looseReasonFor(
            p.basename(file.path),
            stat.size,
            siblingMediaStems: stems,
          );
          if (reason != null) {
            found.add(LooseFile(file.path, stat.size, reason));
          }
        } on FileSystemException {
          continue;
        }
      }
    }
  }
  found.sort((a, b) => b.bytes.compareTo(a.bytes));
  return found;
}

/// Deletes [files] and returns how many are gone. A file is checked again
/// first and only removed if it still counts as loose (and nothing has made
/// it fresh), so a stale list can never remove a song that has appeared at
/// that path since. Failures are skipped, not thrown.
Future<int> deleteLooseFiles(
  Iterable<LooseFile> files, {
  Duration minAge = const Duration(minutes: 10),
  DateTime? now,
}) async {
  final clock = now ?? DateTime.now();
  var removed = 0;
  for (final f in files) {
    try {
      final file = File(f.path);
      if (!await file.exists()) continue;
      final stat = await file.stat();
      if (clock.difference(stat.modified) < minAge) continue;
      final stems = <String>{};
      if (_imageExtensions.contains(p.extension(f.path).toLowerCase())) {
        final dir = Directory(p.dirname(f.path));
        await for (final e in dir.list(followLinks: false)) {
          if (e is File &&
              _mediaExtensions.contains(p.extension(e.path).toLowerCase())) {
            stems.add(p.basenameWithoutExtension(e.path));
          }
        }
      }
      if (looseReasonFor(p.basename(f.path), stat.size,
              siblingMediaStems: stems) ==
          null) {
        continue;
      }
      await file.delete();
      removed++;
    } on FileSystemException {
      continue;
    }
  }
  return removed;
}
