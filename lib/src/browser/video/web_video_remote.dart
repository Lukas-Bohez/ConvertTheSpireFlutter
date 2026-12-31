import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'dart:ui' show Offset, Rect;

import 'package:flutter/foundation.dart';

import '../../widgets/global_cursor_overlay.dart' show CursorKey, CursorKeyUse;

/// The video on the page, as [webVideoScript] reports it.
@immutable
class WebVideoState {
  const WebVideoState({
    required this.playing,
    this.buffering = false,
    this.position = Duration.zero,
    this.duration = Duration.zero,
    this.live = false,
    this.started = false,
    this.rate = 1,
    this.rect = Rect.zero,
    this.videoWidth = 0,
    this.videoHeight = 0,
  });

  final bool playing;
  final bool buffering;
  final Duration position;

  /// Zero while it is not known.
  final Duration duration;
  final bool live;

  /// Whether it has played at all: a page's still, unplayed video is not
  /// something the remote controls yet.
  final bool started;
  final double rate;

  /// Where it is on the page, in logical pixels from the web view's corner.
  final Rect rect;
  final int videoWidth;
  final int videoHeight;

  bool get isLandscape => videoWidth >= videoHeight;

  static double _num(Object? value) => value is num ? value.toDouble() : 0;

  static Duration _seconds(Object? value) =>
      Duration(milliseconds: (_num(value) * 1000).round());

  /// Null when [json] describes no video.
  static WebVideoState? fromJson(Map<Object?, Object?> json) {
    final rect = json['r'];
    if (rect is! List || rect.length < 4) return null;
    return WebVideoState(
      playing: json['p'] == true,
      buffering: json['b'] == true,
      position: _seconds(json['t']),
      duration: _seconds(json['d']),
      live: json['l'] == true,
      started: json['s'] == true,
      rate: json['x'] is num ? _num(json['x']) : 1,
      rect: Rect.fromLTWH(
          _num(rect[0]), _num(rect[1]), _num(rect[2]), _num(rect[3])),
      videoWidth: _num(json['w']).round(),
      videoHeight: _num(json['h']).round(),
    );
  }
}

/// The TV remote on a web page's video.
///
/// While a video fills the screen the remote controls it: OK plays and
/// pauses, left and right skip, and up or down brings the cursor for the
/// site's own buttons (quality, subtitles, next episode). The media keys work
/// whenever the page has a video that has played.
///
/// Holds no widgets and talks to the page only through [send], so the whole
/// behaviour can be tested without a web view.
class WebVideoRemote extends ChangeNotifier {
  WebVideoRemote({
    required this.send,
    required this.onToggleFill,
    required this.onTap,
    DateTime Function()? clock,
  }) : _now = clock ?? DateTime.now;

  /// Runs a command on the page's video (see webVideoCommand).
  final void Function(String command, [num value]) send;

  /// Holding OK, or the remote's menu key: the video fills the screen, or
  /// goes back into the page.
  final VoidCallback onToggleFill;

  /// Clicks where the cursor is.
  final VoidCallback onTap;
  final DateTime Function() _now;

  static const Duration step = Duration(seconds: 10);

  /// About the length of an opening or a recap.
  static const Duration longStep = Duration(seconds: 85);
  static const Duration holdForFullScreen = Duration(milliseconds: 650);
  static const Duration _repeatEvery = Duration(milliseconds: 220);
  static const Duration _hudFor = Duration(milliseconds: 3500);

  WebVideoState? _state;
  DateTime _stateAt = DateTime.fromMillisecondsSinceEpoch(0);
  bool _siteFullscreen = false;
  bool _filled = false;

  WebVideoState? get state => _state;

  /// The site's own full screen.
  bool get siteFullscreen => _siteFullscreen;

  /// The app has the video fill the page.
  bool get filled => _filled;

  /// Whether the video has the whole screen, one way or the other.
  bool get fillsScreen => _state != null && (_siteFullscreen || _filled);

  /// Whether the remote's media keys are the page's.
  bool get wantsMediaKeys => _state?.started ?? false;

  /// Takes the page's report. Returns what the page said besides the state:
  /// "blocked" when the browser wants a real click before it plays.
  String? handleMessage(String payload) {
    final Object? json;
    try {
      json = jsonDecode(payload);
    } catch (_) {
      return null;
    }
    if (json is! Map) return null;
    if (json['event'] case final String event) return event;
    var state = WebVideoState.fromJson(json);
    // A report that was on its way when the video jumped still says where it
    // was before; the next press would have counted from there.
    final jumpedAt = _jumpedAt;
    if (state != null && jumpedAt != null) {
      final expected = _jumpedTo + _now().difference(jumpedAt);
      final late = _now().difference(jumpedAt) < const Duration(seconds: 2) &&
          (state.position - expected).abs() > const Duration(seconds: 4);
      if (late) {
        state = _withPosition(state, position);
      } else {
        _jumpedAt = null;
      }
    }
    _state = state;
    _stateAt = _now();
    _siteFullscreen = json['fs'] == true;
    _filled = json['fl'] == true;
    if (_state == null) _cancelSeek();
    notifyListeners();
    return null;
  }

