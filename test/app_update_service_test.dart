import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pricebite/services/app_update_service.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('AppUpdateService URL normalization & version checks', () {
    test('resolveApiEndpoint handles GitHub slugs, web URLs, and custom JSON URLs', () {
      expect(
        AppUpdateService.resolveApiEndpoint('manan/pricebite'),
        'https://api.github.com/repos/manan/pricebite/releases/latest',
      );
      expect(
        AppUpdateService.resolveApiEndpoint('https://github.com/manan/pricebite/releases'),
        'https://api.github.com/repos/manan/pricebite/releases/latest',
      );
      expect(
        AppUpdateService.resolveApiEndpoint('https://example.com/version.json'),
        'https://example.com/version.json',
      );
      expect(AppUpdateService.resolveApiEndpoint('   '), isNull);
    });

    test('isVersionNewer compares semver numerically and respects buildNumber tie-breaker', () {
      expect(
        AppUpdateService.isVersionNewer(
          remoteTag: 'v1.0.2',
          currentVersion: '1.0.0',
          currentBuild: 1,
        ),
        isTrue,
      );
      expect(
        AppUpdateService.isVersionNewer(
          remoteTag: 'v1.0.10',
          currentVersion: '1.0.2',
          currentBuild: 1,
        ),
        isTrue,
      );
      expect(
        AppUpdateService.isVersionNewer(
          remoteTag: 'v1.0.0',
          remoteBuild: 2,
          currentVersion: '1.0.0',
          currentBuild: 2001, // Split-ABI arm64 build 1 -> 2001
        ),
        isTrue,
      );
      expect(
        AppUpdateService.isVersionNewer(
          remoteTag: 'v1.0.0+1',
          currentVersion: '1.0.0',
          currentBuild: 2001,
        ),
        isFalse,
      );
      expect(
        AppUpdateService.isVersionNewer(
          remoteTag: 'v0.9.9',
          currentVersion: '1.0.0',
          currentBuild: 5,
        ),
        isFalse,
      );
    });

    test('parseReleasePayload extracts GitHub Release APK asset matching CPU ABI and skips drafts', () {
      final draft = AppUpdateService.parseReleasePayload({
        'draft': true,
        'tag_name': 'v2.0.0',
        'assets': [
          {'name': 'PriceBite.apk', 'browser_download_url': 'https://example.com/PriceBite.apk', 'size': 20000000},
        ],
      });
      expect(draft, isNull);

      final github = AppUpdateService.parseReleasePayload({
        'draft': false,
        'tag_name': 'v1.1.0+3',
        'html_url': 'https://github.com/manan/pricebite/releases/tag/v1.1.0',
        'body': 'Faster search and in-app updates',
        'assets': [
          {'name': 'checksums.txt', 'browser_download_url': 'https://example.com/checksums.txt', 'size': 120},
          {'name': 'PriceBite-x86_64.apk', 'browser_download_url': 'https://example.com/PriceBite-x86_64.apk', 'size': 21000000},
          {'name': 'PriceBite-armeabi-v7a.apk', 'browser_download_url': 'https://example.com/PriceBite-armeabi-v7a.apk', 'size': 18000000},
          {'name': 'PriceBite-arm64-v8a.apk', 'browser_download_url': 'https://example.com/PriceBite-arm64-v8a.apk', 'size': 19000000},
        ],
      }, preferredAbis: const ['arm64-v8a', 'armeabi-v7a']);
      expect(github, isNotNull);
      expect(github!.versionName, '1.1.0');
      expect(github.buildNumber, 3);
      expect(github.assetName, 'PriceBite-arm64-v8a.apk');
      expect(github.apkUrl, 'https://example.com/PriceBite-arm64-v8a.apk');
      expect(github.apkSizeBytes, 19000000);
      expect(github.releaseNotes, 'Faster search and in-app updates');
    });

    test('saveUpdateSource & skipVersion persist across calls and fallback to defaultGithubRepo', () async {
      expect(await AppUpdateService.getSavedUpdateSource(), AppUpdateService.defaultGithubRepo);
      await AppUpdateService.saveUpdateSource('manan/pricebite-fork');
      expect(await AppUpdateService.getSavedUpdateSource(), 'manan/pricebite-fork');

      await AppUpdateService.skipVersion('v1.1.0');
      expect(await AppUpdateService.getSkippedVersion(), 'v1.1.0');

      // Changing or clearing repo resets skipped tag cleanly and restores default repo
      await AppUpdateService.saveUpdateSource('manan/pricebite-v2');
      expect(await AppUpdateService.getSkippedVersion(), isNull);
      await AppUpdateService.saveUpdateSource('');
      expect(await AppUpdateService.getSavedUpdateSource(), AppUpdateService.defaultGithubRepo);
      // Skipping intermediate v1.0.1 never blocks Build 3 (v1.0.2) and direct Build 1 -> Build 3 upgrade works cleanly
      expect(
        AppUpdateService.isVersionNewer(
          remoteTag: 'v1.0.2+3',
          currentVersion: '1.0.0',
          currentBuild: 2001, // Build 1 (arm64-v8a)
        ),
        isTrue,
      );
      expect(
        AppUpdateService.isVersionNewer(
          remoteTag: 'v1.0.0',
          remoteBuild: 3, // Even if semver unchanged, Build 3 > Build 1 directly
          currentVersion: '1.0.0',
          currentBuild: 2001,
        ),
        isTrue,
      );
      await AppUpdateService.skipVersion('v1.0.1');
      expect(await AppUpdateService.getSkippedVersion() != 'v1.0.2', isTrue);
    });

    test('consumeJustUpdatedMessage shows one-time success toast only once after update', () async {
      // Fresh install: records baseline build silently and returns null
      expect(
        await AppUpdateService.consumeJustUpdatedMessage(
          installedOverride: const AppVersionInfo(versionName: '1.0.2', versionCode: 3),
        ),
        isNull,
      );

      // Same build restart: silent
      expect(
        await AppUpdateService.consumeJustUpdatedMessage(
          installedOverride: const AppVersionInfo(versionName: '1.0.2', versionCode: 3),
        ),
        isNull,
      );

      // Next launch on newer Build 4: emits once, then stays silent forever on Build 4
      await AppUpdateService.markPendingUpdateInstall('1.0.3');
      final msg = await AppUpdateService.consumeJustUpdatedMessage(
        installedOverride: const AppVersionInfo(versionName: '1.0.3', versionCode: 2004),
      );
      expect(msg, contains('updated to v1.0.3'));
      expect(msg, contains('Build 4'));

      // Subsequent start on Build 4 must NOT repeat the banner
      expect(
        await AppUpdateService.consumeJustUpdatedMessage(
          installedOverride: const AppVersionInfo(versionName: '1.0.3', versionCode: 2004),
        ),
        isNull,
      );
    });

    test('in-app APK self-update guard safely skips non-Android platforms', () async {
      expect(AppUpdateService.isInAppUpdateSupported, isFalse);
      final check = await AppUpdateService.checkForUpdate();
      expect(check.hasUpdate, isFalse);
      expect(check.error, contains('Android'));
      expect(
        () => AppUpdateService.downloadApk(
          const AppReleaseInfo(
            tagName: 'v1.0.5',
            versionName: '1.0.5',
            buildNumber: 6,
            apkUrl: 'https://example.com/app.apk',
            assetName: 'PriceBite.apk',
            apkSizeBytes: 1024,
            releaseNotes: '',
            releasePageUrl: 'https://example.com',
          ),
          onProgress: (_, _) {},
        ),
        throwsStateError,
      );
      expect(
        await AppUpdateService.installDownloadedApk('/tmp/fake.apk'),
        ApkInstallStatus.failed,
      );
    });
  });
}
