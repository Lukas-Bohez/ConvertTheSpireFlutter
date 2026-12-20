import 'package:flutter/material.dart';

import '../services/loose_files.dart';
import '../services/storage_usage.dart';
import '../utils/l10n.dart';

/// Lists the loose files in the download folders. It only shows them: nothing
/// is ticked at first, and a file goes only after the user ticks it and
/// confirms. Resolves to how many files were deleted (0 when none).
class LooseFilesDialog extends StatefulWidget {
  const LooseFilesDialog({
    super.key,
    required this.dirs,
    this.find = _find,
    this.delete = _delete,
  });

  final List<String> dirs;

  /// Finds the loose files; replaceable so a test need not touch the disk.
  final Future<List<LooseFile>> Function(List<String> dirs) find;

  /// Deletes files and returns how many went; replaceable for tests.
  final Future<int> Function(List<LooseFile> files) delete;

  static Future<List<LooseFile>> _find(List<String> dirs) =>
      findLooseFiles(dirs);
  static Future<int> _delete(List<LooseFile> files) => deleteLooseFiles(files);

  static Future<int> show(BuildContext context, List<String> dirs) async {
    final deleted = await showDialog<int>(
      context: context,
      builder: (_) => LooseFilesDialog(dirs: dirs),
    );
    return deleted ?? 0;
  }

  @override
  State<LooseFilesDialog> createState() => _LooseFilesDialogState();
}

class _LooseFilesDialogState extends State<LooseFilesDialog> {
  late final Future<List<LooseFile>> _found = widget.find(widget.dirs);
  final Set<String> _ticked = {};
  bool _busy = false;

  String _reason(BuildContext context, LooseReason r) {
    final l = context.l10n;
    switch (r) {
      case LooseReason.unfinished:
        return l.looseFilesReasonUnfinished;
      case LooseReason.fragment:
        return l.looseFilesReasonFragment;
      case LooseReason.infoFile:
        return l.looseFilesReasonInfo;
      case LooseReason.coverImage:
        return l.looseFilesReasonCover;
      case LooseReason.empty:
        return l.looseFilesReasonEmpty;
    }
  }

  int _bytesOf(List<LooseFile> files) => files
      .where((f) => _ticked.contains(f.path))
      .fold(0, (s, f) => s + f.bytes);

  Future<void> _deleteTicked(List<LooseFile> all) async {
    final chosen = all.where((f) => _ticked.contains(f.path)).toList();
    if (chosen.isEmpty) return;
    final l = context.l10n;
    final size = formatStorageBytes(_bytesOf(all));
    final sure = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        content: Text(l.looseFilesConfirm(chosen.length, size)),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: Text(l.actionCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: Text(l.actionDelete),
          ),
        ],
      ),
    );
    if (sure != true || !mounted) return;
    setState(() => _busy = true);
    final removed = await widget.delete(chosen);
    if (!mounted) return;
    Navigator.pop(context, removed);
  }

  @override
  Widget build(BuildContext context) {
    final l = context.l10n;
    final theme = Theme.of(context);
    return AlertDialog(
      title: Text(l.looseFilesTitle),
      content: SizedBox(
        width: 520,
        child: FutureBuilder<List<LooseFile>>(
          future: _found,
          builder: (context, snap) {
            if (snap.connectionState != ConnectionState.done) {
              return const SizedBox(
                height: 96,
                child: Center(child: CircularProgressIndicator()),
              );
            }
            final files = snap.data ?? const <LooseFile>[];
            if (files.isEmpty) return Text(l.looseFilesNone);
            return Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(l.looseFilesIntro, style: theme.textTheme.bodySmall),
                const SizedBox(height: 8),
                Row(
                  children: [
                    TextButton(
                      onPressed: _busy
                          ? null
                          : () => setState(
                              () => _ticked.addAll(files.map((f) => f.path))),
                      child: Text(l.looseFilesSelectAll),
                    ),
                    TextButton(
                      onPressed: _busy ? null : () => setState(_ticked.clear),
                      child: Text(l.looseFilesSelectNone),
                    ),
                  ],
                ),
                Flexible(
                  child: ListView(
                    shrinkWrap: true,
                    children: [
                      for (final f in files)
                        CheckboxListTile(
                          dense: true,
                          contentPadding: EdgeInsets.zero,
                          controlAffinity: ListTileControlAffinity.leading,
                          value: _ticked.contains(f.path),
                          onChanged: _busy
                              ? null
                              : (v) => setState(() => v == true
                                  ? _ticked.add(f.path)
                                  : _ticked.remove(f.path)),
                          title: Text(f.name,
                              maxLines: 1, overflow: TextOverflow.ellipsis),
                          subtitle: Text(
                              '${_reason(context, f.reason)} · ${formatStorageBytes(f.bytes)}'),
                        ),
                    ],
                  ),
                ),
              ],
            );
          },
        ),
      ),
      actions: [
        TextButton(
          onPressed: _busy ? null : () => Navigator.pop(context, 0),
          child: Text(l.actionClose),
        ),
        FutureBuilder<List<LooseFile>>(
          future: _found,
          builder: (context, snap) {
            final files = snap.data ?? const <LooseFile>[];
            if (files.isEmpty) return const SizedBox.shrink();
            return FilledButton(
              onPressed:
                  _busy || _ticked.isEmpty ? null : () => _deleteTicked(files),
              child: Text(l.looseFilesDeleteSelected(
                  _ticked.length, formatStorageBytes(_bytesOf(files)))),
            );
          },
        ),
      ],
    );
  }
}
