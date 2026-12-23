import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../config/build_flags.dart';
import '../config/full_mode_access.dart';
import '../models/app_settings.dart';
import '../models/convert_result.dart';
import '../models/media_part.dart';
import '../models/preview_item.dart';
import '../models/queue_item.dart';
import '../models/search_result.dart' as models;
import '../services/ad_service.dart';
import '../services/android_saf.dart';
import '../services/bulk_import_service.dart';
import '../services/convert_service.dart';
import '../services/download_keep_alive.dart';
import '../services/download_service.dart';
import '../services/file_organization_service.dart';
import '../services/foreground_service.dart';
import '../services/installer_service.dart';
import '../services/log_service.dart';
import '../services/metadata_service.dart';
import '../services/multi_source_search_service.dart';
import '../services/notification_service.dart';
import '../services/platform_dirs.dart';
import '../services/play_store_update_service.dart';
import '../services/playlist_service.dart';
import '../services/podcast_auto_downloader.dart';
import '../services/podcast_feed.dart';
import '../services/podcast_library.dart';
import '../services/preview_player_service.dart';
import '../services/review_service.dart';
import '../services/settings_store.dart';
import '../services/statistics_service.dart';
import '../services/vault_settings_bridge.dart';
import '../services/watched_playlist_service.dart';
import '../services/youtube_service.dart';
import '../utils/safe_json.dart';
import '../vault/services/torrent_engine_service.dart';
import '../vault/services/torrent_service.dart';

/// A request sent from Quick Download to the Playlist tab when a playlist URL
/// is detected. The notifier is cleared after the request is processed.
class PendingPlaylistRequest {
  final String url;
  final String folder;
  final String format;
  final String quality;

  const PendingPlaylistRequest({
    required this.url,
    required this.folder,
    this.format = 'mp3',
    this.quality = 'best',
  });
}

class AppController extends ChangeNotifier {
  static const int _maxQueueCap = 1000;
  static const String _downloadIdMapKey = 'download_id_map';
  final SettingsStore settingsStore;
  final YouTubeService youtube;
  final DownloadService downloadService;
  final ConvertService convertService;
  final InstallerService installerService;
  final LogService logs;

  // -- New feature services ----------------------------------------------
  final MultiSourceSearchService searchService;
  final PreviewPlayerService previewPlayer;
  final PlaylistService playlistService;
  final WatchedPlaylistService watchedPlaylistService;
  final BulkImportService bulkImportService;
  final MusicBrainzService musicBrainzService;
  final LyricsService lyricsService;
  final FileOrganizationService fileOrganizationService;
  final StatisticsService statisticsService;
  final NotificationService notificationService;

  AppSettings? _settings;
  AppSettings? get settings => _settings;
  // Active tab index for the shell (0-14). Restored once at startup.
  int _activeTabIndex = 13;
  int get activeTabIndex => _activeTabIndex;

  // Onboarding/version gating
  bool onboardingChecked = false;
  bool needsOnboarding = false;

  /// True when this device has never finished onboarding: a first launch,
  /// as opposed to an update.
  bool isFreshInstall = false;
  String? currentAppVersion;
  Timer? _playStoreUpdateTimer;

  bool previewLoading = false;
  List<PreviewItem> previewItems = <PreviewItem>[];
  List<QueueItem> queue = <QueueItem>[];
  static const _queueKey = 'persisted_queue';
  final Map<String, DownloadToken> _tokens = {};
  final List<ConvertResult> convertResults = <ConvertResult>[];
  Future<String?>? _ffmpegInstall;

  /// Notifier for cross-tab playlist requests from Quick Download.
  final ValueNotifier<PendingPlaylistRequest?> pendingPlaylistRequest =
      ValueNotifier(null);

  bool _downloadAllRunning = false;
  bool _notifyPending = false;
  late final VoidCallback _fullModeListener;
  Future<void> Function()? onLibraryRefreshRequested;

  // Burst detection: reload-error timestamps within the window.
  // Three or more within 5 minutes triggers a queue pause.
  final List<DateTime> _reloadErrorTimestamps = [];
  DateTime? _burstPauseUntil;
  // Dedup for burst-pause logging: the end-timestamp of the pause whose
  // "Pausing downloads…" line was already emitted. The line is logged on the
  // transition into a pause (and once on resume), never on every 15-second
  // worker poll — a 7-minute pause previously produced ~(420/15)×workers
  // identical entries in the Application Logs screen.
  DateTime? _loggedBurstPauseUntil;
  static const Duration _burstWindow = Duration(minutes: 5);
  static const int _burstThreshold = 3;
  static const Duration _burstPauseDuration = Duration(minutes: 7);

  void scheduleNotify() {
    _syncKeepAlive();
    if (_notifyPending) return;
    _notifyPending = true;
    Future.microtask(() {
      _notifyPending = false;
      if (hasListeners) {
        notifyListeners();
      }
    });
  }

  /// Tells the Android foreground service how much work is in flight, so the
  /// process survives the screen going off (issue #7).
  void _syncKeepAlive() {
    if (!ForegroundService.isSupported) return;
    final working = queue
        .where((item) =>
            item.status == DownloadStatus.downloading ||
            item.status == DownloadStatus.converting)
        .toList();
    final waiting =
        queue.where((item) => item.status == DownloadStatus.queued).length;
    final active = working.length + waiting;

    String text;
    int progress = -1;
    if (working.length == 1) {
      final item = working.first;
      progress = item.progress.clamp(0, 100);
      final more = active - 1;
      text = more > 0 ? '${item.title} (+$more waiting)' : item.title;
    } else if (working.isNotEmpty) {
      text = '${working.length} downloading, $waiting waiting';
    } else if (waiting > 0) {
      text = '$waiting waiting';
    } else {
      text = 'Finishing up';
    }

    DownloadKeepAlive.instance
        .report(active: active, text: text, progress: progress);
  }

  Timer? _torrentKeepAliveTimer;

  /// Reports running torrents to the keep-alive.
  ///
  /// Torrents live in their own engine, outside the download queue, so they
  /// are counted separately. Without this the phone froze torrent downloads on
  /// lock even though queue downloads kept going. The engine is only read if
  /// something already created it, so this never starts DHT on its own.
  void _syncTorrentKeepAlive() {
    final engine = TorrentEngineService.existingInstance;
    final count = engine == null ? 0 : engine.activeDownloadIds.length;
    DownloadKeepAlive.instance.report(
      active: count,
      text:
          count == 1 ? '1 torrent downloading' : '$count torrents downloading',
      source: DownloadKeepAlive.torrentsSource,
    );
  }

  /// Pauses everything that is running. Used by the Stop action on the
  /// download notification, which has to reach Dart rather than just dismiss
  /// the notification.
  Future<void> pauseAllDownloads() async {
    final running = queue
        .where((item) =>
            item.status == DownloadStatus.downloading ||
            item.status == DownloadStatus.converting ||
            item.status == DownloadStatus.queued)
        .toList();
    for (final item in running) {
      try {
        cancelDownload(item);
      } catch (e) {
        logs.add('pauseAllDownloads: could not stop ${item.title}: $e');
      }
    }
    final torrents =
        TorrentEngineService.existingInstance?.pauseActiveDownloads() ?? 0;
    logs.add('Downloads paused (${running.length} item(s), '
        '$torrents torrent(s)).');
    await DownloadKeepAlive.instance.stopNow();
    scheduleNotify();
  }

