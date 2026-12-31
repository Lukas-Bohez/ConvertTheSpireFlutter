import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/foundation.dart'
    show kIsWeb, defaultTargetPlatform, TargetPlatform;
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

import 'cursor_style.dart';

/// The keys of a TV remote, or of the PC keyboard standing in for one.
enum CursorKey {
  left,
  right,
  up,
  down,
  ok,
  pageUp,
  pageDown,
  playPause,
  play,
  pause,
  stop,
  fastForward,
  rewind,
  next,
  previous,
  menu,
}

/// What the web page made of a key it was offered first.
enum CursorKeyUse {
  /// Nothing: the key moves or clicks the cursor as always.
  pass,

  /// The page used it.
  taken,

  /// Bring up the cursor in the middle of the screen.
  showCursor,

  /// Bring up the cursor at the bottom, where a video's controls are.
  showCursorLow,
}

typedef CursorKeyHandler = CursorKeyUse Function(CursorKey key,
    {required bool isDown,
    required bool cursorVisible,
    required Offset position});

/// Global cursor overlay that covers the entire app.
/// Always active, always visible, handles all D-pad input.
/// Implements dual tap paths: Flutter gesture binding for Flutter UI,
/// and JS elementFromPoint for WebViews.
class GlobalCursorOverlay extends StatefulWidget {
  final Widget child;

  static Future<void> Function(Offset position)? _webViewTapCallback;
  static Future<bool> Function(double deltaY, Offset position)?
      _webViewScrollCallback;
  static void Function(Offset position)? _webViewMoveCallback;
  static CursorKeyHandler? _webViewKeyHandler;

  static const Duration defaultHideDelay = Duration(seconds: 2);

  /// How long the cursor stays after its last use.
  static Duration hideDelay = defaultHideDelay;

  /// Lets a WebView take the cursor's clicks and scrolling. [onScroll]
  /// returns false when the page is not what the cursor is over (the new-tab
  /// page, a dialog), and the scroll then goes to the Flutter widget there.
  /// [onMove] follows the cursor, and [onKey] is offered every key before
  /// the cursor uses it. Call without arguments to take the callbacks back.
  static void registerWebViewCallbacks({
    Future<void> Function(Offset position)? onTap,
    Future<bool> Function(double deltaY, Offset position)? onScroll,
    void Function(Offset position)? onMove,
    CursorKeyHandler? onKey,
  }) {
    _webViewTapCallback = onTap;
    _webViewScrollCallback = onScroll;
    _webViewMoveCallback = onMove;
    _webViewKeyHandler = onKey;
  }

  static _GlobalCursorOverlayState? _current;

  /// Clicks where the cursor is, for a page that was offered the OK key
  /// ([CursorKeyHandler]) and decided on a click after all.
  static void click() => _current?._fireTap();

  /// Where the cursor is, shown or not.
  static Offset? get position => _current?._position;

  /// Puts the cursor somewhere without showing it.
  static void moveTo(Offset position) => _current?._moveTo(position);

  static bool Function(LogicalKeyboardKey key, bool isDown)? _remoteKeyHandler;

  /// A remote key the WebView took from the page and handed over: on
  /// Windows the page has the keyboard once it is clicked, and the PC's
  /// arrow keys still have to act as the TV remote. Returns whether the
  /// cursor used it.
  static bool handleRemoteKey(LogicalKeyboardKey key, {required bool isDown}) =>
      _remoteKeyHandler?.call(key, isDown) ?? false;

  const GlobalCursorOverlay({super.key, required this.child});

  @override
  State<GlobalCursorOverlay> createState() => _GlobalCursorOverlayState();
}

