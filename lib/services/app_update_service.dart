import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../core/http_client.dart';

enum ApkInstallStatus {
  started,
  permissionRequired,
  failed,
}

class AppVersionInfo {
  final String versionName;
  final int versionCode;
  final List<String> supportedAbis;

  const AppVersionInfo({
    required this.versionName,
    required this.versionCode,
    this.supportedAbis = const ['arm64-v8a', 'armeabi-v7a'],
  });

  int get normalizedBuildCode => versionCode >= 1000 ? versionCode % 1000 : versionCode;
  String get displayLabel => '$versionName+$normalizedBuildCode';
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
  final String? sha256;

  const AppReleaseInfo({
    required this.tagName,
    required this.versionName,
    required this.buildNumber,
    required this.apkUrl,
    required this.assetName,
    required this.apkSizeBytes,
    required this.releaseNotes,
    required this.releasePageUrl,
    this.sha256,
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
  static const String defaultGithubRepo = 'manan62626/PriceBite';
  static const String _sourcePrefKey = 'pricebite_update_source_v1';
  static const String _skippedTagPrefKey = 'pricebite_skipped_update_tag_v1';
  static const String _lastSeenBuildPrefKey = 'pricebite_last_seen_build_v1';
  static const String _pendingUpdateVerPrefKey = 'pricebite_pending_update_ver_v1';
  static const String _userAgent = 'PriceBite-Updater/1.0';

  /// Direct in-app `.apk` downloads & installs are supported only on Android.
  static bool get isInAppUpdateSupported => !kIsWeb && Platform.isAndroid;

  /// Must match the `version:` in `pubspec.yaml` as fallback when platform channels are absent.
  static const String fallbackVersionName = '1.0.9';
  static const int fallbackVersionCode = 10;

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
    return defaultGithubRepo;
  }

  static Future<void> saveUpdateSource(String source) async {
    final prefs = await SharedPreferences.getInstance();
    final clean = source.trim();
    if (clean.isEmpty) {
      await prefs.remove(_sourcePrefKey);
      await prefs.remove(_skippedTagPrefKey);
    } else {
      await prefs.setString(_sourcePrefKey, clean);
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

  /// Marks that the user initiated installing [targetVersion] so the next
  /// cold start on that version shows the one-time "updated successfully" message.
  static Future<void> markPendingUpdateInstall(String targetVersion) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_pendingUpdateVerPrefKey, targetVersion.trim());
    } catch (_) {}
  }

  /// Returns a one-time success message when the app launches on a newly updated build,
  /// clearing the flag immediately so it never repeats on subsequent starts.
  static Future<String?> consumeJustUpdatedMessage({
    AppVersionInfo? installedOverride,
  }) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final info = installedOverride ?? await getInstalledVersion();
      final currentBuild = info.normalizedBuildCode;
      final lastSeenBuild = prefs.getInt(_lastSeenBuildPrefKey);
      final pendingVer = prefs.getString(_pendingUpdateVerPrefKey)?.trim();

      final pendingMatched = pendingVer != null &&
          pendingVer.isNotEmpty &&
          pendingVer.replaceFirst(RegExp(r'^v', caseSensitive: false), '') ==
              info.versionName.replaceFirst(RegExp(r'^v', caseSensitive: false), '');
      final buildIncreased = lastSeenBuild != null && currentBuild > lastSeenBuild;

      await prefs.setInt(_lastSeenBuildPrefKey, currentBuild);
      if (pendingVer != null) {
        await prefs.remove(_pendingUpdateVerPrefKey);
      }