  AppController({
    required this.settingsStore,
    required this.youtube,
    required this.downloadService,
    required this.convertService,
    required this.installerService,
    required this.logs,
    required this.searchService,
    required this.previewPlayer,
    required this.playlistService,
    required this.watchedPlaylistService,
    required this.bulkImportService,
    required this.musicBrainzService,
    required this.lyricsService,
    required this.fileOrganizationService,
    required this.statisticsService,
    required this.notificationService,
  }) {
    _fullModeListener = _handleFullModeChanged;
    FullModeAccess.instance.addListener(_fullModeListener);
  }

  void _handleFullModeChanged() {
    scheduleNotify();
  }

  Future<void> init() async {
    _settings = await settingsStore.load();
    if (_settings != null) {
      await VaultSettingsBridge.pushHostSettingsToVault(_settings!);
    }
    try {
      await forgetSharedDownloadPaths();
    } catch (e) {
      logs.add('Clearing shared download names failed: $e');
    }
    // Load non-critical services individually so a single failure doesn't
    // prevent the app from starting. Errors are logged and initialization
    // continues.
    try {
      await statisticsService.load();
    } catch (e, st) {
      logs.add('StatisticsService failed to load: $e');
      if (kDebugMode) debugPrint('StatisticsService.load error: $e\n$st');
    }
    try {
      await notificationService.initialize();
    } catch (e, st) {
      logs.add('NotificationService failed to initialize: $e');
      if (kDebugMode) {
        debugPrint('NotificationService.initialize error: $e\n$st');
      }
    }
    if (ForegroundService.isSupported) {
      DownloadKeepAlive.instance.appName = getAppTitle();
      DownloadKeepAlive.instance.channelName = 'Downloads';
      ForegroundService.attach();
      ForegroundService.onPauseRequested = () {
        unawaited(pauseAllDownloads());
      };
      _torrentKeepAliveTimer = Timer.periodic(
        const Duration(seconds: 3),
        (_) => _syncTorrentKeepAlive(),
      );
    }

    scheduleNotify();

    if (!kIsWeb && Platform.isAndroid && kIsGithubRelease) {
      unawaited(_requestBatteryOptimizationExemption());
    }

    // Restore last selected tab (if present). Only restore once during
    // controller initialization to avoid racing with manual navigation.
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getInt('last_tab');
      if (saved != null) {
        var selected = saved;
        if (selected == 2) selected = 13; // never restore directly into browser
        if (!isTabVisibleInCurrentBuild(selected)) selected = 13;
        _activeTabIndex = selected;
        if (kDebugMode) {
          debugPrint('[AppController] restored last_tab -> $_activeTabIndex');
        }
      }
    } catch (e) {
      if (kDebugMode) debugPrint('[AppController] prefs restore failed: $e');
    }

    // Check whether onboarding needs to be shown for this app version.
    unawaited(checkOnboardingStatus());

    // Load persisted queue (if any)
    try {
      await _loadQueue();
    } catch (_) {}

    // Auto-install FFmpeg on boot (desktop only; mobile bundles FFmpegKit)
    if (!kIsWeb &&
        (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
      _ensureFfmpegOnBoot();
      _ensureYtDlpOnBoot();
    }

    // Start periodic watched playlist checks while app is alive.
    watchedPlaylistService.startAutoCheck(interval: const Duration(hours: 4));
    podcastAutoDownloader.start();

    if (!kIsWeb && Platform.isAndroid && kPlayStoreBuild) {
      _playStoreUpdateTimer?.cancel();
      _playStoreUpdateTimer = Timer(const Duration(seconds: 5), () {
        unawaited(PlayStoreUpdateService.checkForUpdate());
      });
    }
  }

  /// Programmatic tab switch. Persists preference and updates the active index.
  void switchToTab(int index) {
    if (index < 0 || index > 14) return;
    if (index == _activeTabIndex) return;
    if (kDebugMode) {
      debugPrint(
          '[AppController] switchToTab requested: $_activeTabIndex -> $index');
    }
    _activeTabIndex = index;
    // Persist asynchronously; don't await here.
    SharedPreferences.getInstance()
        .then((prefs) => prefs.setInt('last_tab', index));
  }

  /// Fire-and-forget FFmpeg check at startup so it's ready before downloads.
  void _ensureFfmpegOnBoot() {
    unawaited(Future(() async {
      final settings = _settings;
      if (settings == null) return;
      final resolved = await downloadService.ffmpeg
          .resolveAvailablePath(settings.ffmpegPath);
      if (resolved != null) {
        // Already available - persist resolved path if it wasn't saved
        if (settings.ffmpegPath != resolved) {
          await saveSettings(settings.copyWith(ffmpegPath: resolved));
        }
        return;
      }
      // Not found - attempt auto-install (Windows only; Linux/macOS log a hint)
      try {
        _ffmpegInstall ??= _installFfmpeg(settings);
        await _ffmpegInstall;
      } catch (e) {
        logs.add('FFmpeg not found on startup: $e');
      } finally {
        _ffmpegInstall = null;
      }
    }).catchError((_) {}));
  }

