import 'dart:io' show Platform;

import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../config/build_flags.dart';
import '../utils/cpu_arch.dart';
import '../utils/safe_json.dart';
import 'linux_app_id.dart';

class UpdateInfo {
  final String latestVersion;
  final String currentVersion;
  final String releaseUrl;
  final String windowsAssetUrl;

  /// ConvertTheSpireReborn-Setup.exe, which the Windows app runs to update
  /// itself (see WindowsUpdater). Empty for releases without it.
  final String windowsInstallerUrl;

  /// SHA256SUMS.txt, to check the installer before running it.
  final String checksumsUrl;
  final String androidAssetUrl;

  /// The Linux tar.gz for this computer's processor.
  final String linuxAssetUrl;

  /// The Linux AppImage for this computer's processor, which an AppImage
  /// puts in its own place (see LinuxUpdater).
  final String linuxAppImageUrl;

  /// Its file name, to find its line in SHA256SUMS.txt.
  final String linuxAppImageName;
  final bool updateAvailable;
  final String releaseNotes;

  const UpdateInfo({
    required this.latestVersion,
    required this.currentVersion,
    required this.releaseUrl,
    required this.windowsAssetUrl,
    this.windowsInstallerUrl = '',
    this.checksumsUrl = '',
    required this.androidAssetUrl,
    required this.linuxAssetUrl,
    this.linuxAppImageUrl = '',
    this.linuxAppImageName = '',
    required this.updateAvailable,
    required this.releaseNotes,
  });
}

class UpdateService {
  /// Whether the app looks for and installs its own updates: only the
  /// GitHub builds. Google Play and the Microsoft Store update theirs.
  /// Store installs and Flatpaks are updated by their store (Flathub).
  static bool get enabled => !kPlayStoreBuild && !kMsStoreBuild && !isFlatpak;

  static const _repoOwner = 'Lukas-Bohez';
  static const _repoName = 'ConvertTheSpireFlutter';
  static const _apiUrl =
      'https://api.github.com/repos/$_repoOwner/$_repoName/releases/latest';

  static const _prefLastSeenVersion = 'update_last_seen_version';
  static const _prefCheckOnLaunch = 'update_check_on_launch';

  /// Returns null on network failure - never throws to caller.
  static Future<UpdateInfo?> checkForUpdate() async {
    if (!enabled) return null;
    try {
      final response = await http.get(Uri.parse(_apiUrl), headers: {
        'Accept': 'application/vnd.github.v3+json'
      }).timeout(const Duration(seconds: 8));

      if (response.statusCode != 200) return null;

      final json = safeJsonDecode<Map<String, dynamic>>(response.body);
      if (json == null) return null;
      final tagName = (json['tag_name'] as String? ?? '').replaceAll('v', '');
      final body = (json['body'] as String? ?? '');
      final htmlUrl = json['html_url'] as String? ?? '';

      String windowsUrl = '';
      String windowsInstallerUrl = '';
      String checksumsUrl = '';
      String androidUrl = '';
      String linuxUrl = '';
      String linuxAppImageUrl = '';
      String linuxAppImageName = '';
      final linuxArch = isLinuxArm64 ? 'arm64' : 'x64';
      final appImageArch = isLinuxArm64 ? 'aarch64' : 'x86_64';
      final assets = json['assets'] as List<dynamic>? ?? [];
      for (final asset in assets) {
        final name = (asset['name'] as String? ?? '').toLowerCase();
        final url = asset['browser_download_url'] as String? ?? '';
        if (name == 'sha256sums.txt') checksumsUrl = url;
        if (Platform.isWindows &&
            name.endsWith('.exe') &&
            name.contains('setup')) {
          windowsInstallerUrl = url;
          continue;
        }
        if (Platform.isWindows) {
          final isWindowsAsset = name.contains('windows') ||
              name.contains('win64') ||
              name.contains('win-x64') ||
              name.contains('win32') ||
              name.contains('win-x86');
          if (isWindowsAsset && windowsUrl.isEmpty) windowsUrl = url;
        } else if (Platform.isAndroid) {
          if (name.endsWith('.apk') && androidUrl.isEmpty) androidUrl = url;
        } else if (Platform.isLinux) {
          // ConvertTheSpireReborn-linux-x86_64.AppImage and
          // ConvertTheSpireReborn-linux-x64.tar.gz (scripts/package_linux.sh).
          if (name.endsWith('-$appImageArch.appimage')) {
            linuxAppImageUrl = url;
            linuxAppImageName = asset['name'] as String? ?? '';
          } else if (name.contains('linux-$linuxArch') &&
              name.endsWith('.tar.gz')) {
            linuxUrl = url;
          }
        }
      }

      final info = await PackageInfo.fromPlatform();
      final current = info.version;

      return UpdateInfo(
        latestVersion: tagName,
        currentVersion: current,
        releaseUrl: htmlUrl,
        windowsAssetUrl: windowsUrl,
        windowsInstallerUrl: windowsInstallerUrl,
        checksumsUrl: checksumsUrl,
        androidAssetUrl: androidUrl,
        linuxAssetUrl: linuxUrl,
        linuxAppImageUrl: linuxAppImageUrl,
        linuxAppImageName: linuxAppImageName,
        updateAvailable: isNewer(tagName, current),
        releaseNotes: releaseNotesPreview(body),
      );
    } catch (_) {
      return null;
    }
  }

