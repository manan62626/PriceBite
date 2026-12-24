import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:pricebite/main.dart';
import 'package:pricebite/models/restaurant_deal.dart';
import 'package:pricebite/screens/live_compare_screen.dart';
import 'package:pricebite/services/google_maps_service.dart';
import 'package:pricebite/services/restaurant_media_service.dart';
import 'package:pricebite/services/share_receiver_service.dart';
import 'package:pricebite/widgets/discovery_sheets.dart';
import 'package:pricebite/widgets/restaurant_thumbnail.dart';

void main() {
  group('Restaurant photos & menu metadata', () {
    test('Restaurant serializes and deserializes imageUrl, galleryImages, and menuImages', () {
      const rest = Restaurant(
        id: 'rest_1',
        name: 'United Coffee House',
        cuisine: 'Continental, North Indian',
        area: 'Connaught Place',
        city: 'Delhi',
        distanceKm: 1.4,
        rating: 4.5,
        priceForTwo: 2400,
        imageUrl: 'https://example.com/hero.jpg',
        galleryImages: ['https://example.com/hero.jpg', 'https://example.com/interior.jpg'],
        menuImages: ['https://example.com/menu1.png', 'https://example.com/menu2.png'],
        platformOffers: {},
      );

      final json = rest.toJson();
      final decoded = Restaurant.fromJson(json);

      expect(decoded.imageUrl, 'https://example.com/hero.jpg');
      expect(decoded.galleryImages, hasLength(2));
      expect(decoded.menuImages, hasLength(2));
      expect(decoded.menuImages.first, 'https://example.com/menu1.png');
    });

    test('RestaurantMediaService normalizes relative Swiggy CDN paths cleanly', () {
      final url = RestaurantMediaService.normalizeSwiggyMediaUrl(
        'DINEOUT_ALL_RESTAURANTS/IMAGES/RESTAURANT_IMAGE_SERVICE/2026/sample.jpg',
      );
      expect(
        url,
        startsWith('https://dineout-media-assets.swiggy.com/swiggy/image/upload/'),
      );
      expect(
        RestaurantMediaService.normalizeSwiggyMediaUrl('https://cdn.example.com/a.webp'),
        'https://cdn.example.com/a.webp',
      );
    });
  });

  group('Sort and Filters bottom sheets', () {
    testWidgets('Sort sheet shows all 6 sort modes without Rating: Low to High', (tester) async {
      String? chosen;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () async {
                  chosen = await showSortBottomSheet(ctx, currentSort: 'relevance');
                },
                child: const Text('Open Sort'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Sort'));
      await tester.pumpAndSettle();

      expect(find.text('Relevance'), findsOneWidget);
      expect(find.text('Nearest First'), findsOneWidget);
      expect(find.text('Highest Discount'), findsOneWidget);
      expect(find.text('Rating: High to Low'), findsOneWidget);
      expect(find.text('Rating: Low to High'), findsNothing);
      expect(find.text('Cost: Low to High'), findsOneWidget);
      expect(find.text('Cost: High to Low'), findsOneWidget);

      await tester.tap(find.text('Cost: High to Low'));
      await tester.pumpAndSettle();

      expect(chosen, 'price_desc');
    });

    testWidgets('Filters sheet applies multi-select dietary, distance, rating, and cost', (tester) async {
      tester.view.physicalSize = const Size(480, 1400);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.reset);

      DiscoveryFilters? applied;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (ctx) => ElevatedButton(
                onPressed: () async {
                  applied = await showFiltersBottomSheet(
                    ctx,
                    currentFilters: DiscoveryFilters.empty,
                  );
                },
                child: const Text('Open Filters'),
              ),
            ),
          ),
        ),
      );

      await tester.tap(find.text('Open Filters'));
      await tester.pumpAndSettle();

      await tester.tap(find.text('❤️ Saved Spots'));
      await tester.tap(find.text('🌿 Pure Veg'));
      await tester.tap(find.text('📍 Within 5 km'));
      await tester.tap(find.text('⭐ 4.5+'));
      await tester.tap(find.text('💸 Budget (< ₹1k)'));
      await tester.pumpAndSettle();

      expect(find.text('Apply Filters (5)'), findsOneWidget);
      await tester.tap(find.text('Apply Filters (5)'));
      await tester.pumpAndSettle();

      expect(applied, isNotNull);
      expect(applied!.dealModes, contains('saved'));
      expect(applied!.dietary, contains('pure_veg'));
      expect(applied!.maxDistanceKm, 5.0);
      expect(applied!.minRating, 4.5);
      expect(applied!.costBuckets, contains('budget'));
      expect(applied!.activeChips, hasLength(5));
    });

    test('VegModeConfig respects weekday schedule and storage roundtrip', () async {
      SharedPreferences.setMockInitialValues({});
      const cfg = VegModeConfig(
        enabled: true,
        pureVegOnly: true,
        allDays: false,
        weekdays: {2, 6}, // Tue & Sat
      );
      await VegModeStorage.save(cfg);
      final loaded = await VegModeStorage.load();
      expect(loaded.enabled, isTrue);
      expect(loaded.pureVegOnly, isTrue);
      expect(loaded.isActiveOnDate(DateTime(2026, 12, 1)), isTrue); // Tuesday
      expect(loaded.isActiveOnDate(DateTime(2026, 12, 2)), isFalse); // Wednesday
    });
  });

  group('Swipeable card photos, Share deep links, & Maps key handling', () {
    test('GoogleMapsService stores and retrieves configured key without exposing defaults', () async {
      SharedPreferences.setMockInitialValues({});
      await GoogleMapsService.saveApiKey('synthetic-test-key');
      final key = await GoogleMapsService.getApiKey();
      expect(key, 'synthetic-test-key');
      await GoogleMapsService.saveApiKey('');
    });

    test('prioritizePhotos ranks restaurant galleries above Magicpin covers and cleans Zomato crops', () {
      final ranked = RestaurantMediaService.prioritizePhotos([
        'https://img.magicpin.com/store_logo_123.jpg',
        'https://b.zmtcdn.com/data/pictures/1/2001/hero.jpg?crop=100:100',
        'https://media-assets.swiggy.com/swiggy/image/upload/DINEOUT_ALL_RESTAURANTS/IMAGES/abc.jpg',
        'https://d4t7t8y8x5.cloudfront.net/restaurant_image_55.jpg',
      ]);

      expect(ranked.length, 4);
      expect(ranked.last, contains('magicpin'));
      expect(ranked.first, isNot(contains('?crop=')));
      expect(
        ranked.any((u) => u == 'https://b.zmtcdn.com/data/pictures/1/2001/hero.jpg'),
        isTrue,
      );
    });

    test('DiscoveryFilters exposes Open Now toggle in deal modes', () {
      expect(DiscoveryFilters.dealModeLabels.containsKey('open_now'), isTrue);
    });

    testWidgets('LiveCompareScreen action strip shows Directions & Call and omits Save Spot & Share Deal pills', (tester) async {
      SharedPreferences.setMockInitialValues({});
      const sampleRest = Restaurant(
        id: 'district_501',
        name: "Red Chilli's",
        cuisine: 'North Indian, Mughlai',
        area: 'Sector 15',
        city: 'Faridabad',
        distanceKm: 1.2,
        lat: 28.3974,
        lng: 77.3198,
        hasVerifiedCoords: true,
        rating: 4.4,
        priceForTwo: 1200,
        phone: '+91 98111 22334,+91 98111 99999',
        isOpenNow: true,
        platformOffers: {},
      );

      await tester.pumpWidget(
        const MaterialApp(
          home: LiveCompareScreen(
            restaurantId: 'district_501',
            restaurantName: "Red Chilli's",
            restaurantArea: 'Sector 15',
            restaurantCity: 'Faridabad',
            restaurantLat: 28.3974,
            restaurantLng: 77.3198,
            restaurant: sampleRest,
          ),
        ),
      );
      await tester.pump(const Duration(milliseconds: 100));

      expect(find.text('Directions'), findsOneWidget);
      expect(find.text('Call • +91 98111 22334'), findsOneWidget);
      expect(find.text('Reviews'), findsOneWidget);
      expect(find.text('🟢 Open Now'), findsOneWidget);
      expect(find.text('Save Spot'), findsNothing);
      expect(find.text('Share Deal'), findsNothing);
      // AppBar Heart + Share remain intact
      expect(find.byTooltip('Save Restaurant'), findsOneWidget);
      expect(find.byTooltip('Share Restaurant'), findsOneWidget);

      await tester.pump(const Duration(seconds: 5));
    });

    test('ShareReceiverService builds clickable HTTPS link and parses both HTTPS & pricebite:// links', () {
      final shareUrl = ShareReceiverService.buildRestaurantShareUrl(
        restaurantId: 'eazydiner_9988',
        restaurantName: "Red Chilli's",
        restaurantEmoji: '🌶️',
        area: 'Sector 15',
        city: 'Faridabad',
        lat: 28.3974,
        lng: 77.3198,
      );

      expect(shareUrl, startsWith('https://manan62626.github.io/PriceBite/?'));

      final fromWeb = ShareReceiverService.parseRestaurantDeepLink(shareUrl);
      expect(fromWeb, isNotNull);
      expect(fromWeb!.restaurantId, 'eazydiner_9988');
      expect(fromWeb.restaurantName, "Red Chilli's");
      expect(fromWeb.area, 'Sector 15');
      expect(fromWeb.city, 'Faridabad');
      expect(fromWeb.lat, closeTo(28.3974, 0.001));

      final fromCustom = ShareReceiverService.parseRestaurantDeepLink(
        "pricebite://restaurant?id=eazydiner_9988&name=Red+Chilli's&city=Faridabad",
      );
      expect(fromCustom, isNotNull);
      expect(fromCustom!.restaurantName, "Red Chilli's");
      expect(fromCustom.city, 'Faridabad');
    });

    testWidgets('CardPhotoCarousel allows swiping left and right between photos on home cards', (tester) async {
      await tester.pumpWidget(
        const MaterialApp(
          home: Scaffold(
            body: CardPhotoCarousel(
              images: [
                'https://example.com/1.jpg',
                'https://example.com/2.jpg',
                'https://example.com/3.jpg',
              ],
              emoji: '🍽️',
              accentColor: Color(0xFF0D8F4F),
              height: 160,
            ),
          ),
        ),
      );

      expect(find.text('1/3'), findsOneWidget);
      await tester.drag(find.byType(PageView), const Offset(-400, 0));
      await tester.pumpAndSettle();
      expect(find.text('2/3'), findsOneWidget);
    });

    testWidgets('Bottom navigation has Saved tab between Restaurants and History and Settings gear replaces Wallet/Update icons', (tester) async {
      await tester.pumpWidget(const PriceBiteApp());
      await tester.pump(const Duration(milliseconds: 200));

      expect(find.text('Restaurants'), findsOneWidget);
      expect(find.text('Saved'), findsOneWidget);
      expect(find.text('History'), findsOneWidget);

      expect(find.byIcon(Icons.settings_outlined), findsOneWidget);
      expect(find.byIcon(Icons.account_balance_wallet_outlined), findsNothing);
      expect(find.byTooltip('Check for Updates'), findsNothing);

      // Flush pending startup timers cleanly so test binding doesn't complain about pending Timer
      await tester.pump(const Duration(seconds: 2));
    });

    testWidgets('ShareReceiverService.shareText invokes native share sheet on iOS', (tester) async {
      const channel = MethodChannel('com.pricebite/share_receiver');
      MethodCall? recorded;
      tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, (call) async {
        recorded = call;
        return true;
      });
      addTearDown(
        () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(channel, null),
      );

      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      try {
        final ok = await ShareReceiverService.shareText(
          'Check PriceBite deal',
          subject: 'PriceBite Test',
        );
        expect(ok, isTrue);
        expect(recorded?.method, 'shareText');
        expect((recorded?.arguments as Map)['text'], 'Check PriceBite deal');
        expect((recorded?.arguments as Map)['subject'], 'PriceBite Test');
      } finally {
        debugDefaultTargetPlatformOverride = null;
      }
    });
  });
}
