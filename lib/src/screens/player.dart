// ignore_for_file: unused_element, deprecated_member_use

import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:audio_metadata_reader/audio_metadata_reader.dart';
import 'package:audio_service/audio_service.dart' as audio_svc;
import 'package:flutter/foundation.dart'
    show compute, kIsWeb, kDebugMode, listEquals;
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart'
    show
        Clipboard,
        ClipboardData,
        DeviceOrientation,
        LogicalKeyboardKey,
        MethodChannel,
        MissingPluginException,
        SystemChrome,
        SystemUiMode;
import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;
import 'package:just_audio/just_audio.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';
import 'package:metadata_god/metadata_god.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player/video_player.dart';
import 'package:video_thumbnail/video_thumbnail.dart';
import 'package:window_manager/window_manager.dart';

import '../models/loop_sections.dart';
import '../models/subtitles.dart';
import '../services/android_saf.dart';
import '../services/audio_handler.dart';
import '../services/background_media_update_guard.dart';

import '../services/ffmpeg_service.dart';
import '../services/loudness_service.dart';
import '../services/media_delete_service.dart';
import '../services/media_organizer.dart';
import '../services/metadata_god_init.dart';
import '../services/pip_service.dart';
import '../services/platform_dirs.dart';
import '../services/review_service.dart';
import '../services/watch_party/watch_party_protocol.dart';
import '../services/watch_party/watch_party_service.dart';
import '../state/app_controller.dart';
import '../utils/folder_label.dart';
import '../utils/l10n.dart';
import '../utils/lock.dart';
import '../utils/share_file.dart';
import '../utils/snack.dart';
import '../utils/track_fade.dart';
import '../vault/platform/desktop_window.dart';
import '../widgets/tv_file_browser.dart';
import 'loop_sections_sheet.dart';
import 'playback_options.dart';
import 'watch_party_sheet.dart';

// --- Public entry point -------------------------------------------------------

class PlayerPage extends StatelessWidget {
  const PlayerPage({super.key});

  @override
  Widget build(BuildContext context) => const PlayerScreen();
}

// --- Enums & data types -------------------------------------------------------

enum MediaType { audio, video }

enum RepeatMode { off, one, all }

enum PlaybackMode {
  all,
  songs,
  videos,
  favourites,
  favouriteSongs,
  favouriteVideos
}

enum QueueScope { all, songs, videos, favourites, favSongs, favVideos }

enum MediaSortOrder {
  newestFirst,
  oldestFirst,
  titleAZ,
  titleZA,
  shortestDuration,
  mostPlayed,
  leastPlayed,
  recentlyPlayed
}

class _PlaybackStats {
  final int playCount;
  final Duration totalPlayedDuration;
  final DateTime? lastPlayedAt;

  const _PlaybackStats({
    this.playCount = 0,
    this.totalPlayedDuration = Duration.zero,
    this.lastPlayedAt,
  });

  _PlaybackStats copyWith({
    int? playCount,
    Duration? totalPlayedDuration,
    DateTime? lastPlayedAt,
  }) {
    return _PlaybackStats(
      playCount: playCount ?? this.playCount,
      totalPlayedDuration: totalPlayedDuration ?? this.totalPlayedDuration,
      lastPlayedAt: lastPlayedAt ?? this.lastPlayedAt,
    );
  }

  Map<String, dynamic> toJson() => {
        'playCount': playCount,
        'totalPlayedMilliseconds': totalPlayedDuration.inMilliseconds,
        'lastPlayedAt': lastPlayedAt?.toIso8601String(),
      };

  factory _PlaybackStats.fromJson(Map<String, dynamic> json) {
    return _PlaybackStats(
      playCount: (json['playCount'] as num?)?.toInt() ?? 0,
      totalPlayedDuration: Duration(
        milliseconds: (json['totalPlayedMilliseconds'] as num?)?.toInt() ?? 0,
      ),
      lastPlayedAt: DateTime.tryParse(json['lastPlayedAt']?.toString() ?? ''),
    );
  }
}

/// The host's stream a Watch Together guest is playing because it does not
/// have the file itself, or a file opened from outside the app that is not in
/// the library ([openedFile]). Not a library item: nothing is saved for it.
class RoomStream {
  RoomStream({
    required this.mediaKey,
    required this.url,
    required this.title,
    required this.type,
    this.openedFile = false,
    String? artist,
    Uint8List? thumbnailData,
  }) : item = MediaItem(url, type,
            title: title, artist: artist, thumbnailData: thumbnailData);

  /// The same stream with what the file's tags say: an opened song shows its
  /// title, artist and cover like a library song.
  RoomStream withDetails(
          {String? title, String? artist, Uint8List? thumbnailData}) =>
      RoomStream(
        mediaKey: mediaKey,
        url: url,
        title: title ?? this.title,
        type: type,
        openedFile: openedFile,
        artist: artist ?? item.artist,
        thumbnailData: thumbnailData ?? item.thumbnailData,
      );

  /// The room's identifier for the media (the host's file name).
  final String mediaKey;
  final String url;
  final String title;
  final MediaType type;

  /// True for a file opened from outside the app ("Open with", a
  /// double-click, a file manager), false for a Watch Together stream.
  final bool openedFile;

  /// A stand-in for display only (title and type). Never added to the
  /// library, so no file action can reach it.
  final MediaItem item;
}

class MediaItem {
  final String path;
  final MediaType type;
  final String? title;
  final String? artist;
  final String? genre;
  final DateTime? modifiedAt;
  final Uint8List? thumbnailData;
  final Duration? duration;
  int playCount; // number of times this track has been played
  Duration totalPlayedDuration;
  DateTime? lastPlayedAt; // timestamp of most recent play
  double? trackGainDb; // ReplayGain track gain in dB

  MediaItem(
    this.path,
    this.type, {
    this.title,
    this.artist,
    this.genre,
    this.modifiedAt,
    this.thumbnailData,
    this.duration,
    this.playCount = 0,
    this.totalPlayedDuration = Duration.zero,
    this.lastPlayedAt,
    this.trackGainDb,
  });

  MediaItem copyWith({
    String? title,
    String? artist,
    String? genre,
    DateTime? modifiedAt,
    Uint8List? thumbnailData,
    Duration? duration,
    int? playCount,
    Duration? totalPlayedDuration,
    DateTime? lastPlayedAt,
    double? trackGainDb,
  }) =>
      MediaItem(
        path,
        type,
        title: title ?? this.title,
        artist: artist ?? this.artist,
        genre: genre ?? this.genre,
        modifiedAt: modifiedAt ?? this.modifiedAt,
        thumbnailData: thumbnailData ?? this.thumbnailData,
        duration: duration ?? this.duration,
        playCount: playCount ?? this.playCount,
        totalPlayedDuration: totalPlayedDuration ?? this.totalPlayedDuration,
        lastPlayedAt: lastPlayedAt ?? this.lastPlayedAt,
        trackGainDb: trackGainDb ?? this.trackGainDb,
      );

  String get resolvedArtist {
    final value = artist?.trim();
    if (value != null && value.isNotEmpty) return value;
    final fallback = _artistFromFilename(path);
    return fallback;
  }
}

String _artistFromFilename(String path) {
  var filename = p
      .basenameWithoutExtension(path)
      .replaceAll(RegExp(r'\s*\[[a-zA-Z0-9_\-]{11}\]'), '')
      .trim();
  // Strip leading tag prefixes like 【ShaniMas】 or [tag] that are common
  // in Japanese/VOCALOID community uploads.
  filename = filename.replaceFirst(RegExp(r'^[【\[].*?[】\]]\s*'), '');
  // Recognise artist/title separators in priority order: the unambiguous
  // " - " first, then " / ", the full-width slash, and finally "_" only
  // when nothing else matched.
  final separators = [' - ', ' / ', '／', '_'];
  for (final sep in separators) {
    if (filename.contains(sep)) {
      final artist = filename.split(sep).first.trim();
      if (artist.isNotEmpty && artist.length < 60) return artist;
    }
  }
  return '';
}

String _titleFromFilename(String path) {
  final filename = p
      .basenameWithoutExtension(path)
      .replaceAll(RegExp(r'\s*\[[a-zA-Z0-9_\-]{11}\]'), '')
      .trim();
  if (!filename.contains(' - ')) return '';
  final parts = filename.split(' - ');
  if (parts.length < 2) return '';
  return parts.sublist(1).join(' - ').trim();
}

final Map<String, String> _artistCache = <String, String>{};

String resolveArtist(
  dynamic metadata,
  String filePath, {
  String? fallbackArtist,
}) {
  final cached = _artistCache[filePath]?.trim();
  if (cached != null && cached.isNotEmpty) return cached;

  try {
    final artist = metadata?.artist?.toString().trim();
    if (artist != null && artist.isNotEmpty) {
      _artistCache[filePath] = artist;
      return artist;
    }
  } catch (_) {}

  try {
    final albumArtist = metadata?.albumArtist?.toString().trim();
    if (albumArtist != null && albumArtist.isNotEmpty) {
      _artistCache[filePath] = albumArtist;
      return albumArtist;
    }
  } catch (_) {}

  final fallback = fallbackArtist?.trim();
  if (fallback != null && fallback.isNotEmpty) return fallback;

  return _artistFromFilename(filePath);
}

Future<String?> fetchArtistFromMusicBrainz(String title) async {
  try {
    final cleanedTitle = title.replaceAll(RegExp(r'\.\w{2,5}$'), '').trim();
    if (cleanedTitle.isEmpty) return null;

    final response = await http.get(
      Uri.parse(
        'https://musicbrainz.org/ws/2/recording/?query=${Uri.encodeComponent(cleanedTitle)}&limit=1&fmt=json',
      ),
      headers: {
        'User-Agent':
            'ConvertTheSpireReborn/1.0 (https://github.com/Lukas-Bohez/ConvertTheSpireFlutter)',
      },
    ).timeout(const Duration(seconds: 8));

    if (response.statusCode != 200) return null;

    final data = jsonDecode(response.body);
    final recordings = data is Map<String, dynamic> ? data['recordings'] : null;
    if (recordings is! List || recordings.isEmpty) return null;

    final credits = recordings.first is Map<String, dynamic>
        ? recordings.first['artist-credit']
        : null;
    if (credits is! List || credits.isEmpty) return null;

    final parts = <String>[];
    for (final credit in credits) {
      if (credit is Map<String, dynamic>) {
        final name = credit['name']?.toString().trim();
        final artistName = credit['artist'] is Map<String, dynamic>
            ? (credit['artist'] as Map<String, dynamic>)['name']
                ?.toString()
                .trim()
            : null;
        final candidate = (name != null && name.isNotEmpty)
            ? name
            : (artistName != null && artistName.isNotEmpty ? artistName : null);
        if (candidate != null && candidate.isNotEmpty) {
          parts.add(candidate);
        }
      }
    }

    final resolved = parts.join(', ').trim();
    return resolved.isEmpty ? null : resolved;
  } catch (e) {
    debugPrint('MusicBrainz lookup failed: $e');
    return null;
  }
}

Future<String> resolveArtistAsync(dynamic metadata, String filePath) async {
  final syncArtist = resolveArtist(metadata, filePath);
  if (syncArtist.isNotEmpty) return syncArtist;

  final queryTitle = (() {
    try {
      final title = metadata?.title?.toString().trim();
      if (title != null && title.isNotEmpty) return title;
    } catch (_) {}
    return p
        .basenameWithoutExtension(filePath)
        .replaceAll(RegExp(r'\s*\[[a-zA-Z0-9_\-]{11}\]'), '')
        .trim();
  })();

  final musicBrainzArtist = await fetchArtistFromMusicBrainz(queryTitle);
  if (musicBrainzArtist != null && musicBrainzArtist.isNotEmpty) {
    return musicBrainzArtist;
  }
  return '';
}

class PositionUiState {
  final Duration position;
  final Duration duration;
  final bool isSeeking;

  const PositionUiState({
    required this.position,
    required this.duration,
    required this.isSeeking,
  });
}

// --- Thumbnail helpers (unchanged - they work fine) --------------------------

Future<Uint8List?> _transcodeToSafePng(Uint8List raw,
    {String? mimeType}) async {
  if (raw.length < 4) return null;
  // Off the UI thread: a song's cover is often a 1280x720 PNG of a
  // megabyte, and decoding a screenful of them stalled the whole app.
  try {
    return await compute(_transcodeCover, (raw, mimeType));
  } catch (_) {
    return null;
  }
}

Uint8List? _transcodeCover((Uint8List, String?) job) {
  final (raw, mimeType) = job;
  try {
    img.Image? decoded;
    if (mimeType != null) {
      final mt = mimeType.toLowerCase().trim();
      if (mt.contains('jpeg') || mt.contains('jpg')) {
        decoded = img.decodeJpg(raw);
      } else if (mt.contains('png')) {
        decoded = img.decodePng(raw);
      } else if (mt.contains('webp')) {
        decoded = img.decodeWebP(raw);
      } else if (mt.contains('bmp')) {
        decoded = img.decodeBmp(raw);
      } else if (mt.contains('gif')) {
        decoded = img.decodeGif(raw);
      } else if (mt.contains('tiff') || mt.contains('tif')) {
        decoded = img.decodeTiff(raw);
      }
    }
    decoded ??= _decodeByMagic(raw);
    decoded ??= img.decodeImage(raw);
    if (decoded == null) return null;
    final thumb = img.copyResize(decoded,
        width: 240, interpolation: img.Interpolation.average);
    return Uint8List.fromList(img.encodePng(thumb));
  } catch (_) {
    return null;
  }
}

img.Image? _decodeByMagic(Uint8List raw) {
  if (raw.length < 4) return null;
  if (raw[0] == 0xFF && raw[1] == 0xD8 && raw[2] == 0xFF) {
    return img.decodeJpg(raw);
  }
  if (raw[0] == 0x89 && raw[1] == 0x50 && raw[2] == 0x4E && raw[3] == 0x47) {
    return img.decodePng(raw);
  }
  if (raw[0] == 0x47 && raw[1] == 0x49 && raw[2] == 0x46 && raw[3] == 0x38) {
    return img.decodeGif(raw);
  }
  if (raw[0] == 0x42 && raw[1] == 0x4D) return img.decodeBmp(raw);
  if (raw.length >= 12 &&
      raw[0] == 0x52 &&
      raw[1] == 0x49 &&
      raw[2] == 0x46 &&
      raw[3] == 0x46 &&
      raw[8] == 0x57 &&
      raw[9] == 0x45 &&
      raw[10] == 0x42 &&
      raw[11] == 0x50) {
    return img.decodeWebP(raw);
  }
  if ((raw[0] == 0x49 && raw[1] == 0x49 && raw[2] == 0x2A && raw[3] == 0x00) ||
      (raw[0] == 0x4D && raw[1] == 0x4D && raw[2] == 0x00 && raw[3] == 0x2A)) {
    return img.decodeTiff(raw);
  }
  return null;
}

// --- PlayerState --------------------------------------------------------------
//
// FIX SUMMARY:
//
// BUG 1 - Wrong track on tap:
//   Root cause: select(idx) set currentIndex then called _loadCurrent(). But
//   _loadingTrack guard dropped subsequent calls while setting _pendingReload=true.
//   When pending reload fired, currentIndex had been mutated by later taps.
//   FIX: _loadCurrent now receives the target index as a parameter and captures
//   it immediately. The guard uses a serial "generation" counter; stale loads
//   self-cancel without corrupting currentIndex.
//
// BUG 2 - Thumbnail storm / slow scrolling:
//   Root cause: Both background loops + per-item VisibilityDetector all called
//   notifyListeners() independently, causing O(n) full rebuilds simultaneously.
//   FIX: Background thumbnail loading is serialised through a single
//   throttled notify (at most once per 150 ms). VisibilityDetector requests are
//   deduplicated with a pending-set so each index is only processed once.
//
// BUG 3 - Video crash (Lost connection to device):
//   Root cause: media_kit stream listeners (position, completed, etc.) fire on
//   background threads and called notifyListeners() directly - illegal on Flutter.
//   FIX: All stream callbacks are routed through a microtask-queued dispatcher
//   (_scheduleNotify) that coalesces rapid updates and always executes on the
//   platform thread via scheduleMicrotask / WidgetsBinding.instance.
//
// BUG 4 - just_audio_windows threading error:
//   Root cause: setVolume called on non-platform thread from stream listeners.
//   FIX: All just_audio calls are wrapped in _runOnMainThread().

/// A Watch Together notice, worded in the app's language when shown.
typedef WatchPartyNotice = String Function(AppLocalizations l10n);

class PlayerState with ChangeNotifier {
  static const String _playStatsPrefsKey = 'player_play_stats';
  final SharedPreferences prefs;
  bool _artistEnrichmentRunning = false;
  final Set<String> _artistLookupInFlight = <String>{};

  List<MediaItem> library = [];

  // BUG 1 FIX: currentIndex is only ever mutated by select() which captures a
  // snapshot before any async work begins.
  int currentIndex = 0;

  bool shuffle = false;
  RepeatMode repeatMode = RepeatMode.off;
  double volume = 0.5;
  bool isLoading = false;
  MediaType? activeTabFilter;
  bool favouritesOnly = false;
  PlaybackMode playbackMode = PlaybackMode.all;
  // Queue feature is kept in the model for compatibility, but the UI no longer
  // exposes it.
  final List<int> manualQueue = [];
  final List<int> _manualQueueBase = [];
  final List<int> _playHistory = [];
  int _historyCursor = -1;
  final List<int> _recentlyPlayed = [];
  static const int _maxHistoryEntries = 50;
  static const int _maxRecentShuffleEntries = 24;
  final Map<String, _PlaybackStats> _playStats = {};
  Duration _statsCommittedPosition = Duration.zero;

  Directory? _thumbCacheDir;
  Set<String> _favourites = {};
  Set<String> _disliked = {};
  Map<String, MediaItem> _favouriteCache = {};
  final Map<String, DateTime?> _modifiedAtCache = {};
  int _folderItemCount = 0;

  // BUG 1 FIX: generation counter - each _loadCurrent call captures generation
  // at start; if generation changes mid-load the load aborts.
  int _loadGeneration = 0;

  // BUG 2 FIX: version counter for library loads - background loops abort when
  // this changes.
  int _loadVersion = 0;

  // BUG 2 FIX: serialised notify - coalesce multiple rapid state changes.
  bool _notifyPending = false;

  // BUG 2 FIX: dedup set for in-flight thumbnail requests.
  final Set<int> _thumbInFlight = {};

  /// When each file last had a thumbnail looked for, and its size then.
  /// A file without cover art (or a video FFmpeg cannot get a frame from,
  /// such as one a torrent is still writing) used to be looked at again on
  /// every rebuild: the look-up changed the item, the change rebuilt the
  /// card, and the card asked again, dozens of times a second, each time
  /// starting FFmpeg for a video. The app froze once a torrent put a film
  /// in the library folder.
  final Map<String, ({int size, DateTime at})> _thumbTried = {};

  bool _disposed = false;
  final List<StreamSubscription> _subs = [];
  // Subscriptions specifically attached to media_kit players. These must be
  // cancelled and recreated when the Player instance is replaced to avoid
  // callbacks into disposed/native objects which can crash the app.
  final List<StreamSubscription> _mkSubs = [];
  StreamSubscription? _dirWatcher;
  String? _watchedDirPath;
  bool _libraryRefreshInProgress = false;
  bool _libraryRefreshQueued = false;

  Duration position = Duration.zero;
  Duration? duration;
  DateTime? _lastMkOpenTime;

  /// The parts of each file that loop (issue #41).
  late final LoopSectionStore _loops = LoopSectionStore(prefs);

  /// How fast media plays, 1 for normal. The pitch stays.
  double speed = 1.0;
  static const speeds = [0.5, 0.75, 1.0, 1.25, 1.5, 1.75, 2.0];
  static const _speedPrefsKey = 'player_speed';

  /// When playback pauses by itself, or null; or at the end of the track.
  DateTime? sleepAt;
  bool sleepAtTrackEnd = false;
  Timer? _sleepTimer;

  /// Media at least this long opens where it was left: films, podcasts,
  /// lectures. Positions of the last 200 such files are kept.
  static const resumeMinDuration = Duration(minutes: 10);
  static const _resumePrefsKey = 'player_resume_positions';
  final Map<String, int> _resumeMs = {};
  String? _resumeCheckPath;
  final Set<String> _resumeAnnounced = {};
  DateTime _resumeSavedAt = DateTime.fromMillisecondsSinceEpoch(0);
  DateTime _resumeSeekAt = DateTime.fromMillisecondsSinceEpoch(0);
  final StreamController<Duration> _resumed =
      StreamController<Duration>.broadcast();

  /// Where a file was opened at instead of its start.
  Stream<Duration> get resumedAt => _resumed.stream;

  /// Subtitles of what plays, video or song (issue #41): a file picked for
  /// it, or else one found next to it.
  Subtitles? _subtitles;
  String? subtitlePath;

  /// Whether the subtitles are a song's synced lyrics (an .lrc file).
  bool get showingLyrics =>
      subtitlePath?.toLowerCase().endsWith('.lrc') ?? false;
  List<String> subtitleOptions = const [];
  bool subtitlesOn = true;
  Duration subtitleDelay = Duration.zero;
  int _subtitleGeneration = 0;
  String? _subtitlesFor;
  static const _subtitlesOnPrefsKey = 'player_subtitles_on';
  static const _subtitleChoicesPrefsKey = 'player_subtitle_choices';

  /// The subtitle line showing now, or null.
  final ValueNotifier<String?> subtitleLine = ValueNotifier<String?>(null);

  /// Subtitle tracks inside the video file (an MKV's or MP4's), where the
  /// player can show them: media_kit, on Windows, macOS and Linux. Without
  /// a subtitle file, the first English one (or the first) shows by itself.
  /// As an option, and as [subtitlePath], one is `embedded:<track id>`.
  List<SubtitleTrack> embeddedSubtitles = const [];
  static const embeddedSubtitlePrefix = 'embedded:';
  bool _subtitleSearchDone = false;
  bool _noSubtitlesChosen = false;
  String? _embeddedChoice;

  bool get _embeddedActive =>
      subtitlePath?.startsWith(embeddedSubtitlePrefix) ?? false;

  bool get hasSubtitles => _subtitles != null || _embeddedActive;

  /// What the subtitles sheet calls an option: a file's name, or an
  /// embedded track's title or language.
  String subtitleOptionLabel(String option) {
    final track = _embeddedTrack(option);
    if (track == null) return p.basename(option);
    final title = track.title?.trim() ?? '';
    final language = track.language?.trim() ?? '';
    if (title.isNotEmpty) return title;
    if (language.isNotEmpty) return language;
    return '#${track.id}';
  }

  /// Under an option's name: the folder a file is in, or for an embedded
  /// track its language and the video it is in.
  String subtitleOptionDetail(String option) {
    final track = _embeddedTrack(option);
    if (track == null) return p.basename(p.dirname(option));
    final language = track.language?.trim() ?? '';
    final title = track.title?.trim() ?? '';
    final video = p.basename(_subtitlesFor ?? '');
    return [if (title.isNotEmpty && language.isNotEmpty) language, video]
        .where((part) => part.isNotEmpty)
        .join(' · ');
  }

  SubtitleTrack? _embeddedTrack(String option) {
    if (!option.startsWith(embeddedSubtitlePrefix)) return null;
    final id = option.substring(embeddedSubtitlePrefix.length);
    for (final track in embeddedSubtitles) {
      if (track.id == id) return track;
    }
    return null;
  }

  List<String> get _embeddedOptions => [
        for (final track in embeddedSubtitles)
          '$embeddedSubtitlePrefix${track.id}',
      ];

  /// The video's own subtitle tracks have come in: one of them shows if no
  /// file was found or picked and none was turned off for this video.
  void _onEmbeddedSubtitles(List<SubtitleTrack> all) {
    final tracks = [
      for (final track in all)
        if (track.id != 'auto' && track.id != 'no' && !track.uri && !track.data)
          track,
    ];
    if (listEquals([for (final t in tracks) t.id],
        [for (final t in embeddedSubtitles) t.id])) {
      return;
    }
    embeddedSubtitles = tracks;
    subtitleOptions = [
      ...subtitleOptions.where((o) => !o.startsWith(embeddedSubtitlePrefix)),
      ..._embeddedOptions,
    ];
    notifyListeners();
    unawaited(_maybeUseEmbedded());
  }

  Future<void> _maybeUseEmbedded() async {
    if (!_subtitleSearchDone ||
        _subtitles != null ||
        _noSubtitlesChosen ||
        _embeddedActive ||
        embeddedSubtitles.isEmpty) {
      return;
    }
    SubtitleTrack? pick =
        _embeddedChoice == null ? null : _embeddedTrack(_embeddedChoice!);
    bool english(SubtitleTrack t) =>
        (t.language?.toLowerCase().startsWith('en') ?? false) ||
        (t.title?.toLowerCase().contains('english') ?? false);
    pick ??= embeddedSubtitles.firstWhere(english,
        orElse: () => embeddedSubtitles.first);
    await _useEmbedded(pick);
  }

  Future<void> _useEmbedded(SubtitleTrack track) async {
    final player = _mkPlayer;
    if (player == null || _disposed) return;
    try {
      await player.setSubtitleTrack(track);
    } catch (e) {
      debugPrint('Could not show the subtitle track ${track.id}: $e');
      return;
    }
    _subtitles = null;
    subtitlePath = '$embeddedSubtitlePrefix${track.id}';
    _applyEmbeddedDelay();
    // What shows now, until the next line comes in.
    _showEmbeddedLine(player.state.subtitle);
    notifyListeners();
  }

  void _showEmbeddedLine(List<String> lines) {
    if (!_embeddedActive) return;
    final text = lines
        .map((line) => line.trim())
        .where((line) => line.isNotEmpty)
        .join('\n');
    final line = subtitlesOn && text.isNotEmpty ? text : null;
    if (subtitleLine.value != line) subtitleLine.value = line;
  }

  /// mpv moves its own subtitles; the timing set in the sheet is its.
  void _applyEmbeddedDelay() {
    final platform = _mkPlayer?.platform;
    if (!_embeddedActive || platform is! NativePlayer) return;
    unawaited(platform
        .setProperty(
            'sub-delay', (subtitleDelay.inMilliseconds / 1000).toString())
        .catchError((Object e) {
      debugPrint('sub-delay: $e');
    }));
  }

  /// While the parts are being edited, playback goes anywhere: the editor
  /// needs to reach the moments it marks.
  bool loopEditing = false;
  DateTime? _loopSeekAt;
  final StreamController<PositionUiState> _positionUiController =
      StreamController<PositionUiState>.broadcast();
  bool _isSeeking = false;
  Duration? _seekPreviewPosition;
  Duration? _pendingSeekTarget;
  Timer? _seekDebounceTimer;

  static const double _videoVolumeBoost = 1.8;
  static const Set<String> _mediaExtensions = {
    '.mp3',
    '.m4a',
    '.flac',
    '.wav',
    '.ogg',
    '.opus',
    '.aac',
    '.wma',
    '.mp4',
    '.mkv',
    '.avi',
    '.webm',
    '.mov',
    '.wmv',
    '.flv',
    '.m4v',
  };

  // -- Audio --
  AudioPlayer? _audio;
  AppAudioHandler? _audioHandler;
  MediaItem? _pendingNotificationItem;
  final BackgroundMediaUpdateGuard _notificationGuard =
      BackgroundMediaUpdateGuard();

  // 1x1 transparent PNG to force Android media notifications to replace
  // stale artwork when the current item has no thumbnail yet.
  static final Uint8List _transparentArtPng = base64Decode(
    'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO8QXWQAAAAASUVORK5CYII=',
  );

  // -- Video --
  // Keep Windows on media_kit for playback. Windows remains excluded from
  // thumbnail screenshot generation elsewhere to avoid native instability.
  final bool _useMediaKit = kIsWeb || !Platform.isAndroid;

  /// Completes once the media_kit players exist (desktop only).
  Future<void>? _mkPlayersReady;
  Player? _mkPlayer;
  VideoController? _mkController;
  // Dedicated media_kit player for audio-only playback on desktop so that
  // audio doesn't reuse the video player's texture/controller.
  Player? _audioMkPlayer;
  // Player used for taking thumbnail screenshots (shared to avoid creating
  // many players which can destabilize Windows/Mac/Linux builds).
  Player? _thumbPlayer;
  VideoPlayerController? _androidController;
  VoidCallback? _androidListener;

  bool _videoReady = false;
  bool _videoCompletionFired = false;
  Duration? _backgroundVideoResumePosition;
  final Set<String> _ignoredBrokenMediaPaths = <String>{};

  // Protects concurrent thumbnail generation / screenshot operations.
  final _thumbLock = Lock();
  DateTime? _lastThumbOpenTime;

  // video suspension for resize removed - avoid interfering with media_kit

  final _random = Random();
  final _audioLock = Lock();
  final _selectionLock = Lock();
  int? _loadingSelectionGeneration;

  // -------------------------------------------------------------------------

  /// Set once the player has tried to reopen the last library folder this
  /// session, so leaving and returning to the Player does not rescan it.
  bool libraryRestoreAttempted = false;

  PlayerState(this.prefs) {
    if (_useMediaKit) {
      _mkPlayersReady = _initMkPlayers();
    }

    if (!kIsWeb && Platform.isAndroid) {
      _audio ??= AudioPlayer();
    }

    _loadPrefs().then((_) => _applyVolume());

    if (!_useMediaKit && !kIsWeb && Platform.isAndroid) _initAudioHandler();

    // -- Audio streams --
    // BUG 3/4 FIX: route all callbacks through _scheduleNotify so they always
    // execute on the platform thread. Only create the just_audio player on Android
    // where media_kit is not used.
    if (!kIsWeb && Platform.isAndroid) {
      _audio ??= AudioPlayer();
      _subs.add(_audio!.positionStream.listen((pos) {
        if (_disposed || _activeType != MediaType.audio) return;
        _onPlaybackPositionUpdated(pos);
      }));
      _subs.add(_audio!.durationStream.listen((dur) {
        if (_disposed || _activeType != MediaType.audio) return;
        duration = dur;
        _emitPositionUiState();
      }));
      _subs.add(_audio!.playerStateStream.listen((ps) {
        if (_disposed) return;
        if (ps.processingState == ProcessingState.completed) {
          _scheduleNotify(callback: _handleCompletion);
        } else {
          _scheduleNotify();
        }
      }));
    } else {
      _audio = null;
    }

    // media_kit streams are attached above via _attachMkPlayerStreams so
    // they live in `_mkSubs` and can be cancelled / recreated safely.
  }

  // Ensure media_kit Player instances are created on the main isolate.
  // Running player construction on a background isolate can cause native
  // binding failures (libmpv). We dispatch creation via a microtask which
  // runs on the main Dart thread.
  Future<void> _initMkPlayers() async {
    try {
      await Future.microtask(() {});
      if (_disposed) return;
      try {
        _mkPlayer ??= Player();
        _mkController ??= VideoController(_mkPlayer!);
        _audioMkPlayer ??= Player();
        if (!Platform.isWindows) {
          _thumbPlayer ??= Player();
        }
      } catch (e) {
        debugPrint('media_kit init failed: $e');
      }
      // Attach media_kit streams to a dedicated list so they can be
      // cancelled when the underlying Player is recreated.
      _attachMkPlayerStreams(_mkPlayer);
      if (_audioMkPlayer != null) {
        _attachMkPlayerStreams(_audioMkPlayer, isAudio: true);
      }
      notifyListeners();
    } catch (e) {
      debugPrint('InitMkPlayers outer error: $e');
    }
  }

  /// Fully dispose and recreate the media_kit video player and controller.
  /// Preserves play position and attempts to restore playing state.
  Future<void> safeRecreateMkPlayer() async {
    if (!_useMediaKit || Platform.isWindows) {
      return;
    }
    try {
      final wasPlaying = _mkPlayer?.state.playing ?? false;
      // Use the serialized `position` tracked by PlayerState rather than
      // attempting to read platform Player internals which may be unavailable.
      final pos = position;
      try {
        await _mkPlayer?.pause();
      } catch (_) {}

      // Cancel any media_kit subscriptions attached to the old player(s)
      // to avoid callbacks into torn-down native resources.
      try {
        for (final s in _mkSubs) {
          try {
            unawaited(s.cancel());
          } catch (_) {}
        }
      } catch (_) {}
      _mkSubs.clear();

      try {
        // Stop and dispose old player if possible.
        try {
          await _mkPlayer?.stop();
        } catch (_) {}
        try {
          await _mkPlayer?.dispose();
        } catch (_) {}
        _mkController = null;
      } catch (_) {}
      _mkPlayer = null;

      // Recreate on the main isolate to ensure native bindings initialize
      // correctly (libmpv / media_kit must be created on the platform thread).
      try {
        await Future.microtask(() {
          _mkPlayer = Player();
          _mkController = VideoController(_mkPlayer!);
        });
        // Reattach streams to the new player and any auxiliary audio player.
        _attachMkPlayerStreams(_mkPlayer);
        if (_audioMkPlayer != null) {
          _attachMkPlayerStreams(_audioMkPlayer, isAudio: true);
        }
        if (pos > Duration.zero) {
          try {
            await _mkPlayer!.seek(pos);
          } catch (_) {}
        }
        if (wasPlaying) {
          try {
            await _mkPlayer!.play();
          } catch (_) {}
        }
        notifyListeners();
      } catch (e) {
        debugPrint('safeRecreateMkPlayer error: $e');
      }
    } catch (e) {
      debugPrint('safeRecreateMkPlayer outer error: $e');
    }
  }

