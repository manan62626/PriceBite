import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

enum ApkInstallStatus {
  started,
  permissionRequired,
  failed,
}

class AppVersionInfo {
  final String versionName;
  final int versionCode;

  const AppVersionInfo({
    required this.versionName,
    required this.versionCode,
  });

  String get displayLabel => '$versionName+$versionCode';
}

class AppReleaseInfo {
  final String tagName;
  final String versionName;
  final int buildNumber;
  final String apkUrl;
  final String assetName;
  final int apkSizeBytes;
  final String releaseNotes;
  final String releasePageUrl;

  const AppReleaseInfo({
    required this.tagName,
    required this.versionName,
    required this.buildNumber,
    required this.apkUrl,
    required this.assetName,
    required this.apkSizeBytes,
    required this.releaseNotes,
    required this.releasePageUrl,
  });

  String get formattedSizeMb {
    if (apkSizeBytes <= 0) return '';
    return '${(apkSizeBytes / (1024 * 1024)).toStringAsFixed(1)} MB';
  }
}

class UpdateCheckResult {
  final bool isConfigured;
  final bool hasUpdate;
  final bool isSkipped;
  final AppVersionInfo installedVersion;
  final AppReleaseInfo? latestRelease;
  final String? error;

  const UpdateCheckResult({
    required this.isConfigured,
    required this.hasUpdate,
    required this.isSkipped,
    required this.installedVersion,
    this.latestRelease,
    this.error,
  });
}

/// Self-updater service backed by GitHub Releases (or any compatible release JSON URL).
/// Supports checking for newer versions, streaming APK downloads with progress,
/// and invoking Android's PackageInstaller cleanly via [MethodChannel].
class AppUpdateService {
  static const MethodChannel _channel = MethodChannel('com.pricebite/app_updater');
  static const String _envGithubRepo = String.fromEnvironment('GITHUB_UPDATE_REPO');
  static const String _sourcePrefKey = 'pricebite_update_source_v1';
  static const String _skippedTagPrefKey = 'pricebite_skipped_update_tag_v1';
  static const String _userAgent = 'PriceBite-Updater/1.0';

  /// Must match the `version:` in `pubspec.yaml` as fallback when platform channels are absent.
  static const String fallbackVersionName = '1.0.0';
  static const int fallbackVersionCode = 1;

  /// Normalizes user input such as `owner/repo`, `https://github.com/owner/repo`,
  /// or a custom `https://.../version.json` URL into a canonical fetchable API URL.
  static String? resolveApiEndpoint(String? rawInput) {
    final clean = rawInput?.trim() ?? '';
    if (clean.isEmpty) return null;

    // 1. Bare `owner/repo`
    final repoSlugMatch = RegExp(r'^([A-Za-z0-9_.\-]+)/([A-Za-z0-9_.\-]+?)(?:\.git)?/?$')
        .firstMatch(clean);
    if (repoSlugMatch != null) {
      final owner = repoSlugMatch.group(1)!;
      final repo = repoSlugMatch.group(2)!;
      return 'https://api.github.com/repos/$owner/$repo/releases/latest';
    }

    final uri = Uri.tryParse(clean);
    if (uri == null || !uri.hasScheme) return null;

    // 2. Full GitHub web URL (`https://github.com/owner/repo/...`)
    if (uri.host.toLowerCase() == 'github.com' || uri.host.toLowerCase() == 'www.github.com') {
      final segs = uri.pathSegments.where((s) => s.isNotEmpty).toList();
      if (segs.length >= 2) {
        final owner = segs[0];
        final repo = segs[1].replaceAll(RegExp(r'\.git$'), '');
        return 'https://api.github.com/repos/$owner/$repo/releases/latest';
      }
      return null;
    }

    // 3. Direct GitHub API URL or custom JSON manifest URL
    return clean;
  }

  /// Extracts friendly `owner/repo` display text when using GitHub Releases.
  static String formatSourceForDisplay(String? rawSource) {
    final clean = rawSource?.trim() ?? '';
    if (clean.isEmpty) return '';
    final m = RegExp(r'api\.github\.com/repos/([^/]+/[^/]+)/releases', caseSensitive: false)
        .firstMatch(clean);
    if (m != null) return m.group(1)!;
    final webM = RegExp(r'github\.com/([^/]+/[^/]+)', caseSensitive: false).firstMatch(clean);
    if (webM != null) return webM.group(1)!.replaceAll(RegExp(r'\.git$'), '');
    return clean;
  }