  /// Another page: nothing known about its video yet.
  void reset() {
    _state = null;
    _siteFullscreen = false;
    _filled = false;
    _cancelSeek();
    _okTimer?.cancel();
    _okTimer = null;
    hideHud();
    notifyListeners();
  }

  // -- Position --

  Duration? _target;
  Timer? _commitTimer;
  Timer? _repeatTimer;
  DateTime? _heldSince;
  DateTime? _jumpedAt;
  Duration _jumpedTo = Duration.zero;

  /// Where a skip that is still being chosen will land.
  Duration? get seekTarget => _target;

  /// Where the video is now; the page reports about once a second and this
  /// fills in the time between.
  Duration get position {
    final state = _state;
    if (state == null) return Duration.zero;
    if (!state.playing || state.buffering) return state.position;
    final since = _now().difference(_stateAt);
    final at = state.position + since * state.rate;
    return state.duration > Duration.zero && at > state.duration
        ? state.duration
        : at;
  }

  void skip(Duration by) {
    final state = _state;
    if (state == null) return;
    var to = (_target ?? position) + by;
    if (to < Duration.zero) to = Duration.zero;
    if (state.duration > Duration.zero && to > state.duration) {
      to = state.duration;
    }
    _target = to;
    showHud();
    // Presses in a row are one jump: every jump makes the player load anew.
    _commitTimer?.cancel();
    _commitTimer = Timer(const Duration(milliseconds: 450), _commitSeek);
  }

  void _commitSeek() {
    final target = _target;
    if (target == null || _repeatTimer != null) return;
    send('seekTo', target.inMilliseconds / 1000);
    // Shown until the page reports from there, not back and forth.
    _state = _state == null ? null : _withPosition(_state!, target);
    _stateAt = _now();
    _jumpedAt = _stateAt;
    _jumpedTo = target;
    _target = null;
    notifyListeners();
  }

  static WebVideoState _withPosition(WebVideoState s, Duration position) =>
      WebVideoState(
        playing: s.playing,
        buffering: s.buffering,
        position: position,
        duration: s.duration,
        live: s.live,
        started: s.started,
        rate: s.rate,
        rect: s.rect,
        videoWidth: s.videoWidth,
        videoHeight: s.videoHeight,
      );

  void _cancelSeek() {
    _commitTimer?.cancel();
    _repeatTimer?.cancel();
    _repeatTimer = null;
    _target = null;
    _jumpedAt = null;
  }

  /// Skips on while the key is held, further the longer it is.
  void _holdSkip(int direction) {
    _repeatTimer?.cancel();
    _heldSince = _now();
    skip(step * direction);
    var ticks = 0;
    _repeatTimer = Timer.periodic(_repeatEvery, (timer) {
      // A remote whose key-up got lost must not skip to the end.
      if (++ticks > 90) {
        _endHold();
        return;
      }
      if (ticks < 2) return;
      final held = _now().difference(_heldSince!);
      final factor = held > const Duration(seconds: 5)
          ? 6
          : held > const Duration(seconds: 2)
              ? 3
              : 1;
      skip(step * (direction * factor));
    });
  }

  void _endHold() {
    if (_repeatTimer == null) return;
    _repeatTimer!.cancel();
    _repeatTimer = null;
    _commitTimer?.cancel();
    _commitTimer = Timer(const Duration(milliseconds: 450), _commitSeek);
  }

  // -- Play and pause --

  void toggle() {
    final state = _state;
    if (state == null) return;
    _setPlaying(!state.playing);
  }

  void _setPlaying(bool play) {
    final state = _state;
    if (state == null) return;
    send(play ? 'play' : 'pause');
    // At once, for the picture on screen; the page's report follows.
    _state = WebVideoState(
      playing: play,
      position: position,
      duration: state.duration,
      live: state.live,
      started: state.started || play,
      rate: state.rate,
      rect: state.rect,
      videoWidth: state.videoWidth,
      videoHeight: state.videoHeight,
    );
    _stateAt = _now();
    showHud();
  }

  // -- What is on screen --

  Timer? _hudTimer;
  bool _hudVisible = false;
  bool _hintVisible = false;

  bool get hudVisible => _hudVisible;

  /// Whether the keys are explained too: when the video starts to fill the
  /// screen.
  bool get hintVisible => _hudVisible && _hintVisible;

  void showHud({bool hint = false}) {
    _hudVisible = true;
    if (hint) _hintVisible = true;
    _hudTimer?.cancel();
    _hudTimer =
        Timer(hint ? const Duration(seconds: 6) : _hudFor, hideHud);
    notifyListeners();
  }

  void hideHud() {
    _hudTimer?.cancel();
    if (!_hudVisible) return;
    _hudVisible = false;
    _hintVisible = false;
    notifyListeners();
  }