  // Attach media_kit player streams to `_mkSubs` so they can be cancelled
  // and recreated safely when the underlying Player instance changes.
  void _attachMkPlayerStreams(Player? player, {bool isAudio = false}) {
    if (player == null) return;
    _mkSubs.add(player.stream.position.listen((pos) {
      if (_disposed) return;
      if (isAudio) {
        if (_activeType != MediaType.audio) return;
      } else {
        if (_activeType != MediaType.video) return;
      }
      _onPlaybackPositionUpdated(pos);
    }));
    _mkSubs.add(player.stream.duration.listen((dur) {
      if (_disposed) return;
      if (isAudio) {
        if (_activeType != MediaType.audio) return;
      } else {
        if (_activeType != MediaType.video) return;
      }
      duration = dur;
      _emitPositionUiState();
    }));
    // Playing or paused: the play button shows it. Nothing told it when a
    // file opened from outside the library started, so it showed play while
    // the song played.
    _mkSubs.add(player.stream.playing.listen((_) {
      if (_disposed) return;
      if (_activeType != (isAudio ? MediaType.audio : MediaType.video)) return;
      _scheduleNotify();
    }));
    if (!isAudio) {
      _mkSubs.add(player.stream.width.listen((w) {
        if (_disposed || _activeType != MediaType.video) return;
        if ((w ?? 0) > 0 && !_videoReady) {
          _videoReady = true;
          _scheduleNotify();
        }
      }));
      _mkSubs.add(player.stream.completed.listen((done) {
        if (_disposed || !done || _activeType != MediaType.video) return;
        if (!_videoCompletionFired) {
          _videoCompletionFired = true;
          _scheduleNotify(callback: _handleCompletion);
        }
      }));
      // The video's own subtitle tracks, and the line of the one showing.
      _mkSubs.add(player.stream.tracks.listen((tracks) {
        if (_disposed || _activeType != MediaType.video) return;
        Future.microtask(() {
          if (!_disposed) _onEmbeddedSubtitles(tracks.subtitle);
        });
      }));
      _mkSubs.add(player.stream.subtitle.listen((lines) {
        if (_disposed || _activeType != MediaType.video) return;
        Future.microtask(() {
          if (!_disposed) _showEmbeddedLine(lines);
        });
      }));
    } else {
      _mkSubs.add(player.stream.completed.listen((done) {
        if (_disposed || !done || _activeType != MediaType.audio) return;
        _scheduleNotify(callback: _handleCompletion);
      }));
    }
  }

  // BUG 3/4 FIX: coalescing, always-on-platform-thread notifier.
  // All stream listeners on just_audio / media_kit fire on background threads
  // (Windows thread pool). We must NEVER call any plugin method or
  // notifyListeners() synchronously from those callbacks.
  // _scheduleNotify posts everything as a microtask which always executes on
  // the main Dart isolate thread, satisfying the platform channel requirement.
  void _scheduleNotify({VoidCallback? callback}) {
    // CRITICAL: do NOT call callback synchronously here - the caller is on a
    // background thread. Queue it alongside the notify.
    if (_notifyPending && callback == null) return;
    if (!_notifyPending) _notifyPending = true;
    Future.microtask(() {
      if (_disposed) return;
      _notifyPending = false;
      callback?.call(); // now on main isolate - safe to call plugin methods
      notifyListeners();
    });
  }

  // --- Getters --------------------------------------------------------------

  MediaItem? get currentItem {
    if (library.isEmpty) return null;
    if (currentIndex < 0 || currentIndex >= library.length) currentIndex = 0;
    return library[currentIndex];
  }

  /// What is actually playing: the room's stream while following one (see
  /// [roomStream]), otherwise the current library item. Exactly
  /// `currentItem?.type` whenever no room stream is active, so normal playback
  /// is unaffected.
  MediaType? get _activeType => _roomStream?.type ?? currentItem?.type;

  /// Playing a Watch Together host's stream, which goes at the room's pace:
  /// no speed, loops or resuming of its own. A file opened from outside the
  /// library has them all, like a library one.
  bool get _atRoomPace => _roomStream != null && !_roomStream!.openedFile;

  bool get isVideo => _activeType == MediaType.video;
  bool get videoReady => _videoReady;

  /// The playing video's size in pixels, or null when not known yet.
  Size? get videoSize {
    if (!isVideo) return null;
    if (_useMediaKit && _mkPlayer != null) {
      final w = _mkPlayer!.state.width;
      final h = _mkPlayer!.state.height;
      if (w == null || h == null || w <= 0 || h <= 0) return null;
      return Size(w.toDouble(), h.toDouble());
    }
    final size = _androidController?.value.size;
    return size == null || size.isEmpty ? null : size;
  }

  /// Leaving the app opens the little picture-in-picture window while a
  /// video plays (Android; issue #45, fix 11). On by default.
  bool get pictureInPicture =>
      prefs.getBool('player_picture_in_picture') ?? true;

  void setPictureInPicture(bool on) {
    unawaited(prefs.setBool('player_picture_in_picture', on));
    notifyListeners();
  }

  void _syncPictureInPicture() {
    if (!PipService.platformSupported || _disposed) return;
    final size = videoSize;
    unawaited(PipService.instance.update(
      allowed: PipService.allowedFor(
        enabled: pictureInPicture,
        isVideo: isVideo,
        isPlaying: isPlaying,
      ),
      width: size?.width.round() ?? 16,
      height: size?.height.round() ?? 9,
    ));
  }

  @override
  void notifyListeners() {
    super.notifyListeners();
    _syncPictureInPicture();
  }
  Stream<PositionUiState> get positionUiStream => _positionUiController.stream;
  Duration get bufferedPosition {
    if (_audio != null) {
      return _audio!.bufferedPosition;
    }
    final android = _androidController;
    if (android != null && android.value.isInitialized) {
      final ranges = android.value.buffered;
      if (ranges.isNotEmpty) {
        return ranges.last.end;
      }
    }
    return position;
  }

  bool get isPlaying {
    if (isVideo) {
      if (_useMediaKit && _mkPlayer != null) return _mkPlayer!.state.playing;
      return _androidController?.value.isPlaying ?? false;
    }
    if (_audio != null) {
      return _audio!.playing;
    }
    if (_useMediaKit) {
      return _audioMkPlayer?.state.playing ?? false;
    }
    return _audio?.playing ?? false;
  }

  bool get isActuallyPlaying => isPlaying;

  void _emitPositionUiState() {
    if (_positionUiController.isClosed) return;
    _positionUiController.add(
      PositionUiState(
        position: _isSeeking ? (_seekPreviewPosition ?? position) : position,
        duration: duration ?? Duration.zero,
        isSeeking: _isSeeking,
      ),
    );
  }

  void _onPlaybackPositionUpdated(Duration pos) {
    position = pos;
    if (trackFadeSeconds > 0 || _fadeFactor != 1.0) {
      if (_updateFadeFactor(pos)) _applyVolume();
    }
    _stayInLoopSections(pos);
    _rememberPosition(pos);
    _updateSubtitleLine(pos);
    // Persist listening time periodically so a killed/throttled process
    // doesn't lose it.
    if (pos - _statsCommittedPosition >= const Duration(seconds: 30)) {
      _commitCurrentPlayStats();
    }
    if (_isSeeking) {
      final pending = _pendingSeekTarget ?? _seekPreviewPosition;
      if (pending == null || (pos - pending).inMilliseconds.abs() <= 350) {
        _isSeeking = false;
        _seekPreviewPosition = null;
        _pendingSeekTarget = null;
      }
    }
    _emitPositionUiState();
  }

  // --- Subtitles -----------------------------------------------------------

  void _updateSubtitleLine(Duration pos) {
    // An embedded track's lines come from the player itself.
    if (_subtitles == null && _embeddedActive) return;
    final subs = _subtitles;
    final line = subs == null || !subtitlesOn
        ? null
        : subs.textAt(pos - subtitleDelay);
    if (subtitleLine.value != line) subtitleLine.value = line;
  }

  Map<String, dynamic> _subtitleChoices() {
    try {
      final raw = prefs.getString(_subtitleChoicesPrefsKey);
      if (raw != null) return jsonDecode(raw) as Map<String, dynamic>;
    } catch (_) {}
    return {};
  }

  Future<void> _saveSubtitleChoice(String mediaPath) async {
    final choices = _subtitleChoices();
    choices.remove(mediaPath);
    choices[mediaPath] = {
      'file': subtitlePath ?? '',
      'delayMs': subtitleDelay.inMilliseconds,
    };
    while (choices.length > 300) {
      choices.remove(choices.keys.first);
    }
    await prefs.setString(_subtitleChoicesPrefsKey, jsonEncode(choices));
  }

  /// Finds and reads the subtitles of [mediaPath], as it starts playing.
  Future<void> _loadSubtitlesFor(String mediaPath) async {
    if (_subtitlesFor == mediaPath) return;
    _subtitlesFor = mediaPath;
    final generation = ++_subtitleGeneration;
    _subtitles = null;
    subtitlePath = null;
    subtitleOptions = const [];
    subtitleDelay = Duration.zero;
    subtitleLine.value = null;
    // The new file's own tracks come in once it opens.
    embeddedSubtitles = const [];
    _subtitleSearchDone = false;
    _noSubtitlesChosen = false;
    _embeddedChoice = null;
    final options = await Subtitles.findFor(mediaPath);
    if (generation != _subtitleGeneration) return;
    final choice = _subtitleChoices()[mediaPath] as Map<String, dynamic>?;
    String? path = options.isEmpty ? null : options.first;
    if (choice != null) {
      final file = choice['file'] as String? ?? '';
      // An empty choice is "no subtitles" picked for this file.
      path = file.isEmpty ? null : file;
      _noSubtitlesChosen = file.isEmpty;
      subtitleDelay = Duration(milliseconds: choice['delayMs'] as int? ?? 0);
    }
    if (path != null && path.startsWith(embeddedSubtitlePrefix)) {
      // One of the video's own tracks, picked before.
      _embeddedChoice = path;
      path = null;
    }
    subtitleOptions =
        {...options, if (path != null) path, ..._embeddedOptions}.toList();
    _subtitleSearchDone = true;
    await _readSubtitles(path, generation);
    if (path == null) await _maybeUseEmbedded();
  }

  Future<void> _readSubtitles(String? path, int generation) async {
    Subtitles? subs;
    if (path != null) {
      try {
        subs = await Subtitles.load(path);
      } catch (e) {
        debugPrint('Subtitles could not be read from $path: $e');
      }
    }
    if (generation != _subtitleGeneration) return;
    _subtitles = subs;
    subtitlePath = subs == null ? null : path;
    _updateSubtitleLine(position);
    notifyListeners();
  }

  /// Uses the subtitle file at [path] for what plays, or none when null.
  Future<void> useSubtitleFile(String? path) async {
    final media = _subtitlesFor;
    if (media == null) return;
    if (path != null && path.startsWith(embeddedSubtitlePrefix)) {
      final track = _embeddedTrack(path);
      if (track == null) return;
      ++_subtitleGeneration;
      if (!subtitlesOn) await setSubtitlesOn(true);
      await _useEmbedded(track);
      await _saveSubtitleChoice(media);
      return;
    }
    // A file, or none: the video's own track goes off.
    if (_embeddedActive) {
      unawaited(_mkPlayer?.setSubtitleTrack(SubtitleTrack.no()));
      subtitleLine.value = null;
    }
    if (path != null && !subtitleOptions.contains(path)) {
      subtitleOptions = [...subtitleOptions, path];
    }
    if (path != null && !subtitlesOn) await setSubtitlesOn(true);
    await _readSubtitles(path, ++_subtitleGeneration);
    await _saveSubtitleChoice(media);
  }

  Future<void> setSubtitlesOn(bool on) async {
    subtitlesOn = on;
    await prefs.setBool(_subtitlesOnPrefsKey, on);
    _updateSubtitleLine(position);
    if (_embeddedActive) {
      _showEmbeddedLine(_mkPlayer?.state.subtitle ?? const []);
    }
    notifyListeners();
  }

  /// Shows the subtitles [delay] later (negative: earlier), for subtitles
  /// made for another release of the film.
  Future<void> setSubtitleDelay(Duration delay) async {
    subtitleDelay = delay;
    _updateSubtitleLine(position);
    _applyEmbeddedDelay();
    notifyListeners();
    final media = _subtitlesFor;
    if (media != null) await _saveSubtitleChoice(media);
  }

  // --- Speed, sleep timer, resuming ----------------------------------------

  Future<void> setSpeed(double value) async {
    speed = value;
    await prefs.setDouble(_speedPrefsKey, value);
    _applySpeed();
    notifyListeners();
  }

  /// A room's stream plays at the room's pace, or it would drift from it.
  double get _effectiveSpeed => _atRoomPace ? 1.0 : speed;

  void _applySpeed() {
    final rate = _effectiveSpeed;
    _runOnMainThread(() {
      _audio?.setSpeed(rate);
      _mkPlayer?.setRate(rate);
      _audioMkPlayer?.setRate(rate);
      _androidController?.setPlaybackSpeed(rate);
    });
  }

  /// Pauses playback after [after], or turns the timer off when null.
  void setSleepTimer(Duration? after) {
    _sleepTimer?.cancel();
    _sleepTimer = null;
    sleepAt = null;
    sleepAtTrackEnd = false;
    if (after != null) {
      sleepAt = DateTime.now().add(after);
      _sleepTimer = Timer(after, () {
        _sleepTimer = null;
        sleepAt = null;
        if (isPlaying) unawaited(togglePlay());
        notifyListeners();
      });
    }
    notifyListeners();
  }

  /// Stops at the end of the track playing instead of going on.
  void setSleepAtTrackEnd() {
    setSleepTimer(null);
    sleepAtTrackEnd = true;
    notifyListeners();
  }

  void _loadResumePositions() {
    final raw = prefs.getString(_resumePrefsKey);
    if (raw == null) return;
    try {
      final json = jsonDecode(raw) as Map<String, dynamic>;
      _resumeMs
        ..clear()
        ..addAll(json.map((k, v) => MapEntry(k, v as int)));
    } catch (_) {}
  }

  /// Opens a long file where it was left, and remembers where that is.
  void _rememberPosition(Duration pos) {
    final item = nowPlayingItem;
    final total = duration;
    if (item == null || _atRoomPace) return;
    if (total == null || total < resumeMinDuration) return;
    final path = item.path;
    final now = DateTime.now();
    if (_resumeCheckPath == path) {
      _resumeCheckPath = null;
      final saved = _resumeMs[path];
      if (saved != null &&
          _activeLoop == null &&
          pos < const Duration(seconds: 5)) {
        final at = Duration(milliseconds: saved);
        _resumeSeekAt = now;
        Future.microtask(() => seek(at));
        // Said once per file and session: a file reopened by a reload, or
        // coming back from the background, found its place again and said
        // so every time (issue #45, fix 1).
        if (!_resumed.isClosed && _resumeAnnounced.add(path)) {
          _resumed.add(at);
        }
        return;
      }
    }
    // Positions from before the seek to where it was left come in a moment
    // longer: they must not count as starting over.
    if (now.difference(_resumeSeekAt) < const Duration(seconds: 2)) return;
    // Near the start or the end there is nothing to come back to.
    if (pos < const Duration(seconds: 30) ||
        total - pos < const Duration(seconds: 30)) {
      if (_resumeMs.remove(path) != null) _saveResumePositions();
      return;
    }
    if (now.difference(_resumeSavedAt) < const Duration(seconds: 10)) return;
    _resumeSavedAt = now;
    _resumeMs.remove(path);
    _resumeMs[path] = pos.inMilliseconds;
    while (_resumeMs.length > 200) {
      _resumeMs.remove(_resumeMs.keys.first);
    }
    _saveResumePositions();
  }

  void _saveResumePositions() {
    unawaited(prefs.setString(_resumePrefsKey, jsonEncode(_resumeMs)));
  }

  // --- Looped parts --------------------------------------------------------

  LoopSettings loopSettingsFor(String path) => _loops.settingsFor(path);

  Future<void> setLoopSettings(String path, LoopSettings settings) async {
    await _loops.save(path, settings);
    notifyListeners();
  }

  /// Where a part being marked on the seek bar starts, until its end is
  /// marked.
  Duration? loopPendingStart;

  void setLoopPendingStart(Duration? start) {
    loopPendingStart = start;
    notifyListeners();
  }

  /// Adds a part to the file's looped parts and starts looping them. Parts
  /// that overlap are joined, and the part is kept within the file.
  Future<void> addLoopSection(String path, Duration start, Duration end) {
    final current = _loops.settingsFor(path);
    final sections = LoopSectionStore.normalized(
      [...current.sections, LoopSection(start, end)],
      duration: duration,
    );
    return setLoopSettings(path, LoopSettings(on: true, sections: sections));
  }

  Future<void> toggleLoop(String path) {
    final settings = _loops.settingsFor(path);
    return setLoopSettings(
        path, LoopSettings(on: !settings.on, sections: settings.sections));
  }

  /// The current track's parts while they loop.
  LoopSettings? get _activeLoop {
    if (loopEditing || _atRoomPace) return null;
    final item = nowPlayingItem;
    if (item == null) return null;
    final settings = _loops.settingsFor(item.path);
    return settings.looping ? settings : null;
  }

  void _stayInLoopSections(Duration pos) {
    final loop = _activeLoop;
    if (loop == null || _isSeeking) return;
    // A seek takes a moment to show in the position: don't seek again for
    // the positions from before it.
    final last = _loopSeekAt;
    if (last != null &&
        DateTime.now().difference(last) < const Duration(milliseconds: 800)) {
      return;
    }
    final target = LoopSectionStore.target(pos, loop.sections);
    if (target == null) return;
    _loopSeekAt = DateTime.now();
    // Not from inside the player's own callback.
    Future.microtask(() => seek(target));
  }

  int mediaIndexForPath(String path) =>
      library.indexWhere((item) => item.path == path);

  bool isPlayingPath(String path) =>
      currentItem?.path == path && isActuallyPlaying;

  Widget? thumbnailForItem(MediaItem item,
      {required int size, bool expand = false}) {
    final data = item.thumbnailData;
    if (data == null) return null;
    if (expand) {
      // Decode hint: height only. A paired cacheWidth/cacheHeight forces the
      // decoder to scale to exactly that aspect without preserving the
      // source's own aspect (the codec distorts to fit), so the old 512x512
      // square hint pre-stretched 16:9 artwork before BoxFit.cover ever ran —
      // the stretched now-playing hero art.
      return Image.memory(
        data,
        cacheHeight: 512,
        filterQuality: FilterQuality.low,
        fit: BoxFit.cover,
      );
    }
    // 16:9 instead of square, same width as before, height derived from it.
    final width = size.toDouble();
    final height = width * 9 / 16;
    return Image.memory(
      data,
      width: width,
      height: height,
      // Height-only decode hint — see the expand branch above.
      cacheHeight: (height * 2).round(),
      filterQuality: FilterQuality.low,
      fit: BoxFit.cover,
    );
  }

  VideoController? get videoController => _mkController;
  VideoPlayerController? get androidVideoController => _androidController;
  int get folderItemCount => _folderItemCount;
  List<int> get queueSnapshot => List<int>.unmodifiable(
      manualQueue.where((index) => index >= 0 && index < library.length));
  List<int> get playHistorySnapshot => List<int>.unmodifiable(
      _playHistory.where((index) => index >= 0 && index < library.length));

  List<MapEntry<int, MediaItem>> get audioEntries => library
      .asMap()
      .entries
      .where((e) => e.key < _folderItemCount && e.value.type == MediaType.audio)
      .toList();

  List<MapEntry<int, MediaItem>> get videoEntries => library
      .asMap()
      .entries
      .where((e) => e.key < _folderItemCount && e.value.type == MediaType.video)
      .toList();

  List<MapEntry<int, MediaItem>> get favouriteEntries => library
      .asMap()
      .entries
      .where((e) => _favourites.contains(e.value.path))
      .toList();

  bool isFavourite(String path) => _favourites.contains(path);
  bool isDisliked(String path) => _disliked.contains(path);

  // --- Favourites -----------------------------------------------------------

  void toggleFavourite(String path) {
    if (_favourites.contains(path)) {
      _favourites.remove(path);
      _favouriteCache.remove(path);
    } else {
      _favourites.add(path);
      final idx = library.indexWhere((item) => item.path == path);
      if (idx >= 0) _favouriteCache[path] = library[idx];
      // Prompt for review after a positive favourite action.
      unawaited(ReviewService.maybePromptReview());
    }
    prefs.setStringList('player_favourites', _favourites.toList());
    _saveFavouriteCache();
    notifyListeners();
  }

  String _favouriteDedupKey(String rawPath) {
    final value = rawPath.trim();
    if (value.startsWith('http://') || value.startsWith('https://')) {
      return 'url:${value.toLowerCase()}';
    }
    if (value.startsWith('content://')) {
      return 'id:${value.toLowerCase()}';
    }
    final normalised = Platform.isWindows ? value.toLowerCase() : value;
    return 'path:$normalised';
  }

  bool _isValidFavouritePath(String rawPath) {
    final value = rawPath.trim();
    if (value.isEmpty) return false;
    if (value.startsWith('http://') ||
        value.startsWith('https://') ||
        value.startsWith('content://')) {
      return true;
    }
    return File(value).existsSync();
  }

  int _cleanupFavouriteData({bool persist = true}) {
    final deduped = <String>{};
    final cleaned = <String>{};

    for (final raw in _favourites) {
      if (!_isValidFavouritePath(raw)) continue;
      final key = _favouriteDedupKey(raw);
      if (deduped.add(key)) cleaned.add(raw.trim());
    }

    final before = _favourites.length;
    _favourites = cleaned;

    final nextCache = <String, MediaItem>{};
    final cacheSeen = <String>{};
    _favouriteCache.forEach((path, item) {
      if (!_favourites.contains(path)) return;
      final key = _favouriteDedupKey(path);
      if (!cacheSeen.add(key)) return;
      nextCache[path] = item;
    });
    _favouriteCache = nextCache;

    if (persist) {
      prefs.setStringList('player_favourites', _favourites.toList()..sort());
      _saveFavouriteCache();
    }

    return before - _favourites.length;
  }

  void toggleDislike(String path) {
    if (_disliked.contains(path)) {
      _disliked.remove(path);
    } else {
      _disliked.add(path);
    }
    prefs.setStringList('player_disliked', _disliked.toList());
    notifyListeners();
  }

  /// Deletes a library file from disk and from everything that remembers it.
  ///
  /// On phones the library comes from a folder the user picked, whose paths
  /// are `content://` links; those used to be refused outright, so Delete
  /// never worked there (issue #45, fix 12).
  Future<DeleteOutcome> deleteMediaItem(String path,
      {MediaDeleteService? deleter}) async {
    final index = library.indexWhere((item) => item.path == path);
    if (index < 0) return DeleteOutcome.failed;

    // Windows will not delete a file that is open: playback lets go of it
    // first. Elsewhere a playing file can be deleted, and stopping first
    // would leave the song stopped when Android's "Allow deleting?" is
    // answered with no.
    final wasCurrent = index == currentIndex;
    final mustRelease = wasCurrent && !kIsWeb && Platform.isWindows;
    if (mustRelease) await _stopPlaybackBestEffort();

    final outcome = await (deleter ?? MediaDeleteService()).delete(path);
    if (!outcome.removed) {
      debugPrint('deleteMediaItem: $outcome for $path');
      // It is still there: carry on with it.
      if (mustRelease) unawaited(select(index));
      return outcome;
    }

    _favourites.remove(path);
    _favouriteCache.remove(path);
    _disliked.remove(path);
    _playStats.remove(path);
    unawaited(
        _loops.save(path, const LoopSettings(on: false, sections: [])));
    unawaited(prefs.setStringList('player_favourites', _favourites.toList()));
    unawaited(prefs.setStringList('player_disliked', _disliked.toList()));
    _savePlayStats();
    _saveFavouriteCache();

    library.removeAt(index);
    _rebaseStateAfterRemoval(index);

    if (library.isEmpty) {
      await _stopPlaybackBestEffort();
      currentIndex = 0;
      position = Duration.zero;
      duration = null;
      _folderItemCount = 0;
      notifyListeners();
      return outcome;
    }

    if (wasCurrent) {
      currentIndex = index.clamp(0, library.length - 1);
      await select(currentIndex);
    } else {
      notifyListeners();
    }
    return outcome;
  }

  void _rebaseStateAfterRemoval(int removedIndex) {
    manualQueue.removeWhere((value) => value == removedIndex);
    _manualQueueBase.removeWhere((value) => value == removedIndex);

    for (var i = 0; i < manualQueue.length; i++) {
      if (manualQueue[i] > removedIndex) manualQueue[i]--;
    }
    for (var i = 0; i < _manualQueueBase.length; i++) {
      if (_manualQueueBase[i] > removedIndex) _manualQueueBase[i]--;
    }

    if (currentIndex > removedIndex) {
      currentIndex--;
    }

    if (_folderItemCount > removedIndex) {
      _folderItemCount--;
    } else {
      _folderItemCount = min(_folderItemCount, library.length);
    }

    for (var i = _playHistory.length - 1; i >= 0; i--) {
      final value = _playHistory[i];
      if (value == removedIndex) {
        _playHistory.removeAt(i);
      } else if (value > removedIndex) {
        _playHistory[i] = value - 1;
      }
    }
    for (var i = _recentlyPlayed.length - 1; i >= 0; i--) {
      final value = _recentlyPlayed[i];
      if (value == removedIndex) {
        _recentlyPlayed.removeAt(i);
      } else if (value > removedIndex) {
        _recentlyPlayed[i] = value - 1;
      }
    }
    if (_playHistory.isEmpty) {
      _historyCursor = -1;
    } else {
      _historyCursor = _historyCursor.clamp(0, _playHistory.length - 1);
    }
  }

  Future<void> _stopPlaybackBestEffort() async {
    _loadGeneration++;
    _videoCompletionFired = false;
    _videoReady = false;
    try {
      await _safeStopAudio();
    } catch (_) {}
    try {
      await _audioMkPlayer?.stop();
    } catch (_) {}
    try {
      await _mkPlayer?.stop();
    } catch (_) {}
    try {
      await _disposeAndroidController();
    } catch (_) {}
  }

  Future<void> _safeStopAudio() async {
    if (_audio == null) return;
    if (!kIsWeb && Platform.isWindows) {
      try {
        await _audio!.pause();
      } catch (_) {}
      try {
        await _audio!.seek(Duration.zero);
      } catch (_) {}
      return;
    }
    try {
      await _audio!.stop();
    } catch (_) {}
  }

  void _saveFavouriteCache() {
    _cleanupFavouriteData(persist: false);
    final list = <String>[];
    for (final path in _favourites) {
      final item = _favouriteCache[path];
      if (item != null) {
        list.add('${item.path}\t${item.type == MediaType.video ? 'v' : 'a'}'
            '\t${item.title ?? ''}\t${item.resolvedArtist}\t${item.genre ?? ''}'
            '\t${item.modifiedAt?.toIso8601String() ?? ''}');
        if (item.thumbnailData != null) {
          _saveThumbToCache(path, item.thumbnailData!);
        }
      }
    }
    prefs.setStringList('player_favourites_cache', list);
  }

  _PlaybackStats _statsForPath(String path) =>
      _playStats[path] ?? const _PlaybackStats();

  void _applyStatsToItem(MediaItem item) {
    final stats = _playStats[item.path];
    if (stats == null) return;
    item.playCount = stats.playCount;
    item.totalPlayedDuration = stats.totalPlayedDuration;
    item.lastPlayedAt = stats.lastPlayedAt;
  }

  void _applyStatsToLibrary() {
    for (final item in library) {
      _applyStatsToItem(item);
    }
    for (final item in _favouriteCache.values) {
      _applyStatsToItem(item);
    }
  }

  void _savePlayStats() {
    final jsonMap = <String, dynamic>{};
    for (final entry in _playStats.entries) {
      jsonMap[entry.key] = entry.value.toJson();
    }
    unawaited(prefs.setString(_playStatsPrefsKey, jsonEncode(jsonMap)));
  }

