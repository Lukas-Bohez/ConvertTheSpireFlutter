import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:convert_the_spire_reborn/src/features/colour_rewards/colour_reward_service.dart';
import 'package:convert_the_spire_reborn/src/screens/podcast_feed_screen.dart';
import 'package:convert_the_spire_reborn/src/screens/statistics_screen.dart';
import 'package:convert_the_spire_reborn/src/services/loose_files.dart';
import 'package:convert_the_spire_reborn/src/services/podcast_feed.dart';
import 'package:convert_the_spire_reborn/src/services/podcast_library.dart';
import 'package:convert_the_spire_reborn/src/services/statistics_service.dart';
import 'package:convert_the_spire_reborn/src/services/storage_usage.dart';
import 'package:convert_the_spire_reborn/src/utils/l10n.dart';
import 'package:convert_the_spire_reborn/src/widgets/loose_files_dialog.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Renders the screens that are new in a release to PNG files, with the
/// app's own theme, for the release page and the README. Skipped unless
/// SHOT_OUT is given. The real screens are drawn, with made-up data (made-up
/// podcast, artists and file names: nothing anyone holds the rights to).
///
/// ```
/// flutter test test/tools/render_release_screenshots_test.dart \
///   --dart-define=SHOT_OUT=<folder> --dart-define=SHOT_FONTS=<folder with
///   Roboto-*.ttf and MaterialIcons-Regular.otf: <flutter>/bin/cache/artifacts/material_fonts>
/// ```
const _out = String.fromEnvironment('SHOT_OUT');
const _fonts = String.fromEnvironment('SHOT_FONTS');

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  Future<void> loadFont(String family, List<String> files) async {
    final loader = FontLoader(family);
    for (final f in files) {
      final data = File('$_fonts/$f').readAsBytesSync();
      loader.addFont(Future.value(ByteData.view(data.buffer)));
    }
    await loader.load();
  }

  ThemeData theme(Brightness b) {
    final scheme = ColorScheme.fromSeed(
        seedColor: ColourRewardService.instance.equipped.color, brightness: b);
    return ThemeData.from(colorScheme: scheme, useMaterial3: true)
        .copyWith(iconTheme: IconThemeData(size: 20, color: scheme.onSurface));
  }

  /// A 1440x810 picture: the screen at 960x540 logical, drawn at 1.5x.
  Future<void> shoot(
    WidgetTester tester,
    String name,
    Widget screen, {
    Brightness brightness = Brightness.light,
    String? title,
    Future<void> Function()? before,
  }) async {
    tester.view.physicalSize = const Size(1440, 810);
    tester.view.devicePixelRatio = 1.5;
    addTearDown(tester.view.reset);
    final key = GlobalKey();
    await tester.pumpWidget(RepaintBoundary(
      key: key,
      child: MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: theme(brightness),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        locale: const Locale('en'),
        home: Scaffold(
          appBar: title == null ? null : AppBar(title: Text(title)),
          body: screen,
        ),
      ),
    ));
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    await before?.call();
    await tester.pumpAndSettle(const Duration(milliseconds: 100));
    await tester.runAsync(() async {
      final boundary =
          key.currentContext!.findRenderObject()! as RenderRepaintBoundary;
      final image = await boundary.toImage(pixelRatio: 1.5);
      final bytes = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('$_out/$name.png').writeAsBytes(bytes!.buffer.asUint8List());
    });
  }

  testWidgets('release screenshots', (tester) async {
    if (_out.isEmpty || _fonts.isEmpty) {
      markTestSkipped('SHOT_OUT and SHOT_FONTS are needed');
      return;
    }
    await tester.runAsync(() => Directory(_out).create(recursive: true));
    await loadFont('Roboto', [
      'Roboto-Regular.ttf',
      'Roboto-Medium.ttf',
      'Roboto-Bold.ttf',
      'Roboto-Light.ttf',
    ]);
    await loadFont('MaterialIcons', ['MaterialIcons-Regular.otf']);

    final sandbox = (await tester
        .runAsync(() => Directory.systemTemp.createTemp('release_shots')))!;
    addTearDown(() => sandbox.deleteSync(recursive: true));

    // -- Podcast feed ------------------------------------------------------
    const feedUrl = 'https://podcast.example.com/lantern-hour.xml';
    const episodes = [
      PodcastEpisode(
          title: '41. The night market that never closed',
          url: 'https://cdn.example.com/lantern/41.mp3',
          duration: Duration(minutes: 47, seconds: 12),
          published: 'Mon, 15 Dec 2026'),
      PodcastEpisode(
          title: '40. Field recordings from a harbour at dawn',
          url: 'https://cdn.example.com/lantern/40.mp3',
          duration: Duration(minutes: 38, seconds: 5),
          published: 'Mon, 8 Dec 2026'),
      PodcastEpisode(
          title: '39. A short history of the cassette',
          url: 'https://cdn.example.com/lantern/39.mp3',
          duration: Duration(minutes: 52, seconds: 40),
          published: 'Mon, 1 Dec 2026'),
      PodcastEpisode(
          title: '38. Listener mail, and a very long walk',
          url: 'https://cdn.example.com/lantern/38.mp3',
          duration: Duration(minutes: 29, seconds: 51),
          published: 'Mon, 24 Nov 2026'),
      PodcastEpisode(
          title: '37. How a radio drama is made',
          url: 'https://cdn.example.com/lantern/37.mp3',
          duration: Duration(hours: 1, minutes: 3, seconds: 20),
          published: 'Mon, 17 Nov 2026'),
    ];
    const feed = PodcastFeed(title: 'The Lantern Hour', episodes: episodes);

    SharedPreferences.setMockInitialValues({});
    final library = PodcastLibrary();
    await library.saveFeed(
        'https://podcast.example.com/old-tapes.xml', 'Old Tapes, New Ears');
    await library.saveFeed(feedUrl, feed.title);
    // The last three episodes were queued before; 41 and 40 are new.
    await library.markQueued(feedUrl, episodes.skip(2).map((e) => e.url));
    // Automatic download is on, from the episodes there now.
    await library.setAuto(feedUrl, true,
        currentEpisodes: episodes.skip(2).map((e) => e.url));

    final screen = PodcastFeedScreen(
      library: library,
      loader: (_) async => feed,
      onAdd: (_) async {},
    );
    await shoot(
      tester,
      'podcast-feed',
      screen,
      title: 'Podcast feed',
      before: () async {
        // The feed that has new episodes is opened, as a tap on its chip does.
        await tester.enterText(find.byType(TextField), feedUrl);
        await tester.tap(find.byIcon(Icons.search));
      },
    );

    // -- Statistics with the storage card -----------------------------------
    final music = Directory('${sandbox.path}/Music')..createSync();
    Future<void> file(String name, int bytes) async {
      final raf = File('${music.path}/$name').openSync(mode: FileMode.write);
      raf.truncateSync(bytes);
      raf.closeSync();
    }

    await file('Paper Kites - Harbour Lights.mp3', 9 * 1024 * 1024);
    await file('Aurora Sleeps - Long Way Home (live).mp4', 612 * 1024 * 1024);
    await file('The Lantern Hour - 39.m4a', 48 * 1024 * 1024);
    await file('Saltwater Choir - Tide Table.mp3', 11 * 1024 * 1024);
    await file('Moss & Marble - Quiet Rooms.mp4', 284 * 1024 * 1024);
    await file('Night Ferry - Slow Lights.mp3', 7 * 1024 * 1024);
    await file('Glass Orchard - Winter Cassette.m4a', 14 * 1024 * 1024);

    SharedPreferences.resetStatic();
    SharedPreferences.setMockInitialValues({
      'download_stats': jsonEncode({
        'total': 214,
        'successful': 203,
        'failed': 11,
        'by_date': {
          '2026-12-08': 6,
          '2026-12-09': 14,
          '2026-12-10': 9,
          '2026-12-11': 21,
          '2026-12-12': 17,
          '2026-12-13': 33,
          '2026-12-14': 12,
          '2026-12-15': 27,
        },
        'by_artist': {
          'Paper Kites': 24,
          'Aurora Sleeps': 19,
          'Saltwater Choir': 15,
          'Moss & Marble': 12,
          'Night Ferry': 9,
        },
        'by_source': {'YouTube': 140, 'SoundCloud': 51, 'Torrent': 23},
        'by_format': {'mp3': 128, 'm4a': 49, 'mp4': 37},
      }),
    });
    final stats = StatisticsService();
    await stats.load();
    final usage =
        (await tester.runAsync(() => scanStorageUsage([music.path])))!;
    await shoot(
      tester,
      'statistics-storage',
      StatisticsScreen(
        statisticsService: stats,
        downloadDirs: [music.path],
        scanUsage: (_) async => usage,
      ),
    );

    // -- Loose files: listed, two ticked, nothing deleted yet ----------------
    const mb = 1024 * 1024;
    const loose = [
      LooseFile('/Music/Aurora Sleeps - Long Way Home (live).f137.mp4',
          318 * mb, LooseReason.fragment),
      LooseFile('/Music/Moss & Marble - Quiet Rooms.mp4.part', 96 * mb,
          LooseReason.unfinished),
      LooseFile('/Music/Night Ferry - Slow Lights.temp.audio.opus', 6 * mb,
          LooseReason.unfinished),
      LooseFile('/Music/Glass Orchard - Winter Cassette.jpg', 412 * 1024,
          LooseReason.coverImage),
      LooseFile('/Music/Paper Kites - Harbour Lights.info.json', 38 * 1024,
          LooseReason.infoFile),
      LooseFile('/Music/Saltwater Choir - Tide Table (copy).mp3', 0,
          LooseReason.empty),
    ];
    await shoot(
      tester,
      'loose-files',
      StatisticsScreen(
        statisticsService: stats,
        downloadDirs: [music.path],
        scanUsage: (_) async => usage,
      ),
      before: () async {
        showDialog<int>(
          context: tester.element(find.byType(StatisticsScreen)),
          builder: (_) => LooseFilesDialog(
            dirs: [music.path],
            find: (_) async => loose,
          ),
        );
        await tester.pumpAndSettle();
        await tester
            .tap(find.text('Aurora Sleeps - Long Way Home (live).f137.mp4'));
        await tester.tap(find.text('Moss & Marble - Quiet Rooms.mp4.part'));
      },
    );
  });
}
