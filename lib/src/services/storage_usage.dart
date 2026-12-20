import 'dart:io';

import 'package:path/path.dart' as p;

/// One file in a [StorageUsage] listing.
class StoredFile {
  const StoredFile(this.path, this.bytes);
  final String path;
  final int bytes;

  String get name => path.split(RegExp(r'[\\/]')).last;
}

/// How much room the downloaded files take.
class StorageUsage {
  const StorageUsage({
    required this.totalBytes,
    required this.fileCount,
    required this.largest,
  });

  static const empty = StorageUsage(totalBytes: 0, fileCount: 0, largest: []);

  final int totalBytes;
  final int fileCount;

  /// The biggest files, biggest first.
  final List<StoredFile> largest;
}

/// Adds up the files below [dirs]. Folders that are missing, unreadable or
/// listed twice (also when one lies inside another) are counted once or
/// skipped, never an error: this feeds a dashboard, not the downloads.
Future<StorageUsage> scanStorageUsage(
  Iterable<String> dirs, {
  int largestCount = 5,
}) async {
  final roots = <String>{};
  for (final raw in dirs) {
    final dir = raw.trim();
    if (dir.isEmpty) continue;
    roots.add(p.normalize(Directory(dir).absolute.path));
  }

  final seen = <String>{};
  var total = 0;
  var count = 0;
  final largest = <StoredFile>[];

  for (final root in roots) {
    final dir = Directory(root);
    if (!await dir.exists()) continue;
    try {
      await for (final entity in dir.list(recursive: true, followLinks: false)) {
        if (entity is! File) continue;
        if (!seen.add(p.normalize(entity.path))) continue;
        final int size;
        try {
          size = await entity.length();
        } on FileSystemException {
          continue;
        }
        total += size;
        count++;
        largest.add(StoredFile(entity.path, size));
        if (largest.length > largestCount * 4) {
          largest.sort((a, b) => b.bytes.compareTo(a.bytes));
          largest.removeRange(largestCount, largest.length);
        }
      }
    } on FileSystemException {
      // A folder that cannot be read counts for what was read before it.
    }
  }

  largest.sort((a, b) => b.bytes.compareTo(a.bytes));
  return StorageUsage(
    totalBytes: total,
    fileCount: count,
    largest: largest.take(largestCount).toList(),
  );
}

/// 1536 -> "1.5 KB". Binary units, one decimal (two for GB).
String formatStorageBytes(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KB';
  if (bytes < 1024 * 1024 * 1024) {
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
  return '${(bytes / (1024 * 1024 * 1024)).toStringAsFixed(2)} GB';
}