  Future<void> _requestBatteryOptimizationExemption() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      const key = 'battery_optimization_exemption_requested';
      if (prefs.getBool(key) == true) return;
      await prefs.setBool(key, true);
      await const MethodChannel('com.torrentspire.ai/battery')
          .invokeMethod<void>('requestBatteryOptimizationExemption');
    } catch (e) {
      if (kDebugMode) {
        debugPrint('[AppController] battery exemption request skipped: $e');
      }
    }
  }

  /// Fire-and-forget yt-dlp check at startup so HD downloads work immediately.
  void _ensureYtDlpOnBoot() {
    unawaited(Future(() async {
      final settings = _settings;
      if (settings == null) return;
      // Start and end only, once each: progress arrives for every chunk,
      // and the log filled with dozens of the same "(0%)" line.
      void Function(int, String) logEnds() {
        int? last;
        return (pct, message) {
          if ((pct == 0 || pct == 100) && pct != last) {
            last = pct;
            logs.add('yt-dlp $message ($pct%)');
          }
        };
      }

      try {
        final path = await downloadService.ytDlp.ensureAvailable(
          configuredPath: settings.ytDlpPath,
          onProgress: logEnds(),
        );
        if (settings.ytDlpPath != path) {
          await saveSettings(settings.copyWith(ytDlpPath: path));
        }
        logs.add('yt-dlp ready: $path');
        // The Microsoft Store package comes with yt-dlp and downloads no
        // program on its own at start; updating it is left to the user
        // (Settings) and to the Store's updates of the app.
        if (kMsStoreBuild) return;
        // Attempt to update to latest version in the background
        try {
          final updatedPath = await downloadService.ytDlp.updateYtDlp(
            configuredPath: settings.ytDlpPath,
            onProgress: logEnds(),
          );
          if (updatedPath != settings.ytDlpPath) {
            await saveSettings(settings.copyWith(ytDlpPath: updatedPath));
          }
        } catch (_) {}
      } catch (e) {
        logs.add('yt-dlp auto-download skipped: $e');
      }
    }).catchError((_) {}));
  }

  Future<void> saveSettings(AppSettings next) async {
    _settings = next;
    await settingsStore.save(next);
    await VaultSettingsBridge.pushHostSettingsToVault(next);
    scheduleNotify();
  }

  Future<void> pushHostSettingsToVault() async {
    if (_settings == null) return;
    await VaultSettingsBridge.pushHostSettingsToVault(_settings!);
  }

  Future<void> pullVaultSettingsIntoHost() async {
    if (_settings == null) return;
    final merged =
        await VaultSettingsBridge.pullVaultSettingsIntoHost(_settings!);
    if (merged.downloadDirTorrents == _settings!.downloadDirTorrents) return;
    _settings = merged;
    await settingsStore.save(merged);
    scheduleNotify();
  }

  Future<void> checkOnboardingStatus() async {
    try {
      final info = await PackageInfo.fromPlatform();
      currentAppVersion = info.version;
      final prefs = await SharedPreferences.getInstance();
      final seen = prefs.getString('onboardingSeenVersion');
      // The tour is for a first launch (see OnboardingScreen). It used to run
      // again after every update; updates now get the What's new dialog.
      isFreshInstall = seen == null;
      needsOnboarding = isFreshInstall;
    } catch (e) {
      needsOnboarding = false;
    } finally {
      onboardingChecked = true;
      scheduleNotify();
    }
  }

  /// The longest a manual refresh may take before it gives up and returns.
  ///
  /// Refresh used to await every watched-playlist fetch in turn with no
  /// timeout, so on Windows - where watched playlists are common - the
  /// spinner ran until the slowest host answered, or forever (issue #7).
  static const Duration refreshTimeout = Duration(seconds: 8);

  /// Reloads settings and rebuilds local state. Bounded by [refreshTimeout].
  ///
  /// The watched-playlist check is network work that can legitimately take
  /// minutes, so it runs in the background with its own feedback rather than
  /// holding the spinner.
  Future<void> refreshAll() async {
    if (_settings == null) return;

    try {
      await _refreshLocalState().timeout(refreshTimeout);
    } on TimeoutException {
      logs.add('refreshAll: timed out after ${refreshTimeout.inSeconds}s');
    } catch (e, st) {
      logs.add('refreshAll: failed: $e');
      if (kDebugMode) debugPrint('refreshAll failed: $e');
      if (kDebugMode) debugPrint(st.toString());
    }

    unawaited(checkWatchedPlaylistsInBackground());
    scheduleNotify();
  }

  Future<void> _refreshLocalState() async {
    final loaded = await settingsStore.load();
    _settings = loaded;
  }

  /// Runs the watched-playlist check without blocking the caller.
  ///
  /// Re-entrancy is handled inside the service, so a manual refresh during the
  /// 3-hourly auto-check joins that run instead of starting a second one.
  Future<void> checkWatchedPlaylistsInBackground() async {
    try {
      final newTracks = await watchedPlaylistService.checkAllPlaylists();
      if (newTracks > 0) {
        logs.add('Watched playlists: $newTracks new track(s).');
        await notificationService.showActiveDownloadsBanner(newTracks);
        scheduleNotify();
      }
    } catch (e, st) {
      logs.add('Watched playlist check failed: $e');
      if (kDebugMode) debugPrint('watched playlist check failed: $e');
      if (kDebugMode) debugPrint(st.toString());
    }
  }

  /// Called by the app when the lifecycle state changes. Used to adjust
  /// Android notification behavior (allow dismissal when app is backgrounded).
  void handleAppLifecycleState(AppLifecycleState state) {
    try {
      if (!kIsWeb && Platform.isAndroid) {
        // If downloads banner is shown, make it dismissible while the app
        // is backgrounded so the user can swipe it away. When the app
        // resumes we re-show it as ongoing to indicate active work.
        final remaining =
            queue.where((item) => item.status == DownloadStatus.queued).length;
        if (remaining > 0) {
          if (state == AppLifecycleState.paused ||
              state == AppLifecycleState.inactive ||
              state == AppLifecycleState.detached) {
            unawaited(notificationService.showActiveDownloadsBanner(remaining,
                ongoing: false));
          } else if (state == AppLifecycleState.resumed) {
            unawaited(notificationService.showActiveDownloadsBanner(remaining,
                ongoing: true));
          }
        }
      }
    } catch (_) {}
  }

  Future<void> completeOnboarding() async {
    final v = currentAppVersion ?? 'unknown';
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('onboardingSeenVersion', v);
    needsOnboarding = false;
    scheduleNotify();
  }

  /// Update the application's theme preference and persist it.
  Future<void> setThemeMode(ThemeMode mode) async {
    if (_settings == null) return;
    final str = switch (mode) {
      ThemeMode.light => 'light',
      ThemeMode.dark => 'dark',
      ThemeMode.system => 'system',
    };
    await saveSettings(_settings!.copyWith(themeMode: str));
  }

  Future<void> preview(String url, bool expandPlaylist,
      {int startIndex = 0, int? limit}) async {
    if (_settings == null) {
      return;
    }
    if (!isYouTubeConversionEnabledInCurrentBuild && _isYouTubeUrl(url)) {
      logs.add('Preview blocked by build policy for YouTube URL.');
      previewItems = <PreviewItem>[];
      previewLoading = false;
      scheduleNotify();
      return;
    }

    previewLoading = true;
    scheduleNotify();
    try {
      final items = await youtube.preview(
        url,
        expandPlaylist: expandPlaylist,
        limit: limit ?? _settings!.previewMaxEntries,
        startIndex: startIndex,
      );
      previewItems = items;
      logs.add('Preview loaded: ${items.length} items');
    } catch (e) {
      logs.add('Preview failed: $e');
      previewItems = <PreviewItem>[];
    } finally {
      previewLoading = false;
      scheduleNotify();
    }
  }

  void addToQueue(PreviewItem item, String format,
      {String? videoQuality, String? outputFolder, MediaPart? part}) {
    if (queue.any(
        (q) => q.url == item.url && q.format == format && q.part == part)) {
      return;
    }
    if (queue.length >= _maxQueueCap) {
      logs.add(
        'Queue limit reached ($_maxQueueCap items). Remove completed items to add more.',
      );
      return;
    }
    queue = List<QueueItem>.from(queue)
      ..add(
        QueueItem(
          url: item.url,
          title: item.title,
          format: format,
          uploader: item.uploader,
          thumbnailBytes: null,
          progress: 0,
          status: DownloadStatus.queued,
          outputPath: null,
          outputFolder: outputFolder,
          error: null,
          videoQuality: videoQuality,
          part: part,
        ),
      );
    scheduleNotify();
    unawaited(_saveQueue());
  }

  /// Puts podcast [episodes] in the download queue as mp3 and returns how many
  /// were added (an episode that is already queued is not added twice).
  int queuePodcastEpisodes(Iterable<PodcastEpisode> episodes) {
    final before = queue.length;
    for (final e in episodes) {
      addToQueue(
        PreviewItem(
          id: e.url,
          title: e.title,
          url: e.url,
          uploader: '',
          duration: e.duration,
          thumbnailUrl: null,
        ),
        'mp3',
      );
    }
    return queue.length - before;
  }

  /// Downloads the new episodes of the podcast feeds that are switched to do
  /// so, while the app is open.
  late final PodcastAutoDownloader podcastAutoDownloader =
      PodcastAutoDownloader(
    library: PodcastLibrary(),
    onNewEpisodes: (feedTitle, episodes) async {
      // A full queue drops what does not fit: say so before adding any, so
      // they are tried again at the next check instead of counting as handled.
      if (queue.length + episodes.length > _maxQueueCap) {
        throw StateError('The download queue is full');
      }
      final added = queuePodcastEpisodes(episodes);
      if (added > 0) {
        logs.add('Podcast "$feedTitle": $added new episode(s) queued.');
        unawaited(downloadAll());
      }
    },
  );

  void removeFromQueue(QueueItem item) {
    final key = item.key;
    _tokens[key]?.cancel();
    queue = List<QueueItem>.from(queue)..removeWhere((q) => q.key == item.key);
    scheduleNotify();
    unawaited(_saveQueue());
  }

  Future<void> downloadSingle(QueueItem item) async {
    final settings = _settings;
    if (settings == null) {
      return;
    }

    // Respect an in-progress burst-pause no matter who's calling this -
    // worker() already waits for it, but resumeDownload() and the UI's
    // retry button call this function directly and were bypassing it.
    while (isBurstPaused) {
      await Future.delayed(const Duration(seconds: 15));
    }

    // Resolve title if it's still a raw URL (user downloaded without preview)
    // Only attempt YouTube metadata fetch for YouTube URLs
    final isYouTube = _isYouTubeUrl(item.url);
    if (!isYouTubeConversionEnabledInCurrentBuild && isYouTube) {
      _updateQueue(
        item,
        item.copyWith(
          status: DownloadStatus.failed,
          error:
              'YouTube download/conversion is disabled in this Play Store build.',
        ),
      );
      return;
    }
    if (isYouTube &&
        (item.title.startsWith('http://') ||
            item.title.startsWith('https://'))) {
      try {
        final video = await downloadService.yt.videos
            .get(item.url)
            .timeout(const Duration(seconds: 15));
        final resolved = item.copyWith(title: video.title);
        _updateQueue(item, resolved);
        item = resolved;
      } catch (_) {
        // Keep URL title if resolution fails
      }
    }

    final token = DownloadToken();
    final key = item.key;
    _tokens[key] = token;

    // Determine destination folder for this item:
    final explicitOutputFolder = item.outputFolder?.trim();
    final perFormatFolder = explicitOutputFolder?.isNotEmpty == true
        ? explicitOutputFolder
        : (item.format.toLowerCase() == 'mp3'
            ? settings.downloadDirMp3?.trim()
            : item.format.toLowerCase() == 'm4a'
                ? settings.downloadDirM4a?.trim()
                : item.format.toLowerCase() == 'mp4'
                    ? settings.downloadDirMp4?.trim()
                    : null);
    final downloadFolder = perFormatFolder?.isNotEmpty == true
        ? perFormatFolder!
        : settings.downloadDir.trim();
    final createFormatSubfolders = (perFormatFolder?.isNotEmpty == true)
        ? false
        : settings.createFormatSubfolders;

    // Preflight disk space check (200MB buffer)
    final hasSpace = await downloadService.hasEnoughDiskSpace(downloadFolder,
        requiredBytes: 200 * 1024 * 1024);
    if (!hasSpace) {
      final updated = item.copyWith(
          status: DownloadStatus.failed,
          error: 'Insufficient disk space (at least 200MB required).');
      _updateQueue(item, updated);
      _tokens.remove(key);
      return;
    }

    _updateQueue(
        item,
        item.copyWith(
            status: DownloadStatus.downloading, progress: 0, error: null));
    logs.add(
        'Preparing download: ${item.title} [${item.format.toUpperCase()}]');

    String? ffmpegPath = settings.ffmpegPath;
    try {
      ffmpegPath = await _ensureFfmpegPath(settings, item.format);
    } catch (e) {
      final msg = _cleanError(e);
      final updated = item.copyWith(status: DownloadStatus.failed, error: msg);
      _updateQueue(item, updated);
      logs.add('FFmpeg setup failed: $msg');
      _tokens.remove(key);
      return;
    }

    // "Retry count (0-10)" in Settings: retries after the first attempt. It
    // was taken as the number of attempts and capped at 5, so 10 gave 4
    // retries and 1 none.
    final maxAttempts = (_settings?.retryCount ?? 2).clamp(0, 10) + 1;
    final cookiesFile = settings.youtubeAuthEnabled
        ? settings.youtubeCookiesFile?.trim()
        : null;
    final cookiesFromBrowser = settings.youtubeAuthEnabled
        ? settings.youtubeCookiesFromBrowser?.trim()
        : null;
    for (int attempt = 1; attempt <= maxAttempts; attempt++) {
      if (token.cancelled) break;
      try {
        final previewItem = PreviewItem(
          id: item.url,
          title: item.title,
          url: item.url,
          uploader: item.uploader ?? '',
          duration: null,
          thumbnailUrl: null,
        );

        DownloadResult result;
        if (isYouTube) {
          // YouTube → use youtube_explode_dart (with yt-dlp fast-path on desktop)
          result = await downloadService.download(
            previewItem,
            replaceablePath:
                item.part == null ? await _recordedPathFor(item.url) : null,
            format: item.format,
            outputDir: downloadFolder,
            ffmpegPath: ffmpegPath,
            token: token,
            ytDlpPath: settings.ytDlpPath,
            sponsorBlockEnabled: settings.sponsorBlockEnabled,
            createFormatSubfolders: createFormatSubfolders,
            cookiesFile: (cookiesFile != null && cookiesFile.isNotEmpty)
                ? cookiesFile
                : null,
            cookiesFromBrowser:
                (cookiesFromBrowser != null && cookiesFromBrowser.isNotEmpty)
                    ? cookiesFromBrowser
                    : null,
            onProgress: (pct, status, {String? speed, String? eta}) {
              final updated = item.copyWith(
                  progress: pct, status: status, speed: speed, eta: eta);
              _updateQueue(item, updated);
            },
            preferredVideoQuality:
                item.videoQuality ?? settings.preferredVideoQuality,
            preferredAudioBitrate: settings.preferredAudioBitrate,
            part: item.part,
          );
        } else {
          // Non-YouTube → route to yt-dlp generic download
          result = await downloadService.downloadGeneric(
            previewItem,
            part: item.part,
            format: item.format,
            outputDir: downloadFolder,
            ffmpegPath: ffmpegPath,
            token: token,
            ytDlpPath: settings.ytDlpPath,
            sponsorBlockEnabled: settings.sponsorBlockEnabled,
            createFormatSubfolders: createFormatSubfolders,
            cookiesFile: (cookiesFile != null && cookiesFile.isNotEmpty)
                ? cookiesFile
                : null,
            cookiesFromBrowser:
                (cookiesFromBrowser != null && cookiesFromBrowser.isNotEmpty)
                    ? cookiesFromBrowser
                    : null,
            onProgress: (pct, status, {String? speed, String? eta}) {
              final updated = item.copyWith(
                  progress: pct, status: status, speed: speed, eta: eta);
              _updateQueue(item, updated);
            },
            preferredVideoQuality: settings.preferredVideoQuality,
            preferredAudioBitrate: settings.preferredAudioBitrate,
          );
        }
        final updated = item.copyWith(
          progress: 100,
          status: DownloadStatus.completed,
          outputPath: result.path,
          thumbnailBytes: result.thumbnail ?? item.thumbnailBytes,
        );
        _updateQueue(item, updated);
        logs.add('Download complete: ${result.path}');
        if (isYouTube) {
          unawaited(_recordDownloadId(item.url, result.path));
        }
        _tokens.remove(key);
        unawaited(onLibraryRefreshRequested?.call().catchError((_) {}));
        // Fire-and-forget: notification/stats failures must never
        // mask a successful download.
        unawaited(onDownloadCompleted(
          title: item.title,
          artist: item.uploader ?? '',
          source: 'youtube',
          format: item.format,
          success: true,
        ).catchError((_) {}));
        return; // success - exit retry loop
      } catch (e) {
        final msg = _cleanError(e);

        // Handle transient network failures explicitly by keeping item queued
        // in order to retry later (instead of immediate permanent failure).
        final isNetworkError = e is SocketException ||
            e is TimeoutException ||
            msg.toLowerCase().contains('socket') ||
            msg.toLowerCase().contains('timed out') ||
            msg.toLowerCase().contains('network');

        if (isNetworkError) {
          logs.add('Network issue during download: $msg. Will retry later.');
          final updated = item.copyWith(
              status: DownloadStatus.queued, error: 'Network error: $msg');
          _updateQueue(item, updated);
          _tokens.remove(key);
          return;
        }

        // Record reload-errors for burst detection. A burst (3+ within 5 min)
        // pauses the whole queue instead of continuing to hammer a throttle.
        if (_isReloadError(msg) && !token.cancelled) {
          if (_recordReloadErrorAndCheckBurst()) {
            logs.add(
                'Burst of reload-errors detected — pausing queue for ${_burstPauseDuration.inMinutes} minutes');
          }
        }

        // Don't retry YouTube permanent errors (bot detection, unavailable, etc.)
        final isRetryable = !_isYouTubePermanentError(msg) &&
            !token.cancelled &&
            !msg.contains('Cancelled');
        if (attempt < maxAttempts && isRetryable) {
          logs.add('Download attempt $attempt failed: $msg - retrying...');
          _updateQueue(item, item.copyWith(progress: 0, error: null));
          await Future.delayed(
              Duration(seconds: (_settings?.retryBackoffSeconds ?? 3)));
        } else {
          final updated =
              item.copyWith(status: DownloadStatus.failed, error: msg);
          _updateQueue(item, updated);
          logs.add('Download failed: $msg');
          unawaited(onDownloadCompleted(
            title: item.title,
            artist: item.uploader ?? '',
            source: 'youtube',
            format: item.format,
            success: false,
          ).catchError((_) {}));
        }
      }
    }
    _tokens.remove(key);
  }

  Future<void> downloadAll() async {
    if (_downloadAllRunning) {
      return; // already processing; new items picked up by the loop below
    }
    _downloadAllRunning = true;
    try {
      while (true) {
        final pending = queue
            .where((item) => item.status == DownloadStatus.queued)
            .toList();
        if (pending.isEmpty) break;

        // Show ongoing notification so OS keeps process alive
        await notificationService.showActiveDownloadsBanner(pending.length);

        final workers =
            Platform.isAndroid ? 1 : (_settings?.maxWorkers ?? 3).clamp(1, 10);

        Future<void> worker() async {
          while (true) {
            // If a burst was detected, pause the queue instead of hammering
            // a throttle that needs minutes to clear, not seconds.
            if (isBurstPaused) {
              // Log the pause once per pause window (first worker to observe
              // it), not on every 15-second poll from every worker.
              final pauseUntil = _burstPauseUntil;
              if (pauseUntil != null && pauseUntil != _loggedBurstPauseUntil) {
                final remaining = burstPauseRemaining;
                if (remaining != null) {
                  _loggedBurstPauseUntil = pauseUntil;
                  final resumeAt = DateTime.now().add(remaining);
                  logs.add(
                      'Pausing downloads — YouTube may be rate-limiting this session, resuming at ${resumeAt.hour.toString().padLeft(2, '0')}:${resumeAt.minute.toString().padLeft(2, '0')}');
                }
              }
              await Future.delayed(const Duration(seconds: 15));
              continue;
            }

            // First worker to notice a previously-logged pause has ended.
            if (_loggedBurstPauseUntil != null) {
              _loggedBurstPauseUntil = null;
              logs.add('Burst pause over — resuming downloads');
            }

            QueueItem? next;
            if (pending.isEmpty) break;
            // Take the first pending item (work-stealing).
            next = pending.removeAt(0);
            await downloadSingle(next);
          }
        }

        await Future.wait(
          List.generate(workers.clamp(1, pending.length), (_) => worker()),
        );
        // Loop back to check if new items were queued while we were downloading
      }
    } finally {
      _downloadAllRunning = false;
      await notificationService.cancelActiveDownloadsBanner();
    }
  }

  void cancelDownload(QueueItem item) {
    final key = item.key;
    _tokens[key]?.cancel();
    final updated =
        item.copyWith(status: DownloadStatus.cancelled, error: 'Cancelled');
    _updateQueue(item, updated);
  }

  void resumeDownload(QueueItem item) {
    // Guard against duplicate concurrent downloads (downloadAll may pick this
    // item up before downloadSingle progresses past its first await).
    final key = item.key;
    if (_tokens.containsKey(key) && !_tokens[key]!.cancelled) return;
    final reset =
        item.copyWith(status: DownloadStatus.queued, progress: 0, error: null);
    _updateQueue(item, reset);
    downloadSingle(reset);
  }

  void changeQueueItemFormat(QueueItem item, String newFormat) {
    // Prevent duplicate: another queue item with the same URL + new format
    if (queue.any((q) =>
        q.url == item.url && q.format == newFormat && q.part == item.part)) {
      return;
    }
    final updated = item.copyWith(format: newFormat);
    _updateQueue(item, updated);
  }

  Future<void> installFfmpeg(Uri url,
      {String? checksum, void Function(int, String)? onProgress}) async {
    final path = await installerService.installFfmpeg(
      url: url,
      checksumSha256: checksum,
      onProgress: onProgress,
    );
    final settings = _settings;
    if (settings == null) {
      return;
    }
    await saveSettings(settings.copyWith(ffmpegPath: path));
  }

  /// Converts [file] to [target] and adds the result to [convertResults].
  /// Returns why it failed, or null when it worked, so the Convert tab can
  /// say so instead of leaving the reason in the log (which the Play build
  /// does not show).
  Future<String?> convert(File file, String target) async {
    final settings = _settings;
    if (settings == null) {
      return 'Settings are still loading. Try again in a moment.';
    }
    try {
      final ffmpegPath = await _ensureFfmpegPath(settings, target);
      final result = await convertService.convertFile(file, target,
          ffmpegPath: ffmpegPath);
      convertResults.add(result);
      logs.add('Conversion complete: ${result.name}');
      scheduleNotify();
      return null;
    } catch (e) {
      logs.add('Conversion failed: $e');
      scheduleNotify();
      return '$e'.replaceFirst('Exception: ', '');
    }
  }

  /// Saves a converted file. [location] says where it went and is null when
  /// nothing was saved; [cancelled] is true when the user closed the save
  /// dialog, which is not an error. The Convert tab shows the outcome, so a
  /// failed save is no longer silent.
  Future<({String? location, bool cancelled})> saveConvertedResult(
      ConvertResult result) async {
    if (kIsWeb) {
      logs.add('Saving files is not supported on web.');
      return (location: null, cancelled: false);
    }
    final settings = _settings;
    final mime = _mimeForExtension(result.name.split('.').last);
    // On Android, if the configured download folder is a SAF tree (content://)
    // use the native channel to copy the file into the tree so it's visible
    // to other apps. Otherwise fall back to writing to the resolved path.
    if (Platform.isAndroid &&
        settings != null &&
        settings.downloadDir.startsWith('content://')) {
      try {
        final tmp = await _writeConvertedToCache(result);
        final dest = await AndroidSaf().copyToTree(
          treeUri: settings.downloadDir,
          sourcePath: tmp.path,
          displayName: result.name,
          mimeType: mime,
        );
        try {
          await tmp.delete();
        } catch (_) {}
        if (dest != null && dest.isNotEmpty) {
          logs.add('Saved converted file: $dest');
          return (location: 'your download folder', cancelled: false);
        }
      } catch (e) {
        logs.add('SAF save failed: $e');
        // fall through to the public Downloads folder
      }
    }

    // No folder picked on Android: the public Downloads folder, the same
    // place downloads go. Writing into the app's private storage (what this
    // used to attempt, and which failed outright) would hide the file from
    // the Files app.
    if (Platform.isAndroid) {
      try {
        final tmp = await _writeConvertedToCache(result);
        final dest = await AndroidSaf().copyToDownloads(
          sourcePath: tmp.path,
          displayName: result.name,
          mimeType: mime,
          subdir: 'Converted',
        );
        try {
          await tmp.delete();
        } catch (_) {}
        if (dest != null && dest.isNotEmpty) {
          logs.add('Saved converted file: $dest');
          return (location: 'Downloads/Converted', cancelled: false);
        }
      } catch (e) {
        logs.add('Saving to Downloads failed: $e');
      }
      return (location: null, cancelled: false);
    }

    final path = await _resolveSavePath(result.name);
    if (path == null) {
      // iOS has no fallback folder; on desktop this is a closed dialog.
      return (location: null, cancelled: !Platform.isIOS);
    }
    try {
      await File(path).writeAsBytes(result.bytes, flush: true);
    } catch (e) {
      logs.add('Saving converted file failed: $e');
      return (location: null, cancelled: false);
    }
    logs.add('Saved converted file: $path');
    return (location: path, cancelled: false);
  }

  Future<File> _writeConvertedToCache(ConvertResult result) async {
    final cache = await PlatformDirs.getCacheDir();
    final tmp = File('${cache.path}${Platform.pathSeparator}${result.name}');
    await tmp.writeAsBytes(result.bytes, flush: true);
    return tmp;
  }

  Future<String?> _resolveSavePath(String filename) async {
    if (kIsWeb) return null;
    if (Platform.isIOS) {
      final extDir = await PlatformDirs.getExternalDir();
      if (extDir != null) {
        return '${extDir.path}${Platform.pathSeparator}$filename';
      }
      final filesDir = await PlatformDirs.getFilesDir();
      if (filesDir != null) {
        return '${filesDir.path}${Platform.pathSeparator}$filename';
      }
      return null;
    }

    return FilePicker.platform.saveFile(fileName: filename);
  }

  String _mimeForExtension(String ext) {
    final e = ext.toLowerCase();
    switch (e) {
      case 'mp3':
        return 'audio/mpeg';
      case 'm4a':
        return 'audio/mp4';
      case 'mp4':
        return 'video/mp4';
      case 'png':
        return 'image/png';
      case 'jpg':
      case 'jpeg':
        return 'image/jpeg';
      case 'gif':
        return 'image/gif';
      case 'pdf':
        return 'application/pdf';
      case 'zip':
        return 'application/zip';
      default:
        return 'application/octet-stream';
    }
  }

  void _updateQueue(QueueItem original, QueueItem updated) {
    final index = queue.indexWhere((q) => q.key == original.key);
    if (index == -1) {
      return;
    }
    final next = List<QueueItem>.from(queue);
    next[index] = updated;
    queue = next;
    scheduleNotify();
    // Only persist on an actual status change - progress/speed/eta ticks
    // fire many times a second during a download and don't need to survive
    // a restart. Persisting every tick means re-encoding and rewriting the
    // WHOLE queue (every completed item is kept forever by _saveQueue's
    // filter) on every tick of whatever's currently downloading, which
    // gets more expensive as the library grows - severe enough on weak
    // hardware to produce timeout-flavored failures with no YouTube-side
    // cause at all.
    if (original.status != updated.status) {
      unawaited(_saveQueue());
    }
  }

  Future<void> _saveQueue() async {
    final sw = Stopwatch()..start();
    try {
      final prefs = await SharedPreferences.getInstance();
      final filtered = queue
          .where((q) =>
              q.status == DownloadStatus.queued ||
              q.status == DownloadStatus.failed ||
              q.status == DownloadStatus.cancelled ||
              q.status == DownloadStatus.completed)
          .toList();
      final data = jsonEncode(filtered.map((q) => q.toJson()).toList());
      await prefs.setString(_queueKey, data);
      logs.add('[_saveQueue] persisted ${filtered.length} items in '
          '${sw.elapsedMilliseconds}ms');
    } catch (e) {
      logs.add('[_saveQueue] persist FAILED after ${sw.elapsedMilliseconds}ms: '
          '${_cleanError(e)}');
    }
  }

  Future<void> _loadQueue() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(_queueKey);
      if (raw == null || raw.trim().isEmpty) return;
      final list = safeJsonDecode<List<dynamic>>(raw);
      if (list == null) {
        await prefs.remove(_queueKey);
        return;
      }
      final restored = list
          .map((e) => QueueItem.fromJson(e as Map<String, dynamic>))
          .toList();
      if (restored.isNotEmpty) {
        final restoredQueue = List<QueueItem>.from(queue)..addAll(restored);
        queue = restoredQueue;
        scheduleNotify();
      }
    } catch (_) {
      // Corrupted data - remove to avoid repeated failures
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.remove(_queueKey);
      } catch (_) {}
    }
  }

  /// Strip 'Exception: ' prefix and simplify verbose error messages.
  static String _cleanError(Object e) {
    var s = '$e';
    // Remove class name prefixes like "VideoUnplayableException: " etc.
    final prefixes = [
      'Exception: ',
      'VideoUnplayableException: ',
      'VideoUnavailableException: ',
      'VideoRequiresPurchaseException: ',
      'TimeoutException: ',
      'RequestLimitExceededException: ',
      'FatalFailureException: ',
    ];
    for (final prefix in prefixes) {
      if (s.startsWith(prefix)) {
        s = s.substring(prefix.length);
        break;
      }
    }
    // Trim multi-line messages to the first meaningful line
    final lines = s.split('\n').where((l) => l.trim().isNotEmpty).toList();
    if (lines.length > 2) {
      return lines.take(2).join(' ');
    }
    return s;
  }

  /// Returns true for YouTube errors that will never succeed on retry
  /// (bot detection, video unavailable/private, unplayable).
  static bool _isYouTubePermanentError(String msg) {
    final lower = msg.toLowerCase();
    return lower.contains('unplayable') ||
        lower.contains('unavailable') ||
        lower.contains('sign in') ||
        lower.contains('confirm you\'re not a bot') ||
        lower.contains('private') ||
        lower.contains('does not exist') ||
        lower.contains('taken down') ||
        lower.contains('not supported on web');
  }

  /// Returns true if the error is a reload/playability error (distinct from
  /// permanent errors and transient network issues).
  static bool _isReloadError(String msg) {
    final lower = msg.toLowerCase();
    return lower.contains('page needs to be reloaded') ||
        lower.contains('confirm you') ||
        lower.contains('not a bot');
  }

  /// Records a reload-error timestamp and returns true if a burst was detected
  /// (3+ within the 5-minute window), triggering a queue pause.
  bool _recordReloadErrorAndCheckBurst() {
    final now = DateTime.now();
    _reloadErrorTimestamps.removeWhere((t) => now.difference(t) > _burstWindow);
    _reloadErrorTimestamps.add(now);

    if (_reloadErrorTimestamps.length >= _burstThreshold) {
      _burstPauseUntil = now.add(_burstPauseDuration);
      _reloadErrorTimestamps.clear();
      return true;
    }
    return false;
  }

  /// Returns true if the queue is currently paused due to a detected burst.
  bool get isBurstPaused {
    final pauseUntil = _burstPauseUntil;
    if (pauseUntil == null) return false;
    if (DateTime.now().isAfter(pauseUntil)) {
      _burstPauseUntil = null;
      return false;
    }
    return true;
  }

  /// Remaining burst-pause duration, or null if not paused.
  Duration? get burstPauseRemaining {
    final pauseUntil = _burstPauseUntil;
    if (pauseUntil == null) return null;
    final remaining = pauseUntil.difference(DateTime.now());
    return remaining.isNegative ? null : remaining;
  }

  Future<String?> _ensureFfmpegPath(AppSettings settings, String format) async {
    if (kIsWeb) return null;
    if (Platform.isAndroid || Platform.isIOS) {
      return settings.ffmpegPath;
    }

    final formatLower = format.toLowerCase();

    // Non-media formats (images, docs) don't need FFmpeg at all
    const nonMediaFormats = {
      'png',
      'jpg',
      'jpeg',
      'gif',
      'bmp',
      'tiff',
      'tif',
      'webp',
      'pdf',
      'txt',
      'zip',
      'cbz',
      'epub'
    };
    if (nonMediaFormats.contains(formatLower)) {
      return settings.ffmpegPath;
    }

    // MP4 is downloaded natively but may need FFmpeg for thumbnail embed.
    // Still try to resolve PATH so we have a working path when available.
    if (formatLower == 'mp4') {
      return await downloadService.ffmpeg
              .resolveAvailablePath(settings.ffmpegPath) ??
          settings.ffmpegPath;
    }

    // Check configured path AND system PATH
    final resolved =
        await downloadService.ffmpeg.resolveAvailablePath(settings.ffmpegPath);
    if (resolved != null) return resolved;

    _ffmpegInstall ??= _installFfmpeg(settings);
    try {
      return await _ffmpegInstall;
    } finally {
      _ffmpegInstall = null;
    }
  }

  Future<String?> _installFfmpeg(AppSettings settings) async {
    if (kIsWeb) {
      throw Exception('FFmpeg is not available on web.');
    }
    final url = InstallerService.ffmpegDownloadUrl();
    if (url == null) {
      throw Exception(
        'FFmpeg is required for audio conversion but was not found.\n'
        'Install it via your system package manager or set the path in Settings.',
      );
    }
    if (kMsStoreBuild) {
      // It comes with the package; missing means the install is damaged.
      throw Exception(
        'FFmpeg is missing from this installation. Repair or reinstall the '
        'app from Windows Settings > Apps > Installed apps.',
      );
    }

    logs.add('FFmpeg not found. Downloading automatically...');
    try {
      final path = await installerService
          .installFfmpeg(
            url: url,
            onProgress: (pct, message) {
              if (pct == 0 || pct == 60 || pct == 100) {
                logs.add('FFmpeg $message ($pct%)');
              }
            },
          )
          .timeout(const Duration(minutes: 5),
              onTimeout: () => throw TimeoutException(
                  'FFmpeg download timed out after 5 minutes'));
      await saveSettings(settings.copyWith(ffmpegPath: path));
      logs.add('FFmpeg installed: $path');
      return path;
    } catch (e) {
      logs.add('FFmpeg auto-install failed: $e');
      if (Platform.isLinux) {
        throw Exception(
          'FFmpeg is required for audio conversion but could not be downloaded.\n'
          'Install it with: sudo apt install ffmpeg (Ubuntu, Debian, Mint)\n'
          'or: sudo dnf install ffmpeg (Fedora), then try again.\n'
          'Or set the path manually in Settings.',
        );
      }
      throw Exception(
        'FFmpeg is required for audio conversion but could not be installed automatically. '
        'Install FFmpeg manually and ensure it is on your system PATH, '
        'or set the path in Settings.',
      );
    }
  }

  // ═══════════════════════════════════════════════════════════════════════
  // New feature methods
  // ═══════════════════════════════════════════════════════════════════════

  /// Multi-source search
  Future<List<models.SearchResult>> multiSearch(String query) async {
    try {
      final results = await searchService.searchAll(query);
      final filtered = isYouTubeConversionEnabledInCurrentBuild
          ? results
          : results.where((r) => r.source.toLowerCase() != 'youtube').toList();
      logs.add('Search found ${filtered.length} results for "$query"');
      return filtered;
    } catch (e) {
      logs.add('Search failed: $e');
      return [];
    }
  }

  /// Detect whether a URL is a YouTube video/playlist.
  static bool _isYouTubeUrl(String url) {
    try {
      final uri = Uri.parse(url);
      final host = uri.host.toLowerCase();
      return host.contains('youtube.com') ||
          host.contains('youtu.be') ||
          host.contains('music.youtube.com');
    } catch (_) {
      return false;
    }
  }

  /// Add a SearchResult to the download queue.
  ///
  /// YouTube results are queued with a `youtube.com/watch?v=` URL.
  /// Generic (non-YouTube) results are queued with the raw URL stored in [id].
  void addSearchResultToQueue(models.SearchResult result,
      {String? format,
      String? videoQuality,
      String? outputFolder,
      MediaPart? part}) {
    final fmt = format ?? _settings?.defaultAudioFormat ?? 'mp3';

    // A 'generic' result's id is its URL (set by BrowserScreen); YouTube's
    // is the video id; other sites carry their page (issue #45, fix 10: a
    // SoundCloud or Bilibili id used to be made into a YouTube link).
    final url = result.url;
    if (url == null) {
      logs.add('Cannot queue ${result.source} result without a link: '
          '${result.title}');
      return;
    }

    if (!isYouTubeConversionEnabledInCurrentBuild && _isYouTubeUrl(url)) {
      logs.add('Skipping YouTube queue add due to Play Store build policy.');
      return;
    }

    addToQueue(
      PreviewItem(
        id: result.id,
        title: result.title,
        url: url,
        uploader: result.artist,
        duration: result.duration,
        thumbnailUrl: result.thumbnailUrl,
      ),
      fmt,
      videoQuality: videoQuality,
      outputFolder: outputFolder,
      part: part,
    );
  }

  /// Bulk import: parses queries and adds each best match to the queue.
  /// Finds each of [queries] ("Artist - Title") on YouTube, queues the best
  /// match and starts downloading. Returns how many were found.
  Future<int> processBulkImport(List<String> queries, {String? format}) async {
    if (!isYouTubeConversionEnabledInCurrentBuild) {
      logs.add(
          'Bulk import disabled: YouTube conversion is off in this build.');
      return 0;
    }

    int found = 0;
    int failed = 0;
    for (final query in queries) {
      try {
        final results =
            await searchService.youtubeSearcher.search(query, limit: 1);
        if (results.isEmpty) {
          failed++;
          continue;
        }
        addSearchResultToQueue(results.first, format: format);
        found++;
      } catch (_) {
        failed++;
      }
    }
    logs.add(
        'Bulk import: $found queued, $failed failed out of ${queries.length}');
    scheduleNotify();
    // The tracks used to wait in the queue for "Download all", and the
    // import looked like it did nothing.
    if (found > 0) unawaited(downloadAll());
    return found;
  }

  /// Record a completed download in statistics and show notification.
  Future<void> onDownloadCompleted({
    required String title,
    required String artist,
    required String source,
    required String format,
    required bool success,
  }) async {
    await statisticsService.recordDownload(
      success: success,
      artist: artist,
      source: source,
      format: format,
    );
    if (success && (_settings?.showNotifications ?? false)) {
      await notificationService.showDownloadComplete(title, artist);
    }
    if (success) {
      unawaited(AdService.instance.maybeShowInterstitialAtBreak());
      unawaited(ReviewService.maybePromptReview());
    }
  }

  Future<void> _recordDownloadId(String url, String filePath) async {
    final videoId = _extractYouTubeVideoId(url);
    if (videoId == null || videoId.isEmpty) return;

    final prefs = await SharedPreferences.getInstance();
    final map = Map<String, String>.from(
      jsonDecode(prefs.getString(_downloadIdMapKey) ?? '{}') as Map,
    );
    // One file belongs to one video (fix 8): a path another id still points
    // at was that video's file before it was replaced.
    map.removeWhere((id, path) => id != videoId && path == filePath);
    map[videoId] = filePath;
    await prefs.setString(_downloadIdMapKey, jsonEncode(map));
  }

  /// Where an earlier download of the video at [url] went, while that file
  /// is still there. Downloading the video again replaces that file instead
  /// of making a second one beside it (fix 8).
  Future<String?> _recordedPathFor(String url) async {
    final videoId = _extractYouTubeVideoId(url);
    if (videoId == null || videoId.isEmpty) return null;
    final prefs = await SharedPreferences.getInstance();
    final map = Map<String, dynamic>.from(
      jsonDecode(prefs.getString(_downloadIdMapKey) ?? '{}') as Map,
    );
    final path = map[videoId]?.toString();
    if (path == null || path.isEmpty || path.startsWith('content://')) {
      return null;
    }
    return File(path).existsSync() ? path : null;
  }

  /// Before 16.1, songs with the same title were saved under the same name,
  /// so several videos can point at one file that holds only one of them.
  /// Those records are dropped (the file stays): the songs show as not
  /// downloaded again and download under names of their own. Runs once.
  /// Returns how many songs that affected.
  Future<int> forgetSharedDownloadPaths() async {
    const doneKey = 'download_id_map_shared_paths_cleared_v1';
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool(doneKey) ?? false) return 0;
    final map = Map<String, dynamic>.from(
      jsonDecode(prefs.getString(_downloadIdMapKey) ?? '{}') as Map,
    );
    final byPath = <String, List<String>>{};
    map.forEach((id, path) {
      final key = path?.toString().toLowerCase() ?? '';
      if (key.isNotEmpty) byPath.putIfAbsent(key, () => []).add(id);
    });
    var forgotten = 0;
    for (final ids in byPath.values) {
      if (ids.length < 2) continue;
      for (final id in ids) {
        map.remove(id);
        forgotten++;
      }
    }
    if (forgotten > 0) {
      await prefs.setString(_downloadIdMapKey, jsonEncode(map));
      logs.add('$forgotten downloads shared a file name; they can be '
          'downloaded again under names of their own.');
    }
    await prefs.setBool(doneKey, true);
    return forgotten;
  }

  Future<bool> isDownloadedById(String videoId) async {
    final prefs = await SharedPreferences.getInstance();
    final map = Map<String, String>.from(
      jsonDecode(prefs.getString(_downloadIdMapKey) ?? '{}') as Map,
    );
    final path = map[videoId];
    if (path == null || path.isEmpty) return false;
    if (path.startsWith('content://')) return true;
    return File(path).existsSync();
  }

  Future<Set<String>> downloadedVideoIds() async {
    final prefs = await SharedPreferences.getInstance();
    final map = Map<String, dynamic>.from(
      jsonDecode(prefs.getString(_downloadIdMapKey) ?? '{}') as Map,
    );
    final ids = <String>{};
    for (final entry in map.entries) {
      final path = entry.value?.toString() ?? '';
      if (path.isEmpty) continue;
      if (path.startsWith('content://') || File(path).existsSync()) {
        ids.add(entry.key);
      }
    }
    return ids;
  }

  String? _extractYouTubeVideoId(String url) {
    final uri = Uri.tryParse(url);
    if (uri == null) return null;
    final host = uri.host.toLowerCase();
    if (host.contains('youtu.be')) {
      return uri.pathSegments.isNotEmpty ? uri.pathSegments.first : null;
    }
    if (host.contains('youtube.com')) {
      final id = uri.queryParameters['v'];
      if (id != null && id.isNotEmpty) return id;
      if (uri.pathSegments.length >= 2 && uri.pathSegments.first == 'shorts') {
        return uri.pathSegments[1];
      }
    }
    return null;
  }

  @override
  void dispose() {
    _playStoreUpdateTimer?.cancel();
    _torrentKeepAliveTimer?.cancel();
    FullModeAccess.instance.removeListener(_fullModeListener);
    watchedPlaylistService.dispose();
    podcastAutoDownloader.dispose();
    previewPlayer.dispose();
    TorrentService.instance.dispose();
    // `instance` would create the engine - and start DHT - just to dispose it
    // on a device that never opened a torrent.
    TorrentEngineService.existingInstance?.dispose();
    try {
      youtube.close();
    } catch (_) {}
    super.dispose();
  }
}