  void _loadPlayStatsFromPrefs() {
    _playStats.clear();
    final raw = prefs.getString(_playStatsPrefsKey);
    if (raw == null || raw.trim().isEmpty) return;
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! Map<String, dynamic>) return;
      decoded.forEach((path, value) {
        if (value is Map<String, dynamic>) {
          _playStats[path] = _PlaybackStats.fromJson(value);
        } else if (value is Map) {
          _playStats[path] =
              _PlaybackStats.fromJson(Map<String, dynamic>.from(value));
        }
      });
    } catch (e) {
      debugPrint('Failed to load play stats: $e');
    }
  }

  void _recordPlayStart(MediaItem item) {
    final current = _statsForPath(item.path);
    _playStats[item.path] = current.copyWith(
      playCount: current.playCount + 1,
      lastPlayedAt: DateTime.now(),
    );
    // A fresh play starts a fresh time window; without this, the old track's
    // position was re-added on every commit.
    _statsCommittedPosition = Duration.zero;
    _applyStatsToItem(item);
    final idx = library.indexWhere((e) => e.path == item.path);
    if (idx >= 0) _applyStatsToItem(library[idx]);
    _savePlayStats();
    notifyListeners();
  }

  /// Adds only the time listened since the previous commit (a delta), so the
  /// lifecycle / select / completion / periodic commits can never double count.
  void _commitCurrentPlayStats() {
    if (_roomStream != null) {
      // Time spent on a room's stream belongs to no library item.
      _statsCommittedPosition = position;
      return;
    }
    final item = currentItem;
    if (item == null) return;
    final played = position;
    final delta = played - _statsCommittedPosition;
    if (delta <= Duration.zero) {
      // Seeked backwards or position was reset: just re-baseline.
      _statsCommittedPosition = played < Duration.zero ? Duration.zero : played;
      return;
    }
    _statsCommittedPosition = played;
    // A single commit can never legitimately exceed the track length (seeking
    // forward is not "time played").
    final cap = duration;
    final counted =
        (cap != null && cap > Duration.zero && delta > cap) ? cap : delta;
    final current = _statsForPath(item.path);
    _playStats[item.path] = current.copyWith(
      totalPlayedDuration: current.totalPlayedDuration + counted,
      lastPlayedAt: DateTime.now(),
    );
    _applyStatsToItem(item);
    final idx =
        library.indexWhere((libraryItem) => libraryItem.path == item.path);
    if (idx >= 0) {
      _applyStatsToItem(library[idx]);
    }
    _savePlayStats();
    notifyListeners();
  }

  // --- Thumb disk cache -----------------------------------------------------

  Future<Directory> _getThumbCacheDir() async {
    if (_thumbCacheDir != null) return _thumbCacheDir!;
    final appDir = await getApplicationSupportDirectory();
    _thumbCacheDir =
        Directory('${appDir.path}${Platform.pathSeparator}thumb_cache');
    if (!_thumbCacheDir!.existsSync()) {
      _thumbCacheDir!.createSync(recursive: true);
    }
    return _thumbCacheDir!;
  }

  String _thumbCacheKey(String path) =>
      path.hashCode.toUnsigned(32).toRadixString(16).padLeft(8, '0');

  Future<void> _saveThumbToCache(String itemPath, Uint8List data) async {
    try {
      final dir = await _getThumbCacheDir();
      final file = File(
          '${dir.path}${Platform.pathSeparator}${_thumbCacheKey(itemPath)}.png');
      await file.writeAsBytes(data);
    } catch (_) {}
  }

  Future<Uint8List?> _loadThumbFromCache(String itemPath) async {
    try {
      final dir = await _getThumbCacheDir();
      final file = File(
          '${dir.path}${Platform.pathSeparator}${_thumbCacheKey(itemPath)}.png');
      if (await file.exists()) return await file.readAsBytes();
    } catch (_) {}
    return null;
  }

  // --- Library loading ------------------------------------------------------

  Future<void> setLibrary(List<MediaItem> items) async {
    final version = ++_loadVersion;
    isLoading = false;
    _folderItemCount = 0;
    _thumbInFlight.clear();
    _playHistory.clear();
    _recentlyPlayed.clear();
    _historyCursor = -1;
    _modifiedAtCache.clear();

    // A file opened from outside the app keeps playing: the player loads
    // the remembered folder when it first opens, which is right after an
    // opened file sends the app to the player.
    final keepPlaying = _roomStream?.openedFile ?? false;
    if (!keepPlaying) {
      if (_audio != null) {
        try {
          await _safeStopAudio();
        } catch (_) {}
      }
      if (_audioMkPlayer != null) {
        try {
          await _audioMkPlayer!.stop();
        } catch (_) {}
      }
      if (_useMediaKit && _mkPlayer != null) {
        try {
          await _mkPlayer!.stop();
        } catch (_) {}
      }
      await _disposeAndroidController();
    }

    final hydratedItems = await _hydrateModifiedAt(items);
    if (_loadVersion != version) return;

    // Covers already found stay with their songs, and the rest may be
    // looked for again. A reload (the folder changed: a download landing in
    // it) brought every song back without its cover, and none was looked
    // for again that session, so the library stayed grey.
    final covers = <String, Uint8List>{
      for (final item in library)
        if (item.thumbnailData != null) item.path: item.thumbnailData!,
    };
    _thumbTried.removeWhere((path, _) => !covers.containsKey(path));
    library = [
      for (final item in hydratedItems)
        item.thumbnailData == null && covers.containsKey(item.path)
            ? item.copyWith(thumbnailData: covers[item.path])
            : item,
    ];
    _applyStatsToLibrary();
    currentIndex = 0;
    if (!keepPlaying) {
      position = Duration.zero;
      duration = null;
    }
    notifyListeners();

    // Fast pass: title + artist only, no images, batched.
    // Keep the initial work intentionally small on mobile/Android so large
    // folders can open without exhausting memory or blocking the UI.
    final initialMetadataLimit = Platform.isAndroid ? 0 : 120;
    const batchSize = 12;
    final metadataLimit = library.length < initialMetadataLimit
        ? library.length
        : initialMetadataLimit;
    for (int start = 0; start < metadataLimit; start += batchSize) {
      if (_loadVersion != version) return;
      final end = (start + batchSize).clamp(0, metadataLimit);
      await Future.wait(
        List.generate(end - start,
            (j) => _enrichMetadataFast(start + j, library, version)),
      );
      if (_loadVersion != version) return;
      notifyListeners();
    }

    _folderItemCount = library.length;

    _cleanupFavouriteData(persist: false);

    // Append cached favourites not in this folder.
    final folderPaths = library.map((e) => e.path).toSet();
    final appendedFavouriteKeys = <String>{};
    for (final path in _favourites) {
      final key = _favouriteDedupKey(path);
      if (!folderPaths.contains(path) &&
          appendedFavouriteKeys.add(key) &&
          _favouriteCache.containsKey(path)) {
        library.add(_favouriteCache[path]!);
      }
    }
    for (int i = 0; i < _folderItemCount; i++) {
      if (_favourites.contains(library[i].path)) {
        _favouriteCache[library[i].path] = library[i];
      }
    }
    _applyStatsToLibrary();
    _saveFavouriteCache();

    currentIndex = 0;
    isLoading = false;
    if (library.isNotEmpty) {
      _recordHistorySelection(currentIndex, fromHistory: false);
    }
    notifyListeners();

    // BUG 2 FIX: Avoid bulk thumbnail generation on Windows (crashes). Instead,
    // load thumbnails lazily on demand when the item becomes visible.
    // For other platforms, perform a limited background scan so UI feels
    // responsive without exhausting resources.
    if (!Platform.isWindows && !Platform.isAndroid) {
      unawaited(_loadThumbnailsSequentially(version, maxItems: 30));
    }
    // An opened file that is in this library is that library song now.
    if (keepPlaying) adoptOpenedFile();
    // Ensure the current playing item has a thumbnail request pending.
    unawaited(requestThumbnailForIndex(currentIndex));
    _startDirectoryWatcher(items);
    unawaited(_enrichArtistsInBackground(version));
  }

  Future<void> _enrichArtistsInBackground(int version) async {
    if (_artistEnrichmentRunning) return;
    _artistEnrichmentRunning = true;
    try {
      final upperBound = _folderItemCount.clamp(0, library.length);
      for (var i = 0; i < upperBound; i++) {
        if (_disposed || _loadVersion != version) return;
        final item = library[i];
        if (item.type != MediaType.audio) continue;
        if ((item.artist?.trim().isNotEmpty ?? false)) {
          _artistCache[item.path] = item.artist!.trim();
          continue;
        }
        if (_artistCache.containsKey(item.path)) {
          final cached = _artistCache[item.path]!.trim();
          if (cached.isEmpty) continue;
          library[i] = library[i].copyWith(artist: cached);
          _replaceLibraryItem(library[i]);
          continue;
        }
        if (_artistLookupInFlight.contains(item.path)) continue;

        _artistLookupInFlight.add(item.path);
        try {
          final resolvedPath = await _resolveLocalPath(item.path);
          if (resolvedPath.trim().isEmpty ||
              resolvedPath.startsWith('content://')) {
            continue;
          }
          final file = File(resolvedPath);
          if (!await file.exists()) continue;

          final metadata = await _readLocalTag(resolvedPath);
          if (metadata == null) continue;
          final localArtist = resolveArtist(metadata, resolvedPath);
          if (localArtist.isNotEmpty) {
            _artistCache[item.path] = localArtist;
            library[i] = library[i].copyWith(artist: localArtist);
            _replaceLibraryItem(library[i]);
            continue;
          }
          // No guessing online: it sent every untagged song's title to
          // MusicBrainz, took the first match for whatever the title was
          // ("song" got an artist), and wrote it into the file on Android.
          // Fix missing metadata still looks songs up, when asked to.
        } catch (e) {
          debugPrint('artist enrichment failed for ${item.path}: $e');
        } finally {
          _artistLookupInFlight.remove(item.path);
        }
      }
    } catch (e) {
      // Never let metadata enrichment take the app down — folder load must
      // always succeed on low-end hardware even if some files are unreadable.
      debugPrint('artist enrichment aborted: $e');
    } finally {
      _artistEnrichmentRunning = false;
    }
  }

  /// BUG 2 FIX: Single sequential thumbnail loop with throttled notify.
  /// Replaces the two simultaneous background loops that each called
  /// notifyListeners() per item.
  Future<void> _loadThumbnailsSequentially(int version,
      {int maxItems = 50}) async {
    int pendingNotify = 0;
    int loaded = 0;

    for (int i = 0; i < library.length; i++) {
      if (_loadVersion != version || _disposed) return;
      if (loaded >= maxItems) return;
      if (library[i].thumbnailData != null) continue;
      loaded++;

      final item = library[i];
      final path = item.path;

      if (!path.startsWith('content://')) {
        try {
          if (!await File(path).exists()) continue;
        } catch (_) {
          continue;
        }
      }

      Uint8List? thumb;
      Duration? dur;

      // Check disk cache first.
      thumb = await _loadThumbFromCache(path);

      // The tag reader is for songs: it reads synchronously, and a
      // video of several GB (a torrent's film in the library folder) held
      // the app up with it.
      if (thumb == null && item.type == MediaType.audio) {
        try {
          final metaPath = await _resolveLocalPath(path);
          final tag = readMetadata(File(metaPath), getImage: true);
          if (_loadVersion != version) return;
          dur = tag.duration;
          for (final pic in tag.pictures) {
            if (pic.bytes.isEmpty) continue;
            thumb =
                await _transcodeToSafePng(pic.bytes, mimeType: pic.mimetype);
            if (thumb != null) break;
          }
        } catch (_) {}

        if (thumb == null && item.type == MediaType.video) {
          thumb = await _generateVideoThumbnail(path);
        }

        if (thumb != null) {
          try {
            await _saveThumbToCache(path, thumb);
          } catch (_) {}
        }
      }

      if (_loadVersion != version) return;
      if (i < library.length && library[i].path == path) {
        if (thumb != null || dur != null) {
          library[i] = library[i].copyWith(
            thumbnailData: thumb ?? library[i].thumbnailData,
            duration: dur,
          );
          if (_favourites.contains(path)) _favouriteCache[path] = library[i];
          pendingNotify++;
          // BUG 2 FIX: batch notifies - only fire every 5 items or end of list,
          // reducing rebuilds from O(n) to O(n/5).
          if (pendingNotify >= 5 || i == library.length - 1) {
            pendingNotify = 0;
            notifyListeners();
            // Yield to keep UI responsive between batches.
            await Future.delayed(const Duration(milliseconds: 16));
          }
        }
      }
    }
  }

  /// BUG 2 FIX: on-demand thumbnail for a single index, deduplicated.
  Future<void> requestThumbnailForIndex(int index) async {
    if (_disposed) return;
    if (index < 0 || index >= library.length) return;
    if (library[index].thumbnailData != null) return;
    // BUG 2 FIX: skip if already in-flight.
    if (_thumbInFlight.contains(index)) return;
    if (!await _shouldLookForThumbnail(library[index].path)) return;
    if (_disposed || index >= library.length) return;
    _thumbInFlight.add(index);

    try {
      final item = library[index];
      final path = item.path;
      Uint8List? thumb;
      Duration? dur;

      thumb = await _loadThumbFromCache(path);

      if (thumb == null) {
        if (item.type == MediaType.audio) {
          try {
            final metaPath = await _resolveLocalPath(path);
            final tag = readMetadata(File(metaPath), getImage: true);
            dur = tag.duration;
            for (final pic in tag.pictures) {
              if (pic.bytes.isEmpty) continue;
              thumb = await _transcodeToSafePng(pic.bytes,
                  mimeType: pic.mimetype);
              if (thumb != null) break;
            }
          } catch (_) {}
        } else {
          // This sat inside the song branch above, so a video in the
          // library never got its thumbnail.
          thumb = await _generateVideoThumbnailSafe(path);
        }

        if (thumb != null) {
          try {
            await _saveThumbToCache(path, thumb);
          } catch (_) {}
        }
      }

      if (_disposed) return;
      if (index < library.length && library[index].path == path) {
        // Only a real change is worth a rebuild (see _thumbTried).
        final newDuration = dur != null && dur != library[index].duration;
        if (thumb != null || newDuration) {
          library[index] = library[index].copyWith(
            thumbnailData: thumb ?? library[index].thumbnailData,
            duration: dur,
          );
          if (_favourites.contains(path)) {
            _favouriteCache[path] = library[index];
          }
          if (index == currentIndex) {
            _updateMediaNotification(library[index]);
          }
          notifyListeners();
        }
      }
    } finally {
      _thumbInFlight.remove(index);
    }
  }

  /// Whether to look for [path]'s thumbnail now: not again for a file that
  /// was looked at and has not changed since, and at most every 30 seconds
  /// for one that is still growing (a download in progress).
  Future<bool> _shouldLookForThumbnail(String path) async {
    final tried = _thumbTried[path];
    final now = DateTime.now();
    // Cards ask on every build: answer those without touching the disk.
    if (tried != null && now.difference(tried.at).inSeconds < 30) return false;
    var size = -1;
    if (!path.startsWith('content://') && !path.startsWith('http')) {
      try {
        size = await File(path).length();
      } catch (_) {}
    }
    _thumbTried[path] = (size: size, at: now);
    return tried == null || tried.size != size;
  }

  Future<void> _enrichMetadataFast(
      int i, List<MediaItem> lib, int version) async {
    if (_loadVersion != version || i >= lib.length) return;
    final item = lib[i];
    try {
      final metaPath = await _resolveLocalPath(item.path);
      final tag = await _readLocalTag(metaPath);
      if (tag == null) return;
      if (_loadVersion != version) return;
      final modifiedAt = item.modifiedAt ?? await _modifiedAtForPath(item.path);
      if (kDebugMode) {
        debugPrint('Player: resolveArtist for ${p.basename(item.path)} '
            'tag.artist=${tag.artist} tag.albumArtist=${tag.albumArtist}');
      }
      final resolvedArtist =
          resolveArtist(tag, item.path, fallbackArtist: item.artist);
      lib[i] = item.copyWith(
        title: tag.title?.trim().isNotEmpty == true
            ? tag.title!.trim()
            : item.title,
        artist: resolvedArtist.isNotEmpty ? resolvedArtist : item.artist,
        genre: _extractGenre(tag) ?? item.genre,
        modifiedAt: modifiedAt,
        trackGainDb: _extractReplayGainTrackGain(tag) ?? item.trackGainDb,
      );
      if (i == currentIndex) {
        _updateMediaNotification(lib[i]);
      }
    } catch (_) {}
  }

  // --- Playback selection ---------------------------------------------------

  /// BUG 1 FIX: select() captures the target index into a local variable and
  /// passes it directly to _loadCurrent(). The generation counter ensures that
  /// if select() is called again before _loadCurrent() finishes, the earlier
  /// load aborts gracefully instead of landing on the wrong track.
  Future<void> select(int index) async {
    await _selectInternal(index, fromHistory: false);
  }

  Future<void> _selectInternal(int index, {required bool fromHistory}) async {
    if (index < 0 || index >= library.length) return;
    _commitCurrentPlayStats();
    _roomStream = null;
    _recordHistorySelection(index, fromHistory: fromHistory);
    // Capture NOW before any async gap.
    final targetIndex = index;
    final generation = ++_loadGeneration;
    currentIndex = targetIndex;
    notifyListeners();
    await _loadCurrent(targetIndex, generation);
  }

  void _recordHistorySelection(int index, {required bool fromHistory}) {
    if (!fromHistory) {
      if (_historyCursor < _playHistory.length - 1) {
        _playHistory.removeRange(_historyCursor + 1, _playHistory.length);
      }
      if (_playHistory.isEmpty || _playHistory.last != index) {
        _playHistory.add(index);
        if (_playHistory.length > _maxHistoryEntries) {
          _playHistory.removeAt(0);
        }
      }
      _historyCursor = _playHistory.length - 1;
      _pushRecentPlay(index);
      return;
    }

    final existing = _playHistory.lastIndexOf(index);
    if (existing >= 0) {
      _historyCursor = existing;
    }
  }

  void _pushRecentPlay(int index) {
    _recentlyPlayed.remove(index);
    _recentlyPlayed.add(index);
    while (_recentlyPlayed.length > _maxRecentShuffleEntries) {
      _recentlyPlayed.removeAt(0);
    }
  }

  Future<void> _loadCurrent(int targetIndex, int generation) async {
    _loadingSelectionGeneration = generation;
    await _selectionLock.acquire();
    try {
      await _mkPlayersReady;
      await _loadCurrentExclusive(targetIndex, generation);
    } finally {
      _selectionLock.release();
      if (_loadingSelectionGeneration == generation) {
        _loadingSelectionGeneration = null;
      }
    }
  }

  Future<void> _loadCurrentExclusive(int targetIndex, int generation) async {
    if (_disposed) return;
    if (targetIndex < 0 || targetIndex >= library.length) return;

    // Reset any in-flight slider interaction when switching tracks to avoid
    // stale debounce seeks leaking into the newly selected item.
    _resetSeekInteractionState();

    // BUG 1 FIX: abort if a newer select() has been called.
    if (generation != _loadGeneration) {
      debugPrint(
          '_loadCurrent: stale generation $generation (current: $_loadGeneration), aborting');
      return;
    }

    // Snapshot the item at load time - don't rely on currentItem getter.
    final item = library[targetIndex];
    _resumeCheckPath = item.path;
    unawaited(_loadSubtitlesFor(item.path));

    _videoCompletionFired = false;
    _videoReady = false;
    notifyListeners();

    // Measure loudness first (cached after the first play) so the very first
    // seconds already play at the leveled volume.
    await _ensureLoudness(item, wait: true);
    if (_disposed || generation != _loadGeneration) return;

    try {
      if (item.type == MediaType.audio) {
        // Stop video.
        if (_useMediaKit && _mkPlayer != null) {
          try {
            await _mkPlayer!.stop();
          } catch (_) {}
        }
        await _disposeAndroidController();
        // BUG 1 FIX: check generation again after every await.
        if (generation != _loadGeneration) return;

        try {
          if (_audio != null) {
            final localPath = await _resolveLocalPath(item.path);
            if (localPath.startsWith('http') ||
                localPath.startsWith('content://')) {
              await _audio!.setUrl(localPath);
            } else {
              await _audio!.setFilePath(localPath);
            }
            if (generation != _loadGeneration) return;
            await _audio!.setVolume(_audioPlayerVolume);
            if (_disposed || generation != _loadGeneration) return;
            duration = _audio!.duration;
            position = Duration.zero;
            if (generation != _loadGeneration) return;
            _playJustAudio();
            _recordPlayStart(item);
            _updateMediaNotification(item);
          } else if (_useMediaKit) {
            final player = _audioMkPlayer ?? _mkPlayer;
            if (player != null) {
              await _audioLock.acquire();
              try {
                if (_disposed || generation != _loadGeneration) return;
                await _openMediaWithFallback(player, item.path, play: false);
                if (_disposed || generation != _loadGeneration) return;
                await player.setVolume(_mkVolume);
                await player.play();
                // attempt to read duration; may be zero until stream updates
                try {
                  duration = await player.stream.duration
                      .firstWhere((d) => d.inMilliseconds > 0)
                      .timeout(const Duration(seconds: 1),
                          onTimeout: () => Duration.zero);
                } catch (_) {}
                position = Duration.zero;
                _recordPlayStart(item);
              } catch (e) {
                debugPrint('media_kit audio load error for ${item.path}: $e');
                await _handleMalformedMedia(item.path, e,
                    context: 'media_kit audio load');
              } finally {
                _audioLock.release();
              }
            } else {
              debugPrint(
                  'audio player unavailable on this platform for ${item.path}');
            }
          } else {
            debugPrint(
                'audio player unavailable on this platform for ${item.path}');
          }
        } catch (e) {
          debugPrint('audio load error for ${item.path}: $e');
          await _handleMalformedMedia(item.path, e, context: 'audio load');
        }
      } else {
        // Switching to video.
        // CRASH FIX: just_audio_windows crashes with "Operation aborted" when
        // stop() is called while its Media Foundation native thread is
        // mid-callback. pause() + setVolume(0) suspends playback safely
        // without tearing down the native pipeline.
        try {
          if (_audio != null) {
            await _audio!.pause();
            unawaited(_audio!.setVolume(0));
          }
          if (_audioMkPlayer != null) {
            try {
              await _audioMkPlayer!.pause();
              unawaited(_audioMkPlayer!.setVolume(0));
            } catch (_) {}
          }
        } catch (_) {}
        if (generation != _loadGeneration) return;

        if (_useMediaKit && _mkPlayer != null) {
          try {
            await _openMediaWithFallback(_mkPlayer!, item.path, play: false);
            if (generation != _loadGeneration) {
              try {
                await _mkPlayer!.stop();
              } catch (_) {}
              return;
            }
            await _mkPlayer!.setVolume(_mkVolume);
            await _mkPlayer!.play();
            _recordPlayStart(item);
          } catch (e) {
            debugPrint('media_kit video load error: $e');
            await _handleMalformedMedia(item.path, e,
                context: 'media_kit video load');
          }
        } else {
          final loaded = await _loadAndroidVideo(item.path, generation);
          if (loaded) {
            _recordPlayStart(item);
          }
        }
      }
    } catch (e, st) {
      debugPrint('PlayerState._loadCurrent failed: $e\n$st');
    } finally {
      if (generation == _loadGeneration) {
        notifyListeners();
        // Make sure we have a thumbnail for the now-playing item.
        unawaited(requestThumbnailForIndex(currentIndex));
      }
    }
  }

  Future<bool> _loadAndroidVideo(String path, int generation) async {
    try {
      await _disposeAndroidController();
      if (generation != _loadGeneration) return false;

      VideoPlayerController? ctrl;

      final strategies = <Future<VideoPlayerController?> Function()>[
        if (path.startsWith('content://'))
          () async {
            final c = VideoPlayerController.networkUrl(Uri.parse(path));
            await c.initialize();
            return c;
          },
        // A Watch Together guest streams the host's file over HTTP.
        if (path.startsWith('http://') || path.startsWith('https://'))
          () async {
            final c = VideoPlayerController.networkUrl(Uri.parse(path));
            await c.initialize();
            return c;
          },
        if (!path.startsWith('content://') &&
            !path.startsWith('http://') &&
            !path.startsWith('https://'))
          () async {
            final c = VideoPlayerController.file(File(path));
            await c.initialize();
            return c;
          },
        () async {
          final local = await _resolveLocalPath(path);
          if (local == path) return null;
          final c = VideoPlayerController.file(File(local));
          await c.initialize();
          return c;
        },
      ];

      for (final strategy in strategies) {
        if (generation != _loadGeneration) return false;
        try {
          ctrl = await strategy();
          if (ctrl != null) break;
        } catch (e) {
          debugPrint('android VP strategy failed: $e');
          try {
            await ctrl?.dispose();
          } catch (_) {}
          ctrl = null;
        }
      }

      if (ctrl == null || generation != _loadGeneration) {
        try {
          await ctrl?.dispose();
        } catch (_) {}
        return false;
      }

      _androidController = ctrl;
      if (_effectiveSpeed != 1.0) await ctrl.setPlaybackSpeed(_effectiveSpeed);
      duration = ctrl.value.duration;
      position = Duration.zero;
      _emitPositionUiState();
      await ctrl.setVolume(
          (volume * _videoVolumeBoost * _trackGainMultiplier).clamp(0.0, 1.0));
      await ctrl.play();
      _videoReady = true;

      void listener() {
        if (_androidController == null) return;
        final val = _androidController!.value;
        if (_activeType == MediaType.video) {
          _onPlaybackPositionUpdated(val.position);
          if (val.duration != Duration.zero) {
            duration = val.duration;
            _emitPositionUiState();
          }
        }
        if (!_videoCompletionFired &&
            val.duration != Duration.zero &&
            val.position >= val.duration &&
            !val.isPlaying) {
          _videoCompletionFired = true;
          _handleCompletion();
          _scheduleNotify();
        }
      }

      _androidListener = listener;
      ctrl.addListener(listener);
      return true;
    } catch (e, st) {
      debugPrint('Android video player failed: $e\n$st');
      await _handleMalformedMedia(path, e, context: 'android video load');
      return false;
    }
  }

  /// Videos are NOT converted to audio when the app leaves the foreground:
  /// they simply pause and keep their position. (The old video<->audio hand-off
  /// was the cause of videos restarting from 0:00 on return.)
  Future<void> onAppLifecycleChanged(AppLifecycleState state) async {
    if (_disposed) return;

    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.paused) {
      _commitCurrentPlayStats();
      // Desktop: losing window focus must not touch playback. Android:
      // `inactive` also fires for the notification shade / dialogs, so only
      // pause once the app is really hidden.
      final desktop = !kIsWeb &&
          (Platform.isWindows || Platform.isLinux || Platform.isMacOS);
      if (!desktop && state != AppLifecycleState.inactive) {
        await _pauseVideoForBackground();
      }
      return;
    }
    if (state == AppLifecycleState.resumed) {
      await _restoreVideoAfterBackground();
    }
  }

  Future<void> _pauseVideoForBackground() async {
    final item = currentItem;
    if (item == null || item.type != MediaType.video) return;
    // `inactive` fires repeatedly; don't overwrite the saved position with a
    // reset value once we've already paused.
    if (position > Duration.zero) {
      _backgroundVideoResumePosition = position;
    }
    try {
      if (_useMediaKit && _mkPlayer != null) {
        await _mkPlayer!.pause();
      } else {
        await _androidController?.pause();
      }
    } catch (_) {}
    notifyListeners();
  }

  /// Leaves the video paused at the position it had. Only if the underlying
  /// player lost its state while backgrounded do we reload and seek back.
  Future<void> _restoreVideoAfterBackground() async {
    final saved = _backgroundVideoResumePosition;
    _backgroundVideoResumePosition = null;
    final item = currentItem;
    if (item == null || item.type != MediaType.video || saved == null) return;
    if (saved <= Duration.zero) return;

    try {
      if (_useMediaKit && _mkPlayer != null) {
        final now = _mkPlayer!.state.position;
        if (saved - now > const Duration(seconds: 3)) {
          await _mkPlayer!.seek(saved);
        }
      } else {
        final ctrl = _androidController;
        if (ctrl == null || !ctrl.value.isInitialized || ctrl.value.hasError) {
          final generation = ++_loadGeneration;
          await _loadCurrent(currentIndex, generation);
          if (_disposed || generation != _loadGeneration) return;
          await _androidController?.seekTo(saved);
          await _androidController?.pause();
        } else if (saved - ctrl.value.position > const Duration(seconds: 3)) {
          await ctrl.seekTo(saved);
        }
      }
      position = saved;
      _emitPositionUiState();
    } catch (e) {
      debugPrint('restore video after background failed: $e');
    }
    notifyListeners();
  }

  // --- Playback controls ----------------------------------------------------

  List<int> _getPlaybackCandidates({MediaType? only}) {
    final scope = _folderItemCount > 0 ? _folderItemCount : library.length;
    final candidates = library
        .asMap()
        .entries
        .where((e) {
          if (favouritesOnly) {
            if (!_favourites.contains(e.value.path)) return false;
          } else {
            if (e.key >= scope) return false;
          }
          if (only != null && e.value.type != only) return false;
          return true;
        })
        .map((e) => e.key)
        .toList();

    candidates.sort((left, right) {
      final leftDisliked = _disliked.contains(library[left].path);
      final rightDisliked = _disliked.contains(library[right].path);
      if (leftDisliked != rightDisliked) {
        return leftDisliked ? 1 : -1;
      }
      return left.compareTo(right);
    });
    return candidates;
  }

  List<int> _weightedShuffleCandidates(List<int> candidates) {
    if (candidates.isEmpty) return candidates;
    final weighted = <int>[];
    for (final index in candidates) {
      weighted.add(index);
      if (!_disliked.contains(library[index].path)) {
        weighted.add(index);
        weighted.add(index);
      }
    }
    weighted.shuffle(_random);
    return weighted;
  }

  Future<void> togglePlay() async {
    if (_disposed) return;
    // Publishing happens after the state actually changes; see the tail of
    // this method.
    if (isVideo) {
      if (_useMediaKit && _mkPlayer != null) {
        await (_mkPlayer!.state.playing
            ? _mkPlayer!.pause()
            : _mkPlayer!.play());
      } else if (_androidController != null) {
        _androidController!.value.isPlaying
            ? await _androidController!.pause()
            : await _androidController!.play();
      }
    } else {
      if (_audio != null) {
        if (_audio!.playing) {
          try {
            await _audio!.pause();
          } catch (e) {
            debugPrint('just_audio pause error: $e');
          }
        } else {
          _playJustAudio(onError: _reloadJustAudio);
        }
      } else if (_useMediaKit) {
        final player = _audioMkPlayer ?? _mkPlayer;
        if (player != null) {
          await _audioLock.acquire();
          try {
            await (player.state.playing ? player.pause() : player.play());
          } finally {
            _audioLock.release();
          }
        }
      }
    }
    _publishWatchStateSoon();
    notifyListeners();
  }

  /// Starts just_audio. Its play() completes only when playback pauses or
  /// stops, so it isn't awaited: what comes after it (the play count, the
  /// notification, telling a room) would otherwise wait for the next pause.
  void _playJustAudio({Future<void> Function()? onError}) {
    final audio = _audio;
    if (_disposed || audio == null) return;
    unawaited(audio.play().catchError((Object e) async {
      debugPrint('just_audio play error: $e');
      await onError?.call();
    }));
  }

  /// Loads the current song into just_audio again and plays it, after it
  /// failed to play. Library items only: a room's stream is reloaded by
  /// following the room again.
  Future<void> _reloadJustAudio() async {
    final item = _roomStream == null ? currentItem : null;
    if (_disposed || _audio == null || item?.type != MediaType.audio) return;
    try {
      final localPath = await _resolveLocalPath(item!.path);
      if (localPath.startsWith('http') || localPath.startsWith('content://')) {
        await _audio!.setUrl(localPath);
      } else {
        await _audio!.setFilePath(localPath);
      }
      await _audio!.setVolume(_audioPlayerVolume);
      _playJustAudio();
    } catch (e) {
      debugPrint('just_audio reload error: $e');
    }
  }

  Future<void> seek(Duration d) async {
    if (_disposed) return;

    debugPrint(
        'PlayerState.seek requested: $d, isVideo=$isVideo, _useMediaKit=$_useMediaKit');
    if (isVideo) {
      _videoCompletionFired = false;
      if (_useMediaKit && _mkPlayer != null) {
        debugPrint('Seeking media_kit video player to $d');
        try {
          await _mkPlayer!.seek(d);
        } catch (e) {
          debugPrint('media_kit video seek error: $e');
        }
      } else {
        debugPrint('Seeking android video controller to $d');
        try {
          await _androidController?.seekTo(d);
        } catch (e) {
          debugPrint('android video seek error: $e');
        }
      }
    } else {
      if (_audio != null) {
        debugPrint('Seeking just_audio to $d');
        try {
          await _audio!.seek(d);
        } catch (e) {
          debugPrint('just_audio seek error: $e');
        }
      } else if (_useMediaKit) {
        final player = _audioMkPlayer ?? _mkPlayer;
        if (player != null) {
          debugPrint('Seeking media_kit audio player to $d');
          try {
            await _audioLock.acquire();
            await player.seek(d);
          } catch (e) {
            debugPrint('media_kit audio seek error: $e');
          } finally {
            _audioLock.release();
          }
        } else {
          debugPrint('No media_kit audio player available to seek');
        }
      } else {
        debugPrint('No audio player available to seek');
      }
    }

    position = d;
    _emitPositionUiState();
    // Tell the room at once; waiting for the next periodic tick would leave
    // everyone else up to a second behind after a scrub.
    _publishWatchStateSoon();

    // After a short delay log the effective position/duration and player states
    // to help diagnose seek-not-applying issues on desktop.
    Future.delayed(const Duration(milliseconds: 250), () {
      try {
        debugPrint('Post-seek: position=$position, duration=$duration, '
            'mkPlayer=${_mkPlayer != null ? _mkPlayer!.state.playing : 'null'}, '
            'audioMk=${_audioMkPlayer != null ? _audioMkPlayer!.state.playing : 'null'}, '
            'justAudio=${_audio != null ? _audio!.playing : 'null'}');
      } catch (_) {}
    });
  }

  void _resetSeekInteractionState() {
    _seekDebounceTimer?.cancel();
    _seekDebounceTimer = null;
    _isSeeking = false;
    _seekPreviewPosition = null;
    _pendingSeekTarget = null;
    _emitPositionUiState();
  }

  void beginSeekInteraction() {
    if (_disposed) return;
    _isSeeking = true;
    _seekPreviewPosition = position;
    _pendingSeekTarget = position;
    _emitPositionUiState();
  }

  void previewSeekInteraction(Duration d) {
    if (_disposed) return;
    _isSeeking = true;
    _seekPreviewPosition = d;
    _pendingSeekTarget = d;
    _emitPositionUiState();

    // For video we only preview while dragging and commit on release.
    // Repeated live seeks can make timeline updates appear stuck/out of sync.
    if (_activeType == MediaType.video) {
      _seekDebounceTimer?.cancel();
      _seekDebounceTimer = null;
      return;
    }

    _seekDebounceTimer?.cancel();
    _seekDebounceTimer = Timer(const Duration(milliseconds: 200), () {
      final target = _pendingSeekTarget;
      if (target != null && !_disposed) {
        unawaited(seek(target));
      }
    });
  }

  Future<void> endSeekInteraction() async {
    if (_disposed) return;
    final target = _pendingSeekTarget ?? _seekPreviewPosition;
    _seekDebounceTimer?.cancel();
    _seekDebounceTimer = null;
    if (target != null) {
      await seek(target);
    }
    // Always clear seek UI state explicitly. When paused, some backends may
    // not emit a position stream event after seek, leaving the slider "stuck".
    _isSeeking = false;
    _seekPreviewPosition = null;
    _pendingSeekTarget = null;
    _emitPositionUiState();
  }

  Future<void> next({MediaType? only}) async {
    if (library.isEmpty) return;
    final queuedIndex = _popNextQueuedIndex();
    if (queuedIndex != null) {
      await _selectInternal(queuedIndex, fromHistory: false);
      return;
    }
    var candidates = _getPlaybackCandidates(only: only);
    if (candidates.isEmpty && only != null) {
      // If the current filter yields nothing (e.g. songs-only while in a video
      // folder), fall back to whatever is actually available.
      candidates = _getPlaybackCandidates(only: null);
    }
    if (candidates.isEmpty) return;
    int nextIndex;
    if (shuffle) {
      final fresh = candidates
          .where((i) => i != currentIndex && !_recentlyPlayed.contains(i))
          .toList();
      final basePool = fresh.isNotEmpty
          ? fresh
          : candidates.where((i) => i != currentIndex).toList();
      final weighted = _weightedShuffleCandidates(basePool);
      nextIndex = weighted.isEmpty
          ? candidates.first
          : weighted[_random.nextInt(weighted.length)];
    } else {
      final pos = candidates.indexOf(currentIndex);
      nextIndex = pos >= 0
          ? candidates[(pos + 1) % candidates.length]
          : candidates.first;
    }
    await _selectInternal(nextIndex, fromHistory: false);
  }

  int? _popNextQueuedIndex() {
    while (manualQueue.isNotEmpty) {
      final nextIdx = manualQueue.removeAt(0);
      _manualQueueBase.remove(nextIdx);
      if (nextIdx >= 0 && nextIdx < library.length) {
        return nextIdx;
      }
    }
    return null;
  }

  Future<void> previous({MediaType? only}) async {
    if (library.isEmpty) return;
    if (_historyCursor > 0 && _historyCursor < _playHistory.length) {
      _historyCursor--;
      final previousIndex = _playHistory[_historyCursor];
      if (previousIndex >= 0 && previousIndex < library.length) {
        await _selectInternal(previousIndex, fromHistory: true);
        return;
      }
    }
    var candidates = _getPlaybackCandidates(only: only);
    if (candidates.isEmpty && only != null) {
      // If the current filter yields nothing (e.g. songs-only while in a video
      // folder), fall back to whatever is actually available.
      candidates = _getPlaybackCandidates(only: null);
    }
    if (candidates.isEmpty) return;
    int prevIndex;
    if (shuffle) {
      final weighted = _weightedShuffleCandidates(
        candidates.where((i) => i != currentIndex).toList(),
      );
      prevIndex = weighted.isEmpty
          ? candidates.first
          : weighted[_random.nextInt(weighted.length)];
    } else {
      final pos = candidates.indexOf(currentIndex);
      prevIndex = pos >= 0
          ? candidates[(pos - 1 + candidates.length) % candidates.length]
          : candidates.last;
    }
    await _selectInternal(prevIndex, fromHistory: false);
  }

  void setVolume(double v) {
    volume = v.clamp(0.0, 1.0);
    prefs.setDouble('volume', volume);
    _applyVolume();
    notifyListeners();
  }

  void toggleShuffle() {
    shuffle = !shuffle;
    prefs.setBool('shuffle', shuffle);
    // If shuffle is enabled, create a shuffled view of the manual queue
    if (shuffle) {
      // Preserve original order in _manualQueueBase (mutate, not reassign)
      _manualQueueBase.clear();
      _manualQueueBase.addAll(manualQueue);
      final shuffled = List<int>.from(_manualQueueBase);
      shuffled.shuffle(_random);
      manualQueue
        ..clear()
        ..addAll(shuffled);
    } else {
      // Restore original ordering
      manualQueue
        ..clear()
        ..addAll(_manualQueueBase);
    }
    notifyListeners();
  }

  void cycleRepeat() {
    repeatMode =
        RepeatMode.values[(repeatMode.index + 1) % RepeatMode.values.length];
    prefs.setInt('repeat', repeatMode.index);
    notifyListeners();
  }

  void _applyVolume() {
    if (_disposed) return;
    // Apply per-track ReplayGain normalization on top of user volume.
    final effective = volume * _trackGainMultiplier * _fadeFactor;
    // Only restore audio volume when audio is actually active.
    // When video is playing, audio is paused+muted; restoring volume here
    // would un-mute it and cause double audio.
    if (!isVideo) {
      if (_audio != null) {
        final v = effective.clamp(0.0, 1.0).toDouble();
        _runOnMainThread(() => _audio!.setVolume(v));
      }
    }
    if (_useMediaKit) {
      if (_mkPlayer != null) {
        _mkPlayer!.setVolume(_mkVolume);
      }
      if (_audioMkPlayer != null) {
        _audioMkPlayer!.setVolume(_mkVolume);
      }
    }
    if (_androidController != null) {
      _androidController!
          .setVolume((effective * _videoVolumeBoost).clamp(0.0, 1.0));
    }
  }

  // Post a call to the main isolate. microtask is always processed on the
  // main Dart thread regardless of whether a frame is being rendered.
  void _runOnMainThread(VoidCallback fn) {
    Future.microtask(fn);
  }

  // --- Queue ----------------------------------------------------------------

  void playNext(int index) {
    if (index < 0 || index >= library.length) return;
    manualQueue.remove(index);
    _manualQueueBase.remove(index);
    manualQueue.insert(0, index);
    _manualQueueBase.insert(0, index);
    notifyListeners();
  }

  void enqueue(int index) {
    debugPrint('enqueue requested: $index, library=${library.length}');
    if (index < 0 || index >= library.length) {
      debugPrint('enqueue ignored: out of range');
      return;
    }
    try {
      // Always append to base order
      _manualQueueBase.add(index);
      if (shuffle) {
        // Insert into visible queue at a random position
        final pos = _random.nextInt(manualQueue.length + 1);
        manualQueue.insert(pos, index);
      } else {
        manualQueue.add(index);
      }
      debugPrint(
          'enqueue done: manualQueue=${manualQueue.length} base=${_manualQueueBase.length}');
      notifyListeners();
    } catch (e, st) {
      debugPrint('enqueue error: $e\n$st');
      rethrow;
    }
  }

  void dequeue(int queuePosition) {
    if (queuePosition < 0 || queuePosition >= manualQueue.length) return;
    final val = manualQueue.removeAt(queuePosition);
    final basePos = _manualQueueBase.indexOf(val);
    if (basePos >= 0) _manualQueueBase.removeAt(basePos);
    notifyListeners();
  }

  void reorderQueue(int oldIndex, int newIndex) {
    if (shuffle) return; // disable reordering while shuffled
    if (oldIndex < 0 || oldIndex >= manualQueue.length) return;
    final item = manualQueue.removeAt(oldIndex);
    final adjusted = newIndex > oldIndex ? newIndex - 1 : newIndex;
    final dest = adjusted.clamp(0, manualQueue.length);
    manualQueue.insert(dest, item);
    // keep base order in sync when not shuffled
    final baseOld = _manualQueueBase.indexOf(item);
    if (baseOld >= 0) {
      final baseItem = _manualQueueBase.removeAt(baseOld);
      _manualQueueBase.insert(dest.clamp(0, _manualQueueBase.length), baseItem);
    }
    notifyListeners();
  }

  void clearQueue() {
    manualQueue.clear();
    _manualQueueBase.clear();
    notifyListeners();
  }

  void _handleCompletion() {
    if (_disposed || _loadingSelectionGeneration != null) return;
    final stream = _roomStream;
    if (stream != null) {
      // An opened file is the only thing playing: repeat plays it again.
      if (stream.openedFile && repeatMode != RepeatMode.off) {
        position = Duration.zero;
        unawaited(playFileDirect(stream.url, fromRoom: true));
      }
      // Otherwise the room decides what plays next. Advancing to this
      // device's own next track would only be undone by the next update
      // from the host.
      return;
    }
    if (sleepAtTrackEnd) {
      sleepAtTrackEnd = false;
      notifyListeners();
      return;
    }
    // A looped part that runs to the end of the track starts over at the
    // first part, instead of the next track.
    final loop = _activeLoop;
    if (loop != null) {
      _loopSeekAt = DateTime.now();
      unawaited(() async {
        await seek(loop.sections.first.start);
        if (!isPlaying) await togglePlay();
      }());
      return;
    }
    // Count the tail of the track that hasn't been committed yet.
    final total = duration;
    if (total != null && total > position) position = total;
    _commitCurrentPlayStats();
    _statsCommittedPosition = Duration.zero;
    position = Duration.zero;
    final queuedIndex = _popNextQueuedIndex();
    if (queuedIndex != null) {
      select(queuedIndex);
      return;
    }
    if (repeatMode == RepeatMode.one) {
      _videoCompletionFired = false;
      final gen = ++_loadGeneration;
      _loadCurrent(currentIndex, gen);
      return;
    }
    if (repeatMode == RepeatMode.all) {
      next(only: activeTabFilter);
      return;
    }
    final candidates = _getPlaybackCandidates(only: activeTabFilter);
    final pos = candidates.indexOf(currentIndex);
    if (shuffle || (pos >= 0 && pos < candidates.length - 1)) {
      next(only: activeTabFilter);
    }
  }

  // --- Playback mode / prefs ------------------------------------------------

  void setPlaybackMode(PlaybackMode mode) {
    playbackMode = mode;
    prefs.setInt('playbackMode', mode.index);
    _applyPlaybackMode();
    notifyListeners();
  }

  void _applyPlaybackMode() {
    switch (playbackMode) {
      case PlaybackMode.songs:
        activeTabFilter = MediaType.audio;
        favouritesOnly = false;
        return;
      case PlaybackMode.videos:
        activeTabFilter = MediaType.video;
        favouritesOnly = false;
        return;
      case PlaybackMode.favourites:
        activeTabFilter = null;
        favouritesOnly = true;
        return;
      case PlaybackMode.favouriteSongs:
        activeTabFilter = MediaType.audio;
        favouritesOnly = true;
        return;
      case PlaybackMode.favouriteVideos:
        activeTabFilter = MediaType.video;
        favouritesOnly = true;
        return;
      case PlaybackMode.all:
        activeTabFilter = null;
        favouritesOnly = false;
        return;
    }
  }

  Future<void> _loadPrefs() async {
    volume = prefs.getDouble('volume') ?? 0.5;
    speed = prefs.getDouble(_speedPrefsKey) ?? 1.0;
    subtitlesOn = prefs.getBool(_subtitlesOnPrefsKey) ?? true;
    if (speed != 1.0) _applySpeed();
    _loadResumePositions();
    volumeLeveling = prefs.getBool(_volumeLevelingPrefsKey) ?? false;
    final savedFade = prefs.getInt(_trackFadePrefsKey) ?? 0;
    trackFadeSeconds = trackFadeChoices.contains(savedFade) ? savedFade : 0;
    shuffle = prefs.getBool('shuffle') ?? false;
    repeatMode = RepeatMode.values[
        (prefs.getInt('repeat') ?? 0).clamp(0, RepeatMode.values.length - 1)];
    playbackMode = PlaybackMode.values[(prefs.getInt('playbackMode') ?? 0)
        .clamp(0, PlaybackMode.values.length - 1)];
    _applyPlaybackMode();
    _loadPlayStatsFromPrefs();
    _favourites = (prefs.getStringList('player_favourites') ?? []).toSet();
    _disliked = (prefs.getStringList('player_disliked') ?? []).toSet();

    _favouriteCache.clear();
    for (final raw in prefs.getStringList('player_favourites_cache') ?? []) {
      final parts = raw.split('\t');
      if (parts.length >= 2) {
        final path = parts[0];
        final type = parts[1] == 'v' ? MediaType.video : MediaType.audio;
        final title = parts.length > 2 && parts[2].isNotEmpty ? parts[2] : null;
        final artist =
            parts.length > 3 && parts[3].isNotEmpty ? parts[3] : null;
        final genre = parts.length > 4 && parts[4].isNotEmpty ? parts[4] : null;
        final modifiedAt =
            parts.length > 5 ? DateTime.tryParse(parts[5]) : null;
        _favouriteCache[path] = MediaItem(
          path,
          type,
          title: title,
          artist: artist,
          genre: genre,
          modifiedAt: modifiedAt,
        );
        _applyStatsToItem(_favouriteCache[path]!);
      }
    }
    unawaited(_loadFavouriteThumbsFromDisk());
    _cleanupFavouriteData();
    notifyListeners();
  }

  // --- Local metadata engine --------------------------------------------------

  /// `metadata_god` ships a prebuilt Rust library via `flutter_rust_bridge`.
  /// On older Windows CPUs that lack BMI2/AVX2 (e.g. the Ivy Bridge i3-3220
  /// used for low-end QA), native plugins in this project have repeatedly
  /// crashed the whole process with an illegal-instruction exception — see
  /// the `flutter_inappwebview` precedent in `lib/main.dart` and CHANGELOG
  /// v13.0.8. A native crash cannot be caught by any Dart handler (the
  /// `runZonedGuarded` in `main.dart` only catches Dart exceptions), so a
  /// single BMI2 instruction inside `metadata_god`'s Rust lib would kill the
  /// app during folder load. We therefore never load the native engine on
  /// Windows and read tags with the pure-Dart `audio_metadata_reader`
  /// instead. On Android `metadata_god` is kept (it is known to work and is
  /// the only writable tag path). If `metadata_god` ever throws at runtime
  /// (e.g. a future `flutter_rust_bridge` version skew) the engine is
  /// disabled for the rest of the session and we fall back to the
  /// pure-Dart reader as well, so the app keeps working instead of dying.
  bool _metadataGodDisabled = false;

  bool get _metadataGodEnabledOnPlatform =>
      !kIsWeb && !Platform.isWindows && !Platform.isIOS;

  bool get _metadataGodAvailable =>
      _metadataGodEnabledOnPlatform && !_metadataGodDisabled;

  /// Reads local audio metadata with the safe engine for this platform.
  ///
  /// Returns the native `Metadata` (metadata_god) on Android, or the
  /// pure-Dart `AudioMetadata` (audio_metadata_reader) elsewhere / after any
  /// native failure. Both are consumed duck-typed via `dynamic`; callers use
  /// fields common to both (`title`, `artist`, `albumArtist`) plus
  /// `resolveArtist`, `_extractGenre` and `_extractReplayGainTrackGain`,
  /// all of which tolerate either shape. Returns `null` if even the
  /// pure-Dart reader fails (corrupt file etc.); a native failure never
  /// escapes this method.
  Future<dynamic> _readLocalTag(String resolvedPath) async {
    if (_metadataGodAvailable) {
      try {
        await ensureMetadataGod();
        return await MetadataGod.readMetadata(file: resolvedPath);
      } catch (e) {
        // Any Dart-level failure disables the native engine for the session
        // and we fall through to the pure-Dart reader.
        _metadataGodDisabled = true;
        debugPrint('metadata_god disabled for session '
            '(native read failed, using pure-Dart fallback): $e');
      }
    }
    try {
      return readMetadata(File(resolvedPath), getImage: true);
    } catch (e) {
      debugPrint('audio_metadata_reader failed for $resolvedPath: $e');
      return null;
    }
  }

  String? _extractGenre(dynamic tag) {
    try {
      final raw = (tag as dynamic).genre;
      if (raw == null) return null;
      if (raw is Iterable) {
        final values = raw
            .map((value) => value.toString().trim())
            .where((value) => value.isNotEmpty)
            .toList();
        return values.isEmpty ? null : values.join(', ');
      }
      final text = raw.toString().trim();
      return text.isEmpty ? null : text;
    } catch (_) {
      return null;
    }
  }

  /// Extract ReplayGain track gain from metadata (dB).
  double? _extractReplayGainTrackGain(dynamic tag) {
    try {
      if (tag is VorbisMetadata) {
        final gain = tag.replayGainTrackGain.firstOrNull;
        if (gain != null) return _parseReplayGainDb(gain);
      } else if (tag is Mp3Metadata) {
        for (final entry in tag.customMetadata.entries) {
          final key = entry.key.toUpperCase();
          if (key.contains('REPLAYGAIN_TRACK_GAIN')) {
            return _parseReplayGainDb(entry.value);
          }
        }
      }
    } catch (_) {}
    return null;
  }

  @visibleForTesting
  static double? parseReplayGainDbForTesting(String raw) =>
      _parseReplayGainDb(raw);

  static double? _parseReplayGainDb(String raw) {
    // Some taggers write a decimal comma ("-6,54 dB"); dropping it read as
    // -654 dB, and the song played 15 dB too quiet.
    final cleaned =
        raw.replaceAll(',', '.').replaceAll(RegExp(r'[^0-9.\-+]'), '');
    final value = double.tryParse(cleaned);
    if (value == null || value.isNaN) return null;
    // Clamp to a safe ±15 dB range to avoid extreme boosts/cuts.
    return value.clamp(-15.0, 15.0);
  }

  /// Linear multiplier derived from the current track's ReplayGain value.
  /// 0 dB = 1.0x (no change). +6 dB ≁E2.0x, -6 dB ≁E0.5x.
  double get _trackGainMultiplier {
    // A room's stream has no measured loudness; play it as it comes.
    if (_roomStream != null || !volumeLeveling) return 1.0;
    final item = currentItem;
    double gainDb = item?.trackGainDb ?? 0.0;
    if (volumeLeveling && item != null) {
      // Measured loudness beats a (rarely present) ReplayGain tag: it pulls
      // every track to the same target level.
      gainDb = _levelFadePath == item.path
          ? _levelFadeDb ?? gainDb
          : _levelGainDb[item.path] ?? gainDb;
    }
    return pow(10, gainDb / 20).toDouble();
  }

  /// Volume for media_kit (mpv), the desktop player: 100 is full volume.
  ///
  /// mpv turns its volume into loudness along a cubic curve (volume 50 is
  /// 0.5³ of full amplitude). The slider keeps that feel, but the leveling
  /// gain is a real change in dB and goes in as its cube root: fed in
  /// linearly, -8 dB came out as -24 dB, and songs went nearly silent on
  /// desktop from their second play on (the first plays before the
  /// measurement is in). Android's player is linear and was right.
  double get _mkVolume => mkVolumeFor(
      volume * _videoVolumeBoost, _trackGainMultiplier * _fadeFactor);

  /// [_mkVolume] for a slider level and a linear gain.
  @visibleForTesting
  static double mkVolumeFor(double sliderLevel, double gainMultiplier) =>
      sliderLevel * 100 * pow(gainMultiplier, 1 / 3).toDouble();

  /// Volume for just_audio, which only accepts 0..1.
  double get _audioPlayerVolume =>
      (volume * _trackGainMultiplier * _fadeFactor).clamp(0.0, 1.0).toDouble();

  @visibleForTesting
  double? get nativeAudioVolumeForTesting => _audioMkPlayer?.state.volume;

  @visibleForTesting
  String? get nativeAudioUriForTesting {
    final playlist = _audioMkPlayer?.state.playlist;
    if (playlist == null || playlist.medias.isEmpty) return null;
    return playlist.medias[playlist.index].uri;
  }

  // --- Watch Together -------------------------------------------------------

  /// Keeps playback in step with other devices. Idle until the user hosts or
  /// joins a room, and costs nothing until then.
  final WatchPartyService watchParty = WatchPartyService();
  StreamSubscription<WatchPartyEvent>? _watchPartySub;
  Timer? _watchPublishTimer;

  /// True while a remote update is being applied, so the resulting seek/play
  /// is not bounced straight back to the room as if the user had done it.
  bool _applyingRemoteSync = false;

  /// Set while this device, as a guest, plays the host's stream of a file it
  /// does not have. [currentItem] still points into the local library then,
  /// so anything that needs to know what is really playing checks this first.
  RoomStream? _roomStream;
  RoomStream? get roomStream => _roomStream;

  /// What to show as playing: the room's stream while following one,
  /// otherwise [currentItem].
  MediaItem? get nowPlayingItem => _roomStream?.item ?? currentItem;

  /// True while the room's media is being loaded, so the updates that keep
  /// arriving meanwhile do not start the same load again.
  bool _followingRoom = false;

  /// Identifies media across devices. The same episode lives at a different
  /// path on every machine, so the file name is the only portable handle.
  String? get watchPartyMediaKey {
    final stream = _roomStream;
    if (stream != null) return stream.mediaKey;
    final item = currentItem;
    if (item == null) return null;
    return p.basename(item.path);
  }

  void _ensureWatchPartyWired() {
    _watchPartySub ??= watchParty.events.listen(_onWatchPartyEvent);
  }

  /// Starts hosting and returns the room code to share.
  Future<String> startWatchParty({required String displayName}) async {
    _ensureWatchPartyWired();
    final code = await watchParty.startHosting(displayName: displayName);
    _watchPublishTimer?.cancel();
    // One second is frequent enough that a late joiner syncs almost at once,
    // and cheap enough to ignore: a handful of small frames per second.
    _watchPublishTimer =
        Timer.periodic(const Duration(seconds: 1), (_) => _publishWatchState());
    _publishWatchState();
    notifyListeners();
    return code;
  }

  /// Joins a room. Returns null on success, or a message to show the user.
  Future<String?> joinWatchParty(String code,
      {required String displayName}) async {
    _ensureWatchPartyWired();
    final error = await watchParty.join(code, displayName: displayName);
    notifyListeners();
    return error;
  }

  Future<void> leaveWatchParty() async {
    _watchPublishTimer?.cancel();
    _watchPublishTimer = null;
    await watchParty.leave();
    await _endRoomStream();
    notifyListeners();
  }

  /// Stops the host's stream when the room is gone. It would only fail once
  /// the host's server closes, so it is ended cleanly instead.
  Future<void> _endRoomStream() async {
    if (_roomStream == null || _roomStream!.openedFile) return;
    _roomStream = null;
    await _stopPlaybackBestEffort();
    position = Duration.zero;
    duration = null;
    _emitPositionUiState();
  }

  void _publishWatchState() {
    if (_disposed) return;
    final key = watchPartyMediaKey;
    if (key == null) return;
    // Offer the file over the room's own server, so a guest that does not have
    // it - a TV, or a friend - can still watch along (issue #7).
    // Only real files can be served; a content:// URI from a system-picked
    // folder has no path the room's server could open.
    // What is really playing: an opened file when there is one.
    final item = nowPlayingItem;
    final localPath = item?.path;
    final sourcePath = localPath != null && _isServableFile(localPath)
        ? watchParty.shareMedia(localPath)
        : null;
    watchParty.publishState(
      mediaKey: key,
      position: position,
      playing: isPlaying,
      title: item?.title,
      sourcePath: sourcePath,
    );
  }

  /// Pushes the local state out immediately after a user action, so the room
  /// reacts to a pause or seek right away instead of on the next tick.
  void _publishWatchStateSoon() {
    if (_applyingRemoteSync) return;
    if (!watchParty.isHosting) return;
    _publishWatchState();
  }

  Future<void> _onWatchPartyEvent(WatchPartyEvent event) async {
    if (_disposed) return;
    if (event.kind != WatchPartyEventKind.remoteState) {
      if (event.kind == WatchPartyEventKind.hostLeft) await _endRoomStream();
      notifyListeners();
      return;
    }
    final snapshot = event.snapshot;
    final hostClockNowMs = event.hostClockNowMs;
    if (snapshot == null || hostClockNowMs == null) return;
    // Updates keep coming once a second while the room's media loads, which
    // over a network can take longer than that.
    if (_followingRoom) return;

    final decision = computeSyncDecision(
      snapshot: snapshot,
      // Nothing playing yet (a TV with an empty library, say) simply differs
      // from what the room is watching, so the guest follows it.
      localMediaKey: watchPartyMediaKey ?? '',
      localPosition: position,
      localPlaying: isPlaying,
      hostClockNowMs: hostClockNowMs,
    );
    if (decision.action == SyncAction.none) return;

    _applyingRemoteSync = true;
    try {
      switch (decision.action) {
        case SyncAction.none:
          break;
        case SyncAction.seek:
          await seek(decision.targetPosition!);
          break;
        case SyncAction.play:
          if (decision.targetPosition != null) {
            await seek(decision.targetPosition!);
          }
          if (!isPlaying) await togglePlay();
          break;
        case SyncAction.pause:
          if (decision.targetPosition != null) {
            await seek(decision.targetPosition!);
          }
          if (isPlaying) await togglePlay();
          break;
        case SyncAction.loadDifferentMedia:
          await _followRoomToMedia(snapshot);
          break;
      }
    } catch (e) {
      debugPrint('WatchParty: failed to apply $decision: $e');
    } finally {
      _applyingRemoteSync = false;
    }
  }

  /// The room moved to another file. Play our own copy if we have one; say so
  /// if we do not, rather than silently sitting on the wrong thing.
  Future<void> _followRoomToMedia(PlaybackSnapshot snapshot) async {
    _followingRoom = true;
    try {
      final index = library
          .indexWhere((item) => p.basename(item.path) == snapshot.mediaKey);
      if (index < 0) {
        // No local copy: stream it from the host if they are sharing it.
        final streamUrl = watchParty.hostStreamUrlFor(snapshot);
        final label = snapshot.title ?? snapshot.mediaKey;
        if (streamUrl == null) {
          _emitWatchPartyNotice(
              (l10n) => l10n.roomWatchingWhichNotLibrary(label));
          return;
        }
        _commitCurrentPlayStats();
        // Set before loading, so the media key already matches the room and
        // the updates that follow sync the position instead of reloading.
        _roomStream = RoomStream(
          mediaKey: snapshot.mediaKey,
          url: streamUrl,
          title: label,
          type: _roomMediaType(snapshot.mediaKey),
        );
        notifyListeners();
        _emitWatchPartyNotice((l10n) => l10n.streamingFromHost(label));
        await playFileDirect(streamUrl, fromRoom: true);
      } else {
        await select(index);
      }
      if (snapshot.position > Duration.zero) await seek(snapshot.position);
      if (!snapshot.playing && isPlaying) await togglePlay();
    } finally {
      _followingRoom = false;
    }
  }

  static bool _isServableFile(String path) =>
      !path.startsWith('content://') &&
      !path.startsWith('http://') &&
      !path.startsWith('https://');

  /// Audio or video, judged from the host's file name.
  static MediaType _roomMediaType(String mediaKey) {
    const videoExtensions = {
      '.mp4',
      '.mkv',
      '.avi',
      '.webm',
      '.mov',
      '.wmv',
      '.flv',
      '.m4v',
      '.ts',
      '.3gp',
    };
    return videoExtensions.contains(p.extension(mediaKey).toLowerCase())
        ? MediaType.video
        : MediaType.audio;
  }

  final StreamController<WatchPartyNotice> _watchPartyNotices =
      StreamController<WatchPartyNotice>.broadcast();

  /// Messages the UI should surface (for example: the room moved to a file
  /// this device does not have). Each is worded by the screen that shows
  /// it, in the app's language; this state has no BuildContext.
  Stream<WatchPartyNotice> get watchPartyNotices => _watchPartyNotices.stream;

  void _emitWatchPartyNotice(WatchPartyNotice message) {
    if (!_watchPartyNotices.isClosed) _watchPartyNotices.add(message);
  }

  // --- Volume leveling ------------------------------------------------------

  /// Length of the fade at the start and end of each song, in seconds. 0 is
  /// off. The volume is lowered towards a song's end and raised at the start
  /// of the next, so songs flow into each other instead of cutting off.
  int trackFadeSeconds = 0;
  double _fadeFactor = 1.0;
  static const String _trackFadePrefsKey = 'player_track_fade_seconds';

  void setTrackFadeSeconds(int seconds) {
    if (!trackFadeChoices.contains(seconds) || seconds == trackFadeSeconds) {
      return;
    }
    trackFadeSeconds = seconds;
    prefs.setInt(_trackFadePrefsKey, seconds);
    _updateFadeFactor(position);
    _applyVolume();
    notifyListeners();
  }

  /// Works out the fade for [pos]. True when the factor moved enough that the
  /// player's volume should be set again (it is not set on every tick).
  bool _updateFadeFactor(Duration pos) {
    final factor = (isVideo || _roomStream != null)
        ? 1.0
        : trackFadeFactor(
            position: pos,
            duration: duration ?? Duration.zero,
            fade: Duration(seconds: trackFadeSeconds),
          );
    final moved = (factor - _fadeFactor).abs() >= 0.03 ||
        (factor != _fadeFactor && (factor == 0.0 || factor == 1.0));
    if (moved) _fadeFactor = factor;
    return moved;
  }

  bool volumeLeveling = false;
  final Map<String, double> _levelGainDb = {};
  LoudnessService? _loudness;
  static const String _volumeLevelingPrefsKey = 'player_volume_leveling';

  void setVolumeLeveling(bool enabled) {
    if (volumeLeveling == enabled) return;
    volumeLeveling = enabled;
    if (!enabled) {
      _levelFadeTimer?.cancel();
      _levelFadePath = null;
      _levelFadeDb = null;
    }
    prefs.setBool(_volumeLevelingPrefsKey, enabled);
    _applyVolume();
    if (enabled) unawaited(_ensureLoudness(currentItem));
    notifyListeners();
  }

  /// Makes sure [item] has a measured gain. With [wait], playback waits for
  /// the measurement, so the first play sounds like every later one (it used
  /// to start unleveled and only the replay was turned down). A song takes a
  /// second or two; a long video can take longer than [_loudnessWait], and
  /// then fades to its level once the measurement is in.
  Future<void> _ensureLoudness(MediaItem? item, {bool wait = false}) async {
    if (item == null || !volumeLeveling || kIsWeb) return;
    if (_levelGainDb.containsKey(item.path)) return;
    try {
      final loudness = _loudness ??= LoudnessService(prefs);
      final local = await _resolveLocalPath(item.path);
      final cached = loudness.cachedGainDb(local);
      if (cached != null) {
        _levelGainDb[item.path] = cached;
        // Leveling turned on during the song.
        if (!wait && volumeLeveling && currentItem?.path == item.path) {
          _fadeLevel(item.path, item.trackGainDb ?? 0.0, cached);
        }
        return;
      }
      var playing = !wait;
      final future = loudness.gainDbFor(local).then((gain) {
        if (gain == null || _disposed) return;
        // What the track plays at until now: its ReplayGain tag or nothing.
        final fromDb = item.trackGainDb ?? 0.0;
        _levelGainDb[item.path] = gain;
        if (playing && volumeLeveling && currentItem?.path == item.path) {
          _fadeLevel(item.path, fromDb, gain);
        }
      });
      if (wait) {
        await future.timeout(_loudnessWait, onTimeout: () {
          playing = true;
        });
      } else {
        unawaited(future);
      }
    } catch (e) {
      debugPrint('ensureLoudness failed: $e');
    }
  }

  static const _loudnessWait = Duration(seconds: 10);

  @visibleForTesting
  set loudnessServiceForTesting(LoudnessService service) => _loudness = service;

  Timer? _levelFadeTimer;
  String? _levelFadePath;
  double? _levelFadeDb;

  /// Moves the playing track from [fromDb] to [toDb] over two seconds: a
  /// sudden step in the middle of a song is jarring, more so a step up.
  void _fadeLevel(String path, double fromDb, double toDb) {
    _levelFadeTimer?.cancel();
    const steps = 20;
    var step = 0;
    _levelFadePath = path;
    _levelFadeDb = fromDb;
    _levelFadeTimer =
        Timer.periodic(const Duration(milliseconds: 100), (timer) {
      step++;
      final done = step >= steps || _disposed || currentItem?.path != path;
      if (done) {
        timer.cancel();
        _levelFadePath = null;
        _levelFadeDb = null;
      } else {
        _levelFadeDb = fromDb + (toDb - fromDb) * step / steps;
      }
      if (currentItem?.path == path) _applyVolume();
    });
  }

  Future<DateTime?> _modifiedAtForPath(String path) async {
    if (_modifiedAtCache.containsKey(path)) {
      return _modifiedAtCache[path];
    }
    try {
      final modified = await File(path).lastModified();
      _modifiedAtCache[path] = modified;
      return modified;
    } catch (_) {
      _modifiedAtCache[path] = null;
      return null;
    }
  }

  Future<List<MediaItem>> _hydrateModifiedAt(List<MediaItem> items) async {
    final missingPaths = <String>{};
    for (final item in items) {
      if (item.modifiedAt != null) continue;
      if (item.path.startsWith('content://')) continue;
      if (_modifiedAtCache.containsKey(item.path)) continue;
      missingPaths.add(item.path);
    }

    if (missingPaths.isNotEmpty) {
      final results = await Future.wait<MapEntry<String, DateTime?>>(
        missingPaths.map((path) async {
          try {
            final modified = await File(path).lastModified();
            _modifiedAtCache[path] = modified;
            return MapEntry<String, DateTime?>(path, modified);
          } catch (_) {
            _modifiedAtCache[path] = null;
            return MapEntry<String, DateTime?>(path, null);
          }
        }),
      );
      for (final entry in results) {
        _modifiedAtCache[entry.key] = entry.value;
      }
    }

    return items.map((item) {
      if (item.modifiedAt != null) return item;
      if (!_modifiedAtCache.containsKey(item.path)) return item;
      return item.copyWith(modifiedAt: _modifiedAtCache[item.path]);
    }).toList();
  }

  bool hasPlayedPath(String path) {
    final historyPaths = _playHistory
        .where((index) => index >= 0 && index < library.length)
        .map((index) => library[index].path)
        .toSet();
    if (historyPaths.contains(path)) return true;
    return _recentlyPlayed
        .where((index) => index >= 0 && index < library.length)
        .map((index) => library[index].path)
        .contains(path);
  }

  /// Enqueue a set of tracks determined by [scope]. Returns the number of
  /// tracks actually added (duplicates are ignored).
  int enqueueScope(QueueScope scope) {
    debugPrint('enqueueScope: $scope');

    // Prevent overloading the UI / list view with huge queues. This keeps the
    // app responsive when users add a very large number of favourites.
    const maxQueueSize = 500;
    final availableSpace = maxQueueSize - manualQueue.length;
    if (availableSpace <= 0) return 0;

    final List<int> candidates = [];
    final limit = _folderItemCount > 0 ? _folderItemCount : library.length;
    for (var i = 0; i < limit; i++) {
      final item = library[i];
      switch (scope) {
        case QueueScope.all:
          candidates.add(i);
          break;
        case QueueScope.songs:
          if (item.type == MediaType.audio) candidates.add(i);
          break;
        case QueueScope.videos:
          if (item.type == MediaType.video) candidates.add(i);
          break;
        case QueueScope.favourites:
          if (_favourites.contains(item.path)) candidates.add(i);
          break;
        case QueueScope.favSongs:
          if (_favourites.contains(item.path) && item.type == MediaType.audio) {
            candidates.add(i);
          }
          break;
        case QueueScope.favVideos:
          if (_favourites.contains(item.path) && item.type == MediaType.video) {
            candidates.add(i);
          }
          break;
      }
      if (candidates.length >= maxQueueSize) break;
    }

    int added = 0;
    for (final idx in candidates) {
      if (_manualQueueBase.contains(idx)) continue;
      if (manualQueue.length >= maxQueueSize) break;
      _manualQueueBase.add(idx);
      if (shuffle) {
        final pos = _random.nextInt(manualQueue.length + 1);
        manualQueue.insert(pos, idx);
      } else {
        manualQueue.add(idx);
      }
      added++;
    }
    if (added > 0) notifyListeners();
    return added;
  }

  Future<void> _loadFavouriteThumbsFromDisk() async {
    for (final path in _favouriteCache.keys.toList()) {
      final cached = _favouriteCache[path];
      if (cached == null || cached.thumbnailData != null) continue;
      final bytes = await _loadThumbFromCache(path);
      if (bytes != null && _favouriteCache.containsKey(path)) {
        _favouriteCache[path] = cached.copyWith(thumbnailData: bytes);
        final idx = library.indexWhere((item) => item.path == path);
        if (idx >= 0 && library[idx].thumbnailData == null) {
          library[idx] = library[idx].copyWith(thumbnailData: bytes);
        }
        notifyListeners();
      }
    }
  }

  // --- Audio handler (Android) ----------------------------------------------

  Future<void> _initAudioHandler() async {
    // _audio is non-null when this is called (guarded by caller).
    _audioHandler = await initAudioService(_audio!);
    if (_audioHandler != null) {
      _audioHandler!.onSkipToNext = () => next(only: activeTabFilter);
      _audioHandler!.onSkipToPrevious = () => previous(only: activeTabFilter);
      final pending = _pendingNotificationItem;
      if (pending != null) {
        _updateMediaNotification(pending);
      }
    }
  }

  void _updateMediaNotification(MediaItem item) {
    _pendingNotificationItem = item;
    final sequence = _notificationGuard.nextToken();
    if (_audioHandler == null) return;
    unawaited(_pushMediaNotification(item, sequence));
  }

  Future<void> _pushMediaNotification(MediaItem item, int sequence) async {
    if (_audioHandler == null) return;
    if (!_notificationGuard.isCurrent(sequence)) return;

    Uint8List? thumb = item.thumbnailData;
    if ((thumb == null || thumb.isEmpty) && item.path.isNotEmpty) {
      try {
        thumb = await _loadThumbFromCache(item.path);
      } catch (_) {}
    }
    if (!_notificationGuard.isCurrent(sequence)) return;

    Uri? artUri;
    try {
      final cacheDir = await getTemporaryDirectory();
      final artFile = File(
        '${cacheDir.path}${Platform.pathSeparator}now_playing_art_$sequence.png',
      );
      await artFile.writeAsBytes(
        (thumb != null && thumb.isNotEmpty) ? thumb : _transparentArtPng,
        flush: true,
      );
      artUri = artFile.uri;
    } catch (_) {}
    if (!_notificationGuard.isCurrent(sequence)) return;

    final current = currentItem;
    if (current == null || current.path != item.path) {
      return;
    }

    await _audioHandler!.updateMediaItem(
      audio_svc.MediaItem(
        id: item.path,
        title: item.title ?? p.basenameWithoutExtension(item.path),
        artist: item.resolvedArtist,
        duration: item.duration ?? duration,
        artUri: artUri,
      ),
    );
  }

  // --- Directory watcher ----------------------------------------------------

  void _startDirectoryWatcher(List<MediaItem> items) {
    _dirWatcher?.cancel();
    _dirWatcher = null;
    _watchedDirPath = null;

    if (kIsWeb || Platform.isAndroid || Platform.isIOS) {
      return;
    }
    if (items.isEmpty) return;
    final firstPath = items.first.path;
    if (firstPath.startsWith('content://')) return;
    final dirPath = p.dirname(firstPath);
    _watchedDirPath = dirPath;

    try {
      final dir = Directory(dirPath);
      if (!dir.existsSync()) return;
      Timer? debounce;
      _dirWatcher = dir.watch().listen((event) {
        if (_disposed) return;
        // Ignore noisy content writes (common during torrent seeding) to avoid
        // expensive full-library rescans while files are being updated.
        final shouldRescan = (event.type & FileSystemEvent.create) != 0 ||
            (event.type & FileSystemEvent.delete) != 0 ||
            (event.type & FileSystemEvent.move) != 0;
        if (!shouldRescan) return;
        final ext = p.extension(event.path).toLowerCase();
        if (!_mediaExtensions.contains(ext)) return;
        debounce?.cancel();
        debounce = Timer(const Duration(seconds: 2), () {
          if (!_disposed) {
            unawaited(_refreshLibraryFromDisk());
          }
        });
      });
    } catch (e) {
      debugPrint('Directory watcher error: $e');
    }
  }

  Future<void> _refreshLibraryFromDisk() async {
    if (_libraryRefreshInProgress) {
      _libraryRefreshQueued = true;
      return;
    }
    _libraryRefreshInProgress = true;
    final dirPath = _watchedDirPath;
    try {
      if (dirPath == null) return;
      final dir = Directory(dirPath);
      if (!await dir.exists()) return;

      final files = <MediaItem>[];
      await for (final entity
          in dir.list(recursive: true, followLinks: false)) {
        if (_disposed) return;
        if (entity is! File) continue;
        final ext = p.extension(entity.path).toLowerCase();
        if (!_mediaExtensions.contains(ext)) continue;
        final isVideo = {
          '.mp4',
          '.mkv',
          '.avi',
          '.webm',
          '.mov',
          '.wmv',
          '.flv',
          '.m4v',
        }.contains(ext);
        files.add(
          MediaItem(
            entity.path,
            isVideo ? MediaType.video : MediaType.audio,
            title: p.basenameWithoutExtension(entity.path),
            modifiedAt: null,
          ),
        );
      }

      final currentPaths =
          library.take(_folderItemCount).map((e) => e.path).toSet();
      final newPaths = files.map((e) => e.path).toSet();
      if (currentPaths.length == newPaths.length &&
          currentPaths.containsAll(newPaths)) {
        return;
      }

      await setLibrary(files);
    } finally {
      _libraryRefreshInProgress = false;
      if (_libraryRefreshQueued && !_disposed) {
        _libraryRefreshQueued = false;
        unawaited(_refreshLibraryFromDisk());
      }
    }
  }

  Future<void> reloadLibraryFromDisk() {
    return _refreshLibraryFromDisk();
  }

  void _replaceLibraryItem(MediaItem updated) {
    final index = library.indexWhere((item) => item.path == updated.path);
    if (index < 0) return;
    library[index] = updated;
    if (_favourites.contains(updated.path)) {
      _favouriteCache[updated.path] = updated;
    }
    if (index == currentIndex) {
      _updateMediaNotification(updated);
    }
    notifyListeners();
  }

  String _displayNameForMetadata(String path) {
    return p
        .basenameWithoutExtension(path)
        .replaceAll(RegExp(r'\s*\[[a-zA-Z0-9_\-]{11}\]'), '')
        .trim();
  }

  bool _supportsMetadataRewrite(String path) {
    const supported = {'.mp3', '.m4a', '.ogg', '.flac'};
    return supported.contains(p.extension(path).toLowerCase());
  }

  Future<bool> fixSongMetadata(MediaItem item) async {
    if (_disposed) return false;
    if (!_supportsMetadataRewrite(item.path)) return false;
    // Native tag rewrite — only available where `metadata_god` runs (Android).
    // On Windows / disabled there is no writable tag engine, so this is a
    // graceful no-op rather than a native crash on low-end CPUs.
    if (!_metadataGodAvailable) {
      debugPrint('fixSongMetadata: native tag write unavailable on this '
          'platform; skipping write-back for ${item.path}');
      return false;
    }

    await ensureMetadataGod();

    final resolvedPath = await _resolveLocalPath(item.path);
    if (resolvedPath.trim().isEmpty) {
      debugPrint('fixMetadata: could not resolve local path for ${item.path}');
      return false;
    }
    if (resolvedPath.startsWith('content://')) {
      debugPrint(
          'fixMetadata: cannot write directly to content URI $resolvedPath');
      return false;
    }
    if (!await File(resolvedPath).exists()) {
      debugPrint('fixMetadata: file not found at $resolvedPath');
      return false;
    }

    final existing = await MetadataGod.readMetadata(file: resolvedPath);
    final existingArtist = existing.artist?.trim() ?? '';
    final existingAlbumArtist = existing.albumArtist?.trim() ?? '';
    final existingTitle = existing.title?.trim() ?? '';
    final resolvedArtist = existingArtist.isNotEmpty
        ? existingArtist
        : (existingAlbumArtist.isNotEmpty
            ? existingAlbumArtist
            : _artistFromFilename(resolvedPath));
    final filenameTitle = _titleFromFilename(resolvedPath);

    String title = existingTitle.isNotEmpty
        ? existingTitle
        : (item.title?.trim().isNotEmpty == true
            ? item.title!.trim()
            : _displayNameForMetadata(item.path));
    if (title == _displayNameForMetadata(item.path) &&
        filenameTitle.isNotEmpty) {
      title = filenameTitle;
    }

    if (resolvedArtist.isEmpty) {
      return false;
    }

    final metadataChanged = title != existingTitle ||
        resolvedArtist != existingArtist ||
        resolvedArtist != existingAlbumArtist;
    if (!metadataChanged) {
      return false;
    }

    final updatedMetadata = Metadata(
      title: title,
      artist: resolvedArtist,
      albumArtist: resolvedArtist,
      album: existing.album,
      genre: existing.genre,
      picture: existing.picture,
      trackNumber: existing.trackNumber,
      trackTotal: existing.trackTotal,
      discNumber: existing.discNumber,
      discTotal: existing.discTotal,
      year: existing.year,
      durationMs: existing.durationMs,
      fileSize: existing.fileSize,
    );

    await MetadataGod.writeMetadata(
        file: resolvedPath, metadata: updatedMetadata);

    if (item.path.startsWith('content://') && resolvedPath != item.path) {
      final saf = AndroidSaf();
      await saf.copyToSafUri(sourcePath: resolvedPath, destUri: item.path);
    }

    final index = library.indexWhere((entry) => entry.path == item.path);
    if (index >= 0) {
      _artistCache[item.path] = resolvedArtist;
      final updatedItem = library[index].copyWith(
        title: title,
        artist: resolvedArtist,
        genre: existing.genre ?? library[index].genre,
      );
      _replaceLibraryItem(updatedItem);
    }
    return true;
  }

  Future<int> bulkFixArtistMetadata({
    void Function(int done, int total)? onProgress,
  }) async {
    if (!_metadataGodAvailable) {
      debugPrint('bulkFixArtistMetadata: native tag write unavailable on this '
          'platform; nothing to do');
      return 0;
    }
    final targets = library
        .where((item) =>
            item.type == MediaType.audio && item.resolvedArtist.isEmpty)
        .toList();
    var processed = 0;
    var changedCount = 0;
    for (final item in targets) {
      if (_disposed) break;
      final resolvedPath = await _resolveLocalPath(item.path);
      if (resolvedPath.trim().isEmpty ||
          resolvedPath.startsWith('content://')) {
        processed++;
        if (onProgress != null) onProgress(processed, targets.length);
        continue;
      }
      final file = File(resolvedPath);
      if (!await file.exists()) {
        processed++;
        if (onProgress != null) onProgress(processed, targets.length);
        continue;
      }

      try {
        await ensureMetadataGod();
        final meta = await MetadataGod.readMetadata(file: resolvedPath);
        final hasArtist = (meta.artist?.trim().isNotEmpty == true) ||
            (meta.albumArtist?.trim().isNotEmpty == true);
        if (hasArtist) {
          processed++;
          if (onProgress != null) onProgress(processed, targets.length);
          continue;
        }

        final resolvedArtist = await resolveArtistAsync(meta, item.path);
        if (resolvedArtist.isEmpty) {
          processed++;
          if (onProgress != null) onProgress(processed, targets.length);
          continue;
        }

        final title = meta.title?.trim().isNotEmpty == true
            ? meta.title!.trim()
            : (item.title?.trim().isNotEmpty == true
                ? item.title!.trim()
                : _titleFromFilename(resolvedPath).isNotEmpty
                    ? _titleFromFilename(resolvedPath)
                    : _displayNameForMetadata(item.path));

        await MetadataGod.writeMetadata(
          file: resolvedPath,
          metadata: Metadata(
            title: title,
            artist: resolvedArtist,
            albumArtist: resolvedArtist,
            album: meta.album,
            genre: meta.genre,
            picture: meta.picture,
            trackNumber: meta.trackNumber,
            trackTotal: meta.trackTotal,
            discNumber: meta.discNumber,
            discTotal: meta.discTotal,
            year: meta.year,
            durationMs: meta.durationMs,
            fileSize: meta.fileSize,
          ),
        );

        final index = library.indexWhere((entry) => entry.path == item.path);
        if (index >= 0) {
          _artistCache[item.path] = resolvedArtist;
          final updatedItem = library[index].copyWith(
            title: title,
            artist: resolvedArtist,
            genre: meta.genre ?? library[index].genre,
          );
          _replaceLibraryItem(updatedItem);
        }
        changedCount++;
      } catch (e) {
        debugPrint('bulkFixArtist failed for ${item.path}: $e');
      }
      processed++;
      if (onProgress != null) onProgress(processed, targets.length);
    }
    return changedCount;
  }

  // --- Video thumbnail generation -------------------------------------------

  Future<Uint8List?> _generateVideoThumbnail(String filePath) async {
    final resolved = await _resolveLocalPath(filePath);

    // Strategy 1: video_thumbnail plugin.
    // The `video_thumbnail` plugin is not implemented on desktop platforms
    // (Windows/Linux/macOS) in this project.
    try {
      if (!kIsWeb &&
          (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
        // Skip video_thumbnail on desktop.
      } else {
        try {
          final snap = await VideoThumbnail.thumbnailData(
            video: resolved,
            imageFormat: ImageFormat.JPEG,
            maxWidth: 256,
            quality: 60,
          );
          if (snap != null && snap.length >= 64) {
            return await _transcodeToSafePng(snap, mimeType: 'image/jpeg');
          }
        } on MissingPluginException catch (_) {
          // Plugin not available on this platform - ignore and continue.
          debugPrint(
              'video_thumbnail plugin missing on this platform for $resolved');
        }
      }
    } catch (e) {
      debugPrint('video_thumbnail error for $resolved: $e');
    }

    // Strategy 2: media_kit screenshot.
    // On Windows this can destabilize the app in bulk scans. Use FFmpeg instead.
    if (!Platform.isWindows && _useMediaKit && _thumbPlayer != null) {
      try {
        await _thumbLock.acquire();
        if (_disposed) return null;

        await _thumbPlayer!.setVolume(0);
        final now = DateTime.now();
        if (_lastThumbOpenTime != null &&
            now.difference(_lastThumbOpenTime!).inMilliseconds < 800) {
          debugPrint('Skipping rapid thumb open - too soon');
        } else {
          _lastThumbOpenTime = now;
          await _openMediaWithFallback(_thumbPlayer!, filePath, play: false);
        }

        Duration? dur;
        try {
          dur = await _thumbPlayer!.stream.duration
              .firstWhere((d) => d.inMilliseconds > 0)
              .timeout(const Duration(seconds: 5));
        } catch (_) {}
        if (dur != null && dur.inMilliseconds > 0) {
          await _thumbPlayer!.seek(Duration(
              milliseconds:
                  (dur.inMilliseconds * 0.1).round().clamp(0, 15000)));
        }

        await Future.delayed(const Duration(milliseconds: 800));
        if (_disposed) return null;

        final snap = await _thumbPlayer!.screenshot();
        if (snap != null && snap.length >= 64) {
          return await _transcodeToSafePng(snap);
        }
      } catch (e) {
        debugPrint('screenshot error for $filePath: $e');
      } finally {
        _thumbLock.release();
      }
    }

    // Strategy 3: fallback to ffmpeg if available (desktop only).
    return await _generateVideoThumbnailWithFfmpeg(resolved);
  }

  /// Wrapper that guarantees only one thumbnail generation runs at a time.
  Future<Uint8List?> _generateVideoThumbnailSafe(String filePath) async {
    await _thumbLock.acquire();
    if (Platform.isWindows) {
      // Frames taken inside the app crashed it on Windows; FFmpeg takes them
      // in a process of its own, so a video no longer shows as a grey tile.
      try {
        if (_disposed) return null;
        return await _generateVideoThumbnailWithFfmpeg(
            await _resolveLocalPath(filePath));
      } finally {
        _thumbLock.release();
      }
    }
    
    try {
      if (_disposed) return null;
      return await _generateVideoThumbnail(filePath);
    } finally {
      _thumbLock.release();
    }
  }

  Future<Uint8List?> _generateVideoThumbnailWithFfmpeg(String filePath) async {
    try {
      final ffmpeg = FfmpegService();
      final ffmpegPath = await ffmpeg.resolveAvailablePath(null);
      if (ffmpegPath == null) return null;

      final dir = await _getThumbCacheDir();
      final outPath =
          '${dir.path}${Platform.pathSeparator}${_thumbCacheKey(filePath)}.png';
      final outputFile = File(outPath);

      // 15 seconds in: at one second most films are still black. A shorter
      // video has no frame there, so then one second in.
      for (final at in const ['00:00:15', '00:00:01']) {
        final args = [
          '-y',
          '-ss',
          at,
          '-i',
          filePath,
          '-frames:v',
          '1',
          '-vf',
          'scale=256:-1',
          outPath,
        ];
        await ffmpeg.run(args, ffmpegPath: ffmpegPath);
        if (await outputFile.exists()) break;
      }
      if (!await outputFile.exists()) return null;
      final bytes = await outputFile.readAsBytes();
      if (bytes.length < 64) return null;
      return await _transcodeToSafePng(bytes, mimeType: 'image/png');
    } catch (e) {
      debugPrint('ffmpeg thumbnail error for $filePath: $e');
    }
    return null;
  }

  // --- Helpers --------------------------------------------------------------

  Future<String> _resolveLocalPath(String path) async {
    if (path.startsWith('content://')) {
      final copied = await PlatformDirs.copyToTemp(path);
      return copied ?? path;
    }
    return path;
  }

  String _toUri(String path) {
    if (path.startsWith('file://') ||
        path.startsWith('http') ||
        path.startsWith('content://')) {
      return path;
    }
    if (!kIsWeb && Platform.isWindows) {
      return Uri.file(path, windows: true).toString();
    }
    return Uri.file(path).toString();
  }

  // Try multiple URI formats to improve compatibility with Android file paths
  // (spaces, special characters, and plugins that expect different schemes).
  Future<void> _openMediaWithFallback(Player player, String path,
      {bool play = false}) async {
    final tried = <String>{};
    final candidates = <String>[];
    try {
      candidates.add(_toUri(path));
    } catch (_) {}
    try {
      // raw file:// prefix
      if (!path.startsWith('file://')) candidates.add('file://$path');
    } catch (_) {}
    try {
      // encoded path
      final encoded = Uri.file(path).toString();
      if (!candidates.contains(encoded)) candidates.add(encoded);
    } catch (_) {}
    try {
      // fallback to plain path
      if (!candidates.contains(path)) candidates.add(path);
    } catch (_) {}

    for (final uri in candidates) {
      if (tried.contains(uri)) continue;
      tried.add(uri);
      try {
        await player.open(Media(uri), play: play);
        if (_effectiveSpeed != 1.0) await player.setRate(_effectiveSpeed);
        return;
      } catch (e) {
        debugPrint('media open failed for $uri: $e');
        // try next
      }
    }
    // If all attempts failed, finally try the original and let caller handle the error
    try {
      await player.open(Media(_toUri(path)), play: play);
    } catch (e) {
      rethrow;
    }
  }

  Future<void> _handleMalformedMedia(
    String path,
    Object error, {
    String context = 'playback',
  }) async {
    if (_disposed) return;
    if (_ignoredBrokenMediaPaths.contains(path)) return;
    _ignoredBrokenMediaPaths.add(path);

    debugPrint('Malformed media detected in $context for $path: $error');

    if (!path.startsWith('content://') &&
        !path.startsWith('http://') &&
        !path.startsWith('https://')) {
      try {
        final file = File(path);
        if (await file.exists()) {
          await file.delete();
          debugPrint('Deleted malformed media file: $path');
        }
      } catch (e) {
        debugPrint('Unable to delete malformed media file $path: $e');
      }
    }

    final index = library.indexWhere((item) => item.path == path);
    if (index < 0) {
      _scheduleNotify();
      return;
    }

    final wasCurrent = index == currentIndex;
    library.removeAt(index);
    _rebaseStateAfterRemoval(index);

    if (library.isEmpty) {
      await _stopPlaybackBestEffort();
      currentIndex = 0;
      position = Duration.zero;
      duration = null;
      _folderItemCount = 0;
      _emitPositionUiState();
      _scheduleNotify();
      return;
    }

    if (wasCurrent) {
      currentIndex = index.clamp(0, library.length - 1);
      final generation = ++_loadGeneration;
      unawaited(_loadCurrent(currentIndex, generation));
    }
    _scheduleNotify();
  }

  Future<void> _disposeAndroidController() async {
    if (_androidController == null) return;
    if (_androidListener != null) {
      _androidController!.removeListener(_androidListener!);
      _androidListener = null;
    }
    try {
      await _androidController!.dispose();
    } catch (_) {}
    _androidController = null;
  }

  @override
  void dispose() {
    _disposed = true;
    _levelFadeTimer?.cancel();
    _watchPublishTimer?.cancel();
    _watchPublishTimer = null;
    _watchPartySub?.cancel();
    _watchPartySub = null;
    unawaited(watchParty.dispose());
    _watchPartyNotices.close();
    _resumed.close();
    _sleepTimer?.cancel();
    subtitleLine.dispose();
    _seekDebounceTimer?.cancel();
    _seekDebounceTimer = null;
    _positionUiController.close();
    _dirWatcher?.cancel();
    for (final sub in _subs) {
      try {
        sub.cancel();
      } catch (_) {}
    }
    _subs.clear();
    for (final sub in _mkSubs) {
      try {
        sub.cancel();
      } catch (_) {}
    }
    _mkSubs.clear();
    if (_audio != null) {
      try {
        _audio!.dispose();
      } catch (_) {}
    }
    if (_useMediaKit) {
      try {
        _mkPlayer?.stop();
      } catch (_) {}
      try {
        _mkPlayer?.dispose();
      } catch (_) {}
      try {
        _thumbPlayer?.stop();
      } catch (_) {}
      try {
        _thumbPlayer?.dispose();
      } catch (_) {}
      try {
        _audioMkPlayer?.stop();
      } catch (_) {}
      try {
        _audioMkPlayer?.dispose();
      } catch (_) {}
    }
    _disposeAndroidController();
    super.dispose();
  }

  /// Plays a file opened from outside the app: "Open with" or a double-click
  /// in Explorer or Finder, or a file manager on a phone. A file in the
  /// library plays from there. Any other plays without being added to it,
  /// shown the way a Watch Together stream is. [path] may be an Android
  /// content:// address; [name] is then its file name.
  Future<void> openExternalFile(String path,
      {required String name, required bool isVideo}) async {
    await _mkPlayersReady;
    if (_disposed) return;
    final index = library.indexWhere((item) => item.path == path);
    if (index >= 0) {
      await select(index);
      return;
    }
    _commitCurrentPlayStats();
    final fileName = name.isNotEmpty ? name : p.basename(path);
    final stream = RoomStream(
      mediaKey: fileName,
      url: path,
      title: p.basenameWithoutExtension(fileName),
      type: isVideo ? MediaType.video : MediaType.audio,
      openedFile: true,
    );
    _roomStream = stream;
    notifyListeners();
    unawaited(_describeOpenedFile(stream));
    await playFileDirect(path, fromRoom: true);
  }

  /// Reads the title, artist and cover of a file opened from outside the
  /// app, so it shows like a library song instead of by its file name.
  Future<void> _describeOpenedFile(RoomStream stream) async {
    String? title;
    String? artist;
    Uint8List? cover;
    try {
      // A video opened from an Android file manager would be copied whole
      // just to read its tags; its name is enough.
      final local = !stream.url.startsWith('content://');
      if (stream.type == MediaType.audio || local) {
        final resolved = await _resolveLocalPath(stream.url);
        if (stream.type == MediaType.audio) {
          final tag = await _readLocalTag(resolved);
          final tagTitle = (tag?.title as Object?)?.toString().trim();
          if (tagTitle != null && tagTitle.isNotEmpty) title = tagTitle;
          final tagArtist = resolveArtist(tag, resolved);
          if (tagArtist.isNotEmpty) artist = tagArtist;
          final pictures =
              readMetadata(File(resolved), getImage: true).pictures;
          for (final picture in pictures) {
            if (picture.bytes.isEmpty) continue;
            cover = await _transcodeToSafePng(picture.bytes,
                mimeType: picture.mimetype);
            if (cover != null) break;
          }
        } else {
          cover = await _generateVideoThumbnailSafe(resolved);
        }
      }
    } catch (e) {
      debugPrint('Could not read the tags of ${stream.url}: $e');
    }
    // Something else may be playing by now.
    if (_disposed || !identical(_roomStream, stream)) return;
    if (title == null && artist == null && cover == null) return;
    _roomStream =
        stream.withDetails(title: title, artist: artist, thumbnailData: cover);
    _updateMediaNotification(_roomStream!.item);
    notifyListeners();
  }

  /// The file opened from outside the app is in the library now (its folder
  /// was just loaded): it becomes that library song, still playing, with the
  /// library's controls. Returns whether it did.
  bool adoptOpenedFile() {
    final stream = _roomStream;
    if (stream == null || !stream.openedFile) return false;
    final idx = library.indexWhere((m) => m.path == stream.url);
    if (idx < 0) return false;
    _roomStream = null;
    currentIndex = idx;
    _statsCommittedPosition = position;
    _recordHistorySelection(idx, fromHistory: false);
    notifyListeners();
    unawaited(requestThumbnailForIndex(idx));
    return true;
  }

  /// Immediately play a file by its filesystem path. This bypasses any
  /// id/index-based indirection so taps reliably play the exact file.
  Future<void> playFileDirect(String path, {bool fromRoom = false}) async {
    if (_disposed) return;
    if (!fromRoom) _roomStream = null;

    // Prevent pending debounce seeks from a previously selected track from
    // being applied after direct file selection.
    _resetSeekInteractionState();

    unawaited(_loadSubtitlesFor(path));

    // Try to find a library index for UI bookkeeping; not required to play.
    final idx = library.indexWhere((m) => m.path == path);
    if (idx >= 0) {
      currentIndex = idx;
      _resumeCheckPath = path;
      notifyListeners();
      // Its cover, for the now-playing card: covers otherwise load as their
      // library card comes on screen, which on a phone it may not be.
      unawaited(requestThumbnailForIndex(idx));
    } else if (_roomStream?.openedFile ?? false) {
      // A film opened from outside the library opens where it was left too.
      _resumeCheckPath = path;
    }

    // Bump generation to cancel any in-flight _loadCurrent calls.
    final generation = ++_loadGeneration;

    // Stop existing playback first (best-effort).
    if (_audio != null) {
      try {
        await _safeStopAudio();
      } catch (_) {}
    }
    if (_audioMkPlayer != null) {
      try {
        await _audioMkPlayer!.stop();
      } catch (_) {}
    }
    if (_useMediaKit && _mkPlayer != null) {
      try {
        await _mkPlayer!.stop();
      } catch (_) {}
    }
    await _disposeAndroidController();

    if (generation != _loadGeneration) return;

    // Decide audio vs video using library entry if available, otherwise use
    // extension heuristic.
    MediaType type = MediaType.audio;
    final roomStream = _roomStream;
    if (fromRoom && roomStream != null) {
      type = roomStream.type;
    } else if (idx >= 0) {
      type = library[idx].type;
    } else {
      final ext = p.extension(path).toLowerCase();
      final videoExts = {
        '.mp4',
        '.mkv',
        '.avi',
        '.webm',
        '.mov',
        '.wmv',
        '.flv',
        '.m4v'
      };
      if (videoExts.contains(ext)) type = MediaType.video;
    }

    try {
      if (type == MediaType.audio) {
        if (_useMediaKit && _audioMkPlayer != null) {
          await _audioLock.acquire();
          // Use the dedicated media_kit audio-only player on desktop to avoid
          // reusing the video player's texture and to keep audio streams
          // consistent with _loadCurrent.
          try {
            final now = DateTime.now();
            if (_lastMkOpenTime != null &&
                now.difference(_lastMkOpenTime!).inMilliseconds < 350) {
              debugPrint('Skipping rapid audioMk open - too soon');
            } else {
              _lastMkOpenTime = now;
              await _openMediaWithFallback(_audioMkPlayer!, path, play: true);
            }
            await _audioMkPlayer!.setVolume(
                _mkVolume);
            duration = await _audioMkPlayer!.stream.duration
                .firstWhere((d) => d.inMilliseconds > 0)
                .timeout(const Duration(seconds: 1),
                    onTimeout: () => Duration.zero);
            position = Duration.zero;
          } catch (e) {
            debugPrint(
                'playFileDirect media_kit audio load error for $path: $e');
            await _handleMalformedMedia(path, e,
                context: 'direct media_kit audio load');
          } finally {
            _audioLock.release();
          }
        } else {
          // Use just_audio on mobile/Android where media_kit isn't used.
          // Use a microtask to ensure we run on the main isolate thread.
          if (_audio != null) {
            await Future.microtask(() async {
              try {
                final local = await _resolveLocalPath(path);
                if (local.startsWith('http') ||
                    local.startsWith('content://')) {
                  await _audio!.setUrl(local);
                } else {
                  await _audio!.setFilePath(local);
                }
                await _audio!.setVolume(_audioPlayerVolume);
                duration = _audio!.duration;
                position = Duration.zero;
                _playJustAudio();
                if (idx >= 0 && idx < library.length) {
                  _recordPlayStart(library[idx]);
                }
                if (idx >= 0) _updateMediaNotification(library[idx]);
              } catch (e) {
                debugPrint('playFileDirect audio load error for $path: $e');
                await _handleMalformedMedia(path, e,
                    context: 'direct audio load');
              }
            });
          }
        }
      } else {
        // Video: prefer media_kit on supported platforms.
        if (_useMediaKit && _mkPlayer != null) {
          final now = DateTime.now();
          if (_lastMkOpenTime != null &&
              now.difference(_lastMkOpenTime!).inMilliseconds < 350) {
            debugPrint('Skipping rapid mk open (playFileDirect) - too soon');
          } else {
            _lastMkOpenTime = now;
            await _openMediaWithFallback(_mkPlayer!, path, play: true);
          }
          await _mkPlayer!.setVolume(
              _mkVolume);
          if (idx >= 0 && idx < library.length) {
            _recordPlayStart(library[idx]);
          }
        } else {
          // Android fallback
          final loaded = await _loadAndroidVideo(path, generation);
          if (loaded && idx >= 0 && idx < library.length) {
            _recordPlayStart(library[idx]);
          }
        }
      }
    } catch (e) {
      debugPrint('playFileDirect failed for $path: $e');
      await _handleMalformedMedia(path, e, context: 'direct playback');
    }
  }
}

