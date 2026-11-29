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
          currentBuild: 1,
        ),
        isTrue,
      );
      expect(
        AppUpdateService.isVersionNewer(
          remoteTag: 'v1.0.0+1',
          currentVersion: '1.0.0',
          currentBuild: 1,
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

    test('parseReleasePayload extracts GitHub Release APK asset, prefers release build, skips drafts', () {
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
          {'name': 'PriceBite-debug.apk', 'browser_download_url': 'https://example.com/PriceBite-debug.apk', 'size': 180000000},
          {'name': 'PriceBite-release.apk', 'browser_download_url': 'https://example.com/PriceBite-release.apk', 'size': 25000000},
        ],
      });
      expect(github, isNotNull);
      expect(github!.versionName, '1.1.0');
      expect(github.buildNumber, 3);
      expect(github.assetName, 'PriceBite-release.apk');
      expect(github.apkUrl, 'https://example.com/PriceBite-release.apk');
      expect(github.apkSizeBytes, 25000000);
      expect(github.releaseNotes, 'Faster search and in-app updates');
    });

    test('saveUpdateSource & skipVersion persist across calls', () async {
      expect(await AppUpdateService.getSavedUpdateSource(), isNull);
      await AppUpdateService.saveUpdateSource('manan/pricebite');
      expect(await AppUpdateService.getSavedUpdateSource(), 'manan/pricebite');

      await AppUpdateService.skipVersion('v1.1.0');
      expect(await AppUpdateService.getSkippedVersion(), 'v1.1.0');

      // Changing repo resets skipped tag cleanly
      await AppUpdateService.saveUpdateSource('manan/pricebite-v2');
      expect(await AppUpdateService.getSkippedVersion(), isNull);
    });
  });
}