class _GlobalCursorOverlayState extends State<GlobalCursorOverlay>
    with SingleTickerProviderStateMixin {
  static const MethodChannel _keyChannel =
      MethodChannel('com.yourapp/cursor_keys');
  static const MethodChannel _platformChannel =
      MethodChannel('convert_the_spire/saf');

  Offset _position = const Offset(400, 300);
  Offset _velocity = Offset.zero;
  Offset _direction = Offset.zero;
  late Ticker _ticker;
  Size _viewportSize = Size.zero;
  Duration _lastElapsed = Duration.zero;
  bool _isAndroidTV = false;

  // Auto-hide timer state
  bool _cursorVisible = false;
  Timer? _hideTimer;

  static const double _maxSpeed = 1200.0;
  static const double _acceleration = 3600.0;
  static const double _friction = 8.0;
  static const double _cursorRadius = 12.0;
  static const double _edgeScrollZone = 80.0;
  static const double _edgeScrollSpeed = 600.0;

  /// How close to the window's top and bottom edge the cursor gets.
  static const double _edgeInset = 4.0;

  // Android's key codes. Page and channel up / down scroll a screenful, so
  // a long page does not need the cursor dragged to the edge.
  static const _androidKeys = <int, CursorKey>{
    19: CursorKey.up,
    20: CursorKey.down,
    21: CursorKey.left,
    22: CursorKey.right,
    23: CursorKey.ok,
    66: CursorKey.ok,
    160: CursorKey.ok,
    92: CursorKey.pageUp,
    166: CursorKey.pageUp,
    93: CursorKey.pageDown,
    167: CursorKey.pageDown,
    85: CursorKey.playPause,
    126: CursorKey.play,
    127: CursorKey.pause,
    86: CursorKey.stop,
    90: CursorKey.fastForward,
    89: CursorKey.rewind,
    87: CursorKey.next,
    88: CursorKey.previous,
    82: CursorKey.menu,
  };

  static final _keyboardKeys = <LogicalKeyboardKey, CursorKey>{
    LogicalKeyboardKey.arrowUp: CursorKey.up,
    LogicalKeyboardKey.arrowDown: CursorKey.down,
    LogicalKeyboardKey.arrowLeft: CursorKey.left,
    LogicalKeyboardKey.arrowRight: CursorKey.right,
    LogicalKeyboardKey.enter: CursorKey.ok,
    LogicalKeyboardKey.numpadEnter: CursorKey.ok,
    LogicalKeyboardKey.select: CursorKey.ok,
    LogicalKeyboardKey.pageUp: CursorKey.pageUp,
    LogicalKeyboardKey.pageDown: CursorKey.pageDown,
  };

  @override
  void initState() {
    super.initState();
    // Runs only while the cursor moves (see _startMoving). Always running,
    // it had the app draw a new frame 60 times a second for as long as it
    // was open, even with nothing on screen changing.
    _ticker = createTicker(_onTick);
    GlobalCursorOverlay._current = this;
    if (!kIsWeb && _isDesktopPlatform) {
      _isAndroidTV = true;
      HardwareKeyboard.instance.addHandler(_onHardwareKeyEvent);
      GlobalCursorOverlay._remoteKeyHandler = _onRemoteKey;
      return;
    }
    _detectAndroidTV();
  }

  Future<void> _detectAndroidTV() async {
    var isTV = false;
    try {
      isTV = await _platformChannel.invokeMethod<bool>('isAndroidTV') ?? false;
    } catch (_) {
      isTV = false;
    }

    if (!mounted) return;
    setState(() {
      _isAndroidTV = isTV;
    });
    _keyChannel.setMethodCallHandler(_isAndroidTV ? _onNativeKeyEvent : null);
  }

  void _startMoving() {
    if (_ticker.isActive) return;
    _lastElapsed = Duration.zero;
    unawaited(_ticker.start());
  }

  @override
  void dispose() {
    if (GlobalCursorOverlay._current == this) {
      GlobalCursorOverlay._current = null;
    }
    if (!kIsWeb && _isDesktopPlatform) {
      HardwareKeyboard.instance.removeHandler(_onHardwareKeyEvent);
      if (GlobalCursorOverlay._remoteKeyHandler == _onRemoteKey) {
        GlobalCursorOverlay._remoteKeyHandler = null;
      }
    }
    _ticker.dispose();
    _hideTimer?.cancel();
    _keyChannel.setMethodCallHandler(null);
    super.dispose();
  }

  bool get _isDesktopPlatform =>
      defaultTargetPlatform == TargetPlatform.windows ||
      defaultTargetPlatform == TargetPlatform.linux ||
      defaultTargetPlatform == TargetPlatform.macOS;

  bool get _cursorEnabled => _isDesktopPlatform || _isAndroidTV;

  bool _onHardwareKeyEvent(KeyEvent event) {
    if (!_cursorEnabled) return false;

    final isDown = event is KeyDownEvent;
    final isUp = event is KeyUpEvent;
    if (!isDown && !isUp) return false;
    return _handleKey(event.logicalKey, isDown: isDown, isUp: isUp);
  }

  bool _onRemoteKey(LogicalKeyboardKey key, bool isDown) {
    if (!mounted || !_cursorEnabled) return false;
    return _handleKey(key, isDown: isDown, isUp: !isDown, fromPage: true);
  }

  /// The PC keyboard as a TV remote: arrows move the cursor, Enter clicks
  /// where it is, Page Up / Page Down scroll a screenful. [fromPage] keys
  /// come from the web page, which only hands them over while none of its
  /// text fields is focused, so Flutter's focus says nothing about them.
  bool _handleKey(LogicalKeyboardKey logicalKey,
      {required bool isDown, required bool isUp, bool fromPage = false}) {
    final key = _keyboardKeys[logicalKey];
    if (key == null) return false;
    // Keys in a text field are for typing, not for the cursor, which used to
    // appear and wander off while someone typed.
    if (!fromPage && _isTextFieldFocused() && (isDown || !_isArrow(key))) {
      return false;
    }
    // Only while the cursor shows, so the click goes where it is seen.
    // Hidden, Enter clicked wherever the cursor was last, maybe long ago,
    // or at its starting point: pressing Enter on a dialog clicked whatever
    // was there. Hidden, Enter now just shows it.
    _useKey(key, isDown: isDown, clickWhileHidden: false);
    return true;
  }

  void _moveTo(Offset position) {
    _direction = Offset.zero;
    _velocity = Offset.zero;
    setState(() => _position = position);
  }

  static bool _isArrow(CursorKey key) =>
      key == CursorKey.left ||
      key == CursorKey.right ||
      key == CursorKey.up ||
      key == CursorKey.down;

  void _useKey(CursorKey key,
      {required bool isDown, required bool clickWhileHidden}) {
    final use = GlobalCursorOverlay._webViewKeyHandler?.call(key,
            isDown: isDown,
            cursorVisible: _cursorVisible,
            position: _position) ??
        CursorKeyUse.pass;
    switch (use) {
      case CursorKeyUse.pass:
        break;
      case CursorKeyUse.taken:
        // A released arrow stops the cursor whoever the key was for.
        if (!isDown && _isArrow(key)) _steer(key, false);
        return;
      case CursorKeyUse.showCursor:
      case CursorKeyUse.showCursorLow:
        _direction = Offset.zero;
        _velocity = Offset.zero;
        _position = Offset(
            _viewportSize.width / 2,
            use == CursorKeyUse.showCursorLow
                ? _viewportSize.height - 36
                : _viewportSize.height / 2);
        _resetHideTimer();
        setState(() {});
        GlobalCursorOverlay._webViewMoveCallback?.call(_position);
        return;
    }

    switch (key) {
      case CursorKey.left:
      case CursorKey.right:
      case CursorKey.up:
      case CursorKey.down:
        _steer(key, isDown);
        if (isDown) {
          _resetHideTimer();
          _startMoving();
        }
      case CursorKey.ok:
        if (!isDown) return;
        if (clickWhileHidden || _cursorVisible) _fireTap();
        if (!clickWhileHidden) _resetHideTimer();
      case CursorKey.pageUp:
      case CursorKey.pageDown:
        if (!isDown) return;
        final sign = key == CursorKey.pageUp ? -1 : 1;
        _resetHideTimer();
        unawaited(_injectScroll(
            sign * _viewportSize.height * 0.85, _scrollPoint(_position)));
      default:
        // The media keys mean something only to a page with a video.
        break;
    }
  }

  void _steer(CursorKey key, bool isDown) {
    switch (key) {
      case CursorKey.left:
        _direction = Offset(isDown ? -1 : 0, _direction.dy);
      case CursorKey.right:
        _direction = Offset(isDown ? 1 : 0, _direction.dy);
      case CursorKey.up:
        _direction = Offset(_direction.dx, isDown ? -1 : 0);
      case CursorKey.down:
        _direction = Offset(_direction.dx, isDown ? 1 : 0);
      default:
        break;
    }
  }

  /// A point near [position] that is in the content, not on the bars along
  /// the window's top and bottom, which do not scroll.
  Offset _scrollPoint(Offset position) {
    final height = _viewportSize.height;
    if (height <= _edgeScrollZone * 2) return position;
    return Offset(position.dx,
        position.dy.clamp(_edgeScrollZone, height - _edgeScrollZone));
  }

  void _resetHideTimer() {
    _hideTimer?.cancel();
    if (!_cursorVisible) {
      setState(() => _cursorVisible = true);
    }
    _hideTimer = Timer(GlobalCursorOverlay.hideDelay, () {
      if (mounted) setState(() => _cursorVisible = false);
    });
  }

  Future<dynamic> _onNativeKeyEvent(MethodCall call) async {
    if (!_cursorEnabled) return;
    if (call.method != 'onDpadKey') return;

    final arguments = call.arguments;
    if (arguments is! Map) return;

    final keyCode = arguments['keyCode'] as int?;
    final action = arguments['action'] as String?;
    if (keyCode == null || action == null) return;

    final key = _androidKeys[keyCode];
    if (key == null) return;
    final isDown = action == 'down';
    // Android repeats a held key: a held OK is one click, not twenty.
    final repeated = ((arguments['repeat'] as int?) ?? 0) > 0;
    if (key == CursorKey.ok && isDown && repeated) return;
    _useKey(key, isDown: isDown, clickWhileHidden: true);
  }

  void _fireTap() {
    if (!_cursorEnabled) return;
    final position = _position;

    // Inject a touch-style pointer down/up sequence using logical coordinates.
    // Flutter pointer events are handled in logical pixels.
    const int pointerId = 1;
    GestureBinding.instance.handlePointerEvent(
      PointerDownEvent(
        pointer: pointerId,
        position: position,
        kind: PointerDeviceKind.touch,
        buttons: kPrimaryButton,
      ),
    );
    Future.delayed(const Duration(milliseconds: 50), () {
      if (mounted) {
        GestureBinding.instance.handlePointerEvent(
          PointerUpEvent(
            pointer: pointerId,
            position: position,
            kind: PointerDeviceKind.touch,
          ),
        );
      }
    });

    // Also dispatch the WebView JS tap path (logical coordinates)
    unawaited(GlobalCursorOverlay._webViewTapCallback?.call(_position));
  }

  /// Whether the keyboard is typing into a text field. The focus belongs to
  /// a Focus widget inside the EditableText, so the field is looked up from
  /// there; checking the focused widget itself never matched, and Enter in
  /// a text field also clicked wherever the cursor was.
  bool _isTextFieldFocused() {
    final context = FocusManager.instance.primaryFocus?.context;
    if (context == null) return false;
    return context.widget is EditableText ||
        context.findAncestorStateOfType<EditableTextState>() != null;
  }

  void _onTick(Duration elapsed) {
    if (!_cursorEnabled) return;
    final dt = _lastElapsed == Duration.zero
        ? 0.0
        : (elapsed - _lastElapsed).inMicroseconds / 1000000.0;
    _lastElapsed = elapsed;
    if (dt <= 0 || dt > 0.1) return;

    var accel = _direction * _acceleration;
    if (_velocity != Offset.zero) {
      accel = accel - (_velocity * _friction);
    }

    _velocity = _velocity + accel * dt;

    final speed = _velocity.distance;
    if (speed > _maxSpeed) {
      _velocity = _velocity / speed * _maxSpeed;
    }

    if (_direction.dx == 0 && _velocity.dx.abs() < 5) {
      _velocity = Offset(0, _velocity.dy);
    }
    if (_direction.dy == 0 && _velocity.dy.abs() < 5) {
      _velocity = Offset(_velocity.dx, 0);
    }

    _position = _position + _velocity * dt;

    // If the cursor is moving, keep it visible by resetting the hide timer.
    if (_velocity.distance > 0.5) {
      _resetHideTimer();
    }

    if (_viewportSize != Size.zero) {
      double px = _position.dx;
      double py = _position.dy;

      // Pushed against the top or bottom edge, the cursor scrolls. At the
      // edge itself: it used to stop well before it, so the bars along the
      // top and bottom could only be reached by letting go in time.
      final lowest = _viewportSize.height - _edgeInset;
      if (py >= lowest && _direction.dy > 0) {
        _injectScroll(
            _edgeScrollSpeed * dt, _scrollPoint(Offset(px, lowest)));
      } else if (py <= _edgeInset && _direction.dy < 0) {
        _injectScroll(
            -_edgeScrollSpeed * dt, _scrollPoint(Offset(px, _edgeInset)));
      }
      py = py.clamp(_edgeInset, math.max(_edgeInset, lowest));

      px = px.clamp(0, _viewportSize.width);

      final moved = Offset(px, py);
      _position = moved;
      if (_velocity.distance > 0.5) {
        GlobalCursorOverlay._webViewMoveCallback?.call(moved);
      }
    }

    if (_direction == Offset.zero && _velocity == Offset.zero) {
      _ticker.stop();
    }

    if (mounted) {
      setState(() {});
    }
  }

  /// Inject scroll via JavaScript if a WebView is active, or default to window scroll.
  Future<void> _injectScroll(double deltaY, Offset cursorPosition) async {
    if (!_cursorEnabled) return;
    try {
      final callback = GlobalCursorOverlay._webViewScrollCallback;
      if (callback != null && await callback(deltaY, cursorPosition)) {
        return;
      }

      GestureBinding.instance.handlePointerEvent(
        PointerScrollEvent(
          position: cursorPosition,
          scrollDelta: Offset(0, deltaY),
        ),
      );
    } catch (_) {
      // WebView not available or call failed; ignore
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!_cursorEnabled) return widget.child;
    final cursorStyle = cursorStyleFor(Theme.of(context).brightness);
    return LayoutBuilder(
      builder: (context, constraints) {
        _viewportSize = Size(constraints.maxWidth, constraints.maxHeight);
        return Stack(
          children: [
            widget.child,
            if (_cursorVisible)
              Positioned(
                left: _position.dx - _cursorRadius,
                top: _position.dy - _cursorRadius,
                child: IgnorePointer(
                  child: CustomPaint(
                    size: const Size(_cursorRadius * 2, _cursorRadius * 2),
                    painter: _CursorPainter(cursorStyle),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

class _CursorPainter extends CustomPainter {
  final CursorStyle style;

  _CursorPainter(this.style);

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = style.fillColor
      ..style = PaintingStyle.fill;
    final border = Paint()
      ..color = style.borderColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;

    final radius = size.width / 2;
    final center = Offset(radius, radius);

    canvas.drawCircle(center, radius, paint);
    canvas.drawCircle(center, radius, border);

    // Draw crosshair
    final crossPaint = Paint()
      ..color = style.accentColor
      ..strokeWidth = 0.8;
    canvas.drawLine(
        Offset(radius, radius - 6), Offset(radius, radius + 6), crossPaint);
    canvas.drawLine(
        Offset(radius - 6, radius), Offset(radius + 6, radius), crossPaint);
  }

  @override
  bool shouldRepaint(_CursorPainter oldDelegate) => false;
}