// --- Helper types for the All tab --------------------------------------------

enum _AllTabKind { header, song }

class _AllTabItem {
  final _AllTabKind kind;
  final String? headerText;
  final MapEntry<int, MediaItem>? entry;

  const _AllTabItem.header(this.headerText)
      : kind = _AllTabKind.header,
        entry = null;

  _AllTabItem.song(this.entry)
      : kind = _AllTabKind.song,
        headerText = null;
}

// --- Persistent video widget --------------------------------------------------

/// The video, its subtitles, and the one set of controls that goes with it
/// (issue #41: the video had media_kit's own controls on top of the
/// player's, so two play buttons, two seek bars, two volume sliders and two
/// fullscreen buttons that looked the same and did different things).
///
/// Where the now-playing card is on screen under the video (a wide window)
/// the card is the controls, and the video only offers its two views on
/// hover: large (the video fills the player, the window stays as it is)
/// and full screen. Everywhere else (a phone, the large view, full screen)
/// the controls are over the video, and hide while it plays.
class _VideoStage extends StatefulWidget {
  final PlayerState state;
  final VideoController? mkController;
  final VideoPlayerController? androidController;
  final bool ready;

  /// The player's own controls over the video.
  final bool transportControls;
  final bool largeView;
  final bool fullScreen;
  final VoidCallback onToggleLargeView;
  final VoidCallback onToggleFullScreen;
  final String Function(Duration) formatDur;

