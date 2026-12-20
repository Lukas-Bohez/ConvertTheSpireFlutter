import 'package:flutter/material.dart';

/// Small centralized color helpers to ease theming and dark-mode fixes.
extension AppColors on BuildContext {
  bool get _isDark => Theme.of(this).brightness == Brightness.dark;

  /// Primary success color used for positive states.
  Color get success => Theme.of(this).colorScheme.primary;

  /// A container variant for success (lighter/darker depending on theme).
  Color get successContainer => Theme.of(this).colorScheme.primaryContainer;

  /// Warning/attention color. Plain orange is 2.2:1 on white, too faint to
  /// read as text, so it is a deep amber on light surfaces (6.2:1 on white)
  /// and a light orange on dark ones (10:1).
  Color get warning => _isDark ? const Color(0xFFFFB74D) : const Color(0xFFA04600);

  /// Text color that works on warning backgrounds (at least 5:1).
  Color get onWarning =>
      _isDark ? const Color(0xFF1F1300) : const Color(0xFFFFFFFF);

  /// Danger color for errors.
  Color get danger => Theme.of(this).colorScheme.error;

  /// Muted text color.
  Color get muted => Theme.of(this).colorScheme.onSurfaceVariant;
}
