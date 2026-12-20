import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:ffmpeg_kit_flutter_new/ffmpeg_kit.dart';
import 'package:ffmpeg_kit_flutter_new/ffmpeg_session.dart';
import 'package:ffmpeg_kit_flutter_new/return_code.dart';
import 'package:flutter/foundation.dart'
    show kIsWeb, debugPrint, visibleForTesting;
import 'package:shared_preferences/shared_preferences.dart';

import 'ffmpeg_service.dart';

/// Brings local audio towards a common perceived loudness using the EBU R128
/// integrated loudness and true peak. The result is cached per file version.
class LoudnessService {
  LoudnessService(this._prefs);

  final SharedPreferences _prefs;
  final FfmpegService _ffmpeg = FfmpegService();

  static const _cacheKey = 'player_loudness_cache_v3';
  static const _analysisTimeout = Duration(minutes: 3);
  static const double targetLoudness = -16.0;

  /// Peak headroom reserved when boosting a quiet recording.
  static const double peakCeilingDb = -1.0;

  static const double maxBoostDb = 12.0;
  static const double maxCutDb = -12.0;

  final Map<String, double> _cache = {};
  final Map<String, Future<double?>> _pending = {};
  bool _loaded = false;
  Future<void> _queue = Future.value();

  void _load() {
    if (_loaded) return;
    _loaded = true;
    try {
      final raw = _prefs.getString(_cacheKey);
      if (raw == null || raw.isEmpty) return;
      final decoded = jsonDecode(raw);
      if (decoded is Map) {
        decoded.forEach((k, v) {
          if (v is num && v.isFinite) _cache[k.toString()] = v.toDouble();
        });
      }
    } catch (e) {
      debugPrint('LoudnessService: cache load failed: $e');
    }
  }

  Future<void> _save() async {
    try {
      // Keep the cache bounded on low-end devices.
      while (_cache.length > 4000) {
        _cache.remove(_cache.keys.first);
      }
      await _prefs.setString(_cacheKey, jsonEncode(_cache));
    } catch (_) {}
  }

  String? _key(String path) {
    try {
      final stat = FileStat.statSync(path);
      if (stat.type != FileSystemEntityType.file) return null;
      return '$path|${stat.size}|${stat.modified.microsecondsSinceEpoch}';
    } on FileSystemException {
      return null;
    }
  }

  /// Cached gain in dB for [localPath], or null when it has not been measured.
  double? cachedGainDb(String localPath) {
    if (kIsWeb) return null;
    _load();
    return _cache[_key(localPath)];
  }

  /// Measures [localPath] (serialised: one analysis at a time so we never
  /// starve a low-end device) and returns the gain in dB, or null on failure.
  Future<double?> gainDbFor(String localPath) {
    if (kIsWeb) return Future.value(null);
    final key = _key(localPath);
    if (key == null) return Future.value(null);
    _load();
    final cached = _cache[key];
    if (cached != null) return Future.value(cached);
    final pending = _pending[key];
    if (pending != null) return pending;
    final result = _queue.then((_) => _measure(localPath, key)).whenComplete(
      () {
        _pending.remove(key);
      },
    );
    _pending[key] = result;
    _queue = result.then((_) {}, onError: (_) {});
    return result;
  }

  Future<double?> _measure(String localPath, String key) async {
    try {
      if (_key(localPath) != key) return null;
      final mobile = Platform.isAndroid || Platform.isIOS;
      final exe = mobile ? null : await _ffmpeg.resolveAvailablePath(null);
      if (!mobile && exe == null) return null;
      final output = await _analyze(
        localPath,
        'ebur128=peak=true:framelog=verbose',
        exe,
      );
      var gain = gainFromAnalysis(output);
      if (gain == null) {
        // The loudness meter needs 400 ms and is absent from some FFmpeg builds.
        final fallback = await _analyze(localPath, 'volumedetect', exe);
        gain = gainFromAnalysis(fallback);
      }
      if (gain == null || _key(localPath) != key) return null;
      _cache[key] = gain;
      await _save();
      return gain;
    } catch (e) {
      debugPrint('LoudnessService: analysis failed for $localPath: $e');
      return null;
    }
  }

  /// Moves a track towards [targetLoudness] within the safe gain range and
  /// without putting extra gain on peaks already at [peakCeilingDb].
  static double computeGainDb(double loudness, double? peak) {
    var gain = targetLoudness - loudness;
    if (peak != null && gain > 0) {
      final headroom = peakCeilingDb - peak;
      if (headroom < gain) gain = headroom < 0 ? 0 : headroom;
    }
    return gain.clamp(maxCutDb, maxBoostDb).toDouble();
  }

  static final _integrated = RegExp(r'\bI:\s*(-?[\d.]+)\s*LUFS');
  static final _truePeak = RegExp(r'\bPeak:\s*(-?[\d.]+)\s*dBFS');
  static final _mean = RegExp(r'\bmean_volume:\s*(-?[\d.]+)\s*dB');
  static final _samplePeak = RegExp(r'\bmax_volume:\s*(-?[\d.]+)\s*dB');

  @visibleForTesting
  static double? gainFromAnalysis(String output) {
    // FFmpeg can log multiple summaries. The last is the full measurement.
    final summaryStart = output.lastIndexOf('Summary:');
    if (summaryStart >= 0) {
      final summary = output.substring(summaryStart);
      final loudness = _readNumber(summary, _integrated);
      final truePeak = _readNumber(summary, _truePeak);
      if (loudness != null && loudness > -70 && truePeak != null) {
        return computeGainDb(loudness, truePeak);
      }
    }
    final mean = _readNumber(output, _mean);
    final samplePeak = _readNumber(output, _samplePeak);
    if (mean == null || samplePeak == null) return null;
    return mean <= -90 ? 0 : computeGainDb(mean, samplePeak);
  }

  static double? _readNumber(String output, RegExp pattern) =>
      double.tryParse(pattern.firstMatch(output)?.group(1) ?? '');

  Future<String> _analyze(String path, String filter, String? exe) async {
    final args = <String>[
      '-hide_banner',
      '-nostats',
      '-threads',
      '1',
      '-filter_threads',
      '1',
      '-i',
      path,
      '-map',
      '0:a:0',
      '-af',
      filter,
      '-f',
      'null',
      '-',
    ];
    if (exe == null) {
      final finished = Completer<FFmpegSession>();
      final session = await FFmpegKit.executeWithArgumentsAsync(
        args,
        finished.complete,
      );
      final result = await finished.future.timeout(
        _analysisTimeout,
        onTimeout: () async {
          final id = session.getSessionId();
          if (id != null) await FFmpegKit.cancel(id);
          throw TimeoutException(
            'Loudness analysis timed out',
            _analysisTimeout,
          );
        },
      );
      return ReturnCode.isSuccess(await result.getReturnCode())
          ? await result.getOutput() ?? ''
          : '';
    }
    final process = await Process.start(exe, args);
    // Drain both pipes concurrently. File names/tool diagnostics on Windows
    // can contain non-UTF-8 bytes; they must not escape as zone errors.
    final output = Future.wait([
      process.stderr.transform(const Utf8Decoder(allowMalformed: true)).join(),
      process.stdout.transform(const Utf8Decoder(allowMalformed: true)).join(),
    ]);
    final deadline = Timer(_analysisTimeout, () => process.kill());
    try {
      final exitCode = await process.exitCode;
      final text = (await output).join('\n');
      return exitCode == 0 ? text : '';
    } finally {
      deadline.cancel();
    }
  }
}