  const _VideoStage({
    required this.state,
    required this.mkController,
    required this.androidController,
    required this.ready,
    required this.transportControls,
    required this.largeView,
    required this.fullScreen,
    required this.onToggleLargeView,
    required this.onToggleFullScreen,
    required this.formatDur,
  });

  @override
  State<_VideoStage> createState() => _VideoStageState();
}

class _VideoStageState extends State<_VideoStage> {
  bool _controlsShown = true;
  bool _hovering = false;
  Timer? _hideTimer;
  final FocusNode _focus = FocusNode(debugLabel: 'video stage');

  bool get _immersive => widget.largeView || widget.fullScreen;

  Size? _prevSize;
  bool _recreateScheduled = false;

  /// media_kit's texture can stop showing after the window grows a lot
  /// (maximized) on some platforms; Windows is fine.
  void _maybeScheduleRecreate(Size size) {
    final prev = _prevSize;
    _prevSize = size;
    if (prev == null || Platform.isWindows) return;
    final oldArea = prev.width * prev.height;
    final newArea = size.width * size.height;
    if (!_recreateScheduled && oldArea > 0 && newArea / oldArea > 2.0) {
      _recreateScheduled = true;
      WidgetsBinding.instance.addPostFrameCallback((_) async {
        try {
          await widget.state.safeRecreateMkPlayer();
        } catch (e) {
          debugPrint('recreate scheduled failed: $e');
        } finally {
          Future.delayed(const Duration(seconds: 2), () {
            _recreateScheduled = false;
          });
        }
      });
    }
  }

  @override
  void initState() {
    super.initState();
    _scheduleHide();
    if (_immersive) _focus.requestFocus();
  }

  @override
  void didUpdateWidget(covariant _VideoStage old) {
    super.didUpdateWidget(old);
    if (_immersive && !(old.largeView || old.fullScreen)) {
      _focus.requestFocus();
    }
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _focus.dispose();
    super.dispose();
  }