      if (pendingMatched || buildIncreased) {
        return 'PriceBite updated to v${info.versionName} (Build $currentBuild) successfully!';
      }
    } catch (_) {}
    return null;
  }

  /// Reads installed versionName, versionCode, and supported ABIs from Android PackageManager.
  static Future<AppVersionInfo> getInstalledVersion() async {
    try {
      final res = await _channel.invokeMapMethod<String, dynamic>('getAppVersion');
      if (res != null) {
        final vName = (res['versionName']?.toString() ?? '').trim();
        final vCode = (res['versionCode'] as num?)?.toInt() ?? fallbackVersionCode;
        final rawAbis = res['abis'] as List?;
        final abis = rawAbis != null && rawAbis.isNotEmpty
            ? rawAbis.map((e) => e.toString()).toList()
            : const ['arm64-v8a', 'armeabi-v7a'];
        return AppVersionInfo(
          versionName: vName.isNotEmpty ? vName : fallbackVersionName,
          versionCode: vCode,
          supportedAbis: abis,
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
  /// Normalizes Flutter `--split-per-abi` version codes (`1000 * ABI_VERSION + build`).
  static bool isVersionNewer({
    required String remoteTag,
    int remoteBuild = 0,
    required String currentVersion,
    required int currentBuild,
  }) {
    final parsedRemote = parseVersionTag(remoteTag);
    final parsedCurrent = parseVersionTag(currentVersion);

    final effectiveRemoteBuild = remoteBuild > 0 ? remoteBuild : parsedRemote.buildNumber;
    int effectiveCurrentBuild = currentBuild > 0 ? currentBuild : parsedCurrent.buildNumber;
    if (effectiveCurrentBuild >= 1000 && effectiveRemoteBuild < 1000) {
      effectiveCurrentBuild = effectiveCurrentBuild % 1000;
    }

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

  /// Parses either a GitHub `/releases/latest` JSON payload or a simple custom manifest JSON,
  /// automatically picking the `.apk` matching the device's CPU ABI when split APKs are uploaded.
  static AppReleaseInfo? parseReleasePayload(
    Map<String, dynamic> json, {
    List<String> preferredAbis = const ['arm64-v8a', 'armeabi-v7a'],
  }) {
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

      final rawSha = (json['sha256'] ?? json['digest'] ?? '').toString().trim();
      final cleanSha = rawSha.replaceFirst(RegExp(r'^sha256:', caseSensitive: false), '').toLowerCase();
      return AppReleaseInfo(
        tagName: ver,
        versionName: parsed.versionName,
        buildNumber: buildNum,
        apkUrl: apkUrl,
        assetName: (json['assetName'] ?? 'PriceBite.apk').toString(),
        apkSizeBytes: (json['size'] as num?)?.toInt() ?? 0,
        releaseNotes: (json['notes'] ?? json['body'] ?? '').toString().trim(),
        releasePageUrl: (json['releasePageUrl'] ?? json['html_url'] ?? apkUrl).toString(),
        sha256: RegExp(r'^[a-f0-9]{64}$').hasMatch(cleanSha) ? cleanSha : null,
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

    int scoreAsset(String name) {
      final lower = name.toLowerCase();
      int score = 0;

      bool mentionsAnyAbi = lower.contains('arm64') ||
          lower.contains('armeabi') ||
          lower.contains('x86');

      if (!mentionsAnyAbi) {
        score = 60; // Universal APK fallback
      } else {
        for (var i = 0; i < preferredAbis.length; i++) {
          final abi = preferredAbis[i].toLowerCase();
          final shortAbi = abi == 'arm64-v8a' ? 'arm64' : abi;
          if (lower.contains(abi) || lower.contains(shortAbi)) {
            score = 120 - (i * 15);
            break;
          }
        }
        if (score == 0) score = 10; // Mismatched ABI
      }

      if (lower.contains('release')) score += 8;
      if (lower.contains('debug')) score -= 20;
      return score;
    }

    String apkUrl = '';
    String assetName = 'PriceBite.apk';
    int apkSize = 0;

    final assets = json['assets'] as List? ?? const [];
    Map<String, dynamic>? chosenAsset;
    int bestScore = -999;
    for (final rawAsset in assets) {
      if (rawAsset is! Map<String, dynamic>) continue;
      final aName = (rawAsset['name'] ?? '').toString();
      if (!aName.toLowerCase().endsWith('.apk')) continue;
      final sc = scoreAsset(aName);
      if (chosenAsset == null || sc > bestScore) {
        chosenAsset = rawAsset;
        bestScore = sc;
      }
    }

    String? assetSha256;
    if (chosenAsset != null) {
      apkUrl = (chosenAsset['browser_download_url'] ?? '').toString().trim();
      assetName = (chosenAsset['name'] ?? 'PriceBite.apk').toString();
      apkSize = (chosenAsset['size'] as num?)?.toInt() ?? 0;
      final rawDigest = (chosenAsset['digest'] ?? chosenAsset['sha256'] ?? '').toString().trim();
      final cleanDigest = rawDigest.replaceFirst(RegExp(r'^sha256:', caseSensitive: false), '').toLowerCase();
      if (RegExp(r'^[a-f0-9]{64}$').hasMatch(cleanDigest)) {
        assetSha256 = cleanDigest;
      }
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
      sha256: assetSha256,
    );
  }

  /// Queries GitHub Releases (or configured endpoint) and compares against installed version.
  static Future<UpdateCheckResult> checkForUpdate({String? overrideSource}) async {
    final installed = await getInstalledVersion();
    if (!isInAppUpdateSupported) {
      return UpdateCheckResult(
        isConfigured: true,
        hasUpdate: false,
        isSkipped: false,
        installedVersion: installed,
        error: 'In-app APK updates are only available on Android. Download new iOS IPA builds from GitHub Releases.',
      );
    }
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
      final res = await AppHttpClient.instance.get(
        Uri.parse(endpoint),
        headers: const {
          'User-Agent': _userAgent,
          'Accept': 'application/vnd.github+json',
          'Cache-Control': 'no-cache',
        },
      ).timeout(const Duration(seconds: 8));

      if (res.statusCode == 404) {
        return UpdateCheckResult(
          isConfigured: true,
          hasUpdate: false,
          isSkipped: false,
          installedVersion: installed,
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
      final release = parseReleasePayload(
        decoded,
        preferredAbis: installed.supportedAbis,
      );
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
    if (!isInAppUpdateSupported) {
      throw StateError('In-app APK downloads are only supported on Android');
    }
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

      // Reject tiny HTML error shells or non-ZIP payloads accidentally served with 200 OK
      if (received < 500 * 1024) {
        if (await partFile.exists()) await partFile.delete();
        throw StateError('Downloaded file too small ($received bytes) — invalid APK');
      }
      final headerRaf = await partFile.open();
      final magic = await headerRaf.read(4);
      await headerRaf.close();
      final isZipApk = magic.length == 4 &&
          magic[0] == 0x50 &&
          magic[1] == 0x4B &&
          magic[2] == 0x03 &&
          magic[3] == 0x04;
      if (!isZipApk) {
        if (await partFile.exists()) await partFile.delete();
        throw StateError('Downloaded file is not a valid APK archive');
      }

      if (await finalFile.exists()) {
        await finalFile.delete();
      }
      await partFile.rename(targetPath);

      if (release.sha256 == null || release.sha256!.trim().isEmpty) {
        if (await finalFile.exists()) await finalFile.delete();
        throw StateError('Release is missing a SHA-256 checksum — refusing unverified install');
      }

      final verification = await _channel.invokeMapMethod<String, dynamic>(
        'verifyApk',
        {
          'path': targetPath,
          'expectedSha256': release.sha256,
          'requireSha256': true,
        },
      );
      if (verification == null || verification['ok'] != true) {
        if (await finalFile.exists()) await finalFile.delete();
        throw StateError(
          'APK verification failed: ${verification?['reason'] ?? 'Verification unavailable'}',
        );
      }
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
    if (!isInAppUpdateSupported) return ApkInstallStatus.failed;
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
