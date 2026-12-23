/// The volume factor (0..1) for a track that fades in at its start and out
/// at its end, so one song flows into the next instead of cutting off.
///
/// [fade] is the length of each fade. A track shorter than two fades gets
/// shorter ones, so it still rises and falls without a silent middle.
/// With no [fade] the factor is 1. While the length is not known yet (a song
/// that is still opening) it only fades in: at full volume, the next song
/// began with a burst of sound before its fade.
double trackFadeFactor({
  required Duration position,
  required Duration duration,
  required Duration fade,
}) {
  if (fade <= Duration.zero) return 1.0;
  if (duration <= Duration.zero) {
    return (position.inMicroseconds / fade.inMicroseconds).clamp(0.0, 1.0);
  }
  final total = duration.inMicroseconds;
  var f = fade.inMicroseconds;
  if (f * 2 > total) f = total ~/ 2;
  if (f <= 0) return 1.0;
  final pos = position.inMicroseconds.clamp(0, total);
  final fadeIn = pos < f ? pos / f : 1.0;
  final left = total - pos;
  final fadeOut = left < f ? left / f : 1.0;
  final factor = fadeIn < fadeOut ? fadeIn : fadeOut;
  return factor.clamp(0.0, 1.0).toDouble();
}

/// The fade lengths the player offers, in seconds. 0 is off.
const List<int> trackFadeChoices = [0, 3, 6, 9];

/// The next length after [current] seconds, wrapping back to off. A value
/// that is not on offer (an old setting) goes to off.
int nextTrackFadeSeconds(int current) {
  final i = trackFadeChoices.indexOf(current);
  return trackFadeChoices[(i + 1) % trackFadeChoices.length];
}