  void _show() {
    if (!_controlsShown) setState(() => _controlsShown = true);
    _scheduleHide();
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 3), () {
      if (mounted && widget.state.isPlaying) {
        setState(() => _controlsShown = false);
      }
    });
  }

  void _seekBy(int seconds) {
    final state = widget.state;
    final total = state.duration ?? Duration.zero;
    var target = state.position + Duration(seconds: seconds);
    if (target < Duration.zero) target = Duration.zero;
    if (total > Duration.zero && target > total) target = total;
    unawaited(state.seek(target));
    _show();
  }

  void _escape() {
    if (widget.fullScreen) {
      widget.onToggleFullScreen();
    } else if (widget.largeView) {
      widget.onToggleLargeView();
    }
  }

  Widget _video() {
    if (widget.mkController != null) {
      return Video(
        controller: widget.mkController!,
        // The player's controls are the only ones, and it shows the
        // subtitles itself, for songs too.
        controls: NoVideoControls,
        subtitleViewConfiguration:
            const SubtitleViewConfiguration(visible: false),
      );
    }
    final android = widget.androidController;
    if (android != null) {
      return ValueListenableBuilder<VideoPlayerValue>(
        valueListenable: android,
        builder: (_, val, __) => val.isInitialized
            ? AspectRatio(
                aspectRatio: val.aspectRatio, child: VideoPlayer(android))
            : Center(
                child: CircularProgressIndicator(
                    color: _PlayerTheme.accent(context))),
      );
    }
    return Center(
        child: CircularProgressIndicator(color: _PlayerTheme.accent(context)));
  }

  @override
  Widget build(BuildContext context) {
    final state = widget.state;
    final mq = MediaQuery.of(context);
    _maybeScheduleRecreate(mq.size);
    final shown = _controlsShown || !state.isPlaying;
    final cs = Theme.of(context).colorScheme;
    // Keep controls legible on a bright frame, regardless of the app theme.
    final dark = Theme.of(context).copyWith(
      colorScheme: ColorScheme.fromSeed(
        seedColor: cs.primary,
        brightness: Brightness.dark,
        contrastLevel: 0.5,
      ),
      iconTheme: const IconThemeData(color: Colors.white),
    );

    final stage = Stack(
      children: [
        Positioned.fill(
          child: ColoredBox(
            color: _immersive ? Colors.black : cs.surface,
            child: widget.ready
                ? Center(child: _video())
                : Center(
                    child: CircularProgressIndicator(
                        color: _PlayerTheme.accent(context))),
          ),
        ),
        Positioned(
          left: 16,
          right: 16,
          bottom: widget.transportControls && shown ? 120 : 20,
          child: _SubtitleText(state: state, large: _immersive),
        ),
        if (widget.transportControls && _immersive)
          Positioned(
            top: 0,
            left: 0,
            right: 0,
            child: _fade(
              shown,
              Theme(data: dark, child: _topBar(context, mq)),
            ),
          ),
        if (widget.transportControls)
          Positioned(
            left: 0,
            right: 0,
            bottom: 0,
            child: _fade(
              shown,
              Theme(data: dark, child: _controlBar(context, mq)),
            ),
          )
        else
          // The card under the video has the controls: here only the views.
          Positioned(
            right: 8,
            bottom: 8,
            child: _fade(
              _hovering || !state.isPlaying,
              Theme(
                data: dark,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: dark.colorScheme.scrim.withValues(alpha: 0.72),
                    borderRadius: BorderRadius.circular(24),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: _viewButtons(context),
                  ),
                ),
              ),
            ),
          ),
      ],
    );

    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.space): () {
          unawaited(state.togglePlay());
          _show();
        },
        const SingleActivator(LogicalKeyboardKey.arrowLeft): () => _seekBy(-5),
        const SingleActivator(LogicalKeyboardKey.arrowRight): () => _seekBy(5),
        const SingleActivator(LogicalKeyboardKey.keyF):
            widget.onToggleFullScreen,
        const SingleActivator(LogicalKeyboardKey.keyC): () {
          if (state.hasSubtitles) {
            unawaited(state.setSubtitlesOn(!state.subtitlesOn));
          }
        },
        const SingleActivator(LogicalKeyboardKey.escape): _escape,
      },
      child: Focus(
        focusNode: _focus,
        child: MouseRegion(
          onEnter: (_) => setState(() => _hovering = true),
          onExit: (_) => setState(() => _hovering = false),
          onHover: (_) => _show(),
          cursor: _immersive && !shown
              ? SystemMouseCursors.none
              : MouseCursor.defer,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTapUp: (details) {
              _focus.requestFocus();
              final mouse = details.kind == PointerDeviceKind.mouse;
              if (mouse || !widget.transportControls) {
                // A click plays and pauses, as on any video site.
                unawaited(state.togglePlay());
                _show();
              } else if (shown) {
                // A touch shows the controls, a second one hides them.
                setState(() => _controlsShown = false);
              } else {
                _show();
              }
            },
            onDoubleTap: widget.onToggleFullScreen,
            child: stage,
          ),
        ),
      ),
    );
  }

  Widget _fade(bool visible, Widget child) => AnimatedOpacity(
        opacity: visible ? 1 : 0,
        duration: const Duration(milliseconds: 200),
        child: IgnorePointer(ignoring: !visible, child: child),
      );

  List<Widget> _viewButtons(BuildContext context) {
    final l10n = context.l10n;
    return [
      if (!widget.fullScreen)
        IconButton(
          icon: Icon(widget.largeView
              ? Icons.close_fullscreen_rounded
              : Icons.open_in_full_rounded),
          tooltip: widget.largeView ? l10n.exitLargeView : l10n.largeView,
          onPressed: widget.onToggleLargeView,
        ),
      IconButton(
        icon: Icon(widget.fullScreen
            ? Icons.fullscreen_exit_rounded
            : Icons.fullscreen_rounded),
        tooltip: widget.fullScreen ? l10n.exitFullscreen : l10n.fullscreen,
        onPressed: widget.onToggleFullScreen,
      ),
    ];
  }

  Widget _topBar(BuildContext context, MediaQueryData mq) {
    final item = widget.state.nowPlayingItem;
    final title = item == null
        ? ''
        : (item.title ?? p.basenameWithoutExtension(item.path));
    return Container(
      padding: EdgeInsets.fromLTRB(
          mq.padding.left + 4, mq.padding.top + 4, mq.padding.right + 16, 4),
      color: Theme.of(context).colorScheme.scrim.withValues(alpha: 0.8),
      child: Row(
        children: [
          IconButton(
            icon: const Icon(Icons.arrow_back_rounded),
            tooltip: widget.fullScreen
                ? context.l10n.exitFullscreen
                : context.l10n.exitLargeView,
            onPressed: _escape,
          ),
          const SizedBox(width: 4),
          Expanded(
            child: Text(
              title,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                  color: Colors.white,
                  fontSize: 16,
                  fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }

  Widget _controlBar(BuildContext context, MediaQueryData mq) {
    final state = widget.state;
    final item = state.nowPlayingItem;
    final narrow = mq.size.width < 600;
    return Container(
      padding: EdgeInsets.fromLTRB(
          mq.padding.left + 4, 8, mq.padding.right + 4, mq.padding.bottom + 4),
      color: Theme.of(context).colorScheme.scrim.withValues(alpha: 0.8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _PositionWidget(
            state: state,
            formatDur: widget.formatDur,
            loopSections: item == null
                ? const []
                : state.loopSettingsFor(item.path).sections,
          ),
          Row(
            children: [
              IconButton(
                tooltip: context.l10n.previous,
                icon: const Icon(Icons.skip_previous_rounded),
                onPressed: () => state.previous(only: state.activeTabFilter),
              ),
              _PlayPauseButton(
                playing: state.isPlaying,
                onPressed: () {
                  unawaited(state.togglePlay());
                  _show();
                },
              ),
              IconButton(
                tooltip: context.l10n.next,
                icon: const Icon(Icons.skip_next_rounded),
                onPressed: () => state.next(only: state.activeTabFilter),
              ),
              if (!narrow) ...[
                const SizedBox(width: 8),
                const Icon(Icons.volume_up_rounded, size: 20),
                SizedBox(
                  width: 120,
                  child: Slider(
                    value: state.volume,
                    onChanged: (v) {
                      state.setVolume(v);
                      _show();
                    },
                  ),
                ),
              ],
              const Spacer(),
              if (state.hasSubtitles)
                IconButton(
                  icon: Icon(state.subtitlesOn
                      ? Icons.closed_caption_rounded
                      : Icons.closed_caption_disabled_rounded),
                  tooltip: context.l10n.subtitles,
                  onPressed: () =>
                      unawaited(state.setSubtitlesOn(!state.subtitlesOn)),
                ),
              ..._viewButtons(context),
            ],
          ),
        ],
      ),
    );
  }
}

/// The subtitle line showing now, over the video or under a song.
class _SubtitleText extends StatelessWidget {
  final PlayerState state;
  final bool large;

  /// Over a video: white on a dark box. Under a song (lyrics, mostly): in
  /// the theme's colour, fading from line to line, with room for two lines
  /// kept so the card doesn't jump between them.
  final bool overVideo;

  const _SubtitleText(
      {required this.state, this.large = false, this.overVideo = true});

  @override
  Widget build(BuildContext context) {
    if (!overVideo) return _underSong(context);
    return ValueListenableBuilder<String?>(
      valueListenable: state.subtitleLine,
      builder: (context, line, _) {
        if (line == null) return const SizedBox.shrink();
        return LayoutBuilder(
          builder: (context, constraints) {
            final size = large
                ? (constraints.maxWidth / 52).clamp(18.0, 34.0)
                : (constraints.maxWidth / 50).clamp(14.0, 22.0);
            return Center(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: Colors.black.withValues(alpha: 0.62),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Padding(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  child: Text(
                    line,
                    textAlign: TextAlign.center,
                    style: TextStyle(
                      color: Colors.white,
                      fontSize: size,
                      height: 1.25,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _underSong(BuildContext context) {
    final color = _PlayerTheme.accent(context);
    return LayoutBuilder(builder: (context, constraints) {
      final size = (constraints.maxWidth / 32).clamp(15.0, 20.0);
      final lineHeight = MediaQuery.textScalerOf(context).scale(size) * 1.3;
      return SizedBox(
        height: lineHeight * 2 + 4,
        child: ValueListenableBuilder<String?>(
          valueListenable: state.subtitleLine,
          builder: (context, line, _) => AnimatedSwitcher(
            duration: const Duration(milliseconds: 250),
            child: Text(
              line ?? '',
              key: ValueKey(line),
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: color,
                fontSize: size,
                height: 1.3,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
      );
    });
  }
}

// --- Theme constants ----------------------------------------------------------

/// Player colours, all derived from the active [ColorScheme].
///
/// These used to be hard-coded (a fixed blue accent and fixed tile greys),
/// which is why the support colour never reached the player bar, its sliders
/// or its progress indicators (issue #7).
abstract class _PlayerTheme {
  static Color accent(BuildContext context) =>
      Theme.of(context).colorScheme.primary;

  static Color accentDim(BuildContext context) =>
      Theme.of(context).colorScheme.primary.withValues(alpha: 0.2);

  static Color tileBg(BuildContext context) =>
      Theme.of(context).colorScheme.surfaceContainerHigh;

  static Color text(BuildContext context) =>
      Theme.of(context).colorScheme.onSurface;

  static Color sub(BuildContext context) =>
      Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.72);
}

// --- Root screen --------------------------------------------------------------

class PlayerScreen extends StatefulWidget {
  const PlayerScreen({super.key});

  /// Whether a video fills the window (large view or full screen): the
  /// app's own bars, side panel and banners make way for it.
  static final ValueNotifier<bool> immersive = ValueNotifier<bool>(false);

  /// [child], or nothing while a video fills the window.
  static Widget hiddenWhileImmersive(Widget child) =>
      ValueListenableBuilder<bool>(
        valueListenable: immersive,
        builder: (context, on, child) => on ? const SizedBox.shrink() : child!,
        child: child,
      );

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen>
    with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final TabController _tabController;
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  String _searchQuery = '';
  MediaSortOrder _sortOrder = MediaSortOrder.newestFirst;
  MediaType? _activeMediaType;
  final Set<String> _activeGenres = <String>{};
  bool _uiPrefsLoaded = false;
  bool _isFullScreen = false;
  // Whether this screen's own button put the window in full screen. Leaving
  // the screen undoes only that: full screen from F11 is the user's and
  // stays (going to Stats used to drop it).
  bool _fullScreenIsOurs = false;
  bool _searchEditing = false;

  /// The video fills the player; the window stays as it is.
  bool _largeView = false;
  AppController? _appController;
  StreamSubscription<WatchPartyNotice>? _watchPartyNoticeSub;
  StreamSubscription<Duration>? _resumedSub;

  bool get _usesNativeWindowFullscreen =>
      !kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS);

  // One scroll controller per tab to avoid cross-tab controller conflicts.
  final _scrollControllers = List.generate(4, (_) => ScrollController());

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _tabController = TabController(length: 4, vsync: this);
    _tabController.addListener(() {
      if (!_tabController.indexIsChanging) setState(() {});
    });
    if (_usesNativeWindowFullscreen) {
      unawaited(_syncFullscreenState());
    }
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final controller = context.read<AppController>();
    if (_appController != controller) {
      _appController?.onLibraryRefreshRequested = null;
      _appController = controller;
      _appController?.onLibraryRefreshRequested = () async {
        if (!mounted) return;
        await context.read<PlayerState>().reloadLibraryFromDisk();
      };
    }
    _listenForWatchPartyNotices(context.read<PlayerState>());
    _listenForResumes(context.read<PlayerState>());
    if (_uiPrefsLoaded) return;
    _uiPrefsLoaded = true;
    final prefs = context.read<PlayerState>().prefs;
    _sortOrder = MediaSortOrder.values[(prefs.getInt('player_sort_order') ?? 0)
        .clamp(0, MediaSortOrder.values.length - 1)];
    final mediaTypeFilter = prefs.getString('player_filter_media_type');
    _activeMediaType = switch (mediaTypeFilter) {
      'audio' => MediaType.audio,
      'video' => MediaType.video,
      _ => null,
    };
    _activeGenres
        .addAll(prefs.getStringList('player_filter_genres') ?? const []);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(_restoreLibraryFolder());
    });
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    super.didChangeAppLifecycleState(state);
    if (!mounted) return;
    unawaited(context.read<PlayerState>().onAppLifecycleChanged(state));
  }

  /// Surfaces Watch Together messages, such as the room moving to a file this
  /// device does not have. Without this the notice would go nowhere.
  void _listenForWatchPartyNotices(PlayerState player) {
    _watchPartyNoticeSub?.cancel();
    _watchPartyNoticeSub = player.watchPartyNotices.listen((message) {
      if (mounted) {
        Snack.show(context, message(context.l10n), level: SnackLevel.warning);
      }
    });
  }

  /// A long file opened where it was left says so, with the way back to
  /// its start.
  void _listenForResumes(PlayerState player) {
    _resumedSub?.cancel();
    _resumedSub = player.resumedAt.listen((at) {
      if (!mounted) return;
      Snack.show(
        context,
        context.l10n.continuedAt(_fmtDur(at)),
        actionLabel: context.l10n.startOver,
        onAction: () => unawaited(player.seek(Duration.zero)),
        duration: const Duration(seconds: 6),
      );
    });
  }

  @override
  void dispose() {
    PlayerScreen.immersive.value = false;
    _appController?.onLibraryRefreshRequested = null;
    _watchPartyNoticeSub?.cancel();
    _resumedSub?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    if (!_usesNativeWindowFullscreen || _fullScreenIsOurs) {
      unawaited(_exitFullScreen());
    }
    _tabController.dispose();
    _searchController.dispose();
    _searchFocusNode.dispose();
    for (final sc in _scrollControllers) {
      sc.dispose();
    }
    super.dispose();
  }

  void _startSearchEditing() {
    if (_searchEditing) return;
    setState(() => _searchEditing = true);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _searchFocusNode.requestFocus();
    });
  }

  void _stopSearchEditing() {
    if (!_searchEditing) return;
    setState(() => _searchEditing = false);
    _searchFocusNode.unfocus();
  }

  Future<void> _syncFullscreenState() async {
    if (!_usesNativeWindowFullscreen) return;
    try {
      final isFullScreen = await windowManager.isFullScreen();
      if (mounted && _isFullScreen != isFullScreen) {
        setState(() => _isFullScreen = isFullScreen);
      }
    } catch (_) {}
  }

  Future<void> _enterFullScreen() async {
    if (_isFullScreen) return;
    if (_usesNativeWindowFullscreen) {
      if (!await windowManager.isFullScreen()) {
        await toggleDesktopFullScreen();
        _fullScreenIsOurs = true;
      }
      await _syncFullscreenState();
      return;
    }
    _isFullScreen = true;
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    await SystemChrome.setPreferredOrientations([
      DeviceOrientation.landscapeLeft,
      DeviceOrientation.landscapeRight,
    ]);
  }

  Future<void> _exitFullScreen() async {
    if (_usesNativeWindowFullscreen) {
      _fullScreenIsOurs = false;
      try {
        if (await windowManager.isFullScreen()) {
          await toggleDesktopFullScreen();
        }
      } finally {
        await _syncFullscreenState();
      }
      return;
    }
    if (!_isFullScreen) return;
    _isFullScreen = false;
    await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
    await SystemChrome.setPreferredOrientations(DeviceOrientation.values);
  }

  void _toggleLargeView() {
    setState(() => _largeView = !_largeView);
  }

  Future<void> _toggleFullScreen() async {
    if (_isFullScreen) {
      await _exitFullScreen();
    } else {
      await _enterFullScreen();
    }
    if (mounted) {
      setState(() {});
    }
  }

  bool _matchesSearch(MediaItem item) {
    if (_searchQuery.isEmpty) return true;
    final q = _searchQuery.toLowerCase();
    final title =
        (item.title ?? p.basenameWithoutExtension(item.path)).toLowerCase();
    final artist = item.resolvedArtist.toLowerCase();
    return title.contains(q) || artist.contains(q);
  }

  List<MapEntry<int, MediaItem>> _sortAndFilterEntries(
    Iterable<MapEntry<int, MediaItem>> source,
    PlayerState state,
  ) {
    final filtered = source.where((entry) {
      final item = entry.value;
      if (!_matchesSearch(item)) return false;
      if (_activeMediaType != null && item.type != _activeMediaType) {
        return false;
      }
      if (_activeGenres.isNotEmpty) {
        final genres = (item.genre ?? '')
            .split(',')
            .map((value) => value.trim())
            .where((value) => value.isNotEmpty)
            .toSet();
        if (genres.intersection(_activeGenres).isEmpty) return false;
      }
      return true;
    }).toList();

    filtered.sort((a, b) {
      switch (_sortOrder) {
        case MediaSortOrder.oldestFirst:
          return (a.value.modifiedAt ?? DateTime.fromMillisecondsSinceEpoch(0))
              .compareTo(
                  b.value.modifiedAt ?? DateTime.fromMillisecondsSinceEpoch(0));
        case MediaSortOrder.titleAZ:
          return _sortTitleOf(a.value).compareTo(_sortTitleOf(b.value));
        case MediaSortOrder.titleZA:
          return _sortTitleOf(b.value).compareTo(_sortTitleOf(a.value));
        case MediaSortOrder.shortestDuration:
          return (a.value.duration ?? Duration.zero)
              .compareTo(b.value.duration ?? Duration.zero);
        case MediaSortOrder.mostPlayed:
          return b.value.playCount.compareTo(a.value.playCount);
        case MediaSortOrder.leastPlayed:
          return a.value.playCount.compareTo(b.value.playCount);
        case MediaSortOrder.recentlyPlayed:
          if (a.value.lastPlayedAt == null && b.value.lastPlayedAt == null) {
            return 0;
          }
          if (a.value.lastPlayedAt == null) return 1;
          if (b.value.lastPlayedAt == null) return -1;
          return b.value.lastPlayedAt!.compareTo(a.value.lastPlayedAt!);
        case MediaSortOrder.newestFirst:
          return (b.value.modifiedAt ?? DateTime.fromMillisecondsSinceEpoch(0))
              .compareTo(
                  a.value.modifiedAt ?? DateTime.fromMillisecondsSinceEpoch(0));
      }
    });
    return filtered;
  }

  String _sortTitleOf(MediaItem item) =>
      (item.title ?? p.basenameWithoutExtension(item.path)).toLowerCase();

  List<String> _availableGenres(PlayerState state) {
    final genres = <String>{};
    for (final item in state.library) {
      final raw = item.genre;
      if (raw == null || raw.trim().isEmpty) continue;
      for (final value in raw.split(',')) {
        final genre = value.trim();
        if (genre.isNotEmpty) genres.add(genre);
      }
    }
    final result = genres.toList()
      ..sort((a, b) => a.toLowerCase().compareTo(b.toLowerCase()));
    return result;
  }

  void _saveUiPrefs(PlayerState state) {
    final prefs = state.prefs;
    prefs.setInt('player_sort_order', _sortOrder.index);
    if (_activeMediaType == null) {
      prefs.remove('player_filter_media_type');
    } else {
      prefs.setString('player_filter_media_type',
          _activeMediaType == MediaType.audio ? 'audio' : 'video');
    }
    prefs.setStringList('player_filter_genres', _activeGenres.toList()..sort());
  }

  Future<void> _showFixAllMetadataDialog() async {
    final state = context.read<PlayerState>();
    final targets = state.library
        .where((item) =>
            item.type == MediaType.audio && item.resolvedArtist.isEmpty)
        .toList();
    if (targets.isEmpty) {
      Snack.show(context, context.l10n.noSongsNeedMetadataFixes,
          level: SnackLevel.info);
      return;
    }

    final progress = ValueNotifier<int>(0);
    final dialogFuture = showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (dialogContext) {
        return AlertDialog(
          title: Text(context.l10n.fixingMetadata),
          content: ValueListenableBuilder<int>(
            valueListenable: progress,
            builder: (context, done, _) {
              final total = targets.length;
              return Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  LinearProgressIndicator(
                    value: total == 0 ? null : done / total,
                  ),
                  const SizedBox(height: 12),
                  Text(context.l10n.songsProcessed(done, total)),
                ],
              );
            },
          ),
        );
      },
    );

    await Future<void>.delayed(Duration.zero);
    try {
      await state.bulkFixArtistMetadata(onProgress: (done, total) {
        progress.value = done;
      });
    } finally {
      progress.dispose();
      if (mounted && Navigator.of(context, rootNavigator: true).canPop()) {
        Navigator.of(context, rootNavigator: true).pop();
      }
    }
    await dialogFuture;
    if (mounted) {
      Snack.show(context, context.l10n.metadataFixesComplete, level: SnackLevel.info);
    }
  }

  /// Remembered so the library is back the next time the app opens. It used
  /// to start empty on every launch, and on a phone the button to open the
  /// folder again was tucked away in a menu.
  static const String _libraryFolderPrefsKey = 'player_library_folder';

  /// The folder being reopened quietly at startup, for the empty state.
  String? _restoringFolder;

  Future<void> _pickFolder() async {
    if (kIsWeb) return;
    String? dirPath;
    try {
      dirPath = await pickDirectoryPath(
        context,
        dialogTitle: context.l10n.selectMediaFolder,
      );
    } catch (e) {
      debugPrint('folder picker error: $e');
    }
    if (dirPath == null || !mounted) return;
    await _openFolder(dirPath);
  }

  /// Reopens the last library folder once per session, when the library is
  /// still empty. Silent: a folder that is gone or no longer readable simply
  /// leaves the empty library with its Open folder button.
  Future<void> _restoreLibraryFolder() async {
    final state = context.read<PlayerState>();
    if (state.libraryRestoreAttempted || state.library.isNotEmpty) return;
    state.libraryRestoreAttempted = true;
    final saved = state.prefs.getString(_libraryFolderPrefsKey)?.trim() ?? '';
    if (saved.isEmpty) return;
    await _openFolder(saved, quiet: true);
  }

  /// Scans [dirPath] into the library and remembers it. [quiet] is for the
  /// startup restore: no blocking dialog and no warnings.
  Future<bool> _openFolder(String dirPath, {bool quiet = false}) async {
    if (!mounted) return false;
    final navigator = Navigator.of(context, rootNavigator: true);
    if (quiet) {
      setState(() => _restoringFolder = dirPath);
    } else {
      // Show loading dialog while scanning folder (prevents UI freeze on large folders)
      unawaited(showDialog(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          title: Text(context.l10n.scanningFolder),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const CircularProgressIndicator(),
              const SizedBox(height: 16),
              Text(context.l10n.pleaseWait),
            ],
          ),
        ),
      ));
    }

    void finishLoading() {
      if (quiet) {
        if (mounted) setState(() => _restoringFolder = null);
      } else if (navigator.canPop()) {
        navigator.pop(); // Close loading dialog
      }
    }

    try {
      // Handle both regular filesystem paths and SAF URIs
      List<MediaItem> items = [];

      if (dirPath.startsWith('content://')) {
        // SAF tree URI - first ask native code whether this tree maps to a
        // real filesystem path (mounted USB/external). If so, scan the
        // filesystem for better performance. Otherwise fall back to the
        // native tree enumerator.
        final mapped = await PlatformDirs.getPathFromTreeUri(dirPath);
        if (mapped != null && mapped.isNotEmpty && mapped != dirPath) {
          items = await _scanFolderInBackground(mapped);
        }
        if (items.isEmpty) {
          // Native tree enumerator fallback
          items = await _scanMediaFromSAF(dirPath);
        }
      } else {
        // Regular filesystem path - scan in background to avoid UI freeze
        items = await _scanFolderInBackground(dirPath);
      }

      finishLoading();
      if (!mounted) return false;

      if (items.isEmpty) {
        if (!quiet) {
          Snack.show(context, context.l10n.noMediaFilesFoundFolder,
              level: SnackLevel.warning);
        }
        return false;
      }

      final state = context.read<PlayerState>();
      await state.setLibrary(items);
      await state.prefs.setString(_libraryFolderPrefsKey, dirPath);
      return true;
    } catch (e) {
      finishLoading();
      if (mounted && !quiet) {
        Snack.show(context, context.l10n.errorScanningFolder(e),
            level: SnackLevel.error);
      }
      debugPrint('folder scan error: $e');
      return false;
    }
  }

  /// Scans a SAF tree URI for media files using native Android API
  Future<List<MediaItem>> _scanMediaFromSAF(String treeUri) async {
    try {
      final entries = await PlatformDirs.listTree(treeUri);
      final mediaItems = <MediaItem>[];

      for (final entry in entries) {
        final uri = entry['uri'];
        final name = entry['name'] ?? '';
        final mime = entry['mimeType'] ?? '';
        if (uri == null || uri.isEmpty || name.isEmpty) continue;

        // Determine extension: prefer name-based extension, fallback to mimeType
        var ext = p.extension(name).toLowerCase();
        if (ext.isEmpty && mime.isNotEmpty) {
          if (mime.startsWith('audio/')) ext = '.mp3';
          if (mime.startsWith('video/')) ext = '.mp4';
        }
        if (!PlayerState._mediaExtensions.contains(ext)) continue;

        final isVideo = {
          '.mp4',
          '.mkv',
          '.avi',
          '.webm',
          '.mov',
          '.wmv',
          '.flv',
          '.m4v'
        }.contains(ext);
        final modifiedMillis = int.tryParse(entry['lastModified'] ?? '') ?? 0;
        mediaItems.add(
          MediaItem(
            uri,
            isVideo ? MediaType.video : MediaType.audio,
            title: p.basenameWithoutExtension(name),
            modifiedAt: modifiedMillis > 0
                ? DateTime.fromMillisecondsSinceEpoch(modifiedMillis)
                : null,
          ),
        );
      }

      return mediaItems;
    } catch (e) {
      debugPrint('SAF media scan error: $e');
    }
    return [];
  }

  // Scan a filesystem folder in background to avoid UI freeze on large folders
  Future<List<MediaItem>> _scanFolderInBackground(String dirPath) async {
    try {
      final dir = Directory(dirPath);
      if (!await dir.exists()) return [];

      final items = <MediaItem>[];
      final pending = <Directory>[dir];
      var visited = 0;

      while (pending.isNotEmpty) {
        final current = pending.removeLast();
        try {
          await for (final entity in current.list(followLinks: false)) {
            if (entity is Directory) {
              pending.add(entity);
            } else if (entity is File) {
              final ext = p.extension(entity.path).toLowerCase();
              if (ext.isEmpty) continue;
              if (!PlayerState._mediaExtensions.contains(ext)) continue;

              final isVideo = {
                '.mp4',
                '.mkv',
                '.avi',
                '.webm',
                '.mov',
                '.wmv',
                '.flv',
                '.m4v'
              }.contains(ext);
              items.add(MediaItem(
                entity.path,
                isVideo ? MediaType.video : MediaType.audio,
                title: p.basenameWithoutExtension(entity.path),
                modifiedAt: null,
              ));
            }

            visited++;
            if (visited % 200 == 0) {
              await Future<void>.delayed(Duration.zero);
            }
          }
        } catch (e) {
          debugPrint('Background folder scan skipped $current: $e');
        }
      }

      return items;
    } catch (e) {
      debugPrint('Background folder scan error: $e');
      return [];
    }
  }

  // --- Build ----------------------------------------------------------------

  @override
  Widget build(BuildContext context) {
    final state = context.watch<PlayerState>();
    final screenWidth = MediaQuery.of(context).size.width;
    // The tabs have an icon and a label (and their indicator under them):
    // the 48 they were given cut their labels off by 26 pixels while a
    // video played on a phone, when the search bar under them is hidden.
    const tabBarHeight = 72.0 + 2.0;
    final searchBarHeight = screenWidth < 600 ? 46.0 : 86.0;

    final songCount = state.audioEntries.length;
    final videoCount = state.videoEntries.length;
    final favCount = state.favouriteEntries.length;
    final allCount = songCount + videoCount;

    // Whether the video pane should be shown.
    final showVideo = state.isVideo &&
        (state.videoController != null || state.androidVideoController != null);

    // Leaving a video for a song leaves the large view too. (F11 during a
    // song used to show a black video here.) So does leaving the page: the
    // app's bar stayed hidden on every other page after a TV remote's Back
    // in the large view, with no way to get around.
    final onScreen = Visibility.of(context);
    if (!showVideo || !onScreen) _largeView = false;
    if (!onScreen && _isFullScreen && !_usesNativeWindowFullscreen) {
      WidgetsBinding.instance
          .addPostFrameCallback((_) => unawaited(_exitFullScreen()));
    }
    final immersive = onScreen && showVideo && (_largeView || _isFullScreen);
    if (PlayerScreen.immersive.value != immersive) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        PlayerScreen.immersive.value = immersive;
      });
    }
    if (immersive) {
      return Scaffold(
        backgroundColor: Colors.black,
        body: _VideoStage(
          state: state,
          mkController: state.videoController,
          androidController: state.androidVideoController,
          ready: state.videoReady,
          transportControls: true,
          largeView: true,
          fullScreen: _isFullScreen,
          onToggleLargeView: _toggleLargeView,
          onToggleFullScreen: _toggleFullScreen,
          formatDur: _fmtDur,
        ),
      );
    }

    return Scaffold(
      body: SafeArea(
        top: false,
        bottom: true,
        child: PlayerNoAutoScrollbars(
          child: NestedScrollView(
            headerSliverBuilder: (context, innerBoxIsScrolled) {
              final mediaQuery = MediaQuery.of(context);
              final isMobile = mediaQuery.size.width < 600;
              final showVideoPane = showVideo;
              // 16:9 of the available width, but never more than 40% of a
              // phone's screen (a fixed 260px pane swallowed most of it and
              // left the queue with nowhere to go, issue #7) or 55% of a
              // window: the video was less than half of it (issue #41).
              final videoPaneHeight = min(
                mediaQuery.size.width * 9 / 16,
                mediaQuery.size.height * (isMobile ? 0.4 : 0.55),
              );
              // The search bar is hidden on mobile while a video is playing
              // (kept out of the way of the video surface); everywhere else it
              // is part of the pinned header below.
              final showSearch = !(isMobile && showVideoPane);
              return [
                // The library's tools above the video, not between it and
                // its controls.
                if (!(isMobile && showVideoPane))
                  SliverToBoxAdapter(child: _buildHeader()),
                if (showVideoPane)
                  SliverPersistentHeader(
                    pinned: true,
                    delegate: _FixedHeightSliverDelegate(
                      height: videoPaneHeight,
                      child: AnimatedContainer(
                        duration: const Duration(milliseconds: 220),
                        curve: Curves.easeInOut,
                        height: videoPaneHeight,
                        clipBehavior: Clip.hardEdge,
                        decoration: BoxDecoration(
                            color: Theme.of(context).colorScheme.background),
                        child: _VideoStage(
                          state: state,
                          mkController: state.videoController,
                          androidController: state.androidVideoController,
                          ready: state.videoReady,
                          // On a phone the card is not under the video.
                          transportControls: isMobile,
                          largeView: false,
                          fullScreen: false,
                          onToggleLargeView: _toggleLargeView,
                          onToggleFullScreen: _toggleFullScreen,
                          formatDur: _fmtDur,
                        ),
                      ),
                    ),
                  ),
                if (!(isMobile && showVideoPane))
                  SliverToBoxAdapter(child: _buildNowPlaying(state)),
                if (state.isLoading)
                  SliverToBoxAdapter(
                    child: LinearProgressIndicator(
                      color: _PlayerTheme.accent(context),
                      minHeight: 2,
                    ),
                  ),
                // Pinned TabBar (+ optional search bar). Wrapped in a
                // SliverOverlapAbsorber and matched by a SliverOverlapInjector
                // at the top of each tab body, so the grid's first row and its
                // scrollbar render BELOW this header instead of being hidden
                // behind it (the classic NestedScrollView overlap gotcha).
                SliverOverlapAbsorber(
                  handle:
                      NestedScrollView.sliverOverlapAbsorberHandleFor(context),
                  sliver: SliverPersistentHeader(
                    pinned: true,
                    delegate: _FixedHeightSliverDelegate(
                      height:
                          tabBarHeight + (showSearch ? searchBarHeight : 0.0),
                      child: ColoredBox(
                        color: Theme.of(context).scaffoldBackgroundColor,
                        // Clip any content that would overflow the fixed header
                        // height so it can never paint over the tab grid below
                        // (defense-in-depth on top of the single-row chips).
                        child: ClipRect(
                          clipBehavior: Clip.hardEdge,
                          child: Column(
                            children: [
                              TabBar(
                                controller: _tabController,
                                labelColor: _PlayerTheme.accent(context),
                                unselectedLabelColor: _PlayerTheme.sub(context),
                                indicatorColor: _PlayerTheme.accent(context),
                                isScrollable: true,
                                tabAlignment: TabAlignment.start,
                                tabs: [
                                  Tab(
                                    icon: const Icon(Icons.library_music,
                                        size: 20),
                                    text: context.l10n.all(allCount),
                                  ),
                                  Tab(
                                    icon:
                                        const Icon(Icons.music_note, size: 20),
                                    text: context.l10n.songs(songCount),
                                  ),
                                  Tab(
                                    icon: const Icon(Icons.video_library,
                                        size: 20),
                                    text: context.l10n.videos(videoCount),
                                  ),
                                  Tab(
                                    icon: const Icon(Icons.favorite, size: 20),
                                    text: context.l10n.fav(favCount),
                                  ),
                                ],
                              ),
                              if (showSearch)
                                Expanded(child: _buildSearchBar(state)),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                ),
              ];
            },
            body: TabBarView(
              controller: _tabController,
              children: [
                _AllTab(
                  onOpenFolder: _pickFolder,
                  restoringFolder: _restoringFolder,
                  entries: _sortAndFilterEntries(
                    state.library.asMap().entries.take(state.folderItemCount > 0
                        ? state.folderItemCount
                        : state.library.length),
                    state,
                  ),
                  state: state,
                  scrollCtl: _scrollControllers[0],
                  onTap: _onTrackTap,
                ),
                _SongsTab(
                  entries: _sortAndFilterEntries(state.audioEntries, state),
                  state: state,
                  scrollCtl: _scrollControllers[1],
                  onTap: _onTrackTap,
                ),
                _VideosTab(
                  entries: _sortAndFilterEntries(state.videoEntries, state),
                  state: state,
                  scrollCtl: _scrollControllers[2],
                  onTap: _onTrackTap,
                ),
                _FavouritesTab(
                  entries: _sortAndFilterEntries(state.favouriteEntries, state),
                  state: state,
                  scrollCtl: _scrollControllers[3],
                  onTap: _onTrackTap,
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  // BUG 1 FIX: all taps go through this single method which immediately captures
  // the index and calls select() - no intermediate setState() that could shift indices.
  void _onTrackTap(PlayerState state, int index) {
    // Play by file path to avoid any index/id races in the UI layer or native
    // plugins. This ensures taps map directly to the file the user tapped.
    final idx = index;
    if (idx >= 0 && idx < state.library.length) {
      final path = state.library[idx].path;
      state.playFileDirect(path);
    }
  }

  QueueScope _queueScopeForTab(int tabIndex) {
    switch (tabIndex) {
      case 1:
        return QueueScope.songs;
      case 2:
        return QueueScope.videos;
      case 3:
        return QueueScope.favourites;
      default:
        return QueueScope.all;
    }
  }

  /// Width below which the header stops being a row of bare icons.
  ///
  /// Seven icon buttons in one row is unusable on a phone (issue #7), so on
  /// narrow screens only the actions people reach for stay visible: opening
  /// a folder and the queue. The rest, Watch Together included, move into an
  /// overflow menu with readable labels. Watch Together comes back to the
  /// header while a room is running, so leaving it is one tap away.
  static const double _compactHeaderWidth = 600;

  Widget _buildHeader() {
    final compact = MediaQuery.sizeOf(context).width < _compactHeaderWidth;
    return SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 4, 8, 0),
        // No "Player" title: the address bar above already says where this
        // is, and the room went to it rather than to the video (issue #41).
        child: Row(
          children: [
            const Spacer(),
            _headerIconButton(
              icon: Icons.folder_open_rounded,
              tooltip: context.l10n.openFolder,
              onPressed: _pickFolder,
            ),
            if (!compact) ...[
              _headerIconButton(
                icon: Icons.merge_type_rounded,
                tooltip: context.l10n.organizeMedia,
                onPressed: () => unawaited(_showOrganizeDialog()),
              ),
              _headerIconButton(
                icon: Icons.auto_fix_high_rounded,
                tooltip: context.l10n.fixMissingMetadata,
                onPressed: _showFixAllMetadataDialog,
              ),
            ],
            if (!compact || _watchPartyActive) _buildWatchTogetherButton(),
            if (!compact) _buildVolumeLevelingButton(),
            _buildQueueMenu(),
            if (compact) _buildHeaderOverflowMenu(),
          ],
        ),
      ),
    );
  }

  /// A header button with a touch target that stays finger-sized.
  Widget _headerIconButton({
    required IconData icon,
    required String tooltip,
    required VoidCallback onPressed,
    Color? color,
  }) {
    return IconButton(
      icon: Icon(icon, color: color ?? Theme.of(context).colorScheme.onSurface),
      tooltip: tooltip,
      onPressed: onPressed,
      constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
    );
  }

  bool get _watchPartyActive =>
      context.watch<PlayerState>().watchParty.status.isActive;

  Widget _buildWatchTogetherButton() {
    final party = context.watch<PlayerState>().watchParty.status;
    return _headerIconButton(
      icon: Icons.groups_rounded,
      color: party.isActive ? Theme.of(context).colorScheme.primary : null,
      tooltip: party.isActive
          ? context.l10n.watchTogether(party.roomCode ?? '')
          : context.l10n.watchTogether2,
      onPressed: () => WatchPartySheet.show(context),
    );
  }

  Widget _buildVolumeLevelingButton() {
    final on = context.watch<PlayerState>().volumeLeveling;
    return _headerIconButton(
      icon: Icons.graphic_eq_rounded,
      color: on ? Theme.of(context).colorScheme.primary : null,
      tooltip: on ? context.l10n.volumeLeveling : context.l10n.volumeLevelingOff,
      onPressed: _toggleVolumeLeveling,
    );
  }

  void _toggleVolumeLeveling() {
    final state = context.read<PlayerState>();
    state.setVolumeLeveling(!state.volumeLeveling);
    Snack.show(
        context,
        state.volumeLeveling
            ? context.l10n.volumeLevelingEveryTrackPlays
            : context.l10n.volumeLevelingOff2,
        level: SnackLevel.info);
  }

  /// Everything that does not fit on a phone, with labels rather than icons.
  Widget _buildHeaderOverflowMenu() {
    final player = context.watch<PlayerState>();
    final levelingOn = player.volumeLeveling;
    final party = player.watchParty.status;
    return PopupMenuButton<String>(
      tooltip: context.l10n.more,
      icon:
          Icon(Icons.more_vert, color: Theme.of(context).colorScheme.onSurface),
      onSelected: (value) {
        switch (value) {
          case 'watch':
            WatchPartySheet.show(context);
            break;
          case 'organize':
            unawaited(_showOrganizeDialog());
            break;
          case 'metadata':
            _showFixAllMetadataDialog();
            break;
          case 'leveling':
            _toggleVolumeLeveling();
            break;
          case 'fade':
            player.setTrackFadeSeconds(
                nextTrackFadeSeconds(player.trackFadeSeconds));
            break;
        }
      },
      itemBuilder: (context) => [
        PopupMenuItem(
          value: 'watch',
          child: ListTile(
            leading: const Icon(Icons.groups_rounded),
            title: Text(context.l10n.watchTogether2),
            subtitle: party.isActive
                ? Text(context.l10n.room(party.roomCode ?? ''))
                : null,
            contentPadding: EdgeInsets.zero,
          ),
        ),
        const PopupMenuDivider(),
        PopupMenuItem(
          value: 'organize',
          child: ListTile(
            leading: const Icon(Icons.merge_type_rounded),
            title: Text(context.l10n.organizeMedia),
            contentPadding: EdgeInsets.zero,
          ),
        ),
        PopupMenuItem(
          value: 'metadata',
          child: ListTile(
            leading: const Icon(Icons.auto_fix_high_rounded),
            title: Text(context.l10n.fixMissingMetadata),
            contentPadding: EdgeInsets.zero,
          ),
        ),
        const PopupMenuDivider(),
        PopupMenuItem(
          value: 'leveling',
          child: ListTile(
            leading: const Icon(Icons.graphic_eq_rounded),
            title: Text(context.l10n.volumeLeveling2),
            trailing: levelingOn ? const Icon(Icons.check) : null,
            contentPadding: EdgeInsets.zero,
          ),
        ),
        PopupMenuItem(
          value: 'fade',
          child: ListTile(
            leading: const Icon(Icons.swap_horiz_rounded),
            title: Text(context.l10n.fadeBetweenTracks),
            trailing: player.trackFadeSeconds > 0
                ? Text(context.l10n.fadeSecondsShort(player.trackFadeSeconds))
                : null,
            contentPadding: EdgeInsets.zero,
          ),
        ),
      ],
    );
  }

  Widget _buildQueueMenu() {
    return PopupMenuButton<String>(
      tooltip: context.l10n.queueActions,
      icon: Icon(Icons.queue_music_rounded,
          color: Theme.of(context).colorScheme.onSurface),
      onSelected: (value) {
        final state = context.read<PlayerState>();
        switch (value) {
          case 'current':
            state.enqueueScope(_queueScopeForTab(_tabController.index));
            break;
          case 'all':
            state.enqueueScope(QueueScope.all);
            break;
          case 'songs':
            state.enqueueScope(QueueScope.songs);
            break;
          case 'videos':
            state.enqueueScope(QueueScope.videos);
            break;
          case 'favourites':
            state.enqueueScope(QueueScope.favourites);
            break;
          case 'favSongs':
            state.enqueueScope(QueueScope.favSongs);
            break;
          case 'favVideos':
            state.enqueueScope(QueueScope.favVideos);
            break;
          case 'clear':
            state.clearQueue();
            break;
        }
        if (mounted) {
          Snack.show(context, context.l10n.queueUpdated, level: SnackLevel.info);
        }
      },
      itemBuilder: (context) => [
        PopupMenuItem(value: 'current', child: Text(context.l10n.queueCurrentTab)),
        PopupMenuItem(value: 'all', child: Text(context.l10n.queueAll)),
        PopupMenuItem(value: 'songs', child: Text(context.l10n.queueSongs)),
        PopupMenuItem(value: 'videos', child: Text(context.l10n.queueVideos)),
        PopupMenuItem(value: 'favourites', child: Text(context.l10n.queueFavourites)),
        PopupMenuItem(value: 'favSongs', child: Text(context.l10n.queueFavouriteSongs)),
        PopupMenuItem(
            value: 'favVideos', child: Text(context.l10n.queueFavouriteVideos)),
        const PopupMenuDivider(),
        PopupMenuItem(value: 'clear', child: Text(context.l10n.clearQueue2)),
      ],
    );
  }

  Future<void> _showOrganizeDialog() async {
    if (!mounted) return;

    // Auto-discover candidate folders (filesystem only).
    Future<List<String>> autoDiscover() async {
      final roots = <String>[];
      if (Platform.isAndroid) {
        roots.addAll(['/storage/emulated/0', '/sdcard', '/storage']);
      } else if (Platform.isWindows) {
        roots.addAll(
            [Platform.environment['USERPROFILE'] ?? r'C:\Users', r'C:\']);
      } else if (Platform.isLinux || Platform.isMacOS) {
        roots.addAll([Platform.environment['HOME'] ?? '/home']);
      }

      final found = <String>{};
      final mediaExts = PlayerState._mediaExtensions;
      const maxResults = 20;
      const maxDepth = 2;
      const maxChildrenPerLevel = 24;
      const minMediaHits = 2;

      Future<void> inspectDirectory(Directory dir, int depth) async {
        if (found.length >= maxResults || depth > maxDepth) return;

        List<FileSystemEntity> entries;
        try {
          entries = dir.listSync(followLinks: false);
        } catch (_) {
          return;
        }

        var mediaHits = 0;
        final childDirs = <Directory>[];
        for (final entry in entries) {
          if (entry is File) {
            final ext = p.extension(entry.path).toLowerCase();
            if (mediaExts.contains(ext)) {
              mediaHits++;
              if (mediaHits >= minMediaHits) {
                found.add(dir.path);
                return;
              }
            }
          } else if (entry is Directory) {
            childDirs.add(entry);
          }
        }

        if (depth == maxDepth) return;

        for (final child in childDirs.take(maxChildrenPerLevel)) {
          await inspectDirectory(child, depth + 1);
          if (found.length >= maxResults) return;
        }
      }

      for (final root in roots) {
        try {
          final r = Directory(root);
          if (!r.existsSync()) continue;
          await inspectDirectory(r, 0);
        } catch (_) {}
      }
      return found.toList()..sort();
    }

    final sources = <String>{};
    String? targetPath;
    bool scanning = true;
    bool scanStarted = false;
    List<String> discovered = [];
    bool createPlaylist = true;

    await showDialog<void>(
      context: context,
      builder: (dialogCtx) => StatefulBuilder(builder: (dCtx, setState) {
        if (scanning && !scanStarted) {
          scanStarted = true;
          autoDiscover().then((list) {
            if (!mounted) return;
            setState(() {
              discovered = list;
              scanning = false;
            });
          });
        }

        return AlertDialog(
          title: Text(context.l10n.organizeMedia),
          content: SizedBox(
            width: 560,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                if (scanning) ...[
                  const LinearProgressIndicator(),
                  const SizedBox(height: 12),
                  Text(context.l10n.scanningCommonFoldersMedia)
                ] else ...[
                  Align(
                      alignment: Alignment.centerLeft,
                      child: Text(context.l10n.discoveredFolders(discovered.length))),
                  const SizedBox(height: 8),
                  Expanded(
                    child: ListView.builder(
                      shrinkWrap: true,
                      itemCount: discovered.length,
                      itemBuilder: (context, idx) {
                        final path = discovered[idx];
                        final selected = sources.contains(path);
                        return CheckboxListTile(
                          title: Text(path,
                              maxLines: 1, overflow: TextOverflow.ellipsis),
                          value: selected,
                          onChanged: (v) => setState(() => v == true
                              ? sources.add(path)
                              : sources.remove(path)),
                        );
                      },
                    ),
                  ),
                  const SizedBox(height: 8),
                  Row(children: [
                    FilledButton(
                      onPressed: () async {
                        final chosen = await pickDirectoryPath(context,
                            dialogTitle: context.l10n.selectTargetFolder);
                        if (chosen != null) setState(() => targetPath = chosen);
                      },
                      child: Text(context.l10n.chooseTargetFolder),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                        child: Text(targetPath ?? context.l10n.noTargetSelected,
                            maxLines: 1, overflow: TextOverflow.ellipsis)),
                  ]),
                  const SizedBox(height: 8),
                  Row(children: [
                    Checkbox(
                        value: createPlaylist,
                        onChanged: (v) =>
                            setState(() => createPlaylist = v ?? true)),
                    const SizedBox(width: 8),
                    Expanded(
                        child: Text(
                            context.l10n.createPlaylistTargetFolderAfter)),
                  ])
                ]
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.of(dCtx).pop(),
                child: Text(context.l10n.actionCancel)),
            FilledButton(
              onPressed: () async {
                if (targetPath == null) {
                  ScaffoldMessenger.of(context).showSnackBar(SnackBar(
                      content: Text(context.l10n.pleaseChooseTargetFolder)));
                  return;
                }
                Navigator.of(dCtx).pop();
                final srcs = sources.toList();
                if (srcs.isEmpty) {
                  // If no sources selected, include discovered as sources
                  srcs.addAll(discovered);
                }
                debugPrint(
                    '[Organize] Starting with sources=$srcs, target=$targetPath');
                try {
                  debugPrint(
                      '[Organize] Calling moveAndDeduplicate with ${srcs.length} sources');
                  final res = await MediaOrganizer.moveAndDeduplicate(
                      srcs, targetPath!);
                  debugPrint('[Organize] Result: $res');
                  if (!mounted) return;
                  final moved = res['moved'] ?? 0;
                  final deleted = res['deleted'] ?? 0;
                  debugPrint('[Organize] Moved=$moved, Deleted=$deleted');
                  // Optionally create a playlist file in the target folder (filesystem only)
                  if (createPlaylist && !targetPath!.startsWith('content://')) {
                    try {
                      final tdir = Directory(targetPath!);
                      final files = tdir
                          .listSync(recursive: true)
                          .whereType<File>()
                          .where((f) => PlayerState._mediaExtensions
                              .contains(p.extension(f.path).toLowerCase()))
                          .map((f) => f.path)
                          .toList();
                      if (files.isNotEmpty) {
                        final playlist =
                            File(p.join(tdir.path, 'organized_playlist.m3u'));
                        playlist.writeAsStringSync(files.join('\n'));
                      }
                    } catch (e) {
                      debugPrint('Playlist creation error: $e');
                    }
                  }
                  Snack.show(context,
                      context.l10n.organizedMovedFilesDeletedDuplicates(moved, deleted),
                      level: SnackLevel.info);
                } catch (e) {
                  if (!mounted) return;
                  debugPrint('[Organize] Error: $e');
                  Snack.show(context, context.l10n.errorDuringOrganization(e),
                      level: SnackLevel.error);
                }
              },
              child: Text(context.l10n.organize),
            ),
          ],
        );
      }),
    );
  }

  Widget _buildSearchBar(PlayerState state) {
    final width = MediaQuery.of(context).size.width;
    final isWide = width >= 600;
    final genres = _availableGenres(state);

    Widget sortButton() {
      return PopupMenuButton<MediaSortOrder>(
        tooltip: context.l10n.sort,
        icon: const Icon(Icons.sort_rounded),
        initialValue: _sortOrder,
        onSelected: (value) {
          setState(() => _sortOrder = value);
          _saveUiPrefs(state);
        },
        itemBuilder: (context) => [
          PopupMenuItem(
              value: MediaSortOrder.newestFirst, child: Text(context.l10n.newestFirst)),
          PopupMenuItem(
              value: MediaSortOrder.oldestFirst, child: Text(context.l10n.oldestFirst)),
          PopupMenuItem(
              value: MediaSortOrder.titleAZ, child: Text(context.l10n.titleZ)),
          PopupMenuItem(
              value: MediaSortOrder.titleZA, child: Text(context.l10n.titleZ2)),
          PopupMenuItem(
              value: MediaSortOrder.shortestDuration,
              child: Text(context.l10n.shortestFirst)),
          const PopupMenuDivider(),
          PopupMenuItem(
              value: MediaSortOrder.mostPlayed, child: Text(context.l10n.mostPlayed)),
          PopupMenuItem(
              value: MediaSortOrder.leastPlayed, child: Text(context.l10n.leastPlayed)),
          PopupMenuItem(
              value: MediaSortOrder.recentlyPlayed,
              child: Text(context.l10n.recentlyPlayed)),
        ],
      );
    }

    Widget filterChips() {
      // Media type filters are handled elsewhere in the UI; only show
      // genre chips here to avoid duplication and visual clutter.
      final chips = <Widget>[];
      for (final genre in genres) {
        chips.add(FilterChip(
          label: Text(genre),
          selected: _activeGenres.contains(genre),
          onSelected: (value) {
            setState(() {
              if (value) {
                _activeGenres.add(genre);
              } else {
                _activeGenres.remove(genre);
              }
            });
            _saveUiPrefs(state);
          },
        ));
      }
      if (chips.isEmpty) return const SizedBox.shrink();
      // Single horizontally-scrolling row: the search bar lives in a
      // fixed-height pinned header, so a wrapping Wrap would overflow it when
      // there are many genres (e.g. "People", "Blogs", "Music", …) and paint
      // over the grid below. One row + horizontal scroll keeps every genre
      // reachable without ever overflowing the header.
      return SizedBox(
        height: 40,
        child: ListView.separated(
          scrollDirection: Axis.horizontal,
          padding: EdgeInsets.zero,
          physics: const ClampingScrollPhysics(),
          shrinkWrap: true,
          itemCount: chips.length,
          separatorBuilder: (context, index) => const SizedBox(width: 8),
          itemBuilder: (context, index) => chips[index],
        ),
      );
    }

    final searchField = TextField(
      controller: _searchController,
      focusNode: _searchFocusNode,
      autofocus: _searchEditing,
      showCursor: true,
      enableInteractiveSelection: true,
      decoration: InputDecoration(
        hintText: context.l10n.commonSearchHint,
        prefixIcon: const Icon(Icons.search, size: 20),
        suffixIcon: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (_searchQuery.isNotEmpty)
              IconButton(
                tooltip: context.l10n.actionClear,
                icon: const Icon(Icons.clear, size: 18),
                onPressed: () {
                  _searchController.clear();
                  setState(() => _searchQuery = '');
                  _searchFocusNode.requestFocus();
                },
              ),
            IconButton(
              icon: const Icon(Icons.arrow_forward, size: 18),
              tooltip: context.l10n.actionDone,
              onPressed: _stopSearchEditing,
            ),
          ],
        ),
        suffixIconConstraints:
            const BoxConstraints(minHeight: 28, minWidth: 56),
        isDense: true,
        border: OutlineInputBorder(borderRadius: BorderRadius.circular(10)),
        contentPadding: const EdgeInsets.symmetric(vertical: 8, horizontal: 12),
      ),
      onChanged: (v) => setState(() => _searchQuery = v.trim()),
      textInputAction: TextInputAction.search,
      onSubmitted: (_) => _stopSearchEditing(),
      onTap: _startSearchEditing,
      onTapOutside: (_) => _stopSearchEditing(),
    );

    if (isWide) {
      return Container(
        color: Theme.of(context).scaffoldBackgroundColor,
        padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Row(
              children: [
                Expanded(child: searchField),
                const SizedBox(width: 8),
                sortButton(),
              ],
            ),
            const SizedBox(height: 8),
            filterChips(),
          ],
        ),
      );
    }

    // Mobile: only show search and sort, NO filter chips to avoid clutter
    return Container(
      color: Theme.of(context).scaffoldBackgroundColor,
      padding: const EdgeInsets.fromLTRB(16, 8, 16, 4),
      child: Row(
        children: [
          Expanded(child: searchField),
          const SizedBox(width: 8),
          sortButton(),
        ],
      ),
    );
  }

  // --- Now Playing bar ------------------------------------------------------

  Widget _buildNowPlaying(PlayerState state) {
    final stream = state.roomStream;
    if (stream != null) return _buildRoomStreamCard(state, stream);
    final item = state.currentItem;
    if (item == null) return const SizedBox.shrink();

    final title = item.title ?? p.basenameWithoutExtension(item.path);
    final artist = item.resolvedArtist;
    final cs = Theme.of(context).colorScheme;
    final isMobile = MediaQuery.sizeOf(context).width < 600;

    return Container(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark
            ? cs.surfaceContainerHigh
            : cs.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(
          color: state.isPlaying
              ? cs.primary.withValues(alpha: 0.42)
              : cs.outlineVariant.withValues(alpha: 0.45),
        ),
        boxShadow: [
          BoxShadow(
            color: Theme.of(context).colorScheme.shadow.withValues(alpha: 0.12),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          // -- Track info --
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 8, 4),
            child: ClipRect(
              clipBehavior: Clip.hardEdge,
              child: Row(
                children: [
                  // Thumbnail
                  const _NowPlayingThumbnailSlot(),
                  const SizedBox(width: 12),
                  // Title / artist / type badge. A long press (touch) or a
                  // right click (mouse) copies the title; the track menu has
                  // the same action for the remote and for discovery.
                  Expanded(
                    child: Semantics(
                      onLongPressHint: context.l10n.copyTitle,
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onLongPress: () => copyTrackTitle(context, item),
                        onSecondaryTap: () => copyTrackTitle(context, item),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                // Type badge - clear visual distinction between audio and video
                                _TypeBadge(type: item.type),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 14,
                                      color: _PlayerTheme.text(context),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                            if (artist.isNotEmpty) ...[
                              const SizedBox(height: 2),
                              Text(
                                artist,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: 12, color: _PlayerTheme.sub(context)),
                              ),
                            ],
                          ],
                        ),
                      ),
                    ),
                  ),
                  // Share is intentionally omitted from the now-playing row
                  // on phones — the row is already tight (thumbnail + title +
                  // favourite/dislike/menu), so Share is reached from the
                  // 3-dot track menu there instead. Inline on tablet/desktop
                  // where there is room.
                  if (!isMobile)
                    IconButton(
                      icon: const Icon(Icons.share),
                      tooltip: context.l10n.actionShare,
                      visualDensity: VisualDensity.compact,
                      onPressed: () => _shareMediaItem(context, item),
                    ),
                  // Favourite button
                  IconButton(
                    icon: Icon(
                      state.isFavourite(item.path)
                          ? Icons.star_rounded
                          : Icons.star_border_rounded,
                      color: state.isFavourite(item.path)
                          ? Colors.amber
                          : _PlayerTheme.sub(context),
                      size: 24,
                    ),
                    tooltip: state.isFavourite(item.path)
                        ? context.l10n.removeFavourite
                        : context.l10n.addFavourite2,
                    visualDensity: VisualDensity.compact,
                    onPressed: () => state.toggleFavourite(item.path),
                  ),
                  // Dislike button -- previously only reachable via the
                  // overflow menu, so it was easy to lose track of.
                  IconButton(
                    icon: Icon(
                      state.isDisliked(item.path)
                          ? Icons.thumb_down_rounded
                          : Icons.thumb_down_outlined,
                      color: state.isDisliked(item.path)
                          ? Theme.of(context).colorScheme.error
                          : _PlayerTheme.sub(context),
                      size: 22,
                    ),
                    tooltip: state.isDisliked(item.path)
                        ? context.l10n.undoDislike
                        : context.l10n.dislike,
                    visualDensity: VisualDensity.compact,
                    onPressed: () => state.toggleDislike(item.path),
                  ),
                  _TrackMenuButton(
                    state: state,
                    entry: MapEntry(state.currentIndex, item),
                  ),
                ],
              ),
            ),
          ),

          // -- Seek bar --
          _PositionWidget(
            state: state,
            formatDur: _fmtDur,
            loopSections: state.loopSettingsFor(item.path).sections,
          ),
          _PlaybackStatusRow(state: state, path: item.path),
          // A video shows its subtitles over the picture; a song here.
          if (item.type == MediaType.audio && state.hasSubtitles)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 2, 12, 6),
              child: _SubtitleText(state: state, overVideo: false),
            ),

          // -- Playback controls --
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 6),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                _ControlButton(
                  icon: Icons.shuffle_rounded,
                  active: state.shuffle,
                  onPressed: state.toggleShuffle,
                  tooltip: context.l10n.playerShuffle,
                  size: 22,
                ),
                _ControlButton(
                  icon: Icons.skip_previous_rounded,
                  onPressed: () => state.previous(only: state.activeTabFilter),
                  size: 30,
                ),
                _PlayPauseButton(
                  playing: state.isPlaying,
                  onPressed: state.togglePlay,
                ),
                _ControlButton(
                  icon: Icons.skip_next_rounded,
                  onPressed: () => state.next(only: state.activeTabFilter),
                  size: 30,
                ),
                _ControlButton(
                  icon: state.repeatMode == RepeatMode.one
                      ? Icons.repeat_one_rounded
                      : Icons.repeat_rounded,
                  active: state.repeatMode != RepeatMode.off,
                  onPressed: state.cycleRepeat,
                  tooltip: context.l10n.playerRepeat,
                  size: 22,
                ),
                // Loop parts are not a sixth button here (issue #45, fix 4):
                // they are in the track menu, in the row under the seek bar
                // once there are parts, and on the seek bar itself, with a
                // long press or a right click.
              ],
            ),
          ),

          // -- Volume --
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
            child: Row(
              children: [
                Icon(Icons.volume_down_rounded,
                    size: 18, color: _PlayerTheme.sub(context)),
                Expanded(
                  child: Slider(
                    value: state.volume,
                    activeColor: _PlayerTheme.accent(context),
                    inactiveColor: _PlayerTheme.accentDim(context),
                    onChanged: state.setVolume,
                  ),
                ),
                Icon(Icons.volume_up_rounded,
                    size: 18, color: _PlayerTheme.sub(context)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// Loads the folder of a file opened from outside the app as the library;
  /// the file goes on playing, as the library song it now is.
  Future<void> _openOpenedFileFolder(RoomStream stream) async {
    final state = context.read<PlayerState>();
    if (await _openFolder(p.dirname(stream.url))) state.adoptOpenedFile();
  }

  /// The now-playing card while this device plays a Watch Together host's
  /// stream, or a file opened from outside the app. The library-only actions
  /// (favourite, dislike, the track menu, shuffle, next) do not apply to it.
  /// An opened file shows its cover, title and artist like a library song,
  /// and can bring in the rest of its folder.
  Widget _buildRoomStreamCard(PlayerState state, RoomStream stream) {
    final cs = Theme.of(context).colorScheme;
    final opened = stream.openedFile;
    final artist = stream.item.artist?.trim() ?? '';
    final canOpenFolder = opened &&
        !kIsWeb &&
        !stream.url.startsWith('content://') &&
        !stream.url.startsWith('http');
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 8, 12, 4),
      decoration: BoxDecoration(
        color: Theme.of(context).brightness == Brightness.dark
            ? cs.surfaceContainerHigh
            : cs.surfaceContainerLow,
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: cs.primary.withValues(alpha: 0.42)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 4),
            child: Row(
              children: [
                if (opened)
                  _TrackThumbnail(
                    data: stream.item.thumbnailData,
                    isVideo: stream.type == MediaType.video,
                    size: 56,
                    radius: 10,
                  )
                else
                  Icon(Icons.groups_rounded, color: cs.primary, size: 28),
                const SizedBox(width: 12),
                // No track menu here, so the title is copied by a long press
                // or right click, or with the button next to it (remote).
                Expanded(
                  child: Semantics(
                    onLongPressHint: context.l10n.copyTitle,
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onLongPress: () => copyTrackTitle(context, stream.item),
                      onSecondaryTap: () =>
                          copyTrackTitle(context, stream.item),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            stream.title,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontWeight: FontWeight.w700,
                              fontSize: 14,
                              color: _PlayerTheme.text(context),
                            ),
                          ),
                          if (artist.isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Text(
                              artist,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                  fontSize: 12,
                                  color: _PlayerTheme.sub(context)),
                            ),
                          ],
                          const SizedBox(height: 2),
                          Text(
                            opened
                                ? context.l10n.openedFileNotInLibrary
                                : context.l10n.streamingFromWatchTogetherHost,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                                fontSize: opened ? 11 : 12,
                                color: _PlayerTheme.sub(context)),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
                if (canOpenFolder)
                  IconButton(
                    icon: Icon(Icons.folder_open_rounded,
                        size: 22, color: _PlayerTheme.sub(context)),
                    tooltip: context.l10n.openFileFolder,
                    visualDensity: VisualDensity.compact,
                    onPressed: () => _openOpenedFileFolder(stream),
                  ),
                if (opened)
                  _openedFileMenu(state, stream)
                else
                  IconButton(
                    icon: Icon(Icons.content_copy_rounded,
                        size: 20, color: _PlayerTheme.sub(context)),
                    tooltip: context.l10n.copyTitle,
                    visualDensity: VisualDensity.compact,
                    onPressed: () => copyTrackTitle(context, stream.item),
                  ),
              ],
            ),
          ),
          // An opened file plays like a library one: the same seek bar with
          // its looped parts, the same chips, lyrics and controls. (It had a
          // row of its own, a play button and a lone repeat button squeezed
          // in beside the volume.) A room's stream goes at the room's pace.
          _PositionWidget(
            state: state,
            formatDur: _fmtDur,
            loopSections: opened
                ? state.loopSettingsFor(stream.url).sections
                : const [],
          ),
          if (opened) _PlaybackStatusRow(state: state, path: stream.url),
          if (opened && stream.type == MediaType.audio && state.hasSubtitles)
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 2, 12, 6),
              child: _SubtitleText(state: state, overVideo: false),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 0, 4, 6),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (opened) ...[
                  _ControlButton(
                    icon: state.repeatMode == RepeatMode.one
                        ? Icons.repeat_one_rounded
                        : Icons.repeat_rounded,
                    active: state.repeatMode != RepeatMode.off,
                    onPressed: state.cycleRepeat,
                    tooltip: context.l10n.playerRepeat,
                    size: 22,
                  ),
                  const SizedBox(width: 28),
                ],
                _PlayPauseButton(
                  playing: state.isPlaying,
                  onPressed: state.togglePlay,
                ),
                if (opened) ...[
                  const SizedBox(width: 28),
                  _ControlButton(
                    icon: Icons.loop_rounded,
                    active: state.loopSettingsFor(stream.url).looping,
                    onPressed: () => showLoopSectionsSheet(context, state),
                    tooltip: context.l10n.loopParts,
                    size: 22,
                  ),
                ],
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 10),
            child: Row(
              children: [
                Icon(Icons.volume_down_rounded,
                    size: 18, color: _PlayerTheme.sub(context)),
                Expanded(
                  child: Slider(
                    value: state.volume,
                    activeColor: _PlayerTheme.accent(context),
                    inactiveColor: _PlayerTheme.accentDim(context),
                    onChanged: state.setVolume,
                  ),
                ),
                Icon(Icons.volume_up_rounded,
                    size: 18, color: _PlayerTheme.sub(context)),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// What a library item's track menu offers that applies to a file opened
  /// from outside the library.
  Widget _openedFileMenu(PlayerState state, RoomStream stream) {
    final l10n = context.l10n;
    PopupMenuItem<_TrackMenuAction> entry(
            _TrackMenuAction action, IconData icon, String label) =>
        PopupMenuItem(
          value: action,
          child: ListTile(
            dense: true,
            contentPadding: EdgeInsets.zero,
            leading: Icon(icon),
            title: Text(label),
          ),
        );
    return PopupMenuButton<_TrackMenuAction>(
      tooltip: l10n.trackActions,
      icon: Icon(Icons.more_vert_rounded, color: _PlayerTheme.sub(context)),
      onSelected: (action) {
        switch (action) {
          case _TrackMenuAction.loopParts:
            unawaited(showLoopSectionsSheet(context, state));
          case _TrackMenuAction.subtitles:
            unawaited(showSubtitlesSheet(context, state));
          case _TrackMenuAction.speed:
            unawaited(showSpeedDialog(context, state));
          case _TrackMenuAction.sleepTimer:
            unawaited(showSleepTimerDialog(context, state));
          case _TrackMenuAction.copyTitle:
            copyTrackTitle(context, stream.item);
          default:
            break;
        }
      },
      itemBuilder: (_) => [
        entry(_TrackMenuAction.loopParts, Icons.loop_rounded, l10n.loopParts),
        entry(_TrackMenuAction.subtitles, Icons.closed_caption_rounded,
            l10n.subtitles),
        entry(_TrackMenuAction.speed, Icons.speed_rounded, l10n.playbackSpeed),
        entry(_TrackMenuAction.sleepTimer, Icons.bedtime_outlined,
            l10n.sleepTimer),
        entry(_TrackMenuAction.copyTitle, Icons.content_copy_rounded,
            l10n.copyTitle),
      ],
    );
  }

  String _fmtDur(Duration d) {
    final h = d.inHours;
    final m = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final s = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return h > 0 ? '$h:$m:$s' : '$m:$s';
  }
}

// --- Shared UI components ---------------------------------------------------

class _TrackThumbnail extends StatelessWidget {
  final Uint8List? data;
  final bool isVideo;
  final double size;
  final double? height;
  final double radius;

  const _TrackThumbnail(
      {this.data,
      required this.isVideo,
      required this.size,
      this.height,
      required this.radius});

  @override
  Widget build(BuildContext context) {
    final thumbnailHeight = height ?? size;
    if (data != null) {
      return ClipRRect(
        borderRadius: BorderRadius.circular(radius),
        child: Image.memory(
          data!,
          width: size,
          height: thumbnailHeight,
          // Height-only decode hint so the decoded bitmap keeps the source's
          // true aspect and BoxFit.cover crops instead of revealing a
          // pre-distorted decode (see thumbnailForItem).
          cacheHeight: (thumbnailHeight * 2).round(),
          filterQuality: FilterQuality.low,
          fit: BoxFit.cover,
        ),
      );
    }

    final icon = isVideo ? Icons.videocam_rounded : Icons.music_note;
    return Container(
      width: size,
      height: thumbnailHeight,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        color: Theme.of(context).colorScheme.onSurface.withValues(alpha: 0.12),
      ),
      child: Icon(icon,
          size: (size < thumbnailHeight ? size : thumbnailHeight) * 0.55,
          color: Theme.of(context).colorScheme.onSurface.withAlpha(153)),
    );
  }
}

