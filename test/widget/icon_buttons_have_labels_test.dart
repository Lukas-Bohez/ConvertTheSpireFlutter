import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// An icon button with no label is silent to a screen reader and shows no hint
/// to a mouse. Every IconButton in lib/ needs a `tooltip`, or must sit inside
/// a Tooltip of its own.
void main() {
  test('every IconButton has a tooltip', () {
    final missing = <String>[];
    for (final file in Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'))) {
      final source = file.readAsStringSync();
      for (final m in RegExp(r'\bIconButton\(').allMatches(source)) {
        var depth = 1;
        var i = m.end;
        while (depth > 0 && i < source.length) {
          final c = source[i++];
          if (c == '(') depth++;
          if (c == ')') depth--;
        }
        final body = source.substring(m.start, i);
        final before =
            source.substring(m.start < 400 ? 0 : m.start - 400, m.start);
        final labelled =
            body.contains('tooltip:') || before.contains('Tooltip(');
        if (!labelled) {
          final line = '\n'.allMatches(source.substring(0, m.start)).length + 1;
          missing.add('${file.path}:$line');
        }
      }
    }
    expect(missing, isEmpty,
        reason: 'IconButton without a tooltip (add tooltip: context.l10n...)');
  });
}
