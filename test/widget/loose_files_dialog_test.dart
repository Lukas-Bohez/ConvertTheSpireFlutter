import 'package:convert_the_spire_reborn/l10n/app_localizations.dart';
import 'package:convert_the_spire_reborn/src/services/loose_files.dart';
import 'package:convert_the_spire_reborn/src/widgets/loose_files_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

const _files = [
  LooseFile('/m/Old.mp3.part', 900 * 1024 * 1024, LooseReason.unfinished),
  LooseFile('/m/Clip.f137.mp4', 700, LooseReason.fragment),
  LooseFile('/m/Song.jpg', 30, LooseReason.coverImage),
];

Future<void> _open(
  WidgetTester tester, {
  required Future<List<LooseFile>> Function(List<String>) lookup,
  required Future<int> Function(List<LooseFile>) delete,
}) async {
  await tester.pumpWidget(MaterialApp(
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Builder(
      builder: (context) => TextButton(
        onPressed: () => showDialog<int>(
          context: context,
          builder: (_) => LooseFilesDialog(
            dirs: const ['/m'],
            find: lookup,
            delete: delete,
          ),
        ),
        child: const Text('open'),
      ),
    ),
  ));
  await tester.tap(find.text('open'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('shows the files, ticks nothing, deletes nothing by itself',
      (tester) async {
    var deleted = 0;
    await _open(
      tester,
      lookup: (_) async => _files,
      delete: (f) async => deleted += f.length,
    );

    expect(find.text('Old.mp3.part'), findsOneWidget);
    expect(find.text('Unfinished download · 900.0 MB'), findsOneWidget);
    expect(
        tester
            .widgetList<Checkbox>(find.byType(Checkbox))
            .every((c) => c.value == false),
        isTrue);
    final del = tester.widget<FilledButton>(find.byType(FilledButton));
    expect(del.onPressed, isNull, reason: 'nothing ticked, nothing to delete');
    expect(deleted, 0);
  });

  testWidgets('only the ticked files go, and only after confirming',
      (tester) async {
    List<LooseFile>? sent;
    await _open(
      tester,
      lookup: (_) async => _files,
      delete: (f) async {
        sent = f;
        return f.length;
      },
    );

    await tester.tap(find.text('Clip.f137.mp4'));
    await tester.pump();
    expect(find.text('Delete 1 selected (700 B)'), findsOneWidget);

    await tester.tap(find.text('Delete 1 selected (700 B)'));
    await tester.pumpAndSettle();
    expect(find.textContaining('for good'), findsOneWidget);
    expect(sent, isNull, reason: 'the confirmation has not been answered');

    // Cancel: still nothing deleted.
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(sent, isNull);

    await tester.tap(find.text('Delete 1 selected (700 B)'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();

    expect(sent!.map((f) => f.name), ['Clip.f137.mp4']);
    expect(find.byType(LooseFilesDialog), findsNothing);
  });

  testWidgets('says so when the folders are tidy', (tester) async {
    await _open(tester, lookup: (_) async => [], delete: (_) async => 0);
    expect(find.textContaining('tidy'), findsOneWidget);
  });
}
