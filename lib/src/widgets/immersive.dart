import 'package:flutter/widgets.dart';

/// What fills the window at the moment. The app's own bars, side panel,
/// banners and mini player make way for it.
abstract final class Immersive {
  /// A video in the player (large view or full screen).
  static final ValueNotifier<bool> player = ValueNotifier<bool>(false);

  /// The browser's page.
  static final ValueNotifier<bool> browser = ValueNotifier<bool>(false);

  static final Listenable _changes = Listenable.merge([player, browser]);

  static bool get active => player.value || browser.value;

  /// Rebuilds [builder] when something starts or stops filling the window.
  static Widget listen(
          Widget Function(BuildContext context, bool active, Widget? child)
              builder,
          {Widget? child}) =>
      ListenableBuilder(
        listenable: _changes,
        builder: (context, child) => builder(context, active, child),
        child: child,
      );

  /// [child], or nothing while something fills the window.
  static Widget hide(Widget child) => listen(
        (context, active, child) => active ? const SizedBox.shrink() : child!,
        child: child,
      );
}