class _NowPlayingThumbnailSlot extends StatelessWidget {
  const _NowPlayingThumbnailSlot();

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        final fallbackWidth = MediaQuery.sizeOf(context).width;
        final availableWidth =
            constraints.hasBoundedWidth && constraints.maxWidth.isFinite
                ? constraints.maxWidth
                : fallbackWidth;
        // On a phone the row also holds the title and three buttons; at 32%
        // of the width the thumbnail left the title about 70px on a 360dp
        // screen (issue #7). Tablets, desktop and TV keep the larger size.
        final share = fallbackWidth < 600 ? 0.2 : 0.32;
        final width = (availableWidth * share).clamp(64.0, 140.0);
        final height = width * 9 / 16;

        final state = context.watch<PlayerState>();
        final item = state.currentItem;
        if (item == null) return const SizedBox.shrink();
        return SizedBox(
          width: width,
          height: height,
          child: _TrackThumbnail(
            data: item.thumbnailData,
            isVideo: item.type == MediaType.video,
            size: width,
            height: height,
            radius: 10,
          ),
        );
      },
    );
  }
}

class _PositionWidget extends StatelessWidget {
  final PlayerState state;
  final String Function(Duration) formatDur;

  /// Marked under the track, so the looped parts can be seen.
  final List<LoopSection> loopSections;

  const _PositionWidget(
      {required this.state,
      required this.formatDur,
      this.loopSections = const []});

