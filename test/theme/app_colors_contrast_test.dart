import 'package:convert_the_spire_reborn/src/theme/app_colors.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// WCAG 2.x contrast ratio between two opaque colours.
double contrast(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final hi = la > lb ? la : lb;
  final lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

void main() {
  /// The warning colour is used as text and icons, so it has to reach 4.5:1
  /// on the surfaces it sits on, in both themes.
  for (final brightness in Brightness.values) {
    testWidgets('warning is readable on the ${brightness.name} theme',
        (tester) async {
      late BuildContext captured;
      final theme = ThemeData(
        colorScheme: ColorScheme.fromSeed(
            seedColor: Colors.teal, brightness: brightness),
      );
      await tester.pumpWidget(MaterialApp(
        theme: theme,
        home: Builder(builder: (c) {
          captured = c;
          return const SizedBox();
        }),
      ));
      final cs = theme.colorScheme;
      final warning = captured.warning;
      for (final surface in [
        cs.surface,
        cs.surfaceContainerHighest,
        cs.primaryContainer,
        cs.secondaryContainer,
      ]) {
        expect(contrast(warning, surface), greaterThanOrEqualTo(4.5),
            reason: 'warning on $surface');
      }
      expect(contrast(captured.onWarning, warning), greaterThanOrEqualTo(4.5));
    });
  }
}
