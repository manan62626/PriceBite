import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pricebite/models/restaurant_deal.dart';
import 'package:pricebite/services/app_update_service.dart';
import 'package:pricebite/services/saved_restaurants_service.dart';
import 'package:pricebite/widgets/update_dialog.dart';

void main() {
  setUp(() {
    SharedPreferences.setMockInitialValues({});
  });

  group('SavedRestaurantsService', () {
    const sample = Restaurant(
      id: 'anardana_delhi',
      name: 'Anardana',
      cuisine: 'Modern Indian',
      area: 'Vasant Vihar',
      city: 'Delhi',
      distanceKm: 1.8,
      rating: 4.5,
      priceForTwo: 2200,
      iconEmoji: '🍛',
      isTrending: true,
      tags: ['Fine Dining', 'Pre-book'],
      platformOffers: {
        'district': PlatformDiningOffer(
          platformKey: 'district',
          platformName: 'District',
          preBook: OfferDetail(percentage: 25),
          walkIn: OfferDetail(percentage: 20),
          payBillDeepLink: '',
          payBillWebUrl: '',
        ),
      },
    );

    test('toggles saved state and persists restaurant metadata cleanly', () async {
      expect(await SavedRestaurantsService.loadSavedRestaurants(), isEmpty);
      expect(await SavedRestaurantsService.loadSavedIds(), isEmpty);

      final added = await SavedRestaurantsService.toggleSaved(sample);
      expect(added, isTrue);

      final ids = await SavedRestaurantsService.loadSavedIds();
      expect(ids, contains('anardana_delhi'));

      final loaded = await SavedRestaurantsService.loadSavedRestaurants();
      expect(loaded, hasLength(1));
      expect(loaded.first.name, 'Anardana');
      expect(loaded.first.city, 'Delhi');
      expect(loaded.first.priceForTwo, 2200);
      expect(loaded.first.maxDiscountPercentage, 25);

      final removed = await SavedRestaurantsService.toggleSaved(sample);
      expect(removed, isFalse);
      expect(await SavedRestaurantsService.loadSavedRestaurants(), isEmpty);
    });
  });

  group('AppUpdateDialog UI cleanliness', () {
    testWidgets('shows up-to-date message with zero repo or GitHub jargon', (tester) async {
      const check = UpdateCheckResult(
        isConfigured: true,
        hasUpdate: false,
        isSkipped: false,
        installedVersion: AppVersionInfo(versionName: '1.0.1', versionCode: 2),
      );
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: AppUpdateDialog(initialCheck: check)),
        ),
      );
      expect(find.text("You're Up to Date"), findsOneWidget);
      expect(find.text('OK'), findsOneWidget);

      final allText = tester
          .widgetList<Text>(find.byType(Text))
          .map((t) => (t.data ?? '').toLowerCase())
          .join(' ');
      expect(allText, isNot(contains('repo')));
      expect(allText, isNot(contains('github')));
      expect(allText, isNot(contains('edit')));
    });

    testWidgets('shows update available dialog with zero repo or GitHub jargon', (tester) async {
      const check = UpdateCheckResult(
        isConfigured: true,
        hasUpdate: true,
        isSkipped: false,
        installedVersion: AppVersionInfo(versionName: '1.0.0', versionCode: 1),
        latestRelease: AppReleaseInfo(
          tagName: 'v1.0.1',
          versionName: '1.0.1',
          buildNumber: 2,
          apkUrl: 'https://example.com/PriceBite.apk',
          assetName: 'PriceBite.apk',
          apkSizeBytes: 19000000,
          releaseNotes: 'New dining discovery features',
          releasePageUrl: 'https://example.com/release',
        ),
      );
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(body: AppUpdateDialog(initialCheck: check)),
        ),
      );
      expect(find.text('Update Ready: v1.0.1'), findsOneWidget);
      expect(find.text('Update'), findsOneWidget);
      expect(find.text('Close'), findsOneWidget);
      expect(find.text('Skip'), findsNothing);
      expect(find.text('Later'), findsNothing);

      final allText = tester
          .widgetList<Text>(find.byType(Text))
          .map((t) => (t.data ?? '').toLowerCase())
          .join(' ');
      expect(allText, isNot(contains('repo')));
      expect(allText, isNot(contains('github')));
    });
  });
}