  /// The start of a release's notes as plain text, for the update banner.
  /// A release body opens with the demo video and screenshots (HTML) and uses
  /// Markdown, which the banner would otherwise show as markup. The section
  /// names ("New", "Fixed") are left out and every heading and bullet ends
  /// with a full stop: flattened, they ran into the text ("smoother torrents
  /// New Double-click install").
  static String releaseNotesPreview(String body) {
    final start = body.indexOf('\n## ');
    final source = start >= 0 ? body.substring(start) : body;
    final parts = <String>[];
    for (final raw in source.split('\n')) {
      if (RegExp(r'^\s*#{3,}\s').hasMatch(raw)) continue;
      var line = raw
          .replaceAll(RegExp(r'<[^>]*>'), ' ')
          .replaceAllMapped(
              RegExp(r'!?\[([^\]]*)\]\([^)]*\)'), (m) => m.group(1) ?? '')
          .replaceAll(RegExp(r'^\s*#+\s*'), '')
          .replaceAll(RegExp(r'^\s*[-*]\s+'), '')
          .replaceAll('**', '')
          .replaceAll('`', '')
          .replaceAll(RegExp(r'\s+'), ' ')
          .trim();
      if (line.isEmpty) continue;
      if (!RegExp(r'[.!?:…]$').hasMatch(line)) line = '$line.';
      parts.add(line);
    }
    final text = parts.join(' ');
    return text.length > 300 ? '${text.substring(0, 300)}…' : text;
  }

  /// Whether version [latest] comes after [current]. The Android build from
  /// GitHub calls itself 16.4.6-github; read as 16.4.0, that offered everyone
  /// the version they already had.
  static bool isNewer(String latest, String current) {
    List<int?> numbers(String version) => version
        .split(RegExp(r'[-+]'))
        .first
        .split('.')
        .map(int.tryParse)
        .toList();
    final l = numbers(latest);
    final c = numbers(current);
    for (int i = 0; i < 3; i++) {
      final lv = i < l.length ? (l[i] ?? 0) : 0;
      final cv = i < c.length ? (c[i] ?? 0) : 0;
      if (lv > cv) return true;
      if (lv < cv) return false;
    }
    return false;
  }

  static Future<bool> isCheckOnLaunchEnabled() async {
    if (!enabled) return false;
    final prefs = await SharedPreferences.getInstance();
    return prefs.getBool(_prefCheckOnLaunch) ?? true;
  }

  static Future<void> setCheckOnLaunch(bool value) async {
    if (!enabled) return;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setBool(_prefCheckOnLaunch, value);
  }

  static Future<bool> shouldShowBanner(String latestVersion) async {
    final prefs = await SharedPreferences.getInstance();
    final seen = prefs.getString(_prefLastSeenVersion) ?? '';
    return seen != latestVersion;
  }

  static Future<void> dismissBanner(String version) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefLastSeenVersion, version);
  }
}