  // -- Keys --

  Timer? _okTimer;
  bool _okTaken = false;

  /// What [key] does here, if anything. [onVideo] is whether the cursor is
  /// over the video.
  CursorKeyUse handleKey(CursorKey key,
      {required bool isDown,
      required bool cursorVisible,
      bool onVideo = false}) {
    final state = _state;
    if (state == null) return CursorKeyUse.pass;

    switch (key) {
      case CursorKey.playPause:
        if (!wantsMediaKeys) return CursorKeyUse.pass;
        if (isDown) toggle();
        return CursorKeyUse.taken;
      case CursorKey.play:
      case CursorKey.pause:
      case CursorKey.stop:
        if (!wantsMediaKeys) return CursorKeyUse.pass;
        if (isDown) _setPlaying(key == CursorKey.play);
        return CursorKeyUse.taken;
      case CursorKey.fastForward:
      case CursorKey.rewind:
        if (!wantsMediaKeys) return CursorKeyUse.pass;
        if (isDown) {
          if (_repeatTimer == null) {
            _holdSkip(key == CursorKey.fastForward ? 1 : -1);
          }
        } else {
          _endHold();
        }
        return CursorKeyUse.taken;
      case CursorKey.next:
      case CursorKey.previous:
        if (!wantsMediaKeys) return CursorKeyUse.pass;
        if (isDown) skip(longStep * (key == CursorKey.next ? 1 : -1));
        return CursorKeyUse.taken;
      case CursorKey.menu:
        if (isDown) onToggleFill();
        return CursorKeyUse.taken;
      case CursorKey.ok:
        return _handleOk(state,
            isDown: isDown, cursorVisible: cursorVisible, onVideo: onVideo);
      case CursorKey.left:
      case CursorKey.right:
        // The end of a hold belongs to it, whatever changed meanwhile.
        if (!isDown && _repeatTimer != null) {
          _endHold();
          return CursorKeyUse.taken;
        }
        if (!fillsScreen || cursorVisible) return CursorKeyUse.pass;
        if (isDown && _repeatTimer == null) {
          _holdSkip(key == CursorKey.right ? 1 : -1);
        }
        return CursorKeyUse.taken;
      case CursorKey.up:
      case CursorKey.down:
        if (!fillsScreen || cursorVisible || !isDown) return CursorKeyUse.pass;
        hideHud();
        return key == CursorKey.down
            ? CursorKeyUse.showCursorLow
            : CursorKeyUse.showCursor;
      case CursorKey.pageUp:
      case CursorKey.pageDown:
        if (!fillsScreen) return CursorKeyUse.pass;
        if (isDown) skip(longStep * (key == CursorKey.pageUp ? 1 : -1));
        return CursorKeyUse.taken;
    }
  }

  /// OK controls the video when that is plainly what is meant: it fills the
  /// screen, or the cursor was left on it. With the cursor on screen it
  /// clicks what is under it, as anywhere. Held on the video, it goes to
  /// full screen and back.
  CursorKeyUse _handleOk(WebVideoState state,
      {required bool isDown,
      required bool cursorVisible,
      required bool onVideo}) {
    if (!isDown) {
      if (!_okTaken) return CursorKeyUse.pass;
      _okTaken = false;
      final wasShort = _okTimer != null;
      _okTimer?.cancel();
      _okTimer = null;
      if (wasShort) _shortOk?.call();
      _shortOk = null;
      return CursorKeyUse.taken;
    }
    if (fillsScreen) {
      if (cursorVisible) return CursorKeyUse.pass;
      _shortOk = toggle;
    } else if (onVideo) {
      _shortOk = !cursorVisible && state.started ? toggle : onTap;
    } else {
      return CursorKeyUse.pass;
    }
    _okTaken = true;
    _okTimer?.cancel();
    _okTimer = Timer(holdForFullScreen, () {
      _okTimer = null;
      onToggleFill();
    });
    return CursorKeyUse.taken;
  }

  VoidCallback? _shortOk;

  /// Whether [point] of the page is on the video.
  bool covers(Offset? point) =>
      point != null && (_state?.rect.contains(point) ?? false);

  @override
  void dispose() {
    _commitTimer?.cancel();
    _repeatTimer?.cancel();
    _hudTimer?.cancel();
    _okTimer?.cancel();
    super.dispose();
  }
}

/// "1:02:03", or "2:03" when [longest] (the video's length) is under an hour.
String formatVideoTime(Duration time, {Duration longest = Duration.zero}) {
  final seconds = math.max(0, time.inSeconds);
  final two = (seconds % 60).toString().padLeft(2, '0');
  final minutes = seconds ~/ 60 % 60;
  final hours = seconds ~/ 3600;
  if (hours > 0 || longest.inHours > 0) {
    return '$hours:${minutes.toString().padLeft(2, '0')}:$two';
  }
  return '$minutes:$two';
}