  /// A long press or a right click on the seek bar: loop the part around
  /// that moment, or start and end one there (issue #45, fix 4). The parts
  /// used to be set only in a sheet, with Start here and End here while the
  /// song played.
  Future<void> _showLoopMenu(
      BuildContext context, Offset at, Duration position) async {
    final item = state.nowPlayingItem;
    if (item == null) return;
    final l10n = context.l10n;
    final pending = state.loopPendingStart;
    final choice = await showMenu<String>(
      context: context,
      position: RelativeRect.fromLTRB(at.dx, at.dy, at.dx, at.dy),
      items: [
        PopupMenuItem(
          value: 'around',
          child: Text(
              '${l10n.loopAroundHere} (${formatLoopTime(position)})'),
        ),
        if (pending == null)
          PopupMenuItem(
              value: 'start',
              child: Text('${l10n.loopStartHere} (${formatLoopTime(position)})'))
        else
          PopupMenuItem(
              value: 'end',
              child: Text('${l10n.loopEndHere} (${formatLoopTime(position)}, '
                  '${l10n.loopStartsAt(formatLoopTime(pending))})')),
        PopupMenuItem(value: 'parts', child: Text(l10n.loopParts)),
      ],
    );
    switch (choice) {
      case 'around':
        await state.addLoopSection(
          item.path,
          position - const Duration(seconds: 10),
          position + const Duration(seconds: 10),
        );
      case 'start':
        state.setLoopPendingStart(position);
      case 'end':
        if (pending != null) {
          final a = pending < position ? pending : position;
          final b = pending < position ? position : pending;
          state.setLoopPendingStart(null);
          await state.addLoopSection(item.path, a, b);
        }
      case 'parts':
        if (context.mounted) unawaited(showLoopSectionsSheet(context, state));
    }
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<PositionUiState>(
      stream: state.positionUiStream,
      initialData: PositionUiState(
        position: state.position,
        duration: state.duration ?? Duration.zero,
        isSeeking: false,
      ),
      builder: (context, snapshot) {
        final ui = snapshot.data ??
            PositionUiState(
              position: state.position,
              duration: state.duration ?? Duration.zero,
              isSeeking: false,
            );
        final dur = ui.duration;
        final pos = ui.position;
        final progress = dur.inMilliseconds > 0
            ? (pos.inMilliseconds / dur.inMilliseconds).clamp(0.0, 1.0)
            : 0.0;

        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          child: Row(
            children: [
              Text(
                formatDur(pos),
                style: TextStyle(
                  fontSize: 11,
                  color: _PlayerTheme.sub(context),
                ),
              ),
              Expanded(
                child: LayoutBuilder(builder: (context, box) {
                  // The slider's track runs between the overlay radius (14)
                  // at each side.
                  Duration at(double dx) {
                    final width = box.maxWidth - 28;
                    if (width <= 0) return Duration.zero;
                    final f = ((dx - 14) / width).clamp(0.0, 1.0);
                    return Duration(
                        milliseconds: (f * dur.inMilliseconds).round());
                  }

                  return GestureDetector(
                    behavior: HitTestBehavior.translucent,
                    onLongPressStart: dur > Duration.zero
                        ? (d) => _showLoopMenu(
                            context, d.globalPosition, at(d.localPosition.dx))
                        : null,
                    onSecondaryTapDown: dur > Duration.zero
                        ? (d) => _showLoopMenu(
                            context, d.globalPosition, at(d.localPosition.dx))
                        : null,
                    child: Stack(
                      children: [
                        if (loopSections.isNotEmpty && dur > Duration.zero)
                          // The track runs between the overlay radius (14) at
                          // each side, centred in the slider's 48.
                          Positioned(
                            left: 14,
                            right: 14,
                            top: 29,
                            height: 3,
                            child: CustomPaint(
                              painter: _LoopMarksPainter(
                                sections: loopSections,
                                duration: dur,
                                color: _PlayerTheme.accent(context),
                              ),
                            ),
                          ),
                        SliderTheme(
                          data: SliderTheme.of(context).copyWith(
                            thumbShape: const RoundSliderThumbShape(
                              enabledThumbRadius: 6,
                            ),
                            overlayShape: const RoundSliderOverlayShape(
                              overlayRadius: 14,
                            ),
                            trackHeight: 3,
                          ),
                          child: Slider(
                            value: progress,
                            activeColor: _PlayerTheme.accent(context),
                            inactiveColor: _PlayerTheme.accentDim(context),
                            onChangeStart: dur.inMilliseconds > 0
                                ? (_) => state.beginSeekInteraction()
                                : null,
                            onChanged: dur.inMilliseconds > 0
                                ? (v) => state.previewSeekInteraction(
                                      Duration(
                                        milliseconds:
                                            (v * dur.inMilliseconds).round(),
                                      ),
                                    )
                                : null,
                            onChangeEnd: dur.inMilliseconds > 0
                                ? (_) => unawaited(state.endSeekInteraction())
                                : null,
                          ),
                        ),
                      ],
                    ),
                  );
                }),
              ),
              if (ui.isSeeking)
                Padding(
                  padding: const EdgeInsets.only(right: 6),
                  child: SizedBox(
                    width: 12,
                    height: 12,
                    child: CircularProgressIndicator(
                      strokeWidth: 2,
                      color: _PlayerTheme.accent(context),
                    ),
                  ),
                ),
              Text(
                formatDur(dur),
                style: TextStyle(
                  fontSize: 11,
                  color: _PlayerTheme.sub(context),
                ),
              ),
            ],
          ),
        );
      },
    );
  }
}

/// What plays differently from normal, under the seek bar, each changed
/// with a tap: the track's looped parts (switched on and off), a speed
/// other than 1×, the sleep timer. Not there while all is as normal, so
/// the card stays as small as before; on a narrow phone the chips wrap.
class _PlaybackStatusRow extends StatelessWidget {
  final PlayerState state;
  final String path;

  const _PlaybackStatusRow({required this.state, required this.path});

  @override
  Widget build(BuildContext context) {
    final settings = state.loopSettingsFor(path);
    final count = settings.sections.length;
    final sleeping = state.sleepAt != null || state.sleepAtTrackEnd;
    final subtitles = state.hasSubtitles;
    if (count == 0 && state.speed == 1.0 && !sleeping && !subtitles) {
      return const SizedBox.shrink();
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 8, 2),
      child: Wrap(
        spacing: 6,
        crossAxisAlignment: WrapCrossAlignment.center,
        children: [
          if (count > 0) ...[
            FilterChip(
              avatar: const Icon(Icons.loop_rounded, size: 16),
              showCheckmark: false,
              selected: settings.on,
              label: Text(
                settings.on
                    ? context.l10n.loopingPartsCount(count)
                    : context.l10n.loopPartsOffCount(count),
                overflow: TextOverflow.ellipsis,
              ),
              visualDensity: VisualDensity.compact,
              onSelected: (_) => state.toggleLoop(path),
            ),
            TextButton(
              onPressed: () => showLoopSectionsSheet(context, state),
              child: Text(context.l10n.loopEdit),
            ),
          ],
          if (state.speed != 1.0)
            ActionChip(
              avatar: const Icon(Icons.speed_rounded, size: 16),
              label: Text(formatSpeed(state.speed)),
              tooltip: context.l10n.playbackSpeed,
              visualDensity: VisualDensity.compact,
              onPressed: () => showSpeedDialog(context, state),
            ),
          if (sleeping) SleepTimerChip(state: state),
          if (subtitles)
            FilterChip(
              avatar: Icon(
                  state.showingLyrics
                      ? Icons.lyrics_rounded
                      : Icons.closed_caption_rounded,
                  size: 16),
              showCheckmark: false,
              selected: state.subtitlesOn,
              label: Text(state.showingLyrics
                  ? context.l10n.lyrics
                  : context.l10n.subtitles),
              tooltip: state.showingLyrics
                  ? context.l10n.lyrics
                  : context.l10n.subtitlesShow,
              visualDensity: VisualDensity.compact,
              onSelected: (on) => unawaited(state.setSubtitlesOn(on)),
            ),
        ],
      ),
    );
  }
}

/// The looped parts as marks along the seek bar.
class _LoopMarksPainter extends CustomPainter {
  final List<LoopSection> sections;
  final Duration duration;
  final Color color;

  _LoopMarksPainter(
      {required this.sections, required this.duration, required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final total = duration.inMilliseconds;
    if (total <= 0) return;
    final paint = Paint()..color = color;
    for (final s in sections) {
      final left = size.width * (s.start.inMilliseconds / total).clamp(0, 1);
      final right = size.width * (s.end.inMilliseconds / total).clamp(0, 1);
      canvas.drawRRect(
        RRect.fromLTRBR(left, 0, right.clamp(left + 2, size.width),
            size.height, const Radius.circular(2)),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_LoopMarksPainter old) =>
      old.sections != sections ||
      old.duration != duration ||
      old.color != color;
}

class _TypeBadge extends StatelessWidget {
  final MediaType type;

  const _TypeBadge({required this.type});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isVideo = type == MediaType.video;
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
      decoration: BoxDecoration(
        color: theme.colorScheme.primary.withValues(alpha: 0.18),
        borderRadius: BorderRadius.circular(8),
      ),
      child: Text(
        isVideo ? 'VIDEO' : 'AUDIO',
        style: theme.textTheme.labelSmall?.copyWith(
          fontWeight: FontWeight.w600,
          color: theme.colorScheme.primary,
        ),
      ),
    );
  }
}

class _ControlButton extends StatelessWidget {
  final IconData icon;
  final bool active;
  final VoidCallback onPressed;
  final String? tooltip;
  final double size;

  const _ControlButton({
    required this.icon,
    required this.onPressed,
    this.active = false,
    this.tooltip,
    this.size = 24,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    final iconColor = active ? cs.primary : theme.iconTheme.color;

    // On: the accent colour and a dot under the icon. A filled circle made
    // shuffle and repeat look bigger than the play button.
    return Tooltip(
      message: tooltip ?? '',
      child: Stack(
        alignment: Alignment.bottomCenter,
        children: [
          IconButton(
            iconSize: size,
            isSelected: active,
            icon: Icon(icon, color: iconColor),
            onPressed: onPressed,
          ),
          Positioned(
            bottom: 3,
            child: IgnorePointer(
              child: AnimatedOpacity(
                opacity: active ? 1 : 0,
                duration: const Duration(milliseconds: 180),
                child: Container(
                  width: 5,
                  height: 5,
                  decoration: BoxDecoration(
                    color: cs.primary,
                    shape: BoxShape.circle,
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class _PlayPauseButton extends StatelessWidget {
  final bool playing;
  final VoidCallback onPressed;

  const _PlayPauseButton({required this.playing, required this.onPressed});

  @override
  Widget build(BuildContext context) {
    // The biggest control on the card, as it is the one used most.
    return ElevatedButton(
      style: ElevatedButton.styleFrom(
        shape: const CircleBorder(),
        padding: const EdgeInsets.all(14),
        backgroundColor: Theme.of(context).colorScheme.primary,
        minimumSize: const Size(58, 58),
      ),
      onPressed: onPressed,
      child: Icon(
        playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
        color: Theme.of(context).colorScheme.onPrimary,
        size: 30,
      ),
    );
  }
}

enum _TrackMenuAction {
  loopParts,
  subtitles,
  speed,
  sleepTimer,
  copyTitle,
  share,
  playNext,
  queue,
  favourite,
  dislike,
  fixMetadata,
  delete,
}

/// The title the player shows for [item]: its tag, or the file name without
/// the extension.
String _displayTitle(MediaItem item) {
  final title = item.title?.trim();
  if (title != null && title.isNotEmpty) return title;
  return p.basenameWithoutExtension(item.path);
}

/// Copies a track's title, so it can be pasted into a search, a message or a
/// playlist elsewhere. Reached from the track menu everywhere, and by a long
/// press (touch) or right click (mouse) on the title itself.
Future<void> copyTrackTitle(BuildContext context, MediaItem item) async {
  await Clipboard.setData(ClipboardData(text: _displayTitle(item)));
  // Android 13+ phones already show a preview of what was copied; a second
  // message on top of it is noise.
  if (await _systemConfirmsCopy()) return;
  if (!context.mounted) return;
  Snack.show(context, context.l10n.titleCopied,
      duration: const Duration(seconds: 2));
}

bool? _systemConfirmsCopyCached;

Future<bool> _systemConfirmsCopy() async {
  if (kIsWeb || !Platform.isAndroid) return false;
  if (_systemConfirmsCopyCached case final cached?) return cached;
  try {
    const channel = MethodChannel('convert_the_spire/saf');
    final shows = await channel.invokeMethod<bool>('showsCopyConfirmation');
    return _systemConfirmsCopyCached = shows ?? false;
  } catch (_) {
    return false;
  }
}

/// Shares the current media item as the file itself. Used both by the inline
/// now-playing Share button (tablet/desktop) and by the 3-dot track menu (so
/// phones, where the inline Share button is hidden to de-clutter the row,
/// can still share).
Future<void> _shareMediaItem(BuildContext context, MediaItem item) async {
  try {
    if (item.path.startsWith('http://') || item.path.startsWith('https://')) {
      await SharePlus.instance.share(ShareParams(text: item.path));
      return;
    }
    if (await shareMediaFile(item.path, name: _displayTitle(item))) return;
    if (context.mounted) {
      Snack.show(context, context.l10n.couldNotPrepareFileSharing,
          level: SnackLevel.error);
    }
  } catch (e) {
    if (context.mounted) {
      Snack.show(context, context.l10n.couldNotShareFile(e),
          level: SnackLevel.error);
    }
  }
}

class _TrackMenuButton extends StatelessWidget {
  final PlayerState state;
  final MapEntry<int, MediaItem> entry;

  const _TrackMenuButton({required this.state, required this.entry});

  @override
  Widget build(BuildContext context) {
    final item = entry.value;
    final index = entry.key;
    final isFavourite = state.isFavourite(item.path);
    final isDisliked = state.isDisliked(item.path);

    return PopupMenuButton<_TrackMenuAction>(
      tooltip: context.l10n.trackActions,
      icon: Icon(Icons.more_vert_rounded,
          color: Theme.of(context).colorScheme.onSurfaceVariant),
      onSelected: (action) async {
        switch (action) {
          case _TrackMenuAction.loopParts:
            await showLoopSectionsSheet(context, state);
            break;
          case _TrackMenuAction.subtitles:
            await showSubtitlesSheet(context, state);
            break;
          case _TrackMenuAction.speed:
            await showSpeedDialog(context, state);
            break;
          case _TrackMenuAction.sleepTimer:
            await showSleepTimerDialog(context, state);
            break;
          case _TrackMenuAction.copyTitle:
            await copyTrackTitle(context, item);
            break;
          case _TrackMenuAction.share:
            await _shareMediaItem(context, item);
            break;
          case _TrackMenuAction.playNext:
            state.playNext(index);
            Snack.show(context, context.l10n.playNextQueued);
            break;
          case _TrackMenuAction.queue:
            state.enqueue(index);
            break;
          case _TrackMenuAction.favourite:
            state.toggleFavourite(item.path);
            break;
          case _TrackMenuAction.dislike:
            state.toggleDislike(item.path);
            break;
          case _TrackMenuAction.fixMetadata:
            final ok = await state.fixSongMetadata(item);
            if (context.mounted) {
              Snack.show(
                context,
                ok ? context.l10n.metadataFixed : context.l10n.couldNotFixMetadata,
                level: ok ? SnackLevel.info : SnackLevel.error,
              );
            }
            break;
          case _TrackMenuAction.delete:
            final confirmed = await showDialog<bool>(
              context: context,
              builder: (dialogContext) => AlertDialog(
                title: Text(context.l10n.deleteFile),
                // overflow-fix: long file names can overflow dialog content width.
                content: SingleChildScrollView(
                  child: Text(
                    context.l10n.permanentlyDeletesFromDisk(item.title ?? p.basename(item.path)),
                  ),
                ),
                actions: [
                  TextButton(
                    onPressed: () => Navigator.of(dialogContext).pop(false),
                    child: Text(context.l10n.actionCancel),
                  ),
                  FilledButton(
                    onPressed: () => Navigator.of(dialogContext).pop(true),
                    child: Text(context.l10n.actionDelete),
                  ),
                ],
              ),
            );
            if (confirmed == true) {
              final outcome = await state.deleteMediaItem(item.path);
              if (context.mounted) {
                final l10n = context.l10n;
                Snack.show(
                  context,
                  switch (outcome) {
                    DeleteOutcome.deleted ||
                    DeleteOutcome.alreadyGone =>
                      l10n.fileDeleted,
                    DeleteOutcome.cancelled => l10n.deleteCancelled,
                    DeleteOutcome.permissionLost => l10n.deleteFolderAccessLost,
                    DeleteOutcome.refused => l10n.deleteRefusedBySystem,
                    DeleteOutcome.failed => l10n.couldNotDeleteFile,
                  },
                  level: switch (outcome) {
                    DeleteOutcome.deleted ||
                    DeleteOutcome.alreadyGone =>
                      SnackLevel.info,
                    DeleteOutcome.cancelled => SnackLevel.info,
                    DeleteOutcome.permissionLost ||
                    DeleteOutcome.refused =>
                      SnackLevel.warning,
                    DeleteOutcome.failed => SnackLevel.error,
                  },
                );
              }
            }
            break;
        }
      },
      itemBuilder: (context) => [
        // Parts are marked while the track plays; speed and the sleep
        // timer are about what plays now.
        if (state.currentItem?.path == item.path) ...[
          PopupMenuItem(
            value: _TrackMenuAction.loopParts,
            child: ListTile(
              leading: const Icon(Icons.loop_rounded),
              title: Text(context.l10n.loopParts),
              contentPadding: EdgeInsets.zero,
            ),
          ),
          PopupMenuItem(
            value: _TrackMenuAction.subtitles,
            child: ListTile(
              leading: const Icon(Icons.closed_caption_rounded),
              title: Text(context.l10n.subtitles),
              contentPadding: EdgeInsets.zero,
            ),
          ),
          PopupMenuItem(
            value: _TrackMenuAction.speed,
            child: ListTile(
              leading: const Icon(Icons.speed_rounded),
              title: Text(context.l10n.playbackSpeed),
              trailing: Text(formatSpeed(state.speed)),
              contentPadding: EdgeInsets.zero,
            ),
          ),
          PopupMenuItem(
            value: _TrackMenuAction.sleepTimer,
            child: ListTile(
              leading: const Icon(Icons.bedtime_outlined),
              title: Text(context.l10n.sleepTimer),
              contentPadding: EdgeInsets.zero,
            ),
          ),
        ],
        PopupMenuItem(
          value: _TrackMenuAction.copyTitle,
          child: ListTile(
            leading: const Icon(Icons.content_copy_rounded),
            title: Text(context.l10n.copyTitle),
            contentPadding: EdgeInsets.zero,
          ),
        ),
        PopupMenuItem(
          value: _TrackMenuAction.share,
          child: ListTile(
            leading: const Icon(Icons.share),
            title: Text(context.l10n.actionShare),
            contentPadding: EdgeInsets.zero,
          ),
        ),
        PopupMenuItem(
          value: _TrackMenuAction.playNext,
          child: ListTile(
            leading: const Icon(Icons.playlist_play_rounded),
            title: Text(context.l10n.playNext),
            contentPadding: EdgeInsets.zero,
          ),
        ),
        PopupMenuItem(
          value: _TrackMenuAction.queue,
          child: ListTile(
            leading: const Icon(Icons.queue_music_rounded),
            title: Text(context.l10n.addQueue),
            contentPadding: EdgeInsets.zero,
          ),
        ),
        PopupMenuItem(
          value: _TrackMenuAction.favourite,
          child: ListTile(
            leading: Icon(
                isFavourite ? Icons.star_rounded : Icons.star_border_rounded),
            title: Text(isFavourite ? context.l10n.removeFavourite : context.l10n.addFavourite2),
            contentPadding: EdgeInsets.zero,
          ),
        ),
        PopupMenuItem(
          value: _TrackMenuAction.dislike,
          child: ListTile(
            leading: Icon(isDisliked
                ? Icons.thumb_down_alt_rounded
                : Icons.thumb_down_alt_outlined),
            title: Text(isDisliked ? context.l10n.undoDislike : context.l10n.dislike),
            contentPadding: EdgeInsets.zero,
          ),
        ),
        PopupMenuItem(
          value: _TrackMenuAction.fixMetadata,
          child: ListTile(
            leading: const Icon(Icons.auto_fix_high_rounded),
            title: Text(context.l10n.fixMetadata),
            contentPadding: EdgeInsets.zero,
          ),
        ),
        PopupMenuItem(
          value: _TrackMenuAction.delete,
          child: ListTile(
            leading: const Icon(Icons.delete_outline_rounded),
            title: Text(context.l10n.deleteFile2),
            contentPadding: EdgeInsets.zero,
          ),
        ),
      ],
    );
  }
}

// --- Tab widgets (each is its own StatelessWidget to limit rebuild scope) -----

/// BUG 2 FIX: each tab is its own widget so rebuilds from thumbnail loads only
/// repaint the visible tab, not the entire screen.

class _AllTab extends StatelessWidget {
  final List<MapEntry<int, MediaItem>> entries;
  final PlayerState state;
  final ScrollController scrollCtl;
  final void Function(PlayerState, int) onTap;
  final VoidCallback? onOpenFolder;

  /// The remembered folder while it is being reopened at startup.
  final String? restoringFolder;

  const _AllTab({
    required this.entries,
    required this.state,
    required this.scrollCtl,
    required this.onTap,
    this.onOpenFolder,
    this.restoringFolder,
  });

  @override
  Widget build(BuildContext context) {
    if (entries.isEmpty) {
      if (state.library.isEmpty && restoringFolder != null) {
        return _EmptyTabScroll(
          message: context.l10n.opening(friendlyFolderLabel(restoringFolder!)),
          busy: true,
        );
      }
      return _EmptyTabScroll(
        message: state.library.isEmpty
            ? context.l10n.libraryEmptyOpenFolderMusic
            : context.l10n.noResultsSearch,
        action: state.library.isEmpty ? onOpenFolder : null,
      );
    }

    // Keep visual parity with Songs/Videos/Fav by reusing the same grid widget.
    return _MediaGrid(entries: entries, state: state, onTap: onTap);
  }
}

class _SongsTab extends StatelessWidget {
  final List<MapEntry<int, MediaItem>> entries;
  final PlayerState state;
  final ScrollController scrollCtl;
  final void Function(PlayerState, int) onTap;

  const _SongsTab(
      {required this.entries,
      required this.state,
      required this.scrollCtl,
      required this.onTap});

  @override
  Widget build(BuildContext context) {
    if (entries.isEmpty) {
      return _EmptyTabScroll(message: context.l10n.noSongsFound);
    }
    return _MediaGrid(entries: entries, state: state, onTap: onTap);
  }
}

class _VideosTab extends StatelessWidget {
  final List<MapEntry<int, MediaItem>> entries;
  final PlayerState state;
  final ScrollController scrollCtl;
  final void Function(PlayerState, int) onTap;

  const _VideosTab(
      {required this.entries,
      required this.state,
      required this.scrollCtl,
      required this.onTap});

  @override
  Widget build(BuildContext context) {
    if (entries.isEmpty) {
      return _EmptyTabScroll(message: context.l10n.noVideosFound);
    }
    return _MediaGrid(entries: entries, state: state, onTap: onTap);
  }
}

class _FavouritesTab extends StatelessWidget {
  final List<MapEntry<int, MediaItem>> entries;
  final PlayerState state;
  final ScrollController scrollCtl;
  final void Function(PlayerState, int) onTap;

  const _FavouritesTab(
      {required this.entries,
      required this.state,
      required this.scrollCtl,
      required this.onTap});

  @override
  Widget build(BuildContext context) {
    if (entries.isEmpty) {
      return _EmptyTabScroll(
          message: context.l10n.noFavouritesYetTapStar);
    }
    return _MediaGrid(entries: entries, state: state, onTap: onTap);
  }
}

class _MediaGrid extends StatelessWidget {
  final List<MapEntry<int, MediaItem>> entries;
  final PlayerState state;
  final void Function(PlayerState, int) onTap;
  const _MediaGrid(
      {required this.entries, required this.state, required this.onTap});

  @override
  Widget build(BuildContext context) {
    // CustomScrollView (not a plain GridView) so we can lead with a
    // SliverOverlapInjector that cancels the pinned TabBar/search header
    // overlap — this keeps the first row (and the scrollbar) below that
    // header instead of being hidden behind it. The scrollable remains
    // primary so NestedScrollView still collapses the now-playing card.
    return LayoutBuilder(builder: (context, constraints) {
      // The room the grid has, not the screen's: beside the Up next panel
      // on a tablet, five columns of the screen's width were too short for
      // the lines under each picture.
      final width = constraints.maxWidth;
      final crossAxisCount = width < 500
          ? 2
          : width < 900
              ? 3
              : width < 1200
                  ? 4
                  : width < 1600
                      ? 5
                      : 6;
      const spacing = 12.0;
      final tileWidth =
          (width - spacing * (crossAxisCount - 1)) / crossAxisCount;
      // The card's margins, its 16:9 picture, and the artist and plays lines
      // under it (which grow with the text size).
      final tileHeight = 8 +
          (tileWidth - 8) * 9 / 16 +
          18 +
          MediaQuery.textScalerOf(context).scale(36);
      return PlayerBodyScrollbar(
        child: CustomScrollView(
          slivers: [
            SliverOverlapInjector(
              handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
            ),
            SliverGrid(
              gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
                crossAxisCount: crossAxisCount,
                mainAxisSpacing: spacing,
                crossAxisSpacing: spacing,
                mainAxisExtent: tileHeight,
              ),
              delegate: SliverChildBuilderDelegate(
                (ctx, i) =>
                    _MediaCard(entry: entries[i], state: state, onTap: onTap),
                childCount: entries.length,
              ),
            ),
          ],
        ),
      );
    });
  }
}

/// Body used by a tab when it has no entries. Wraps the empty hint in the
/// same overlap-injector scroll view so it aligns below the pinned header.
class _EmptyTabScroll extends StatelessWidget {
  final String message;
  final VoidCallback? action;
  final bool busy;
  const _EmptyTabScroll({required this.message, this.action, this.busy = false});

  @override
  Widget build(BuildContext context) {
    return CustomScrollView(
      slivers: [
        SliverOverlapInjector(
          handle: NestedScrollView.sliverOverlapAbsorberHandleFor(context),
        ),
        SliverFillRemaining(
          hasScrollBody: false,
          child: _EmptyHint(message: message, action: action, busy: busy),
        ),
      ],
    );
  }
}

/// Small corner badge marking a favourited or disliked item at a glance,
/// without needing to open the track menu. Favourite takes priority in the
/// rare case both are somehow set at once.
class _FavDislikeBadge extends StatelessWidget {
  final bool isFavourite;
  final bool isDisliked;

  const _FavDislikeBadge({required this.isFavourite, required this.isDisliked});

  @override
  Widget build(BuildContext context) {
    if (!isFavourite && !isDisliked) return const SizedBox.shrink();
    final icon = isFavourite ? Icons.star_rounded : Icons.thumb_down_rounded;
    final color =
        isFavourite ? Colors.amber : Theme.of(context).colorScheme.error;
    return Container(
      padding: const EdgeInsets.all(3),
      decoration: BoxDecoration(
        color: Colors.black.withValues(alpha: 0.6),
        shape: BoxShape.circle,
        border: Border.all(color: Colors.white.withValues(alpha: 0.15)),
      ),
      child: Icon(icon, size: 12, color: color),
    );
  }
}

class _MediaCard extends StatelessWidget {
  final MapEntry<int, MediaItem> entry;
  final PlayerState state;
  final void Function(PlayerState, int) onTap;

  const _MediaCard(
      {required this.entry, required this.state, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final item = entry.value;
    final idx = entry.key;
    final cs = Theme.of(context).colorScheme;
    if (item.thumbnailData == null) {
      Future.microtask(() => state.requestThumbnailForIndex(idx));
    }
    return Card(
      clipBehavior: Clip.hardEdge,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
      child: InkWell(
        onTap: () => onTap(state, idx),
        onLongPress: () => copyTrackTitle(context, item),
        onSecondaryTap: () => copyTrackTitle(context, item),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            AspectRatio(
              aspectRatio: 16 / 9,
              child: Stack(
                children: [
                  Positioned.fill(
                    child:
                        state.thumbnailForItem(item, size: 0, expand: true) ??
                            Container(color: cs.surfaceContainerHighest),
                  ),
                  if (state.isFavourite(item.path) ||
                      state.isDisliked(item.path))
                    Positioned(
                      top: 6,
                      right: 6,
                      child: _FavDislikeBadge(
                        isFavourite: state.isFavourite(item.path),
                        isDisliked: state.isDisliked(item.path),
                      ),
                    ),
                  Positioned(
                    left: 0,
                    right: 0,
                    bottom: 0,
                    child: Container(
                      height: 56,
                      decoration: BoxDecoration(
                        gradient: LinearGradient(
                          colors: [
                            Colors.transparent,
                            cs.surface.withOpacity(0.9)
                          ],
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                        ),
                      ),
                      padding: const EdgeInsets.symmetric(
                          horizontal: 8, vertical: 6),
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.end,
                        children: [
                          Expanded(
                            child: Text(
                              item.title ?? p.basename(item.path),
                              style: TextStyle(
                                  color: cs.onSurface,
                                  fontWeight: FontWeight.w600),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          const SizedBox(width: 6),
                          if (item.type == MediaType.video)
                            Icon(Icons.videocam, size: 18, color: cs.onSurface),
                          const SizedBox(width: 4),
                          _TrackMenuButton(state: state, entry: entry),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.all(8.0),
              child: Row(
                children: [
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          item.resolvedArtist,
                          style: TextStyle(
                              color: cs.onSurfaceVariant, fontSize: 13),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                        // "0 plays • 0:00.000" on every new file said
                        // nothing and looked broken.
                        if (item.playCount > 0) ...[
                          const SizedBox(height: 2),
                          Text(
                            context.l10n.plays(item.playCount,
                                _formatPlayedDuration(item.totalPlayedDuration)),
                            style: TextStyle(
                                color: cs.onSurfaceVariant, fontSize: 11),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ],
                    ),
                  ),
                  if (item.duration != null) ...[
                    const SizedBox(width: 8),
                    Text(_formatDuration(item.duration!),
                        style: TextStyle(
                            color: cs.onSurfaceVariant, fontSize: 12)),
                  ]
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  static String _formatDuration(Duration d) {
    final mm = d.inMinutes.remainder(60).toString().padLeft(2, '0');
    final ss = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    final hh = d.inHours;
    if (hh > 0) return '$hh:$mm:$ss';
    return '$mm:$ss';
  }

  static String _formatPlayedDuration(Duration d) {
    final h = d.inHours;
    final mm = d.inMinutes.remainder(60).toString();
    final ss = d.inSeconds.remainder(60).toString().padLeft(2, '0');
    return h > 0 ? '$h:${mm.padLeft(2, '0')}:$ss' : '$mm:$ss';
  }
}

// --- Reusable tile / card components -----------------------------------------

class _EmptyHint extends StatelessWidget {
  final String message;

  /// Opens a folder; shown as a button under the message.
  final VoidCallback? action;
  final bool busy;

  const _EmptyHint({required this.message, this.action, this.busy = false});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 32),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (busy)
              const SizedBox(
                width: 48,
                height: 48,
                child: CircularProgressIndicator(),
              )
            else
              Icon(Icons.music_note, size: 72, color: theme.disabledColor),
            const SizedBox(height: 16),
            Text(
              message,
              textAlign: TextAlign.center,
              style: theme.textTheme.bodyMedium
                  ?.copyWith(color: theme.disabledColor),
            ),
            if (action != null) ...[
              const SizedBox(height: 20),
              FilledButton.icon(
                autofocus: true,
                onPressed: action,
                icon: const Icon(Icons.folder_open_rounded),
                label: Text(context.l10n.openFolder),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  final String text;

  const _SectionHeader({required this.text});

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 6),
      child: Text(
        text,
        style:
            theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.bold),
      ),
    );
  }
}

/// Disables the platform-automatic desktop scrollbars for a subtree.
///
/// The player's outer [NestedScrollView] would otherwise get an automatic
/// scrollbar whose track spans the *whole* viewport - including the area
/// behind the pinned TabBar/search header - so its thumb disappears
/// underneath that sticky header. The tab bodies instead get an explicit
/// [PlayerBodyScrollbar] confined to the area below the header.
class PlayerNoAutoScrollbars extends StatelessWidget {
  final Widget child;
  const PlayerNoAutoScrollbars({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    return ScrollConfiguration(
      behavior: ScrollConfiguration.of(context).copyWith(scrollbars: false),
      child: child,
    );
  }
}

/// Scrollbar that respects the NestedScrollView's pinned header overlap.
///
/// In a NestedScrollView, the body extends behind pinned headers. This widget
/// ensures the scrollbar track starts below the pinned header area, keeping
/// the thumb fully visible at all times.
class PlayerBodyScrollbar extends StatelessWidget {
  final Widget child;
  const PlayerBodyScrollbar({super.key, required this.child});

  @override
  Widget build(BuildContext context) {
    // Try to get the overlap handle from NestedScrollView
    SliverOverlapAbsorberHandle? handle;
    try {
      handle = NestedScrollView.sliverOverlapAbsorberHandleFor(context);
    } catch (_) {
      // Not inside a NestedScrollView - use plain scrollbar
      return Scrollbar(thumbVisibility: true, child: child);
    }

    // The handle is read during layout: the header slivers are laid out
    // before the body, so it already holds this frame's header height. The
    // handle does not notify when that height is set, so listening to it
    // (an AnimatedBuilder did) read it before the first layout and left the
    // inset at 0 or stale (issue #41). The closure needs an explicit `!`
    // because the promotion of `handle` does not flow into it.
    return LayoutBuilder(
      builder: (context, _) {
        final overlapExtent = handle!.layoutExtent ?? 0.0;

        // Only the top of the body sits behind the pinned header, so only
        // the top is padded. A mainAxisMargin shrinks both ends: the thumb
        // then started inside the search bar and stopped short of the bottom
        // of the screen.
        return RawScrollbar(
          thumbVisibility: true,
          thickness: 8,
          radius: const Radius.circular(4),
          padding: EdgeInsets.only(top: overlapExtent),
          child: child,
        );
      },
    );
  }
}

class _FixedHeightSliverDelegate extends SliverPersistentHeaderDelegate {
  final double height;
  final Widget child;

  _FixedHeightSliverDelegate({required this.height, required this.child});

  @override
  double get minExtent => height;

  @override
  double get maxExtent => height;

  @override
  Widget build(
      BuildContext context, double shrinkOffset, bool overlapsContent) {
    return SizedBox(height: height, child: child);
  }

  @override
  bool shouldRebuild(covariant _FixedHeightSliverDelegate oldDelegate) {
    return height != oldDelegate.height || child != oldDelegate.child;
  }
}

class _SongTile extends StatelessWidget {
  final PlayerState state;
  final MapEntry<int, MediaItem> entry;
  final void Function(PlayerState, int) onTap;

  const _SongTile(
      {required this.state, required this.entry, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final item = entry.value;
    final index = entry.key;

    // Ensure thumbnails are generated for visible items.
    // Request thumbnail lazily. If this item is currently playing, request immediately.
    if (state.isPlayingPath(item.path)) {
      Future.microtask(() => state.requestThumbnailForIndex(index));
    } else {
      if (item.thumbnailData == null) {
        // For offscreen items the grid/list builder won't create widgets,
        // so this call typically runs only for visible items.
        Future.microtask(() => state.requestThumbnailForIndex(index));
      }
    }

    final isFav = state.isFavourite(item.path);
    final isDisliked = state.isDisliked(item.path);

    return GestureDetector(
      onSecondaryTap: () => copyTrackTitle(context, item),
      child: ListTile(
        leading: Stack(
          clipBehavior: Clip.none,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(8),
              child: state.thumbnailForItem(item, size: 56) ??
                  Container(
                    width: 56,
                    height: 56,
                    color: Theme.of(context)
                        .colorScheme
                        .onSurface
                        .withValues(alpha: 0.11),
                    child: Icon(Icons.music_note,
                        color: Theme.of(context).colorScheme.onSurfaceVariant),
                  ),
            ),
            if (isFav || isDisliked)
              Positioned(
                right: -4,
                bottom: -4,
                child:
                    _FavDislikeBadge(isFavourite: isFav, isDisliked: isDisliked),
              ),
          ],
        ),
        title: Text(
          item.title ?? p.basename(item.path),
          style: TextStyle(color: Theme.of(context).colorScheme.onSurface),
        ),
        subtitle: Text(
          item.resolvedArtist,
          style: TextStyle(color: Theme.of(context).colorScheme.onSurfaceVariant),
        ),
        trailing: state.isPlayingPath(item.path)
            ? Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.equalizer, color: Colors.green),
                  const SizedBox(width: 8),
                  _TrackMenuButton(state: state, entry: entry),
                ],
              )
            : _TrackMenuButton(state: state, entry: entry),
        onTap: () => onTap(state, index),
        onLongPress: () => copyTrackTitle(context, item),
      ),
    );
  }
}
