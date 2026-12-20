import 'package:convert_the_spire_reborn/src/utils/track_fade.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const song = Duration(minutes: 3);
  const fade = Duration(seconds: 4);

  double at(Duration p, {Duration d = song, Duration f = fade}) =>
      trackFadeFactor(position: p, duration: d, fade: f);

  test('off, or an unknown length, never changes the volume', () {
    expect(at(const Duration(seconds: 1), f: Duration.zero), 1.0);
    expect(at(const Duration(seconds: 1), d: Duration.zero), 1.0);
  });

  test('rises over the first seconds and is full in the middle', () {
    expect(at(Duration.zero), 0.0);
    expect(at(const Duration(seconds: 2)), closeTo(0.5, 1e-9));
    expect(at(const Duration(seconds: 4)), 1.0);
    expect(at(const Duration(minutes: 1)), 1.0);
  });

  test('falls over the last seconds to silence at the very end', () {
    expect(at(song - const Duration(seconds: 4)), 1.0);
    expect(at(song - const Duration(seconds: 2)), closeTo(0.5, 1e-9));
    expect(at(song), 0.0);
  });

  test('a position past the end stays silent, not negative', () {
    expect(at(song + const Duration(seconds: 5)), 0.0);
  });

  test('a short track gets shorter fades and still never exceeds 1', () {
    const short = Duration(seconds: 6);
    expect(at(const Duration(seconds: 3), d: short), 1.0);
    expect(
        at(const Duration(milliseconds: 1500), d: short), closeTo(0.5, 1e-9));
    for (var ms = 0; ms <= 6000; ms += 250) {
      final v = at(Duration(milliseconds: ms), d: short);
      expect(v, inInclusiveRange(0.0, 1.0));
    }
  });

  test('the choices cycle through off, 3, 6, 9 and back to off', () {
    expect(nextTrackFadeSeconds(0), 3);
    expect(nextTrackFadeSeconds(3), 6);
    expect(nextTrackFadeSeconds(6), 9);
    expect(nextTrackFadeSeconds(9), 0);
    expect(nextTrackFadeSeconds(42), 0);
  });
}