  static Future<String?> getSavedUpdateSource() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(_sourcePrefKey)?.trim();
      if (saved != null && saved.isNotEmpty) return saved;
    } catch (_) {}
    if (_envGithubRepo.trim().isNotEmpty) return _envGithubRepo.trim();
    return null;
  }

  static Future<void> saveUpdateSource(String source) async {
    final prefs = await SharedPreferences.getInstance();
    final clean = source.trim();
    if (clean.isEmpty) {
      await prefs.remove(_sourcePrefKey);
    } else {
      await prefs.setString(_sourcePrefKey, clean);
      // Clear skipped version when switching release repository
      await prefs.remove(_skippedTagPrefKey);
    }
  }

  static Future<void> skipVersion(String tagName) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_skippedTagPrefKey, tagName.trim());
    } catch (_) {}
  }

  static Future<String?> getSkippedVersion() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getString(_skippedTagPrefKey);
    } catch (_) {
      return null;
    }
  }

  /// Reads installed versionName & versionCode from native Android PackageManager.
  static Future<AppVersionInfo> getInstalledVersion() async {
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>('getAppVersion');
      if (res != null) {
        final vName = (res['versionName']?.toString() ?? '').trim();
        final vCode = (res['versionCode'] as num?)?.toInt() ?? fallbackVersionCode;
        return AppVersionInfo(
          versionName: vName.isNotEmpty ? vName : fallbackVersionName,
          versionCode: vCode,
        );
      }
    } catch (_) {}
    return const AppVersionInfo(
      versionName: fallbackVersionName,
      versionCode: fallbackVersionCode,
    );
  }

  static ({String versionName, int buildNumber}) parseVersionTag(String raw) {
    var clean = raw.trim();
    if (clean.toLowerCase().startsWith('v')) {
      clean = clean.substring(1).trim();
    }
    int buildNum = 0;
    final plusIdx = clean.indexOf('+');
    if (plusIdx != -1) {
      buildNum = int.tryParse(clean.substring(plusIdx + 1).replaceAll(RegExp(r'[^0-9]'), '')) ?? 0;
      clean = clean.substring(0, plusIdx);
    }
    // Strip pre-release suffix like `-beta`
    final dashIdx = clean.indexOf('-');
    if (dashIdx != -1) {
      clean = clean.substring(0, dashIdx);
    }
    return (versionName: clean, buildNumber: buildNum);
  }

  /// Compares [remoteTag] + [remoteBuild] against [currentVersion] + [currentBuild].
  static bool isVersionNewer({
    required String remoteTag,
    int remoteBuild = 0,
    required String currentVersion,
    required int currentBuild,
  }) {
    final parsedRemote = parseVersionTag(remoteTag);
    final parsedCurrent = parseVersionTag(currentVersion);

    final effectiveRemoteBuild = remoteBuild > 0 ? remoteBuild : parsedRemote.buildNumber;
    final effectiveCurrentBuild = currentBuild > 0 ? currentBuild : parsedCurrent.buildNumber;

    List<int> parseParts(String v) => v
        .split('.')
        .map((seg) => int.tryParse(RegExp(r'\d+').firstMatch(seg)?.group(0) ?? '0') ?? 0)
        .toList();

    final rParts = parseParts(parsedRemote.versionName);
    final cParts = parseParts(parsedCurrent.versionName);
    final maxLen = rParts.length > cParts.length ? rParts.length : cParts.length;

    for (var i = 0; i < maxLen; i++) {
      final rv = i < rParts.length ? rParts[i] : 0;
      final cv = i < cParts.length ? cParts[i] : 0;
      if (rv > cv) return true;
      if (rv < cv) return false;
    }

    if (effectiveRemoteBuild > 0 && effectiveCurrentBuild > 0) {
      return effectiveRemoteBuild > effectiveCurrentBuild;
    }
    return false;
  }

  /// Parses either a GitHub `/releases/latest` JSON payload or a simple custom manifest JSON.
  static AppReleaseInfo? parseReleasePayload(Map<String, dynamic> json) {
    // Skip unpublished GitHub drafts
    if (json['draft'] == true) return null;

    // 1. Custom manifest JSON format (`version`, `apkUrl`, optional `buildNumber`, `notes`)
    if (json.containsKey('apkUrl') || json.containsKey('apk_url')) {
      final ver = (json['version'] ?? json['versionName'] ?? json['tag_name'] ?? '').toString().trim();
      final apkUrl = (json['apkUrl'] ?? json['apk_url'] ?? '').toString().trim();
      if (ver.isEmpty || !apkUrl.startsWith('http')) return null;

      final parsed = parseVersionTag(ver);
      final buildNum = (json['buildNumber'] as num?)?.toInt() ??
          (json['versionCode'] as num?)?.toInt() ??
          parsed.buildNumber;

      return AppReleaseInfo(
        tagName: ver,
        versionName: parsed.versionName,
        buildNumber: buildNum,
        apkUrl: apkUrl,
        assetName: (json['assetName'] ?? 'PriceBite.apk').toString(),
        apkSizeBytes: (json['size'] as num?)?.toInt() ?? 0,
        releaseNotes: (json['notes'] ?? json['body'] ?? '').toString().trim(),
        releasePageUrl: (json['releasePageUrl'] ?? json['html_url'] ?? apkUrl).toString(),
      );
    }

    // 2. GitHub Releases API format (`tag_name`, `assets[]`)
    final tagName = (json['tag_name'] ?? json['name'] ?? '').toString().trim();
    if (tagName.isEmpty) return null;

    final parsed = parseVersionTag(tagName);
    final notes = (json['body'] ?? '').toString().trim();
    final htmlUrl = (json['html_url'] ?? '').toString().trim();

    int buildNumber = parsed.buildNumber;
    if (buildNumber == 0) {
      final buildMatch = RegExp(r'(?:build|versionCode)\s*[:#]?\s*(\d+)', caseSensitive: false)
          .firstMatch('${json['name'] ?? ''} $notes');
      if (buildMatch != null) {
        buildNumber = int.tryParse(buildMatch.group(1)!) ?? 0;
      }
    }

    String apkUrl = '';
    String assetName = 'PriceBite.apk';
    int apkSize = 0;

    final assets = json['assets'] as List? ?? const [];
    Map<String, dynamic>? chosenAsset;
    for (final rawAsset in assets) {
      if (rawAsset is! Map<String, dynamic>) continue;
      final aName = (rawAsset['name'] ?? '').toString();
      if (!aName.toLowerCase().endsWith('.apk')) continue;
      final lower = aName.toLowerCase();
      // Prefer release/arm64 or general PriceBite.apk over debug if multiple uploaded
      if (chosenAsset == null ||
          (lower.contains('release') && !(chosenAsset['name'] ?? '').toString().toLowerCase().contains('release'))) {
        chosenAsset = rawAsset;
      }
    }

    if (chosenAsset != null) {
      apkUrl = (chosenAsset['browser_download_url'] ?? '').toString().trim();
      assetName = (chosenAsset['name'] ?? 'PriceBite.apk').toString();
      apkSize = (chosenAsset['size'] as num?)?.toInt() ?? 0;
    } else {
      // Fallback: extract direct .apk link from release body text if provided manually
      final bodyApkMatch = RegExp(r'https?://[^\s\)\]]+\.apk\b', caseSensitive: false).firstMatch(notes);
      if (bodyApkMatch != null) {
        apkUrl = bodyApkMatch.group(0)!;
      }
    }

    if (apkUrl.isEmpty || !apkUrl.startsWith('http')) return null;

    return AppReleaseInfo(
      tagName: tagName,
      versionName: parsed.versionName,
      buildNumber: buildNumber,
      apkUrl: apkUrl,
      assetName: assetName,
      apkSizeBytes: apkSize,
      releaseNotes: notes,
      releasePageUrl: htmlUrl.isNotEmpty ? htmlUrl : apkUrl,
    );
  }

  /// Queries GitHub Releases (or configured endpoint) and compares against installed version.
  static Future<UpdateCheckResult> checkForUpdate({String? overrideSource}) async {
    final installed = await getInstalledVersion();
    final rawSource = overrideSource ?? await getSavedUpdateSource();
    final endpoint = resolveApiEndpoint(rawSource);

    if (endpoint == null) {
      return UpdateCheckResult(
        isConfigured: false,
        hasUpdate: false,
        isSkipped: false,
        installedVersion: installed,
      );
    }

    try {
      final res = await http.get(
        Uri.parse(endpoint),
        headers: const {
          'User-Agent': _userAgent,
          'Accept': 'application/vnd.github+json',
        },
      ).timeout(const Duration(seconds: 8));

      if (res.statusCode == 404) {
        return UpdateCheckResult(
          isConfigured: true,
          hasUpdate: false,
          isSkipped: false,
          installedVersion: installed,
          error: 'No published releases found yet on this repository.',
        );
      }
      if (res.statusCode != 200) {
        return UpdateCheckResult(
          isConfigured: true,
          hasUpdate: false,
          isSkipped: false,
          installedVersion: installed,
          error: 'Update server responded with HTTP ${res.statusCode}.',
        );
      }

      final decoded = jsonDecode(utf8.decode(res.bodyBytes)) as Map<String, dynamic>;
      final release = parseReleasePayload(decoded);
      if (release == null) {
        return UpdateCheckResult(
          isConfigured: true,
          hasUpdate: false,
          isSkipped: false,
          installedVersion: installed,
          error: 'Latest release has no downloadable .apk asset.',
        );
      }

      final hasNew = isVersionNewer(
        remoteTag: release.versionName,
        remoteBuild: release.buildNumber,
        currentVersion: installed.versionName,
        currentBuild: installed.versionCode,
      );
      final skippedTag = await getSkippedVersion();
      final isSkipped = skippedTag != null && skippedTag == release.tagName;

      return UpdateCheckResult(
        isConfigured: true,
        hasUpdate: hasNew,
        isSkipped: isSkipped,
        installedVersion: installed,
        latestRelease: release,
      );
    } catch (e) {
      return UpdateCheckResult(
        isConfigured: true,
        hasUpdate: false,
        isSkipped: false,
        installedVersion: installed,
        error: 'Could not reach update server: $e',
      );
    }
  }

  /// Streams the APK download to Android's app cache directory, emitting progress callbacks.
  /// Throws [StateError] or [HttpException] cleanly if interrupted, cancelled, or invalid.
  static Future<String> downloadApk(
    AppReleaseInfo release, {
    required void Function(int receivedBytes, int totalBytes) onProgress,
    bool Function()? isCancelled,
  }) async {
    final updatesDir = await _channel.invokeMethod<String>('getUpdatesDir');
    if (updatesDir == null || updatesDir.isEmpty) {
      throw StateError('Updates directory unavailable on this platform');
    }

    final targetPath = '$updatesDir${Platform.pathSeparator}pricebite-update.apk';
    final partPath = '$targetPath.part';
    final partFile = File(partPath);
    final finalFile = File(targetPath);

    if (await partFile.exists()) {
      await partFile.delete();
    }

    final client = http.Client();
    IOSink? sink;
    try {
      final request = http.Request('GET', Uri.parse(release.apkUrl))
        ..headers['User-Agent'] = _userAgent;
      final response = await client.send(request).timeout(const Duration(seconds: 20));
      if (response.statusCode != 200) {
        throw HttpException('Download failed (HTTP ${response.statusCode})');
      }

      final total = response.contentLength ?? release.apkSizeBytes;
      int received = 0;
      sink = partFile.openWrite();

      await for (final chunk in response.stream) {
        if (isCancelled != null && isCancelled()) {
          throw StateError('Download cancelled');
        }
        sink.add(chunk);
        received += chunk.length;
        onProgress(received, total);
      }

      await sink.flush();
      await sink.close();
      sink = null;

      // Reject tiny HTML error shells accidentally served with 200 OK
      if (received < 500 * 1024) {
        if (await partFile.exists()) await partFile.delete();
        throw StateError('Downloaded file too small ($received bytes) — invalid APK');
      }

      if (await finalFile.exists()) {
        await finalFile.delete();
      }
      await partFile.rename(targetPath);
      return targetPath;
    } catch (e) {
      try {
        await sink?.close();
      } catch (_) {}
      try {
        if (await partFile.exists()) await partFile.delete();
      } catch (_) {}
      rethrow;
    } finally {
      client.close();
    }
  }

  /// Triggers Android's native PackageInstaller for the already-downloaded APK at [apkPath].
  static Future<ApkInstallStatus> installDownloadedApk(String apkPath) async {
    try {
      final status = await _channel.invokeMethod<String>('installApk', {'path': apkPath});
      if (status == 'STARTED') return ApkInstallStatus.started;
      if (status == 'PERMISSION_REQUIRED') return ApkInstallStatus.permissionRequired;
      return ApkInstallStatus.failed;
    } catch (_) {
      return ApkInstallStatus.failed;
    }
  }
}
